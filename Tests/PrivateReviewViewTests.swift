#if os(macOS) && !SWIFT_PACKAGE
import Foundation

/// Exercises only the presentation boundary. Never loads real keys, device
/// authentication, configuration notices or a Fleet connection.
@MainActor enum PrivateReviewViewTests {
  @MainActor private final class Fixture {
    var now = epoch()
    var uptime:TimeInterval = 10
    func advance(_ seconds:Int) { now += seconds; uptime += Double(seconds) }
    var operations = [String]()
    var focused = true
    var current = true
    var fresh = true
    var connected = true
    var deny = false
    var auth = 0
    var onVerify:(() -> Void)?
    var onEnroll:(() -> Void)?
    var inPrompt = false
    var onRequest:((String) -> Void)?
    let id = String(repeating:"a",count:32)
    let secondary = String(repeating:"c",count:32)
    var stopped = [String]()
    var grantFollow = false
    var supportsFollow = true
    var followPending = false
    var followLimit:Int?
    var openFields:ObjectMap = [:]
    var followFields:ObjectMap = [:]
    var polls:Int { operations.filter { $0 == "follow" }.count }
    var wrongPin = false
    var wrongReporter = false
    var changedPreview = false
    let key = Data(repeating:159,count:384)
    let peer = PrivateAlertModel.Peer(host:"fixture",identity:String(repeating:"b",count:32))
    func model(remote:Bool = false) -> PrivateAlertModel {
      let client = PrivateAlertClient(request:{ [self] request in
        operations.append(request.operation)
        onRequest?(request.operation)
        let base:ObjectMap = ["session":id,"fresh":fresh,"asOf":now,"expiresAt":now+1800,
                              "pending":true,"summary":"Synthetic","note":"Coverage fixture"]
        switch request.operation {
        case "start","start-network","status":
          precondition(request.host.isEmpty && request.identity.isEmpty && request.bytes.isEmpty)
          return base
        case "recipient":
          precondition(request.recipient == key && request.host == peer.host &&
                       request.identity == peer.identity && request.bytes.isEmpty)
          let publicKey = try GuardPublicKey(key)
          let preview = try publicKey.preview(controller:id,reporter:peer.identity)
          return ["key":publicKey.encoded,"pin":wrongPin ? String(repeating:"e",count:64):publicKey.pin,
                  "controller":id,"reporter":wrongReporter ? secondary:peer.identity,
                  "preview":changedPreview ? preview + " --apply":preview]
        case "fetch","fetch-follow":
          precondition(request.host == peer.host && request.identity == peer.identity &&
                       request.recipient == key && request.bytes.isEmpty && request.session.isEmpty)
          grantFollow = request.operation == "fetch-follow"
          if grantFollow && !supportsFollow { throw EngineFailure("older-fixture-private-error") }
          var reply = base
          reply["expiresAt"] = now + 90
          reply["sealed"] = Data(repeating:2,count:384).base64EncodedString()
          return reply
        case "follow":
          precondition(request.host == peer.host && request.identity == peer.identity &&
            request.recipient == key && request.bytes.isEmpty && request.session == secondary)
          let result:ObjectMap = ["pending":followPending,"fresh":true,"session":secondary,
                                  "asOf":now,"expiresAt":followLimit!,"note":"never-show-this"]
          return result.merging(followFields) { _,new in new }
        case "review","open":
          precondition(auth > 0 && request.session == id)
          if remote {
            precondition(request.operation == "open" && request.host == peer.host && request.identity == peer.identity)
            precondition(request.bytes == Data([3,4]) && request.recipient == key)
          } else {
            precondition(request.operation == "review" && request.host.isEmpty && request.bytes.isEmpty)
          }
          var review:ObjectMap = ["title":"Synthetic review","host":remote ? peer.host:"This computer","asOf":now,
                  "fresh":fresh,"expiresAt":now+300,"summary":"Private summary","note":"No actual evidence",
                  "rows":[["title":"Synthetic title","value":"Synthetic test","state":"review"]]]
          if grantFollow {
            followLimit = now+300
            review["followSession"] = secondary
            review["followUntil"] = followLimit
          }
          return review.merging(openFields) { _,new in new }
        case "stop":
          precondition([id,secondary].contains(request.session) && request.host.isEmpty && request.identity.isEmpty &&
                       request.bytes.isEmpty && request.recipient.isEmpty)
          stopped.append(request.session)
          return ["ok":true]
        default: preconditionFailure("Unexpected private operation")
        }
      },verify:{ [self] in
        auth += 1
        onVerify?()
        if deny { throw EngineFailure("never-show-raw-error") }
      },enroll:{ [self] persistent in
        precondition(!persistent)
        onEnroll?()
        return key
      },open:{ [self] sealed,modulus in
        auth += 1
        precondition(sealed == Data(repeating:2,count:384) && modulus == key)
        onVerify?()
        if deny { throw EngineFailure("never-show-raw-error") }
        return Data([3,4])
      },awaitingOwner:{ self.inPrompt })
      let instance = PrivateAlertModel(peer:remote ? peer:nil,client:client,current:{ self.current },
        reachable:{ self.connected },focused:{ _ in self.focused },
        clock:{ self.now },uptime:{ self.uptime })
      instance.presented = true
      return instance
    }
  }

