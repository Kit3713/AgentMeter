#if os(macOS) && !SWIFT_PACKAGE
import SwiftUI
import UniformTypeIdentifiers

/// Selecting a machine changes only the report surface. Keep the collector,
/// saved start page, provider profiles and desktop widget on this computer.
struct FleetToolLaunch {
  let host: String
  let area: String
  let page: String
  let machine:DashboardMachine?
  let section:DashboardPage
  init(host: String = "", page: DashboardPage, machine:DashboardMachine? = nil) {
    self.machine = machine
    section = page
    self.host = host
    self.area = page.area.title
    self.page = page.title
  }
}

/// Hand a selection to Management without forwarding a remote operation.
/// The controller rechecks the receiver against its own current forms. This
/// locks the record and suggests a budget for resumable scans. Review and
/// Apply remain separate choices.
struct FleetToolAction {
  let host: String, machineID: String, record: String, operation: String, title: String
  let expires: Int
  var cost = false
  private var resume = false
  private var timerSelection:WatchdogTimer?
  static let adminOperations:Set<String> = ["index-retention","restore-index","restore-finance"]
  static let archiveScopes:Set<String> = ["insights","index-control","archive-control"]
  static let financeScopes:Set<String> = ["costs","costs-control","finance-restore"]
  static let restores = ["index status":"restore-index","finance backups":"restore-finance"]
  static let selectedTimerOperations:Set<String> = ["timer-check-in","timer-cancel","timer-acknowledge"]
  static let archiveHelp = "Requires an administrator with insights, index-control and archive-control access."
  static let financeHelp = "Requires an administrator with costs, costs-control and finance-restore access."
  static func scope(_ op:String) -> String { op=="restore-finance" ? "finance-restore" : "archive-control" }
  static func permittedAdminActions(_ catalog:ObjectMap, role:String) -> Set<String> {
    guard role == "administrator", catalog["controlRoute"] as? Bool == true else { return [] }
    let actions = catalog["actions"] as? [ObjectMap] ?? []
    return Set(actions.compactMap { item in
      guard let op = item["name"] as? String, adminOperations.contains(op),
            item["required"] as? String == scope(op), item["eligibleRole"] as? Bool == true,
            item["requiresPreview"] as? Bool == true,
            Set(item["requiresAll"] as? [String] ?? []) == (op=="restore-finance" ? financeScopes : archiveScopes) else { return nil }
      return op
    })
  }
  static func offers(_ action:FleetChange.Operation, in catalog:ObjectMap) -> Bool {
    return (catalog["actions"] as? [ObjectMap] ?? []).contains {
      $0["name"] as? String == action.rawValue && $0["required"] as? String == action.scope.rawValue &&
      $0["requiresPreview"] as? Bool == true && $0["eligibleRole"] as? Bool == true &&
      Set($0["requiresAll"] as? [String] ?? []) == Set(action.requiresAll)
    }
  }
  static let shortcuts:[String:String] = [
    "disk-audit":"Check disk activity", "health-refresh":"Check drive health",
    "health-schedule":"Schedule drive checks", "footprint-scan":"Measure AI tool files",
    "footprint-schedule":"Schedule AI folder scans", "folders-scan":"Measure registered folders",
    "write-budget":"Set weekly write warning", "api-budget":"Set API budget", "power-rate":"Set electricity price",
    "kwh-budget":"Set local AI energy budget","electricity-budget":"Set electricity budget",
    "local-budget":"Set local operating budget","power-calibration":"Set power calibration",
    "timer-set":"New timer or rule","timer-check-in":"Check in on timer",
    "timer-cancel":"Cancel timer","timer-acknowledge":"Acknowledge timer",
    "hardware-cost":"Set hardware cost",
    "index-retention":"Change archive retention",
    "update-index":"Index new usage", "backup-index":"Back up the archive", "poll-incidents":"Poll incidents",
    "load":"Load model in LM Studio", "unload":"Unload LM Studio instance",
    "interval":"Change polling interval", "suspend":"Suspend polling", "resume":"Resume polling",
    "activate":"Switch staged Linux version"
  ]
  init?(shortcut:String,host:String,target:String,now:Int = epoch()) {
    guard !Self.selectedTimerOperations.contains(shortcut),let title = Self.shortcuts[shortcut],
          MachineReport.validName(host), FleetID.valid(target) else { return nil }
    self.host = host
    machineID = target
    record = ""
    operation = shortcut
    self.title = title
    expires = now+120
  }

  init?(timer review:WatchdogReview,report:ObjectMap,now:Int = epoch()) {
    guard let timer = review.timer, report["tool"] as? String == "timers",
          let meta = report["fleet"] as? ObjectMap, meta["permission"] as? String == "timers",
          let host = meta["host"] as? String, MachineReport.validName(host),
          let target = meta["machineID"] as? String, FleetID.valid(target),
          let expires = meta["expiresAt"] as? Int, expires > now,
          !FleetObservationAge(meta).stale(at:now),timer.name == nil, !timer.atDeadline(now),
          timer.availableActions.contains(review.verb),
          WatchdogList(report,local:false)?.rows.contains(timer) == true else { return nil }
    if timer.mode == "condition" {
      guard report["includesConditions"] as? Bool == true,
            meta["permissions"] as? [String] == ["timers","insights"] else { return nil }
    }
    let cutoff = FleetToolTimers.cutoff(report,until:min(expires,FleetObservationAge(meta).freshUntil))
    guard cutoff > now else { return nil }
    self.host = host
    machineID = target
    record = timer.id
    operation = review.operation
    title = review.title
    self.expires = cutoff
    timerSelection = timer
  }

  init?(item:ObjectMap, report:ObjectMap, scan:Bool = false, now:Int = epoch()) {
    guard let fleet = report["fleet"] as? ObjectMap,
          let host = fleet["host"] as? String, MachineReport.validName(host),
          let target = fleet["machineID"] as? String, FleetID.valid(target),
          let key = item["actionID"] as? String, FleetID.valid(key),
          let until = fleet["expiresAt"] as? Int, until > now else { return nil }
    var deadline = until
    if !scan, let tool = report["tool"] as? String, let restore = Self.restores[tool],
       item["actionKind"] as? String == (restore=="restore-finance" ? "finance-backup":"backup"),
       fleet["permission"] as? String == (restore=="restore-finance" ? "costs":"insights"),
       let captured = fleet["sampledAt"] as? Int,
       (1...4_102_444_800).contains(captured) {
      operation = restore
      title = restore == "restore-finance" ? "Restore cost data…" : "Restore archive…"
      let age = FleetObservationAge(fleet)
      deadline = age.stale(at:now) ? 0 : min(until,age.freshUntil,captured+151)
    } else if report["tool"] as? String == "storage", item["actionKind"] as? String == "folder" {
      // Only a current selection from this exact report may prefill Review.
      // The issuing reporter resolves the opaque ID again at preview and apply.
      guard fleet["permission"] as? String == "storage",
            let captured = fleet["sampledAt"] as? Int, (1...4_102_444_800).contains(captured),
            let folders = (report["folders"] as? ObjectMap)?["folders"] as? [ObjectMap],
            folders.filter({ $0["id"] as? String == key }).count == 1 else { return nil }
      let age = FleetObservationAge(fleet)
      guard !age.stale(at:now) else { return nil }
      deadline = min(until,age.freshUntil,captured+151)
      operation = scan ? "folder-scan" : "folder-schedule"
      let folder = folders.first { $0["id"] as? String == key }
      resume = scan && StorageBuildDisplay(folder:folder ?? [:])?.resumable == true
      title = scan ? (resume ? "Continue scan…" : "Scan…") : "Schedule…"
    } else if report["tool"] as? String == "storage folders", item["actionKind"] as? String == "folder" {
      operation = scan ? "folder-scan" : "folder-schedule"
      resume = scan && item["resumable"] as? Bool == true
      title = scan ? (resume ? "Continue scan…" : "Scan…") : "Schedule…"
    } else if !scan, let tool = report["tool"] as? String, ["incidents","incidents costs"].contains(tool),
              item["actionKind"] as? String == "incident" {
      cost = tool == "incidents costs"
      switch item["state"] as? String {
      case "acknowledged": operation = "incident-unack"; title = "Resume…"
      case "recovered": operation = "incident-clear"; title = "Dismiss…"
      case "open","active","cooldown": operation = "incident-ack"; title = "Acknowledge…"
      default: return nil
      }
    } else { return nil }
    self.host = host
    machineID = target
    record = key
    expires = deadline
  }

  func prefill(_ row:ObjectMap, now:Int = epoch()) -> ObjectMap? {
    let args = ["preview",host,operation]
    guard expires > now, row["id"] as? String == host, row["machineID"] as? String == machineID,
          !Self.adminOperations.contains(operation) || row["role"] as? String == "administrator",
          let forms = row["actions"] as? [ObjectMap],
          var form = forms.first(where: { $0["arguments"] as? [String] == args }) else { return nil }
    if !record.isEmpty {
      let sizes = operation == "folder-schedule" ? [2] : ["folder-scan","incident-ack"].contains(operation) ? [1,2] : [1]
      guard var fields = form["fields"] as? [ObjectMap], sizes.contains(fields.count),
            (fields[0]["choices"] as? [String] ?? []).isEmpty, (fields[0]["flag"] as? String ?? "").isEmpty else { return nil }
      fields[0]["value"] = record
      fields[0]["locked"] = true
      if resume, operation == "folder-scan", fields.count == 2,
         fields[1]["value"] as? String == "5000" { fields[1]["value"] = "30000" }
      form["fields"] = fields
    }
    form["expectedTarget"] = machineID
    if let timerSelection {
      guard ["operator","administrator"].contains(row["role"] as? String ?? "") else { return nil }
      form["selectedTimer"] = timerSelection.json(at:now)
    }
    form["selectedUntil"] = min(expires,now+120)
    var warning = cost ? "Cost incidents require insights, incident-control, costs and costs-control.\n" : ""
    if Self.adminOperations.contains(operation) {
      warning += (operation=="restore-finance" ? Self.financeHelp : Self.archiveHelp) + "\n"
    }
    form["effect"] = "Machine · " + host + "\nInstallation · " + machineID + "\n" + warning + (form["effect"] as? String ?? "")
    return form
  }

