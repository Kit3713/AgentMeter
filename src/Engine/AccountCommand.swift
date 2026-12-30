import Foundation

enum AccountCommand {
  static let help = """
    agentmeter accounts [--provider claude|codex | --account KEY] [--models] [--scan] [--json]
    agentmeter accounts add claude|codex LABEL LOG_FOLDER
    agentmeter accounts remove KEY
    agentmeter accounts link KEY [16-hex-code] | unlink KEY
    Choose a separate projects (Claude) or sessions (Codex) folder. Reopen the dashboard after edits.
    Link only one subscription per code. --scan updates local history before reading today's totals.
    Quota windows retain their own observation times. No login changes or provider calls.
    """
  static func index(_ text:String) -> Int? { ProfileSettings.resolve(text,in:sources) }

  static func run(_ args:[String], now:Int) throws -> ObjectMap {
    var values = args
    let json = values.firstIndex(of:"--json")
    if let json { values.remove(at:json) }
    if let op = values.first, ["add","remove","link","unlink"].contains(op) {
      return try ProfileSettings.edit(values)
    }
    var seen = Set<String>(), target:Int?, family:Int?
    var it = values.makeIterator()
    while let flag = it.next() {
      guard seen.insert(flag).inserted else { throw EngineFailure(help) }
      switch flag {
      case "--models", "--scan": continue
      case "--provider" where target == nil:
        guard let value = it.next(), let kind = ["codex":0,"claude":1][value.lowercased()] else {
          throw EngineFailure(help)
        }
        family = kind
      case "--account" where family == nil:
        guard let name = it.next(), let i = index(name), sources[i].enabled, sources[i].kind <= 1 else {
          throw EngineFailure(help)
        }
        target = i
      default: throw EngineFailure(help)
      }
    }

    let selected = sources.indices.filter { i in
      sources[i].enabled && sources[i].kind <= 1 && (family == nil || sources[i].kind == family) &&
      (target == nil || i == target)
    }
    let scan = seen.contains("--scan")
    let update = scan ? try UsageIndex.update(now:now,budgetMS:0) : nil
    let read = QuotaReadings(selected, now:now, latest:true)
    let meter = read.active.flatMap { midnight($0.updated) == midnight(now) ? $0 : nil }
    let readArchive = scan || meter == nil
    var asOf = meter?.updated
    var partial = update?.partial ?? !(meter?.problems.isEmpty ?? false)
    var usage = [Int:Report.Values]()
    var models = [Int:[String:Counts]]()
    if readArchive, fm.fileExists(atPath:Archive.file.path) {
      let db = try Archive(resolveSessions:false)
      try db.withSnapshot {
        let coverage = try db.coverage()
        if !scan || update?.busy == true {
          asOf = coverage["lastIndexed"] as? Int
          partial = coverage["partial"] as? Bool != false || ExecutionSnapshot.state(asOf,now:now) != "fresh"
        } else { asOf = now }
        try db.visit(midnight(now),now+1,only:Set(selected)) { _,fact in
          usage[fact.source,default:Report.Values()].add(fact.counts,at:fact.time,price:fact.cost)
          if seen.contains("--models") { models[fact.source,default:[:]][fact.model,default:Counts()] += fact.counts }
        }
      }
    }
    let windows = QuotaBridge.windows(Array(read.values.values),now:now)
    func fields(_ counts:Counts) -> ObjectMap {
      ["total":counts.total,"input":counts.fresh,"cached":counts.cached,"output":counts.output]
    }
    let rows:[ObjectMap] = selected.map { i in
      let source = sources[i]
      let detected = available.contains(i)
      var row:ObjectMap = ["account":source.key,"label":source.label,"provider":source.kind == 1 ? "claude" : "codex",
        "detected":detected, "attribution":"profile", "linked":source.fleetID != nil]
      if readArchive {
        if let counts = usage[i] ?? (detected && !partial && asOf != nil ? Report.Values() : nil) {
          row.merge(fields(counts.counts)) { a,_ in a }
          row.merge(counts.cost.details) { a,_ in a }
          row["records"] = counts.requests
          if seen.contains("--models") { row["models"] = (models[i] ?? [:]).mapValues(fields) }
        }
      } else if let meter, detected || meter.today[i].total > 0 {
        row.merge(fields(meter.today[i])) { a,_ in a }
        if let costs = meter.costs, costs.indices.contains(i) {
          row.merge(costs[i].details) { a,_ in a }
          row["records"] = costs[i].records
        }
        if seen.contains("--models") {
          let prefix = source.key + " "
          var grouped = [String:ObjectMap]()
          for (name,value) in meter.models where name.hasPrefix(prefix) {
            grouped[String(name.dropFirst(prefix.count))] = fields(value)
          }
          row["models"] = grouped
        }
      }
      if let meter { row["busy"] = meter.recent.filter { $0.provider == i && $0.running }.count }
      row["windows"] = QuotaPolicy.windows.map { minutes -> ObjectMap in
        var window = windows[QuotaBridge.key(i,minutes)] as? ObjectMap ?? [:]
        window["minutes"] = minutes
        window["state"] = window["uncapped"] as? Bool == true ? "uncapped" :
          (window["usedPct"] != nil ? "fresh" : "unknown")
        if window["state"] as? String == "fresh",
           let sample = read.values[QuotaBridge.key(i,minutes)], let pace = read.pace(sample,at:now) {
          window["pace"] = pace.json
          window["paceDisplay"] = pace.display(at:now)
        }
        return window
      }
      return row
    }
    return ["schema":1,"asOf":asOf as Any? ?? NSNull(),"partial":partial || asOf == nil,
            "accounts":rows,"warnings":read.warnings]
  }

