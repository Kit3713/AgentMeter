import Foundation
import AgentMeterCore

/// Local administrative commands share the same parser and result schema
/// across desktop and headless clients. Observation is always the default.
enum FleetControlCommand {
  static let help = """
    agentmeter manage [list] [--host HOST] [--group NAME] [--tag TAG] [--limit 1..64] [--json]
    agentmeter manage list --dashboard [--host HOST | --selected HOST] [--json]
    Show this computer and cached machine summaries. Use --selected to expand
    one computer's page previews, or --host to return only that machine and
    this computer. No network requests run. Use manage inspect for more detail.
    agentmeter manage identity [--apply]
    agentmeter manage disable [--apply]    Stop publishing the ID and revoke this profile's management rights
    agentmeter manage history HOST [--since TIME] [--until TIME] [--limit 1..43200]
    agentmeter manage tools [HOST] [--json]     Local catalog and last known permissions
    agentmeter manage inspect HOST TOOL [--source cached|live] [--expected-id MACHINE]
      [--since 24h|7d|30d|90d|UNIX] [--until UNIX] [--by GROUP] [--limit 1..100]
      [--filter-by GROUP --filter KEY] [--whole-samples] [--metric METRIC] [--month YYYY-MM] [--json | --csv]
      [--account ID] [--model ID] [--session ID] [--root ID] [--pid ID] [--details]
      [--left ID --right ID] [--vary runtime|model --before BUILD --after BUILD]
      [--bucket hour|day] [--timezone ZONE] [--offset N] [--at UNIX]
      [--compare-since UNIX --compare-until UNIX]
    Use the current report's opaque IDs. Writer filters take 16 hexadecimal
    characters. All other private selectors take 32. Each tool accepts only
    the filters, switches, bounds and time zone support listed by manage tools.
    Inspect defaults to cached. A live read contacts a single fresh direct enrollment.
    Use manage tools for supported parameters. Examples include storage writers,
    storage health, impact, agents, quotas, analytics, lab, finance and index status.
    agentmeter manage inspect HOST quotas --account ID --by all --latest --explain --source live --json
    Explain change compares the account's quota readings with local activity totals and
    anonymous rankings. It requires insights and a reporter running 0.9.0 or later.
    agentmeter manage inspect HOST timers [--timer ID | --offset N] [--details] [--source cached|live] [--json]
    Read countdowns and heartbeats with timers access. Use --details to include
    watch rules with both timers and insights access. Timer names stay on the reporter.
    agentmeter manage inspect HOST doctor [--source cached|live] [--json]
    Inspect installed versions and system capabilities with insights access.
    Explicit AI app detail also requires ai-privacy on 0.9.2 or newer.
    Only the controller can request a version catalog refresh.
    Finance --plan-windows requires --source live and both costs and insights.
    It adds masked subscription windows from saved readings. No report is cached.
    \(FleetQuotaWait.help)
    \(FleetTimerWait.help)
    agentmeter manage save-view NAME HOST TOOL [inspect filters] [--expected-id MACHINE]
      [--enrollment-revision PIN] [--apply]
    agentmeter manage views [--host HOST] [--expected-id MACHINE]
    agentmeter manage open-view NAME [--source cached|live] [--revision PIN] [--expected-id MACHINE] [--json | --csv]
    CSV exports use the controller's renderer for analytics, analytics costs,
    storage and storage writers. Check csv in manage tools. No live read by default.
    agentmeter manage remove-view NAME [--revision PIN] [--apply]
    agentmeter manage panel | grants | audit [--request ID] [--limit 1..4096]
    agentmeter manage enroll HOST --id MACHINE --channel SSH_ALIAS [--role ROLE]
      [--group GROUP] [--tags first,second] [--sync off|history|usage|manual-details|details] [--apply]
    agentmeter manage label HOST [--group NAME|-] [--tags first,second|-] [--apply]
    agentmeter manage revoke HOST [--apply]
    agentmeter manage forget HOST [--apply]   Clear a block after removing its Fleet registration
    agentmeter manage grant self|CONTROLLER --role ROLE --allow OP[,OP] [--hours 1..720] [--apply]
    agentmeter manage deny self|CONTROLLER [--apply]
    agentmeter manage sync HOST [--since TIME] [--until TIME] [--sync history|usage|details] [--expected-id MACHINE]
    agentmeter manage approve-alerts CONTROLLER --recipient PUBLIC_KEY [--hours 1..24] [--expected-id MACHINE]
      [--sensitive-access] [--ai-connections] [--notifications] [--pin FINGERPRINT --expected REVISION --apply]
      --notifications permits a generic desktop reminder without an identity prompt.
      Omit it from the preview and apply commands for encrypted review only.
    agentmeter manage withdraw-alerts CONTROLLER [--expected REVISION --apply]
    Private alerts require a separate administrator grant with insights and ai-privacy.
    Verify the public fingerprint on the trusted desktop and apply the same preview within five minutes.
    Configure on the reporter. Only review from Security & Privacy in Fleet Connect.
    agentmeter manage approve-update VERSION [--manifest DIGEST --apply]   Review a staged Linux CLI slot
    agentmeter manage withdraw-update VERSION [--apply]  Withdraw local package approval
    agentmeter manage preview HOST interval 60..900 | suspend | resume | activate VERSION
    agentmeter manage preview HOST update-tool TOOL_ID [--expected-id MACHINE]
    Review a supported tool updater on a direct 0.9.3 or newer reporter.
    First read manage inspect HOST doctor --source live. Administrator access
    with insights,tool-updates is required. Applying starts the updater.
    Recheck the installed version afterward. No automatic rollback is available.
    agentmeter manage preview HOST load MODEL | unload INSTANCE    LM Studio maintenance only
    agentmeter manage preview HOST write-budget TB|off
    agentmeter manage preview HOST health-schedule 6|24|off | footprint-schedule 6|24|off
    agentmeter manage preview HOST health-refresh | health-clear | footprint-scan | disk-audit SECONDS
    agentmeter manage preview HOST folders-scan [MILLISECONDS] | folder-scan FOLDER_ID [MILLISECONDS]
    agentmeter manage preview HOST folder-schedule FOLDER_ID 6|24|off
    agentmeter manage preview HOST incident-ack ID [SECONDS] | incident-unack ID | incident-clear ID
    Use the selected machine's managed folder or incident ID. Add --expected-id MACHINE to pin the preview.
    agentmeter manage preview HOST timer-set DURATION [--heartbeat]
    agentmeter manage preview HOST timer-set [DURATION] --watch METRIC [--above N | --at-least N]
      [--provider KEY] [--window 5h|7d] [--expected-id MACHINE]
    agentmeter manage preview HOST timer-check-in ID | timer-cancel ID | timer-acknowledge ID
    Timer durations use s, m, h or d, up to 30 days. Omit a duration to alert on the first
    matching sample. Inactivity requires a duration. Use manage inspect HOST timers for IDs.
    Timer names stay on the reporting machine. Adding a timer cannot launch a command.
    Watch quota-left with --provider codex --window 5h --above 15 on a 0.9.7 or later reporter.
    agentmeter manage preview HOST api-budget USD|off | power-rate USD|off
    agentmeter manage preview HOST kwh-budget KWH|off | electricity-budget USD|off | local-budget USD|off
    agentmeter manage preview HOST power-calibration IDLE_W LOAD_W | power-calibration off
    agentmeter manage preview HOST hardware-cost USD MONTHS YYYY-MM [PERCENT] | hardware-cost off
    agentmeter manage preview HOST update-index [MILLISECONDS] | backup-index | poll-incidents [SECONDS]
    agentmeter manage preview HOST index-retention DAYS|all | restore-index BACKUP_ID
    Use an opaque backup ID from index status. Both require a verified recovery copy on the target.
    agentmeter manage preview HOST restore-finance BACKUP_ID
    Choose an ID from finance backups. The host verifies a recovery copy before replacement.
    Index updates accept 1..30000 ms (default 1000). Repeat with a new approval to continue.
    Folder scans accept 1..30000 ms (default 5000), polls 60..86400 s and acknowledgements
    60..604800 s (both default 3600). Disk audits require 1..30 seconds.
    agentmeter manage apply HOST REQUEST --apply
    agentmeter manage status HOST REQUEST
    agentmeter manage recover HOST REQUEST   Preview an inverse operation
    Use @local in place of HOST for changes on this computer, after grant self.
    The update-tool action is for a separate installation. Use update locally.
    Identity --apply creates an opaque installation ID for new reports. It grants no rights.
    Enroll only a live, direct SSH registration. The channel requires a separately
    provisioned restricted SSH key bound to the controller ID on the target.
    Observer permits history, usage, details and separate storage, insights and costs reads.
    Private AI app review requires explicit insights,ai-privacy access.
    A report grant cannot run scans, start an audit or change settings.
    Operator permits configuration, maintenance, runtime and separately granted actions.
    Timer reads require timers. Timer changes require timers,timer-control.
    Viewing or changing a condition also requires insights on the reporter.
    Storage changes require storage,storage-control. Finance changes require costs,costs-control.
    Archive and incident actions require insights and index-control or incident-control respectively.
    Cost findings also require costs,costs-control. Administrator adds update and storage-purge.
    Health-clear forgets imported readings only and requires storage,storage-control,storage-purge.
    Retention and restore require administrator with insights,index-control,archive-control.
    Restoring cost settings or prices requires administrator with costs,costs-control,finance-restore.
    Grant only explicit operations. Sync usage
    requires both history and usage. Grant duration defaults to 24 hours.
    Sync details requires --allow history,usage,details on the reporter and enrollment
    with --sync manual-details (on request) or --sync details (automatic). It adds
    opaque model, session and helper IDs without sending their names.
    Times accept Unix seconds, ISO dates or durations such as 1d. List, identity,
    grants, history and audit read only local data. Sync, preview, apply, status
    and recover contact the selected target. Preview expires in two minutes or less.
    No runtime changes without a local request-admission interlock.
    See docs/fleet-management.md before configuring any restricted channel.
    """

