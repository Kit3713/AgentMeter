import Foundation
import AgentMeterCore

/// Both dashboards render this read-only view model. Form definitions are
/// created locally, never deserialized from a phone, folder or SSH response.
enum FleetDisplay {
  typealias Fields = [String:Any]

  private static func moment(_ t: Int) -> String {
    dateAt(t).formatted(date:.abbreviated,time:.shortened)
  }

  private static func field(_ label: String, _ flag: String = "", default value: String = "",
                            choices: [String] = [], labels:[String:String] = [:], optional: Bool = false) -> Fields {
    ["label":label,"flag":flag,"value":value,"choices":choices,"labels":labels,"optional":optional]
  }

  private static let historyChoices = ["history":"Resources", "usage":"Resources and usage",
                                       "details":"Usage with opaque IDs"]
  private static let syncChoices = ["off":"Off", "history":"Automatic resources",
    "usage":"Automatic resources and usage", "manual-details":"Manual with opaque IDs",
    "details":"Automatic with opaque IDs"]
  private static let privacy = "Details group complete minutes by opaque model, session and helper IDs. IDs can link activity over time. Names and prompts stay private."

  private static func form(_ title: String, _ args: [String], _ message: String,
                           _ fields: [Fields] = []) -> Fields {
    ["title":title,"arguments":args,"effect":message,"fields":fields]
  }

