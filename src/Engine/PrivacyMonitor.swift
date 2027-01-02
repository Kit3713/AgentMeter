import Foundation
import AgentMeterCore

/// A viewer-local comparison of public privacy readings. This is never part
/// of a reporter packet, diagnostic support copy, MCP response or event log.
final class PrivacyMonitor: @unchecked Sendable {
  static let shared = PrivacyMonitor()
  static let help = """
    agentmeter privacy [--machine HOST] [--inspect] [--json]
    agentmeter privacy [--machine HOST] --watch [--samples N] [--json]
    Compare current permissions, versions, linked tools and TCP categories with the
    first reading. Watch checks every 30 seconds until interrupted or N readings
    (1–2880). JSON watch emits one summary per line. No baseline is written to disk.
    Watching a peer reads permitted reports already on this computer. A separate
    --inspect requests a fresh review. More detail requires Insights and AI privacy.
    A snapshot can miss activity. Changes do not establish cause or data transfer.
    For private notices use Security & Privacy in the desktop app, including
    Fleet Connect for CLI-only reporters. See manage approve-alerts and fleet watch.
    No private notices are available through privacy, doctor, MCP or ordinary reports.
    """

  private struct Subject:Equatable {
    let host:String, identity:String, platform:String, scope:String
  }
  private struct Fact:Equatable {
    let label:String, value:String
    let review:Bool
  }
  private struct Snapshot {
    let subject:Subject
    let at:Int
    var facts = [String:Fact]()
    var unavailable = Set<String>()

    init(subject:Subject,report:AIPrivacyReport,apps:[ObjectMap],authorized:Bool) {
      self.subject = subject
      at = report.asOf
      for app in apps {
        guard let id = app["id"] as? String,let name = AIPrivacyEvidence.names[id] else { continue }
        func add(_ key:String,_ label:String,_ value:String,_ review:Bool = false) {
          let code = id + "/" + key
          // Ambiguous labels cannot be paired reliably across two snapshots.
          guard label.utf8.count <= 100, value.utf8.count <= 200,
                facts[code] == nil, !unavailable.contains(code) else {
            facts[code] = nil
            unavailable.insert(code)
            return
          }
          facts[code] = Fact(label:name + " · " + label,value:value,review:review)
        }
        for tool in [id] + (AIPrivacyEvidence.relatedTools[id] ?? []) {
          guard let version = report.tools[tool], DeveloperDiagnostics.safeVersion(version) else { continue }
          let title = DeveloperDiagnostics.names[tool] ?? name
          add("version/" + tool,title + " version",version)
        }
        // Basic reporters can compare the counts they already shared. A
        // missing family is never converted to a zero or an exit event.
        let sample = report.evidence.observedAt
        let fresh = sample.map { (report.now-(report.share ? 150 : 90)...report.now+10).contains($0) } ?? false
        if fresh,let use = report.evidence.activity[id],let processes = use.processes {
          add("processes","Linked processes",String(processes))
          if let children = use.children { add("children","Child processes",String(children)) }
        }
        guard authorized else { continue }
        // Compare only locally rendered readings from a checked source.
        for section in app["sections"] as? [ObjectMap] ?? [] {
          guard let group = section["id"] as? String, ["settings","permissions"].contains(group) else { continue }
          for row in section["rows"] as? [ObjectMap] ?? [] {
            guard let label = row["title"] as? String,let value = row["value"] as? String,
                  row["guidance"] as? Bool != true,
                  let state = row["state"] as? String, ["info","review","ask","limited"].contains(state) else { continue }
            add(group + "/" + label,label,value,state == "review")
          }
        }
        guard fresh,let use = report.evidence.activity[id] else { continue }
        if let categories = use.helpers, use.children != nil {
          let names = categories.compactMap { AIPrivacyEvidence.Use.helperLabels[$0] }.sorted()
          add("helpers","Child tools",names.isEmpty ? "None observed" : names.joined(separator:", "))
        }
        if let flags = use.tcp, use.tcpChecked == use.processes, use.tcpPartial != true,
           use.children != nil, let t = report.evidence.networkAt, (report.now-150...report.now+5).contains(t) {
          func seen(_ local:Int,_ other:Int) -> String {
            let kinds = [(local,"loopback"),(other,"non-loopback")].compactMap { flags & $0.0 != 0 ? $0.1 : nil }
            return kinds.isEmpty ? "None observed" : kinds.joined(separator:" + ")
          }
          add("tcp","Established TCP",seen(Int(AM_AI_TCP_LOCAL),Int(AM_AI_TCP_OTHER)))
          add("listen","TCP listener",seen(Int(AM_AI_LISTEN_LOCAL),Int(AM_AI_LISTEN_OTHER)),
              flags & Int(AM_AI_LISTEN_OTHER) != 0)
        }
      }
    }
  }