  /// Verify the same typed action was prepared before offering Apply.
  /// This check is additional to the controller's single-use ticket binding.
  static func matchesPreview(_ response:ObjectMap, form:ObjectMap, input:[String]) -> Bool {
    if let selected = form["selectedTimer"] as? ObjectMap {
      guard let args = form["arguments"] as? [String], args.count == 3,
            let operation = FleetChange.Operation(rawValue:args[2]),selectedTimerOperations.contains(args[2]),
            let target = form["expectedTarget"] as? String,response["target"] as? String == target,
            response["host"] as? String == args[1],response["operation"] as? String == args[2],
            response["required"] as? String == "timer-control", let chosen = selected["id"] as? String,
            input == [chosen],response["value"] as? String == chosen,
            let value = response["timer"] as? ObjectMap, JSONSerialization.isValidJSONObject(value),
            let data = try? JSONSerialization.data(withJSONObject:value),
            let evidence = try? JSONDecoder().decode(FleetTimerEvidence.self,from:data),
            evidence.valid(for:FleetChange(operation:operation,value:chosen)),
            let original = try? JSONSerialization.data(withJSONObject:selected),
            let timer = try? JSONDecoder().decode(WatchdogTimer.self,from:original),
            evidence.mode == timer.mode,evidence.watch == timer.watch,
            evidence.durationSeconds == timer.durationSeconds,evidence.beforeState == timer.state,
            evidence.beforeGeneration == timer.generation,evidence.beforeCheckedAt == timer.checkedAt,
            evidence.beforeDeadline == timer.deadline,evidence.beforeReset == timer.observation?.reset else { return false }
      return true
    }
    guard let target = form["expectedTarget"] as? String, let args = form["arguments"] as? [String],
          args.count == 3, args.first == "preview", adminOperations.contains(args[2]) else { return true }
    let op = args[2]
    guard let first = input.first, input.count == 1,
          let ticket = response["request"] as? String, FleetID.valid(ticket),
          response["target"] as? String == target, response["host"] as? String == args[1],
          response["required"] as? String == scope(op), response["operation"] as? String == op,
          response["value"] as? String == first.trimmingCharacters(in:.whitespacesAndNewlines) else { return false }
    if op=="restore-finance" {
      let info = response["financeRestore"] as? ObjectMap
      return response["archive"] == nil && info?["backupID"] as? String == first
    }
    return response["archive"] is ObjectMap && response["financeRestore"] == nil
  }
}

/// Local, controller-created catalog entries. A remote response can supply
/// numbers and opaque IDs, never the command verb, source or destination.
struct FleetToolChoice: Identifiable {
  let id: String, title: String, permission: String, area: String, page: String
  let summary: String, display: String, access: String
  let expires: Int?
  let arguments: [String], groups: [String], metrics: [String]
  let filters:[String:[String]]
  let switches:Set<String>
  let liveOnly:Set<String>
  let unavailable:[String:String]
  let unsupportedReason:String?
  let bounds:[String:[Int]]
  let timeZone:Bool
  var fields:[String] {
    let zone = timeZone ? ["--timezone"] : []
    return (Array(filters.keys) + Array(switches) + Array(bounds.keys) + zone).sorted()
  }
  let ranged: Bool, limited: Bool, pair: Bool, csv:Bool
  var available: Bool { !arguments.isEmpty }
  var label: String { area == title && !page.isEmpty ? page : title }
  init?(_ item: ObjectMap, local: Bool = false) {
    guard let name = item["name"] as? String, !name.isEmpty else { return nil }
    let args = item["arguments"] as? [String] ?? []
    guard local || (!args.isEmpty && args.joined(separator: " ") == name &&
                    args.allSatisfy { !$0.isEmpty && !$0.hasPrefix("-") }) else { return nil }
    id = local ? "local/" + name : name
    title = item["title"] as? String ?? name
    area = item["area"] as? String ?? ""
    page = item["page"] as? String ?? ""
    permission = item["permission"] as? String ?? ""
    summary = item[local ? "reason":"description"] as? String ?? ""
    display = item["displayType"] as? String ?? "table"
    access = item["access"] as? String ?? "unknown"
    expires = item["expiresAt"] as? Int
    arguments = local ? [] : args
    groups = item["groups"] as? [String] ?? []
    metrics = item["metrics"] as? [String] ?? []
    filters = (item["filters"] as? [String:[String]] ?? [:]).filter { FleetToolSelection.allowed.contains($0.key) }
    switches = Set(item["switches"] as? [String] ?? []).intersection(FleetToolSelection.flags)
    liveOnly = Set(item["liveOnlySwitches"] as? [String] ?? [])
    unavailable = item["unavailableSwitches"] as? [String:String] ?? [:]
    unsupportedReason = item["unsupportedReason"] as? String
    bounds = (item["bounds"] as? [String:[Int]] ?? [:]).filter { key,values in
      FleetToolSelection.numeric.contains(key) && values.count == 2 && values[0] <= values[1]
    }
    timeZone = item["timeZone"] as? Bool == true
    ranged = item["range"] as? Bool == true
    limited = item["limited"] as? Bool == true
    pair = item["pairs"] as? Bool == true || name == "lab compare"
    csv = item["csv"] as? Bool == true
  }
}

struct FleetToolSelection: Equatable {
  static let periods = ["1h","6h","24h","7d","30d","90d"]
  static let allowed:Set<String> = ["--account","--session","--helper","--model","--agent","--project","--task",
    "--provider","--hour","--weekday","--state","--scope","--sort","--runtime","--left","--right","--vary","--root",
    "--pid","--bucket","--severity","--rule","--timer"]
  static let flags:Set<String> = ["--details","--latest","--models","--calendar","--compare","--sample","--plan-windows",
    "--unassigned-agent","--unassigned-helper","--unassigned-project","--unassigned-task","--whole-samples","--explain"]
  static let numeric:Set<String> = ["--at","--offset","--compare-since","--compare-until"]
  var tool: String
  var since = "7d"
  var until: String?
  var group = ""
  var metric = ""
  var month = ""
  var before = "", after = ""
  var limit = 20
  var filter: String?
  var filterBy: String?
  var filters = [String:String]()
  var modelComparison:Bool { filters["--vary"] == "model" }
  var hourlyAllowed:Bool {
    if let until, let start = Int(since), let end = Int(until) { return end-start <= 31*86400 }
    return !since.hasSuffix("d") || (Int(since.dropLast()) ?? 99) <= 31
  }
  var pairReady:Bool {
    if modelComparison { return before != after && FleetID.valid(before) && FleetID.valid(after) }
    return Self.pairValid(before,after,runtime:filters["--runtime"])
  }
  var pairHint:String {
    modelComparison ? "Enter two different 32-character revision IDs from Model lab." :
       "Enter two distinct runtime versions or llama.cpp build IDs from Model lab."
  }

  func filterIssue(_ choice:FleetToolChoice) -> String? {
    if choice.id == "timers" && filters["--timer"] != nil && filters["--offset"] != nil {
      return "Choose one timer ID or an offset."
    }
    if let until {
      guard choice.ranged, filters["--at"] == nil, let start = Int(since), let end = Int(until),
            start > 0, end > start, end <= epoch()+1, end-start <= 90*86400 else {
        return "Use a past period of up to 90 days, or use At on its own."
      }
    }
    for (key,value) in filters {
      if let reason = choice.unavailable[key] { return reason }
      if choice.switches.contains(key) && value.isEmpty {
        if key.hasPrefix("--unassigned-") && filters["--" + key.dropFirst(13)] != nil {
          return "Clear the matching ID before selecting unassigned usage."
        }
        continue
      }
      if let bounds = choice.bounds[key] {
        guard let n = Int(value), value == String(n), (bounds[0]...bounds[1]).contains(n) else {
          return "Choose a value in the permitted range."
        }
        if key == "--at" && n > epoch() { return "Choose a time in the past." }
        continue
      }
      if choice.timeZone && key == "--timezone" && (value == "UTC" || TimeZone.knownTimeZoneIdentifiers.contains(value)) { continue }
      guard let allowed = choice.filters[key],
            allowed.isEmpty ? FleetID.valid(value) : allowed.contains(value) else {
        return "Use the listed choices or a 32-character ID from this machine’s report."
      }
    }
    if choice.id == "accounts" && filters["--account"] != nil && filters["--provider"] != nil {
      return "Choose either an account or a provider."
    }
    if filters["--compare"] != nil && (filters["--details"] != nil || filters["--left"] != nil) {
      return "Clear the pair and details before selecting Compare."
    }
    if filters["--compare-since"] != nil || filters["--compare-until"] != nil {
      guard let start = filters["--compare-since"].flatMap(Int.init),
            let end = filters["--compare-until"].flatMap(Int.init), end > start, end <= epoch()+1,
            end-start <= 90*86400 else {
        return "Choose two past comparison dates, up to 90 days apart."
      }
    }
    if filters["--bucket"] == "hour" && !hourlyAllowed { return "Use a period of 31 days or less for hourly buckets." }
    if filters["--left"] != nil || filters["--right"] != nil {
      if filters["--details"] != nil { return "Clear details before comparing model groups." }
      guard let a = filters["--left"], let b = filters["--right"], a != b else {
        return "Choose two different model group IDs from the same report."
      }
      guard ["model","provider-model","account-model"].contains(group),
            metric.isEmpty || metric == choice.metrics.first else {
        return "For a comparison use model, provider-model or account-model grouping and the default metric."
      }
    }
    return nil
  }
  static func pairValid(_ a:String, _ b:String, runtime:String? = nil) -> Bool {
    a != b && [a,b].allSatisfy { FleetToolQuery.runtimeVersion($0,runtime:runtime) }
  }
  var interval: String {
    if let until, let a = Int(since), let b = Int(until) {
      return dateAt(a).formatted(date:.abbreviated,time:.shortened) + " – " +
        dateAt(b - 1).formatted(date:.abbreviated,time:.shortened)
    }
    return since
  }

  func arguments(for choice: FleetToolChoice) -> [String]? {
    guard choice.id == tool, choice.available, filterIssue(choice) == nil else { return nil }
    var args = choice.arguments
    if choice.ranged && filters["--at"] == nil {
      args += ["--since",since]
      if let until { args += ["--until",until] }
      else if !Self.periods.contains(since) { return nil }
    } else if until != nil { return nil }
    if !group.isEmpty {
      guard choice.groups.contains(group) else { return nil }
      args += ["--by",group]
    }
    if !metric.isEmpty {
      guard choice.metrics.contains(metric) else { return nil }
      args += ["--metric",metric]
    }
    if !month.isEmpty {
      guard choice.id == "finance" && month.range(of:#"\A20[0-9]{2}-(0[1-9]|1[0-2])\z"#,options:.regularExpression) != nil
      else { return nil }
      args += ["--month",month]
    }
    if choice.pair || !before.isEmpty || !after.isEmpty {
      guard choice.pair && pairReady else { return nil }
      args += ["--before",before,"--after",after]
    }
    if choice.limited && limit != 20 {
      guard [50,100].contains(limit) else { return nil }
      args += ["--limit",String(limit)]
    }
    if choice.id == "storage writers" {
      if let filterBy, let filter {
        guard choice.groups.contains(filterBy), FleetToolQuery.validFilter(filter) else { return nil }
        args += ["--filter-by",filterBy,"--filter",filter]
      }
    }
    for key in filters.keys.sorted() {
      if let value = filters[key] {
        args.append(key)
        if !choice.switches.contains(key) { args.append(value) }
      }
    }
    return args
  }

  /// Rebuild a bounded storage query from the chart's selection. In particular
  /// there is no pass-through of a command, labels, paths or a --source flag.
  static func drill(_ args: [String], snapshot: ObjectMap) -> FleetToolSelection? {
    guard args.first == "storage", let start = snapshot["from"] as? Int, let end = snapshot["until"] as? Int
    else { return nil }
    let writer = args.dropFirst().first == "writers"
    var wholeSamples = false
    var options = [String:String]()
    var it = args.dropFirst(writer ? 2:1).makeIterator()
    while let option = it.next() {
      if option == "--json" { continue }
      if option == "--whole-samples" {
        guard writer, !wholeSamples else { return nil }
        wholeSamples = true
        continue
      }
      guard ["--since","--until","--by","--filter","--filter-by","--limit"].contains(option),
            options[option] == nil, let value = it.next(), !value.isEmpty, value.utf8.count <= 128,
            !value.hasPrefix("-"), !value.utf8.contains(0) else { return nil }
      options[option] = value
    }
    guard let from = options["--since"].flatMap(Int.init), let until = options["--until"].flatMap(Int.init),
          from >= start, from < until, until <= end,
          (options["--filter"] == nil) == (options["--filter-by"] == nil),
          options["--filter"].map(FleetToolQuery.validFilter) ?? true,
          writer || options.count == 2,
          options["--limit"].map({ ["20","50","100"].contains($0) }) ?? true else { return nil }
    return .init(tool:writer ? "storage writers" : "storage", since:String(from), until:String(until),
                 group:options["--by"] ?? "", limit:options["--limit"].flatMap(Int.init) ?? 20,
                 filter:options["--filter"], filterBy:options["--filter-by"],
                 filters:wholeSamples ? ["--whole-samples":""] : [:])
  }
}

struct FleetToolReview: Identifiable {
  let id = UUID()
  let host: String, machineID: String, title: String, permission: String
  let query: FleetToolSelection
  let arguments: [String]
  let expiry: Int
  let revision: Int
  let summary: String
  var requestedQuota:FleetToolSelection? = nil
  var timerConditions = false