  private static func controls(_ alias: String, capabilities: Set<FleetCapability>,
                               linux: Bool, suspended: Bool? = nil,version:String? = nil,
                               platform:String = FleetInspection.platformName) -> [Fields] {
    let remote = alias != "@local"
    let condition = remote ? "This review contacts the selected target over its restricted SSH channel."
      : "Only this computer’s configuration is affected."
    var forms = [Fields]()
    if capabilities.contains(.configuration) {
      forms.append(form("Change polling interval",["preview",alias,"interval"],condition,
                        [field("Seconds",default:"60",choices:(1...15).map { String($0*60) })]))
    }
    if capabilities.contains(.maintenance) {
      if suspended != true { forms.append(form("Suspend automatic polling",["preview",alias,"suspend"],condition)) }
      if suspended != false { forms.append(form("Resume automatic polling",["preview",alias,"resume"],condition)) }
    }
    func task(_ op:FleetChange.Operation,_ title:String,_ fields:[Fields] = []) {
      guard capabilities.contains(op.scope) else { return }
      forms.append(form(title,["preview",alias,op.rawValue],
                        condition + " " + FleetChange(operation:op).description,fields))
    }
    let cadence = field("Check interval",default:"off",choices:["off","6","24"],
                        labels:["off":"Manual","6":"Every six hours","24":"Daily"])
    task(.writeBudget,"Set weekly write warning",[field("TB or off",default:"off")])
    task(.healthSchedule,"Schedule drive checks",[cadence])
    task(.footprintSchedule,"Schedule AI folder scans",[cadence])
    task(.refreshHealth,"Check drive health")
    task(.clearHealth,"Forget imported drive history…")
    task(.footprintScan,"Measure AI tool files")
    let budget = field("Time budget in ms (1–30,000)",default:"5000")
    task(.foldersScan,"Measure registered folders",[budget])
    if remote {
      task(.folderScan,"Measure a registered folder",[field("Managed folder ID"),budget])
      task(.folderSchedule,"Schedule a registered folder",[field("Managed folder ID"),cadence])
    }
    task(.diskAudit,"Check disk activity",[field("Seconds",default:"10",choices:["1","3","5","10","15","30"])])
    task(.apiBudget,"Set API budget",[field("USD or off")])
    if !remote || FleetTools.supports090(version) {
      task(.kWhBudget,"Set local AI energy budget",[field("Monthly kWh or off")])
      task(.electricityBudget,"Set electricity budget",[field("Monthly USD or off")])
      task(.localBudget,"Set local operating budget",[field("Monthly USD or off")])
      task(.powerCalibration,"Set power calibration",[field("Idle watts or off"),field("Full CPU watts",optional:true)])
    }
    task(.powerRate,"Set electricity price",[field("USD per kWh or off")])
    task(.hardwareCost,"Set hardware cost",[field("Purchase price in USD"),field("Lifetime in months",default:"36"),
                                          field("Start month (YYYY-MM)"),field("AI share in percent",default:"100")])
    if capabilities.contains(.costControl) {
      forms.append(form("Remove hardware cost",["preview",alias,"hardware-cost","off"],
                        condition + " Remove only hardware amortization from the estimate. Keep electricity rates and usage."))
    }
    task(.updateIndex,"Index new usage",[field("Work budget in ms (1–30,000)",default:"1000")])
    task(.backupIndex,"Back up the archive")
    task(.indexRetention,"Change retention…",[field("Days (1–36,500) or all",default:"all")])
    task(.restoreIndex,"Restore archive…",[field("Backup ID from Index status")])
    task(.restoreFinance,"Restore cost settings or prices…",[field("Backup ID from Cost backups")])
    task(.pollIncidents,"Poll incidents",[field("Cooldown in seconds (60–86,400)",default:"3600")])
    if capabilities.contains(.timerControl), !remote || FleetTools.supports090(version) {
      var timer = form("Set a timer",["preview",alias,"timer-set"],
                       condition + " " + FleetChange(operation:.timerSet).description,
                       [field("Duration (1s to 30d)",default:"15m")])
      let remaining = !remote || TimerWatch.supportsRemaining(version)
      timer["metrics"] = capabilities.contains(.insights) ? TimerCommand.catalog(on:platform,includeRemaining:remaining) : []
      if !remaining && capabilities.contains(.insights) {
        timer["effect"] = (timer["effect"] as? String ?? "") + " " + TimerWatch.remainingRequirement
      }
      forms.append(timer)
      task(.timerCheckIn,"Check in on a timer",[field("Active timer ID")])
      task(.timerCancel,"Cancel a timer",[field("Active timer ID")])
      task(.timerAcknowledge,"Acknowledge a timer",[field("Expired timer ID")])
    }
    if remote {
      task(.incidentAck,"Acknowledge an incident",[field("Managed incident ID"),field("Seconds (60–604,800)",default:"3600")])
      task(.incidentUnack,"Resume incident notifications",[field("Managed incident ID")])
      task(.incidentClear,"Dismiss a recovered incident",[field("Managed incident ID")])
    }
    if capabilities.contains(.runtime) {
      let warning = condition + " LM Studio requires a fresh maintenance interlock on the target."
      forms.append(form("Load model in LM Studio",["preview",alias,"load"],warning,[field("Installed model key")]))
      forms.append(form("Unload LM Studio instance",["preview",alias,"unload"],warning,[field("Exact instance ID")]))
    }
    if linux && capabilities.contains(.update) {
      forms.append(form("Switch staged CLI version",["preview",alias,"activate"],
                        condition + " Both Linux packages must have local approval.",[field("Approved version")]))
    }
    return forms
  }

  static func timeline(_ points: [[Int]], start: Int) -> Fields {
    var series = [Double?](repeating:nil, count:60)
    var stamps = [Int](repeating:-1,count:60)
    for point in points where point.count >= 2 && point[0] >= start && point[0] < start+3600 {
      let slot = (point[0]-start)/60
      guard point[0] >= stamps[slot] else { continue }
      stamps[slot] = point[0]
      series[slot] = MachineReport.cpu(Double(point[1])/10)
    }
    let measured = series.compactMap { $0 }
    let peak = measured.max().map { String(format:"%.1f%%",$0) } ?? "—"
    let label = "AI CPU  ·  Last hour  ·  \(measured.count)/60 minutes measured  ·  Peak \(peak)"
    let tooltip = "Share of host CPU in complete clock minutes. Dashes mean no sample. A short green bar can be a measured zero."
    return ["label":label, "tooltip":tooltip, "from":start,
            "values":series.map { $0 as Any? ?? NSNull() }]
  }