  static func moment(_ text: String, now: Int) -> Int? {
    if let value = Int(text), (0...4_102_444_800).contains(value) { return value }
    return Report.moment(text,now)
  }

  struct Options {
    let action: String
    var values = [String:String]()
    var positional = [String]()
    var apply = false
    var csv = false
    var dashboard = false

    init(_ args: [String]) throws {
      var items = args.filter { $0 != "--json" }
      action = items.first?.hasPrefix("--") == false ? items.removeFirst() : "list"
      var it = items.makeIterator()
      while let token = it.next() {
        guard !token.utf8.contains(0), token.utf8.count <= 256 else { throw EngineFailure(help) }
        if action == "list" && token == "--dashboard" {
          guard !dashboard else { throw EngineFailure(help) }
          dashboard = true
        } else if action == "approve-alerts", token == "--notifications" || GuardOptions.flagNames.contains(token) {
          guard values[token] == nil else { throw EngineFailure(help) }
          values[token] = ""
        } else if action == "preview", token == "--heartbeat" {
          guard values[token] == nil else { throw EngineFailure(help) }
          values[token] = ""
        } else if action == "timer-wait", token == "--any" || token == "--details" {
          guard values[token] == nil else { throw EngineFailure(FleetTimerWait.help) }
          values[token] = ""
        } else if token == "--csv" {
          guard !csv, !args.contains("--json"), action == "inspect" || action == "open-view" else {
            throw FleetToolCSV.unsupported
          }
          csv = true
        } else if token == "--apply" {
          guard !apply else { throw EngineFailure(help) }
          apply = true
        } else if (action == "inspect" || action == "save-view") && FleetToolQuery.switches.contains(token) {
          guard values[token] == nil else { throw EngineFailure(help) }
          values[token] = ""
        } else if token.hasPrefix("--") {
          guard values[token] == nil, let value = it.next(), !value.isEmpty, !value.hasPrefix("--"),
                !value.utf8.contains(0), value.utf8.count <= 1024 else { throw EngineFailure(help) }
          values[token] = value
        } else { positional.append(token) }
      }
    }

