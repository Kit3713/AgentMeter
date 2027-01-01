import Foundation
import AgentMeterCore

/// The selected reporter supplies validated facts. Only the viewer maps
/// them to descriptions, review guidance and OS-specific controls.
struct AIPrivacyReport {
  typealias Evidence = AIPrivacyEvidence
  typealias Row = ObjectMap
  let evidence:Evidence
  let platform:String
  let scope:String
  let asOf:Int,now:Int
  let historical:Bool, detailed:Bool
  let tools:[String:String]
  var observerCoverage:Row?

  var local:Bool { scope == "local" }
  var share:Bool { scope == "shared" }
  var actions:Bool { local && detailed && !historical && platform == FleetInspection.platformName }
  private var currentProcesses:Bool {
    guard !historical, let t = evidence.observedAt else { return false }
    return (now-(share ? 150 : 90)...now+(share ? 10 : 5)).contains(t)
  }
  private func relatedInstallation(_ id:String) -> Bool {
    (Evidence.relatedTools[id] ?? []).contains { tools[$0] != nil }
  }
  var origin:String {
    if historical { return "Historical report" }
    switch scope {
    case "local": return "This computer"
    case "live": return "Live Insights"
    case "cached": return "Saved Insights"
    default: return "Shared report"
    }
  }
  static func row(_ title:String,_ value:String,_ note:String,_ state:String = "info",control:String? = nil) -> Row {
    var row:Row = ["title":title,"value":value,"note":note,"state":state]
    row["control"] = control
    return row
  }
  func section(_ key:String,_ title:String,_ note:String,_ rows:[Row]) -> Row {
    ["id":key,"title":title,"note":note,"rows":rows]
  }

  func settings(_ id:String) -> Row {
    if id == "api" {
      return section("settings","Configuration","Aggregated API usage from connected feeds.",[
        Self.row("Data controls","Review in the provider account",
          "Logging, retention and training choices vary by service and account. Usage records cannot establish those settings.","unknown")])
    }
    var rows = [Row]()
    let found = evidence.settings[id]
    if let fields = found {
      switch id {
      case "codex": rows = CodexPrivacy.rows(fields)
      case "ollama": rows = OllamaPrivacy.rows(fields)
      default: rows = AIClientPreferences.rows(id,fields)
      }
      rows.insert(contentsOf:PrivacyRuleTargets.review(id,fields:fields),at:0)
    }
    let cli = Evidence.commandLine.contains(id)
    if rows.isEmpty {
      let hint:String
      if share { hint = "Shared reports omit private app settings. Ask the reporter owner about Insights and AI privacy access." }
      else if !local && found == nil && cli { hint = "Use Recheck with Insights and AI privacy access on a 0.9.2 or newer reporter." }
      else { hint = "Review permissions and connected tools in the app that runs the task." }
      rows.append(Self.row(cli ? "CLI preferences":"App settings","Not verified",hint,"unknown"))
    }
    // Useful settings to inspect, never infer provider-side behavior from
    // a local app launch, a paid plan or a network connection.
    let instructions = rows.count
    switch id {
    case "cursor":
      rows.append(Self.row("Codebase indexing","Check in Cursor",
        "Review Privacy Mode, indexed folders and project exclusions. Indexing can send code for processing.","unknown"))
    case "claude":
      rows.append(Self.row("Feedback uploads","Check before sending",
        "A feedback report can include conversations and session logs. Review the prompt before sharing a transcript."))
    case "codex":
      rows.append(Self.row("Connected apps","Check your account",
        "Review connected apps, cloud tasks and data controls separately. CLI permissions cover local commands."))
    case "gemini":
      rows.append(Self.row("Folder trust","Check the project",
        "Workspace settings and policy files can change tool permissions for a trusted folder."))
    default:
      if Evidence.models.contains(id) {
        rows.append(Self.row("Serving and storage","Review server settings",
          "Check which interfaces the server uses, whether clients need authentication and where request logs are kept."))
        if id == "ollama", found?["status"] != "configured" {
          rows.append(Self.row("Cloud features","Check the active model",
            "A local Ollama process can use a cloud model. Check the selected model and cloud settings before sending private input."))
        }
      } else {
        rows.append(Self.row("Context sharing","Review in the app",
          "Check indexing, extensions, connected accounts, conversation history and feedback settings before sharing a project."))
      }
    }
    for i in instructions..<rows.count { rows[i]["guidance"] = true }
    let note = cli ? "Saved CLI settings. Project rules, organization policies, profiles and session choices can override them." :
      "Your account, installation and active project can change what the app can access."
    return section("settings","Configuration",note,rows)
  }