  static func panel(now: Int) throws -> Fields {
    let list = try FleetControlCommand.list(.init([]),now:now,timeline:true)
    let hosts = list["rows"] as? [Fields] ?? []
    let stored = try FleetPolicy.load()
    let policy = stored?.enabled == false ? nil : stored
    let label = policy?.publicID ?? "Identity sharing is off"
    let summary = policy.map { $0.suspended ? "Automatic polling suspended" : "Automatic polling every \($0.pollSeconds)s" }
      ?? "Observation only"
    var machines = [Fields]()
    let owner = policy?.grants[policy?.machineID ?? ""]
    let role = owner.flatMap { $0.expires > now ? $0.role.rawValue : nil } ?? "observer"
    let start = now/60*60 - 3600
    let local = (try? Archive(resolveSessions:false).loads(start,now/60*60)) ?? []
    let points = local.map { load -> [Int] in
      let tenths = MachineReport.cpu(load.machineShare).map { Int(($0*10).rounded()) }
      return [load.t,tenths ?? -1]
    }
    machines.append([
      "timeline":timeline(points, start:start), "id":"@local", "machineID":policy?.publicID as Any? ?? NSNull(),
      "cells":["This computer","Local","Here",AM_VERSION,role.capitalized],
      "detail":label + "  ·  " + summary + "\nAccess grants apply only to this profile.",
      "actions":localActions(policy, now:now)
    ])
    for host in hosts {
      guard let alias = host["host"] as? String else { continue }
      let state = host["state"] as? String ?? "missing"
      let path = host["connection"] as? String ?? "—"
      let route = path == "ssh" ? "SSH" : path.hasPrefix("hub:") ? "Via " + String(path.dropFirst(4)) : path.capitalized
      let seen = (host["timestamp"] as? Int).map { duration(max(0,now-$0)) + " ago" } ?? "No sample"
      let installed = host["version"] as? String ?? "—"
      let group = host["group"] as? String ?? "No group"
      let tags = (host["tags"] as? [String] ?? []).joined(separator:", ")
      let origin = [host["platform"] as? String ?? "Unknown platform",seen,group,tags]
        .filter { !$0.isEmpty }.joined(separator:"  ·  ")
      let identity = host["machineID"] as? String ?? "No installation ID"
      var access = host["controlRoute"] as? Bool == true ? "Live review required" : "Read only"
      if let retry = host["retryAt"] as? Int, retry > now { access += "  ·  Retry in " + duration(retry - now) }
      if let detail = host["detailAccess"] as? String {
        if detail == "authorized", let expiry = host["detailsUntil"] as? Int {
          access += "\nDetail grant expires " + moment(expiry)
        } else {
          access += detail == "expired" ? "\nDetail grant expired" : "\nHistorical details need a successful sync"
        }
      }
      machines.append([
        "timeline":timeline(host["timeline"] as? [[Int]] ?? [],start:start),
        "id":alias,"machineID":host["machineID"] ?? NSNull(),"role":host["role"] ?? "observer",
        "cells":[alias,state.replacingOccurrences(of:"-",with:" ").capitalized,route,installed,
                         (host["role"] as? String ?? "observer").capitalized],
        "detail":origin + "\n" + identity + "  ·  " + access, "actions":hostActions(host, policy:policy,now:now)
      ])
    }
    var grants = [Fields]()
    for id in (policy?.grants ?? [:]).keys.sorted() {
      guard let grant = policy?.grants[id] else { continue }
      let name = id == policy?.machineID ? "This profile" : String(id.prefix(10))
      let status = grant.expires > now ? "active" : "expired"
      let scope = grant.allow.map(\.rawValue).sorted().joined(separator:", ")
      let actions = [form("Revoke this grant",["deny",id],
                          "Deny new requests and invalidate pending changes from controller " + id + ".")]
      grants.append(["id":id, "cells":[name,status.capitalized,grant.role.rawValue.capitalized,scope,moment(grant.expires)],
                     "detail":id + "\n" + scope, "actions":actions])
    }
    let events = try FleetControlCommand.run(["audit","--limit","100"],now:now)["rows"] as? [Fields] ?? []
    var audit = [Fields]()
    for event in events {
      guard let request = event["request"] as? String, let target = event["target"] as? String,
            let actor = event["actor"] as? String, let outcome = event["outcome"] as? String,
            let operation = event["operation"] as? String, let t = event["timestamp"] as? Int else { continue }
      let name = target == policy?.machineID ? "@local" : policy?.devices.first(where: { $0.value.machineID == target })?.key
      var actions = [Fields]()
      if let name, actor == policy?.machineID, let kind = FleetChange.Operation(rawValue:operation) {
        actions.append(form("Check request status",["status",name,request],
                            "Read the current state of this request from " + name + "."))
        if outcome == "verified", !FleetStorageAction.oneShot(kind), kind.scope != .archiveControl, kind != .restoreFinance,
           ![.updateIndex,.backupIndex,.pollIncidents,.incidentUnack,.incidentClear,.clearHealth,.updateTool].contains(kind) {
          actions.append(form("Review recovery",["recover",name,request],
                              "Request a new preview to reverse this verified operation on " + name + "."))
        }
      }
      let short = name ?? String(target.prefix(8))
      let cells = [moment(t),outcome.capitalized,operation.capitalized,short,String(request.prefix(10))]
      var detail = "Request  \(request)\nController  \(actor)  ·  Target  \(target)"
      if let subject = event["subject"] as? String { detail += "\nAccess for  " + subject }
      audit.append(["id":"\(event["sequence"] ?? "")","cells":cells,"detail":detail,"actions":actions])
    }
    let sections: [Fields] = [
      ["title":"Machines","headers":["Machine","Status","Route","Version","Role"],"rows":machines],
      ["title":"Access","headers":["Controller","Status","Role","Permissions","Expires"],"rows":grants,
       "empty":"No access grants. Select This computer to authorize a controller."],
      ["title":"Audit","headers":["Time","Outcome","Operation","Target","Request"],"rows":audit,
       "empty":"No management events. The local audit records actions and outcomes."]
    ]
    return ["summary":summary, "identity":label, "sections":sections,
            "note":"Cached reports only. Direct SSH changes require a fresh review and permission on the target."]
  }

