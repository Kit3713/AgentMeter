import Foundation

/// The wire carries an enumerated tool and validated options. It never carries
/// user-supplied command lines, file paths, endpoints or credentials.
struct FleetToolQuery: Codable, Equatable {
  enum Name:String, Codable, CaseIterable {
    case storage, writers = "storage writers", health = "storage health", footprint = "storage footprint"
    case folders = "storage folders", budget = "storage budget"
    case summary, agents, tree, history, tokens, quotas, analytics, query, models, tps, timers
    case impact, disk, diagnose, doctor, incidents, lab, finance, savings, prices
    case sources, accounts, settings, index = "index status", local
    case brief, alerts, resets, claude, helpers
    case impactLive = "impact live", diskLive = "disk live"
    case indexPreview = "index preview", indexVerify = "index verify"
    case devices = "lab devices", compare = "lab compare"
    case financeSettings = "finance settings", financeValidate = "finance validate", financeBackups = "finance backups"
    case analyticsCosts = "analytics costs", queryCosts = "query costs"
    case incidentCosts = "incidents costs"

    var permission:FleetCapability {
      switch self {
      case .timers: return .timers
      case .storage, .writers, .health, .footprint, .folders, .budget: return .storage
      case .finance, .savings, .prices, .financeSettings, .financeValidate, .financeBackups,
           .analyticsCosts, .queryCosts, .incidentCosts: return .costs
      default: return .insights
      }
    }
    var titles:(area:String,page:String,title:String,description:String) {
      switch self {
      case .doctor: return ("Diagnostics","Overview","Developer diagnostics","Versions, host capabilities and collector coverage. Use doctor --privacy for a separate AI app and activity review.")
      case .summary: return ("Activity","Agents","Activity","Busy sessions, recent activity and pace from the latest snapshot.")
      case .brief: return ("Activity","Agents","Workload overview","CPU, memory and busiest linked writers from a fresh dashboard sample.")
      case .helpers: return ("Activity","Execution tree","Helper usage","Claude helper and unattributed usage today under anonymous group IDs.")
      case .alerts: return ("Diagnostics","Overview","Activity warnings","Counts of threshold alerts and missing source observations.")
      case .resets: return ("Usage","Quotas","Upcoming resets","Only fresh windows with known reset times.")
      case .claude: return ("Usage","Quotas","Claude usage","All enabled Claude accounts and recorded primary quota windows.")
      case .agents: return ("Activity","Agents","Sessions","Recent, running, waiting or flagged sessions with masked identities.")
      case .timers: return ("Activity","Agents","Timers",FleetToolTimers.limited)
      case .tree: return ("Activity","Execution tree","Execution tree","Direct usage and inclusive rollups for sessions, helpers and processes.")
      case .history: return ("Usage","History","History","Recorded token totals in time buckets.")
      case .tokens: return ("Usage","History","Token mix","Fresh, cached and output tokens for the current day and week.")
      case .quotas: return ("Usage","Quotas","Quota windows","Remaining allowance, reset times and pace from recorded readings when available.")
      case .analytics: return ("Usage","Analytics","Historical analytics","Compare the selected metric to the preceding equal period.")
      case .query: return ("Usage","Analytics","Usage breakdown","Indexed counters grouped by provider, model, account or time.")
      case .models: return ("Usage","Analytics","Model profiles","Current-day usage and latency by masked model.")
      case .tps: return ("Usage","Analytics","Throughput","Output rates in the last complete minute, with reporting counts.")
      case .impact: return ("Performance","Performance","Performance","CPU, memory, I/O and energy across the recorded interval.")
      case .impactLive: return ("Performance","Performance","Live resources","Host CPU, memory, disk and available power readings alongside linked AI processes.")
      case .diskLive: return ("Storage","Live I/O","Live writers","Current process or provider counters, ranked by writes or transfers.")
      case .storage: return ("Storage","Overview","Storage","Host writes, AI-related I/O, measured tool data and saved drive checks.")
      case .writers: return ("Storage","Overview","Write attribution","Trace build chains and compare agent and descendant writes.")
      case .health: return ("Storage","Overview","Drive health","Previously collected health readings and capacity. No drive probe.")
      case .footprint: return ("Storage","Overview","AI tool folders","Last measured tool allocation and changes. No directory scan.")
      case .folders: return ("Storage","Overview","Build folders","Saved development folder sizes and growth. Folder names stay private.")
      case .budget: return ("Storage","Overview","Write budget","Seven-day write threshold and observed totals.")
      case .disk: return ("Storage","Live I/O","Disk I/O","Archived workload and whole-host disk counters with gaps.")
      case .diagnose: return ("Diagnostics","Overview","Diagnostics","Saved health indicators and AgentMeter overhead.")
      case .incidents: return ("Diagnostics","Incidents","Incidents","Local replay of measured issues and their baselines.")
      case .incidentCosts: return ("Diagnostics","Incidents","Cost incidents","Estimated API cost spikes and their measured baseline.")
      case .lab: return ("Local AI","Model lab","Model lab","Local request timing, throughput and failures with model labels hidden.")
      case .devices: return ("Local AI","Model lab","Device sensors","Read GPU sensors just once on a live request. No inference or system changes.")
      case .compare: return ("Local AI","Model lab","Compare builds","Compare runtime versions or model revisions on matching hardware and settings.")
      case .finance: return ("Usage","Costs","Costs","API estimates, unpriced coverage, bills, subscriptions and budgets.")
      case .financeSettings: return ("Usage","Costs","Cost settings","Counts of configured plans, bills, budgets and allocations.")
      case .financeValidate: return ("Usage","Costs","Validate costs","Check the consistency of current finance settings and rates.")
      case .financeBackups: return ("Usage","Costs","Cost backups","Timestamps and sizes of local settings and price history backups. Files remain on the reporter.")
      case .analyticsCosts: return ("Usage","Analytics","Cost analytics","Compare API equivalents in millionths of a US dollar.")
      case .queryCosts: return ("Usage","Analytics","Cost breakdown","Rank usage by measured API equivalent in millionths of a US dollar.")
      case .savings: return ("Local AI","Overview","Local comparison","Cached local token equivalents at reference prices.")
      case .prices: return ("Usage","Costs","Price catalog","Recorded model rates under masked model labels.")
      case .sources: return ("Settings","Settings","Usage sources","Configured source availability without private names or paths.")
      case .accounts: return ("Settings","Settings","Account usage","Account usage, quota coverage and pace with masked identities.")
      case .settings: return ("Settings","Settings","Settings","Local monitoring limits and collection settings.")
      case .index: return ("Diagnostics","Overview","Archive status","Schema, generation, migration and archive coverage.")
      case .indexPreview: return ("Diagnostics","Overview","Migration preview","Check whether opening the current archive for writing would require migration.")
      case .indexVerify: return ("Diagnostics","Overview","Check archive integrity","Read-only database verification. Large archives can take time.")
      case .local: return ("Local AI","Overview","Local AI setup","Whether a local usage feed is configured and readable.")
      }
    }
    var period: Bool {
      [.storage,.writers,.folders,.impact,.disk,.analytics,.query,.tree,.lab,.compare,.analyticsCosts,.queryCosts].contains(self)
    }
    var groups:[String] {
      switch self {
      case .writers: return ["chain","run","category","tool","provider","folder","session","job"]
      case .analytics, .analyticsCosts: return ["provider"] + AnalyticsQuery.groups.filter { $0 != "machine" && $0 != "provider" }
      case .query, .queryCosts: return ["provider"] + Report.groups.filter { $0 != "provider" }
      case .impactLive,.diskLive: return ["process","provider","tree"]
      case .finance: return ["provider","account","model","project","task","agent","session"]
      case .agents: return ["recent","running","waiting","attention"]
      case .history: return ["1d","1h","15m","5m","1m"]
      case .quotas: return ["all","5h","7d"]
      default: return []
      }
    }
    var metrics:[String] {
      if self == .analyticsCosts || self == .queryCosts { return ["api-microusd"] }
      guard self == .analytics || self == .query else { return [] }
      return Report.metrics.filter { $0 != "api-microusd" } + (self == .analytics ? ["span-seconds"] : [])
    }
    var catalog:ObjectMap {
      let t = titles
      var switchPermissions = [String:[String]]()
      if self == .finance { switchPermissions["--plan-windows"] = FleetToolQuery.planPermissions.map(\.rawValue) }
      if self == .timers { switchPermissions["--details"] = FleetToolQuery.timerPermissions.map(\.rawValue) }
      return ["name":rawValue,"title":t.title,"area":t.area,"page":t.page,"permission":permission.rawValue,
              "description":t.description,"range":period,"groups":groups,"metrics":metrics,"pairs":self == .compare,
              "filters":filterOptions,"switches":switches,"bounds":bounds,"timeZone":timeZone,
              "csv":FleetToolCSV.supports(self),
              "liveOnlySwitches":liveOnlySwitches,"unavailableSwitches":[String:String](),
              "switchPermissions":switchPermissions,
              "limited":[Self.storage,.writers,.agents,.tree,.history,.tokens,.quotas,.analytics,.query,.models,.timers,
                         .tps,.incidents,.lab,.finance,.prices,.sources,.accounts,.resets,.helpers,.impactLive,
                         .diskLive,.compare,.analyticsCosts,.queryCosts,.incidentCosts,.financeBackups,.alerts].contains(self),
              "displayType":self == .storage ? "storage" : self == .writers ? "writers" : "table",
              "arguments":rawValue.split(separator:" ").map(String.init)]
    }
  }

