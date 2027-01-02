import Foundation

/// The running desktop owns this watch. A sheet borrows an observation
/// only after local verification. Closing a sheet never tears down the
/// observer. There is no path here from the shared command router.
enum GuardBackground {
  /// Only an explicit local choice may create a publisher. The tick never
  /// takes the owner lock (stop() can be waiting for that tick to finish).
  private final class Share {
    private let lock = NSLock()
    private var publisher:GuardNotice.Publisher?
    private let context = EngineContext.active
    func start(_ id:String) throws -> ObjectMap {
      lock.lock()
      defer { lock.unlock() }
      guard publisher == nil else { throw GuardMonitor.unavailable }
      let next = try GuardNotice.publisher(controller:id)
      publisher = next
      return ["shared":true,"expiresAt":next.expires]
    }
    func tick(_ sample:GuardObservation) {
      lock.lock()
      defer { lock.unlock() }
      guard let active = publisher else { return }
      EngineContext.$active.withValue(context) {
        if !active.observe(sample) {
          active.stop()
          publisher = nil
        }
      }
    }
    var until:Int? {
      lock.lock()
      defer { lock.unlock() }
      return publisher?.expires
    }
    func stop() {
      lock.lock()
      defer { lock.unlock() }
      publisher?.stop()
      publisher = nil
    }
  }
  private struct Owner {
    let root: URL
    let storage: URL
    let options: GuardOptions
    let monitor: GuardMonitor
    let share: Share
    var current:Bool { root == home && storage == support }
  }
  private static let lock = NSLock()
  private static var owner:Owner?

  static func request(_ operation:String, controller:String = "") throws -> ObjectMap {
    lock.lock()
    defer { lock.unlock() }
    guard owner?.current != false,
          operation == "monitor-share" ? FleetID.valid(controller) : controller.isEmpty else {
      throw GuardMonitor.unavailable
    }
    switch operation {
    case "monitor-stop":
      owner?.monitor.stop()
      owner?.share.stop()
      owner = nil
      return ["stopped":true]
    case "monitor-controllers":
      guard owner != nil else { throw GuardMonitor.unavailable }
      return ["rows":try GuardNotice.controllers()]
    case "monitor-share":
      guard let owner else { throw GuardMonitor.unavailable }
      _ = try owner.monitor.sample()
      return try owner.share.start(controller)
    case "monitor-unshare":
      owner?.share.stop()
      return ["shared":false]
    case "monitor","monitor-network","monitor-access","monitor-both":
      var options = GuardOptions()
      if operation == "monitor-network" || operation == "monitor-both" { options.insert(.network) }
      if operation == "monitor-access" || operation == "monitor-both" { options.insert(.access) }
      if let owner {
        guard owner.options == options else { throw GuardMonitor.unavailable }
      } else {
        let share = Share()
        let monitor = try GuardMonitor(expires:Int.max,options:options,background:true) { sample in
          share.tick(sample)
          return true
        }
        owner = Owner(root:home,storage:support,options:options,monitor:monitor,share:share)
      }
    case "monitor-open","signal": break
    default: throw GuardMonitor.unavailable
    }
    guard let watch = owner?.monitor else { throw GuardMonitor.unavailable }
    let sample:GuardObservation
    do { sample = try watch.sample() }
    catch {
      watch.stop()
      owner?.share.stop()
      owner = nil
      throw GuardMonitor.unavailable
    }
    if operation == "monitor-open" {
      return sample.review(host:"This computer",expires:min(epoch(),sample.asOf)+45)
    }
    var status = signal(sample)
    status["sharedUntil"] = owner?.share.until
    return status
  }

  static func signal(_ sample:GuardObservation) -> ObjectMap {
    var reply:ObjectMap = ["fresh":true,"asOf":sample.asOf,
      "pending":sample.importantID != nil,"canReview":true,
      "partial":sample.lost != 0 || sample.active != sample.options.mask]
    if let id = sample.importantID { reply["token"] = id }
    return reply
  }
}