  private static let roles = ["observer","operator","administrator"]

  private static func localActions(_ policy: FleetPolicy?, now: Int) -> [Fields] {
    guard let policy else {
      return [form("Enable identity",["identity"],
                   "Include one random installation ID in this profile’s future Fleet reports. No control permissions are granted.")]
    }
    #if os(Linux) && arch(x86_64)
    let linux = true
    #else
    let linux = false
    #endif
    var forms = [Fields]()
    if let grant = policy.grants[policy.machineID], grant.expires > now {
      forms += controls("@local",capabilities:grant.allow,linux:linux,suspended:policy.suspended)
    }
    forms.append(form("Grant controller access",["grant"],
                      "Enter a controller ID or self. Each grant replaces the previous one. Separate permissions with commas. " +
                      FleetCapability.allCases.map(\.rawValue).joined(separator:", ") + ".",
                      [field("Controller ID",default:"self"),
                       field("Maximum role","--role",default:"observer",choices:roles),
                       field("Permissions","--allow",default:"history"),
                       field("Hours","--hours",default:"24",choices:["1","4","24","72","168","720"])]))
    forms.append(form("Grant reviewed tool updates",["grant","--role","administrator","--allow","insights,tool-updates"],
                      "Replace this controller’s permissions. Allow Insights and reviewed launches of supported tool updaters. They may download and install software.",
                      [field("Controller ID"),field("Hours","--hours",default:"1",choices:["1","4","24"])]))
    forms.append(form("Grant read-only history",["grant","--role","observer"],
                      "Replace one controller’s permissions with read-only history access. Use a dedicated restricted SSH key. " + privacy,
                      [field("Controller ID"),
                       field("History access","--allow",default:"history",
                             choices:["history","history,usage","history,usage,details"],
                             labels:["history":"Resources only","history,usage":"Resources and usage",
                                     "history,usage,details":"Resources, usage and opaque IDs"]),
                       field("Hours","--hours",default:"1",choices:["1","4","24","72","168","720"])]))
    forms.append(form("Grant read-only tools",["grant","--role","observer"],
                      "Replace the controller’s grant. Storage includes write chains, drive readings and folder sizes. Insights includes usage, quotas, basic diagnostics and local AI. AI privacy adds app rules, connection categories and recorded request counts on explicit review. Costs includes bills and budgets. Reports omit personal labels and paths. Previously received snapshots are available offline until expiry.",
                      [field("Controller ID"),
                       field("Tool access","--allow",default:"storage",
                             choices:["storage","insights","insights,ai-privacy","costs","timers","timers,insights","storage,insights","storage,insights,costs",
                                      "storage,insights,costs,timers","storage,insights,costs,timers,ai-privacy"],
                             labels:["storage":"Storage only","insights":"Insights only","costs":"Costs only",
                                     "timers":"Countdown and heartbeat timers","timers,insights":"Timers, conditions and insights",
                                     "storage,insights":"Storage and insights","storage,insights,costs":"Storage, insights and costs",
                                     "insights,ai-privacy":"Insights and AI privacy",
                                     "storage,insights,costs,timers":"Standard read-only tools",
                                     "storage,insights,costs,timers,ai-privacy":"Read-only tools including AI privacy"]),
                       field("Hours","--hours",default:"1",choices:["1","4","24","72","168","720"])]))
    forms.append(form("Grant specific operator access",["grant","--role","operator"],
                      "A grant replaces that controller's previous permissions. Operators can review and apply the selected actions, including scheduled metadata scans or disk checks. No sign-in credentials are shared.",
                      [field("Controller ID"),
                       field("Actions","--allow",default:"storage,storage-control",
                             choices:["storage,storage-control","costs,costs-control","timers,timer-control","timers,timer-control,insights",
                                      "insights,index-control","insights,incident-control","insights,incident-control,costs,costs-control"],
                             labels:["storage,storage-control":"Drive checks, scans and write warnings",
                                     "costs,costs-control":"Cost settings",
                                     "timers,timer-control":"Manage countdown and heartbeat timers",
                                     "timers,timer-control,insights":"Manage all timers and read insights",
                                     "insights,index-control":"Import and backup",
                                     "insights,incident-control":"Incident management",
                                     "insights,incident-control,costs,costs-control":"Incidents and cost settings"]),
                       field("Hours","--hours",default:"1",choices:["1","4","24","72","168","720"])]))
    #if os(Linux) && arch(x86_64)
    forms.append(form("Approve staged package",["approve-update"],
                      "Review and verify the complete local release before approving it. The launcher stays unchanged.",
                      [field("Staged version")]))
    let approved = policy.approvedSlots.keys.sorted()
    if let first = approved.first {
      forms.append(form("Withdraw release approval",["withdraw-update"],
                        "This invalidates pending previews for the release.",
                        [field("Approved version",default:first,choices:approved)]))
    }
    #endif
    forms.append(form("Disable management",["disable"],
                      "Stop publishing this ID and remove local grants and enrollments. Review the full effect before applying."))
    return forms
  }