  func permissions(_ id:String) -> Row {
    if id == "api" || id == "local" {
      return section("permissions","OS permissions","A usage feed can include several programs.",[
        Self.row("Originating app","Unknown",
          "Check the specific app, runtime or launcher that handled the request. Usage totals alone cannot identify its permissions.","unknown")])
    }
    let bundle = id == "codex" || id == "claude" ? id + "-desktop" : id
    var rows = [Row]()
    if let fields = evidence.apps[bundle] {
      switch platform {
      case "macOS": rows = AppleAppPrivacy.rows(bundle,fields)
      case "Windows": rows = WindowsAppPrivacy.rows(bundle,fields)
      case "Linux": rows = LinuxAppPrivacy.rows(bundle,fields)
      default: break
      }
    }
    var controls = Set(rows.compactMap { $0["control"] as? String })
    func review(_ key:String,_ title:String,_ text:String) {
      guard controls.insert(key).inserted else { return }
      rows.append(Self.row(title,"Check on device",text,"unknown",control:key))
    }
    let cli = Evidence.commandLine.contains(id)
    let desktop = evidence.apps[bundle] != nil || relatedInstallation(id) || !cli && !Evidence.models.contains(id)
    let note:String
    switch platform {
    case "macOS":
      note = cli ? "Check the desktop app and the terminal or editor that runs the CLI. An app declaration cannot confirm a grant." :
        "A declared purpose describes a possible request. Review actual grants in Privacy & Security."
      review("files","Files and folders","Check access to protected folders and removable or network volumes.")
      review("full-disk","Full Disk Access","Review broad disk access for the app and its launcher.")
      if desktop {
        review("screen","Screen recording","Check which apps can capture screen content and system audio.")
        review("accessibility","Accessibility","Review control of the keyboard, pointer and other apps.")
        review("automation","Automation","Check which apps can send commands to other apps.")
        review("microphone","Microphone","Check access for dictation and audio input.")
        review("camera","Camera","Review which apps can capture video.")
      }
      review("local-network","Local network","Check access to devices on your local network. This setting does not govern all internet traffic.")
    case "Windows":
      note = "Desktop programs can inherit your account’s access. Windows offers only some permissions per app."
      review("files","File system","Check file permissions for the app, terminal and working folder. Review the folder’s Security tab.")
      if desktop {
        review("microphone","Microphone","Check recent access and the desktop-app microphone setting.")
        review("camera","Camera","Check recent access and the desktop-app camera setting.")
      }
      review("privacy","Privacy & security","Check Windows privacy settings and the program’s own integration controls.")
    default:
      note = "Native processes use their user or service account’s access. Containers, Flatpak overrides, Snap interfaces and portal grants can change it."
      review("applications","App permissions","Review desktop permissions and overrides for the installed package.")
      review("privacy","Files and devices","On a server, verify the service account, mounted folders, device access and log retention with its owner.")
    }
    var seen = Set<String>()
    for i in rows.indices {
      let key = rows[i]["control"] as? String
      if actions,let key,seen.insert(key).inserted { rows[i]["action"] = "Open Settings" }
      else { rows[i]["control"] = nil; rows[i]["action"] = nil }
    }
    return section("permissions","OS permissions",note,rows)
  }

