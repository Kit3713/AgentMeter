import Foundation

/// Public release metadata lives on the viewer. A selected computer supplies
/// installation evidence only and can never choose a URL or a local package.
enum UpdateCenter {
  static let sources = ["agentmeter"] + DeveloperDiagnostics.tools

  static func guideURL(_ id:String) -> String? {
    switch id {
    case "agentmeter": return "https://github.com/Kit3713/AgentMeter/releases/latest"
    case "claude": return "https://code.claude.com/docs/en/setup"
    case "codex": return "https://developers.openai.com/codex/cli/"
    case "gemini": return "https://geminicli.com/docs/get-started/installation/"
    case "ollama": return "https://ollama.com/download"
    case "llama.cpp": return "https://github.com/ggml-org/llama.cpp/releases"
    case "lmstudio": return "https://lmstudio.ai/download"
    case "vllm": return "https://docs.vllm.ai/en/stable/getting_started/installation/"
    case "mlx-lm": return "https://github.com/ml-explore/mlx-lm"
    case "agy": return "https://antigravity.google/docs/cli/reference/"
    case "grok": return "https://docs.grok.com/build/overview"
    case "antigravity": return "https://antigravity.google/download"
    case "antigravity-ide": return "https://antigravity.google/download"
    case "chatgpt": return "https://chatgpt.com/download/"
    case "codex-desktop": return "https://developers.openai.com/codex/app/"
    case "claude-desktop": return "https://claude.com/download"
    case "gemini-desktop": return "https://gemini.google/desktop/"
    case "cursor": return "https://cursor.com/download"
    case "windsurf": return "https://windsurf.com/download"
    case "zed": return "https://zed.dev/download"
    case "vscode": return "https://code.visualstudio.com/download"
    case "gpt4all": return "https://github.com/nomic-ai/gpt4all/releases"
    case "opencode": return "https://opencode.ai/download"
    case "copilot": return "https://docs.github.com/en/copilot/how-tos/set-up/install-copilot-cli"
    default: return nil
    }
  }

  static func checkHint(_ id:String? = nil) -> String {
    let count = ReleaseCatalog.channelKeys(id).count
    let request:String
    switch id {
    case "grok": request = "Check \(count) Grok CLI release feeds for the legacy and unified channels."
    case "agy": request = "Check \(count) Google release feeds for Antigravity CLI across supported platforms."
    case let id?: request = "Check " + ReleaseCatalog.source(id) + " for this application."
    case nil: request = "Check \(count) public release feeds, including tools that may be absent."
    }
    return request + " This computer makes the requests. Installed versions and Fleet names stay private."
  }

  static func guidance(_ id:String) -> String {
    switch id {
    case "agy": return "The Antigravity CLI has its own updater. An unversioned launcher is shown separately from the desktop app and IDE."
    case "grok": return "Grok CLI updates follow its installed channel. Legacy and unified packages can have different release schedules."
    case "antigravity","antigravity-ide": return "The desktop app and IDE have different releases. Use the matching installer for this computer."
    case "codex-desktop","chatgpt","gemini-desktop","claude-desktop": return "Use the desktop app’s own update control or the publisher’s installer. CLI releases are independent."
    case "cursor","windsurf","vscode","zed": return "Save work before updating the editor. Stable, preview and managed installations can have different versions."
    case "copilot","opencode": return "Keep the original installation channel. An npm release may differ from a native build."
    case "gpt4all": return "Update the app separately from the locally stored models."
    case "claude": return "Follow the Claude Code guide for the way you installed the CLI. Managed channels can lag behind public versions."
    case "codex": return "Use the Codex CLI update instructions for your installation. The desktop app has a separate version."
    case "gemini": return "Check which Gemini CLI release channel you use before updating. This comparison uses the stable channel."
    case "ollama": return "Use the Ollama release for the computer running the model. Finish active requests before restarting the service."
    case "llama.cpp": return "Choose a build for this computer’s CPU and GPU. Check the backend before replacing your current binary."
    case "lmstudio": return "Review the desktop release for this operating system. Updating the app is separate from downloading models."
    case "vllm": return "Check the Python environment and GPU driver requirements of the running server before updating."
    case "mlx-lm": return "Use the Python environment that runs MLX LM. Check the model and hardware requirements before changing it."
    default: return "Review the release notes, verify the package and complete installation on the computer that owns the app."
    }
  }
}