  let name:Name
  var since:String?
  var until:Int?
  var by:String?
  var filterBy:String?
  var filter:String?
  var limit:Int = 20
  var metric:String?
  var month:String?
  var before:String?
  var after:String?
  var selections:[String:String]?
  // Only the controller's foreground wait can request this one-shot
  // eligibility check. Ordinary reads and saved views omit the field.
  var quotaWait:Bool?
  var supportsResourceScope:Bool { name == .impactLive || name == .diskLive || name == .impact }
  var supportsEnergyBudget:Bool { name == .finance || name == .financeSettings }
  var permission:FleetCapability { name.permission }

  init(name:Name) {
    self.name = name
    if name.period { since = name == .tree ? "1h" : "7d" }
    by = name.groups.first
    metric = name.metrics.first
  }

  init(_ options:FleetControlCommand.Options, now:Int) throws {
    let args = options.positional
    guard args.count == 2 || args.count == 3,
          let name = Name(rawValue:args.dropFirst().joined(separator:" ")) else { throw FleetTools.invalid }
    let supported = name.selectorNames
    let base:Set<String> = ["--source","--expected-id","--since","--until","--by","--limit",
                            "--filter-by","--filter","--metric","--month","--before","--after"]
    try options.check(args.count,base.union(supported))
    self.init(name:name)
    let values = options.values
    if let raw = values["--until"] {
      guard let t = Int(raw), String(t) == raw else { throw FleetTools.invalid }
      until = t
    }
    since = values["--since"] ?? (values["--at"] == nil ? since : nil)
    by = values["--by"] ?? by
    limit = try options.limit(100,default:20)
    filterBy = values["--filter-by"]
    filter = values["--filter"]
    metric = values["--metric"] ?? metric
    month = values["--month"]
    before = values["--before"]
    after = values["--after"]
    let chosen = values.filter { supported.contains($0.key) }
    if !chosen.isEmpty { selections = chosen }
    guard valid(at:now) else { throw FleetTools.invalid }
  }

