import Foundation

/// Calendar days are a separate view from per-plan quota points. Add recorded
/// tokens across providers on one installation, never subscription balances.
enum ActivityDays {
  static let help = """
    agentmeter days [--days 7|28|84] [--machine HOST|--fleet] [--json]
    Compare recorded tokens by calendar date and weekday. The default is this computer over 28 days.
    Select one cached machine by name or installation ID. Fleet includes this computer once.
    Uses the local usage archive, existing synchronized minutes and saved day-to-date observations.
    Missing dates are unknown. No remote command, model call or history sync is started.
    """
  struct Window {
    let start:Int, until:Int, weekday:Int
    let date:String
    let zone:TimeZone
  }
  struct Reading {
    var input = 0, cached = 0, output = 0, local = 0
    var observed:Int, source:String, partial:Bool
    var total:Int { input+cached+output }
    var fields:[Int] { [total,input+output,cached,output,local] }
    var json:ObjectMap {
      ["total":total,"input":input,"cached":cached,"output":output,"uncached":input+output,
       "local":local,"asOf":observed,"source":source,"partial":partial]
    }
    var valid:Bool {
      [input,cached,output,local].allSatisfy { (0...1_000_000_000_000).contains($0) } && local <= total
    }
  }
  struct Host {
    let name:String
    var status:String, at:Int?, days = [Int:Reading]()
    var current:Bool { status == "local" || status == "fresh" || status == "partial" }
    var json:ObjectMap {
      ["host":name,"state":status,"observed":at as Any? ?? NSNull(),"observedDays":days.count]
    }
  }
  static let names = ["Monday","Tuesday","Wednesday","Thursday","Friday","Saturday","Sunday"]

  static func intervals(now:Int,days:Int,calendar:Calendar = .autoupdatingCurrent) -> [Window] {
    // Snapshot the viewer's zone once for labels, local SQL, synchronized
    // minute assignment and the check against a reporter's day boundary.
    var civil = Calendar(identifier:.gregorian)
    civil.timeZone = calendar.timeZone
    var end = now+1
    return (0..<days).compactMap { _ in
      let instant = civil.startOfDay(for:dateAt(end-1))
      let c = civil.dateComponents([.year,.month,.day,.weekday],from:instant)
      guard let year = c.year, let month = c.month, let day = c.day, let weekday = c.weekday else { return nil }
      let start = stamp(instant)
      defer { end = start }
      return Window(start:start,until:end,weekday:(weekday+5)%7,
                    date:String(format:"%04d-%02d-%02d",year,month,day),zone:civil.timeZone)
    }
  }

  static func local(_ dates:[Window],db:Archive,now:Int) throws -> Host {
    let profiles = sources.indices.compactMap { db.profileID($0) }
    let local = sources.indices.filter { sources[$0].kind == 6 }.compactMap { db.profileID($0) }
    let coverage = try db.settings()
    var result = Host(name:"This computer",status:"local",at:coverage["lastIndexed"])
    guard !profiles.isEmpty else { return result }
    // The interval index groups each report directly in SQLite. Never load
    // session text, model names, prompts or identifiers to compute these totals.
    let include = profiles.map(String.init).joined(separator:",")
    let runtime = local.isEmpty ? "0" : "src IN (" + local.map(String.init).joined(separator:",") + ")"
    for date in dates {
      try db.rows("""
        SELECT SUM(fresh),SUM(cached),SUM(output),
               SUM(CASE WHEN \(runtime) THEN fresh+cached+output ELSE 0 END),MAX(t)
        FROM events WHERE src IN (\(include)) AND t>=\(date.start) AND t<\(date.until)
        """) { s in
          guard let latest = db.optionalInt(s,4) else { return }
          let item = Reading(input:db.int(s,0),cached:db.int(s,1),output:db.int(s,2),local:db.int(s,3),
                             observed:latest,source:"archive",partial:coverage["partial"] == 1 ||
                             (coverage["retentionCutoff"] ?? 0) > date.start)
          if item.valid { result.days[date.start] = item }
        }
    }
    result.at = result.at ?? result.days.values.map(\.observed).max()
    return result
  }

