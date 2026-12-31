import Foundation

/// Optional, local-only support for byte deltas measured in just part of a
/// rollup. Ordinary complete windows consume no additional archive space.
struct StorageTiming:Codable {
  typealias Metric = KeyPath<Load,Int?>
  private typealias Duration = WritableKeyPath<Self,Double?>
  private var read, written, direct, children, other, monitor:Double?
  private var diskRead, diskWrite, runtimeRead, runtimeWritten:Double?
  private static let fields:[(Metric,Duration)] = [
    (\Load.read,\.read),(\Load.written,\.written),(\Load.direct,\.direct),
    (\Load.children,\.children),(\Load.other,\.other),(\Load.monitorWrites,\.monitor),
    (\Load.diskRead,\.diskRead),(\Load.diskWrite,\.diskWrite),
    (\Load.runtimeRead,\.runtimeRead),(\Load.runtimeWritten,\.runtimeWritten)
  ]

  fileprivate func seconds(_ metric:Metric) -> Double? {
    guard let field = Self.fields.first(where:{ $0.0 == metric }) else { return nil }
    return self[keyPath:field.1]
  }

  // Pairs of measured offsets from the opening of this window. Keep only
  // transitions between measured and unavailable polls, never identifiers.
  private var host, process, matched:[Double]?
  private static let maxOffsets = 32
  private typealias Runs = WritableKeyPath<Self,[Double]?>
  private static let channels:[(KeyPath<StorageEvidence,Double>,Runs)] = [
    (\StorageEvidence.host,\.host),(\StorageEvidence.observed,\.process),(\StorageEvidence.matched,\.matched)
  ]
  private func runs(_ path:Runs, duration:Double, total:Double) -> [Double]? {
    guard let values = self[keyPath:path], !values.isEmpty, values.count <= Self.maxOffsets,
          values.count.isMultiple(of:2) else { return nil }
    var end = 0.0, sum = 0.0
    for i in stride(from:0,to:values.count,by:2) {
      let a = values[i], b = values[i+1]
      guard a >= end, b > a, b <= total + 1e-9 else { return nil }
      sum += b-a
      end = b
    }
    return abs(sum-duration) < 1e-9 ? values : nil
  }

  private static func offsets(_ items:[Load], total:Load, field:KeyPath<StorageEvidence,Double>,
                              path:Runs) -> [Double]? {
    var start = 0.0
    var output = [Double]()
    for item in items {
      guard let storage = item.storage, (0.1...160).contains(item.seconds),
            item.t > 0, item.t <= total.t,
            abs(Double(total.t-item.t)-(total.seconds-start-item.seconds)) <= StorageSpan.tolerance else { return nil }
      let dt = storage[keyPath:field]
      defer { start += item.seconds }
      if dt == 0 { continue }
      let intervals:[Double]
      if dt == item.seconds { intervals = [0,dt] }
      else if let nested = item.ioTiming?.runs(path,duration:dt,total:item.seconds) { intervals = nested }
      else { return nil }
      for i in stride(from:0,to:intervals.count,by:2) {
        let a = start+intervals[i], b = start+intervals[i+1]
        if output.last == a { output[output.count-1] = b }
        else { output += [a,b] }
        if output.count > maxOffsets { return nil }
      }
    }
    return output
  }

  static func rollup(_ items:[Load],total:Load) -> Self? {
    guard items.count > 1 else { return items.first?.ioTiming }
    var result = Self()
    var needed = false
    for (key,field) in fields where total[keyPath:key] != nil {
      if total.storage != nil && (key == \Load.written || key == \Load.diskWrite) { continue }
      var seconds = 0.0
      for item in items where item[keyPath:key] != nil {
        guard let dt = item.storageSeconds(key) else { seconds = 0; break }
        seconds += dt
      }
      if seconds != total.seconds {
        result[keyPath:field] = seconds
        needed = true
      }
    }
    if let metadata = total.storage {
      for (field,path) in channels {
        let dt = metadata[keyPath:field]
        if dt > 0 && dt < total.seconds {
          result[keyPath:path] = offsets(items,total:total,field:field,path:path)
          needed = true
        }
      }
    }
    return needed ? result : nil
  }

  /// Archive bytes belong to their sample end. Coverage alone is clipped.
  /// When an older row lacks positions, report only the guaranteed overlap.
  static func visible(_ load:Load, _ field:KeyPath<StorageEvidence,Double>,
                      seconds:Double, in range:Range<Int>) -> Double {
    let cut = load.seconds-Double(load.t-range.lowerBound+1)
    guard cut > 0, seconds > 0 else { return seconds }
    guard seconds < load.seconds, let path = channels.first(where:{ $0.0 == field })?.1,
          let spans = load.ioTiming?.runs(path,duration:seconds,total:load.seconds) else {
      return max(0,seconds-cut)
    }
    var sum = 0.0
    for i in stride(from:0,to:spans.count,by:2) {
      sum += max(0,spans[i+1]-max(cut,spans[i]))
    }
    return min(seconds,sum)
  }
}

extension Load {
  func storageSeconds(_ metric:KeyPath<Load,Int?>) -> Double? {
    guard let n = self[keyPath:metric], n >= 0, (0.1...160).contains(seconds) else { return nil }
    let dt:Double
    if let storage, metric == \Load.written { dt = storage.observed }
    else if let storage, metric == \Load.diskWrite { dt = storage.host }
    else { dt = ioTiming?.seconds(metric) ?? seconds }
    return dt >= 0.1 && dt <= seconds ? dt : nil
  }

  func storageRate(_ metric:KeyPath<Load,Int?>) -> Double? {
    guard let dt = storageSeconds(metric), let value = self[keyPath:metric] else { return nil }
    return Double(value)/dt
  }

  func storageRateBytes(_ metric:KeyPath<Load,Int?>) -> Int? {
    guard let dt = storageSeconds(metric) else { return nil }
    return perSecond(self[keyPath:metric],dt)
  }
}
