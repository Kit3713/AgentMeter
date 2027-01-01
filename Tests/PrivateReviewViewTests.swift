#if os(macOS) && !SWIFT_PACKAGE
import Foundation

/// Exercises only the presentation boundary. Never loads real keys, device
/// authentication, configuration notices or a Fleet connection.
@MainActor enum PrivateReviewViewTests {
  @MainActor private final class Fixture {
    let now = epoch()
    var operations = [String]()
    var focused = true
    var current = true
    var fresh = true
    var connected = true
    var deny = false
    var auth = 0
    var onVerify:(() -> Void)?
    var onRequest:((String) -> Void)?
    let id = String(repeating:"a",count:32)
    var wrongPin = false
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
          precondition(request.recipient == key && request.host.isEmpty && request.bytes.isEmpty)
          let publicKey = try GuardPublicKey(key)
          return ["key":publicKey.encoded,"pin":wrongPin ? String(repeating:"e",count:64):publicKey.pin]
        case "fetch":
          precondition(request.host == peer.host && request.identity == peer.identity &&
                       request.recipient == key && request.bytes.isEmpty)
          var reply = base
          reply["sealed"] = Data(repeating:2,count:384).base64EncodedString()
          return reply
        case "review","open":
          precondition(auth > 0 && request.session == id)
          if remote {
            precondition(request.operation == "open" && request.host == peer.host && request.identity == peer.identity)
            precondition(request.bytes == Data([3,4]) && request.recipient == key)
          } else {
            precondition(request.operation == "review" && request.host.isEmpty && request.bytes.isEmpty)
          }
          return ["title":"Synthetic review","host":remote ? peer.host:"This computer","asOf":now,
                  "fresh":fresh,"expiresAt":now+300,"summary":"Private summary","note":"No actual evidence",
                  "rows":[["title":"Synthetic title","value":"Synthetic test","state":"review"]]]
        case "stop":
          precondition(request.session == id && request.bytes.isEmpty && request.recipient.isEmpty)
          return ["ok":true]
        default: preconditionFailure("Unexpected private operation")
        }
      },verify:{ [self] in
        auth += 1
        onVerify?()
        if deny { throw EngineFailure("never-show-raw-error") }
      },enroll:{ [self] persistent in
        precondition(!persistent)
        return key
      },open:{ [self] sealed,modulus in
        auth += 1
        precondition(sealed == Data(repeating:2,count:384) && modulus == key)
        onVerify?()
        if deny { throw EngineFailure("never-show-raw-error") }
        return Data([3,4])
      })
      let instance = PrivateAlertModel(peer:remote ? peer:nil,client:client,current:{ self.current },
        reachable:{ self.connected },focused:{ _ in self.focused })
      instance.presented = true
      return instance
    }
  }

  private static func wait(_ condition:() -> Bool) {
    let end = Date().addingTimeInterval(3)
    while !condition(),Date() < end { RunLoop.main.run(until:Date(timeIntervalSinceNow:0.01)) }
    precondition(condition())
  }

  static func run() {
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
    managed.connected = false
    secure.fetch()
    precondition(!secure.busy && managed.operations == ["recipient"])
    managed.connected = true
    secure.fetch()
    wait { !secure.busy }
    precondition(secure.pending && secure.detail == nil && managed.auth == 0)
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
    print("PASS • private alerts, fresh identity check, short-lived display, dismissal and peer isolation")
  }
}
#endif