  func interval(at now:Int) -> Range<Int>? {
    guard let since, now > 0, now <= 4_102_444_800 else { return nil }
    let end = until ?? now+1
    guard end > 0 && end <= now+1 else { return nil }
    let start:Int
    if let raw = Int(since), String(raw) == since { start = raw }
    else if let last = since.last, let scale = ["h":3600,"d":86400,"m":60][String(last)],
            let count = Int(since.dropLast()), (1...129600).contains(count), String(count) == since.dropLast() {
      start = end - count * scale
    } else { return nil }
    guard start > 0, start < end, end-start <= 90*86400 else { return nil }
    return start..<end
  }

  func valid(at now:Int) -> Bool {
    if let quotaWait {
      guard quotaWait, name == .quotas, limit == 1, by == "5h" || by == "7d",
            selections?.count == 2, selections?["--latest"] == "",
            selections?["--account"].map(FleetID.valid) == true else { return false }
    }
    let ranged = name.period && selections?["--at"] == nil
    guard (1...4_102_444_800).contains(now), (1...100).contains(limit),
          ranged ? interval(at:now) != nil : since == nil && until == nil,
          by.map(name.groups.contains) ?? name.groups.isEmpty,
          metric.map(name.metrics.contains) ?? name.metrics.isEmpty else { return false }
    if let month {
      guard name == .finance, month.utf8.count == 7,
            month.range(of:#"\A20[0-9]{2}-(0[1-9]|1[0-2])\z"#,options:.regularExpression) != nil else { return false }
    }
    guard validSelections(at:now) else { return false }
    if name == .compare {
      guard let before, let after, before != after else { return false }
      for value in [before,after] {
        let valid = modelComparison ? FleetID.valid(value) : Self.runtimeVersion(value,runtime:selections?["--runtime"])
        guard valid else { return false }
      }
    } else if before != nil || after != nil { return false }
    if filterBy != nil || filter != nil {
      guard name == .writers, let filterBy, name.groups.contains(filterBy), let filter,
            Self.validFilter(filter) else { return false }
    }
    return true
  }

  static func validFilter(_ value:String) -> Bool {
    value.utf8.count == 16 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }
}

enum FleetTools {
  typealias Options = FleetControlCommand.Options
  static let invalid = EngineFailure("Unknown Fleet tool or unsupported option. Use manage tools to list allowed reports.")
  static let cacheMiss = EngineFailure("No authorized snapshot matches this enrollment and query. Check access and use --source live.",2)
  static let corrupt = EngineFailure("The selected machine returned an incompatible report. Check its version and identity.",2)
  static let sampleRequirement = "One-shot sampling needs a native macOS or Linux CLI reporter. To inspect the latest Windows collector reading, clear --sample."
  static let seriesRequirement = "Archive charts require AgentMeter 0.8.1 or later. Clear Details to read the period totals."
  static let explanationRequirement = "Explain change requires AgentMeter 0.9.0 or later on the selected machine. Clear Explain change to read its quota windows."
  static let timerRequirement = "Timer reports require AgentMeter 0.9.0 or later on the selected machine."
  static let doctorRequirement = "Developer diagnostics require AgentMeter 0.9.0 or later on the selected machine."
  static func supportsPrivacy(_ release:String?) -> Bool {
    guard let release,FleetID.validVersion(release),let order = ReleaseVersion.compare(release,"0.9.2") else { return false }
    return order >= 0
  }
  static func supports090(_ release:String?) -> Bool {
    guard let release, FleetID.validVersion(release) else { return false }
    return release.compare("0.9.0",options:.numeric) != .orderedAscending
  }
  static let wholeSamplesRequirement = "Filtering out overlapping readings requires an AgentMeter 0.8.1 or newer reporter."
  static func supportsSeries(_ release:String?) -> Bool {
    guard let release, FleetID.validVersion(release) else { return false }
    return release.compare("0.8.1",options:.numeric) != .orderedAscending
  }