  func consent(liveOnly:Bool) -> String {
    if query.tool == "doctor" {
      return "Read installed AI tool versions, driver status and system measurements from " + host +
        " using Insights access. This inspection stays between the two computers and cannot install an update."
    }
    if query.tool == "timers" {
      let rules = timerConditions || query.filters["--details"] != nil || arguments.contains("--details")
      let scope = rules ? "timers and insights access to read timers and watch rules" :
        "timers access to read countdowns and check-in timers"
      return "Confirm one read from " + host + " using " + scope +
        ". Names stay on the selected computer. This read cannot change or acknowledge timers."
    }
    if liveOnly && query.tool == "finance" {
      return "This controller needs costs and insights access on " + host +
        ". Confirm one live read of costs and masked subscription quotas over restricted SSH. " +
        "The request is audited. The reply is not cached and no provider is contacted."
    }
    let purpose:String
    switch permission {
    case "storage": purpose = "drive readings, folder sizes and masked write activity"
    case "costs": purpose = "cost estimates, bills, prices and budgets"
    default: purpose = "activity, usage, quotas and diagnostics"
    }
    let storage = liveOnly ? "The sample is excluded from the cache. The request is audited." :
      "This computer caches the reply with expiring access. This read cannot change settings or start a folder scan."
    return "The owner must explicitly grant this controller " + permission + " access on " + host + " for " +
      purpose + ". History sharing alone does not grant it. Confirm to read this report once over restricted SSH. " + storage
  }
}

final class FleetToolModel: ObservableObject {
  typealias Query = ([String]) throws -> ObjectMap
  @Published private(set) var hosts = [ObjectMap]()
  @Published private(set) var host = ""
  @Published private(set) var tools = [FleetToolChoice]()
  @Published private(set) var actions = [ObjectMap]()
  @Published private(set) var adminActions = Set<String>()
  @Published private var selectionCurrent = false
  @Published private var offersFolderScan = false
  @Published private var offersFolderSchedule = false
  @Published private(set) var selection = FleetToolSelection(tool:"")
  @Published private(set) var snapshot: ObjectMap?
  @Published private(set) var message = ""
  @Published private(set) var accessNote = ""
  @Published private(set) var busy = ""
  @Published private(set) var generation = 0
  @Published private(set) var path = [FleetToolSelection]()
  @Published private(set) var saved:FleetSavedRoute?
  @Published var review: FleetToolReview?
  private(set) var machineID = ""
  private var route = false
  private var nextValidation = 0
  private var validationInFlight = false
  private var lastLiveAt = 0
  var showingResource = false
  private weak var dashboard:Store?
  private let work = DispatchQueue(label:"AgentMeter.FleetTools",qos:.userInitiated)
  let query: Query
  let launch: FleetToolLaunch

  init(_ launch: FleetToolLaunch, dashboard:Store? = nil, query: @escaping Query = { args in
    if ProcessInfo.processInfo.environment["AGENTMETER_TEST_HOME"] != nil && args.suffix(3).first == "--source" &&
        args.dropLast().last == "live" {
      throw EngineFailure("Live inspection is disabled in an isolated profile.")
    }
    return try EngineRouter.query(args)
  }) {
    self.launch = launch
    self.dashboard = dashboard
    self.query = query
  }

  var chosen: FleetToolChoice? { tools.first { $0.id == selection.tool } }
  var areas: [String] {
    let entries = Set(tools.map(\.area))
    let primary = DashboardArea.allCases.map(\.title).filter(entries.contains)
    return primary + entries.subtracting(primary).sorted()
  }
  var choices: [FleetToolChoice] {
    if launch.machine != nil { return tools.filter(matchesSection) }
    let group = chosen?.area
    return tools.filter { $0.area == group }
  }
  private func matchesSection(_ item:FleetToolChoice) -> Bool {
    if item.area == launch.area && item.page == launch.page { return true }
    return launch.section == .history && item.area == "Usage" && item.page == "Analytics" &&
      ["query","query costs"].contains(item.id)
  }
  var canRead: Bool {
    guard !machineID.isEmpty, let choice = chosen, choice.available, busy.isEmpty else { return false }
    return request(for:choice) != nil
  }
  private func request(for choice:FleetToolChoice) -> [String]? {
    if let saved {
      guard saved.target == machineID, saved.host == host, saved.tool == choice.id else { return nil }
      return saved.read
    }
    guard let args = selection.arguments(for:choice) else { return nil }
    return ["inspect",host] + args
  }
  func openSaved(_ row:FleetSavedRoute) {
    guard host == row.host, machineID == row.target,
          tools.contains(where:{ $0.id == row.tool && $0.available }) else { return }
    path = []
    saved = row
    selection = Self.initial(row.tool)
    read()
  }
  func exitSaved() {
    guard saved != nil else { return }
    saved = nil
    select(Self.initial(selection.tool))
  }
  var canContact: Bool {
    guard preservedArguments == nil else { return false }
    if launch.machine != nil && (activeMachine?.route != true || activeMachine?.fresh(at:epoch()) != true) { return false }
    return route && canRead && chosen?.access != "blocked" && chosen?.unsupportedReason == nil
  }
  var canExport:Bool {
    canRead && chosen?.csv == true && !liveOnly && evidence != nil &&
      (evidence?["expiresAt"] as? Int ?? 0) > epoch()
  }
  var liveOnly:Bool {
    if let saved { return saved.liveOnly }
    guard let choice = chosen else { return false }
    return !choice.liveOnly.isDisjoint(with:selection.filters.keys)
  }
  var planWindows:Bool { selection.tool == "finance" && liveOnly }
  var timerDetails:Bool {
    selection.tool == "timers" && (saved?.timerDetails ?? (selection.filters["--details"] != nil))
  }
  var canManage: Bool {
    if launch.machine != nil && (activeMachine?.controlRoute != true || activeMachine?.fresh(at:epoch()) != true) {
      return false
    }
    guard let item = hosts.first(where: { $0["host"] as? String == host }) else { return false }
    return route && !machineID.isEmpty && busy.isEmpty &&
      ["operator","administrator"].contains(item["role"] as? String ?? "")
  }
  func canManage(_ operation:String) -> Bool {
    if FleetToolAction.restores.values.contains(operation) &&
       (!selectionCurrent || FleetToolAction.restores[selection.tool] != operation) { return false }
    return canManage && (!FleetToolAction.adminOperations.contains(operation) || adminActions.contains(operation))
  }
  var canReviewFolderScan: Bool {
    selection.tool == "storage" && offersFolderScan && selectionCurrent && canContact && canManage("folder-scan")
  }
  func folderScanReview(_ id:String, generation ticket:Int, now:Int = epoch()) -> FleetToolAction? {
    guard ticket == generation, canReviewFolderScan, let snapshot,
          let intent = FleetToolAction(item:["actionKind":"folder","actionID":id],report:snapshot,scan:true,now:now),
          intent.host == host, intent.machineID == machineID else { return nil }
    return intent
  }
  var canReviewFolderSchedule:Bool {
    selection.tool == "storage" && offersFolderSchedule && selectionCurrent && canContact && canManage("folder-schedule")
  }
  func folderScheduleReview(_ id:String,generation ticket:Int,now:Int = epoch()) -> FleetToolAction? {
    guard ticket == generation, canReviewFolderSchedule, let snapshot,
          let intent = FleetToolAction(item:["actionKind":"folder","actionID":id],report:snapshot,now:now),
          intent.host == host, intent.machineID == machineID else { return nil }
    return intent
  }
  var evidence: ObjectMap? { snapshot?["fleet"] as? ObjectMap }
  var hostTitle: String {
    guard let row = hosts.first(where: { $0["host"] as? String == host }) else { return "Choose a machine" }
    return [host, row["platform"] as? String, row["state"] as? String].compactMap { $0 }.joined(separator:" · ")
  }
  private func clear() {
    generation += 1
    if selectionCurrent { selectionCurrent = false }
    review = nil
    snapshot = nil
    message = ""
    busy = ""
    validationInFlight = false
  }

  private func ask(_ args:[String], status: String, failed:((String)->Void)? = nil,
                   then: @escaping (ObjectMap) -> Void) {
    busy = status
    let ticket = generation, context = EngineContext.active
    work.async { [weak self, query] in
      let result = Result {
        let context = try context ?? EngineContext.fixture()
        return try EngineContext.$active.withValue(context) { try query(args) }
      }
      DispatchQueue.main.async { [weak self] in
        guard let self, ticket == self.generation else { return }
        self.busy = ""
        switch result {
        case .success(let value): then(value)
        case .failure(let error):
          let text = (error as? EngineFailure)?.message ?? "Report unavailable. Check the selected machine’s access."
          if let failed { failed(text) } else { self.message = text }
        }
      }
    }
  }

  private var refusedPermissions = Set<String>()
  private var preservedArguments:[String]?
  @Published var sharedOnly = false {
    didSet {
      if sharedOnly {
        // Invalidate pending cache completions before they can start a live read.
        clear()
        path = []
        showingResource = false
        lastLiveAt = 0
      }
    }
  }

  func start() {
    refusedPermissions.removeAll()
    if launch.machine != nil {
      refreshRoute()
      return
    }
    clear()
    let wanted = host.isEmpty ? launch.host : host
    route = false
    machineID = ""
    tools = []
    actions = []
    adminActions = []
    hosts = []
    path = []
    accessNote = ""
    ask(["manage","list","--json"],status:"Reading cached inventory…") { [weak self] result in
      guard let self else { return }
      self.hosts = (result["rows"] as? [ObjectMap] ?? []).filter { MachineReport.validName($0["host"] as? String ?? "") }
      if !wanted.isEmpty && self.hosts.contains(where: { $0["host"] as? String == wanted }) {
        self.selectHost(wanted)
      } else {
        self.host = ""
        self.message = self.hosts.isEmpty ? "Connect a reporter in Fleet → Machines, then enroll it in Management." :
          "Choose a machine to read cached reports. Only a confirmed live request contacts a machine."
      }
    }
  }

