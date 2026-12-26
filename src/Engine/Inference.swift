// Shared by the native dashboard, Qt and headless queries. The v1 C boundary
// uses fixed-width scalars, no allocated buffers, and -1 for missing data.
// Round non-negative measurements to nearest, ties up, without converting
// accumulated counts to floating point or overflowing tokens * 1000.
private func roundedRatio(_ value: Int64, _ scale: Int64, _ divisor: Int64) -> Int64 {
  guard value >= 0, divisor > 0 else { return -1 }
  let product = UInt64(value).multipliedFullWidth(by: UInt64(scale))
  let denominator = UInt64(divisor)
  guard product.high < denominator else { return -1 }
  let (q, r) = denominator.dividingFullWidth(product)
  guard q <= UInt64(Int64.max) else { return -1 }
  let increment = r >= denominator - r
  if increment && q == UInt64(Int64.max) { return -1 }
  return Int64(q) + (increment ? 1 : 0)
}

@_cdecl("am_engine_v1_timed_rate")
public func timedRate(_ tokens: Int64, _ milliseconds: Int64) -> Int64 {
  roundedRatio(tokens, 1000, milliseconds)
}

// LM Studio reports a rate per request. Its arithmetic mean is distinct
// from total tokens / total evaluation time. Input unit is milli-tokens/s.
@_cdecl("am_engine_v1_reported_rate")
public func reportedRate(_ milliTokensPerSecond: Int64, _ samples: Int64) -> Int64 {
  guard samples > 0, samples <= Int64.max / 1000 else { return -1 }
  return roundedRatio(milliTokensPerSecond, 1, samples * 1000)
}

@_cdecl("am_engine_v1_duration_ms")
public func durationMilliseconds(_ nanoseconds: Int64) -> Int64 {
  guard nanoseconds <= 86_400_000_000_000 else { return -1 }
  return roundedRatio(nanoseconds, 1, 1_000_000)
}

@_cdecl("am_engine_v1_milli_units")
public func milliUnits(_ value: Double) -> Int64 {
  guard value.isFinite, value >= 0, value <= 86_400 else { return -1 }
  return Int64((value * 1000).rounded())
}

// A legacy record without an explicit prefill count and with cache reads
// cannot establish whether the reported duration includes the cached tokens.
@_cdecl("am_engine_v1_prefill_tokens")
public func prefillTokens(_ explicit: Int64, _ fresh: Int64, _ cached: Int64) -> Int64 {
  guard fresh >= 0, cached >= 0 else { return -1 }
  if explicit == -1 { return cached == 0 ? fresh : -1 }
  return explicit >= 0 && explicit <= fresh ? explicit : -1
}

@_cdecl("am_engine_v1_version")
public func engineABIVersion() -> UInt32 { 1 }

/// A duration can be valid while its matching token count is unknown. Keep
/// those durations in latency statistics and out of both sides of throughput.
struct TimedTokens {
  let count: Int
  let milliseconds: Int
  var rate: Int { Int(timedRate(Int64(count), Int64(milliseconds))) }

  init?(prefill: Bool, counts: Counts) {
    guard let fields = counts.telemetry,
          let ms = fields[prefill ? "prefill-ms" : "eval-ms"], ms > 0 else { return nil }
    if prefill {
      if let explicit = fields["prefill-count"], explicit < 0 { return nil }
      count = Int(prefillTokens(Int64(fields["prefill-count"] ?? -1),
                                Int64(counts.fresh), Int64(counts.cached)))
    } else {
      count = fields["decode-count"] ?? counts.output
      guard count <= counts.output else { return nil }
    }
    guard count >= 0 else { return nil }
    milliseconds = ms
  }
}