  private static func wait(_ condition:() -> Bool) {
    let end = Date().addingTimeInterval(3)
    while !condition(),Date() < end { RunLoop.main.run(until:Date(timeIntervalSinceNow:0.01)) }
    precondition(condition())
  }

  private static func fetch(_ fixture:Fixture,follow:Bool = true) -> PrivateAlertModel {
    let panel = fixture.model(remote:true)
    panel.prepare(persistent:false)
    wait { !panel.busy }
    panel.fetch(followChanges:follow)
    wait { !panel.busy }
    precondition(panel.followUntil == nil && fixture.auth == 0 && fixture.polls == 0)
    return panel
  }

  private static func verifyFollow() {
    let demo = Fixture()
    let panel = fetch(demo)
    panel.reveal()
    wait { !panel.busy && demo.stopped.contains(demo.id) }
    precondition(demo.auth == 1 && panel.followUntil == demo.now+300 && panel.detail?.expiry == demo.now+45)
    demo.advance(29)
    panel.tick(at:demo.now)
    precondition(demo.polls == 0)
    demo.advance(1)
    panel.tick(at:demo.now)
    panel.tick(at:demo.now) // The previous request is still in flight.
    wait { !panel.busy }
    precondition(demo.polls == 1 && demo.auth == 1 && panel.detail?.expiry == demo.now+15)
    precondition(panel.followUntil == demo.now+270 && panel.warning.isEmpty)
    demo.advance(15)
    panel.tick(at:demo.now)
    precondition(panel.detail == nil && panel.followUntil != nil)
    demo.advance(15)
    demo.followPending = true
    panel.tick(at:demo.now)
    wait { !panel.busy && demo.stopped.contains(demo.secondary) }
    precondition(panel.newNotice && panel.detail == nil && panel.followUntil == nil)
    demo.advance(31)
    panel.tick(at:demo.now)
    panel.reveal()
    precondition(demo.polls == 2 && demo.auth == 1 && panel.warning.isEmpty)
    panel.fetch()
    wait { !panel.busy }
    precondition(!panel.newNotice && !panel.followRequested && panel.detail == nil)
    panel.reveal()
    wait { !panel.busy }
    precondition(demo.auth == 2 && panel.followUntil == nil && panel.detail != nil)
    panel.leave()

    let slow = Fixture()
    let delayed = fetch(slow)
    slow.advance(40)
    delayed.reveal()
    wait { !delayed.busy }
    precondition(delayed.followUntil == slow.now+260)
    slow.advance(30)
    delayed.tick(at:slow.now)
    wait { !delayed.busy }
    precondition(slow.polls == 1 && delayed.followUntil == slow.now+230)
    slow.advance(230)
    delayed.tick(at:slow.now)
    precondition(slow.polls == 1 && delayed.followUntil == nil)

    let early = Fixture()
    let first = fetch(early)
    first.reveal()
    wait { !first.busy }
    let originalExpiry = first.detail!.expiry
    early.followPending = true
    early.advance(30)
    first.tick(at:early.now)
    wait { !first.busy }
    precondition(first.pending && first.newNotice && first.followUntil == nil && first.detail?.expiry == originalExpiry)
    early.advance(15)
    first.tick(at:early.now)
    precondition(first.detail == nil && first.newNotice && early.auth == 1 && early.polls == 1)
    first.dismiss()
    precondition(!first.newNotice)

    let late = Fixture()
    let abandoned = fetch(late)
    late.onRequest = { [weak abandoned] op in if op == "open" { abandoned?.dismiss() } }
    abandoned.reveal()
    wait { late.stopped.contains(late.id) && late.stopped.contains(late.secondary) }
    precondition(abandoned.followUntil == nil && abandoned.detail == nil)

    let old = Fixture()
    old.supportsFollow = false
    let unsupported = fetch(old)
    precondition(unsupported.status == nil && !unsupported.warning.isEmpty &&
                 !unsupported.warning.contains("older-fixture") && !old.operations.contains("fetch"))
    let missing = Fixture()
    let incomplete = fetch(missing)
    missing.grantFollow = false
    incomplete.reveal()
    wait { !incomplete.busy }
    precondition(incomplete.followUntil == nil && !incomplete.warning.isEmpty && incomplete.detail != nil)
    incomplete.leave()

    let unexpected = Fixture()
    unexpected.openFields = ["followSession":unexpected.secondary,"followUntil":unexpected.now+300]
    let ordinary = fetch(unexpected,follow:false)
    ordinary.reveal()
    wait { !ordinary.busy && unexpected.stopped.contains(unexpected.secondary) }
    precondition(ordinary.followUntil == nil && ordinary.detail != nil)
    ordinary.leave()

    let denied = Fixture()
    let refused = fetch(denied)
    denied.deny = true
    refused.reveal()
    wait { !refused.busy && denied.stopped.contains(denied.id) }
    precondition(refused.followUntil == nil && !denied.operations.contains("open"))
    for reason in ["dismiss","switch","revoke","background","manual","stop","late","expired","uptime",
                   "mismatch","future","stale","extension","pending"] {
      let test = Fixture()
      let active = fetch(test)
      active.reveal()
      wait { !active.busy }
      precondition(active.followUntil != nil)
      test.advance(30)
      test.followPending = true
      switch reason {
      case "dismiss": active.dismiss()
      case "switch": test.current = false
      case "revoke": test.connected = false
      case "background": test.focused = false
      case "manual": active.fetch()
      case "stop": active.stopFollow()
      case "late": test.onRequest = { [weak active] op in if op == "follow" { active?.stopFollow() } }
      case "expired": test.advance(270)
      case "uptime": test.uptime += 270
      case "mismatch": test.followFields["session"] = test.id
      case "future": test.followFields["asOf"] = test.now+11
      case "stale": test.followFields["fresh"] = false
      case "extension": test.followFields["expiresAt"] = test.now+300
      case "pending": test.followFields["pending"] = "true"
      default: preconditionFailure()
      }
      active.tick(at:test.now)
      wait { !active.busy && test.stopped.contains(test.secondary) }
      precondition(active.followUntil == nil && !active.newNotice && test.auth == 1)
      precondition(!active.warning.contains("never-show-this"))
      active.leave()
    }
  }

