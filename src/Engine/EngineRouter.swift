import Foundation

struct EngineFailure: LocalizedError {
  let message: String
  let code: Int32
  init(_ message: String, _ code: Int32 = 1) {
    self.message = message
    self.code = code
  }
  var errorDescription: String? { message }
}

/// Shared query surface. It does not print, exit, read stdin or enter a UI loop.
/// The command-line hosts are responsible for displaying the returned document.
enum EngineRouter {
  static let help = [
    "index": IndexCommand.help,
    "accounts": AccountCommand.help,
    "local": LocalCommand.help,
    "helpers": AccountCommand.helperHelp,
    "discover": DiscoveryCommand.help,
    "prices": "agentmeter prices [--json]   Effective USD rates per million tokens and dated revisions.",
    "manage": FleetControlCommand.help,
    "analytics": AnalyticsCommand.help,
    "days": ActivityDays.help,
    "glance": GlanceCommand.help,
    "mcp": AgentPlugin.help,
    "query": Report.queryGuide,
    "models": "agentmeter models [--json]   Today's archived model profiles by account.",
    "tps": "agentmeter tps [--json]   Last completed clock minute, with measured throughput where available.",
    "tree": ExecutionCommand.help,
    "quotas": QuotaCommand.help,
    "wait": Report.waitGuide,
    "impact": ProcessReport.guide,
    "power": PowerCommand.help,
    "timer": TimerCommand.help,
    "disk": ProcessReport.guide,
    "storage": StorageCommand.help,
    "diagnose": ProcessReport.guide,
    "doctor": DeveloperDiagnostics.help,
    "privacy": PrivacyMonitor.help,
    "update": UpdateCommand.help + "\n" + UpdateCenter.help,
    "incidents": DiagnosticsCommand.help,
    "lab": LabCommand.help,
    "finance": FinanceCommand.help,
    "savings": SavingsCommand.help,
  ].merging(MonitorCommand.help) { original,_ in original }

  static func handles(_ args:[String]) -> Bool {
    guard let name = args.first else { return false }
    if ["help","--help","-h"].contains(name) && args.dropFirst().allSatisfy({ $0.hasPrefix("-") }) { return true }
    return help[name == "help" ? (args.dropFirst().first ?? "") : name] != nil
  }

