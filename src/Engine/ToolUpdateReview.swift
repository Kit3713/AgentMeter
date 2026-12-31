import Foundation

/// Review state lives with the installation. Only stable IDs, the local
/// release, a file revision and timestamps are persisted. A Fleet ticket
/// goes through the existing reporter journal instead of this local ledger.
enum ToolUpdateCommand {
  struct Options {
    let tool:String
    let machine:String?
    let review:String?
    init(_ args:[String]) throws {
      let invalid = EngineFailure(UpdateCenter.help)
      var it = args.makeIterator(), values = [String:String]()
      while let flag = it.next() {
        guard values[flag] == nil else { throw invalid }
        if flag == "--json" || flag == "--apply" { values[flag] = ""; continue }
        guard ["--start","--machine","--review"].contains(flag),let value = it.next(),
              !value.isEmpty,!value.hasPrefix("-") else { throw invalid }
        values[flag] = value
      }
      guard let id = values["--start"], ToolUpdate.validID(id),
            (values["--apply"] == nil) == (values["--review"] == nil),
            values["--review"].map(FleetID.valid) != false else { throw invalid }
      tool = id
      review = values["--review"]
      machine = values["--machine"]?.lowercased()
      if let machine,!FleetID.valid(machine) && !MachineReport.validName(machine) { throw invalid }
    }
  }

  struct Receipt:Codable,Equatable {
    enum State:String,Codable { case preview, uncertain, started, blocked }
    let id:String,tool:String,installed:String,method:String,revision:String
    let issued:Int
    var state:State = .preview
    var expires:Int { issued + 120 }
    var valid:Bool {
      FleetID.valid(id) && DeveloperDiagnostics.validInstallation(tool,installed) &&
        ToolUpdate.validMethod(method,tool:tool) && (1...4_102_444_800).contains(issued) &&
        revision.utf8.count <= 160 && revision.utf8.allSatisfy { (48...57).contains($0) || [45,47,124].contains($0) }
    }
  }

  static var file:URL { support.appendingPathComponent("tool-update-reviews.json") }
  private static func ledger() throws -> [Receipt] {
    guard IndexMetadata(file.path) != nil else { return [] }
    guard let bytes = HubRole.limited(file,65536),
          let rows = try? JSONDecoder().decode([Receipt].self,from:bytes), rows.count <= 100,
          Set(rows.map(\.id)).count == rows.count, rows.allSatisfy(\.valid) else { throw ToolUpdate.changed }
    return rows
  }
  static func recent(now:Int) -> [Receipt] {
    ((try? ledger()) ?? []).filter { $0.state != .preview && $0.issued <= now && $0.issued > now-7*86400 }
  }
  private static func edit(_ body:(inout [Receipt]) throws -> Receipt) throws -> Receipt {
    try ensureSupport()
    return try IndexLease.withLock(file,waitMilliseconds:1500) {
      var records = try ledger()
      let answer = try body(&records)
      guard answer.valid else { throw ToolUpdate.changed }
      try HubRole.write(JSONEncoder().encode(Array(records.prefix(100))),file)
      return answer
    }
  }

  static func local(_ request:Options,now:Int,
                    inspect:(String) throws -> (String,ToolUpdate.Launch),
                    launch:(Receipt) throws -> Void) throws -> Receipt {
    guard request.machine == nil, (1...4_102_444_800).contains(now) else { throw ToolUpdate.changed }
    let tool = request.tool
    if let key = request.review {
      guard let previous = try ledger().first(where:{ $0.id == key }),previous.state == .preview,
            previous.tool == tool, (previous.issued..<previous.expires).contains(now) else { throw ToolUpdate.changed }
    }
    if request.review == nil {
      try ToolUpdate.requireReady(ToolUpdate.retries(at:now)[tool],now:now)
    }
    let (installed,choice) = try inspect(tool)
    guard DeveloperDiagnostics.validInstallation(tool,installed),
          ToolUpdate.validMethod(choice.method,tool:tool) else { throw ToolUpdate.unavailable }
    guard let key = request.review else {
      return try edit { records in
        let record = Receipt(id:FleetID.make(),tool:tool,installed:installed,method:choice.method,
                             revision:choice.revision,issued:now)
        records.removeAll { ($0.state == .preview && ($0.expires <= now || $0.tool == tool)) || $0.issued <= now-7*86400 }
        records.insert(record,at:0)
        return record
      }
    }

    // Claim the one-use ID before dispatch. A crash between dispatch and
    // recording a result is deliberately ambiguous and cannot cause replay.
    let claimed = try edit { records -> Receipt in
      guard let i = records.firstIndex(where:{ $0.id == key }),records[i].state == .preview,
            records[i].tool == tool, records[i].installed == installed, records[i].method == choice.method,
            records[i].revision == choice.revision, (records[i].issued..<records[i].expires).contains(now)
      else { throw ToolUpdate.changed }
      records[i].state = .uncertain
      return records[i]
    }
    let outcome:Receipt.State
    do { try launch(claimed); outcome = .started }
    catch {
      _ = try? finish(claimed,.blocked)
      throw error
    }
    return (try? finish(claimed,outcome)) ?? claimed
  }