  private static func hostActions(_ host: Fields, policy: FleetPolicy?,now:Int) -> [Fields] {
    guard let alias = host["host"] as? String else { return [] }
    let device = policy?.devices[alias.lowercased()]
    var forms = [Fields]()
    if let device, !device.revoked, host["controlRoute"] as? Bool == true,
       host["machineID"] as? String == device.machineID, FleetID.valid(device.machineID) {
      // The alias can point to a replacement after the panel is rendered.
      // Every remote preview must reach the installation the user selected.
      forms += controls(alias,capabilities:device.role.maximum,linux:host["platform"] as? String == "Linux",
                        version:host["version"] as? String,platform:host["platform"] as? String ?? "").map { value in
        var pinned = value
        if (value["arguments"] as? [String])?.first == "preview" { pinned["expectedTarget"] = device.machineID }
        return pinned
      }
      if device.role == .administrator {
        let tools = FleetToolUpgrade.availableTools(machine:device.machineID,now:now)
        if let first = tools.first {
          var review = form("Review a tool update",["preview",alias,"update-tool"],
                            FleetChange(operation:.updateTool).description,
                            [field("Installed tool",default:first,choices:tools,labels:DeveloperDiagnostics.names)])
          review["expectedTarget"] = device.machineID
          forms.append(review)
        }
      }
      let permitted = device.synchronization.permitsDetails
      forms.append(form("Synchronize history",["sync",alias,"--expected-id",device.machineID],
                        "Contact \(alias) for recent minute samples. Usage adds provider and opaque account totals. " +
                          (permitted ? privacy : "Enable opaque IDs in enrollment to request more detail."),
                        [field("Data","--sync",default:"history",choices:permitted ? ["history","usage","details"] : ["history","usage"],
                               labels:historyChoices)]))
    }
    if host["enrollable"] as? Bool == true, let id = host["machineID"] as? String {
      let title = device?.revoked == false ? "Edit enrollment" : "Enroll this machine"
      forms.append(form(title,["enroll",alias,"--id",id],
                        "Verify installation ID \(id) independently. Use the alias bound to a restricted SSH key. The target grants access separately. " + privacy,
                        [field("Restricted alias","--channel",default:device?.channel ?? ""),
                         field("Maximum role","--role",default:device?.role.rawValue ?? "observer",choices:roles),
                         field("History sync","--sync",default:device?.synchronization.rawValue ?? "off",
                               choices:["off","history","usage","manual-details","details"],labels:syncChoices)]))
    }
    if device?.revoked == true {
      forms.append(form("Clear enrollment block",["forget",alias],
                        "Remove the old Fleet connection before clearing this block. Re-enrollment requires a fresh direct report."))
    }
    if let device, !device.revoked {
      forms.append(form("Edit group and tags",["label",alias],"Use a short group and comma-separated tags. Enter - to clear.",
                        [field("Group","--group",default:device.group ?? "-"),
                         field("Tags","--tags",default:device.tags.isEmpty ? "-" : device.tags.joined(separator:","))]))
      forms.append(form("Revoke enrollment",["revoke",alias],
                        "Block observation and control on this controller. Remove any grants on the managed host independently."))
    }
    if host["timestamp"] is Int {
      forms.append(form("Show recent history",["history",host["machineID"] as? String ?? alias],"Read retained samples for this host."))
    }
    return forms
  }