  static func query(_ args:[String], now:Int = epoch(), payload:[String:Any] = [:]) throws -> [String:Any] {
    guard let name = args.first, args.count <= 128,
          args.allSatisfy({ !$0.utf8.contains(0) && $0.utf8.count <= 32768 }) else {
      throw EngineFailure("Invalid engine arguments.")
    }
    let flags = Array(args.dropFirst())
    if ["help","--help","-h"].contains(name), flags.allSatisfy({ $0.hasPrefix("-") }) {
      guard Set(flags).isSubset(of:["--json","--compact"]), Set(flags).count == flags.count else {
        throw EngineFailure("Try agentmeter help [--json] [--compact]")
      }
      let desktop = payload["qt"] as? Bool == true
      if flags.contains("--json") { return Report.commandSchema(compact:flags.contains("--compact"), desktop:desktop) }
      let guide = desktop ? Report.guide.split(separator:"\n").filter { !$0.contains("agentmeter phone ") }
        .joined(separator:"\n") : Report.guide
      return ["schema":1,"help":guide]
    }
    if name == "help" || flags.contains("--help") || flags.contains("-h") {
      let verb = name == "help" ? (flags.first ?? "") : name
      if verb == "manage", (name == "help" ? flags.dropFirst().first : flags.first) == "wait" {
        return ["schema":1,"command":"manage","action":"wait","help":FleetQuotaWait.help]
      }
      if verb == "manage", (name == "help" ? flags.dropFirst().first : flags.first) == "timer-wait" {
        return ["schema":1,"command":"manage","action":"timer-wait","help":FleetTimerWait.help]
      }
      if verb == "storage" {
        let topic = name == "help" ? flags.dropFirst().first : flags.first
        let guides = ["folders":StorageFolders.help,"health":StorageDevices.help,"audit":StorageDiskAudit.help,
                      "writers":StorageWriterReport.help]
        if let topic, let message = guides[topic] { return ["schema":1,"command":verb,"help":message] }
      }
      guard let usage = help[verb] else { throw EngineFailure("Unknown command. See agentmeter --help.") }
      return ["schema":1, "command":verb, "help":usage]
    }
    if MonitorCommand.help[name] != nil { return try MonitorCommand.run(name,flags,now:now) }
    switch name {
    case "prices":
      if flags == ["editor"] && !payload.isEmpty { return try PriceBook.editor(payload, at:now) }
      guard flags.isEmpty || flags == ["--json"] else { throw EngineFailure("Use agentmeter prices [--json]") }
      return try PriceBook.pricesJSON(at:now)
    case "discover": return try DiscoveryCommand.run(flags, now:now)
    case "accounts": return try AccountCommand.run(flags,now:now)
    case "local": return try LocalCommand.run(flags)
    case "local-config": return try LocalCommand.run(flags,preview:true)
    case "helpers": return try AccountCommand.helpers(flags,now:now)
    case "account-catalog":
      guard let directory = EngineContext.active?.quotaStorage else { throw ProfileSettings.invalid }
      if flags.isEmpty { return try ProfileSettings.desktopRows(directory) }
      return try ProfileSettings.edit(flags)
    case "index":
      var result = try IndexCommand.run(flags, now:now)
      if ProcessInfo.processInfo.environment["AGENTMETER_TEST_HOME"] != nil, EngineContext.active != nil {
        result["testProfile"] = true
      }
      return result
    case "manage": return try FleetControlCommand.run(flags, now:now, payload:payload)
    case "analytics": return try AnalyticsCommand.run(flags, now:now)
    case "days": return try ActivityDays.run(args,now:now)
    case "glance": return try GlanceCommand.query(flags,now:now)
    case "doctor": return try DeveloperDiagnostics.run(flags,now:now)
    case "privacy": return try PrivacyMonitor.query(flags,now:now)
    case "update":
      if UpdateCenter.manages(flags) { return try UpdateCenter.command(flags,now:now) }
      return try UpdateCommand.run(flags,now:now)
    case "tree": return try ExecutionCommand.run(flags, now:now)
    case "quotas": return try QuotaCommand.run(flags, now:now)
    case "wait": return try QuotaWait.run(flags, now:now)
    case "quota-bridge": return try QuotaBridge.run(flags, now:now, payload:payload)
    case "resource-bridge": return try ProcessReport.bridge(flags, now:now, payload:payload)
    case "impact", "disk", "diagnose": return try ProcessReport.run(args, now:now)
    case "power": return try PowerCommand.run(args,now:now)
    case "timer": return try TimerCommand.run(flags,now:now)
    case "storage": return try StorageCommand.run(flags, now:now)
    case "incidents": return try DiagnosticsCommand.run(flags, now:now)
    case "finance":
      if flags == ["--refresh-plans"], payload.count == 1,
         let panel = payload["panel"] as? ObjectMap, panel.count <= 8,
         let sections = panel["sections"] as? [ObjectMap], (1...4).contains(sections.count),
         sections.allSatisfy({ ($0["rows"] as? [ObjectMap])?.count ?? Int.max <= 512 }) {
        return try FinanceCommand.refreshPlans(panel,now:now)
      }
      return try FinanceCommand.run(flags, now:now)
    case "savings": return try SavingsCommand.run(flags, now:now)
    case "lab": return try LabCommand.run(flags, now:now)
    case "query", "models", "tps":
      if name != "query" && !flags.isEmpty && flags != ["--json"] {
        throw EngineFailure(help[name] ?? "Invalid options.")
      }
      let db: Archive
      do { db = try Archive(resolveSessions:flags.contains("helper") || flags.contains("--helper") || flags.contains("session") || flags.contains("--session")) }
      catch { throw EngineFailure("History unavailable. Run agentmeter index update or open AgentMeter.", 2) }
      return try db.withSnapshot {
        let coverage = try db.coverage()
        var warnings = [String]()
        if coverage["partial"] as? Bool == true { warnings.append("History import incomplete") }
        if let bytes = try? Data(contentsOf:cache), bytes.count <= 32*1024*1024,
           let prior = try? JSONDecoder().decode(Meter.self, from:bytes), prior.matchesProfiles {
          if prior.updated < now - 90 || prior.updated > now + 5 {
            warnings.append("Dashboard snapshot is stale. Showing archived measurements.")
          } else {
            warnings += prior.problems
          }
        }
        var result: [String:Any]
        if name == "tps" {
          result = try throughput(db, now:now, warnings:warnings)
        } else {
          let options = name == "models" ? ["--by","account-model","--details","--limit","1000","--json"] : flags
          result = try Report.result(options, now:now, warnings:warnings, archive:db)
        }
        result["schema"] = 1
        result["coverage"] = coverage
        return result
      }
    default: throw EngineFailure("Unknown command. See agentmeter --help.")
    }
  }