  static var unsupported:[ObjectMap] {
    func row(_ name:String,_ area:String,_ page:String,_ reason:String) -> ObjectMap {
      ["name":name,"area":area,"page":page,"reason":reason]
    }
    return [
      row("Live provider check","Usage","Quotas","Credentials, provider sign-in and terminal checks stay on the reporting machine."),
      row("Version catalog refresh","Diagnostics","Overview","Use Update Center or update --all --refresh on this viewer to check public versions. The selected reporter supplies installed versions only."),
      row("Update display preferences","Diagnostics","Overview","Set aside a release for one computer and version on this viewer. Restore it in Update Center. This does not change the reporter."),
      row("Software installation","Diagnostics","Overview","AgentMeter installation needs local review or an approved Linux CLI slot. A separate administrator can review supported tool updaters with insights and tool-updates on 0.9.3 or later."),
      row("Display accessibility","Settings","Settings","Your display and accessibility settings apply to both local and selected-machine views. They stay on your computer and are never sent to other machines."),
      row("Diagnostic sample","Diagnostics","Overview",sampleRequirement),
      row("Private alert review","Security & Privacy","Security & Privacy","Select a direct reporter in Fleet Connect. Human verification, administrator enrollment and a separate expiring recipient approval are required. On a CLI-only host use manage approve-alerts and fleet watch --private-alerts. Ordinary reports never carry private notices."),
      row("Private labels","Activity","Agents","Raw labels, free-text searches, account names and model substrings stay on the reporter. Select exact opaque IDs to narrow a managed report."),
      row("Inspection size","Usage","Analytics","Inspect up to 90 days and 100 rows per request. For hourly storage buckets use up to 31 days. Reduce the row limit or range if a detailed report exceeds 256 KiB."),
      row("Discovery","Fleet","Machines","Discover nearby machines on the controller’s own network. A reporter cannot discover additional targets."),
      row("Working directory consent","Storage","Overview","Select watched directories and authorize working-directory matching on the reporting machine."),
      row("Saved analytics views","Usage","Analytics","The controller can save its own managed views. The reporter’s local filters and saved view names remain private."),
      row("Local AI source","Local AI","Overview","Select or disconnect the watched directory on the machine that owns it."),
      row("Archive watch","Usage","History","Start a long-running collector on the reporting machine. A controller can separately request one bounded index update with permission."),
      row("Phone pairing and status line","Settings","Settings","Pairing and terminal integration use the reporting owner’s local session."),
      row("Archive files","Usage","History","An approved restore can select a verified backup on the target. Importing a file from another location and repairing a damaged archive require local access."),
      row("Finance files","Usage","Costs","An administrator can review a restore from the target’s eligible backups. Importing a file from another location or reviewing its contents requires local access."),
      row("Edit account folders","Settings","Settings","Account changes, file paths and sign-in details stay on the reporting machine."),
      row("Import local drive files","Storage","Overview","Choose SMART files locally. Fleet operators can measure approved folders and request drive checks through Management."),
      row("Run inference","Local AI","Model lab","A report grant cannot start a benchmark, load a model or call a provider."),
      row("Nested Fleet queries","Fleet","Management","A tool can read only the selected installation. It cannot forward a request."),
      row("Source logs","Usage","History","The controller can export supported report tables. Reviewing or editing original provider logs requires access on the machine that owns them.")
    ]
  }