  static func description(_ value: Fields, action: String) -> String {
    switch action {
    case "grant", "enroll", "deny", "label", "revoke", "forget", "approve-update", "withdraw-update", "disable":
      var lines = [String]()
      for (key,label) in [("host","Machine"),("target","Installation"),("controller","Controller"),
                          ("version","Version"),("role","Role"),("channel","SSH alias"),("sync","History sync"),
                          ("group","Group"),("manifest","Manifest")] {
        if let text = value[key] as? String {
          lines.append(label + "  " + (key == "sync" ? syncChoices[text] ?? text : text))
        }
      }
      for key in ["allow","tags"] {
        if let labels = value[key] as? [String] { lines.append((key == "allow" ? "Permissions" : "Tags") + "  " + labels.joined(separator:", ")) }
      }
      if let expires = value["expires"] as? Int { lines.append("Expires  " + moment(expires)) }
      if let effect = value["effect"] as? String { lines.append(effect) }
      if (value["allow"] as? [String])?.contains("details") == true ||
          ["manual-details","details"].contains(value["sync"] as? String ?? "") { lines.append(privacy) }
      if value["detailCleanupPending"] as? Bool == true {
        lines.append("Access is blocked. Some cached records still await removal.")
      }
      return lines.joined(separator:"\n")
    case "preview", "recover", "status", "apply":
      var lines = [value["effect"] as? String ?? ""]
      let host = value["host"] as? String ?? ""
      let id = value["target"] as? String ?? ""
      let phase = value["phase"] as? String ?? ""
      lines.append("Target  " + host + "  ·  " + id)
      if let permissions = value["requiresAll"] as? [String] {
        lines.append("Required permissions  " + permissions.joined(separator:", "))
      } else if let permission = value["required"] as? String { lines.append("Required permission  " + permission) }
      if let timer = value["timer"] as? Fields, let id = timer["id"] as? String {
        lines.append("Timer ID  " + id)
        if let time = timer["beforeDeadline"] as? Int { lines.append("Previous deadline  " + moment(time)) }
        if let receipt = value["timerReceipt"] as? Fields, let at = receipt["changedAt"] as? Int {
          lines.append("Changed  " + moment(at))
          if let deadline = receipt["deadline"] as? Int, receipt["state"] as? String == "active" {
            lines.append("Deadline  " + moment(deadline))
          }
        }
      }
      if let before = value["before"] as? String, let after = value["after"] as? String {
        if value["operation"] as? String == "update-tool", let tool = value["value"] as? String {
          lines.append((DeveloperDiagnostics.names[tool] ?? tool) + "  ·  Installed " + before)
          lines.append("Updater  " + after + "  ·  " + phase)
          if let note = value["note"] as? String { lines.append(note) }
        } else if value["operation"] as? String == "hardware-cost" {
          lines.append(FleetFinanceAction.hardwareLabel(before) + "  →  " +
                       FleetFinanceAction.hardwareLabel(after) + "  ·  " + phase)
        } else if value["operation"] as? String == "power-calibration" {
          lines.append(FleetFinanceAction.calibrationLabel(before) + "  →  " +
                       FleetFinanceAction.calibrationLabel(after) + "  ·  " + phase)
        } else { lines.append(before + "  →  " + after + "  ·  " + phase) }
      }
      if let review = value["archive"] as? Fields {
        if let events = review["events"] as? Int, let next = review["nextEvents"] as? Int {
          lines.append("Usage events  \(events.formatted()) → \(next.formatted())")
        }
        if let samples = review["samples"] as? Int, let next = review["nextSamples"] as? Int {
          lines.append("Resource samples  \(samples.formatted()) → \(next.formatted())")
        }
        if let t = review["sourceAt"] as? Int { lines.append("Selected backup  " + moment(t)) }
        if let size = review["sourceBytes"] as? Int { lines.append("Selected size  " + bytes(size)) }
        if let t = review["cutoff"] as? Int, t > 0 { lines.append("Keep records from  " + moment(t)) }
        if let size = review["recoveryBytes"] as? Int { lines.append("Recovery copy  " + bytes(size)) }
        if let saved = value["archiveReceipt"] as? Fields, let id = saved["recoveryID"] as? String {
          lines.append("Recovery backup ID  " + id)
          lines.append("Restoring this copy requires a fresh review and approval.")
        }
      }
      if let review = value["financeRestore"] as? Fields {
        if let id = review["backupID"] as? String { lines.append("Cost backup ID  " + id) }
        if review["restart"] as? Bool == true {
          lines.append("Restart long-running clients on the target to reload the price history.")
        }
        if let saved = value["financeReceipt"] as? Fields, let id = saved["recoveryID"] as? String {
          lines.append("Cost recovery backup ID  " + id)
          lines.append("Restoring this copy requires a fresh review and approval.")
        }
      }
      if let workload = value["workload"] as? Fields {
        let clients = (workload["affected"] as? [String] ?? []).joined(separator:", ")
        lines.append("Model  " + (workload["model"] as? String ?? "—"))
        if let instance = workload["instance"] as? String { lines.append("Instance  " + instance) }
        lines.append("No admitted or queued requests  ·  Affected clients  " + (clients.isEmpty ? "None" : clients))
        if let n = workload["context"] as? Int { lines.append("Context  " + String(n) + " tokens") }
        if let n = workload["requiredBytes"] as? Int, let free = workload["availableBytes"] as? Int {
          lines.append("Expected memory  " + bytes(n) + "  ·  Available  " + bytes(free))
        }
        if let current = value["instance"] as? String, current != workload["instance"] as? String {
          lines.append("Verified instance  " + current)
        }
      }
      if let sample = value["measurement"] as? Fields, let state = sample["state"] as? String {
        lines.append("Check result  " + state)
        if let os = sample["platform"] as? String {
          if os == "Linux", let code = sample["groupIssue"] as? String,
             let issue = StorageLinuxAudit.GroupIssue(rawValue:code) { lines.append(issue.explanation) }
          let label = os == "Windows" ? "Verified request bytes" : "AI process counters"
          if let source = sample["source"] as? String, let ms = sample["elapsedMs"] as? Int {
            lines.append(source + "  ·  \(ms) ms")
          }
          for (key,title) in [("observedWriteBytes","Observed host"),("controllerWriteBytes","NVMe host"),
                              ("aiWriteBytes",label),("directWriteBytes","Direct"),("childWriteBytes","Children"),
                              ("groupWriteBytes","Eligible groups"),("unassignedWriteBytes","Unassigned")] {
            if let n = sample[key] as? Int { lines.append(title + "  " + bytes(n)) }
          }
          if os == "Windows", let n = sample["hostBracketBytes"] as? Int {
            lines.append("Surrounding counter change  " + bytes(n))
          }
          var evidence = [String]()
          for (key,title) in [("completedWrites","completed"),("unmatchedWrites","unmatched"),
                              ("eventsLost","lost events"),("buffersLost","lost buffers"),
                              ("invalidEvents","invalid events"),("sampledProcesses","sampled processes"),
                              ("unpairedProcesses","unpaired processes"),("groupsMeasured","measured groups"),
                              ("groupsExcluded","excluded groups"),("disksMeasured","disks"),
                              ("processesUnavailable","unavailable processes")] {
            if let n = sample[key] as? Int { evidence.append("\(n) " + title) }
          }
          if !evidence.isEmpty { lines.append(evidence.joined(separator:"  ·  ")) }
          let rows = sample["writers"] as? [Fields] ?? []
          for row in rows.prefix(3) {
            if let path = row["chain"] as? [String], let n = row["writeBytes"] as? Int {
              lines.append(path.joined(separator:" → ") + "  " + bytes(n))
            }
          }
          let shown = measuredSum(rows.prefix(3).map { $0["writeBytes"] as? Int }) ?? 0
          if let remainder = diffCounter(sample["aiWriteBytes"] as? Int,shown), remainder > 0 {
            lines.append("Other linked writes  " + bytes(remainder))
          }
          if os == "Linux" { lines.append(StorageLinuxAudit.groupScope) }
          lines.append("Counters have different scopes. They cannot establish application-specific SSD wear.")
        }
      }
      if let recovery = value["recovery"] as? String { lines.append("Recovery action  " + recovery) }
      else if value["operation"] as? String == "load" { lines.append("Recovery requires a fresh lease to unload the new instance.") }
      if let request = value["request"] as? String { lines.append("Request  " + request) }
      if phase == "prepared", let expires = value["expires"] as? Int { lines.append("Expires  " + moment(expires)) }
      if let warning = value["warning"] as? String { lines.append(warning) }
      else if value["recovery"] is String { lines.append("Review recovery in Audit. A new preview and approval are required.") }
      return lines.joined(separator:"\n")
    case "history":
      let rows = value["rows"] as? [Fields] ?? []
      guard let last = rows.last, let time = last["timestamp"] as? Int else { return "No retained samples for this interval." }
      let cpu = (last["cpuPct"] as? Double).map { String(format:"%.1f%%",$0) } ?? "—"
      return "\(rows.count) sampled minutes  ·  Latest \(moment(time))  ·  AI CPU \(cpu)\nOpen Analytics to compare longer periods."
    case "sync":
      let state = value["partial"] as? Bool == true ? "Partial coverage" : "Synchronized"
      var summary = "\(state)  ·  \(value["points"] ?? 0) / \(value["minutes"] ?? 0) sampled minutes  ·  \(value["usageRows"] ?? 0) usage rows"
        + ((value["usagePartial"] as? Bool) == true ? "\nThe source usage index is incomplete. Retry once indexing finishes." : "")
        + ((value["hasMore"] as? Bool) == true ? "\nMore history is available. Synchronize again to continue." : "")
      if value["detailCoverage"] as? String == "unsupported" {
        summary += "\nThis reporter returned aggregate usage only."
      } else if let count = value["detailRows"] as? Int, let expiry = value["detailsUntil"] as? Int {
        summary += "\n\(count) detail rows  ·  Grant expires " + moment(expiry)
        if let omitted = value["omittedDetailMinutes"] as? Int, omitted > 0 {
          summary += "\n\(omitted) dense minutes contain aggregate usage only."
        }
      }
      return summary
    default: return "Local settings verified."
    }
  }
}
