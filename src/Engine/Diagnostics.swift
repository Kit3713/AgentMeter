import Foundation

/// An observation is an assessment of a single scope, even when the rule didn't fire.
/// Absence of an observation is *not* evidence that an earlier incident recovered.
struct IncidentObservation {
  enum Rule: String, CaseIterable {
    case failures = "repeated-failures", blocks = "repeated-blocks"
    case agent = "quiet-agent", subprocess = "quiet-job"
    case tokens = "token-spike", cache = "cache-drop", cost = "cost-spike"
    case speed = "decode-slowdown", runtimeFailure = "runtime-failures", oom = "out-of-memory"
    case cpu = "high-cpu", cpuIncrease = "cpu-increase", runtimeCPU = "runtime-cpu"
    case memory = "memory-increase", pressure = "low-available-memory", swap = "swap-growth"
    case writes = "process-writes", children = "child-writes", coverage = "report-coverage"
  }

  let id: String, rule: Rule, host: String, scope: String, title: String
  let triggered: Bool, severity: String, confidence: String
  let observed: Double?, baseline: Double?, unit: String, samples: Int, baselineSamples: Int
  let cause: String, action: String, evidence: [String: Any]
  let window: IncidentPeriod?

  init(_ rule: Rule, host: String = "local", identity: String = "local", scope: String,
       key: String = "", title: String, triggered: Bool, severity: String = "review",
       confidence: String = "medium", observed: Double?, baseline: Double? = nil, unit: String,
       samples: Int, baselineSamples: Int = 0, cause: String, action: String, evidence: [String: Any] = [:],
       window: IncidentPeriod? = nil) {
    // Stable across relaunches and alias changes. This local grouping key is never
    // an authorization token. Do not store hostnames, session IDs or models in state.
    let bytes = [identity, rule.rawValue, key].map { "\($0.utf8.count):\($0)" }.joined().utf8
    let hash = UInt64(truncatingIfNeeded: LogReader.fingerprint(bytes))
    let hex = String(hash, radix: 16)
    id = String(repeating: "0", count: 16 - hex.count) + hex
    self.rule = rule
    self.host = host
    self.scope = scope
    self.title = title
    self.triggered = triggered
    self.severity = severity
    self.confidence = confidence
    self.observed = observed
    self.baseline = baseline
    self.unit = unit
    self.samples = samples
    self.baselineSamples = baselineSamples
    self.cause = cause
    self.action = action
    self.evidence = evidence
    self.window = window
  }

  func json(in selection: IncidentPeriod, state: String, details: Bool) -> [String: Any] {
    let period = window ?? selection
    var row: [String: Any] = [
      "id": id, "rule": rule.rawValue, "state": state, "title": title, "host": host, "scope": scope,
      "severity": severity, "confidence": confidence, "unit": unit, "samples": samples,
      "baselineSamples": baselineSamples, "observed": observed as Any? ?? NSNull(),
      "baseline": baseline as Any? ?? NSNull(), "action": action,
      "from": period.from, "until": period.until, "baselineFrom": period.baselineFrom,
    ]
    if details {
      row["cause"] = cause
      row["evidence"] = evidence
    }
    return row
  }
}

struct IncidentPeriod {
  static let seconds = 900
  static let windows = 96
  let at: Int
  var from: Int { until - Self.seconds }
  var until: Int { at + 1 }
  var baselineFrom: Int { from - Self.seconds * Self.windows }

  /// Row zero covers (at - 900, at]. No date math depends on local time or DST.
  func index(_ t: Int) -> Int? {
    guard t >= baselineFrom, t <= at else { return nil }
    return (at - t) / Self.seconds
  }
}

struct IncidentScan {
  let period: IncidentPeriod
  var checks = [IncidentObservation]()
  var coverage = [String: Any]()
  var gaps = Set<String>()
  var overhead = [String: Any]()

  mutating func add(_ check: IncidentObservation) {
    checks.append(check)
  }
}

/// Median and median absolute deviation avoid letting a single busy interval
/// define the next threshold. The absolute floors also apply when MAD is zero.
struct IncidentBaseline {
  let median: Double, deviation: Double, count: Int
  init?(_ values: [Double], minimum: Int) {
    guard values.count >= minimum, let center = Self.median(values),
          let deviation = Self.median(values.map { abs($0 - center) }) else { return nil }
    self.median = center
    self.deviation = deviation
    count = values.count
  }
  static func median(_ values: [Double]) -> Double? {
    guard !values.isEmpty, values.allSatisfy(\.isFinite) else { return nil }
    let ordered = values.sorted()
    let half = ordered.count / 2
    return ordered.count % 2 == 1 ? ordered[half] : ordered[half - 1] / 2 + ordered[half] / 2
  }
  func rose(_ value: Double, by delta: Double, factor: Double = 1) -> Bool {
    value >= median * factor && value - median >= max(delta, 4 * deviation)
  }
}
