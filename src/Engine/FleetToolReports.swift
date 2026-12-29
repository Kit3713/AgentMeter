import Foundation

/// Map the public inventory to fixed local reads. This is the only dispatch
/// point. In particular, an SSH peer cannot supply command names or options
/// to the engine router, start a collector, or invoke a provider CLI.
enum FleetToolReports {
  static func export(_ query:FleetToolQuery,now:Int,key:[UInt8]) throws -> ObjectMap {
    guard query.valid(at:now), key.count == 32 else { throw FleetTools.invalid }
    let limit = ["--limit",String(query.limit)]
    let group = query.by.map { ["--by",$0] } ?? []
    let metric = query.metric.map { ["--metric",$0] } ?? []
    let filter = query.filterBy.flatMap { kind in query.filter.map { ["--filter-by",kind,"--filter",$0] } } ?? []
    let range = query.interval(at:now)
    func date(_ t:Int) -> String {
      ISO8601DateFormatter().string(from:Date(timeIntervalSince1970:Double(t)))
    }
    let time = range.map { ["--since",date($0.lowerBound),"--until",date($0.upperBound)] } ?? []
    let seconds = range.map { ["--since",String($0.lowerBound),"--until",String($0.upperBound)] } ?? []
    let raw:ObjectMap
    switch query.name {
    case .storage, .writers, .health, .footprint, .folders, .budget:
      raw = try StorageDisclosure.$fleetKey.withValue(key) {
        switch query.name {
        case .storage: return try StorageCommand.run(seconds + limit + ["--json"],now:now)
        case .writers:
          let flags = ["writers"] + seconds + limit + group + filter
          return try StorageCommand.run(flags + ["--json"],now:now)
        case .health: return try StorageCommand.run(["health","--json"],now:now)
        case .footprint: return try StorageCommand.run(["footprint","--json"],now:now)
        case .folders:
          guard let range else { throw FleetTools.invalid }
          return try StorageFolders.report(now:now,since:range.lowerBound,until:range.upperBound,labels:false)
        case .budget:
          let report = try StorageCommand.run(["--since","7d","--compact","--json"],now:now)
          return report["budget"] as? ObjectMap ?? [:]
        default: throw FleetTools.invalid
        }
      }
    case .settings:
      let policy = try FleetPolicy.load()
      let snapshot = ExecutionSnapshot.read(Impact.self,Impact.file)
      var settings:ObjectMap = ["pollSeconds":policy?.pollSeconds ?? 60,"suspended":policy?.suspended ?? false,
                                "sources":sources.count,"enabledSources":sources.filter(\.enabled).count]
      settings["includeChildren"] = snapshot?.includeChildren
      settings["asOf"] = snapshot?.load.t
      settings["thresholds"] = snapshot?.thresholds?.json
      settings["partial"] = snapshot?.thresholds == nil
      settings["stale"] = ExecutionSnapshot.state(snapshot?.load.t,now:now) != "fresh"
      raw = settings
    case .summary: raw = try MonitorCommand.run("summary",["--compact","--json"],now:now)
    case .sources: raw = try MonitorCommand.run("sources",["--json"],now:now)
    case .agents:
      raw = try MonitorCommand.run("agents",["--view",query.by ?? "recent","--compact","--json"] + limit,now:now)
    case .tokens: raw = try MonitorCommand.run("tokens",["--json"],now:now)
    case .history: raw = try MonitorCommand.run("history",[query.by ?? "1d","--json"],now:now)
    case .tree: raw = try ExecutionCommand.run(time + limit + ["--json","--details"],now:now)
    case .analytics:
      let flags = time + group + metric + limit
      raw = try AnalyticsCommand.run(flags + ["--compact","--compare","--labels","--json"],now:now)
    case .query:
      let flags = time + group + metric + limit
      raw = try EngineRouter.query(["query"] + flags + ["--details","--json"],now:now)
    case .models: raw = try EngineRouter.query(["models","--json"],now:now)
    case .tps: raw = try EngineRouter.query(["tps","--json"],now:now)
    case .quotas:
      let flags = query.by == "all" ? [] : ["--window",query.by ?? "5h"]
      raw = try QuotaCommand.run(flags + ["--json"],now:now)
    case .impact, .disk: raw = try ProcessReport.run([query.name.rawValue] + time + ["--compact","--json"],now:now)
    case .diagnose: raw = try ProcessReport.run(["diagnose","--json"],now:now)
    case .incidents:
      // Replay mode is read-only. In particular it cannot acknowledge alerts
      // or advance the target's cooldown and notification state.
      raw = try DiagnosticsCommand.run(["--at",String(now),"--json"] + limit,now:now)
    case .lab:
      var readings = try LabCommand.run(time + limit + ["--details","--json"],now:now)
      if readings["state"] as? String == "no-source" {
        readings["from"] = range?.lowerBound
        readings["until"] = range?.upperBound
        readings["partial"] = true
      }
      raw = readings
    case .finance:
      let month = query.month.map { ["--month",$0] } ?? []
      raw = try FinanceCommand.run(group + limit + month + ["--json"],now:now)
    case .savings: raw = try SavingsCommand.run(["--cached","--json"],now:now)
    case .prices: raw = try PriceBook.pricesJSON(at:now)
    case .accounts: raw = try AccountCommand.run(["--json"],now:now)
    case .local: raw = try LocalCommand.run(["--status","--json"])
    case .index: raw = try IndexCommand.run(["status","--json"],now:now)
    }
    return try FleetProjection(query:query,key:key).project(raw)
  }