extension UpdateCenter {
  /// Read the app and tool receipts independently. Checking Codex today
  /// cannot give last week's AgentMeter package a new timestamp.
  static func catalog(at now:Int) -> ReleaseCatalog? {
    let record = ReleaseCatalog.saved(now:now)
    guard let app = UpdateCommand.latest(now:now) else { return record }
    return record?.includingApp(app,at:now) ?? app
  }

  struct Context {
    let raw:ObjectMap, local:Bool, shared:Bool, historical:Bool
    let target:String?
    let installed:[String:String]
    let offers:[String:FleetToolUpgrade.Offer]
    let retryAt:[String:Int]
    let catalog:ReleaseCatalog?
    let review:ObjectMap?
    let deferrals:UpdateDeferral

    init(_ result:ObjectMap,catalog:ReleaseCatalog?,now:Int) {
      raw = result["doctor"] as? ObjectMap ?? [:]
      local = result["source"] as? String == "local"
      shared = result["source"] as? String == "shared"
      historical = result["fresh"] as? Bool == false || ((result["freshUntil"] as? Int) ?? Int.max) <= now
      self.catalog = catalog
      var tools = shared ? [:] : (raw["tools"] as? [String:String]) ?? [:]
      tools["agentmeter"] = raw["version"] as? String
      installed = tools
      if local { target = "local" }
      else if let id = result["machineID"] as? String, FleetID.valid(id) { target = id }
      else { target = nil }
      if !local,!historical,!shared,let target,(result["expiresAt"] as? Int ?? 0) > now {
        offers = FleetToolUpgrade.offers(machine:target,now:now).filter { tools[$0.key] == $0.value.approval.installed }
      } else { offers = [:] }
      retryAt = local && !historical ? ToolUpdate.retries(at:now) : offers.compactMapValues { $0.retryAt }
      if local,let catalog,catalog.failedAt("agentmeter") == nil {
        review = try? UpdateCommand.review(catalog,asCLI:UpdateCommand.cli,now:now)
      } else { review = nil }
      deferrals = UpdateDeferral(at:now)
    }

    // Each tool has one public ID. Choose the feed only from this host's
    // evidence, including its architecture and installed release channel.
    private func availability(_ id:String,channel:String?,latest:String?) -> (String,String,String) {
      let app = id == "agentmeter"
      if historical { return ("historical","Last seen","Reconnect this computer to compare a current installation.") }
      guard let version = installed[id] else {
        return ("unknown","Unverified","No supported installation record was found. The tool may use another location.")
      }
      if version == "Unknown" {
        return ("unknown","Version unknown","The launcher was identified. Its installed version is unavailable, so no update is inferred.")
      }
      if !ReleaseCatalog.comparable(id,platform:raw["platform"] as? String) {
        return ("manual","Installed","Use the publisher’s own update channel on this computer. No comparable public version is available.")
      }
      guard let channel else {
        let reason = id == "grok" ? "Could not identify the installed Grok CLI channel." :
          "A matching platform and CPU architecture are required for this comparison."
        return ("manual","Check with publisher",reason)
      }
      if catalog?.failedAt(channel) != nil {
        return ("failed","Check failed","The publisher did not return a usable release. Check again before deciding.")
      }
      guard let latest else {
        return ("unchecked","Not checked","Check the public release to compare with this installation.")
      }
      guard let order = ReleaseVersion.compare(version,latest) else {
        return ("unknown","Compare manually","The installed and published versions use different release formats.")
      }
      if order == 0 { return ("current","Up to date","Matches the checked release.") }
      if id == "opencode",ReleaseVersion.components(version)?.first != ReleaseVersion.components(latest)?.first {
        return ("unknown","Review channel","The published CLI uses a different major version. Review the migration instructions before changing channels.")
      }
      if ReleaseCatalog.macCasks[id] != nil {
        return order < 0
          ? ("available","Newer Mac release","The Homebrew cask has a newer version. The installed channel may update independently.")
          : ("ahead","Ahead of cask","This computer has a newer release than the Homebrew cask.")
      }
      if order > 0 { return ("ahead","Ahead of stable","This installation is newer than the public stable version.") }
      if app && local && review == nil {
        return ("unsupported","Review release","A newer version is published. No verified download matches this installation.")
      }
      if app && !local {
        return ("available","Update available","Install on the selected machine. Managed Linux CLI installations can use an approved Fleet activation.")
      }
      if app, review?["resumeID"] != nil {
        return ("available","Download ready","Verify the saved package again to continue the installation.")
      }
      return ("available","Update available",app ? "Review the matching package before downloading." :
        "A newer public version is available. Check your installation channel before updating.")
    }