  private func networkRows(_ use:Evidence.Use) -> [Row] {
    guard let flags = use.tcp,let count = use.tcpChecked else {
      guard (use.processes ?? 0) > 0 || use.service == true else { return [] }
      return [Self.row("Network activity","Unverified",share ? "Shared reports omit connection checks." :
        "An eligible process may have exited or may run under another user. Only TCP is checked.","unknown")]
    }
    var rows = [Row]()
    let other = flags & Int(AM_AI_TCP_OTHER) != 0
    let loopback = flags & Int(AM_AI_TCP_LOCAL) != 0
    let partial = use.tcpPartial == true || use.children == nil || count != use.processes
    let label = other ? (loopback ? "Local and non-loopback":"Non-loopback seen") :
      loopback ? "Loopback seen" : partial ? "Inconclusive":"None seen"
    var detail = "\(count) " + (count == 1 ? "process":"processes") + " checked"
    if let stamp = evidence.networkAt { detail += " · " + dateAt(stamp).formatted(date:.abbreviated,time:.shortened) }
    if partial { detail += " · Partial" }
    detail += ". A connection can be inbound or outbound. A non-loopback peer can be on this same computer. Data transfer is unverified."
    rows.append(Self.row("Established TCP",label,detail,partial && !other && !loopback ? "unknown":"info"))
    if (use.childTCP ?? 0) & Int(AM_AI_TCP_OTHER) != 0 {
      rows.append(Self.row("Child connection","Non-loopback seen",
        "A linked child had an open connection beyond loopback. Check the task and its integrations before sharing sensitive context."))
    }
    let broad = flags & Int(AM_AI_LISTEN_OTHER) != 0
    let localListener = flags & Int(AM_AI_LISTEN_LOCAL) != 0
    if broad || localListener {
      let note = broad ?
        "Review who should be able to connect. A listener on a network interface or a wildcard address does not establish external reachability." :
        "A listener was bound to loopback. Check which local apps can use it."
      rows.append(Self.row("TCP listener",broad ? "Beyond loopback":"Loopback seen",note,broad ? "review":"info"))
    }
    return rows
  }

  func activity(_ id:String) -> Row {
    let use = evidence.activity[id]
    var rows = [Row]()
    if let n = use?.processes, n > 0 {
      var value = n == 1 ? "1 process":"\(n) processes"
      if let count = use?.children,count > 0 { value += " · includes \(count) " + (count == 1 ? "child":"children") }
      let family = ["codex","claude"].contains(id)
      var scope = family ? "May include desktop and CLI processes linked to this family." : "Linked by the collector’s process and parent observations."
      if use?.children == nil { scope += " Child coverage is unknown." }
      rows.append(Self.row("Linked processes",value,scope))
    }
    if use?.service == true {
      rows.append(Self.row("Runtime service","Observed","A Linux service was visible. Its activity can overlap user processes and cannot identify a particular request."))
    }
    if let labels = use?.helpers?.compactMap({ Evidence.Use.helperLabels[$0] }),!labels.isEmpty {
      rows.append(Self.row("Child tools",labels.joined(separator:", "),
        "Observed under this app. A running tool alone cannot confirm a file access, upload or command outcome."))
    }
    if let use {
      if currentProcesses,Evidence.models.contains(id),let flags = use.tcp,
         flags & Int(AM_AI_TCP_OTHER) != 0 {
        rows.append(Self.row("Local runtime network","Non-loopback TCP observed",
          "If you expected local-only execution, check downloads, LAN clients and remote inference settings. This can include inbound connections. No upload or cloud inference is established.","review"))
      }
      rows += networkRows(use)
    }
    if let use, use.readBps != nil || use.writeBps != nil {
      let transfers = platform == "Windows"
      let inward = use.readBps.map { bytes($0)+"/s "+(transfers ? "in":"read") }
      let outward = use.writeBps.map { bytes($0)+"/s "+(transfers ? "out":"written") }
      let reading = [inward,outward].compactMap { $0 }.joined(separator:" · ")
      var note = transfers ? "Windows counts files, networking and devices together. These values cannot measure an upload." :
        "Process storage counters cannot show file names, contents or a transfer destination."
      if use.readBps == 0 || use.writeBps == 0 { note += " Whole-byte rates below 1 B/s can display as zero." }
      if use.partialIO == true { note += " Coverage is partial." }
      else if use.partialIO == nil { note += " Per-process coverage is unknown." }
      rows.append(Self.row(transfers ? "Process transfers":"Storage activity",reading,note))
    }
    if let input = use?.input,let output = use?.output {
      var text = "\(input.formatted()) fresh input · \(output.formatted()) output"
      if let cached = use?.cached { text += " · \(cached.formatted()) cached" }
      let span = use?.dayKnown == true ? "since the reporter’s midnight" : "for the reported period"
      var note = "Recorded tokens \(span). Counts cannot measure network bytes or identify the content."
      if use?.cached == nil { note += " Cache coverage is incomplete or unknown." }
      if let stamp = evidence.usageAt { note += " " + dateAt(stamp).formatted(date:.omitted,time:.shortened) + "." }
      rows.append(Self.row("Recorded context",text,note))
    }
    if let recorded = use?.recorded { rows += recorded.rows }
    if rows.isEmpty {
      rows.append(Self.row("Process evidence","No reading","Short runs, other users and unsupported launchers can be missed. Recheck while the app is active.","unknown"))
    }
    let clock = use?.processes != nil || use?.service == true ? evidence.observedAt : nil
    let at = clock.map { (currentProcesses ? "Captured " : "Past sample · ") +
      dateAt($0).formatted(date:.abbreviated,time:.shortened)+" · " } ?? ""
    return section("activity","Observed activity",at+"A snapshot can miss short connections, UDP and delegated work.",rows)
  }
}

