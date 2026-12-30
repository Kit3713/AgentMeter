import Foundation

/// A change in used space and the change in enrolled tool files can be
/// compared only across the same two complete inventories. A signed remainder
/// is useful for investigation. It cannot establish ownership or write volume.
enum StorageBalance {
  fileprivate struct Sample {
    let at:Int, used:Int?, tools:Int
    let sameScope:Bool?
    init?(_ object:ObjectMap) {
      guard let at = object["at"] as? Int, (1...253_402_300_799).contains(at),
            let tools = object["allocatedBytes"] as? Int, tools >= 0 else { return nil }
      self.at = at
      self.tools = tools
      let used = object["usedBytes"] as? Int
      self.used = used.flatMap { $0 >= 0 ? $0 : nil }
      sameScope = object["sameScope"] as? Bool
    }
  }

  struct Interval {
    let from:Int, until:Int, home:Int, tools:Int, gap:Int, verified:Bool

    fileprivate init?(_ first:Sample,_ last:Sample, verified:Bool) {
      guard first.at < last.at, let a = first.used, let b = last.used else { return nil }
      let home = b-a, tools = last.tools-first.tools
      let (gap,overflow) = home.subtractingReportingOverflow(tools)
      guard !overflow, gap != Int.min else { return nil }
      self.from = first.at
      self.until = last.at
      self.home = home
      self.tools = tools
      self.gap = gap
      self.verified = verified
    }

    var json:ObjectMap {
      ["from":from,"until":until,"homeUsedChangeBytes":home,"toolChangeBytes":tools,
       "gapBytes":gap,"scopeVerified":verified]
    }
  }

  static func history(_ points:[StorageFootprint.Point]) -> [ObjectMap] {
    // A missing field cannot erase an earlier known identity or prove
    // continuity. A confirmed change starts a new baseline for both fields.
    var knownVolume:UInt64?, knownCapacity:Int?
    var previousComplete = false
    return points.map { point in
      var record = point.json
      let volume = point.volume.flatMap { $0 > 0 ? $0 : nil }
      let capacity = point.capacity.flatMap { $0 > 0 ? $0 : nil }
      let complete = volume != nil && capacity != nil
      let changedVolume = knownVolume.flatMap { prior in volume.map { $0 != prior } }
      let changedCapacity = knownCapacity.flatMap { prior in capacity.map { $0 != prior } }
      if changedVolume == true || changedCapacity == true {
        record["sameScope"] = false
        knownVolume = volume
        knownCapacity = capacity
      } else {
        if previousComplete && complete { record["sameScope"] = true }
        knownVolume = volume ?? knownVolume
        knownCapacity = capacity ?? knownCapacity
      }
      previousComplete = complete
      return record
    }
  }

  // A cleanup earlier in the period can hide a large later increase.
  // Inspect every candidate pair in the bounded, complete-scan history.
  // Require a positive rise in used space as well as a positive difference.
  static func report(_ history:[ObjectMap], period:Range<Int>?, now:Int, partial:Bool) -> ObjectMap {
    let unavailable:ObjectMap = ["state":"unavailable"]
    guard history.count <= 367, now > 0 else { return unavailable }
    var samples = [Sample]()
    var prior = 0
    for item in history {
      guard let point = Sample(item), point.at > prior else { return unavailable }
      prior = point.at
      if let period, !period.contains(point.at) { continue }
      guard point.at <= now else { return unavailable }
      samples.append(point)
    }
    guard let start = samples.firstIndex(where:{ $0.used != nil }),
          let stop = samples.lastIndex(where:{ $0.used != nil }), start < stop,
          !samples[(start+1)...stop].contains(where:{ $0.sameScope == false }),
          let span = Interval(samples[start],samples[stop],
             verified:samples[(start+1)...stop].allSatisfy({ $0.sameScope == true })) else { return unavailable }
    var peak:Interval?
    for first in start..<stop {
      var verified = true
      for last in (first+1)...stop {
        verified = verified && samples[last].sameScope == true
        guard let candidate = Interval(samples[first],samples[last],verified:verified),
              candidate.home > 0, candidate.gap > 0 else { continue }
        if let best = peak, candidate.gap < best.gap ||
           (candidate.gap == best.gap && candidate.until-candidate.from >= best.until-best.from) { continue }
        peak = candidate
      }
    }
    var result = span.json
    result["state"] = "reported"
    result["samples"] = samples[start...stop].filter { $0.used != nil }.count
    result["stale"] = partial || stop != samples.count-1 || now-span.until >= 86_400
    if let peak { result["peak"] = peak.json }
    return result
  }
}

/// Relate one rise in occupied space to the archive on the same machine.
/// This is a time correlation only. No bytes are assigned to a drive,
/// subtracted from the rise or treated as files retained by a process.
struct StorageRiseActivity {
  static let counters = """
    from until firstSample lastSample samples hostWriteBytes aiWriteBytes directWriteBytes childWriteBytes
    measuredSeconds observerSeconds coveragePct observerCoveragePct partial missingProcessSamples legacySamples
    directOnly lostProcessEndpoints lostChildEndpoints endpointCoveragePartial
    """.replacingOccurrences(of:"\n",with:" ")

  // A point-in-time comparison covers (start, end]. The archive groups
  // samples by integer end timestamp and takes [from, until) instead.
  static func range(_ peak:ObjectMap,now:Int) -> Range<Int>? {
    guard let a = peak["from"] as? Int, let b = peak["until"] as? Int,
          (peak["gapBytes"] as? Int ?? 0) > 0,
          a > 0, b > a, b <= now, b < Int.max, b-a <= 90*86_400 else { return nil }
    return (a+1)..<(b+1)
  }

  private var totals:StorageTotals
  private var invalid = false
  var range:Range<Int> { totals.range }

  init?(_ footprint:ObjectMap,now:Int) {
    guard let balance = footprint["balance"] as? ObjectMap, balance["state"] as? String == "reported",
          let peak = balance["peak"] as? ObjectMap, let range = Self.range(peak,now:now) else { return nil }
    totals = StorageTotals(range)
  }

  mutating func observe(_ row:Load) {
    guard !invalid, totals.containsWholeSample(row) else { return }
    do { _ = try totals.append(row) }
    catch { invalid = true }
  }

  func render(_ footprint:ObjectMap) -> ObjectMap {
    guard !invalid, totals.first != nil, totals.host.count > 0 || totals.app.count > 0,
          var balance = footprint["balance"] as? ObjectMap, var peak = balance["peak"] as? ObjectMap,
          Self.range(peak,now:range.upperBound-1) == range else { return footprint }
    let fields = Set(Self.counters.split(separator:" ").map(String.init))
    var observed = totals.json.filter { fields.contains($0.key) }
    // The writer query uses the full scan span, including any gap. Its
    // explicit mode also omits the same straddling sample without prorating.
    observed["wholeSamples"] = true
    observed["comparison"] = totals.comparison
    observed["ioKind"] = StorageEvidence.kind
    observed["scope"] = "whole-machine"
    peak["observed"] = observed
    balance["peak"] = peak
    var result = footprint
    result["balance"] = balance
    return result
  }
}