    func check(_ count: Int, _ keys: Set<String> = [], change: Bool = false) throws {
      guard positional.count == count, Set(values.keys).isSubset(of: keys), change || !apply else {
        throw EngineFailure(help)
      }
    }

    func limit(_ maximum: Int, default fallback: Int) throws -> Int {
      guard let limit = Int(values["--limit"] ?? String(fallback)), (1...maximum).contains(limit) else {
        throw EngineFailure("Expected a limit from 1 to \(maximum).")
      }
      return limit
    }
  }

  static func run(_ args:[String], now:Int, payload:[String:Any] = [:]) throws -> [String:Any] {
    if payload["fleetAction"] != nil {
      guard args.isEmpty else { throw EngineFailure("Invalid fleet request.") }
      return try FleetBridge.respond(payload, now: now)
    }
    let options = try Options(args)
    let result: [String: Any]
    switch options.action {
    case "panel":
      try options.check(0)
      result = try FleetDisplay.panel(now:now)
    case "list":
      result = try list(options, now: now)
    case "identity":
      try options.check(0, change: true)
      if options.apply {
        try ensureSupport()
        try IndexLease.withLock(FleetPolicy.file) {
          let prior = try FleetPolicy.load()
          if prior?.publicID == nil {
            var policy = prior ?? FleetPolicy()
            policy.enabled = true
            policy.revision = FleetID.make()
            let journal = try FleetJournal(), id = FleetID.make()
            try journal.audit("identity","started",actor:policy.machineID,target:policy.machineID,request:id,now:now)
            try policy.save()
            try journal.audit("identity","verified",actor:policy.machineID,target:policy.machineID,request:id,now:now)
          }
        }
      }
      let policy = try FleetPolicy.load()
      result = ["machineID": policy?.publicID as Any? ?? NSNull(), "version": AM_VERSION,
                "enrolled": policy?.publicID != nil, "grants": policy?.grants.count ?? 0,
                "intervalSeconds": policy?.pollSeconds ?? 60, "suspended": policy?.suspended ?? false]
    case "history":
      result = try history(options, now: now)
    case "tools":
      result = try FleetTools.catalog(options,now:now)
    case "inspect":
      result = try FleetTools.inspect(options,now:now)
    case "wait":
      guard args.filter({ $0 == "--json" }).count <= 1 else { throw EngineFailure(FleetQuotaWait.help) }
      result = try FleetQuotaWait.run(options,now:now)
    case "timer-wait":
      guard args.filter({ $0 == "--json" }).count <= 1 else { throw EngineFailure(FleetTimerWait.help) }
      result = try FleetTimerWait.run(options,now:now)
    case "save-view","views","open-view","remove-view":
      result = try FleetSavedTools.run(options,now:now)
    case "audit":
      try options.check(0, ["--limit", "--request"])
      let request = options.values["--request"]
      guard request.map(FleetID.valid) != false else { throw EngineFailure(help) }
      let limit = try options.limit(4096,default:40)
      let rows = fm.fileExists(atPath:FleetJournal.file.path)
        ? try FleetJournal(write:false).entries(limit:limit, request:request) : []
      result = ["rows":rows]
    case "grants":
      try options.check(0)
      let policy = try FleetPolicy.load()
      let grants = policy?.grants ?? [:]
      let rows = grants.keys.sorted().compactMap { id -> [String:Any]? in
        guard let grant = grants[id] else { return nil }
        return ["controller":id, "local":id == policy?.machineID, "role":grant.role.rawValue,
                "allow":grant.allow.map(\.rawValue).sorted(), "active":grant.expires > now, "expires":grant.expires]
      }
      var approvals:ObjectMap = ["rows":rows,"approvedVersions":(policy?.approvedSlots ?? [:]).keys.sorted()]
      if let policy, let permit = policy.privateReview, let key = try? GuardPublicKey(encoded:permit.recipient) {
        approvals["privateReview"] = ["controller":permit.actor,"pin":key.pin,"expires":permit.expires,
                                   "authorized":permit.current(in:policy,at:now),"scope":permit.scope.description,
                                   "notifications":permit.notifications == true] as ObjectMap
      }
      result = approvals
    case "grant","deny","enroll","revoke","forget","label","approve-update","withdraw-update","approve-alerts","withdraw-alerts","disable":
      result = try administer(options,now:now)
    case "serve": return try FleetExchange.serve(options,now:now)
    case "preview","apply","status","recover":
      result = try FleetExchange.execute(options,now:now)
      if options.action == "apply", result["applied"] as? Bool != true { throw FleetOperator.uncertain }
    case "sync": result = try FleetSync.run(options,now:now)
    default: throw EngineFailure(help)
    }
    var output = result.merging(["schema": 1, "command": "manage", "action": options.action]) { old, _ in old }
    if payload["display"] as? Bool == true && options.action != "panel" {
      output["description"] = FleetDisplay.description(result,action:options.action)
    }
    return output
  }