  static func checked(_ query:FleetToolQuery,_ object:ObjectMap,at:Int) throws -> ObjectMap {
    let clean = try FleetProjection(query:query,key:nil).project(object)
    // Enforce an exact projection at receipt and at each cache read. Reject
    // unrecognized additions instead of handing opaque data to a dashboard.
    guard !clean.isEmpty, NSDictionary(dictionary:clean).isEqual(to:object) else { throw FleetTools.corrupt }
    if let range = query.interval(at:at), query.name != .folders {
      guard clean["from"] as? Int == range.lowerBound, clean["until"] as? Int == range.upperBound else {
        throw FleetTools.corrupt
      }
    }
    return clean
  }
}

/// Strict positive lists for numbers, booleans, bounded public enums and
/// grant-scoped identifiers. Never copy arbitrary labels, keys or diagnostics.
struct FleetProjection {
  let query:FleetToolQuery
  // Non-nil only during export. The controller rechecks opaque keys without
  // access to the reporter's private identity key.
  let key:[UInt8]?
  static let providers = Set(["Codex","Claude","Claude Code","Antigravity","Grok","Cursor","OpenCode",
    "Windsurf","Gemini","ChatGPT","Local AI","Other","Ollama","LM Studio","llama.cpp","vLLM","MLX"])
  static let states = Set(["fresh","unknown","partial","expired","stale","stale snapshot","available","off",
    "unsupported","disabled","missing","not reported","reported","no 5h cap","detected","historical",
    "unavailable","observed","empty","open","review","warning","high","medium","low","waiting","busy",
    "recent","running","quiet","finished","unassigned","no-source","closed-month","complete","incomplete",
    "limited","active","acknowledged","cooldown","recovered","suppressed","insufficient","not-checked",
    "verified","enabled","manual","denied","failed","timeout","not-scanned","other-volume","ready","blocked",
    "budget","outsideRange","unscanned","no-warning","passed","measured","unverified","baseline",
    "different-device","counter-reset","clock-skew","paused","reset passed","clock mismatch","ok","none"])
  static let coverage = "partial first last firstAt lastAt lastIndexed firstEvent lastEvent activeDays unreadable oversized offline unfinished retentionDays retentionCutoff limitedGroups measuredSeconds gapSeconds invalidSamples skewedSamples"
  static let resource = "samples sampleSeconds sampleSkew observedSeconds cpuObservedSeconds averageCPUPercent averageCPUCores peakCPUPercent peakCPUSampleEnd peakMemoryBytes runtimeCoverageUnknown runtimeObservedSeconds runtimeCoreSeconds read written direct children diskRead diskWrite monitorWrites readSamples writtenSamples directSamples childrenSamples diskReadSamples diskWriteSamples monitorWritesSamples"
  static let token = "records total tokens input cached output uncached write thinking known delta value cacheKnown cachePct writeKnown thinkingKnown firstAt lastAt"
  static let activity = "totalToday estimatedAgents busy recentCount recentOnly recentSubagents terminalJobs perMinute projectedHour readErrors"
  static let costs = "inputUSD outputUSD cachedUSD writeUSD cacheEffectUSD estimatedUSD localRecords pricedRecords unpricedRecords assumedRecords"
  static let model = "activeMinutes avgInput avgOutput avgUncached cachedRecords longInput longPrompts longestGapSeconds outputSharePct peakInput peakMinute peakMinuteAt peakOutput peakRecordsMinute peakUncached peakUncachedAt sharePct tokensPerActiveMinute thinkingSharePct writeSharePct"
  static let execution = "processes cpuPercent cpuCores memoryBytes readBytes writtenBytes gpuMsPerSecond cpuKnown memoryKnown readKnown writtenKnown gpuKnown toolCalls toolCallsKnown stopKnown failed blocked limited"

