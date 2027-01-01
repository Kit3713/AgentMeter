/// Service-side only. One instance per verified process-tree lifetime, operated
/// serially. Never construct a tree from a hook. The owner must retire the
/// instance on revocation, restart, loss of identity, or a host change.
struct ObserverReview {
  typealias Tree = AIBehavior.Tree
  typealias Signal = AIBehavior.Signal
  typealias Coverage = AIBehavior.Coverage

  /// A support record contains no host identifiers, user text, or actual
  /// query results. There is deliberately no disk or IPC serialization here.
  struct Record:Equatable {
    let signal:Signal
    let at:Int
  }
  struct Capture {
    let observations:[Record]
    let truncated:Bool
  }
  struct Result {
    let report:AIBehavior.Report
    let capture:Capture?
  }

  private let tree:Tree
  private let capacity:Int
  private var active = true
  private var engine = AIBehavior()
  private var history = [Record]()
  private var overflowAt:Int?
  private var lastSeen:Int?

  init?(verifiedTree:Tree,recordingLimit:Int = 0) {
    guard verifiedTree.pid > 0, verifiedTree.birth > 0, (0...64).contains(recordingLimit) else { return nil }
    tree = verifiedTree
    capacity = recordingLimit
  }

  mutating func revoke() {
    active = false
    clear()
  }
  private mutating func clear() {
    engine = AIBehavior()
    history.removeAll(keepingCapacity:false)
    overflowAt = nil
    lastSeen = nil
  }

  /// A gap invalidates correlation. Retain no history across lost intervals.
  /// Clock values are Unix seconds from the reporter, never the controller.
  mutating func advance(to now:Int,coverage:Coverage) {
    guard active,coverage == .complete,now > 0,now >= (lastSeen ?? 0) else { clear();return }
    history.removeAll { now - $0.at > AIBehavior.window }
    if let when = overflowAt, now-when > AIBehavior.window { overflowAt = nil }
    if let previous = lastSeen, now-previous > AIBehavior.window { clear() }
  }

  /// Only the trusted adapter calls this path after classifying a completed
  /// OS observation. An incomplete signal can still support a direct finding.
  mutating func observe(_ signal:Signal,from verifiedTree:Tree,at time:Int,
                        now:Int,coverage:Coverage) -> Result {
    guard active,verifiedTree == tree else {
      revoke()
      return Result(report:AIBehavior.Report(at:now,coverage:.unavailable),capture:nil)
    }
    let ordered = time >= (lastSeen ?? 0)
    let effective:Coverage = !ordered && coverage == .complete ? .partial : coverage
    advance(to:now,coverage:effective)
    let event = AIBehavior.Event(at:time,signal:signal,source:.os,tree:tree)
    let report = engine.ingest([event],at:now,coverage:effective)
    guard report.observed == 1 else {clear();return Result(report:report,capture:nil)}
    defer { if report.coverage != .complete { clear() } }
    lastSeen = time
    guard capacity > 0 else {return Result(report:report,capture:nil)}

    if history.count == capacity { overflowAt = history.removeFirst().at }
    history.append(Record(signal:signal,at:time))
    let trigger = report.findings.contains { $0.severity == .high || $0.severity == .critical }
    let snapshot = trigger ? Capture(observations:history,
      truncated:overflowAt != nil || report.truncated || report.coverage != .complete) : nil
    return Result(report:report,capture:snapshot)
  }
}