  /// Keep the installation, local enrollment and direct report bound together,
  /// even on a cache hit. If the reporter goes offline an unexpired snapshot
  /// stays readable. Replacing the machine at that name invalidates access.
  struct Binding {
    let actor:String, target:String, revision:String, alias:String
    let device:FleetDevice, peer:FleetPeer
    let report:MachineReport?

    init(_ name:String, expected:String?) throws {
      let key = name.lowercased()
      guard MachineReport.validName(key), let policy = try FleetPolicy.load(), let owner = policy.publicID,
            let enrolled = policy.devices[key], !enrolled.revoked,
            expected.map({ $0 == enrolled.machineID }) != false,
            let direct = FleetHub.list().first(where: { $0.id == key && $0.hub != true }) else {
        throw FleetOperator.unavailable
      }
      let row = MachineReport.read(FleetHub.file(direct))
      if let row {
        guard row.machineID == enrolled.machineID, row.id == direct.id, policy.accepts(row),
              (row.platform == "Windows") == direct.windows else { throw FleetOperator.unavailable }
      }
      actor = owner
      target = enrolled.machineID
      revision = enrolled.revision
      alias = key
      device = enrolled
      peer = direct
      report = row
    }
    var needsUpdate:Bool {
      guard let release = report?.agentMeterVersion, FleetID.validVersion(release) else { return false }
      let parts = release.split(separator:".")
      guard parts.count >= 3, let major = Int(parts[0]), let minor = Int(parts[1]) else { return false }
      return major == 0 && minor < 8
    }
    func live(_ now:Int) -> Bool { !needsUpdate && report?.fresh(now) == true && !FleetHub.paused(peer) }
  }