  private static func verifyPromptFocus() {
    let host = Fixture()
    let viewer = host.model(remote:true)
    // AppKit resigns key while macOS owns the challenge. No accepted
    // recipient or open report can exist during that interval.
    host.onEnroll = { [weak viewer] in
      host.inPrompt = true
      host.focused = false
      viewer?.lostFocus()
      viewer?.tick(at:host.now)
      precondition(viewer?.busy == true && viewer?.recipient == nil)
      host.focused = true
      host.inPrompt = false
    }
    viewer.prepare(persistent:false)
    wait { !viewer.busy }
    precondition(viewer.recipient != nil && host.operations == ["recipient"])
    host.onEnroll = nil
    viewer.fetch()
    wait { !viewer.busy }
    host.onVerify = { [weak viewer] in
      host.inPrompt = true
      host.focused = false
      viewer?.lostFocus()
      viewer?.tick(at:host.now)
      precondition(viewer?.status?.sealed != nil && viewer?.detail == nil && !host.operations.contains("open"))
      host.focused = true
      host.inPrompt = false
    }
    viewer.reveal()
    wait { !viewer.busy && host.stopped.contains(host.id) }
    precondition(host.auth == 1 && viewer.detail != nil)
    precondition(host.operations == ["recipient","fetch","open","stop"])
    host.onVerify = nil
    viewer.lostFocus()
    precondition(viewer.detail == nil)

    for why in ["dismiss","leave","switch","denied","expired","no-focus","revoked","outside-prompt"] {
      let other = Fixture()
      let screen = fetch(other,follow:false)
      other.onVerify = { [weak screen] in
        other.inPrompt = why != "outside-prompt"
        other.focused = false
        screen?.lostFocus()
        switch why {
        case "dismiss": screen?.dismiss()
        case "leave": screen?.leave()
        case "switch": other.current = false
        case "denied": other.deny = true
        case "expired": other.advance(91)
        case "revoked": other.connected = false
        default: break
        }
        screen?.tick(at:other.now)
        other.focused = why != "no-focus"
        other.inPrompt = false
      }
      screen.reveal()
      wait { !screen.busy }
      precondition(screen.detail == nil && !other.operations.contains("open") && other.auth == 1)
      other.onVerify = nil
      screen.leave()
    }

    let local = Fixture()
    let panel = local.model()
    panel.start()
    wait { !panel.busy }
    local.onVerify = { [weak panel] in
      local.inPrompt = true
      local.focused = false
      panel?.lostFocus()
      panel?.tick(at:local.now)
      precondition(panel?.detail == nil && panel?.busy == true)
      local.focused = true
      local.inPrompt = false
    }
    panel.reveal()
    wait { !panel.busy }
    precondition(panel.detail != nil && local.auth == 1)
    local.onVerify = nil
    panel.lostFocus()
    precondition(panel.detail == nil)
    panel.leave()
  }

