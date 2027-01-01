import Foundation

/// Map the public inventory to fixed local reads. This is the only dispatch
/// point. In particular, an SSH peer cannot supply command names or options
/// to the engine router, start a collector, or invoke a provider CLI.
enum FleetToolReports {
  static func export(_ query:FleetToolQuery,now:Int,key:[UInt8],
                     inspectionFormat:FleetRequest.InspectionFormat? = .expanded,
                     quotaPace:Bool = true,resourceScope:Bool = true,retainedStorage:Bool = true,
                     energyBudget:Bool = true,observer:(AIObserverCoverage.Sample) -> Void = { _ in },
                     labEnergy:([LabEnergyReceipt]?) -> Void = { _ in },
                     deviceScopes:([FleetInspection.DevicePowerScope?]?) -> Void = { _ in }) throws -> ObjectMap {
    guard query.valid(at:now), key.count == 32,
          !query.explainQuota || (quotaPace && inspectionFormat == .expanded) else { throw FleetTools.invalid }
    let selection = FleetToolFilters(query,key:key)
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
    case .timers: raw = try FleetToolTimers.read(query,at:now)
    case .doctor: raw = ["asOf":now,"doctor":DeveloperDiagnostics.capture(now:now,observer:observer)]
    case .storage, .writers, .health, .footprint, .folders, .budget:
      raw = try StorageDisclosure.$fleetKey.withValue(key) {
        switch query.name {
        case .storage:
          let flags = seconds + limit + selection.flags(["--bucket","--timezone"])
          return try StorageCommand.run(flags + ["--json"],now:now)
        case .writers:
          let flags = ["writers"] + seconds + limit + group + filter + selection.flags(["--bucket","--timezone","--whole-samples"])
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
    case .summary: raw = try MonitorCommand.run("summary",["--compact","--json"],now:now,archiveFallback:true)
    case .alerts: raw = try MonitorCommand.run("alerts",["--json"],now:now,alertDetails:query.details)
    case .brief, .resets, .claude:
      raw = try MonitorCommand.run(query.name.rawValue,["--json"],now:now)
    case .helpers:
      let flags = try selection.account() + selection.flags(["--session"])
      raw = try AccountCommand.helpers(flags + limit + ["--json"],now:now,selectionKey:selection.identifier)
    case .sources: raw = try MonitorCommand.run("sources",["--json"],now:now)
    case .agents:
      let flags = ["--view",query.by ?? "recent","--compact","--json"]
      raw = try MonitorCommand.run("agents",flags + limit,now:now,selection:selection.sessionSelection)
    case .tokens: raw = try MonitorCommand.run("tokens",["--json"],now:now,archiveFallback:true)
    case .history: raw = try MonitorCommand.run("history",[query.by ?? "1d","--json"],now:now,archiveFallback:true)
    case .tree:
      let flags = try selection.account() + selection.flags(["--root","--state","--offset"])
      raw = try ExecutionCommand.run(time + limit + flags + ["--json","--details"],now:now,selectionKey:selection.identifier)
    case .analytics, .analyticsCosts:
      let fields = ["--agent","--project","--task","--weekday","--hour","--offset","--timezone",
                    "--unassigned-agent","--unassigned-task","--unassigned-helper","--unassigned-project"]
      let filters = selection.usage + selection.flags(fields)
      let comparison = selection.values["--compare-since"] == nil ? ["--compare"] :
        selection.flags(["--compare-since","--compare-until"])
      let flags = seconds + group + metric + limit + filters + comparison
      let report = try AnalyticsReport(AnalyticsQuery(flags + [query.details ? "--details" : "--compact","--labels","--json"],now:now))
      try report.readLocal(Archive.file,selectionKey:selection.identifier)
      raw = report.result(identityKeys:true)
    case .query, .queryCosts, .models:
      let grouping = query.name == .models ? ["--by","account-model"] : group
      let ranking = query.pair ? selection.flags(["--left","--right"]) : metric + limit + [query.comparePeriod ? "--compare" : "--details"]
      let flags = time + grouping + ranking + selection.usage
      let needsSessions = query.by == "helper" || query.by == "session" ||
        selection.values["--helper"] != nil || selection.values["--session"] != nil
      let db = try Archive(resolveSessions:needsSessions)
      raw = try db.withSnapshot {
        var report = try Report.result(flags + ["--json"],now:now,warnings:[],archive:db,
                                       includeRank:true,selectionKey:selection.identifier)
        report["coverage"] = try db.coverage()
        return report
      }
    case .tps: raw = try EngineRouter.query(["tps","--json"],now:now)
    case .quotas:
      if query.quotaWait == true {
        raw = try FleetQuotaWait.read(query,selection:selection,now:now)
      } else {
        let flags = query.by == "all" ? [] : ["--window",query.by ?? "5h"]
        let switches = selection.flags(["--latest","--explain"])
        raw = try QuotaCommand.run(flags + selection.account() + switches + ["--json"],now:now)
      }
    case .impact, .disk:
      let flags = time + selection.flags(["--at","--details"])
      raw = try ProcessReport.run([query.name.rawValue] + flags + ["--json"],now:now)
    case .impactLive,.diskLive:
      let verb = query.name == .impactLive ? "impact" : "disk"
      let options = query.by == "provider" ? ["--by","provider"] : query.by == "tree" ? ["--tree"] : []
      let flags = selection.flags(["--provider","--scope","--sort","--sample"])
      raw = try selection.resources([verb] + options + flags + limit + ["--json"],now:now)
    case .diagnose: raw = try ProcessReport.run(["diagnose","--json"] + selection.flags(["--sample"]),now:now)
    case .incidents,.incidentCosts:
      // Listing reads the current acknowledgement and notification state.
      // Only poll or explicit actions can change it.
      let flags = selection.flags(["--at","--rule","--severity","--details"])
      let costRule = query.name == .incidentCosts && selection.values["--rule"] == nil
        ? ["--rule",IncidentObservation.Rule.cost.rawValue] : []
      raw = try DiagnosticsCommand.run(["--json"] + flags + costRule + limit,now:now,
                                       excludingCosts:query.name == .incidents)
    case .devices:
      raw = try LabCommand.run(["devices","--json"],now:now)
      deviceScopes(FleetInspection.DevicePowerScope.extract(from:raw,limit:query.limit))
    case .lab, .compare:
      let flags = query.name == .compare ?
        ["compare","--before",query.before ?? "","--after",query.after ?? ""] : []
      let filters = try selection.account() + selection.flags(["--vary","--runtime","--model","--state"])
      var readings = try LabCommand.run(flags + time + limit + filters + ["--details","--json"],now:now,
                                       selectionKey:selection.identifier)
      if readings["state"] as? String == "no-source" {
        readings["from"] = range?.lowerBound
        readings["until"] = range?.upperBound
        readings["partial"] = true
      }
      raw = readings
    case .finance:
      let month = query.month.map { ["--month",$0] } ?? []
      raw = try FinanceCommand.run(group + limit + month + ["--json"],now:now,
                                   includeWindowExpiry:query.planWindows,includeWindows:query.planWindows,
                                   includeModeled:energyBudget && inspectionFormat == .expanded)
    case .financeSettings, .financeValidate:
      raw = try FinanceStore().inspect(numericInputs:query.name == .financeSettings)
    case .financeBackups: raw = try FleetFinanceBackups.report(query,key:key)
    case .savings: raw = try SavingsCommand.run(["--cached","--json"] + selection.flags(["--calendar"]),now:now)
    case .prices: raw = try PriceBook.pricesJSON(at:now)
    case .accounts:
      raw = try AccountCommand.run(selection.account() + selection.flags(["--provider","--models"]) + ["--json"],now:now)
    case .local: raw = try LocalCommand.run(["--status","--json"])
    case .index, .indexPreview, .indexVerify:
      let action = query.name == .indexVerify ? "verify" : query.name == .indexPreview ? "preview" : "status"
      raw = try IndexCommand.run([action,"--json"],now:now)
    }
    let projected = try FleetProjection(query:query,key:key,inspectionFormat:inspectionFormat,
                               includeQuotaPace:quotaPace,inspectionAt:now,includeResourceScope:resourceScope,
                               includeRetainedStorage:retainedStorage,includeEnergyBudget:energyBudget).project(raw)
    if query.name == .lab || query.name == .compare {
      labEnergy(try LabEnergyReceipt.extract(raw,projected:projected,query:query))
    }
    return projected
  }

  static func checked(_ query:FleetToolQuery,_ object:ObjectMap,at:Int,quotaPace:Bool = true,
                      resourceScope:Bool = true,retainedStorage:Bool = true,energyBudget:Bool = true) throws -> ObjectMap {
    guard query.valid(at:at) else { throw FleetTools.invalid }
    let clean = try FleetProjection(query:query,key:nil,includeQuotaPace:quotaPace,inspectionAt:at,
                                    includeResourceScope:resourceScope,includeRetainedStorage:retainedStorage,
                                    includeEnergyBudget:energyBudget).project(object)
    // Enforce an exact projection at receipt and at each cache read. Reject
    // unrecognized additions instead of handing opaque data to a dashboard.
    // Foundation's NSDictionary equality bridges JSON booleans through
    // NSNumber differently on Darwin and swift-corelibs. Compare the sorted
    // serialized documents on this host instead. Booleans, numbers and null
    // remain distinct, and no extra fields can be smuggled in the payload.
    let options:JSONSerialization.WritingOptions = [.sortedKeys,.withoutEscapingSlashes]
    guard !clean.isEmpty, JSONSerialization.isValidJSONObject(object),
          JSONSerialization.isValidJSONObject(clean),
          try JSONSerialization.data(withJSONObject:clean,options:options)
          == JSONSerialization.data(withJSONObject:object,options:options) else {
      throw EngineFailure("Fleet report fields or types do not match the local tool schema.",2)
    }
    if let range = query.interval(at:at) {
      let start = query.name == .folders ? "since" : "from"
      guard clean[start] as? Int == range.lowerBound, clean["until"] as? Int == range.upperBound else {
        throw EngineFailure("Fleet report time bounds differ from the requested period.",2)
      }
    }
    if let stamp = query.selections?["--at"].flatMap(Int.init) {
      if query.name == .impact || query.name == .disk {
        guard let from = clean["from"] as? Int, let until = clean["until"] as? Int,
              from <= stamp, stamp < until, from >= stamp-160, until <= stamp+160,
              clean["sampleEnd"] as? Int == until-1 else { throw FleetTools.corrupt }
      } else {
        guard clean["at"] as? Int == stamp, clean["replay"] as? Bool == true else { throw FleetTools.corrupt }
      }
    }
    if let start = query.selections?["--compare-since"].flatMap(Int.init) {
      guard let comparison = clean["comparison"] as? ObjectMap, comparison["from"] as? Int == start,
            comparison["until"] as? Int == query.selections?["--compare-until"].flatMap(Int.init) else { throw FleetTools.corrupt }
    }
    if query.nativeSample && clean["sampleSource"] as? String != "sample" { throw FleetTools.corrupt }
    if query.planWindows && clean["asOf"] as? Int != at { throw FleetTools.corrupt }
    if let requested = query.selections?["--bucket"], clean["bucket"] as? String != requested {
      throw FleetTools.corrupt
    }
    if query.name == .storage || query.name == .writers { return FleetProjection.checkedStorage(clean) }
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
  // Only the exporting reporter needs to restrict fields for older
  // controllers. Receipt and cache validation remain exact projections.
  var inspectionFormat:FleetRequest.InspectionFormat? = .expanded
  var includeQuotaPace = true
  var inspectionAt:Int?
  var includeResourceScope = true
  var resourceScope:Bool { includeResourceScope && inspectionFormat == .expanded && query.supportsResourceScope }
  var includeRetainedStorage = true
  var includeEnergyBudget = true
  var energyBudget:Bool { includeEnergyBudget && inspectionFormat == .expanded && query.supportsEnergyBudget }
  var quotaPace:Bool { includeQuotaPace && inspectionFormat == .expanded && query.supportsQuotaPace }
  static let providers = Set(["Codex","Claude","Claude Code","Antigravity","Grok","Cursor","OpenCode",
    "Windsurf","Gemini","ChatGPT","Local AI","Other","Ollama","LM Studio","llama.cpp","vLLM","MLX",
    "LocalAI","KoboldCpp","GPT4All"])
  static let states = Set(["fresh","unknown","partial","expired","stale","stale snapshot","available","off",
    "unsupported","disabled","missing","not reported","reported","no 5h cap","detected","historical",
    "unavailable","observed","empty","open","review","warning","high","medium","low","waiting","busy",
    "recent","running","quiet","finished","unassigned","no-source","closed-month","complete","incomplete",
    "limited","active","acknowledged","cooldown","recovered","suppressed","insufficient","not-checked",
    "verified","enabled","manual","denied","failed","timeout","not-scanned","other-volume","ready","blocked",
    "budget","outsideRange","unscanned","no-warning","passed","measured","unverified","baseline",
    "different-device","counter-reset","clock-skew","paused","reset passed","clock mismatch","ok","none",
    "recorded","no-records","uncapped","info","driver-error","no-workers","slower","partial-index","workload-shift",
    "overlapping-versions","no-signal","moderate"])
  static let coverage = "partial first last firstAt lastAt lastIndexed firstEvent lastEvent activeDays unreadable oversized offline unfinished retentionDays retentionCutoff limitedGroups measuredSeconds gapSeconds invalidSamples skewedSamples"
  static let resource = "samples sampleSeconds sampleSkew observedSeconds cpuObservedSeconds averageCPUPercent averageCPUCores peakCPUPercent peakCPUSampleEnd peakMemoryBytes runtimeCoverageUnknown runtimeObservedSeconds runtimeCoreSeconds read written direct children diskRead diskWrite monitorWrites readSamples writtenSamples directSamples childrenSamples diskReadSamples diskWriteSamples monitorWritesSamples"
  static let token = "records total tokens input cached output uncached write thinking known delta value cacheKnown cachePct writeKnown thinkingKnown firstAt lastAt"
  static let activity = "totalToday estimatedAgents busy recentCount recentOnly recentSubagents terminalJobs perMinute projectedHour readErrors"
  static let costs = "inputUSD outputUSD cachedUSD writeUSD cacheEffectUSD estimatedUSD localRecords pricedRecords unpricedRecords assumedRecords"
  static let model = "activeMinutes avgInput avgOutput avgUncached cachedRecords longInput longPrompts longestGapSeconds outputSharePct peakInput peakMinute peakMinuteAt peakOutput peakRecordsMinute peakUncached peakUncachedAt sharePct tokensPerActiveMinute thinkingSharePct writeSharePct"
  static let execution = "processes cpuPercent cpuCores memoryBytes readBytes writtenBytes gpuMsPerSecond cpuKnown memoryKnown readKnown writtenKnown gpuKnown toolCalls toolCallsKnown stopKnown failed blocked limited"
  private static let flags:Set<String> = [
    "partial","stale","truncated","legacyProcessIO","suspended","includeChildren","noAIDetected","limitedGroups","configured","readable",
    "exists","detected","linked","child","sampleSkew","backupBeforeMigration","migrationRequired","impactFresh","replay",
    "hardware","electricity","valid","over","warning","runtimeCoverageUnknown","directOnly","writersTruncated","runsLimited",
    "breakdownPartial","comparable","archivePresent","writersLimited","scheduled","onDemand","sameAsSystem","timedOut",
    "callerQuotaBasis","temperatureAlarm","percentUsedAtLeast","unassigned","jobsPartial",
    "running","reportedWait","longRun","flagged","incompleteHistory","sameScope","resumable","endpointCoveragePartial",
    "workingDirectorySupported","workingDirectoryEnabled","largestComplete","lastAutomatic"
  ]

  func fields(_ input:ObjectMap,_ names:String) -> ObjectMap {
    var result = ObjectMap()
    for name in names.split(separator:" ").map(String.init) {
      if input[name] is NSNull { result[name] = NSNull() }
      else if let n = input[name] as? NSNumber, n.doubleValue.isFinite, abs(n.doubleValue) <= 1e19,
              // The token outcome 'limited' is a count. The writer
              // projection also uses 'limited' as a ranking-cap flag.
              isBoolean(n) == (name == "limited" ? query.permission == .storage : Self.flags.contains(name)) {
        result[name] = n
      }
    }
    return result
  }
  func allowed(_ raw:Any?,_ allowed:Set<String>) -> String? {
    guard let text = raw as? String, text.utf8.count <= 128, allowed.contains(text) else { return nil }
    return text
  }
  /// A current sample belongs to the reporter observation. An archived
  /// sample must cover the exact second selected on the controller.
  private func power(_ raw:Any?,in report:ObjectMap) throws -> ObjectMap? {
    guard resourceScope, query.name == .impactLive || query.name == .impact,
          let raw, !(raw is NSNull) else { return nil }
    let live = query.name == .impactLive
    guard let stamp = report[live ? "asOf":"sampleEnd"] as? Int, (1...4_102_444_800).contains(stamp),
          let seconds = (report[live ? "sampleSeconds":"seconds"] as? NSNumber)?.doubleValue,
          (0.1...(live ? 95.0:160.0)).contains(seconds),
          let sample = PowerSample.checked(raw) else { throw FleetTools.corrupt }
    if live {
      if let sampled = inspectionAt, !(sampled-90...sampled+5).contains(stamp) { throw FleetTools.corrupt }
    } else {
      guard let selected = query.selections?["--at"].flatMap(Int.init),
            stamp >= selected, stamp-selected < max(1,Int(seconds.rounded())) else { throw FleetTools.corrupt }
    }
    return sample.json
  }
  func state(_ row:ObjectMap,_ field:String = "state") -> String? { allowed(row[field],Self.states) }
  private func intervalLabel(_ label:String) -> Bool {
    guard let by = query.by, label.utf8.count <= 24 else { return false }
    let pattern:String
    switch by {
    case "day": pattern = #"\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z"#
    case "minute","5m","15m","hour":
      pattern = #"\A[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2} [+-][0-9]{4}\z"#
    case "weekday","heatmap":
      pattern = #"\A(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun)(?: [0-9]{2}:00)?\z"#
    default: return false
    }
    return label.range(of:pattern,options:.regularExpression) != nil
  }
  func secret(_ value:Any?,section:String) throws -> String? {
    guard let text = value as? String, !text.isEmpty else { return nil }
    guard let key else { return FleetID.valid(text) ? text : nil }
    guard text.utf8.count <= 16_384 else { return nil }
    let bytes = Array(("reports/v1/" + section + "/" + text).utf8)
    return try FleetPrivacy.mac(key:key,input:bytes).prefix(16).map { String(format:"%02x",$0) }.joined()
  }

  func project(_ input:ObjectMap) throws -> ObjectMap {
    guard !query.explainQuota || quotaPace else { throw FleetTools.invalid }
    if query.name == .doctor {
      guard let at = inspectionAt ?? input["asOf"] as? Int,
            let stamp = input["asOf"] as? NSNumber, !isBoolean(stamp), stamp as? Int == at,
            let report = DeveloperDiagnostics.checked(input["doctor"],at:at),
            let version = report["version"] as? String, FleetTools.supports090(version),
            DeveloperDiagnostics.safeVersion(version),
            report["asOf"] as? Int == at else { throw FleetTools.corrupt }
      return ["asOf":at,"doctor":report]
    }
    if query.name == .timers {
      guard let at = inspectionAt ?? input["asOf"] as? Int else { throw FleetTools.corrupt }
      return try FleetToolTimers.project(input,query:query,at:at)
    }
    if query.permission == .storage {
      var value = try storage(input)
      if let selections = query.selections { value["selections"] = selections }
      return value
    }
    var output = fields(input,"from until asOf at partial stale matches truncated")
    if let selections = query.selections { output["selections"] = selections }
    if let zone = input["timezone"] as? String,
       zone == query.selections?["--timezone"] || ["UTC","GMT","Etc/UTC","Etc/GMT"].contains(zone) {
      output["timezone"] = zone
    }
    if [.impactLive,.diskLive,.diagnose].contains(query.name) {
      var sources:Set<String> = ["sample","cache","dashboard"]
      if resourceScope { sources.insert("history") }
      output["sampleSource"] = allowed(input["sampleSource"] ?? input["source"],sources)
    } else if [.summary,.tokens,.history].contains(query.name) {
      output["sampleSource"] = allowed(input["sampleSource"] ?? input["source"],["dashboard","archive"])
    }
    func sub(_ field:String,_ names:String) {
      guard let raw = input[field] as? ObjectMap else { return }
      var child = fields(raw,names)
      child["state"] = state(raw)
      output[field] = child
    }
    func attachPace(_ raw:ObjectMap,to row:inout ObjectMap) throws {
      row["source"] = allowed(raw["source"],FleetQuotaPace.sources)
      guard let rawPace = raw["pace"], !(rawPace is NSNull) else { return }
      guard let observed = row["observed"] as? Int, QuotaPolicy.number(row["remainingPct"]) != nil,
            input["stale"] as? Bool != true else { throw FleetTools.corrupt }
      let at = inspectionAt ?? observed
      row["pace"] = try FleetQuotaPace.project(rawPace,window:row,at:at)
      if query.explainQuota, let raw = raw["explanation"] {
        guard let explanation = raw as? ObjectMap,
              let checked = QuotaExplanation.checked(explanation,window:row,at:at) else {
          throw FleetTools.corrupt
        }
        row["explanation"] = checked
      }
    }
    func add(_ names:String) { output.merge(fields(input,names)) { _,new in new } }
    func rows(_ source:String = "rows",_ transform:(ObjectMap) throws -> ObjectMap) rethrows {
      let original = (input[source] as? [ObjectMap]) ?? []
      // Timeline.rows, like ranked groups, already presents its leading
      // entries first. Keep the newest buckets when reducing history.
      let selected = original.prefix(query.limit)
      output[source] = try selected.map(transform)
      if original.count > selected.count { output["truncated"] = true }
    }
    func bucket(_ raw:ObjectMap) throws -> ObjectMap {
      var item = fields(raw,Self.token + " from until previousFrom previousUntil")
      item["state"] = state(raw)
      if query.details { item.merge(try detail(raw)) { _,new in new } }
      if let prior = raw["previous"] as? ObjectMap {
        var old = fields(prior,Self.token)
        old["state"] = state(prior)
        if query.details { old.merge(try detail(prior)) { _,new in new } }
        item["previous"] = old
      }
      return item
    }
    if let info = input["coverage"] as? ObjectMap {
      var coverage = fields(info,Self.coverage)
      if [.summary,.tokens,.history].contains(query.name) {
        coverage.merge(fields(info,"lastSampledIndex buckets emptyBuckets")) { _,new in new }
      }
      if query.name == .finance { coverage.merge(fields(info,"pricedPct")) { _,new in new } }
      coverage["state"] = state(info)
      coverage.merge(fields(info,"conflictingRecords unboundSessions unboundProcesses jobsPartial duplicatePIDs duplicateSessions sampleAt sampleSeconds cores")) { _,v in v }
      for field in ["sessions","resources"] { coverage[field] = state(info,field) }
      if let archive = info["archive"] as? ObjectMap {
        coverage["archive"] = fields(archive,Self.coverage)
      }
      coverage["archiveState"] = allowed(info["archiveState"] ?? info["archive"],["indexed","available","unavailable","partial","missing"])
      output["coverage"] = coverage
    }
    switch query.name {
    case .summary:
      add(Self.activity)
      if input["validLimits"] != nil {
        try rows("validLimits") { raw in
          var window = fields(raw,"minutes remaining reset")
          window["key"] = try secret(raw["key"],section:"account")
          return window
        }
      }
    case .brief:
      add(Self.activity + " usageAgeSeconds recent tokensPerMinute impactFresh systemCPUPercent aiCPUPercent directCPUPercent childCPUPercent localRuntimeCPUPercent measuredCPU linked memoryBytes writeBytesPerSecond")
      rows("top") { raw in
        var entry = fields(raw,"cpuPercent memoryBytes writeBytesPerSecond")
        entry["link"] = allowed(raw["link"],["child","direct"])
        entry["provider"] = allowed(raw["provider"],Self.providers)
        if let name = raw["process"] as? String, StorageTool.known(name) { entry["process"] = StorageTool.base(name) }
        return entry
      }
    case .alerts:
      if key != nil {
        output["alertCount"] = (input["alerts"] as? [String] ?? []).count
        output["collectionWarnings"] = (input["warnings"] as? [String] ?? []).count
      } else { add("alertCount collectionWarnings") }
      if query.details {
        add("validWindows reportedWindows")
        output["quotaState"] = state(input,"quotaState")
        try rows("windows") { source in
          var window = fields(source,"minutes remainingPct usedPct observed reset projectedAt")
          window["account"] = try secret(source["account"],section:"account")
          return window
        }
      }
    case .claude:
      sub("todayAllClaudeAccounts",Self.token)
      rows("primaryQuota") { fields($0,"minutes remainingPct usedPct observed reset") }
    case .helpers:
      add("total")
      try rows { raw in
        var row = fields(raw,Self.token)
        row["key"] = try secret(raw["key"],section:"helper")
        return row
      }
    case .agents:
      add(Self.activity)
      try rows("sessions") { raw in
        var item = fields(raw,"last tokens")
        item["state"] = state(raw)
        item["id"] = try secret(raw["id"],section:"session")
        item["model"] = try secret(raw["model"],section:"model")
        item["key"] = try secret(raw["key"],section:"account")
        if query.details { item.merge(try agentDetail(raw)) { _,new in new } }
        return item
      }
    case .tree:
      let keys = Self.token + " " + Self.execution
      add("roots offset nextOffset")
      sub("overall",keys)
      try rows { raw in
        var row = fields(raw,"depth first last started ended elapsedSeconds idleSeconds sinceActivitySeconds")
        row["state"] = state(raw)
        row["confidence"] = state(raw,"confidence")
        row["kind"] = allowed(raw["kind"],["session","turn","helper","job","process","unassigned"])
        row["provider"] = allowed(raw["provider"],Self.providers)
        if query.details { row.merge(try treeDetail(raw)) { _,new in new } }
        row["id"] = try secret(raw["id"],section:"tree")
        row["parent"] = try secret(raw["parent"],section:"tree")
        row["account"] = try secret(raw["account"],section:"account")
        row["model"] = try secret(raw["model"],section:"model")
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
      if query.details { output.merge(try history(input)) { _,new in new } }
      else { rows { fields($0,"start total") } }
    case .quotas, .resets:
      var seen = [String:Set<Int>]()
      try rows("windows") { raw in
        let extra = query.quotaWait == true ? "validUntil" : "last300CompleteMinutesTokens"
        var row = fields(raw,"minutes observed reset usedPct remainingPct " + extra)
        row["state"] = state(raw)
        if query.quotaWait == nil { row["provider"] = allowed(raw["provider"],Self.providers) }
        row["account"] = try secret(raw["account"] ?? raw["key"],section:"account")
        if quotaPace {
          guard let account = row["account"] as? String, FleetID.valid(account),
                query.selections?["--account"].map({ $0 == account }) != false,
                let minutes = row["minutes"] as? Int, QuotaPolicy.windows.contains(minutes),
                query.by == "all" || query.by == (minutes == 300 ? "5h" : "7d"),
                seen[account,default:[]].insert(minutes).inserted else { throw FleetTools.corrupt }
          try attachPace(raw,to:&row)
        }
        return row
      }
      if query.explainQuota, query.selections?["--account"] != nil,
         let raw = input["days"] as? ObjectMap, let windows = output["windows"] as? [ObjectMap] {
        guard let at = inspectionAt ?? output["asOf"] as? Int else { throw FleetTools.corrupt }
        output["days"] = try FleetQuotaPace.days(raw,query:query,windows:windows,at:at)
      }
    case .impact, .disk:
      add(Self.resource+" legacyProcessIO runtimeRead runtimeWritten runtimeReadSamples runtimeWrittenSamples")
      if query.selections?["--at"] != nil {
        add("sampleEnd seconds cpuPercent cpuCores memoryBytes tokens records")
        output["power"] = try power(input["power"],in:output)
        output["tokensByModel"] = try models(input["tokensByModel"],dimension:"account-model",counts:false)
      } else {
        if resourceScope, let raw = input["powerEnergy"], !(raw is NSNull) {
          guard let from = output["from"] as? Int, let until = output["until"] as? Int,
                from > 0, until > from, until-from <= 90*86400,
                let energy = PowerEnergy.checked(raw,from:from,until:until) else { throw FleetTools.corrupt }
          output["powerEnergy"] = energy.json
        }
        if query.details, let rows = input["series"] as? [ObjectMap] {
          guard let from = input["from"] as? Int, let until = input["until"] as? Int,
                from > 0, until > from, until-from <= 90*86400,
                let samples = input["samples"] as? Int else { throw FleetTools.corrupt }
          // Old controllers validate an exact graph schema. Keep the original
          // non-power rows for those readers and for disk-only queries.
          let points = resourceScope ? rows : rows.map { $0.filter { $0.key != "systemW" && $0.key != "aiW" } }
          output["series"] = try ResourceSeries.checked(points,range:from..<until,samples:samples)
        }
      }
    case .impactLive, .diskLive:
      add("cores sampleSeconds sampleSkew returnedCount")
      output["power"] = try power(input["power"] ?? (input["impact"] as? ObjectMap)?["power"],in:output)
      let resource = "cpuPct cpuPctRaw memoryBytes readBps writeBps directWriteBps childWriteBps linkedProcesses childProcesses directProcesses cpuSamples memorySamples readSamples writeSamples sampleSkew"
      let scope = resourceScope ? " noAIDetected" : ""
      sub("impact",resource + " physicalBytes availableBytes systemCPUPercent systemGPUPercent aiGPUMsPerSecond runtimeGPUMsPerSecond diskReadBps diskWriteBps includeChildren" + scope)
      if resourceScope, var impact = output["impact"] as? ObjectMap {
        let current = input["impact"] as? ObjectMap
        impact["services"] = try FleetResourceSample.checkedServices(current?["services"])
        if impact["noAIDetected"] is NSNull { impact["noAIDetected"] = nil }
        output["impact"] = impact
        if let absent = impact["noAIDetected"] as? NSNumber, absent.boolValue {
          guard FleetResourceSample(output,shared:false).noAIDetected else { throw FleetTools.corrupt }
        }
      }
      sub("matched",resource + " processes")
      let source = query.by == "provider" ? "clients" : "rows"
      try rows(source) { raw in
        var item = fields(raw,resource + " processes depth child count tools direct children written read gpuMsPerSecond")
        item["provider"] = allowed(raw["provider"],Self.providers)
        if source == "rows" { item["processID"] = try processID(raw) }
        if let name = raw["name"] as? String, StorageTool.known(name) { item["name"] = StorageTool.base(name) }
        return item
      }
    case .diagnose:
      add(ResourceCapture.diagnosticCounters + " readErrors")
      sub("monitor","cpuPct memoryBytes writeBps")
      sub("thresholds","cpuPct ramPct writeMBps")
      rows("diagnostics") { raw in
        var info = ObjectMap()
        info["severity"] = state(raw,"severity")
        info["check"] = allowed(raw["check"],["High AI CPU","High AI memory","High AI writes","System thermal state",
          "Rate sampling","Host disk","Process I/O","Process CPU","Sampling","Process monitoring","Unreadable logs",
          "Indexing","Collection","Agents to review","Session tokens increased","Busy signal"])
        return info
      }
    case .incidents,.incidentCosts:
      add("baselineFrom assessed replay active suppressed")
      if query.name == .incidents {
        sub("overhead","from until cpuPercent cpuCores memoryBytes writeBytesPerSecond cpuPercentSamples cpuCoresSamples memoryBytesSamples writeBytesPerSecondSamples")
      }
      let entries = (input["rows"] as? [ObjectMap] ?? []).filter {
        // Dollar-valued incidents require their own grant.
        guard let value = $0["rule"] as? String, let rule = IncidentObservation.Rule(rawValue:value) else { return false }
        return (rule == .cost) == (query.name == .incidentCosts)
      }
      output["rows"] = try entries.prefix(query.limit).map { raw -> ObjectMap in
        var row = fields(raw,"observed baseline samples baselineSamples from until baselineFrom acknowledgedUntil nextNotification")
        row["id"] = try secret(raw["id"],section:"incident")
        row["rule"] = raw["rule"]
        row["unit"] = allowed(raw["unit"],["responses","failures","events","estimated USD / 15 min",
          "% of input","tokens/s","tokens / 15 min","seconds","seconds running","% of machine",
          "bytes","bytes/s","% of installed memory"])
        if query.details, let evidence = raw["evidence"] as? ObjectMap {
          row["evidence"] = try incidentEvidence(evidence)
        }
        for name in ["state","severity","confidence"] { row[name] = state(raw,name) }
        return row
      }
      if output["matches"] == nil { output["matches"] = entries.count }
      if (output["matches"] as? Int ?? 0) > query.limit { output["truncated"] = true }
    case .devices:
      add("sampledAt")
      rows("devices") { raw in
        var item = fields(raw,"availableCounters busyPct vramUsedBytes vramTotalBytes temperatureC powerW")
        item["state"] = state(raw)
        item["source"] = allowed(raw["source"],["IOKit","NVML","amdgpu sysfs"])
        if let workers = raw["workerMemory"] as? ObjectMap {
          var measured = fields(workers,"eligible measured bytes")
          measured["state"] = state(workers)
          item["workerMemory"] = measured
        }
        return item
      }
      if let status = input["adapters"] as? ObjectMap {
        var adapters = ObjectMap()
        for name in ["IOKit","NVML","amdgpu"] { adapters[name] = state(status,name) }
        output["adapters"] = adapters
      }
    case .lab, .compare:
      add("observations remoteExcluded invalid lastIndexed withoutMetadata")
      if query.details { add("binSeconds") }
      output["state"] = state(input)
      if query.name == .compare {
        output["before"] = query.before
        output["after"] = query.after
        output["vary"] = query.modelComparison ? "model" : "runtime"
        add("unmatchedRequests")
      }
      try rows { raw in
        var row = fields(raw,"cold warm completed requests restarts failures contextTokens energyWh firstAt lastAt meanReportedTPS outOfMemory timingConflicts unknownStart weightedDecodeTPS weightedPrefillTPS")
        row["runtime"] = allowed(raw["runtime"],Set(LabEvidence.runtimes))
        row["model"] = try secret(raw["model"],section:"model")
        row["account"] = try secret(raw["source"] ?? raw["account"],section:"account")
        row["modelRevision"] = try secret(raw["modelRevision"],section:"revision")
        if let version = raw["runtimeVersion"] as? String,
           FleetToolQuery.runtimeVersion(version,runtime:row["runtime"] as? String ?? "") {
          row["runtimeVersion"] = version
        }
        row["state"] = allowed(raw["state"],["cold","warm"])
        row["assessment"] = state(raw,"assessment")
        row.merge(fields(raw,"beforeRequests afterRequests assessed excluded")) { _,v in v }
        if query.details { row.merge(try labDetail(raw)) { _,new in new } }
        if let stats = raw["metrics"] as? [String:ObjectMap] {
          var timing = [String:ObjectMap]()
          for name in LabStatistics.guide.compactMap({ $0["key"] }) {
            guard let metric = stats[name] else { continue }
            let keys = "samples p25 p50 p75 p90 p95 p99 durationMS timedTokens weightedTPS"
            if query.name == .compare {
              var item = fields(metric,"medianChangePct")
              item["state"] = state(metric)
              for field in ["before","after"] {
                if let value = metric[field] as? ObjectMap { item[field] = fields(value,keys) }
              }
              timing[name] = item
            } else { timing[name] = fields(metric,keys) }
          }
          row["metrics"] = timing
        }
        return row
      }
    case .financeSettings,.financeValidate:
      add("valid allocations plans bills budgets electricity hardware")
      if query.name == .financeSettings { output.merge(try financeInputs(input)) { _,new in new } }
    case .financeBackups:
      output.merge(try FleetFinanceBackups.checked(input,query:query)) { _,new in new }
    case .analytics, .analyticsCosts, .query, .queryCosts, .models, .finance, .tps:
      if query.pair {
        guard let measures = input["metrics"] as? [String:ObjectMap] else { throw FleetTools.corrupt }
        var metrics = [String:ObjectMap]()
        for each in Report.Values().comparison(with:Report.Values()) {
          if each.key == "usdPerPricedRecord" && query.permission != .costs { continue }
          guard let values = measures[each.key] else { throw FleetTools.corrupt }
          let item = fields(values,"left right delta leftSamples rightSamples")
          guard item.count == 5 else { throw FleetTools.corrupt }
          metrics[each.key] = item
        }
        output["metrics"] = metrics
        output["left"] = query.selections?["--left"]
        output["right"] = query.selections?["--right"]
        output["by"] = query.by
        return output
      }
      var keys = Self.token
      let analytics = query.name == .analytics || query.name == .analyticsCosts
      if analytics { add("offset") }
      if query.comparePeriod { keys += " previous previousKnown previousRequests" }
      if let matches = input["matches"] as? Int, matches > query.limit { output["truncated"] = true }
      if query.name == .finance {
        if let month = input["month"] as? String, month.utf8.count == 7,
           month.range(of:#"\A20[0-9]{2}-(0[1-9]|1[0-2])\z"#,options:.regularExpression) != nil {
          output["month"] = month
        }
        keys += " " + Self.costs
        sub("observed","billedUSD entries")
        sub("other",keys)
        output.merge(try finance(input)) { _,new in new }
      } else if query.name == .tps {
        add("observedTPS")
        keys += " observedTPS meanReportedTPS reportedSamples decodeTPS decodeSamples prefillTPS prefillSamples"
      } else if query.name == .query || query.name == .models || query.name == .queryCosts {
        keys += " " + Self.model + " " + Report.extras.flatMap { [$0,$0+"Known"] }.joined(separator:" ")
        if query.name == .queryCosts { keys += " " + Self.costs }
      }
      if let total = input["overall"] as? ObjectMap {
        output["overall"] = analytics ? try bucket(total) : fields(total,keys)
      }
      sub("comparison","from until")
      try rows { raw in
        var item = analytics ? try bucket(raw) : fields(raw,keys)
        if query.details && !analytics { item.merge(try detail(raw)) { _,new in new } }
        let dimension = query.by ?? "account-model"
        if analytics && raw["unassigned"] as? Bool == true {
          item["unassigned"] = true
        } else if query.by == "all" {
          item["key"] = "All"
        } else if let label = raw["key"] as? String, intervalLabel(label) {
          item["key"] = label
        } else if query.by == "provider", let provider = allowed(raw["key"],Self.providers) {
          item["key"] = provider
        } else {
          item["key"] = try secret(raw["key"],section:dimension)
        }
        if analytics { item["agentKind"] = allowed(raw["agentKind"],["helper","direct","unassigned"]) }
        return item
      }
    case .settings:
      add("pollSeconds suspended sources enabledSources includeChildren")
      sub("thresholds","cpuPct ramPct writeMBps")
    case .index, .indexPreview, .indexVerify:
      add("exists currentVersion targetVersion generation migrationRequired backupBeforeMigration")
      output["integrity"] = state(input,"integrity")
      if query.name == .index { try FleetArchiveAction.backups(input,key:key,into:&output) }
    case .local: add("configured readable")
    case .accounts:
      var accounts = Set<String>()
      try rows("accounts") { raw in
        var row = fields(raw,Self.token+" detected linked busy")
        row["account"] = try secret(raw["account"],section:"account")
        row["provider"] = allowed(raw["provider"],["claude","codex"])
        if query.selections?["--models"] != nil {
          row["models"] = try models(raw["models"],dimension:"model",counts:true)
        }
        if let windows = raw["windows"] as? [ObjectMap] {
          if quotaPace {
            guard let account = row["account"] as? String, FleetID.valid(account),
                  accounts.insert(account).inserted,
                  query.selections?["--account"].map({ $0 == account }) != false,
                  query.selections?["--provider"].map({ $0 == row["provider"] as? String }) != false else {
              throw FleetTools.corrupt
            }
          }
          var seen = Set<Int>()
          row["windows"] = try windows.prefix(2).map { entry -> ObjectMap in
            var window = fields(entry,"minutes observed reset usedPct remainingPct")
            window["state"] = state(entry)
            if quotaPace {
              guard let minutes = window["minutes"] as? Int, QuotaPolicy.windows.contains(minutes),
                    seen.insert(minutes).inserted else { throw FleetTools.corrupt }
              try attachPace(entry,to:&window)
            }
            return window
          }
        }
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
      let calendar = query.selections?["--calendar"] != nil
      let names = calendar ? ["Today","Week","Month","All"] : ["Today","7 days","All recorded"]
      var counts = [[String:Int]]()
      try rows("periods") { raw in
        var row = fields(raw,Self.token + " longPrompts longInput longCached longOutput")
        guard counts.count < names.count, raw["period"] as? String == names[counts.count] else { throw FleetTools.corrupt }
        row["period"] = names[counts.count]
        var values = [String:Int]()
        for key in Savings.promptFields {
          guard let value = row[key] as? Int, (0...1_000_000_000_000_000).contains(value) else { throw FleetTools.corrupt }
          values[key] = value
        }
        guard row["total"] as? Int == values["input"]! + values["cached"]! + values["output"]! else { throw FleetTools.corrupt }
        counts.append(values)
        if let prices = raw["cost"] as? ObjectMap { row["cost"] = prices.filter { price,value in
          guard ClaudePrice.list.contains(where:{ $0.name == price }), let n = value as? NSNumber,
                !isBoolean(n), n.doubleValue.isFinite, n.doubleValue >= 0 else { return false }
          return true
        } }
        return row
      }
      guard Savings.validPeriods(counts,calendar:calendar) else { throw FleetTools.corrupt }
    case .prices:
      add("perTokens catalogAt")
      if let priceRows = input["rates"] as? [String:[Double]], key != nil {
        let offset = query.selections?["--offset"].flatMap(Int.init) ?? 0
        let names = try priceRows.keys.filter { name in
          guard let selected = query.selections?["--model"] else { return true }
          return try secret(name,section:"model") == selected
        }.sorted()
        output["truncated"] = offset > 0 || names.count > query.limit
        let revisions = input["versionByModel"] as? [String:String] ?? [:]
        let overrides = Set(input["overrides"] as? [String] ?? [])
        if query.details {
          output["revisionCount"] = (input["revisions"] as? [String] ?? []).count
          output["overrideCount"] = overrides.count
          output["unpricedCount"] = (input["unpriced"] as? [String] ?? []).count
        }
        output["offset"] = offset
        output["matches"] = names.count
        output["rows"] = try names.dropFirst(offset).prefix(query.limit).compactMap { name -> ObjectMap? in
          guard let values = priceRows[name], values.count == 8, let id = try secret(name,section:"model") else { return nil }
          var row:ObjectMap = ["model":id,"rates":values]
          if query.details {
            row["origin"] = revisions[name] == "legacy" ? "override" : revisions[name] != nil ? "dated" : "built-in"
          }
          return row
        }
      } else {
        add("offset")
        if query.details { add("revisionCount overrideCount unpricedCount") }
        try rows { raw in
          guard let values = raw["rates"] as? [Double], values.count == 8, values.allSatisfy(\.isFinite),
                let id = try secret(raw["model"],section:"model") else { throw FleetTools.corrupt }
          var row:ObjectMap = ["model":id,"rates":values]
          if query.details {
            row["origin"] = allowed(raw["origin"],["built-in","dated","override"])
          }
          return row
        }
      }
      if query.details { output["fields"] = PriceBook.fields }
    default: throw FleetTools.invalid
    }
    if let by = query.by { output["by"] = by }
    if let metric = query.metric { output["metric"] = metric }
    return output
  }
}