  static func catalog(_ options:Options,now:Int) throws -> ObjectMap {
    let name = options.positional.first
    try options.check(name == nil ? 0 : 1)
    let binding = name.flatMap { try? Binding($0,expected:nil) }
    let seen = try binding.map { try FleetToolCache.access($0,now:now) } ?? [:]
    let route = binding?.live(now) == true
    let tools = FleetToolQuery.Name.allCases.map { entry -> ObjectMap in
      var row = entry.catalog
      if entry == .doctor { row["privacyPermissions"] = FleetInspection.privacyScopes }
      if entry.liveOnlySwitches.contains("--sample"), binding?.peer.windows == true {
        row["unavailableSwitches"] = ["--sample":sampleRequirement]
      }
      if (entry == .impact || entry == .disk), let binding, !supportsSeries(binding.report?.agentMeterVersion) {
        row["unavailableSwitches"] = ["--details":seriesRequirement]
      }
      if entry == .writers, let binding, !supportsSeries(binding.report?.agentMeterVersion) {
        row["unavailableSwitches"] = ["--whole-samples":wholeSamplesRequirement]
      }
      if entry == .quotas, let binding, !supports090(binding.report?.agentMeterVersion) {
        row["unavailableSwitches"] = ["--explain":explanationRequirement]
      }
      row["access"] = name != nil && binding == nil ? "blocked" : "unknown"
      if let latest = seen[entry.permission] {
        row["access"] = latest.state
        row["expiresAt"] = latest.expiry
      }
      if entry == .timers || entry == .doctor, let binding, !supports090(binding.report?.agentMeterVersion) {
        let reason = entry == .timers ? timerRequirement : doctorRequirement
        if seen[entry.permission]?.state != "authorized" { row["access"] = "blocked" }
        row["description"] = reason
        row["unsupportedReason"] = reason
      }
      return row
    }
    let reason = binding?.needsUpdate == true ? "This reporter predates managed tools. Update the reporter to AgentMeter 0.8.0 or later." :
      name == nil ? "Choose an enrolled direct machine to inspect its reports." : binding == nil
      ? "An active direct enrollment with a verified installation ID is required." : route
      ? "The target checks its current grant on each live request."
      : "A fresh direct report is required for live inspection. Unexpired snapshots can still be read."
    let supportsCurrent = supports090(binding?.report?.agentMeterVersion)
    let operations = FleetChange.Operation.allCases.map { op -> ObjectMap in
      var row:ObjectMap = ["name":op.rawValue,"required":op.scope.rawValue,
       "requiresAll":op.requiresAll,"requiresForCosts":op.requiresForCosts,
       "description":FleetChange(operation:op).description,
       "eligibleRole":binding?.device.role.maximum.contains(op.scope) ?? false,"requiresPreview":true]
      if op.scope == .timerControl { row["requiresForConditions"] = ["insights"] }
      if op == .updateTool {
        row["requiresInventory"] = "doctor"
        row["minimumVersion"] = "0.9.3"
        row["automaticRecovery"] = false
        let ids:[String]
        if let binding, binding.device.role == .administrator, route, seen[.insights]?.state == "authorized" {
          ids = FleetToolUpgrade.availableTools(machine:binding.target,now:now)
        } else { ids = [] }
        row["available"] = !ids.isEmpty
        row["toolIDs"] = ids
        if let binding, !FleetToolUpgrade.supports(binding.report?.agentMeterVersion) {
          row["eligibleRole"] = false
          row["unsupportedReason"] = FleetToolUpgrade.requirement
        }
      }
      if binding != nil, !supportsCurrent,
         op.scope == .timerControl || [.kWhBudget,.electricityBudget,.localBudget,.powerCalibration].contains(op) {
        let reason = "This operation requires AgentMeter 0.9.0 or later on the selected machine."
        row["eligibleRole"] = false
        row["unsupportedReason"] = reason
        row["description"] = reason
      }
      return row
    }
    return ["tools":tools,"unsupported":unsupported,"actions":operations,"asOf":now,"reason":reason,"controlRoute":route,
            "quotaRevision":FleetQuotaFreshness.revision(binding?.report,at:now),
            "enrolled":binding != nil,"host":binding?.alias ?? name ?? "",
            "machineID":binding?.target as Any? ?? NSNull()]
  }