    private func item(_ id:String) -> ObjectMap {
      let app = id == "agentmeter"
      let detected = installed[id] != nil
      let comparable = ReleaseCatalog.comparable(id,platform:raw["platform"] as? String)
      let channel = comparable ? ReleaseCatalog.channel(id,installed:installed[id],doctor:raw) : nil
      let latest = channel.flatMap { key -> String? in
        guard let value = catalog?.versions[key],
              ReleaseCatalog.GrokChannel(rawValue:key)?.accepts(value) != false else { return nil }
        return value
      }
      let (state,status,detail) = availability(id,channel:channel,latest:latest)
      let installer = ["antigravity","antigravity-ide","chatgpt","claude-desktop","gemini-desktop",
                       "cursor","windsurf","zed","vscode","gpt4all","ollama","lmstudio"].contains(id)
      let source = comparable ? ReleaseCatalog.source(channel ?? id) : "Publisher updater"
      let canDefer = target != nil && ["available","unsupported"].contains(state)
      var info:ObjectMap = ["id":id,"name":DeveloperDiagnostics.names[id] ?? "AgentMeter",
        "kind":app ? "app":"tool","detected":detected,"state":state,"status":status,"detail":detail,
        "guidance":UpdateCenter.guidance(id),"canCheck":!historical && comparable,"canDefer":canDefer,
        "guideLabel":app ? "Release notes" : (installer && local ? "Get installer…" : "Publisher guide"),
        "releaseSource":source, "canStart":false]
      info["guideURL"] = UpdateCenter.guideURL(id)
      info["installed"] = installed[id]
      if comparable { info["checkHint"] = UpdateCenter.checkHint(id) }
      if let channel {
        info["latest"] = latest
        if latest != nil { info["checkedAt"] = catalog?.checkedAt(channel) }
        info["failedAt"] = catalog?.failedAt(channel)
        if latest != nil || catalog?.failedAt(channel) != nil { info["detail"] = source + " · " + detail }
      }
      if !app,!historical,!shared,let version = installed[id] {
        info["retryAt"] = retryAt[id]
        if !["failed","current","ahead"].contains(state) {
          let method = local ? ToolUpdate.resolve(id,installed:version,verify:false)?.method : offers[id]?.approval.method
          if let method {
            let updater = ToolUpdateCommand.methodName(method)
            info["canStart"] = retryAt[id] == nil
            if retryAt[id] != nil { info["canStartAfterRetry"] = true }
            info["startLabel"] = local ? "Update…" : "Push update…"
            info["startHint"] = "Review the update with " + updater + "."
            info["updateReason"] = (local ? "Uses " : "The selected computer uses ") + updater + "."
          } else {
            let reason = manualReason(id,version:version)
            info["startHint"] = reason
            info["updateReason"] = reason
          }
        } else if state == "failed" {
          info["updateReason"] = "Retry the release check or review the publisher’s instructions."
        }
      }
      if canDefer { info["deferredUntil"] = deferrals.until(target:target,tool:id,version:latest) }
      return info
    }