  func stop() {
    clear()
    machineID = ""
    route = false
    preservedArguments = nil
    if dashboard?.inlineReport === self { dashboard?.inlineReport = nil }
    if launch.machine != nil { selection = .init(tool:""); path = [] }
  }

  /// Keep a range or drill only while both the installation and page match.
  /// Connectivity changes require fresh local grant and catalog checks.
  func refreshRoute(refusal:String? = nil) {
    guard let dashboard, dashboard.dashboardVisible, dashboard.fleetTools == nil,
          dashboard.page == launch.section, let item = dashboard.machines.active,
          item.id == launch.machine?.id, item.managed, item.host == launch.host,
          let id = item.id.installation else { stop(); return }
    dashboard.inlineReport = self
    hosts = [["host":item.host,"machineID":id,"platform":item.platform,"role":item.role,"state":item.state]]
    loadCatalog(item.host,keepSelection:!selection.tool.isEmpty,refusal:refusal)
  }

  private func preferredTool(previous:String) -> FleetToolChoice? {
    if launch.machine != nil {
      if let previous = choices.first(where:{ $0.id == previous }) { return previous }
      if let host = launch.machine, dashboard?.machines.timerTarget == host.id, launch.section == .agents,
         let timers = choices.first(where:{ $0.id == "timers" }) { return timers }
      guard let name = FleetDashboard.primary.first(where:{
        $0.titles.area == launch.area && $0.titles.page == launch.page
      }) else { return nil }
      return choices.first { $0.id == name.rawValue }
    }
    if let prior = tools.first(where:{ $0.id == previous }) { return prior }
    let section = tools.filter { $0.available && $0.area == launch.area }
    if let same = section.first(where:{ $0.page == launch.page }) { return same }
    if let first = section.first { return first }
    return tools.first(where:{ $0.id == "storage" }) ?? tools.first
  }

  func selectHost(_ name:String) {
    loadCatalog(name,keepSelection:false)
  }

  private func loadCatalog(_ name:String,keepSelection:Bool,refusal:String? = nil) {
    if let item = launch.machine, item.host != name || item.id != dashboard?.machines.active?.id { return }
    guard let item = hosts.first(where: { $0["host"] as? String == name }) else { return }
    // Remember the kind of report. Opaque selections belong to the issuing
    // machine and grant, so they must never move to another installation.
    let previous = selection.tool
    if !keepSelection { preservedArguments = nil }
    else if preservedArguments == nil { preservedArguments = chosen.flatMap { selection.arguments(for:$0) } }
    clear()
    if saved?.host != name { saved = nil }
    host = name
    route = false
    machineID = ""
    tools = []
    actions = []
    adminActions = []
    if !keepSelection { path = [] }
    accessNote = ""
    ask(["manage","tools",name,"--json"],status:"Checking local permissions…") { [weak self] catalog in
      guard let self else { return }
      self.tools = (catalog["tools"] as? [ObjectMap] ?? []).compactMap { FleetToolChoice($0) } +
        (catalog["unsupported"] as? [ObjectMap] ?? []).compactMap { FleetToolChoice($0,local:true) }
      guard let preferred = self.preferredTool(previous:previous)
      else { self.message = "No report catalog is available."; return }
      if !keepSelection { self.selection = self.initialSelection(preferred.id) }
      guard catalog["host"] as? String == name, catalog["enrolled"] as? Bool == true,
            let identity = catalog["machineID"] as? String, FleetID.valid(identity),
            item["machineID"] as? String == identity else {
        self.accessNote = catalog["reason"] as? String ?? "A verified direct enrollment is required."
        if self.accessNote.isEmpty { self.accessNote = "Check the machine identity and enrollment in Fleet management." }
        return
      }
      self.machineID = identity
      self.offersFolderScan = FleetToolAction.offers(.folderScan,in:catalog)
      self.offersFolderSchedule = FleetToolAction.offers(.folderSchedule,in:catalog)
      self.adminActions = FleetToolAction.permittedAdminActions(catalog,role:item["role"] as? String ?? "")
      self.actions = (catalog["actions"] as? [ObjectMap] ?? []).filter { op in
        guard let name = op["name"] as? String, FleetToolAction.shortcuts[name] != nil,
              op["requiresPreview"] as? Bool == true else { return false }
        return name != "activate" || item["platform"] as? String == "Linux"
      }
      self.route = catalog["controlRoute"] as? Bool == true
      self.accessNote = self.route ? "" : (catalog["reason"] as? String ?? "No fresh direct connection. Cached reads only.")
      if !keepSelection, preferred.id == "agents", let pinned = self.launch.machine,
         self.dashboard?.machines.waitingTarget == pinned.id {
        guard preferred.groups.contains("waiting"), preferred.switches.contains("--details"),
              preferred.unavailable["--details"] == nil else { self.sharedOnly = true; return }
        self.selection.group = "waiting"
        self.selection.filters["--details"] = ""
      }
      if keepSelection {
        guard preferred.id == previous, let args = self.selection.arguments(for:preferred),
              self.preservedArguments == nil || self.preservedArguments == args else {
          self.message = "This selection is unavailable on the reporter. Choose another report or adjust the filters."
          return
        }
      }
      self.preservedArguments = nil
      if let refusal { self.message = refusal; return }
      guard !self.sharedOnly else { return }
      if let view = self.saved, view.target != identity || view.tool != preferred.id {
        self.message = "The saved view belongs to a different installation or report. Exit the view to choose a report."
        return
      }
      self.read()
    }
  }

  static func initial(_ tool:String) -> FleetToolSelection {
    .init(tool:tool,since:tool == "tree" ? "1h" : "7d")
  }
  func initialSelection(_ tool:String) -> FleetToolSelection {
    guard launch.machine != nil, let name = FleetToolQuery.Name(rawValue:tool) else { return Self.initial(tool) }
    let value = FleetDashboard.query(name)
    let choice = choices.first { $0.id == tool }
    var defaults = value.selections ?? [:]
    if name == .impact || name == .disk { defaults["--details"] = "" }
    let flags = defaults.filter {
      choice?.switches.contains($0.key) == true && choice?.unavailable[$0.key] == nil
    }
    return FleetToolSelection(tool:tool,since:value.since ?? "7d",group:value.by ?? "",
                              metric:value.metric ?? "",filters:flags)
  }
  func area(_ name:String) {
    guard let first = tools.first(where: { $0.area == name }) else { return }
    select(Self.initial(first.id))
  }

  func showTimers() {
    guard launch.section == .agents, activeMachine != nil, review == nil,
          choices.contains(where:{ $0.id == "timers" && $0.available }) else { return }
    if saved != nil { saved = nil }
    sharedOnly = false
    if selection.tool != "timers" || snapshot == nil { select(Self.initial("timers")) }
  }

  func select(_ next:FleetToolSelection, drill:Bool = false) {
    if launch.machine != nil && !choices.contains(where:{ $0.id == next.tool }) { return }
    guard saved == nil, let choice = tools.first(where: { $0.id == next.tool }),
          !choice.available || choice.pair || next.arguments(for:choice) != nil else { return }
    if drill { path = Array((path + [selection]).suffix(12)) }
    else { path = [] }
    if next.tool != "timers",dashboard?.machines.timerTarget == launch.machine?.id {
      dashboard?.machines.timerTarget = nil
    }
    preservedArguments = nil
    selection = next
    read()
  }
  func goBack() {
    guard let old = path.popLast() else { return }
    preservedArguments = nil
    selection = old
    read()
  }
  func inspect(_ args:[String]) {
    guard let snapshot, var next = FleetToolSelection.drill(args,snapshot:snapshot) else { return }
    for key in ["--bucket","--timezone"] { next.filters[key] = selection.filters[key] }
    guard next != selection else { return }
    select(next,drill:true)
  }
  func range(_ value:String) {
    var next = selection
    next.since = value
    next.until = nil
    next.filter = nil
    next.filterBy = nil
    if !next.hourlyAllowed && next.filters["--bucket"] == "hour" { next.filters.removeValue(forKey:"--bucket") }
    select(next)
  }
  func group(_ value:String) {
    var next = selection
    next.group = value
    next.filters.removeValue(forKey:"--left")
    next.filters.removeValue(forKey:"--right")
    select(next,drill:next.until != nil)
  }
  func metric(_ value:String) {
    var next = selection
    next.metric = value
    next.filters.removeValue(forKey:"--left")
    next.filters.removeValue(forKey:"--right")
    select(next)
  }
  func version(_ field:WritableKeyPath<FleetToolSelection,String>, _ value:String) {
    guard saved == nil, chosen?.pair == true else { return }
    clear()
    selection[keyPath:field] = value
    message = canRead ? "Read the cache for these versions or review a live read." : selection.pairHint
  }

  func preview(now:Int = epoch()) {
    guard canContact, let choice = chosen, let args = request(for:choice) else { return }
    var scope = [choice.summary]
    if timerDetails { scope.append("Includes watch rules with timers and insights access.") }
    if planWindows { scope.append("Includes 5-hour and 7-day windows from the reporter’s recorded readings.") }
    else if liveOnly { scope.append("Takes a new one-time system sample. This report is available only by live read.") }
    if let saved {
      scope.append("Saved view · " + saved.id)
      if !saved.detail.isEmpty { scope.append(saved.detail) }
    } else if choice.ranged && selection.filters["--at"] == nil { scope.append("Period · " + selection.interval) }
    if !selection.group.isEmpty { scope.append("Group · " + selection.group) }
    if !selection.metric.isEmpty { scope.append("Metric · " + selection.metric) }
    if !selection.month.isEmpty { scope.append("Month · " + selection.month) }
    if !selection.before.isEmpty {
      let comparison = selection.modelComparison ? "Model revision" : "Runtime"
      scope.append(comparison + " · " + selection.before + " to " + selection.after)
    }
    for key in selection.filters.keys.sorted() {
      if let value = selection.filters[key] { scope.append(FleetSavedRoute.label(key,value)) }
    }
    if saved == nil && choice.limited { scope.append("Limit · " + String(selection.limit)) }
    if selection.filter != nil { scope.append("Includes the selected private group ID.") }
    review = .init(host:host,machineID:machineID,title:choice.title,permission:choice.permission,
                   query:selection,arguments:args,expiry:now+120,revision:generation,
                   summary:scope.joined(separator:"\n"),timerConditions:timerDetails)
  }

  var canExplainQuota:Bool {
    guard saved == nil, !sharedOnly, canContact, let machine = activeMachine,
          let choice = chosen, choice.id == "quotas", choice.permission == "insights",
          choice.switches.contains("--explain"), choice.unavailable["--explain"] == nil,
          selection.filters["--explain"] == nil else { return false }
    return FleetTools.supports090(evidence?["version"] as? String ?? machine.version)
  }