  static let helperHelp = """
    agentmeter helpers --json [--account KEY] [--session ID] [--limit 1-1000] [--scan]
    Show Claude helpers and unattributed parent usage today. Totals precede the row limit.
    """
  static func helpers(_ args:[String], now:Int, selectionKey:Report.SelectionKey? = nil) throws -> ObjectMap {
    var it = args.makeIterator(), seen = Set<String>()
    var session:String?, account:Int?, limit=20
    while let flag=it.next() {
      guard seen.insert(flag).inserted else { throw EngineFailure(helperHelp) }
      if flag=="--json" || flag=="--scan" { continue }
      guard let value=it.next(), !value.isEmpty, !value.hasPrefix("--") else { throw EngineFailure(helperHelp) }
      if flag=="--session" { session=value }
      else if flag=="--account", let i=index(value), sources[i].kind==1, sources[i].enabled { account=i }
      else if flag=="--limit", let n=Int(value), (1...1000).contains(n) { limit=n }
      else { throw EngineFailure(helperHelp) }
    }
    guard seen.contains("--json") else { throw EngineFailure(helperHelp) }
    let update = seen.contains("--scan") ? try UsageIndex.update(now:now,budgetMS:0) : nil
    let db = try Archive()
    let allowed = Set(sources.indices.filter { sources[$0].enabled && sources[$0].kind==1 && (account==nil || account==$0) })
    var grouped = [String:Report.Values](), models = [String:Set<String>]()
    let coverage = try db.withSnapshot {
      try db.visit(midnight(now),now+1,only:allowed,helpers:true) { _,fact in
        if let session, try (selectionKey?("session",fact.session) ?? fact.session) != session { return }
        grouped[fact.helperKey,default:Report.Values()].add(fact.counts,at:fact.time,price:fact.cost)
        models[fact.helperKey,default:[]].insert(fact.model)
      }
      return try db.coverage()
    }
    let ranked = grouped.sorted { a,b in
      let x=a.value.counts.total, y=b.value.counts.total
      return x==y ? a.key<b.key : x>y
    }
    let rows=ranked.prefix(limit).map { key,v -> ObjectMap in
      let c=v.counts
      return ["key":key,"models":models[key]?.sorted() ?? [],"total":c.total,"uncached":c.uncached,
              "cached":c.cached,"output":c.output,"records":v.requests,"pricedRecords":v.cost.priced,
              "estimatedUSD":v.cost.details["estimatedUSD"] ?? NSNull()]
    }
    return ["schema":1,"asOf":now,"matches":ranked.count,"total":ranked.reduce(0){ $0+$1.value.counts.total },
            "partial":update?.partial ?? (coverage["partial"] as? Bool == true),"rows":rows,"coverage":coverage]
  }
}
