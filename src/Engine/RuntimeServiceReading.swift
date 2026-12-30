import Foundation
import AgentMeterCore

/// One declared Linux service, including its helper processes and subgroups.
/// Its counters can overlap the process sample. Never add the two scopes.
/// Like Load, CPU is percent of one core and I/O is interval bytes.
struct RuntimeServiceReading:Codable,Sendable,Equatable {
  let id:String
  var cpu:Double? = nil
  var memory:Int? = nil
  var read:Int? = nil
  var written:Int? = nil

  static let ids:[String] = (0..<Int32(AM_LINUX_SERVICE_COUNT)).compactMap { index in
    am_linux_service_name(index).map { String(cString:$0) }
  }

  var valid:Bool {
    guard Self.ids.contains(id), cpu != nil || memory != nil || read != nil,
          (read == nil) == (written == nil) else { return false }
    if let cpu, !cpu.isFinite || !(0...10_000_000).contains(cpu) { return false }
    return [memory,read,written].compactMap { $0 }.allSatisfy { (0...1_000_000_000_000_000).contains($0) }
  }

  // Qt carries raw interval quantities using the same keys and units as
  // this type. No arbitrary service names or supplementary data are kept.
  static func desktop(_ raw:Any?,seconds:Double) -> [Self]? {
    guard let rows = raw as? [ObjectMap], rows.count <= ids.count else { return nil }
    var seen = Set<String>(), result = [Self]()
    for row in rows {
      guard let id = row["id"] as? String, seen.insert(id).inserted,
            row.keys.allSatisfy({ ["id","cpu","memory","read","written"].contains($0) }) else { return nil }
      let cpu = QuotaPolicy.number(row["cpu"])?.doubleValue
      let memory = QuotaPolicy.number(row["memory"]) as? Int
      let read = QuotaPolicy.number(row["read"]) as? Int
      let written = QuotaPolicy.number(row["written"]) as? Int
      guard (row["cpu"] == nil) == (cpu == nil), (row["memory"] == nil) == (memory == nil),
            (row["read"] == nil) == (read == nil), (row["written"] == nil) == (written == nil) else { return nil }
      var sample = Self(id:id,cpu:cpu,memory:memory,read:read,written:written)
      guard sample.valid else { return nil }
      if !am_process_seconds(seconds) {
        guard memory != nil else { continue }
        sample.cpu = nil
        sample.read = nil
        sample.written = nil
      }
      result.append(sample)
    }
    return result.isEmpty && !rows.isEmpty ? nil : result
  }
}
