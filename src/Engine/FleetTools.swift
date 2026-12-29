import Foundation

/// The wire carries an enumerated tool and typed options. It never carries
/// user-supplied command lines, file paths, flags, endpoints or credentials.
struct FleetToolQuery: Codable, Equatable {
  enum Name:String, Codable, CaseIterable {
    case storage, writers = "storage writers", health = "storage health", footprint = "storage footprint"
    case folders = "storage folders", budget = "storage budget"
    case summary, agents, tree, history, tokens, quotas, analytics, query, models, tps
    case impact, disk, diagnose, incidents, lab, finance, savings, prices
    case sources, accounts, settings, index = "index status", local

    var permission:FleetCapability {
      switch self {
      case .storage, .writers, .health, .footprint, .folders, .budget: return .storage
      case .finance, .savings, .prices: return .costs
      default: return .insights
      }
    }
    var titles:(area:String,page:String,title:String,description:String) {
      switch self {
      case .summary: return ("Activity","Agents","Activity","Busy sessions, recent activity and pace from the latest snapshot.")
      case .agents: return ("Activity","Agents","Sessions","Recent, running, waiting or flagged sessions with masked identities.")
      case .tree: return ("Activity","Execution tree","Execution tree","Direct usage and inclusive rollups for sessions, helpers and processes.")
      case .history: return ("Usage","History","History","Recorded token totals in time buckets.")
      case .tokens: return ("Usage","History","Token mix","Fresh, cached and output tokens for the current day and week.")
      case .quotas: return ("Usage","Quotas","Quota windows","Remaining percentages and reset times from saved readings.")
      case .analytics: return ("Usage","Analytics","Historical analytics","Compare the selected metric to the preceding equal period.")
      case .query: return ("Usage","Analytics","Usage breakdown","Indexed counters grouped by provider, model, account or time.")
      case .models: return ("Usage","Analytics","Model profiles","Current-day usage and latency by masked model.")
      case .tps: return ("Usage","Analytics","Throughput","Output rates in the last complete minute, with reporting counts.")
      case .impact: return ("Performance","Performance","Performance","Measured process CPU, peak memory and I/O coverage.")
      case .storage: return ("Storage","Overview","Storage","Host writes, AI-related I/O, measured tool data and saved drive checks.")
      case .writers: return ("Storage","Overview","Write attribution","Trace build chains and compare agent and descendant writes.")
      case .health: return ("Storage","Overview","Drive health","Previously collected health readings and capacity. No drive probe.")
      case .footprint: return ("Storage","Overview","AI tool folders","Last measured tool allocation and changes. No directory scan.")
      case .folders: return ("Storage","Overview","Build folders","Saved development folder sizes and growth. Folder names stay private.")
      case .budget: return ("Storage","Overview","Write budget","Seven-day write threshold and observed totals.")
      case .disk: return ("Storage","Live I/O","Disk I/O","Archived workload and whole-host disk counters with gaps.")
      case .diagnose: return ("Diagnostics","Overview","Diagnostics","Saved health indicators and AgentMeter overhead.")
      case .incidents: return ("Diagnostics","Incidents","Incidents","Local replay of measured issues and their baselines.")
      case .lab: return ("Local AI","Model lab","Model lab","Local request timing, throughput and failures with model labels hidden.")
      case .finance: return ("Usage","Costs","Costs","API estimates, unpriced coverage, bills, subscriptions and budgets.")
      case .savings: return ("Local AI","Overview","Local comparison","Cached local token equivalents at reference prices.")
      case .prices: return ("Usage","Costs","Price catalog","Recorded model rates under masked model labels.")
      case .sources: return ("Settings","Settings","Usage sources","Configured source availability without private names or paths.")
      case .accounts: return ("Settings","Settings","Account usage","Account usage and quota coverage with masked identities.")
      case .settings: return ("Settings","Settings","Settings","Local monitoring limits and collection settings.")
      case .index: return ("Diagnostics","Overview","Archive status","Schema, generation, migration and archive coverage.")
      case .local: return ("Local AI","Overview","Local AI setup","Whether a local usage feed is configured and readable.")
      }
    }
    var period: Bool {
      [.storage,.writers,.folders,.impact,.disk,.analytics,.query,.tree,.lab].contains(self)
    }
    var groups:[String] {
      switch self {
      case .writers: return ["chain","run","category","tool","provider","folder","session","job"]
      case .analytics: return ["provider","all","account","model","project","task","session","agent","helper","day","hour","weekday","heatmap"]
      case .query: return ["provider"] + Report.groups.filter { $0 != "provider" }
      case .finance: return ["provider","account","model","project","task","agent","session"]
      case .agents: return ["recent","running","waiting","attention"]
      case .history: return ["1d","1h","15m","5m","1m"]
      case .quotas: return ["all","5h","7d"]
      default: return []
      }
    }
    var metrics:[String] {
      guard self == .analytics || self == .query else { return [] }
      return Report.metrics.filter { $0 != "api-microusd" } + (self == .analytics ? ["span-seconds"] : [])
    }
    var catalog:ObjectMap {
      let t = titles
      return ["name":rawValue,"title":t.title,"area":t.area,"page":t.page,"permission":permission.rawValue,
              "description":t.description,"range":period,"groups":groups,"metrics":metrics,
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
    try options.check(args.count,["--source","--expected-id","--since","--until","--by","--limit",
                                  "--filter-by","--filter","--metric","--month"])
    self.init(name:name)
    let values = options.values
    if let raw = values["--until"] {
      guard let t = Int(raw), String(t) == raw else { throw FleetTools.invalid }
      until = t
    }
    since = values["--since"] ?? since
    by = values["--by"] ?? by
    limit = try options.limit(100,default:20)
    filterBy = values["--filter-by"]
    filter = values["--filter"]
    metric = values["--metric"] ?? metric
    month = values["--month"]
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
    guard (1...100).contains(limit), name.period ? interval(at:now) != nil : since == nil && until == nil,
          by.map(name.groups.contains) ?? name.groups.isEmpty,
          metric.map(name.metrics.contains) ?? name.metrics.isEmpty else { return false }
    if let month {
      guard name == .finance, month.utf8.count == 7,
            month.range(of:#"\A20[0-9]{2}-(0[1-9]|1[0-2])\z"#,options:.regularExpression) != nil else { return false }
    }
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

  static var unsupported:[ObjectMap] {
    func row(_ name:String,_ area:String,_ page:String,_ reason:String) -> ObjectMap {
      ["name":name,"area":area,"page":page,"reason":reason]
    }
    return [
      row("Live provider check","Usage","Quotas","Provider sign-in and terminal checks stay on the reporting machine."),
      row("Edit account folders","Settings","Settings","Account changes, file paths and sign-in details stay on the reporting machine."),
      row("Scan or import files","Storage","Overview","Inspection reads saved measurements. It cannot submit a file path or run a scan."),
      row("Foreground disk check","Storage","Live I/O","An audit is an active operation and is unavailable through report access."),
      row("Run inference","Local AI","Model lab","A report grant cannot start a benchmark, load a model or call a provider."),
      row("Nested Fleet queries","Fleet","Management","A tool can read only the selected installation. It cannot forward a request."),
      row("Export or change history","Usage","History","Inspection cannot edit records, change retention or access source logs.")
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
    func live(_ now:Int) -> Bool { report?.fresh(now) == true && !FleetHub.paused(peer) }
  }

  static func catalog(_ options:Options,now:Int) throws -> ObjectMap {
    let name = options.positional.first
    try options.check(name == nil ? 0 : 1)
    let binding = name.flatMap { try? Binding($0,expected:nil) }
    let seen = try binding.map { try FleetToolCache.access($0,now:now) } ?? [:]
    let route = binding?.live(now) == true
    let tools = FleetToolQuery.Name.allCases.map { entry -> ObjectMap in
      var row = entry.catalog
      row["access"] = name != nil && binding == nil ? "blocked" : "unknown"
      if let latest = seen[entry.permission] {
        row["access"] = latest.state
        row["expiresAt"] = latest.expiry
      }
      return row
    }
    let reason = name == nil ? "Choose an enrolled direct machine to inspect its reports." : binding == nil
      ? "An active direct enrollment with a verified installation ID is required." : route
      ? "The target checks its current grant on each live request."
      : "A fresh direct report is required for live inspection. Unexpired snapshots can still be read."
    return ["tools":tools,"unsupported":unsupported,"asOf":now,"reason":reason,"controlRoute":route,
            "enrolled":binding != nil,"host":binding?.alias ?? name ?? "",
            "machineID":binding?.target as Any? ?? NSNull()]
  }

  static func inspect(_ options:Options,now:Int,transport:FleetExchange.Transport = FleetExchange.send) throws -> ObjectMap {
    let query = try FleetToolQuery(options,now:now)
    let source = options.values["--source"] ?? "cached"
    guard source == "live" || source == "cached" else { throw invalid }
    let binding = try Binding(options.positional[0],expected:options.values["--expected-id"])
    guard binding.device.role.maximum.contains(query.permission) else { throw FleetOperator.denied }
    if source == "cached" {
      let page = try FleetToolCache.read(binding,query:query,now:now)
      let current = try Binding(binding.alias,expected:binding.target)
      guard current.actor == binding.actor, current.revision == binding.revision else { throw cacheMiss }
      return try page.result(binding:current,source:source,now:now)
    }
    let destination = try FleetExchange.Destination(binding.alias,now:now,mutation:false)
    guard destination.device == binding.device, destination.actor == binding.actor else { throw FleetOperator.changed }
    let packet = FleetRequest(kind:.inspect,id:FleetID.make(),actor:binding.actor,target:binding.target,at:now,tool:query)
    let journal = try FleetJournal()
    let start = ProcessInfo.processInfo.systemUptime
    try journal.audit(query.permission.rawValue,"requested",actor:binding.actor,target:binding.target,
                      request:packet.id,now:now)
    do {
      let response = try transport(binding.device.channel,packet)
      let finish = now+Int((ProcessInfo.processInfo.systemUptime-start).rounded(.up))
      guard finish >= now, finish <= now+60 else { throw FleetOperator.unavailable }
      if response.refusedTool(packet,now:finish) {
        try FleetToolCache.withdraw(binding,permission:query.permission,now:finish)
        throw FleetOperator.denied
      }
      guard response.matches(packet,now:finish), let page = response.inspection,
            page.platform == binding.report?.platform else { throw corrupt }
      try destination.checkBinding(now:finish,mutation:false)
      let result = try page.result(binding:binding,source:source,now:finish)
      try IndexLease.withLock(FleetPolicy.file) {
        try destination.checkBinding(now:finish,mutation:false)
        try FleetToolCache.save(binding,page:page,now:finish)
        try journal.audit(query.permission.rawValue,"received",actor:binding.actor,target:binding.target,
                          request:packet.id,now:finish)
      }
      return result
    } catch {
      try? journal.audit(query.permission.rawValue,"unavailable",actor:binding.actor,target:binding.target,
                         request:packet.id,now:now)
      throw error
    }
  }
}