  static func run() {
    verifyPromptFocus()
    verifyFollow()
    let extra = Fixture()
    let check = extra.model()
    check.start(network:true)
    wait { !check.busy }
    precondition(extra.operations == ["start-network"] && extra.auth == 0)
    check.leave()

    let local = Fixture()
    let panel = local.model()
    panel.tick(at:local.now)
    panel.reveal()
    precondition(local.operations.isEmpty && local.auth == 0)
    local.focused = false
    panel.start()
    precondition(!panel.busy && local.operations.isEmpty)
    local.focused = true
    panel.start()
    wait { !panel.busy }
    precondition(panel.pending && panel.detail == nil)
    panel.tick(at:local.now+3)
    wait { !panel.busy }
    precondition(local.operations == ["start","status"] && local.auth == 0)
    local.deny = true
    panel.reveal()
    wait { !panel.busy }
    precondition(panel.detail == nil && !panel.warning.contains("never-show") && !local.operations.contains("review"))
    local.deny = false
    panel.reveal()
    wait { !panel.busy }
    precondition(local.auth == 2 && panel.detail?.rows.first?.review == true)
    precondition(panel.detail!.expiry <= epoch()+45)
    panel.tick(at:panel.detail!.expiry)
    wait { !panel.busy }
    precondition(panel.detail == nil && panel.pending)
    panel.reveal()
    wait { !panel.busy }
    precondition(local.auth == 3 && panel.detail != nil)
    local.focused = false
    panel.tick(at:epoch())
    precondition(panel.detail == nil)
    local.focused = true
    panel.reveal()
    wait { !panel.busy }
    precondition(local.auth == 4 && panel.detail != nil)
    panel.dismiss()
    precondition(!panel.presented && panel.status != nil && panel.detail == nil)
    panel.presented = true
    local.onVerify = { [weak panel] in panel?.conceal() }
    panel.reveal()
    wait { !panel.busy }
    precondition(panel.detail == nil && local.operations.filter { $0 == "review" }.count == 3)
    panel.tick(at:local.now+1800)
    wait { local.operations.contains("stop") }
    precondition(panel.status == nil && panel.detail == nil)

    let managed = Fixture()
    let secure = managed.model(remote:true)
    secure.fetch()
    precondition(managed.operations.isEmpty)
    secure.prepare(persistent:false)
    wait { !secure.busy }
    precondition(secure.recipient?.modulus == managed.key && managed.operations == ["recipient"])
    precondition(secure.recipient?.controller == managed.id &&
      secure.recipient?.reporter == managed.peer.identity && secure.recipient?.preview.contains("--apply") == false)
    for value in [managed.id,managed.peer.identity,secure.recipient!.pin] {
      let wrapped = PrivateAlertModel.PublicKey.verificationText(value)
      precondition(wrapped.filter { !$0.isWhitespace } == value)
      precondition(wrapped.split(whereSeparator:{ $0.isWhitespace }).allSatisfy { $0.count == 8 })
      precondition(wrapped.split(separator:"\n").allSatisfy { $0.count == 35 })
    }
    managed.connected = false
    secure.fetch()
    precondition(!secure.busy && managed.operations == ["recipient"])
    managed.connected = true
    secure.fetch()
    wait { !secure.busy }
    precondition(!secure.pending && secure.status?.sealed != nil && secure.detail == nil && managed.auth == 0)
    secure.reveal()
    wait { !secure.busy }
    precondition(managed.auth == 1 && secure.detail != nil && secure.status == nil)
    secure.reveal()
    precondition(managed.auth == 1)
    managed.connected = false
    secure.tick(at:epoch())
    precondition(secure.detail == nil)
    managed.connected = true
    managed.fresh = false
    secure.fetch()
    wait { !secure.busy }
    precondition(secure.status == nil && secure.detail == nil)
    managed.fresh = true
    secure.fetch()
    wait { !secure.busy }
    managed.onVerify = { [weak secure] in secure?.leave() }
    secure.reveal()
    wait { !secure.busy }
    precondition(managed.operations.filter { $0 == "open" }.count == 1)
    precondition(secure.status == nil && secure.recipient == nil && secure.detail == nil && !secure.presented)

    let delayed = Fixture()
    let late = delayed.model()
    delayed.onRequest = { [weak late] op in if op == "start" { late?.leave() } }
    late.start()
    wait { delayed.operations.contains("stop") }
    precondition(late.status == nil && late.detail == nil && !late.presented)
    let invalid = Fixture()
    invalid.wrongPin = true
    let mismatched = invalid.model(remote:true)
    mismatched.prepare(persistent:false)
    wait { !mismatched.busy }
    precondition(mismatched.recipient == nil && !mismatched.warning.isEmpty)
    invalid.wrongPin = false
    invalid.wrongReporter = true
    mismatched.prepare(persistent:false)
    wait { !mismatched.busy }
    precondition(mismatched.recipient == nil && !mismatched.warning.isEmpty)
    invalid.wrongReporter = false
    invalid.changedPreview = true
    mismatched.prepare(persistent:false)
    wait { !mismatched.busy }
    precondition(mismatched.recipient == nil && !mismatched.warning.isEmpty)
    print("PASS • private alerts, verified five-minute follow-up, short-lived display, dismissal and peer isolation")
  }
}
#endif