  static func throughput(_ db:Archive, now:Int, warnings:[String]) throws -> [String:Any] {
    let end = now - now % 60
    var groups = [String:Report.Values]()
    try db.visit(end-60,end) { _,fact in
      groups[keys[fact.source] + " · " + fact.model, default:Report.Values()].add(fact.counts, profile:true)
    }
    let output = groups.values.reduce(0) { $0 + $1.counts.output }
    let rows = groups.keys.sorted().compactMap { key -> [String:Any]? in
      guard let v = groups[key] else { return nil }
      return ["key":key,"records":v.requests,"output":v.counts.output,"observedTPS":Double(v.counts.output)/60,
              "meanReportedTPS":v.value("reported-tps") as Any? ?? NSNull(), "reportedSamples":v.known("reported-tps"),
              "decodeTPS":v.value("decode-tps") as Any? ?? NSNull(), "decodeSamples":v.known("decode-tps"),
              "prefillTPS":v.value("prefill-tps") as Any? ?? NSNull(), "prefillSamples":v.known("prefill-tps")]
    }
    return ["from":end-60,"until":end,"observedTPS":Double(output)/60,"rows":rows,"warnings":warnings]
  }

  /// Stale cached summaries still carry useful data on stdout. Preserve that
  /// distinction from a failed request, which only has an error on stderr.
  static func command(_ args:[String], now:Int = epoch(), desktop:Bool = false) throws -> (String,Int32) {
    if args.first == "glance", args.contains("--watch"), !args.contains("--help"), !args.contains("-h") {
      try GlanceCommand.watch(Array(args.dropFirst()),check:{ try AgentAccess.cli(args,repeatSample:true) })
      return ("",0)
    }
    if args.first == "privacy",args.contains("--watch"),!args.contains("--help"),!args.contains("-h") {
      try PrivacyMonitor.watch(Array(args.dropFirst()))
      return ("",0)
    }
    if args == ["mcp"] {
      try AgentPlugin.serve()
      return ("",0)
    }
    let helpRequest = ["help","--help","-h"].contains(args.first ?? "")
    let result = try StorageDiskAudit.$foregroundCLI.withValue(args.starts(with:["storage","audit"])) {
      try UpdateCommand.$cli.withValue(true) {
        try query(args,now:now,payload:helpRequest && desktop ? ["qt":true] : [:])
      }
    }
    // A wait can outlive the approval under which it began. The timer itself
    // continues to run if command access is disabled while waiting.
    if !helpRequest, !args.contains("--help"), !args.contains("-h"),
       args.first == "wait" || (args.first == "timer" && (args.contains("wait") || args.contains("--wait"))) ||
       (args.first == "manage" && (args.contains("wait") || args.contains("timer-wait"))) {
      try AgentAccess.cli(args,repeatSample:true)
    }
    let stale = MonitorCommand.help[args.first ?? ""] != nil && result["stale"] as? Bool == true
    if args.first == "timer" || (args.first == "manage" && result["action"] as? String == "timer-wait") {
      return (try output(args,result:result),TimerCommand.exitCode(result))
    }
    return (try output(args, result:result), stale ? 2 : 0)
  }

