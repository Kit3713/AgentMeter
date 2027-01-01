// Offline replay. No real providers, files, machine identifiers or devices.
// Compile this with the same rule source the app builds on each platform.
import Foundation

@main
enum ObserverScenarios {
  typealias Signal = AIBehavior.Signal
  typealias Tree = AIBehavior.Tree
  static let start = 1_800_000_000
  static let root = Tree(pid:92,birth:40)
  static let survey:[Signal] = [.deviceIdentifier,.securityHardware,.securityProduct]

  static func run(_ signals:[Signal],tree:Tree = root,limit:Int = 0) -> [ObserverReview.Result] {
    var review = ObserverReview(verifiedTree:tree,recordingLimit:limit)!
    return signals.enumerated().map { i,s in
      review.observe(s,from:tree,at:start+i,now:start+i,coverage:.complete)
    }
  }

  static func main() throws {
    // Labels are synthetic fixture metadata and must never enter the rules.
    let labels = ["OpenAI","Google","Anthropic","local model","unknown app"]
    let expected = run(survey).map(\.report)
    for (index,name) in labels.enumerated() {
      let identity = Tree(pid:500+index,birth:UInt64(index+1))
      let replay = run(survey,tree:identity,limit:4)
      precondition(replay.map(\.report) == expected)
      precondition(replay[0].capture == nil && replay[1].capture == nil)
      precondition(replay[2].capture?.observations.map(\.signal) == survey)
      precondition(replay[2].report.findings.contains {
        $0.rule == .deviceSurvey && $0.severity == .high && $0.confidence == .correlated
      })
      print("PASS synthetic Umber Finch pattern on first run · demo label",name)
    }

    // Privileged activity receives attention even on a completely new host.
    for s:Signal in [.sshRead,.browserRead,.keychainRead,.cloudRead,.environmentRead] {
      let pair = run([s,.newDestination],limit:2)
      precondition(pair[0].report.findings.first?.rule == .secretAccess)
      precondition(pair[1].report.findings.first?.rule == .sensitiveEgress)
      precondition(pair[1].capture?.observations.count == 2)
      precondition(run([.newDestination,s]).last?.report.findings.contains{$0.rule == .sensitiveEgress} == false)
    }
    for s:Signal in [.startupChange,.rootCertificateChange,.proxyChange,.hostsChange,.agentPermissionChange] {
      precondition(run([s])[0].report.findings.first?.rule == .systemIntegrity)
    }
    precondition(run([.monitorTamper])[0].report.findings.first?.severity == .critical)
    precondition(run([.mcpChange])[0].report.findings.first?.rule == .mcpChange)
    print("PASS synthetic sensitive access, network sequence, system changes, permissions, monitor and MCP")

    var review = ObserverReview(verifiedTree:root,recordingLimit:2)!
    func send(_ signal:Signal,_ offset:Int) -> ObserverReview.Result {
      review.observe(signal,from:root,at:start+offset,now:start+offset,coverage:.complete)
    }
    _ = send(.deviceIdentifier,0)
    _ = send(.securityHardware,1)
    review.advance(to:start+2,coverage:.partial)
    precondition(send(.securityProduct,3).capture == nil)
    precondition(send(.monitorTamper,4).capture?.observations.count == 2)
    let limited = send(.hostsChange,5)
    precondition(limited.capture?.truncated == true)
    precondition(limited.capture?.observations.map(\.signal) == [.monitorTamper,.hostsChange])
    precondition(send(.monitorTamper,68).capture?.observations.count == 1)
    precondition(run([.monitorTamper])[0].capture == nil)
    precondition(ObserverReview(verifiedTree:root,recordingLimit:65) == nil)
    review.revoke()
    precondition(send(.monitorTamper,69).report.coverage == .unavailable)
    var reused = ObserverReview(verifiedTree:root,recordingLimit:3)!
    let mismatch = reused.observe(.sshRead,from:Tree(pid:92,birth:42),at:start,now:start,coverage:.complete)
    precondition(mismatch.report.observed == 0 && mismatch.capture == nil)
    print("PASS optional memory limit, expiry, missed interval, revocation and PID reuse")

    var detector = AIBehavior()
    let claims = survey.map{ AIBehavior.Event(at:start,signal:$0,source:.hook,tree:root) }
    let context = detector.ingest(claims,at:start,coverage:.complete)
    precondition(context.findings.isEmpty && context.observed == 0)
    for client in ["claude","codex"] {
      let pretend = Data(#"{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"synthetic-private-marker"}}"#.utf8)
      let claim = AIHookClaim.parse(pretend,provider:client)!
      precondition(claim.toolClass == .shell)
      let data = try JSONSerialization.data(withJSONObject:claim.json)
      precondition(!String(decoding:data,as:UTF8.self).contains("synthetic-private-marker"))
    }
    precondition(run([.deviceIdentifier,.deviceIdentifier,.newDestination],limit:4).allSatisfy{$0.capture==nil})
    print("PASS untrusted hook, private-field suppression and clean controls")
    print("Synthetic replay only. Live OS delivery and operational false-positive rates are untested.")
  }
}