    private func manualReason(_ id:String,version:String) -> String {
      if !local {
        if id == "agy",version == "Unknown",raw["platform"] as? String == "macOS" {
          return "Recheck on the reporting Mac, or request a fresh inventory with administrator, Insights and tool update access."
        }
        return "A push needs a verified updater on the selected computer and administrator access with Insights and tool updates."
      }
      switch id {
      case "antigravity": return "Choose the Antigravity app download. The IDE and CLI use separate installers."
      case "antigravity-ide": return "Use the IDE’s update prompt or choose the IDE download. Save work before restarting."
      case "agy" where version == "Unknown" && raw["platform"] as? String == "macOS":
        return "Recheck the installed version to identify a signed Antigravity CLI. The IDE has a separate updater."
      case "agy": return "Check which CLI you installed before using the publisher’s agy update command."
      case "grok": return "Confirm the intended Grok CLI installation before using the publisher’s grok update command."
      default: return "AgentMeter could not verify a direct updater for this installation. Use the publisher’s instructions."
      }
    }

    func render(now:Int,only:String? = nil) -> ObjectMap {
      // A basic shared report never implies a remote tool inventory.
      let keys = shared ? ["agentmeter"] : UpdateCenter.sources
      let entries = keys.filter { key in
        if let only { return key == only }
        return key == "agentmeter" || DeveloperDiagnostics.legacyTools.contains(key) || installed[key] != nil
      }.map(item)
      func rank(_ x:ObjectMap) -> Int {
        if x["kind"] as? String == "app" { return 0 }
        if x["detected"] as? Bool != true { return 6 }
        if x["deferredUntil"] != nil { return 5 }
        switch x["state"] as? String {
        case "available","unsupported": return 1
        case "failed": return 2
        case "unknown","unchecked": return 3
        default: return 4
        }
      }
      let items = entries.sorted { rank($0) < rank($1) }
      let known = items.filter { $0["detected"] as? Bool == true }
      let deferred = known.filter { $0["deferredUntil"] != nil }.count
      let available = known.filter { ["available","unsupported"].contains($0["state"] as? String ?? "") &&
        $0["deferredUntil"] == nil }.count
      let failed = known.filter { $0["state"] as? String == "failed" }.count
      let unchecked = known.filter { ["unchecked","unknown"].contains($0["state"] as? String ?? "") }.count
      let manual = known.filter { $0["state"] as? String == "manual" }.count
      var summary:String
      if historical { summary = "Showing the last report" }
      else if known.isEmpty { summary = "No verified versions" }
      else if available > 0 { summary = available == 1 ? "1 update available":"\(available) updates available" }
      else if failed > 0 { summary = failed == 1 ? "1 check failed":"\(failed) checks failed" }
      else if unchecked > 0 { summary = unchecked == 1 ? "1 version to check":"\(unchecked) versions to check" }
      else if manual > 0 { summary = manual == 1 ? "1 publisher check needed":"\(manual) publisher checks needed" }
      else if deferred > 0 { summary = deferred == 1 ? "1 update set aside":"\(deferred) updates set aside" }
      else { summary = known.count == 1 ? "No newer stable version":"No new updates for \(known.count) detected apps" }
      var center:ObjectMap = ["title":"Update Center","summary":summary,"items":items,"historical":historical,
        "available":available,"attention":available+failed,"detected":known.count,"failed":failed,
        "deferred":deferred,"canCheck":!historical,"canInspect":true,"checkHint":UpdateCenter.checkHint()]
      center["checkedAt"] = items.flatMap { r in [r["checkedAt"] as? Int,r["failedAt"] as? Int].compactMap { $0 } }.max()
      if local {
        center["history"] = UpdateCommand.activity(now:now,asCLI:UpdateCommand.cli)
        center["toolHistory"] = ToolUpdateCommand.recent(now:now).prefix(12).map { ToolUpdateCommand.render($0) }
      }
      else { center["history"] = [ObjectMap]() }
      if historical { center["note"] = "Historical versions are excluded from current update counts." }
      else if shared { center["note"] = "This shared report includes AgentMeter only. Tool and driver details require Insights access." }
      else if failed != 0 { center["note"] = "A failed check can show an earlier version. Retry it before updating." }
      else if !local { center["note"] = "Public releases are checked here. A remote update requires an approved updater and a separate administrator grant." }
      return center
    }
  }

