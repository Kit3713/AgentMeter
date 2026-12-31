import Foundation

/// Only the local machine archive retains intra-window power observations.
/// A short numeric string keeps ordinary fleet and storage queries from
/// allocating a second set of poll objects for every minute they scan.
struct PowerSlices:Codable {
  fileprivate static let limit = 2_016
  private static let count = 120
  private static let kinds:[(PowerSample.Source,PowerSample.SystemSensor?)] = [
    (.battery,nil),(.calibrated,nil),(.device,nil),(.modeled,nil),(.mixed,nil),
    (.device,.appleSMC),(.device,.linuxACPI),(.device,.windowsPMI)
  ]
  fileprivate let body:String
  fileprivate var archiving = false

  /// A gap has just a duration. Every other row has a closed source code,
  /// flags and numbers. A missing term is -1 and a measured zero is 0.
  private static func numbers(_ item:Load) -> [Double] {
    guard let p = item.power, p.valid,
          let kind = kinds.firstIndex(where:{ $0.0 == p.source && $0.1 == p.systemSensor }) else {
      return [item.seconds]
    }
    let flags = (p.partial ? 1:0) | (p.gpuActive ? 2:0) | (p.gpuLinked ? 4:0) | (p.serviceIncluded ? 8:0)
    return [item.seconds,Double(kind),Double(flags),p.systemW,p.coverage,p.attributed,p.sensorFraction ?? -1,
            p.localW ?? -1,p.clientW ?? -1,p.localChildW ?? -1,p.clientChildW ?? -1,p.taskCPUW ?? -1]
  }

  private static func decode(_ a:[Double],like load:Load) -> Load? {
    guard a.count == 1 || a.count == 12, (0.1...160).contains(a[0]) else { return nil }
    var result = load
    result.seconds = a[0]
    result.powerSlices = nil
    result.power = nil
    if a.count == 1 { return result }
    guard let kind = Int(exactly:a[1]), kinds.indices.contains(kind),
          let flags = Int(exactly:a[2]), (0...15).contains(flags) else { return nil }
    func value(_ i:Int) -> Double? { a[i] == -1 ? nil:a[i] }
    var p = PowerSample(systemW:a[3],source:kinds[kind].0,localW:value(7),clientW:value(8),
                        localChildW:value(9),clientChildW:value(10))
    p.systemSensor = kinds[kind].1
    p.partial = flags & 1 != 0
    p.gpuActive = flags & 2 != 0
    p.gpuLinked = flags & 4 != 0
    if flags & 8 != 0 { p.mixedService = true }
    p.coverage = a[4]
    p.attributionCoverage = a[5]
    p.sensorFraction = value(6)
    p.taskCPUW = value(11)
    guard p.valid else { return nil }
    result.power = p
    return result
  }

  /// A group can smooth rates, but must not invent evidence for a poll
  /// without a corresponding counter, source, or allocation.
  private static func sameEvidence(_ a:PowerSample?,_ b:PowerSample?) -> Bool {
    guard let a, let b else { return a == nil && b == nil }
    return a.source == b.source && a.systemSensor == b.systemSensor &&
      a.averagingMilliseconds == b.averagingMilliseconds && a.sensorFraction == b.sensorFraction &&
      a.coverage == b.coverage && a.attributed == b.attributed && a.partial == b.partial &&
      a.gpuActive == b.gpuActive && a.gpuLinked == b.gpuLinked &&
      a.serviceIncluded == b.serviceIncluded && a.serviceOnly == b.serviceOnly &&
      (a.localW == nil) == (b.localW == nil) && (a.localChildW == nil) == (b.localChildW == nil) &&
      (a.taskCPUW == nil) == (b.taskCPUW == nil)
  }

  private static func compact(_ input:[Load]) -> [Load] {
    var output = [Load](), i = 0
    while i < input.count {
      var a = input[i]
      i += 1
      if i < input.count {
        let b = input[i]
        if sameEvidence(a.power,b.power) {
          let combined = PowerSample.rollup([a,b])
          if combined != nil || a.power == nil {
            a.power = combined
            a.seconds += b.seconds
            i += 1
          }
        }
      }
      output.append(a)
    }
    return output
  }

