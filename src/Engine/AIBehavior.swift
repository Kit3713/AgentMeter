/// One in-memory stream per monitored host. Adapters supply new categorical
/// events in observation order. No baseline or vendor list gates a rule.
struct AIBehavior {
  enum Source:String,Codable { case os, hook }
  enum Coverage:String,Codable { case complete, partial, unavailable }
  enum Severity:String,Codable,CaseIterable { case critical, high, medium, low }
  enum Confidence:String,Codable { case observed, correlated }
  enum Rule:String,Codable {
    case secretAccess, deviceQuery, deviceSurvey, systemIntegrity, monitorTamper
    case mcpChange, newDestination, sensitiveEgress
  }
  enum Signal:String,Codable,CaseIterable {
    case sshRead, browserRead, keychainRead, cloudRead, environmentRead
    case deviceIdentifier, securityHardware, securityProduct
    case startupChange, rootCertificateChange, proxyChange, hostsChange, agentPermissionChange
    case monitorTamper, mcpChange, newDestination

    fileprivate var direct:(Rule,Severity) {
      switch self {
      case .sshRead,.browserRead,.keychainRead,.cloudRead,.environmentRead:
        return (.secretAccess,.high)
      case .deviceIdentifier,.securityHardware,.securityProduct:
        return (.deviceQuery,.low)
      case .startupChange,.rootCertificateChange,.proxyChange,.hostsChange,.agentPermissionChange:
        return (.systemIntegrity,.high)
      case .monitorTamper: return (.monitorTamper,.critical)
      case .mcpChange: return (.mcpChange,.medium)
      case .newDestination: return (.newDestination,.low)
      }
    }
  }

  /// The adapter must verify ancestry to this root and its OS birth stamp.
  /// Tree identity and events are local and deliberately not Codable.
  struct Tree:Hashable {
    let pid:Int
    let birth:UInt64
  }
  struct Event {
    let at:Int
    let signal:Signal
    let source:Source
    let tree:Tree?
    let count:Int

    init(at:Int,signal:Signal,source:Source,tree:Tree? = nil,count:Int = 1) {
      self.at = at
      self.signal = signal
      self.source = source
      self.tree = tree
      self.count = count
    }
  }

  struct Finding:Codable,Equatable {
    let rule:Rule
    let severity:Severity
    let confidence:Confidence
    let signals:[Signal]
    let first:Int
    let last:Int
    let count:Int
  }

  /// Counts describe this batch. A correlation cites the observations behind
  /// it, possibly from earlier batches. Use observed for the unduplicated total.
  struct Report:Codable,Equatable {
    let at:Int
    var coverage:Coverage
    var observed = 0
    var context = 0
    var dropped = 0
    var truncated = false
    var findings = [Finding]()
  }

  static let window = 60
  static let treeLimit = 128
  private static let survey:[Signal] = [.deviceIdentifier,.securityHardware,.securityProduct]

  // Retain only the latest witness per distinct query and the last sensitive
  // read. Consuming a match prevents a polling loop from reissuing it.
  private struct Witness {
    let signal:Signal
    let at:Int
    let count:Int
  }
  private struct Trail {
    let birth:UInt64
    var queries = [Signal:Witness]()
    var read:Witness?

    mutating func expire(before cutoff:Int) {
      queries = queries.filter { $0.value.at >= cutoff }
      if let read, read.at < cutoff { self.read = nil }
    }
  }
  private var pending = [Int:Trail]()
  private var previous:Int?

  /// Aggregate outcomes by a fixed signal or signature. These keys only range
  /// over the closed vocabulary, so even a burst cannot grow the report.
  private struct Batch {
    var report:Report
    var results = [[Signal]:Finding]()

    mutating func add(_ a:Int,_ b:Int) -> Int {
      let (sum,overflow) = a.addingReportingOverflow(b)
      if overflow { report.truncated = true }
      return overflow ? Int.max : sum
    }