  static func list(_ options: Options, now: Int, timeline: Bool = false) throws -> [String: Any] {
    try options.check(0, ["--host","--group","--tag","--limit","--selected"])
    if let selected = options.values["--selected"] {
      guard options.dashboard, options.values["--host"] == nil, MachineReport.validName(selected)
      else { throw EngineFailure(help) }
    }
    let policy = try FleetPolicy.load()
    let limit = try options.limit(64, default: 64)
    let peers = FleetHub.list()
    let inventory = MachineReport.combined(MachineReport.folder,now:now)
    let expand = options.dashboard && (options.values["--selected"] != nil || options.values["--host"] != nil)
    let since = timeline || expand ? now/60*60-3600 : now-151
    let timelineInput = options.dashboard ? FleetDashboard.timelineInput(inventory) : inventory
    var entries = try FleetTimeline.hosts(now:now,since:since,until:now+1,file:FleetTimeline.file,
                                          inventory:timelineInput,peers:peers,policy:policy)
    if let policy {
      for (alias,device) in policy.devices.sorted(by: { $0.key < $1.key }) where device.revoked {
        if !entries.contains(where:{ $0.id.lowercased() == alias }) {
          entries.append(.init(id:alias,machineID:device.machineID,state:"revoked",route:"blocked"))
        }
      }
    }
    let detailStore = policy?.devices.values.contains(where: { !$0.revoked && $0.synchronization.permitsDetails }) == true
      ? try FleetTimeline.database(FleetTimeline.file,write:false) : nil
    let rows = try entries.compactMap { host -> [String: Any]? in
      let alias = host.id.lowercased()
      let device = policy?.devices[alias]
      if let key = options.values["--host"], key.lowercased() != alias && key != host.machineID { return nil }
      if let group = options.values["--group"], device?.group != group { return nil }
      if let tag = options.values["--tag"], device?.tags.contains(tag) != true { return nil }
      let peer = peers.first { $0.id == alias }
      let direct = host.cached && peer?.hub != true && host.route == "ssh" && peer != nil
      var row: [String:Any] = [
        "host": host.id, "state": host.state, "partial": host.partial, "tags": device?.tags ?? [],
        "machineID": host.machineID as Any? ?? NSNull(), "version": host.version as Any? ?? NSNull(),
        "platform": host.platform as Any? ?? NSNull(), "connection": host.route as Any? ?? NSNull(),
        "timestamp": host.timestamp as Any? ?? NSNull(), "group": device?.group as Any? ?? NSNull(),
        "role": device?.role.rawValue ?? "observer", "enrolled": device?.revoked == false,
        "sync": device?.synchronization.rawValue ?? "off",
        "enrollable": policy?.publicID != nil && direct && host.machineID != nil && host.state == "fresh" && peer.map(FleetHub.paused) != true,
        "controlRoute": direct && device?.machineID == host.machineID && device?.revoked == false &&
          host.state == "fresh" && peer.map(FleetHub.paused) != true
      ]
      if timeline {
        row["timeline"] = host.history
      }
      if let device, !device.revoked, device.synchronization.permitsDetails, device.machineID == host.machineID {
        row["detailAccess"] = "needs-sync"
        if let detailStore, let receipt = try FleetDetailReceipt.load(detailStore,key:device.machineID),
           receipt.actor == policy?.publicID, receipt.binding == device.revision, receipt.issued <= now+10 {
          row["detailAccess"] = receipt.expiresAt > now ? "authorized" : "expired"
          row["detailsUntil"] = receipt.expiresAt
        }
      }
      if let peer {
        row["paused"] = FleetHub.paused(peer)
        if let retry = FleetRetry.load(peer) {
          row["failures"] = retry.failures
          row["retryAt"] = retry.next
        }
        if let retry = FleetRetry.load(peer,sync:true) {
          row["syncFailures"] = retry.failures
          row["syncRetryAt"] = retry.next
        }
      }
      return row
    }
    var result:ObjectMap = ["matches":rows.count,"rows":Array(rows.prefix(limit)),"asOf":now]
    if options.dashboard {
      let dashboard = FleetDashboard(now:now,inventory:inventory,peers:peers,policy:policy)
      let machines = dashboard.machines(entries,options:options)
      // Selection is a local read. Never retain a result if a concurrent
      // revocation, replacement or connection edit changed its binding.
      guard try FleetPolicy.load() == policy, FleetHub.list() == peers else { throw FleetOperator.changed }
      result["dashboard"] = [dashboard.local] + Array(machines.prefix(limit))
      result["dashboardIncomplete"] = inventory.unavailable || machines.count > limit
      result["ignored"] = inventory.ignored
    }
    return result
  }

