#if os(macOS) && !SWIFT_PACKAGE
import Foundation

/// The desktop can remember a warning while the reporter is away. Only
/// explicit review uses a key. All clients, clocks and user checks are fakes.
@MainActor enum SecurityAlertsMacTests {
  private static let first = String(repeating:"a",count:32)
  private static let second = String(repeating:"b",count:32)
  private static let now = 1_850_000_000

  private static func notice(_ token:String?,ago:Int = 0,until:Int? = nil,details:Bool = true) -> ObjectMap {
    var value:ObjectMap = ["fresh":true,"pending":token != nil,"asOf":now-ago,
                           "partial":false,"canReview":details]
    value["token"] = token
    value["expiresAt"] = until
    return value
  }
  private static func signal(_ token:String?,ago:Int = 0) -> SecuritySignal {
    SecuritySignal(notice(token,ago:ago),local:true,at:now)!
  }
  private static func checkSignals() {
    let clock = now
    precondition(SecuritySignal(notice(nil,ago:21),local:true,at:clock) == nil)
    precondition(SecuritySignal(notice(first,ago:-11),local:true,at:clock) == nil)
    precondition(SecuritySignal(notice(first),local:false,at:clock) == nil)
    precondition(SecuritySignal(notice(first,until:clock),local:false,at:clock) == nil)
    precondition(SecuritySignal(notice(first,until:clock+60,details:false),local:false,at:clock)?.canReview == false)
    precondition(SecuritySignal(notice(first,until:clock+60),local:true,at:clock) == nil)
    precondition(SecuritySignal(notice("invalid"),local:true,at:clock) == nil)
    var mismatch = notice(first)
    mismatch["pending"] = false
    precondition(SecuritySignal(mismatch,local:true,at:clock) == nil)
    var current = SecurityIndicator()
    precondition(!current.update(signal(nil,ago:12),at:clock))
    precondition(current.update(signal(first,ago:6),at:clock))
    precondition(!current.update(signal(first,ago:4),at:clock))
    precondition(!current.update(signal(second,ago:8),at:clock) && current.pending == first)
    precondition(!current.update(nil,at:clock) && current.past && current.interrupted)
    precondition(!current.update(signal(first),at:clock) && !current.interrupted && !current.past)
    precondition(current.update(signal(second),at:clock))
    current.reviewed(first)
    precondition(current.pending == second)
    precondition(!current.update(signal(nil),at:clock) && current.past)
    current.reviewed(second)
    precondition(current.pending == nil && !current.past && !current.update(signal(second),at:clock))
    let observer = SecurityAlerts()
    let server = SecurityDestination(host:"fixture",identity:first)
    precondition(server.valid && !server.local)
    precondition(server.matches(.init(host:"fixture",installation:first,key:"once")))
    precondition(!server.matches(.init(host:"fixture",installation:second,key:"once")))
    precondition(!server.matches(nil) && SecurityDestination.local.matches(nil))
    observer.jump(server)
    precondition(!observer.takeJump(.local) && observer.takeJump(server) && !observer.takeJump(server))
    observer.check(force:true)
    precondition(observer.indicators.isEmpty)
  }
  private static func wait(_ condition:() -> Bool) {
    let end = Date().addingTimeInterval(3)
    while !condition() && Date() < end { RunLoop.main.run(until:Date(timeIntervalSinceNow:0.01)) }
    precondition(condition())
  }
  private static func checkReview(remote:Bool,paired:Bool = true,wrongHost:Bool = false,lost:Bool = false) {
    var approvals = 0
    var operations = [String]()
    var reviewed = [String]()
    let key = Data(repeating:159,count:384)
    var connected = true
    let client = PrivateAlertClient(request:{ r in
      operations.append(r.operation)
      if r.operation == "stop" { return ["ok":true] }
      if r.operation == "fetch" {
        precondition(remote && r.recipient == key && r.identity == first && r.host == "fixture")
        return ["session":second,"asOf":now,"fresh":true,"pending":false,"expiresAt":now+90,
                "sealed":Data(repeating:2,count:384).base64EncodedString()]
      }
      precondition(r.operation == (remote ? "open":"monitor-open") && approvals == 1)
      if remote { precondition(r.session == second && r.bytes == Data([1,2]) && r.identity == first) }
      return ["host":wrongHost ? "different" : remote ? "fixture":"This computer",
              "fresh":true,"title":"Test","asOf":now,"expiresAt":now+90,
              "rows":[ObjectMap](),"note":"Synthetic","summary":"Fixture"]
    },verify:{ precondition(!remote); approvals += 1 },
    enroll:{ _ in preconditionFailure("Review cannot enroll a new key") },
    open:{ _,recipient in
      precondition(remote && recipient == key)
      approvals += 1
      if lost { connected = false }
      return Data([1,2])
    },existing:{ paired ? key:nil })
    let model = PrivateAlertModel(peer:remote ? .init(host:"fixture",identity:first):nil,client:client,
      current:{ true },reachable:{ connected },focused:{ _ in true },clock:{ now })
    model.pendingToken = { first }
    model.afterReview = { if let id = $0 { reviewed.append(id) } }
    model.tick(at:now)
    precondition(approvals == 0 && operations.isEmpty)
    model.showReview(background:!remote)
    var started = false
    Task { await model.startWhenVisible(); started = true }
    wait { started && !model.busy }
    if !paired {
      precondition(operations.isEmpty && approvals == 0 && model.detail == nil && !model.warning.isEmpty)
    } else if wrongHost || lost {
      precondition(approvals == 1 && reviewed.isEmpty && model.detail == nil)
      if lost { precondition(!operations.contains("open")) }
    } else {
      precondition(approvals == 1 && reviewed == [first] && model.detail?.expiry == now+45)
      precondition(operations.filter { $0 != "stop" } == (remote ? ["fetch","open"] : ["monitor-open"]))
      model.lostFocus()
      precondition(model.detail == nil)
    }
    model.dismiss()
  }
  static func run() {
    checkSignals()
    checkReview(remote:false)
    checkReview(remote:true)
    checkReview(remote:true,paired:false)
    checkReview(remote:true,wrongHost:true)
    checkReview(remote:true,lost:true)
  }
}
#endif