  private func quotaDrill(_ account:String,minutes:Int,at now:Int) -> FleetToolSelection? {
    guard canExplainQuota, FleetID.valid(account), QuotaPolicy.windows.contains(minutes), let choice = chosen,
          let evidence, !FleetObservationAge(evidence).stale(at:now),
          (evidence["expiresAt"] as? Int ?? 0) > now,
          let windows = snapshot?["windows"] as? [ObjectMap],
          windows.contains(where:{ $0["account"] as? String == account && $0["minutes"] as? Int == minutes &&
            $0["superseded"] as? Bool != true }) else { return nil }
    var next = selection
    next.group = minutes == 300 ? "5h":"7d"
    next.filters = ["--account":account,"--explain":""]
    next.filters["--latest"] = selection.filters["--latest"]
    return next.arguments(for:choice) == nil ? nil : next
  }

  // Leave the original table and selection intact if the user cancels.
  func reviewQuotaChange(_ account:String,minutes:Int,generation ticket:Int,now:Int = epoch()) {
    guard ticket == generation, review == nil, let choice = chosen,
          let next = quotaDrill(account,minutes:minutes,at:now), let args = next.arguments(for:choice) else { return }
    let scope = "Compare the " + next.group + " allowance for " + FleetSavedRoute.label("--account",account) +
      " with recorded usage and daily patterns on " + host + ". No provider check or setting change."
    review = .init(host:host,machineID:machineID,title:"History & changes",permission:choice.permission,
                   query:selection,arguments:["inspect",host]+args,expiry:now+120,revision:generation,
                   summary:scope,requestedQuota:next)
  }

  func confirm(_ item:FleetToolReview, now:Int = epoch()) {
    guard review?.id == item.id else { return }
    guard item.revision == generation, item.host == host, item.machineID == machineID,
          selection == item.query, canContact, item.expiry > now else { review = nil; return }
    if let next = item.requestedQuota {
      guard let account = next.filters["--account"],
            quotaDrill(account,minutes:next.group == "5h" ? 300:10080,at:now) == next else {
        review = nil
        return
      }
      path = Array((path + [selection]).suffix(12))
      selection = next
    }
    review = nil
    read(approved:item.arguments)
  }

  /// Bind automatic dashboard reads to the currently visible installation.
  /// Device and one-shot requests still use the per-query review sheet.
  var activeMachine:DashboardMachine? {
    guard let dashboard, dashboard.dashboardVisible, let current = dashboard.machines.active,
          current.id == launch.machine?.id, current.id.installation == machineID,
          current.host == host, dashboard.page == launch.section, dashboard.fleetTools == nil else { return nil }
    return current
  }
  func automaticRead(at now:Int) -> Bool {
    guard let dashboard, let current = activeMachine, current.route, current.fresh(at:now),
          !sharedOnly, preservedArguments == nil, !dashboard.machines.paused,
          route, let choice = chosen, choice.available,
          !refusedPermissions.contains(choice.permission),
          matchesSection(choice), saved == nil, !liveOnly, selection.filters["--explain"] == nil,
          choice.unsupportedReason == nil,!["lab devices","index verify","timers","doctor"].contains(choice.id),
          let name = FleetToolQuery.Name(rawValue:choice.id), name.permission.rawValue == choice.permission,
          current.pages.values.contains(where:{
            $0["permission"] as? String == choice.permission && $0["automatic"] as? Bool == true
          }) else { return false }
    if choice.access == "authorized" { return (choice.expires ?? 0) > now }
    return choice.access == "unknown" && dashboard.machines.approved(current.id,now:now)
  }

  func refreshReport() {
    guard busy.isEmpty else { return }
    if automaticRead(at:epoch()) { read() }
    else if canContact { preview() }
    else { cached() }
  }

  /// A new report can replace an allowance even before its scheduled reset.
  /// Discard the old review first, then follow normal read permissions. A
  /// request for private plan windows or an explanation is never replayed.
  func quotaChanged(_ revision:String?,observedAt:Int? = nil) {
    guard !sharedOnly, selection.tool == "quotas" || selection.tool == "accounts" || planWindows,
          let revision, let evidence, let previous = evidence["quotaRevision"] as? String,
          revision != previous, let snapshot else { return }
    if let observedAt {
      let readings = FleetQuotaFreshness.windows(snapshot)
      if !readings.isEmpty && readings.allSatisfy({ $0.observed > observedAt }) { return }
    }
    if planWindows || saved?.explainsQuota == true {
      clear()
      message = "An allowance changed. Review a new read for the current details."
      return
    }
    if selection.filters.removeValue(forKey:"--explain") != nil, path.last?.tool == "quotas" {
      selection = path.removeLast()
    }
    read(automatic:launch.machine != nil)
  }

  func refreshResourceIfDue(at now:Int) {
    guard showingResource, busy.isEmpty, review == nil, !validationInFlight,
          ["impact live","disk live"].contains(selection.tool), chosen?.access == "authorized",
          lastLiveAt > 0, now - lastLiveAt >= 60, let current = activeMachine,
          dashboard?.machines.approved(current.id,now:now) == true, automaticRead(at:now),
          let choice = chosen, let args = request(for:choice) else { return }
    read(approved:args,automatic:false,retainingCache:true)
    lastLiveAt = now
  }

  private func read(approved:[String]? = nil, automatic:Bool = true, retainingCache:Bool = false,
                    recovery:String? = nil) {
    if !retainingCache { clear() }
    guard !sharedOnly, launch.machine == nil || activeMachine != nil else { return }
    guard preservedArguments == nil else {
      message = "The previous filters are unavailable. Choose a report or refresh access."
      return
    }
    if saved == nil && chosen?.pair == true && !selection.pairReady {
      message = selection.pairHint
      return
    }
    guard canRead, let choice = chosen, let args = request(for:choice) else { return }
    let live = approved != nil
    if liveOnly && !live {
      message = planWindows ? "Plan windows require costs and insights access. Review a live read to see them." :
        "This selection requires a new system sample. Review a live read to request it."
      return
    }
    guard !live || (canContact && args == approved) else { return }
    if !live && launch.machine != nil {
      let valid = choice.access == "authorized" && (choice.expires ?? 0) > epoch()
      if refusedPermissions.contains(choice.permission) || (!valid && !(canContact && choice.access == "unknown")) {
        message = choice.unsupportedReason ?? "No current grant for the saved report. Refresh access to check permissions."
        return
      }
    }
    let source = live ? "live" : "cached"
    if live { lastLiveAt = epoch() }
    let request = ["manage"] + args + ["--expected-id",machineID,"--source",source,"--json"]
    let refresh = !live && automatic && automaticRead(at:epoch())
    ask(request,status:live ? "Reading \(host)…" : "Reading local cache…",failed:{ [weak self] reason in
      guard let self else { return }
      if live, reason == FleetOperator.denied.message, self.activeMachine != nil {
        self.refusedPermissions.insert(choice.permission)
        self.dashboard?.machines.consent = nil
        self.refreshRoute(refusal:reason)
      } else if refresh, self.automaticRead(at:epoch()) {
        self.read(approved:args,automatic:false)
      } else if retainingCache {
        // A refusal can invalidate the old receipt. Ask the engine to
        // revalidate it before showing any of its bytes again.
        self.read(automatic:false,recovery:reason)
      } else {
        self.message = recovery ?? reason
      }
    }) { [weak self] value in
      guard let self else { return }
      guard self.launch.machine == nil || self.activeMachine != nil else { self.clear(); return }
      let now = epoch()
      guard self.saved?.matches(value) ?? (value["view"] == nil),
            let meta = value["fleet"] as? ObjectMap, meta["host"] as? String == self.host,
            meta["machineID"] as? String == self.machineID, meta["source"] as? String == source,
            let expiry = meta["expiresAt"] as? Int, expiry > now,
            let stamp = meta["sampledAt"] as? Int, stamp > 0, stamp <= now+10,
            !self.planWindows || (live && meta["permissions"] as? [String] == ["costs","insights"]),
            meta["permission"] as? String == choice.permission, value["tool"] as? String == choice.id else {
        self.clear()
        self.message = "Report expired or did not match this machine and tool. Check access and try again."
        return
      }
      if choice.id == "storage writers" {
        let expected = self.saved?.wholeSamples ?? (self.selection.filters["--whole-samples"] != nil)
        guard StorageWriterRoute.sampleMode(value) == expected else {
          self.clear()
          self.message = "The writer report did not match the sample selection. Refresh the report."
          return
        }
      }
      if choice.id == "quotas" {
        let requested = self.saved?.explainsQuota ?? (self.selection.filters["--explain"] != nil)
        let reported = value["selections"] as? [String:String] ?? [:]
        guard requested == (reported["--explain"] == ""),
              !requested || self.saved != nil || reported == self.selection.filters else {
          self.clear()
          self.message = "The allowance report did not match the selected account or explanation."
          return
        }
      }
      if choice.id == "timers" {
        let withRules = self.timerDetails
        let selected = (value["selections"] as? [String:String])?["--timer"]
        let filter = self.saved?.timerID ?? self.selection.filters["--timer"]
        guard value["includesConditions"] as? Bool == withRules,
              !withRules || meta["permissions"] as? [String] == ["timers","insights"],
              let list = WatchdogList(value,local:false), selected == filter,
              list.rows.allSatisfy({ (withRules || $0.mode != "condition") && (filter == nil || filter == $0.id) })
        else {
          self.clear()
          self.message = "Timer scope changed. Refresh access and review the report again."
          return
        }
      }
      var report = value
      if let key = self.saved?.filter ?? self.selection.filter, let group = self.saved?.filterBy ?? self.selection.filterBy {
        report["filterBy"] = group
        report["filter"] = key
      }
      if retainingCache { self.generation += 1 }
      self.snapshot = report
      self.message = recovery ?? ""
      self.selectionCurrent = (FleetToolAction.restores[choice.id] != nil || choice.id == "storage") &&
        !FleetObservationAge(meta).stale(at:now)
      self.nextValidation = now + 15
      if refresh, self.automaticRead(at:now) {
        self.read(approved:args,automatic:false,retainingCache:true)
      }
    }
  }

  func cached() { guard busy.isEmpty else { return }; read(automatic:false) }