  static func inspect(_ options:Options,now:Int,includePrivacy:Bool = false,inspectAgy:Bool = false,
                      transport:FleetExchange.Transport = FleetExchange.send) throws -> ObjectMap {
    let query = try FleetToolQuery(options,now:now)
    let source = options.values["--source"] ?? "cached"
    guard source == "live" || source == "cached" else { throw invalid }
    let binding = try Binding(options.positional[0],expected:options.values["--expected-id"])
    return try FleetToolCSV.response(options,query:query) {
      try inspect(binding,query:query,source:source,now:now,includePrivacy:includePrivacy,inspectAgy:inspectAgy,transport:transport)
    }
  }

  static func inspect(_ binding:Binding,query:FleetToolQuery,source:String,now:Int,includePrivacy:Bool = false,inspectAgy:Bool = false,
                      transport:FleetExchange.Transport = FleetExchange.send) throws -> ObjectMap {
    guard !includePrivacy || query.name == .doctor,
          !inspectAgy || (!includePrivacy && query.name == .doctor && source == "live"),
          query.valid(at:now), source == "live" || source == "cached" else { throw invalid }
    guard query.quotaWait == nil || source == "live" else { throw invalid }
    let latest = try Binding(binding.alias,expected:binding.target)
    guard latest.device == binding.device, latest.actor == binding.actor,
          latest.revision == binding.revision else { throw FleetOperator.changed }
    guard query.allowed(for:binding.device.role) else { throw FleetOperator.denied }
    if query.liveOnly {
      guard source == "live" else {
        throw EngineFailure(query.planWindows ? "Plan windows require --source live, costs and insights. The report is not cached." :
          "One-shot sampling requires --source live. The sample is not cached.",2)
      }
      if query.nativeSample && binding.peer.windows { throw EngineFailure(sampleRequirement,2) }
    }
    if source == "cached" {
      let page = try FleetToolCache.read(binding,query:query,now:now)
      let current = try Binding(binding.alias,expected:binding.target)
      guard current.actor == binding.actor, current.revision == binding.revision else { throw cacheMiss }
      return try page.result(binding:current,source:source,now:now,includePrivacy:includePrivacy)
    }
    guard !latest.needsUpdate else { throw EngineFailure("Update the reporter to AgentMeter 0.8.0 or later for live tool access.",2) }
    if query.name == .timers, !supports090(latest.report?.agentMeterVersion) { throw EngineFailure(timerRequirement,2) }
    if query.name == .doctor, !supports090(latest.report?.agentMeterVersion) { throw EngineFailure(doctorRequirement,2) }
    if query.explainQuota, !supports090(latest.report?.agentMeterVersion) {
      throw EngineFailure(explanationRequirement,2)
    }
    if (query.name == .impact || query.name == .disk), query.details,
       !supportsSeries(latest.report?.agentMeterVersion) { throw EngineFailure(seriesRequirement,2) }
    if query.wholeSamples, !supportsSeries(latest.report?.agentMeterVersion) {
      throw EngineFailure(wholeSamplesRequirement,2)
    }
    // A delayed success must not arrive after a verified refusal on the
    // same controller. Serialize live inspections per target only. No
    // enrollment or policy lease is held while waiting for a peer.
    let lock = support.appendingPathComponent("fleet-inspect-" + binding.target)
    var acquired = false
    do {
      return try IndexLease.withLock(lock) {
        acquired = true
        return try inspectLive(latest,query:query,now:now,includePrivacy:includePrivacy,inspectAgy:inspectAgy,transport:transport)
      }
    } catch where !acquired {
      throw EngineFailure("Could not reserve a live report for this machine. Check for another inspection and retry.",2)
    }
  }