  private static func finish(_ claimed:Receipt,_ state:Receipt.State) throws -> Receipt {
    try edit { records in
      guard let i = records.firstIndex(of:claimed) else { throw ToolUpdate.changed }
      records[i].state = state
      return records[i]
    }
  }

  static func methodName(_ method:String) -> String {
    switch method {
    case "brew-cask","brew-formula": return "Homebrew"
    case "winget": return "Windows Package Manager"
    case "agy-update": return "Antigravity CLI’s updater"
    case "claude-update": return "Claude Code’s updater"
    case "grok-update": return "Grok’s updater"
    default: return "the installed updater"
    }
  }

  static func render(_ record:Receipt,host:String = "This computer",machine:String? = nil,expires:Int? = nil) -> ObjectMap {
    let name = DeveloperDiagnostics.names[record.tool] ?? "Tool"
    let channel = methodName(record.method)
    let version = record.installed == "Unknown" ? "installed version unknown" : "installed version " + record.installed
    let confirm = machine == nil ? "Start update" : "Push update"
    let title:String, detail:String
    switch record.state {
    case .preview:
      title = "Update \(name) on \(host)?"
      detail = "\(channel) will check its own channel and may install a new version of \(name) (\(version)). Save work first. Dependencies may change. Recheck the installed version afterward."
    case .started:
      title = "\(name) updater started on \(host)"
      detail = "\(channel) launched. Recheck the installed version after it finishes. A launch alone cannot confirm installation."
    case .uncertain:
      title = "Check \(name) on \(host)"
      detail = "The update may have started. Check the installed version before reviewing another request."
    case .blocked:
      title = "\(name) update blocked on \(host)"
      detail = "Check the installation and prepare a new review."
    }
    var result:ObjectMap = ["schema":1,"host":host,"tool":record.tool,"installed":record.installed,
      "method":record.method,"state":record.state.rawValue,"id":record.id,"title":title,"detail":detail,
      "expiresAt":expires ?? record.expires,"confirm":confirm,"at":record.issued]
    result["machineID"] = machine
    return result
  }

  static func run(_ args:[String],now:Int) throws -> ObjectMap {
    let request = try Options(args)
    if let target = request.machine {
      let data = try DeveloperDiagnostics.observation(machine:target,refresh:false,now:now)
      guard let id = data["machineID"] as? String,FleetID.valid(id),
            let host = data["host"] as? String, data["source"] as? String == "cached",data["fresh"] as? Bool == true,
            (data["freshUntil"] as? Int ?? 0) > now,(data["expiresAt"] as? Int ?? 0) > now,
            let doctor = data["doctor"] as? ObjectMap,let tools = doctor["tools"] as? [String:String],
            let version = tools[request.tool],let offer = FleetToolUpgrade.offers(machine:id,now:now)[request.tool],
            version == offer.approval.installed
      else { throw EngineFailure(FleetToolUpgrade.requirement,2) }
      try ToolUpdate.requireReady(offer.retryAt,now:now)
      let ticket:FleetTicket
      if let key = request.review {
        ticket = try FleetToolUpgrade.apply(machine:id,tool:request.tool,review:key,now:now)
      } else {
        ticket = try FleetToolUpgrade.preview(machine:id,tool:request.tool,now:now)
      }
      guard ticket.target == id,ticket.valid,ticket.effect.before == version,
            ticket.change.value == request.tool, (request.review ?? ticket.id) == ticket.id else { throw ToolUpdate.changed }
      let state:Receipt.State = ticket.phase == .prepared ? .preview : (ticket.phase == .verified ? .started : .uncertain)
      let receipt = Receipt(id:ticket.id,tool:request.tool,installed:version,method:ticket.effect.after,
                            revision:"",issued:ticket.issued,state:state)
      var reply = render(receipt,host:host,machine:id,expires:ticket.expires)
      reply["retryAt"] = ticket.toolRetryAt
      return reply
    }
    let start = ProcessInfo.processInfo.systemUptime
    let record = try local(request,now:now,inspect:{ id in
      guard !StorageDevices.isolated, let installed = DeveloperTools.installed()[id],
            let plan = ToolUpdate.resolve(id,installed:installed,verify:request.review == nil)
      else { throw ToolUpdate.unavailable }
      return (installed,plan)
    },launch:{ record in
      guard now + Int(ProcessInfo.processInfo.systemUptime-start) < record.expires else { throw ToolUpdate.changed }
      try ToolUpdate.start(record.tool,installed:record.installed,method:record.method,revision:record.revision)
    })
    var reply = render(record)
    if record.state != .preview { reply["retryAt"] = ToolUpdate.retries(at:epoch())[record.tool] }
    return reply
  }

  static func text(_ result:ObjectMap) -> String {
    var rows = ["title","detail"].compactMap { result[$0] as? String }
    if result["state"] as? String == "preview",let tool = result["tool"] as? String,let id = result["id"] as? String {
      let host = (result["machineID"] as? String).map { " --machine " + $0 } ?? ""
      rows.append("After review, use agentmeter update --start \(tool)\(host) --review \(id) --apply")
    }
    if let until = result["retryAt"] as? Int {
      rows.append("Next review at " + dateAt(until).formatted(date:.abbreviated,time:.standard) + ".")
    }
    return rows.joined(separator:"\n")
  }
}