  static let help = """
    agentmeter update [--all | --tool ID] [--machine HOST] [--refresh | --inspect] [--json]
    agentmeter update [--machine HOST] --defer ID --version VERSION [--apply] [--json]
    agentmeter update [--machine HOST] --restore ID --version VERSION [--apply] [--json]
    agentmeter update --start ID [--machine HOST] [--review REVIEW_ID --apply] [--json]
    Use --all for Update Center or --tool for a specific app. IDs are
    \(sources.joined(separator:", ")).
    Use --start to review an installed updater. Only the same one-use review
    plus --apply can launch it. Check the installation again to confirm the
    result. Fleet pushes require administrator access, insights and tool-updates.
    --inspect rechecks inventory without contacting publishers. A supported
    Mac can ask a verified Antigravity CLI for its version in isolation.
    On a managed Mac this also requires administrator and tool update access.
    --refresh checks public catalogs from the viewer. Use --tool to check one
    tool across its public channels. A recent start shows the retry time.
    Set a release aside for 24 hours or restore it in this viewer. Review the
    exact version first. Changing this preference never updates a reporter.
    """

  static func manages(_ args:[String]) -> Bool {
    args.contains { ["--all","--tool","--machine","--defer","--restore","--inspect","--start","--review"].contains($0) }
  }

  static func command(_ args:[String],now:Int) throws -> ObjectMap {
    if args.contains("--start") || args.contains("--review") { return try ToolUpdateCommand.run(args,now:now) }
    return try DeveloperDiagnostics.run(args,now:now,updatesOnly:true)
  }

  static func text(_ result:ObjectMap) -> String {
    guard let center = result["updateCenter"] as? ObjectMap else { return "Update Center unavailable." }
    let host = result["host"] as? String ?? "Unknown computer"
    let origin = result["source"] as? String ?? "unknown"
    let age = (result["ageSeconds"] as? Int).map { " · " + duration(max(0,$0)) + " old" } ?? ""
    var lines = ["Update Center · \(host) · \(origin)" + age, center["summary"] as? String ?? ""]
    if let note = center["note"] as? String { lines.append(note) }
    for item in center["items"] as? [ObjectMap] ?? [] {
      guard let name = item["name"] as? String, let id = item["id"] as? String else { continue }
      var values = [name + " (" + id + ")",item["installed"] as? String ?? "Unverified"]
      if let latest = item["latest"] as? String { values.append("Public " + latest) }
      if let until = item["deferredUntil"] as? Int {
        values.append("Set aside until " + dateAt(until).formatted(date:.abbreviated,time:.shortened))
      } else { values.append(item["status"] as? String ?? "Unknown") }
      if let stamp = item["checkedAt"] as? Int { values.append(dateAt(stamp).formatted(date:.abbreviated,time:.shortened)) }
      lines.append(values.joined(separator:" · "))
      if let deadline = item["retryAt"] as? Int {
        lines.append("  Recheck the installed version. Next review at " + dateAt(deadline).formatted(date:.abbreviated,time:.standard) + ".")
      } else if item["canStart"] as? Bool == true && item["deferredUntil"] == nil {
        let target = (result["machineID"] as? String).map { " --machine " + $0 } ?? ""
        lines.append("  Review with agentmeter update --start " + id + target)
      }
      let needsHelp = item["detected"] as? Bool == true && item["canStart"] as? Bool != true &&
        ["manual","unknown","unchecked","failed"].contains(item["state"] as? String ?? "")
      if needsHelp || item["state"] as? String == "available" || result["tool"] != nil {
        if let detail = item["detail"] as? String { lines.append("  " + detail) }
        if let reason = item["updateReason"] as? String { lines.append("  " + reason) }
        if let link = item["guideURL"] as? String { lines.append("  " + link) }
      }
    }
    for entry in (center["toolHistory"] as? [ObjectMap] ?? []).prefix(3) where result["tool"] == nil || result["tool"] as? String == entry["tool"] as? String {
      if let label = entry["title"] as? String,let at = entry["at"] as? Int {
        lines.append(label+" · "+dateAt(at).formatted(date:.abbreviated,time:.shortened))
      }
    }
    if let preference = result["preference"] as? ObjectMap, let title = preference["title"] as? String { lines.append(title) }
    if let plan = result["update"] as? ObjectMap { lines.append(UpdateCommand.text(plan.merging(["state":"available"]) { _,n in n })) }
    return lines.joined(separator:"\n")
  }
}
