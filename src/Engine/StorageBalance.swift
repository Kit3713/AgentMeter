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
    var last:StorageFootprint.Point?
    return points.map { point in
      var record = point.json
      if let before = last {
        let sameVolume = before.volume.flatMap { a in point.volume.map { $0 == a } }
        let sameCapacity = before.capacity.flatMap { a in point.capacity.map { $0 == a } }
        if sameVolume == false || sameCapacity == false { record["sameScope"] = false }
        else if sameVolume == true && sameCapacity == true { record["sameScope"] = true }
      }
      last = point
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