  func fields(_ input:ObjectMap,_ names:String) -> ObjectMap {
    var result = ObjectMap()
    for name in names.split(separator:" ").map(String.init) {
      if input[name] is NSNull { result[name] = NSNull() }
      else if let n = input[name] as? NSNumber, n.doubleValue.isFinite, abs(n.doubleValue) <= 1e19 {
        result[name] = n
      }
    }
    return result
  }
  func allowed(_ raw:Any?,_ allowed:Set<String>) -> String? {
    guard let text = raw as? String, text.utf8.count <= 128, allowed.contains(text) else { return nil }
    return text
  }
  func state(_ row:ObjectMap,_ field:String = "state") -> String? { allowed(row[field],Self.states) }
  func secret(_ value:Any?,section:String) throws -> String? {
    guard let text = value as? String, !text.isEmpty else { return nil }
    guard let key else { return FleetID.valid(text) ? text : nil }
    guard text.utf8.count <= 16_384 else { return nil }
    let bytes = Array(("reports/v1/" + section + "/" + text).utf8)
    return try FleetPrivacy.mac(key:key,input:bytes).prefix(16).map { String(format:"%02x",$0) }.joined()
  }

  func project(_ input:ObjectMap) throws -> ObjectMap {
    if query.permission == .storage { return try storage(input) }
    var output = fields(input,"from until asOf at partial stale matches truncated")
    func sub(_ field:String,_ names:String) {
      guard let raw = input[field] as? ObjectMap else { return }
      var child = fields(raw,names)
      child["state"] = state(raw)
      output[field] = child
    }
    func add(_ names:String) { output.merge(fields(input,names)) { _,new in new } }
    func rows(_ source:String = "rows",_ transform:(ObjectMap) throws -> ObjectMap) rethrows {
      let original = (input[source] as? [ObjectMap]) ?? []
      let selected = source == "rows" && query.name == .history ? Array(original.suffix(query.limit)) : Array(original.prefix(query.limit))
      output[source] = try selected.map(transform)
      if original.count > selected.count { output["truncated"] = true }
    }
    func bucket(_ raw:ObjectMap) -> ObjectMap {
      var item = fields(raw,Self.token)
      item["state"] = state(raw)
      if let prior = raw["previous"] as? ObjectMap {
        var old = fields(prior,Self.token)
        old["state"] = state(prior)
        item["previous"] = old
      }
      return item
    }
    if let info = input["coverage"] as? ObjectMap {
      var coverage = fields(info,Self.coverage)
      coverage["state"] = state(info)
      if let archive = info["archive"] as? ObjectMap {
        coverage["archive"] = fields(archive,Self.coverage)
      }
      output["coverage"] = coverage
    }
    switch query.name {
    case .summary: add(Self.activity)
    case .agents:
      add(Self.activity)
      try rows("sessions") { raw in
        var item = fields(raw,"last tokens")
        item["state"] = state(raw)
        item["id"] = try secret(raw["id"],section:"session")
        item["model"] = try secret(raw["model"],section:"model")
        item["key"] = try secret(raw["key"],section:"account")
        return item
      }
    case .tree:
      let keys = Self.token + " " + Self.execution
      sub("overall",keys)
      try rows { raw in
        var row = fields(raw,"depth first last started ended elapsedSeconds idleSeconds sinceActivitySeconds")
        row["state"] = state(raw)
        row["confidence"] = state(raw,"confidence")
        row["kind"] = allowed(raw["kind"],["session","turn","helper","job","process","unassigned"])
        row["provider"] = allowed(raw["provider"],Self.providers)
        row["id"] = try secret(raw["id"],section:"tree")
        row["parent"] = try secret(raw["parent"],section:"tree")
        for field in ["direct","inclusive"] {
          if let v = raw[field] as? ObjectMap { row[field] = fields(v,keys) }
        }
        return row
      }
    case .tokens:
      sub("today",Self.token)
      sub("week",Self.token)
      add("projectedHour")
      try rows { raw in
        var item = fields(raw,Self.token)
        item["key"] = try secret(raw["key"],section:"account")
        return item
      }
    case .history:
      rows { fields($0,"start total") }
    case .quotas:
      try rows("windows") { raw in
        var row = fields(raw,"minutes observed reset usedPct remainingPct last300CompleteMinutesTokens")
        row["state"] = state(raw)
        row["provider"] = allowed(raw["provider"],Self.providers)
        row["account"] = try secret(raw["account"],section:"account")
        return row
      }
    case .impact, .disk: add(Self.resource+" legacyProcessIO")
    case .diagnose:
      add("linkedProcesses directProcesses childProcesses cpuPct memoryBytes readBps writeBps directWriteBps childWriteBps diskWriteBps readErrors")
      sub("monitor","cpuPct memoryBytes writeBps")
      sub("thresholds","cpuPct ramPct writeMBps")
      rows("diagnostics") { raw in
        var info = ObjectMap()
        info["severity"] = state(raw,"severity")
        return info
      }
    case .incidents:
      add("baselineFrom assessed replay")
      let entries = (input["rows"] as? [ObjectMap] ?? []).filter {
        // Dollar-valued incidents require their own grant.
        guard let value = $0["rule"] as? String, let rule = IncidentObservation.Rule(rawValue:value) else { return false }
        return rule != .cost
      }
      output["rows"] = entries.prefix(query.limit).map { raw -> ObjectMap in
        var row = fields(raw,"observed baseline samples baselineSamples from until baselineFrom")
        row["rule"] = raw["rule"]
        for name in ["state","severity","confidence"] { row[name] = state(raw,name) }
        return row
      }
      output["matches"] = min(entries.count,query.limit)
    case .lab:
      add("observations remoteExcluded invalid lastIndexed withoutMetadata")
      output["state"] = state(input)
      try rows { raw in
        var row = fields(raw,"cold warm completed requests restarts failures contextTokens energyWh firstAt lastAt meanReportedTPS outOfMemory timingConflicts unknownStart weightedDecodeTPS weightedPrefillTPS")
        row["runtime"] = allowed(raw["runtime"],Set(LabEvidence.runtimes))
        row["model"] = try secret(raw["model"],section:"model")
        if let stats = raw["metrics"] as? [String:ObjectMap] {
          var timing = [String:ObjectMap]()
          for name in ["concurrency","decode-tps","energy-wh","eval-ms","load-ms","prefill-ms","prefill-tps","queue-depth","queue-ms","total-ms","ttft-ms","first-content-ms","reported-tps","mean-itl-ms","output"] {
            if let metric = stats[name] { timing[name] = fields(metric,"samples p25 p50 p75 p90 p95 p99 durationMS timedTokens weightedTPS") }
          }
          row["metrics"] = timing
        }
        return row
      }
    case .analytics, .query, .models, .finance, .tps:
      var keys = Self.token
      if query.name == .finance {
        keys += " " + Self.costs
        sub("observed","billedUSD entries")
        sub("subscriptions","monthlyUSD")
        sub("forecast","days sampleSeconds projectedUSD")
        sub("local","operatingUSD minimumOperatingUSD energyUSD hardwareUSD kWh usdPerKWh")
        rows("budgets") { fields($0,"limitUSD usedUSD usedPct over partial projectedUSD") }
      } else if query.name == .tps {
        add("observedTPS")
        keys += " observedTPS meanReportedTPS reportedSamples decodeTPS decodeSamples prefillTPS prefillSamples"
      } else if query.name == .query || query.name == .models {
        keys += " " + Self.model + " " + Report.extras.flatMap { [$0,$0+"Known"] }.joined(separator:" ")
      }
      if let total = input["overall"] as? ObjectMap {
        output["overall"] = query.name == .analytics ? bucket(total) : fields(total,keys)
      }
      sub("comparison","from until")
      try rows { raw in
        var item = query.name == .analytics ? bucket(raw) : fields(raw,keys)
        if query.by == "provider", let provider = allowed(raw["key"],Self.providers) {
          item["key"] = provider
        } else {
          item["key"] = try secret(raw["key"],section:query.by ?? query.name.rawValue)
        }
        return item
      }
    case .settings:
      add("pollSeconds suspended sources enabledSources includeChildren")
      sub("thresholds","cpuPct ramPct writeMBps")
    case .index:
      add("exists currentVersion targetVersion generation migrationRequired backupBeforeMigration")
    case .local: add("configured readable")
    case .accounts:
      try rows("accounts") { raw in
        var row = fields(raw,Self.token+" detected linked")
        row["account"] = try secret(raw["account"],section:"account")
        row["provider"] = allowed(raw["provider"],["claude","codex"])
        return row
      }
    case .sources:
      try rows("sources") { raw in
        var row = ObjectMap()
        row["state"] = state(raw)
        row["key"] = try secret(raw["key"],section:"account")
        return row
      }
    case .savings:
      rows("periods") { raw in
        var row = fields(raw,Self.token + " longPrompts")
        row["period"] = allowed(raw["period"],["Today","7 days","All time","All","This week","This month"])
        if let prices = raw["cost"] as? ObjectMap { row["cost"] = prices.filter { price,value in
          ClaudePrice.list.contains(where:{ $0.name == price }) && (value as? NSNumber)?.doubleValue.isFinite == true
        } }
        return row
      }
    case .prices:
      add("perTokens catalogAt")
      if let priceRows = input["rates"] as? [String:[Double]], key != nil {
        let names = priceRows.keys.sorted()
        output["truncated"] = names.count > query.limit
        output["rows"] = try names.prefix(query.limit).compactMap { name -> ObjectMap? in
          guard let values = priceRows[name], values.count == 8, let id = try secret(name,section:"model") else { return nil }
          return ["model":id,"rates":values]
        }
      } else {
        try rows { raw in
          guard let values = raw["rates"] as? [Double], values.count == 8,
                let id = try secret(raw["model"],section:"model") else { throw FleetTools.corrupt }
          return ["model":id,"rates":values]
        }
      }
    default: throw FleetTools.invalid
    }
    if let by = query.by { output["by"] = by }
    if let metric = query.metric { output["metric"] = metric }
    return output
  }
}