  /// Recheck the exact cached observation *after* choosing the destination.
  /// Never forward the path or retry a cache miss as a network request.
  func exportCSV(to file:URL, generation ticket:Int) {
    guard generation == ticket, canExport, file.isFileURL, let choice = chosen,
          let args = request(for:choice), let observed = evidence?["sampledAt"] as? Int,
          let expiry = evidence?["expiresAt"] as? Int else { return }
    message = ""
    let command = ["manage"] + args + ["--expected-id",machineID,"--source","cached","--csv"]
    ask(command,status:"Checking the cached report…") { [weak self] value in
      guard let self else { return }
      guard self.canExport, expiry > epoch(), value["tool"] as? String == choice.id,
            self.saved?.matches(value) ?? (value["view"] == nil),
            let fleet = value["fleet"] as? ObjectMap, fleet["host"] as? String == self.host,
            fleet["source"] as? String == "cached", fleet["machineID"] as? String == self.machineID,
            fleet["permission"] as? String == choice.permission, fleet["sampledAt"] as? Int == observed,
            fleet["expiresAt"] as? Int == expiry, let document = value["csv"] as? String, !document.isEmpty else {
        self.message = "The cached report changed or expired. Read the cache again before exporting."
        return
      }
      do {
        try Data(document.utf8).write(to:file,options:.atomic)
        self.message = "Saved the displayed report as CSV."
      } catch {
        self.message = "The CSV could not be saved. Check the destination and available space."
      }
    }
  }
  func tick(now:Int) {
    if let review, review.expiry <= now { self.review = nil }
    if selectionCurrent, let evidence, FleetObservationAge(evidence).stale(at:now) { selectionCurrent = false }
    guard let expiry = evidence?["expiresAt"] as? Int else { return }
    if now >= expiry || (evidence?["sampledAt"] as? Int ?? 0) > now+10 {
      clear()
      if let current = activeMachine, current.id == dashboard?.machines.consent?.target {
        dashboard?.machines.consent = nil
      }
      message = "Report access expired. Check the grant before reading again."
      return
    }
    guard now >= nextValidation, !validationInFlight else { return }
    nextValidation = now + 15
    validationInFlight = true
    let ticket = generation, name = host, context = EngineContext.active
    work.async { [weak self, query] in
      let latest = try? EngineContext.$active.withValue(context ?? EngineContext.fixture()) {
        try query(["manage","tools",name,"--json"])
      }
      DispatchQueue.main.async { [weak self] in
        guard let self, ticket == self.generation else { return }
        self.validationInFlight = false
        let tools = latest?["tools"] as? [ObjectMap] ?? []
        let item = tools.first { $0["name"] as? String == self.selection.tool }
        let state = item?["access"] as? String
        let cachedGrant = state == "authorized" && (item?["expiresAt"] as? Int ?? 0) >= expiry
        // A live-only sample leaves no on-disk receipt. Unknown is expected
        // until another report has been read under this grant.
        let ephemeral = self.liveOnly && state == "unknown" && self.evidence?["source"] as? String == "live"
        let insights = tools.contains { $0["permission"] as? String == "insights" &&
          $0["access"] as? String == "authorized" && ($0["expiresAt"] as? Int ?? 0) >= expiry }
        guard !self.timerDetails || insights,
              latest?["host"] as? String == name, latest?["enrolled"] as? Bool == true,
              latest?["machineID"] as? String == self.machineID, cachedGrant || ephemeral else {
          self.clear()
          self.route = false
          if self.activeMachine != nil { self.dashboard?.machines.consent = nil }
          self.message = "Report access changed. Refresh the machine list to check permissions."
          return
        }
        self.route = latest?["controlRoute"] as? Bool == true
        if self.launch.machine != nil {
          self.tools = tools.compactMap { FleetToolChoice($0) } +
            (latest?["unsupported"] as? [ObjectMap] ?? []).compactMap { FleetToolChoice($0,local:true) }
        }
        self.offersFolderScan = FleetToolAction.offers(.folderScan,in:latest ?? [:])
        self.offersFolderSchedule = FleetToolAction.offers(.folderSchedule,in:latest ?? [:])
        let role = self.hosts.first { $0["host"] as? String == name }?["role"] as? String ?? ""
        let current = FleetToolAction.permittedAdminActions(latest ?? [:],role:role)
        if self.adminActions != current { self.adminActions = current }
        self.accessNote = self.route ? "" : latest?["reason"] as? String ?? "Cached reads only."
        self.quotaChanged(latest?["quotaRevision"] as? String)
        self.refreshResourceIfDue(at:epoch())
      }
    }
  }
}

struct FleetToolTable: View {
  let report: ObjectMap
  let canManage: Bool
  let canRestore: Bool
  let open: (FleetToolAction) -> Void
  private func grid(_ rows:[ObjectMap]) -> some View {
    Grid(alignment:.leading,horizontalSpacing:18,verticalSpacing:11) {
      GridRow {
        Text("Measurement")
        Text("Value").gridColumnAlignment(.trailing)
        Text("Evidence").frame(maxWidth:.infinity,alignment:.leading)
      }.foregroundStyle(soft).font(.callout.weight(.semibold))
      ForEach(rows.indices,id:\.self) { index in
        Divider()
        GridRow(alignment:.top) {
          Text(rows[index]["title"] as? String ?? "—").fontWeight(.medium)
          Text(rows[index]["value"] as? String ?? "—").fontWeight(.semibold).monospacedDigit()
            .foregroundStyle(accent).multilineTextAlignment(.trailing)
          VStack(alignment:.leading,spacing:6) {
            Text(rows[index]["note"] as? String ?? "").foregroundStyle(soft)
            rowActions(rows[index])
          }.frame(maxWidth:.infinity,alignment:.leading)
        }
      }
    }.font(.body)
  }
  @ViewBuilder private func rowActions(_ row:ObjectMap) -> some View {
    if let action = FleetToolAction(item:row,report:report) {
      HStack(spacing:8) {
        Button(action.title) { open(action) }
        if let scan = FleetToolAction(item:row,report:report,scan:true) {
          Button(scan.title) { open(scan) }
        }
      }.disabled(!canManage || (FleetToolAction.restores.values.contains(action.operation) && (!canRestore || action.expires <= epoch())))
        .help("Open a prefilled Fleet action for review. No request is sent yet.")
      if action.cost {
        Text("Requires insights, incident-control, costs and costs-control.").font(.caption).foregroundStyle(soft)
      }
    }
  }

  var body: some View {
    let display = report["display"] as? ObjectMap ?? [:]
    let rows = display["rows"] as? [ObjectMap] ?? []
    ScrollView {
      VStack(alignment:.leading,spacing:12) {
        Text(display["title"] as? String ?? "Report").font(.title2.weight(.semibold))
        if let subtitle = display["subtitle"] as? String, !subtitle.isEmpty {
          Text(subtitle).foregroundStyle(soft)
        }
        ForEach(display["notes"] as? [String] ?? [], id:\.self) { note in
          Text(note).font(.callout).foregroundStyle(soft)
        }
        if rows.contains(where:{ $0["actionKind"] as? String == "finance-backup" }) {
          Text("Restore uses a fresh Cost backups report. " + FleetToolAction.financeHelp)
            .font(.callout).foregroundStyle(soft)
        } else if rows.contains(where:{ $0["actionKind"] as? String == "backup" }) {
          Text("Restore uses a fresh Archive status report. " + FleetToolAction.archiveHelp)
            .font(.callout).foregroundStyle(soft)
        } else if !canManage && rows.contains(where: { $0["actionID"] != nil }) {
          Text("Actions require an operator enrollment, a fresh connection and separate permission.")
            .font(.callout).foregroundStyle(soft)
        }
        if rows.isEmpty {
          ContentUnavailableView("No measurements",systemImage:"chart.bar",
                                 description:Text("This report contains no eligible observations."))
        } else {
          grid(rows)
        }
      }.textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding(16)
    }.background(panelSurface,in:RoundedRectangle(cornerRadius:12))
  }
}

/// A new request can deliver an older process observation. Use the reporter's
/// freshness cutoff independently of the grant's display deadline.
struct FleetObservationAge {
  let observed:Int, captured:Int, freshUntil:Int
  private let stale:Bool

  init(_ meta:ObjectMap) {
    captured = meta["sampledAt"] as? Int ?? 0
    observed = meta["observedAt"] as? Int ?? captured
    freshUntil = meta["freshUntil"] as? Int ?? (captured+151)
    stale = meta["stale"] as? Bool == true
  }

  func stale(at now:Int) -> Bool {
    stale || now >= freshUntil || observed > now+5 || now-captured > 150
  }
}

private struct FleetCaptureLabel: View {
  let source: String, access: String, context: String
  let reading:FleetObservationAge
  let expiry: Int
  let partial: Bool

  init(_ meta:ObjectMap, partial:Bool) {
    self.partial = partial
    reading = FleetObservationAge(meta)
    expiry = meta["expiresAt"] as? Int ?? 0
    let host = meta["host"] as? String ?? "—"
    let origin = meta["source"] as? String == "live" ? "Live read" : "Cache"
    source = origin + " · " + host
    let end = dateAt(expiry).formatted(date:.abbreviated,time:.shortened)
    access = "Expires " + end
    let name = meta["platform"] as? String ?? "—"
    let version = meta["version"] as? String ?? "—"
    var detail = ["Captured " + dateAt(reading.captured).formatted(),name,"AgentMeter " + version]
    if meta["observedAt"] != nil {
      detail.insert("Observed " + dateAt(reading.observed).formatted(),at:0)
    }
    context = detail.joined(separator:" · ")
  }

  private func age(at now:Int) -> some View {
    let old = reading.stale(at:now)
    let age = duration(max(0,now-reading.observed)) + " ago"
    let message = now >= expiry ? "Expired" : old ? "Stale · " + age : age
    let color:Color = old || now >= expiry ? .orange : soft
    return Text(message).foregroundStyle(color)
  }

  var body: some View {
    HStack(spacing:10) {
      Label(source,systemImage:"desktopcomputer").fontWeight(.semibold).foregroundStyle(accent)
      TimelineView(.periodic(from:.now,by:1)) { tick in age(at:stamp(tick.date)) }
      if partial { Text("Partial coverage").foregroundStyle(.orange) }
      Spacer(minLength:0)
      Text(access).foregroundStyle(soft)
    }.font(.callout.monospacedDigit()).help(context)
  }
}

private struct FleetActionsMenu:View {
  @ObservedObject var model:FleetToolModel
  let selected:(FleetToolAction) -> Void
  private var groups:[String:[ObjectMap]] {
    let available = model.actions.filter { !FleetToolAction.selectedTimerOperations.contains($0["name"] as? String ?? "") }
    return Dictionary(grouping:available,by:{ $0["required"] as? String ?? "" })
  }
  private func group(_ scope:String,entries:[ObjectMap]) -> some View {
    Menu(scope) {
      ForEach(entries.indices,id:\.self) { index in
        let entry = entries[index]
        let op = entry["name"] as? String ?? ""
        let label = FleetToolAction.shortcuts[op] ?? op
        Button(label + "…") {
          guard model.canManage(op), entry["eligibleRole"] as? Bool == true,
                let intent = FleetToolAction(shortcut:op,host:model.host,target:model.machineID) else { return }
          selected(intent)
        }.disabled(!model.canManage(op) || entry["eligibleRole"] as? Bool != true)
          .help(entry["description"] as? String ?? "")
      }
    }
  }
  var body:some View {
    let all = groups
    Menu("Actions") {
      if !model.canManage { Text("Requires an operator role and fresh connection.") }
      Text("Select an action to review its scope and permissions.")
      Divider()
      ForEach(all.keys.sorted(),id:\.self) { key in group(key,entries:all[key] ?? []) }
    }.frame(width:85).help("Review a managed action. No request is sent until Review.")
  }
}

struct FleetToolsView: View {
  @StateObject private var model: FleetToolModel
  @State private var showSaved = false
  @State private var showFilters = false
  @State private var visit:DashboardMachines.Consent?
  let dashboard:Store?
  let machine:DashboardMachine?
  let leave: (Bool,String,FleetToolAction?) -> Void
  init(launch:FleetToolLaunch, query:FleetToolModel.Query? = nil, dashboard:Store? = nil,
       leave:@escaping (Bool,String,FleetToolAction?) -> Void) {
    _model = StateObject(wrappedValue:query.map { FleetToolModel(launch,dashboard:dashboard,query:$0) }
                         ?? FleetToolModel(launch,dashboard:dashboard))
    self.dashboard = dashboard
    machine = launch.machine
    self.leave = leave
  }