  static func remote(_ host:FleetTimeline.Host,dates:[Window],reports:MachineReport.Inventory,
                     now:Int,minutes:[FleetTimeline.Usage]) -> Host {
    var result = Host(name:host.id,status:host.state,at:host.timestamp)
    guard !["revoked","clock-skew"].contains(host.state), let first = dates.last else { return result }
    let bounds = Dictionary(uniqueKeysWithValues:dates.map { ($0.start,$0.until) })
    var civil = Calendar(identifier:.gregorian)
    civil.timeZone = first.zone
    var priorMinute = -1, priorDay = 0
    for item in minutes where item.valid && item.minute >= first.start && item.minute+60 <= now+1 {
      if item.minute != priorMinute {
        priorDay = midnight(item.minute,using:civil)
        priorMinute = item.minute
      }
      guard let until = bounds[priorDay], item.minute+60 <= until else { continue }
      var day = result.days[priorDay] ?? Reading(observed:item.minute+59,source:"sync",
                                                partial:priorDay < now-FleetTimeline.retention)
      day.input += item.fresh
      day.cached += item.cached
      day.output += item.output
      if item.provider == "Local AI" { day.local += item.fresh + item.cached + item.output }
      day.observed = max(day.observed,item.minute+59)
      day.partial = day.partial || item.partial
      result.days[priorDay] = day
    }
    result.days = result.days.filter { $0.value.valid }
    guard let r = reports.items.first(where:{ $0.historyKey == host.key && $0.id.lowercased() == host.id.lowercased() }),
          r.valid, r.timestamp <= now+10, r.timestamp >= now-FleetTimeline.retention else { return result }
    var observed = [ActivityReceipt]()
    if reports.connections[r.id.lowercased()] == "ssh" { observed = ActivityReceipts.read(r,now:now) }
    if let current = ActivityReceipt.current(r) { observed.append(current) }
    for item in observed {
      guard let until = bounds[item.start], item.observed < until else { continue }
      // Never add a cumulative counter to the minutes for that same date.
      // Prefer a later snapshot if it extends past the last complete minute.
      if let day = result.days[item.start], day.observed >= item.observed { continue }
      result.days[item.start] = Reading(input:item.input,cached:item.cached,output:item.output,
        local:item.local,observed:item.observed,source:"snapshot",partial:true)
    }
    return result
  }

  static func run(_ args:[String],now:Int) throws -> ObjectMap {
    let bad = EngineFailure(help)
    guard args.first == "days", (1...4_102_444_800).contains(now) else { throw bad }
    var days = 28, selection:String?, fleet = false, seen = Set<String>()
    var it = args.dropFirst().makeIterator()
    while let flag = it.next() {
      guard seen.insert(flag).inserted else { throw bad }
      switch flag {
      case "--json": break
      case "--days":
        guard let value = it.next().flatMap(Int.init), [7,28,84].contains(value) else { throw bad }
        days = value
      case "--machine":
        guard !fleet, let key = it.next(), MachineReport.validName(key) || FleetID.valid(key) else { throw bad }
        selection = key.lowercased()
      case "--fleet":
        guard selection == nil else { throw bad }
        fleet = true
      default: throw bad
      }
    }
    let dates = intervals(now:now,days:days)
    var hosts = [Host]()
    if selection == nil {
      var account = Host(name:"This computer",status:"unavailable",at:nil)
      if let db = try? Archive(resolveSessions:false),
         let value = try? db.withSnapshot({ try local(dates,db:db,now:now) }) { account = value }
      hosts.append(account)
    }
    if fleet || selection != nil {
      let policy = try FleetPolicy.load()
      let reports = MachineReport.combined(MachineReport.folder,now:now)
      let own = HubRole.load()?.name.lowercased()
      let entries = try FleetTimeline.hosts(now:now,since:now,until:now+1,file:FleetTimeline.file,
        inventory:reports,peers:FleetHub.list(),policy:policy).filter { host in
          host.id.lowercased() != own && host.state != "revoked" &&
            (host.machineID == nil || host.machineID != policy?.machineID)
        }
      let exact = selection.map { key in entries.contains { $0.key == key } } ?? false
      // Fleet already selected one eligible report per installation. A
      // second authorized direct name may still select that same row.
      let alternate = selection.flatMap { reports.directAliases[$0] }
      let requested = entries.filter { host in
        guard let selection else { return true }
        if exact { return host.key == selection }
        if let alternate { return host.machineID == alternate }
        return host.id.lowercased() == selection
      }
      guard selection == nil || requested.count == 1 else {
        throw EngineFailure("No unique matching machine in the permitted Fleet history.",2)
      }
      for host in requested {
        var minutes = [FleetTimeline.Usage]()
        if let id = host.machineID, let first = dates.last, host.state != "clock-skew" {
          minutes = try FleetTimeline.usage(key:id,since:first.start,until:now+1,now:now)
        }
        hosts.append(remote(host,dates:dates,reports:reports,now:now,minutes:minutes))
      }
    }
    return document(dates:dates,hosts:hosts,fleet:fleet,now:now)
  }
}