  static func make(_ items:[Load],total:Load) -> Self? {
    guard items.count > 1 else { return items.first?.powerSlices }
    guard total.power != nil, items.count <= count, (0.1...160).contains(total.seconds),
          (1...4_102_444_800).contains(total.t) else { return nil }
    // A constant series already clips exactly without another byte.
    if items.allSatisfy({ $0.powerSlices == nil && $0.power == items[0].power }) { return nil }
    var polls = [Load](), elapsed = 0.0, previous = 0
    for item in items {
      // The poll clock is monotonic. Integer timestamps may differ by a
      // rounding tick. Do not relocate a real gap or a reversed interval.
      guard item.t > previous, item.t <= total.t, (0.1...160).contains(item.seconds) else { return nil }
      previous = item.t
      elapsed += item.seconds
      guard abs(Double(total.t-item.t)-(total.seconds-elapsed)) <= StorageSpan.tolerance else { return nil }
      if let slices = item.powerSlices, let nested = slices.unpack(item) {
        polls += nested
      } else { polls.append(item) }
      guard polls.count <= count else { return nil }
    }
    while polls.count > 1 {
      let rows = [[1.0,Double(total.t)]] + polls.map(numbers)
      guard let bytes = try? JSONEncoder().encode(rows) else { return nil }
      if bytes.count <= limit { return Self(body:String(decoding:bytes,as:UTF8.self)) }
      let next = compact(polls)
      guard next.count < polls.count else { return nil }
      polls = next
    }
    return nil
  }

  /// Seconds and every integrated term must reproduce the original
  /// parent. Allow only floating-point summation differences.
  private func unpack(_ load:Load) -> [Load]? {
    guard let total = load.power, total.valid, body.utf8.count <= Self.limit,
          let rows = try? JSONDecoder().decode([[Double]].self,from:Data(body.utf8)),
          (3...Self.count+1).contains(rows.count), rows[0] == [1,Double(load.t)] else { return nil }
    var items = [Load]()
    for row in rows.dropFirst() {
      guard let item = Self.decode(row,like:load) else { return nil }
      items.append(item)
    }
    guard abs(items.reduce(0.0) { $0 + $1.seconds } - load.seconds) < 1e-9,
          let sum = PowerSample.rollup(items), sum.source == total.source, sum.systemSensor == total.systemSensor,
          sum.serviceIncluded == total.serviceIncluded, sum.gpuLinked == total.gpuLinked,
          sum.gpuActive == total.gpuActive, sum.partial == total.partial else { return nil }
    func terms(_ x:PowerSample) -> [Double?] {
      [x.systemW,x.coverage,x.attributed,x.sensorFraction,x.localW,x.clientW,x.localChildW,x.clientChildW,x.taskCPUW]
    }
    for (a,b) in zip(terms(sum),terms(total)) {
      if let a, let b {
        guard abs(a-b) <= 1e-12 * max(1,abs(b)) else { return nil }
      } else if a != b { return nil }
    }
    return items
  }

  struct Edge {
    var power:PowerSample?
    var first:Int?, last:Int?, local:Int?
  }

  /// Nil preserves legacy behavior when no valid detail is available.
  /// A non-nil edge without power is a verified gap and contributes nothing.
  func edge(_ load:Load,from lower:Int,until upper:Int) -> Edge? {
    guard (1...4_102_444_800).contains(load.t), (0.1...160).contains(load.seconds),
          (0...load.t).contains(lower), upper > lower else { return nil }
    let stop = load.t+1
    let lo = max(0,load.seconds - Double(stop-lower))
    let hi = load.seconds - Double(max(0,stop-upper))
    guard hi > lo, lo > 0 || hi < load.seconds, let items = unpack(load) else { return nil }
    // All clipping uses short relative durations. Only the final observed
    // timestamps are rounded back to the archive's whole-second clock.
    func distance(_ point:Double) -> Double {
      let d = max(0,load.seconds-point)
      return abs(d-d.rounded()) < 1e-9 ? d.rounded():d
    }
    var cursor = 0.0, pieces = [Load](), edge = Edge()
    for var item in items {
      let a = max(lo,cursor)
      cursor += item.seconds
      let b = min(hi,cursor)
      guard b-a > 1e-9 else { continue }
      item.seconds = b-a
      pieces.append(item)
      if let p = item.power {
        edge.first = edge.first ?? (stop-Int(distance(a).rounded(.up)))
        edge.last = load.t-Int(distance(b).rounded(.down))
        if p.attributed > 0 { edge.local = edge.last }
      }
    }
    edge.power = PowerSample.rollup(pieces)
    return edge
  }
}

extension Load {
  var archiveRow:Load {
    var copy = self
    copy.powerSlices?.archiving = true
    return copy
  }
}

// The ordinary synthesized Load encoder omits the local supplement even
// when a previously archived reading is reused for a report.
extension KeyedEncodingContainer {
  mutating func encodeIfPresent(_ value:PowerSlices?,forKey key:Key) throws {
    if let value, value.archiving { try encode(value.body,forKey:key) }
  }
}
extension KeyedDecodingContainer {
  func decodeIfPresent(_ type:PowerSlices.Type,forKey key:Key) throws -> PowerSlices? {
    guard contains(key), let text = try? decode(String.self,forKey:key),
          text.utf8.count <= PowerSlices.limit else { return nil }
    return PowerSlices(body:text)
  }
}