  private struct Session {
    let baseline:Snapshot
    let last:Int
    let seen:Int
    let expiry:Int
  }
  private let lock = NSLock()
  private var active = [UUID:Session]()
  private var stopped = [UUID:TimeInterval]()
  private static let timeout = 120

  func forget(_ id:UUID) {
    lock.lock(); defer { lock.unlock() }
    active[id] = nil
    // A slow inventory query may finish after navigation or cancellation.
    stopped[id] = ProcessInfo.processInfo.systemUptime
    if stopped.count > 64,let key = stopped.min(by:{ $0.value < $1.value })?.key { stopped[key] = nil }
  }

  private func prune(at time:Int) {
    active = active.filter { time >= $0.value.last && time < $0.value.expiry }
    let uptime = ProcessInfo.processInfo.systemUptime
    stopped = stopped.filter { uptime < $0.value + Double(Self.timeout) }
  }

  func observe(_ id:UUID, report:AIPrivacyReport, context:ObjectMap, apps:[ObjectMap], authorized:Bool) -> ObjectMap {
    let now = report.now
    func result(_ state:String,_ summary:String,_ note:String,_ rows:[ObjectMap] = []) -> ObjectMap {
      ["title":"Changes since watch started","summary":summary,"note":note,"state":state,
       "asOf":report.asOf,"rows":rows,"intervalSeconds":30]
    }
    let host = context["host"] as? String ?? ""
    let identity = context["machineID"] as? String ?? ""
    let expiry = context["expiresAt"] as? Int
    let scope = report.local ? "local" : authorized ? "privacy" : report.share ? "shared" : "insights"
    let subject = Subject(host:host,identity:identity,platform:report.platform,scope:scope)
    lock.lock(); defer { lock.unlock() }
    prune(at:now)
    guard stopped[id] == nil, report.detailed, !report.historical, context["fresh"] as? Bool != false,
          !host.isEmpty, report.asOf > 0, (now-150...now+10).contains(report.asOf),
          (context["freshUntil"] as? Int ?? Int.max) > now,
          report.local || (FleetID.valid(identity) && (report.share || (expiry ?? 0) > now)) else {
      active[id] = nil
      return result("paused","Waiting for a current reading","No comparison. Check the selected installation and its access.")
    }
    let current = Snapshot(subject:subject,report:report,apps:apps,authorized:authorized)
    guard !current.facts.isEmpty else {
      active[id] = nil
      let reason = report.share ? "Shared summaries omit detailed privacy checks. Insights and AI privacy access are required." :
        "No comparable readings. Missing permissions and incomplete TCP checks stay unknown."
      return result("unavailable","No comparable readings",reason)
    }
    let previous = active[id]
    let keep = previous.map { $0.baseline.subject == subject && $0.seen <= current.at } ?? false
    let baseline = keep ? (previous?.baseline ?? current) : current
    let until = min(expiry ?? Int.max,now+Self.timeout)
    if active[id] == nil,active.count >= 8,let key = active.min(by:{ $0.value.last < $1.value.last })?.key {
      active[key] = nil
    }
    active[id] = Session(baseline:baseline,last:now,seen:current.at,expiry:until)
    DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+Double(until-now)) { [weak self] in
      guard let self else { return }
      self.lock.lock(); defer { self.lock.unlock() }
      if self.active[id]?.expiry == until { self.active[id] = nil }
    }
    let origin = dateAt(baseline.at).formatted(date:.abbreviated,time:.standard)
    let source = report.local ? "Local snapshots" : report.share ? "Shared counts only" : "Permitted reports only"
    let note = source + " · since " + origin + ". No attribution of cause or transfer."
    guard keep else {
      return result("baseline","Watching \(current.facts.count) readings",note + " Review flagged settings even on the first check.")
    }
    let keys = Set(baseline.facts.keys).intersection(current.facts.keys)
    var changes = [ObjectMap]()
    for key in keys.sorted() {
      guard let before = baseline.facts[key], let after = current.facts[key], before.value != after.value else { continue }
      let explanation = key.contains("/version/") ? "Installed version changed. Compare other observations separately." :
        "Observed values differ. Activity between checks can be missed."
      changes.append(AIPrivacyReport.row(after.label,before.value+" → "+after.value,explanation,after.review ? "review":"info"))
    }
    let count = changes.count
    let flagKeys = current.facts.keys.filter { baseline.facts[$0] == nil && current.facts[$0]?.review == true }
    for key in flagKeys.sorted() {
      guard let fact = current.facts[key] else { continue }
      changes.append(AIPrivacyReport.row(fact.label,fact.value,
        "First observed during this watch. No earlier value confirms when it changed.","review"))
    }
    changes.sort { ($0["state"] as? String == "review") && ($1["state"] as? String != "review") }
    let missing = baseline.facts.count - keys.count
    let added = current.facts.count - keys.count
    let gaps = missing+added > 0 ? " \(missing) unavailable now · \(added) without an earlier reading." : ""
    let same = !report.local && previous?.seen == current.at
    let summary = keys.isEmpty ? "No overlapping readings" :
      "\(count) " + (count == 1 ? "difference":"differences") + " across \(keys.count) comparable readings"
    let detail = note + gaps + (same ? " Same reporter sample." : "") + (changes.count > 24 ? " Showing 24." : "")
    let title = summary + (flagKeys.isEmpty ? "" : " · \(flagKeys.count) newly observed to review")
    var output = result(keys.isEmpty ? "unavailable" : count > 0 ? "changed":"watching",title,detail,Array(changes.prefix(24)))
    output["firstSeenReviews"] = flagKeys.count
    output["compared"] = keys.count
    if !keys.isEmpty { output["differences"] = count }
    output["baselineAt"] = baseline.at
    output["repeated"] = same
    return output
  }

  static func query(_ flags:[String],now:Int) throws -> ObjectMap {
    if flags.count == 3, flags[0] == "--forget", flags[2] == "--json",let id = UUID(uuidString:flags[1]) {
      shared.forget(id)
      return ["ok":true]
    }
    guard !flags.contains("--privacy"), !flags.contains("--monitor") else { throw EngineFailure(help) }
    return try DeveloperDiagnostics.run(flags + ["--privacy"],now:now)
  }

  static func watch(_ flags:[String]) throws {
    let id = UUID()
    defer { shared.forget(id) }
    var args = ["--privacy","--monitor",id.uuidString]
    var count:Int?
    var watch = false
    var it = flags.makeIterator()
    while let key = it.next() {
      switch key {
      case "--watch" where !watch: watch = true
      case "--samples" where count == nil:
        guard let raw = it.next(),let value = Int(raw),(1...2880).contains(value) else { throw EngineFailure(help) }
        count = value
      case "--machine":
        guard let name = it.next() else { throw EngineFailure(help) }
        args += [key,name]
      case "--json": args.append(key)
      default: throw EngineFailure(help)
      }
    }
    guard watch else { throw EngineFailure(help) }
    var remaining = count
    while true {
      try AgentAccess.cli(["privacy"] + args,repeatSample:true)
      let result = try DeveloperDiagnostics.run(args,now:epoch())
      guard let report = result["privacy"] as? ObjectMap,let monitor = report["monitor"] as? ObjectMap else {
        throw EngineFailure("Privacy comparison unavailable.",2)
      }
      let text:String
      if args.contains("--json") {
        var line = ObjectMap()
        for key in ["schema","host","machineID","source","asOf","fresh","ageSeconds","expiresAt"] { line[key] = result[key] }
        line["monitor"] = monitor
        line["summary"] = report["summary"]
        line["reviewCount"] = report["reviewCount"]
        text = String(decoding:try JSONSerialization.data(withJSONObject:line,options:[.sortedKeys]),as:UTF8.self)
      } else {
        let age = (result["ageSeconds"] as? Int).map { "\($0) s old" }
        var lines = [[result["host"],report["source"],age,report["summary"],monitor["summary"]].compactMap { $0 as? String }.joined(separator:" · "),
                     monitor["note"] as? String ?? ""]
        for row in monitor["rows"] as? [ObjectMap] ?? [] {
          lines.append([row["title"],row["value"]].compactMap { $0 as? String }.joined(separator:" · "))
        }
        text = lines.joined(separator:"\n")
      }
      try FileHandle.standardOutput.write(contentsOf:Data((text + "\n").utf8))
      if remaining == 1 { return }
      if let n = remaining { remaining = n-1 }
      Thread.sleep(forTimeInterval:30)
    }
  }
}