    mutating func emit(_ rule:Rule,_ severity:Severity,_ evidence:[Witness]) {
      let signals = evidence.map(\.signal)
      let prior = results[signals]
      var count = prior?.count ?? 0
      var first = prior?.first ?? Int.max, last = prior?.last ?? 0
      for item in evidence {
        count = add(count,item.count)
        first = min(first,item.at)
        last = max(last,item.at)
      }
      results[signals] = Finding(rule:rule,severity:severity,
        confidence:evidence.count == 1 ? .observed : .correlated,
        signals:signals,first:first,last:last,count:count)
    }
  }

  mutating func ingest(_ events:[Event],at now:Int,coverage:Coverage) -> Report {
    var batch = Batch(report:Report(at:now,coverage:now > 0 ? coverage : .unavailable))
    if let previous, now < previous || now - previous > Self.window {
      if batch.report.coverage == .complete { batch.report.coverage = .partial }
    }
    previous = now > 0 ? now : nil
    let cutoff = now > Self.window ? now - Self.window : 1
    if batch.report.coverage != .complete {
      pending.removeAll()
    } else {
      pending = pending.compactMapValues { old in
        var trail = old
        trail.expire(before:cutoff)
        return trail.read == nil && trail.queries.isEmpty ? nil : trail
      }
    }

    for event in events {
      let fresh = event.at >= cutoff && event.at <= now && event.count > 0
      if event.source == .hook {
        // Untrusted context can neither complete nor interrupt an OS sequence.
        if fresh {
          batch.report.context = batch.add(batch.report.context,event.count)
        } else {
          batch.report.dropped = batch.add(batch.report.dropped,max(1,event.count))
        }
        continue
      }
      guard fresh, batch.report.coverage != .unavailable,
            let tree = event.tree, tree.pid > 0, tree.birth != 0 else {
        batch.report.dropped = batch.add(batch.report.dropped,max(1,event.count))
        if batch.report.coverage == .complete { batch.report.coverage = .partial }
        pending.removeAll()
        continue
      }

      let (rule,severity) = event.signal.direct
      let item = Witness(signal:event.signal,at:event.at,count:event.count)
      batch.report.observed = batch.add(batch.report.observed,event.count)
      batch.emit(rule,severity,[item])

      if let trail = pending[tree.pid], trail.birth != tree.birth { pending[tree.pid] = nil }
      guard rule == .deviceQuery || rule == .secretAccess || rule == .newDestination else { continue }
      var trail = pending[tree.pid] ?? Trail(birth:tree.birth)
      switch rule {
      case .deviceQuery:
        trail.queries[event.signal] = item
        if trail.queries.count == Self.survey.count {
          batch.emit(.deviceSurvey,.high,Self.survey.compactMap { trail.queries[$0] })
          trail.queries.removeAll()
        }
      case .secretAccess:
        trail.read = item
      case .newDestination:
        // The sequence warrants review. No inference about transferred data.
        if let read = trail.read, read.at <= event.at {
          batch.emit(.sensitiveEgress,.critical,[read,item])
          trail.read = nil
        }
      default: break
      }
      if trail.read == nil && trail.queries.isEmpty {
        pending[tree.pid] = nil
      } else if pending[tree.pid] != nil || pending.count < Self.treeLimit {
        pending[tree.pid] = trail
      } else {
        // Even when retaining another trail is impossible, its direct result
        // and exact quantity were already recorded above.
        batch.report.truncated = true
        batch.report.coverage = .partial
      }
    }
    if batch.report.coverage != .complete { pending.removeAll() }
    // A saturated quantity degrades the report without breaking the stream.
    if batch.report.truncated && batch.report.coverage == .complete { batch.report.coverage = .partial }
    batch.report.findings = batch.results.values.sorted {
      if $0.severity != $1.severity {
        return Severity.allCases.firstIndex(of:$0.severity)! < Severity.allCases.firstIndex(of:$1.severity)!
      }
      if $0.rule != $1.rule { return $0.rule.rawValue < $1.rule.rawValue }
      return $0.signals.lexicographicallyPrecedes($1.signals) { $0.rawValue < $1.rawValue }
    }
    return batch.report
  }
}