  private func machine(wide:Bool) -> some View {
    HStack(spacing:wide ? 12:8) {
      Button("Dashboard",systemImage:"chevron.left") { leave(false,model.host,nil) }
        .keyboardShortcut(.cancelAction)
      if wide { Text("Fleet tools").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader) }
      Picker("Machine",selection:Binding(get:{model.host},set:model.selectHost)) {
        if model.host.isEmpty { Text("Choose a machine…").tag("") }
        ForEach(model.hosts.indices,id:\.self) { index in
          let row = model.hosts[index]
          let name = row["host"] as? String ?? ""
          Text([name,row["platform"] as? String,row["state"] as? String].compactMap{$0}.joined(separator:" · "))
            .tag(name)
        }
      }.labelsHidden().frame(minWidth:104,maxWidth:310).disabled(model.hosts.isEmpty).help(model.hostTitle)
      Button { model.start() } label: { Image(systemName:"arrow.clockwise") }
        .accessibilityLabel("Refresh cached machine list").help("Refresh the local inventory without contacting a machine.")
      Spacer(minLength:4)
      Button(wide ? "Saved views…" : "Views…") { showSaved = true }
        .accessibilityLabel("Saved views")
        .disabled(model.machineID.isEmpty || !model.busy.isEmpty || model.saved != nil)
      if !model.actions.isEmpty {
        FleetActionsMenu(model:model) { intent in leave(true,model.host,intent) }
      }
      Button("Fleet access") { leave(true,model.host,nil) }.help("Return to Fleet management on this computer.")
    }
  }

  private func selector(_ label:String, values:[String], current:String, change:@escaping (String) -> Void) -> some View {
    Picker(label,selection:Binding(get:{current},set:change)) {
      ForEach(values,id:\.self) { value in Text(value).tag(value) }
    }.frame(maxWidth:190)
  }

  private var reportPicker: some View {
    HStack(spacing:10) {
      if !model.path.isEmpty {
        Button { model.goBack() } label: { Image(systemName:"chevron.backward") }
          .accessibilityLabel("Previous report").help("Return to the previous saved selection.")
      }
      if let view = model.saved {
        Label(view.id,systemImage:"bookmark.fill").fontWeight(.semibold).lineLimit(1)
        Text(model.chosen?.title ?? view.tool).lineLimit(1)
        Button("Exit view") { model.exitSaved() }
      } else {
      Picker("Dashboard section",selection:Binding(get:{model.chosen?.area ?? ""},set:model.area)) {
        ForEach(model.areas,id:\.self) { name in Text(name).tag(name) }
      }.labelsHidden().frame(width:120)
      Picker("Report",selection:Binding(get:{model.selection.tool},set:{ model.select(FleetToolModel.initial($0)) })) {
        ForEach(model.choices.filter(\.available)) { choice in Text(choice.label).tag(choice.id) }
        if model.choices.contains(where: { !$0.available }) {
          Divider()
          ForEach(model.choices.filter { !$0.available }) { choice in
            Text("Restricted · " + choice.title).tag(choice.id)
          }
        }
      }.labelsHidden().frame(minWidth:160,maxWidth:290)
      }
      Spacer(minLength:4)
      if model.chosen?.available == true {
        Button("Read cache") { model.cached() }.disabled(!model.canRead || model.liveOnly)
        Button("Review live read…") { model.preview() }.disabled(!model.canContact)
          .help("Review one read from the selected machine. Requires an expiring grant.")
      }
    }
  }

  private func filters(_ choice:FleetToolChoice) -> some View {
    HStack(spacing:10) {
      if choice.ranged && model.selection.filters["--at"] == nil {
        if model.selection.until != nil {
          Menu("Selection") {
            ForEach(FleetToolSelection.periods,id:\.self) { value in Button(value) { model.range(value) } }
          }.help(model.selection.interval).frame(width:110)
        } else {
          selector("Period",values:FleetToolSelection.periods,current:model.selection.since,change:model.range)
            .frame(width:112)
        }
      }
      if !choice.groups.isEmpty && !(choice.id == "storage writers" && model.snapshot != nil) {
        selector("Group",values:choice.groups,
                 current:model.selection.group.isEmpty ? choice.groups[0] : model.selection.group,
                 change:model.group).frame(maxWidth:148)
      }
      if !choice.metrics.isEmpty {
        selector("Metric",values:choice.metrics,
                 current:model.selection.metric.isEmpty ? choice.metrics[0] : model.selection.metric,
                 change:model.metric).frame(maxWidth:154)
      }
      if choice.id == "finance" {
        Picker("Month",selection:Binding(get:{model.selection.month}, set:{ value in
          var next = model.selection; next.month = value; model.select(next)
        })) {
          Text("Current month").tag("")
          ForEach(0..<24,id:\.self) { index in
            let prior = Calendar(identifier:.gregorian).date(byAdding:.month,value:-index,to:Date()) ?? Date()
            let parts = Calendar(identifier:.gregorian).dateComponents([.year,.month],from:prior)
            Text(prior.formatted(.dateTime.month(.wide).year()))
              .tag(String(format:"%04d-%02d",parts.year ?? 0,parts.month ?? 0))
          }
        }.frame(maxWidth:220)
      }
      if choice.pair {
        let variant = model.selection.modelComparison
        TextField(variant ? "Before ID" : "Before · 1.0",text:Binding(get:{model.selection.before},set:{model.version(\.before,$0)}))
          .frame(maxWidth:120).accessibilityLabel(variant ? "Earlier revision ID" : "Earlier runtime version")
        TextField(variant ? "After ID" : "After · 1.1",text:Binding(get:{model.selection.after},set:{model.version(\.after,$0)}))
          .frame(maxWidth:120).accessibilityLabel(variant ? "Later revision ID" : "Later runtime version")
      }
      if choice.limited {
        Picker("Rows",selection:Binding(get:{model.selection.limit},set:{ value in
          var next = model.selection; next.limit = value; model.select(next)
        })) {
          ForEach([20,50,100],id:\.self) { Text(String($0)).tag($0) }
        }.frame(maxWidth:106)
      }
      if choice.ranged || !choice.fields.isEmpty {
        let count = model.selection.filters.count
        Button(count == 0 ? "Filters…" : "Filters (\(count))…") { showFilters = true }
          .disabled(!model.busy.isEmpty)
      }
      Spacer(minLength:4)
      let combined = model.planWindows || model.timerDetails
      let access = model.snapshot == nil ? (combined ? "checked on read" : choice.access) : "authorized"
      let scope = model.planWindows ? "Costs + insights" : model.timerDetails ? "Timers + insights" : choice.permission.capitalized
      Text(choice.available ? "\(scope) access · \(access)" : "Restricted")
        .font(.callout).foregroundStyle(soft)
    }
  }

  private func saveCSV() {
    guard model.canExport else { return }
    let ticket = model.generation
    let panel = NSSavePanel()
    panel.title = "Export the displayed report"
    panel.message = "Includes the machine alias, installation ID and masked groups. Export uses the local cache."
    panel.allowedContentTypes = [.commaSeparatedText]
    panel.nameFieldStringValue = "AgentMeter-" + model.selection.tool.replacingOccurrences(of:" ",with:"-") + ".csv"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    model.exportCSV(to:url,generation:ticket)
  }

  private func open(_ intent:FleetToolAction) {
    guard model.canManage(intent.operation), intent.expires > epoch(),
          intent.machineID == model.machineID, intent.host == model.host,
          machine == nil || model.activeMachine != nil else { return }
    leave(true,model.host,intent)
  }

  @ViewBuilder private func detail(_ report:ObjectMap) -> some View {
    if model.chosen?.id == "timers" {
      ManagedWatchdogs(model:model,report:report,open:open)
    } else {
      reportDetail(report)
    }
  }

  @ViewBuilder private func reportDetail(_ report:ObjectMap) -> some View {
    switch model.chosen?.display {
    case "storage":
      let ticket = model.generation
      StorageView(snapshot:report,managedModel:machine == nil ? nil : model,onReviewAction:open,
                  onReviewScan:model.canReviewFolderScan ? { id in
        guard let intent = model.folderScanReview(id,generation:ticket) else { return }
        leave(true,intent.host,intent)
      } : nil,onInspect:model.inspect)
    case "writers": StorageWriterView(snapshot:report,onInspect:model.inspect)
    default:
      if let machine {
        let section = model.launch.section
        let decorated = machine.decorate(report,page:section)
        switch section {
        case .agents,.execution,.performance,.liveIO:
          MachineActivityView(report:decorated,model:model,open:open)
        case .history,.quotas,.analytics,.costs:
          MachineUsageView(report:decorated,model:model,open:open)
        case .local,.lab,.diagnostics,.incidents,.security,.settings:
          MachineSystemView(report:decorated,model:model,open:open)
        default: FleetToolTable(report:report,canManage:model.canManage,canRestore:false,open:open)
        }
      } else {
        let restore = FleetToolAction.restores[model.selection.tool] ?? ""
        FleetToolTable(report:report,canManage:model.canManage,canRestore:model.canManage(restore),open:open)
      }
    }
  }

  @ViewBuilder private var content: some View {
    if let report = model.snapshot, let meta = model.evidence {
      let display = report["display"] as? ObjectMap ?? [:]
      VStack(alignment:.leading,spacing:10) {
        HStack(spacing:10) {
          FleetCaptureLabel(meta,partial:display["partial"] as? Bool == true)
          if model.chosen?.csv == true {
            Button("CSV…",systemImage:"square.and.arrow.up",action:saveCSV)
              .accessibilityLabel("Export displayed report as CSV").disabled(!model.canExport)
              .help("Export a checked copy from the local cache. Includes the machine alias and installation ID.")
          }
        }
        if !model.message.isEmpty { Text(model.message).font(.callout).textSelection(.enabled) }
        detail(report).id(model.generation)
      }
    } else if !model.busy.isEmpty {
      ProgressView(model.busy).frame(maxWidth:.infinity,maxHeight:.infinity)
    } else {
      let issue = model.chosen?.available == false ? model.chosen?.summary ?? "" : model.message
      let detail = [issue,model.accessNote.isEmpty ? "" : model.accessNote].filter { !$0.isEmpty }.joined(separator:"\n")
      ContentUnavailableView(model.chosen?.title ?? "Machine reports",
                             systemImage:model.chosen?.available == false ? "lock":"desktopcomputer",
                             description:Text(detail))
    }
  }

  private func confirm(_ item:FleetToolReview) -> some View {
    VStack(alignment:.leading,spacing:14) {
      Text("Read \(item.title) from \(item.host)?").font(.title2.weight(.semibold))
      Text("Installation · " + item.machineID).monospaced().textSelection(.enabled)
      ScrollView {
        Text(item.summary).fixedSize(horizontal:false,vertical:true)
          .frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
      }.frame(maxHeight:218)
      Text(item.consent(liveOnly:model.liveOnly))
        .foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
      HStack {
        Spacer()
        Button("Cancel") { model.review = nil }.keyboardShortcut(.cancelAction)
        Button("Read from \(item.host)") { model.confirm(item) }.buttonStyle(.borderedProminent)
      }
    }.padding(22).frame(width:480).background(ink)
  }