  /// Formatting is identical whether the host is Swift, Qt Core or a GUI helper.
  static func output(_ args:[String], result:[String:Any]) throws -> String {
    let name = args.first
    if !args.contains("--json") {
      if let guide = result["help"] as? String { return guide }
      if name == "glance" { return try GlanceCommand.output(Array(args.dropFirst()),result:result) }
      if let name, MonitorCommand.help[name] != nil, let text = result["text"] as? String { return text }
      if args.contains("--csv"), let csv = result["csv"] as? String { return csv }
      if name == "savings" { return SavingsCommand.table(result) }
      if name == "days" { return ActivityDays.text(result) }
      if name == "doctor" || name == "privacy" { return DeveloperDiagnostics.text(result) }
      if name == "update" && args.contains("--start") { return ToolUpdateCommand.text(result) }
      if name == "update" { return result["updateCenter"] != nil ? UpdateCenter.text(result) : UpdateCommand.text(result) }
      if name == "power" { return PowerCommand.text(result) }
      if name == "timer" { return TimerCommand.table(result) }
      if name == "prices", let catalog = result["rates"] as? [String:[Double]] {
        let head = (["Model"] + PriceBook.fields).joined(separator:"\t")
        let rows = catalog.keys.sorted().map { key in
          ([key] + (catalog[key] ?? []).map { String($0) }).joined(separator:"\t")
        }
        return ([head] + rows).joined(separator:"\n")
      }
      if name == "discover" { return DiscoveryCommand.text(result) }
      if name == "tree" { return ExecutionCommand.table(result) }
      if name == "storage", let line = StorageCommand.text(result) { return line }
      if name == "lab" { return LabCommand.table(result) }
      if name == "quotas" { return QuotaCommand.table(result) }
      if name == "wait" { return QuotaWait.table(result) }
      if name == "manage", result["action"] as? String == "wait" { return FleetQuotaWait.table(result) }
      if name == "manage", result["action"] as? String == "timer-wait" { return FleetTimerWait.table(result) }
      if let name, ["impact", "disk", "diagnose"].contains(name) { return ProcessReport.text(result, topic:name) }
      if name == "incidents" { return DiagnosticsCommand.text(result) }
      if name == "query" { return Report.table(result, compare:args.contains("--compare")) }
      if name == "models" {
        let rows = result["rows"] as? [[String:Any]] ?? []
        return rows.map { row in
          let fields = ["input","cached","output","total","uncached","write","thinking"]
          return ([row["key"] as? String ?? ""] + fields.map { key in
            let value = row[key].map { $0 is NSNull ? "?" : String(describing:$0) } ?? "?"
            return key + ":" + value
          }).joined(separator:" ")
        }.joined(separator:"\n")
      }
      if name == "tps" {
        let measured = (result["observedTPS"] as? Double).map { String(format:"%.2f",$0) } ?? "?"
        var lines = ["Last complete minute · observed output " + measured + " tok/s"]
        for row in result["rows"] as? [[String:Any]] ?? [] {
          var line = [row["key"] as? String ?? ""]
          if let value = row["observedTPS"] as? Double { line.append(String(format:"%.2f observed tok/s",value)) }
          for (key, label) in [("meanReportedTPS","mean reported"),("prefillTPS","prefill"),("decodeTPS","decode")] {
            if let value = row[key] as? Int { line.append("\(value) \(label) tok/s") }
          }
          lines.append(line.joined(separator:" · "))
        }
        return lines.joined(separator:"\n")
      }
    }
    guard JSONSerialization.isValidJSONObject(result) else { throw EngineFailure("Cannot encode engine result.",2) }
    let data = try JSONSerialization.data(withJSONObject:result, options:[.sortedKeys,.withoutEscapingSlashes])
    return String(decoding:data, as:UTF8.self)
  }
}