extension AIPrivacyReport {
  /// Machine-readable amounts accompany the display rows. Omitted fields
  /// stay unknown. No tool names from a user's configuration are included.
  private func observations(_ use:Evidence.Use) -> Row {
    var result = Row()
    if use.processes != nil || use.service == true {
      result["observedAt"] = evidence.observedAt
      result["processes"] = use.processes
      result["children"] = use.children
      result["childCategories"] = use.helpers
      result["readBps"] = use.readBps
      result["writeBps"] = use.writeBps
      result["partialIO"] = use.partialIO
      result["service"] = use.service
      if use.readBps != nil || use.writeBps != nil { result["basis"] = platform == "Windows" ? "transfers":"storage" }
    }
    if let flags = use.tcp,let count = use.tcpChecked,let at = evidence.networkAt {
      let kinds = [(AM_AI_TCP_LOCAL,"loopback"),(AM_AI_TCP_OTHER,"other"),
                   (AM_AI_LISTEN_LOCAL,"listenerLoopback"),(AM_AI_LISTEN_OTHER,"listenerOther")]
      func seen(_ value:Int) -> [String] { kinds.compactMap { value & Int($0.0) != 0 ? $0.1:nil } }
      var tcp:Row = ["at":at,"checked":count,"partial":use.tcpPartial == true,"seen":seen(flags)]
      tcp["childSeen"] = use.childTCP.map(seen)
      result["tcp"] = tcp
    }
    if let at = evidence.usageAt,let input = use.input,let output = use.output {
      var context:Row = ["at":at,"input":input,"output":output,"hostDay":use.dayKnown == true]
      context["cached"] = use.cached
      result["tokens"] = context
    }
    if let record = use.recorded {
      // An inventory check can take time. Local request selection uses the
      // later review clock. A remote review keeps the reporter's cutoff.
      let cutoff = local ? now : asOf
      result["requests"] = ["from":max(1,cutoff-AIPrivacyActivity.window+1),"until":cutoff+1,"latest":record.latest,
        "limited":record.limited,"records":record.records,"counts":record.sums,"known":record.known] as Row
    }
    return result
  }

  private func item(_ id:String) -> Row? {
    guard let name = Evidence.names[id] else { return nil }
    let use = evidence.activity[id]
    let observed = (use?.processes ?? 0) > 0 || use?.service == true
    let active = currentProcesses && observed
    let configured = ["configured","empty"].contains(evidence.settings[id]?["status"] ?? "") ||
      evidence.settings[id]?[MCPPackageReference.key] != nil
    let bundle = relatedInstallation(id) || evidence.apps.keys.contains { (Evidence.aliases[$0] ?? $0) == id }
    guard tools[id] != nil || use != nil || configured || bundle else { return nil }
    let sections = detailed ? [settings(id),activity(id),permissions(id)] : []
    let facts = sections.flatMap { $0["rows"] as? [Row] ?? [] }
    let reviews = facts.filter { $0["state"] as? String == "review" }
    let review = !reviews.isEmpty && !historical
    let status:String,summary:String
    if historical { status = "Last seen"; summary = "Historical observations only" }
    else if let title = reviews.first?["title"] as? String {
      status = "Review"
      summary = title + (reviews.count > 1 ? " and \(reviews.count-1) more":"")
    } else if active {
      status = "Observed"
      summary = use?.service == true ? "Runtime service observed":"Linked processes in the last sample"
    } else if observed {
      status = "Last seen"
      summary = "Past process sample"
    } else if use?.input != nil || use?.recorded != nil {
      status = "Recorded"
      summary = use?.dayKnown == true ? "Usage since host midnight" : "Recorded usage"
    } else if configured && tools[id] == nil && !bundle {
      status = "Settings found"; summary = "Installation unverified"
    } else {
      status = "Detected"; summary = "Installation metadata found"
    }
    let label = id == "gemini" && relatedInstallation(id) ? "Gemini" : name
    var app:Row = ["id":id,"name":label,"detected":true,"status":status,"summary":summary,"reviewCount":review ? reviews.count : 0,
      "state":historical ? "historical":review ? "review":"info","sections":sections]
    app["version"] = tools[id]
    if detailed,let use { app["observations"] = observations(use) }
    if active { app["active"] = true }
    return app
  }

