import Foundation

/// Permissioned, typed operations shared by the two plugin packages. No
/// free-form command arguments, file locations, prompt text or scripts.
enum AgentTools {
  typealias Row = ObjectMap
  private static let invalid = EngineFailure("Invalid tool arguments.")
  private static let unknown = EngineFailure("No matching published measurement.",2)

  private static func field(_ type:String,_ note:String,_ choices:[String] = []) -> Row {
    var item:Row = ["type":type,"description":note]
    if !choices.isEmpty { item["enum"] = choices }
    if type == "string" { item["maxLength"] = 64 }
    return item
  }
  private static func tool(_ name:String,_ title:String,_ description:String,_ props:[String:Row],
                           required:[String] = [],write:Bool = false) -> Row {
    let schema:Row = ["type":"object","properties":props,"required":required,"additionalProperties":false]
    let hints:Row = ["readOnlyHint":!write,"destructiveHint":name=="change_watchdog",
                     "openWorldHint":false,"idempotentHint":!write]
    return ["name":name,"title":title,"description":description,"inputSchema":schema,"annotations":hints]
  }
  private static let machine = field("string","One cached Fleet alias or installation ID. Omit for this computer.")
  private static let all = field("boolean","Compare this computer with all permitted machines. Omit machine when true.")
  private static let id = field("string","Exact 32-character local watchdog ID returned by AgentMeter.")
  static let catalog:[Row] = [
    tool("plans","Check plan headroom","Read account usage, reset, limiting window and recent or personalized run-out estimates. No provider request.",
         ["account":field("string","Local account key such as CC, CX, AGG or AGC."),
          "explain":field("boolean","Include anonymized interval activity and daily history for one local account."),"machine":machine]),
    tool("activity_days","Compare daily usage","View measured tokens by date and weekday for this computer, one saved reporter or Fleet. Gaps are unknown.",
         ["days":field("integer","Number of calendar dates, 7 (default), 28 or 84."),"machine":machine,"fleet":all]),
    tool("resources","Check the machine","Read system and AI CPU, memory, writes, verified waits and coverage. No process or prompt text.",
         ["machine":machine]),
    tool("power","Estimate AI power","Read device watts, AI share and child activity. Use since for measured intervals on this computer.",
         ["machine":machine,"fleet":all,"since":field("string","Local energy window.",["1h","24h","7d","month"])]),
    tool("developer_checks","Review developer diagnostics","Read developer tool versions, driver evidence and existing release checks. No updates, downloads or remote requests.",
         ["machine":machine]),
    tool("watchdogs","Review watchdogs","List local rules, read one by ID, or compare saved counts from Fleet. Does not acknowledge alerts.",
         ["id":id,"fleet":all,"machine":machine]),
    tool("set_watchdog","Create a local watchdog","Create an independent local timer, heartbeat or measured alert. Returns its ID. To await it in the background use agentmeter timer wait ID --json.",
         ["duration":field("string","1s to 30d. Required for countdowns, heartbeats and inactivity. Omit for the first matching threshold."),
          "metric":field("string","CPU and quota use %, pace uses points/hour, writes use B/s, power uses W.",TimerWatch.choices.map(\.id)),
          "provider":field("string","Required for quota, pace and inactive. LOCAL applies to token metrics.",["CX","CC","AGG","AGC","GR","LOCAL"]),
          "threshold":field("number","Fire at or above this value. Omit for inactive or a plain timer."),
          "strict":field("boolean","Use strictly greater than the threshold."),
          "heartbeat":field("boolean","Require regular check-ins before a fixed deadline.")],write:true),
    tool("change_watchdog","Change a local watchdog","Check in, cancel or acknowledge exactly one previously identified local watchdog.",
         ["id":id,"operation":field("string","The requested change.",["check-in","cancel","acknowledge"])],
         required:["id","operation"],write:true)
  ]

  static func validate(_ name:String,_ args:Row) throws {
    guard let tool = catalog.first(where:{ $0["name"] as? String == name }),
          let schema = tool["inputSchema"] as? Row, let props = schema["properties"] as? [String:Row],
          let required = schema["required"] as? [String], required.allSatisfy({ args[$0] != nil }) else { throw invalid }
    for (key,value) in args {
      guard let field = props[key] else { throw invalid }
      switch field["type"] as? String {
      case "boolean":
        guard let n = value as? NSNumber, isBoolean(n) else { throw invalid }
      case "number":
        guard let n = QuotaPolicy.number(value), (0...1e15).contains(n.doubleValue) else { throw invalid }
      case "integer":
        guard let n = QuotaPolicy.number(value) as? Int, [7,28,84].contains(n) else { throw invalid }
      case "string":
        guard let text = value as? String, !text.isEmpty, text.utf8.count <= 64,
              !text.hasPrefix("-"), !text.utf8.contains(0),
              (field["enum"] as? [String])?.contains(text) != false else { throw invalid }
      default: throw invalid
      }
    }
    if let id = args["id"] as? String, !FleetID.valid(id) { throw invalid }
    if let host = args["machine"] as? String {
      guard MachineReport.validName(host) || FleetID.valid(host), args["fleet"] as? Bool != true else { throw invalid }
    }
  }

  private static func report(_ selected:String,now:Int) throws -> MachineReport {
    let inventory = MachineReport.combined(MachineReport.folder,now:now)
    let peers = inventory.items
    let exact = peers.contains { $0.machineID == selected }
    let matches = peers.filter { exact ? $0.machineID == selected : $0.id.lowercased() == selected.lowercased() }
    guard matches.count == 1,let row = matches.first,row.valid,row.fresh(now),
          !FleetHub.Pauses().contains(row.id,via:inventory.connections[row.id.lowercased()]) else { throw unknown }
    return row
  }