  private static func history(_ options: Options, now: Int) throws -> [String: Any] {
    try options.check(1, ["--since", "--until", "--limit"])
    let limit = try options.limit(43_200, default: 60)
    guard let from = moment(options.values["--since"] ?? "1d", now:now),
          let until = options.values["--until"].map({ moment($0,now:now) }) ?? (now + 1),
          from >= 0, from < until, until <= now + 1 else { throw EngineFailure("Invalid time interval.") }
    let alias = options.positional[0].lowercased()
    let hosts = try FleetTimeline.hosts(now: now, since: from, until: until)
    guard let host = hosts.first(where: { $0.machineID == alias }) ?? hosts.first(where: { $0.id.lowercased() == alias }) else {
      throw EngineFailure("No matching cached fleet host.", 2)
    }
    let rows = host.history.suffix(limit).map { point -> [String: Any] in
      func value(_ i: Int, _ scale: Double = 1) -> Any {
        guard point[i] >= 0 else { return NSNull() }
        return Double(point[i]) / scale
      }
      return ["timestamp":point[0], "cpuPct":value(1,10), "memoryBytes":value(2),
              "writeBps":value(3), "runtimeCPUPercent":value(4,10)]
    }
    return ["host": host.id, "state": host.state, "from": from, "until": until, "rows": rows,
            "partial": host.partial, "truncated": host.truncated || host.history.count > limit,
            "writeBasis": host.platform == "Windows" ? "process transfers" : "process storage"]
  }
}