  var json:Row {
    let apps = Evidence.names.keys.sorted().compactMap(item).sorted { a,b in
      func rank(_ row:Row) -> Int {
        if row["state"] as? String == "review" { return 0 }
        if row["active"] as? Bool == true { return 1 }
        return 2
      }
      return rank(a)<rank(b)
    }
    let count = apps.count
    let review = apps.filter { $0["state"] as? String == "review" }.count
    let summary:String
    let units = count == 1 ? "AI source" : "AI sources"
    if historical { summary = "Historical evidence · \(count) " + units }
    else if count == 0 { summary = share ? "No supported sources in this report" : "No supported AI source detected" }
    else {
      summary = "\(count) " + units + (review == 0 ? " detected":" · \(review) to review")
    }
    let note:String
    if historical { note = "This snapshot is historical. Reconnect for a current report." }
    else if share { note = "Shared activity only. Detailed checks need Insights and AI privacy access on a 0.9.2 or newer reporter." }
    else if !detailed { note = "Review saved settings, app connections and recorded requests." }
    else if !local && evidence.settings.isEmpty && evidence.apps.isEmpty {
      note = "Recheck with Insights and AI privacy access on a 0.9.2 or newer reporter to see saved permissions."
    } else { note = "Saved rules can be overridden. Activity shows what was observed during a sample." }
    let active = apps.filter { $0["active"] as? Bool == true }.count
    let support = ["AI privacy · \(platform) · \(origin)",summary,
                   "\(active) with recent process evidence · \(max(0,now-asOf)) s old",
                   "This summary omits app names, policy values, network details and account data."].joined(separator:"\n")
    var result:Row = ["schema":1,"title":"Privacy & permissions","summary":summary,"note":note,"support":support,
      "platform":platform,"asOf":asOf,"source":origin,"historical":historical,"detailed":detailed,
      "state":historical ? "historical":count == 0 ? "unknown":review > 0 ? "review":"info",
      "canInspect":true,"reviewCount":review,"detected":count,"apps":apps]
    if let observerCoverage, let explanation = observerCoverage["summary"] as? String {
      result["observerCoverage"] = observerCoverage
      result["note"] = note + " " + explanation
    }
    return result
  }

  static func text(_ result:Row) -> String {
    guard let doc = result["privacy"] as? Row else { return "AI privacy report unavailable." }
    var lines = [[doc["title"],result["host"],doc["platform"],doc["source"]].compactMap { $0 as? String }.joined(separator:" · ")]
    if let when = doc["asOf"] as? Int { lines.append(dateAt(when).formatted(date:.abbreviated,time:.standard)) }
    lines += [doc["summary"],doc["note"]].compactMap { $0 as? String }
    if let coverage = doc["observerCoverage"] as? Row, let sensors = coverage["rows"] as? [Row] {
      lines.append("Observation coverage")
      for row in sensors {
        lines.append("  " + ["title","value","note"].compactMap { row[$0] as? String }.joined(separator:" · "))
      }
    }
    for app in doc["apps"] as? [Row] ?? [] {
      lines.append("")
      lines.append([app["name"],app["status"],app["summary"]].compactMap { $0 as? String }.joined(separator:" · "))
      for section in app["sections"] as? [Row] ?? [] {
        lines.append("  "+([section["title"],section["note"]].compactMap { $0 as? String }.joined(separator:" · ")))
        for row in section["rows"] as? [Row] ?? [] {
          let parts = [row["title"],row["value"],row["note"]].compactMap { $0 as? String }
          lines.append("    "+parts.joined(separator:" · "))
        }
      }
    }
    return lines.joined(separator:"\n")
  }
}