  private func reviewVisit(_ request:DashboardMachines.Consent) -> some View {
    VStack(alignment:.leading,spacing:14) {
      Text("Read reports from " + request.target.host + "?").font(.title2.weight(.semibold))
      Text(request.target.installation ?? "").monospaced().textSelection(.enabled)
      Text("For 15 minutes, opening a section or changing a filter can request usage, process, storage and cost reports. The visible Performance or Live I/O page can refresh once a minute. The reporter checks its grants on every read. Authorized replies may be cached here until access expires.")
      Text("Switching computers or hiding the dashboard ends this approval. One-time samples and changes still require separate review.").foregroundStyle(soft)
      HStack {
        Spacer()
        Button("Cancel") { visit = nil }.keyboardShortcut(.cancelAction)
        Button("Enable live reports") {
          visit = nil
          guard let dashboard, request.target == model.activeMachine?.id else { return }
          dashboard.machines.authorize(request,now:epoch())
          if dashboard.machines.approved(request.target,now:epoch()) {
            model.sharedOnly = false
            model.refreshReport()
          }
        }.buttonStyle(.borderedProminent).disabled(request.target != model.activeMachine?.id)
      }
    }.padding(22).frame(width:460).background(ink)
  }

  private func inlineMenu(_ host:DashboardMachine, dashboard:Store) -> some View {
    Menu {
      if model.launch.section == .diagnostics {
        Menu("Diagnostic reports") {
          ForEach(model.choices.filter(\.available)) { choice in
            Button(choice.title) {
              model.sharedOnly = false
              model.select(model.initialSelection(choice.id),drill:choice.id != "diagnose")
            }
          }
          Button("Shared report") { model.sharedOnly = true }
        }
        if !model.sharedOnly,model.chosen?.id == "diagnose" {
          Button("Filters…") { showFilters = true }
        }
        Divider()
      }
      if model.chosen?.available == true {
        Button("Read saved report") { model.sharedOnly = false; model.cached() }
          .disabled(!model.canRead || model.liveOnly)
        Button("Review one live read…") { model.sharedOnly = false; model.preview() }.disabled(!model.canContact)
        if model.canExport { Button("Export this report as CSV…",action:saveCSV) }
        if !model.sharedOnly && model.chosen?.id == "storage" { Button("Filters…") { showFilters = true } }
      }
      Button("Refresh access") { model.sharedOnly = false; model.start() }.disabled(!model.busy.isEmpty)
      if dashboard.machines.approved(host.id,now:epoch()) {
        Button("End live visit") { dashboard.machines.consent = nil }
      } else if host.route && model.canContact && !model.liveOnly &&
                ["authorized","unknown"].contains(model.chosen?.access ?? "") {
        Button("Enable live reports…") { visit = .init(target:host.id,requested:epoch()) }
      }
      if !dashboard.machines.paused && model.automaticRead(at:epoch()) {
        Button("Use cached reports only") {
          dashboard.machines.consent = nil
          dashboard.machines.paused = true
          if !model.liveOnly { model.cached() }
        }
      }
      Divider()
      Button("All reports and saved views…") { leave(false,host.host,nil) }
      Button("Manage access…") { leave(true,host.host,nil) }
    } label: { Image(systemName:"ellipsis.circle") }
      .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
      .accessibilityLabel("Machine report options").help("Report options and Fleet access")
  }

  private func inlineHeader(_ host:DashboardMachine, dashboard:Store) -> some View {
    let storage = dashboard.managedStorageHeader
    let selection = Binding<String>(get:{ model.sharedOnly ? "@shared" : model.selection.tool },set:{ value in
      model.sharedOnly = value == "@shared"
      if !model.sharedOnly { model.select(model.initialSelection(value)) }
    })
    return HStack(spacing:10) {
      if storage {
        DashboardSectionHeading(store:dashboard).fixedSize(horizontal:true,vertical:false).layoutPriority(2)
        Spacer(minLength:0)
        DashboardMachineHeading(store:dashboard)
      }
      if !model.path.isEmpty && !model.sharedOnly {
        Button { model.goBack() } label: { Image(systemName:"chevron.backward") }
          .accessibilityLabel("Previous report")
      }
      if model.chosen != nil && !storage {
        inlineReports(selection).labelsHidden().frame(minWidth:134,idealWidth:172,maxWidth:196)
      }
      if !model.busy.isEmpty { ProgressView().controlSize(.small).help(model.busy) }
      if !model.sharedOnly, let meta = model.evidence {
        let age = FleetObservationAge(meta)
        TimelineView(.periodic(from:.now,by:5)) { clock in
          let now = stamp(clock.date)
          let source = meta["source"] as? String == "live" ? "Live read" : "Cached"
          let partial = (model.snapshot?["display"] as? ObjectMap)?["partial"] as? Bool == true
          let state = age.stale(at:now) ? "Stale · " : partial ? "Partial · " : ""
          Text(state + source + " · " + duration(max(0,now-age.observed)) + " ago")
            .font(.callout.monospacedDigit()).foregroundStyle(age.stale(at:now) ? Color.orange : soft)
            .help("Observed " + dateAt(age.observed).formatted() + " · Access expires " +
                  dateAt(meta["expiresAt"] as? Int ?? 0).formatted())
        }
      }
      if !storage { Spacer(minLength:0) }
      if storage && model.chosen != nil {
        Menu("Reports") { inlineReports(selection).pickerStyle(.inline) }
          .fixedSize().help("Storage reports and writer details")
      }
      if !model.sharedOnly, let choice = model.chosen {
        if !model.automaticRead(at:epoch()) && model.canContact {
          if choice.access == "unknown" && !model.liveOnly && host.route && !["timers","doctor"].contains(choice.id) {
            Button("Live reports…") { visit = .init(target:host.id,requested:epoch()) }
          } else {
            Button("Review live read…") { model.preview() }
          }
        } else if choice.id != "storage" || model.snapshot == nil {
          Button("Refresh",systemImage:"arrow.clockwise") { model.refreshReport() }
            .disabled(!model.canRead)
        }
        if !model.actions.isEmpty && model.canManage {
          FleetActionsMenu(model:model,selected:open)
        }
      }
      inlineMenu(host,dashboard:dashboard)
    }.lineLimit(1).frame(minHeight:storage ? 35:24)
  }

  private func inlineReports(_ selection:Binding<String>) -> some View {
    Picker("Report",selection:selection) {
      ForEach(model.choices.filter(\.available)) { choice in Text(choice.title).tag(choice.id) }
      Divider()
      Text("Shared report").tag("@shared")
    }
  }

  @ViewBuilder private func embedded(_ host:DashboardMachine, dashboard:Store) -> some View {
    if model.launch.section == .diagnostics,
       model.sharedOnly || model.chosen?.id == "diagnose" || model.chosen == nil {
      let snapshot = !model.sharedOnly && model.activeMachine?.id == host.id ? model.snapshot:nil
      VStack(alignment:.leading,spacing:8) {
        if !model.sharedOnly, model.busy.isEmpty,!model.message.isEmpty,model.message != FleetTools.cacheMiss.message {
          Text(verbatim:model.message).font(.callout).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
        }
        MachineDiagnosticsOverview(store:dashboard,host:host,snapshot:snapshot) {
          if !model.busy.isEmpty { ProgressView().controlSize(.small).accessibilityLabel(model.busy) }
          inlineMenu(host,dashboard:dashboard)
        }
      }
    } else { embeddedReport(host,dashboard:dashboard) }
  }

  @ViewBuilder private func embeddedReport(_ host:DashboardMachine,dashboard:Store) -> some View {
    VStack(alignment:.leading,spacing:10) {
      inlineHeader(host,dashboard:dashboard)
      if !model.sharedOnly, let choice = model.chosen, choice.id != "storage" {
        filters(choice)
      }
      if !model.sharedOnly && model.busy.isEmpty && (!model.message.isEmpty || !model.accessNote.isEmpty) {
        let note = model.message == FleetTools.cacheMiss.message ?
          "No saved report matches this selection." : model.message
        Text([note,model.accessNote].filter { !$0.isEmpty }.joined(separator:" "))
          .font(.callout).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
      }
      if !model.sharedOnly, let snapshot = model.snapshot, model.activeMachine?.id == host.id {
        detail(snapshot).id(model.generation)
          .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
      } else if !model.sharedOnly,model.chosen?.id == "timers" {
        let message = model.chosen?.access == "blocked" ? model.chosen?.summary :
          model.timerDetails ? "Review a read with timers and insights access to include watch rules." :
          "Review a live read to inspect countdowns and check-in timers. A timers grant is required."
        ContentUnavailableView("Timers on " + host.host,systemImage:"timer",
                               description:Text(verbatim:message ?? "Check timer access."))
      } else if !model.sharedOnly,model.chosen?.id == "doctor" {
        ContentUnavailableView("Developer checks on " + host.host,systemImage:"stethoscope",
          description:Text("Open System & drivers for shared readings, or review a live inventory with Insights access."))
      } else {
        DashboardSharedPage(host:host,page:model.launch.section)
          .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
      }
    }
  }

  private var workspace: some View {
    VStack(alignment:.leading,spacing:12) {
      ViewThatFits(in:.horizontal) {
        machine(wide:true)
        machine(wide:false)
      }
      Divider()
      if let choice = model.chosen {
        reportPicker
        if let view = model.saved {
          Text([view.liveOnly ? "Live only" : "",view.detail,"Exit this view to change filters or drill into a chart."].filter { !$0.isEmpty }.joined(separator:" · "))
            .font(.callout).foregroundStyle(soft)
        } else { filters(choice) }
        if choice.available && model.snapshot == nil {
          Text(choice.summary).font(.callout).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
        }
        if !model.accessNote.isEmpty && model.snapshot != nil {
          Text(model.accessNote).font(.callout).foregroundStyle(.orange)
        }
      }
      content.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
    }.padding(18)
  }

  var body: some View {
    GeometryReader { space in
      Group {
        if let machine, let dashboard { embedded(machine,dashboard:dashboard) }
        else { workspace }
      }.frame(width:space.size.width,height:space.size.height,alignment:.topLeading)
    }
      .onAppear { model.start() }
      .onChange(of:machine?.route) { _,_ in
        visit = nil
        showFilters = false
        model.refreshRoute()
      }
      .onChange(of:machine?.quotaRevision) { _,revision in
        model.quotaChanged(revision,observedAt:machine?.timestamp)
      }
      .onDisappear { model.stop() }
      .onReceive(Timer.publish(every:1,on:.main,in:.common).autoconnect()) { date in
        let now = stamp(date)
        if let request = visit, now >= request.requested + 120 { visit = nil }
        model.showingResource = !model.sharedOnly && visit == nil && !showFilters && !showSaved
        model.tick(now:now)
      }
      .sheet(item:$model.review,content:confirm)
      .sheet(item:$visit,content:reviewVisit)
      .sheet(isPresented:$showSaved) { FleetSavedView(model:model,open:model.openSaved) }
      .sheet(isPresented:$showFilters) {
        if let item = model.chosen {
          FleetFiltersView(model:model,item:item)
        }
      }
  }
}
#endif