  private static func plans(_ args:Row,now:Int) throws -> Row {
    let key = args["account"] as? String
    let explain = args["explain"] as? Bool == true
    if let name = args["machine"] as? String {
      guard key == nil, !explain else { throw invalid }
      let machine = try report(name,now:now)
      let host = FleetTimeline.Host(id:machine.id,machineID:machine.machineID,platform:machine.platform,
                                    timestamp:machine.timestamp,state:"fresh",cached:true)
      let view = FleetDashboardPreview(host:host,report:machine,now:now,fresh:true)
      let shared = view.sharedReport(view.metrics)["readings"] as? [String:[Row]]
      return ["host":machine.id,"observed":machine.timestamp,"partial":machine.partial,
              "windows":shared?["quotas"] ?? [],"source":"shared"]
    }
    guard !explain || key != nil, key.map({ keys.contains($0) }) != false else { throw invalid }
    let flags = ["--latest","--json"] + (key.map { ["--account",$0] } ?? []) + (explain ? ["--explain"] : [])
    let result = try QuotaCommand.run(flags,now:now)
    var filtered:Row = ["host":"This computer","asOf":result["asOf"] ?? NSNull(),"stale":result["stale"] ?? true]
    for tag in ["windows","plans"] {
      filtered[tag] = (result[tag] as? [Row] ?? []).map { $0.filter { $0.key != "provider" } }
    }
    if explain { filtered["days"] = result["days"] }
    return filtered
  }

  private static func resources(_ name:String?,now:Int) throws -> Row {
    let snapshot:MachineReport, waiting:Row
    if let name {
      snapshot = try report(name,now:now)
      waiting = FleetWaiting.remote(snapshot,now:now,fresh:true,partial:snapshot.partial)
    } else {
      guard let reading = ResourceCapture.savedImpact(at:now),
            ExecutionSnapshot.state(reading.load.t,now:now) == "fresh" else { throw unknown }
      snapshot = MachineReport(name:"local",platform:FleetInspection.platformName,sample:reading)
      waiting = FleetWaiting.local(now:now)
    }
    var result:Row = ["host":name == nil ? "This computer" : snapshot.id,"platform":snapshot.platform,
                      "observed":snapshot.timestamp,"seconds":snapshot.sampleSeconds,"waiting":waiting,
                      "linked":snapshot.linked,"measured":snapshot.measured,
                      "ioScope":snapshot.platform == "Windows" ? "process transfers":"process writes"]
    result["noAIDetected"] = snapshot.noAIDetected
    result["systemCPUPercent"] = snapshot.systemCPUPercent
    result["availableBytes"] = snapshot.availableBytes
    result["aiCPUPercent"] = snapshot.aiCPUPercent
    result["aiMemoryBytes"] = snapshot.aiMemoryBytes
    result["hostWriteBps"] = snapshot.diskWriteBytesPerSecond
    result["aiWriteBps"] = snapshot.writeBytesPerSecond
    result["childrenWriteBps"] = snapshot.childWriteBytesPerSecond
    result["services"] = FleetResourceSample.services(snapshot.serviceMetrics,cores:snapshot.cores,seconds:snapshot.sampleSeconds)
    return result
  }

  static func call(_ name:String,_ args:Row,now:Int) throws -> Row {
    try validate(name,args)
    let host = args["machine"] as? String
    let selector = host.map { ["--machine",$0] } ?? (args["fleet"] as? Bool == true ? ["--fleet"] : [])
    switch name {
    case "plans": return try plans(args,now:now)
    case "activity_days":
      var result = try ActivityDays.run(["days","--days",String(args["days"] as? Int ?? 7)] + selector,now:now)
      result["display"] = nil
      return result
    case "resources": return try resources(host,now:now)
    case "power":
      let since = args["since"] as? String
      guard since == nil || selector.isEmpty else { throw invalid }
      var result = try PowerCommand.run(["power"] + selector + (since.map { ["--since",$0] } ?? []),now:now)
      result["display"] = nil
      if let hosts = result["hosts"] as? [Row] { result["hosts"] = hosts.map { $0.filter { $0.key != "display" } } }
      return result
    case "developer_checks":
      let result = try DeveloperDiagnostics.run(selector,now:now)
      return result.filter { ["host","asOf","source","expiresAt","fresh","display"].contains($0.key) }
    case "watchdogs":
      if let id = args["id"] as? String {
        guard selector.isEmpty else { throw invalid }
        return try TimerStore.status(id,now:now).json(at:now)
      }
      if !selector.isEmpty { return try TimerCommand.run(["list"]+selector,now:now) }
      return TimerCommand.list(try TimerStore.rows(now:now),now:now)
    case "set_watchdog":
      var flags = ["set"]
      if let d = args["duration"] as? String { flags.append(d) }
      if let key = args["metric"] as? String { flags += ["--watch",key] }
      if let p = args["provider"] as? String { flags += ["--provider",p] }
      if let n = QuotaPolicy.number(args["threshold"]) {
        let fmt = n.doubleValue.rounded() == n.doubleValue ? "%.0f":"%.6f"
        let numeric = String(format:fmt,locale:Locale(identifier:"en_US_POSIX"),n.doubleValue)
        guard Double(numeric) == n.doubleValue else { throw invalid }
        flags += [args["strict"] as? Bool == true ? "--above":"--at-least",numeric]
      } else if args["strict"] as? Bool == true { throw invalid }
      if args["heartbeat"] as? Bool == true { flags.append("--heartbeat") }
      return try TimerCommand.run(flags,now:now)
    case "change_watchdog":
      guard let id = args["id"] as? String, let change = args["operation"] as? String else { throw invalid }
      let result = try TimerCommand.run([change,id],now:now)
      return result.filter { $0.key != "name" }
    default: throw invalid
    }
  }
}