  private static func inspectLive(_ binding:Binding,query:FleetToolQuery,now:Int,includePrivacy:Bool,inspectAgy:Bool,
                                  transport:FleetExchange.Transport) throws -> ObjectMap {
    let destination = try FleetExchange.Destination(binding.alias,now:now,mutation:false)
    guard destination.device == binding.device, destination.actor == binding.actor else { throw FleetOperator.changed }
    let updates = query.name == .doctor && binding.device.role == .administrator &&
      FleetToolUpgrade.supports(binding.report?.agentMeterVersion)
    let packet = FleetRequest(kind:.inspect,id:FleetID.make(),actor:binding.actor,target:binding.target,at:now,
                              tool:query,inspectionFormat:.expanded,quotaPace:query.supportsQuotaPace ? true : nil,
                              quotaHours:query.supportsQuotaHours ? true : nil,
                              resourceScope:query.supportsResourceScope ? true : nil,
                              retainedStorage:query.supportsRetainedStorage ? true : nil,
                              energyBudget:query.supportsEnergyBudget ? true : nil,
                              aiPrivacy:includePrivacy && supportsPrivacy(binding.report?.agentMeterVersion) ? true:nil,
                              reviewCategories:includePrivacy && supportsPrivacy(binding.report?.agentMeterVersion) ? true:nil,
                              toolUpdates:updates ? true:nil,
                              inspectAgy:updates && inspectAgy && binding.report?.platform == "macOS" ? true:nil)
    let journal = try FleetJournal()
    let start = ProcessInfo.processInfo.systemUptime
    let operation = packet.aiPrivacy == true ? "ai-privacy" : query.permission.rawValue
    try journal.audit(operation,"requested",actor:binding.actor,target:binding.target,
                      request:packet.id,now:now)
    do {
      let response = try transport(binding.device.channel,packet)
      let finish = now+Int((ProcessInfo.processInfo.systemUptime-start).rounded(.up))
      guard finish >= now, finish <= now+60 else { throw FleetOperator.unavailable }
      if response.refusedTool(packet,now:finish) {
        try FleetToolCache.withdraw(binding,permission:query.combinedScopes == nil ? query.permission : nil,now:finish)
        if query.planWindows {
          throw EngineFailure("Plan windows require active costs and insights permissions on the selected machine.",2)
        }
        if query.timerDetails {
          throw EngineFailure("Conditional watchdogs require both timers and insights access on the selected machine.",2)
        }
        throw FleetOperator.denied
      }
      guard response.matches(packet,now:finish), let page = response.inspection else {
        throw EngineFailure("Fleet tool response does not match the request, identities or grant lifetime.",2)
      }
      guard page.platform == binding.report?.platform else {
        throw EngineFailure("Fleet tool platform differs from the enrolled reporter.",2)
      }
      try destination.checkBinding(now:finish,mutation:false)
      if let issue = page.unavailable {
        try IndexLease.withLock(FleetPolicy.file) {
          try destination.checkBinding(now:finish,mutation:false)
          try FleetToolCache.save(binding,page:page,now:finish)
        }
        throw issue.error
      }
      let result = try page.result(binding:binding,source:"live",now:finish,includePrivacy:includePrivacy)
      try IndexLease.withLock(FleetPolicy.file) {
        try destination.checkBinding(now:finish,mutation:false)
        try FleetToolCache.save(binding,page:page,now:finish)
        try journal.audit(operation,packet.aiPrivacy == true && page.aiPrivacy != true ? "basic-only":"received",actor:binding.actor,target:binding.target,
                          request:packet.id,now:finish)
      }
      return result
    } catch {
      try? journal.audit(operation,"unavailable",actor:binding.actor,target:binding.target,
                         request:packet.id,now:now)
      throw error
    }
  }
}
