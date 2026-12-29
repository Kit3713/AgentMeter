import Foundation

/// Parse only kernel counters and membership. These types are transient and
/// intentionally lack Codable. Only Reading can produce a public document.
enum StorageLinuxAccounting {
  enum Failure: Error { case denied, absent, unavailable, mixed, changed, unsupported }
  struct Disk {
    var sequence:UInt64
    var written:Int
  }
  struct Group {
    let inode:UInt64
    let threads:Set<Int>
    let writes:[String:Int]
    var peak:Int? = nil
  }

  static func path(_ raw:String) throws -> String {
    let lines = raw.split(separator:"\n")
    guard lines.count == 1, lines[0].hasPrefix("0::/") else { throw Failure.unsupported }
    let path = String(lines[0].dropFirst(3))
    let parts = path.dropFirst().split(separator:"/",omittingEmptySubsequences:false)
    guard raw.hasSuffix("\n"), !raw.hasPrefix("\n"), raw.utf8.count == path.utf8.count+4,
          !path.hasSuffix(" (deleted)"), path.utf8.count <= 3000,
          path.utf8.allSatisfy({ (32...126).contains($0) }),
          (1...64).contains(parts.count),
          parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 }) else {
      throw Failure.unsupported
    }
    return path
  }

  static func members(_ raw:String) throws -> Set<Int> {
    var result = Set<Int>()
    for field in raw.split(separator:"\n") {
      // Duplicate IDs indicate a process moving or being recycled while read.
      guard let id = Int32(field), id > 0, String(id) == field, result.count < 4096,
            result.insert(Int(id)).inserted else { throw Failure.mixed }
    }
    guard !result.isEmpty else { throw Failure.mixed }
    return result
  }

  static func leaf(_ stat:String) throws {
    var required = Set(["nr_descendants","nr_dying_descendants"])
    for line in stat.split(separator:"\n") {
      let pair = line.split(whereSeparator:\.isWhitespace)
      guard let key = pair.first, key == "nr_descendants" || key == "nr_dying_descendants" else { continue }
      guard pair.count == 2, pair[1] == "0", required.remove(String(key)) != nil else { throw Failure.mixed }
    }
    guard required.isEmpty else { throw Failure.unavailable }
  }

  static func device(_ raw:Substring) throws -> String {
    let parts = raw.split(separator:":",omittingEmptySubsequences:false)
    guard parts.count == 2, let major = UInt32(parts[0]), major > 0, let minor = UInt32(parts[1]),
          "\(major):\(minor)" == raw else { throw Failure.unavailable }
    return String(raw)
  }

  // Additional device classes can be supported once their layering is known.
  // Exact whole-device forms exclude partitions, alternate paths, device
  // mapper, software RAID, loop, optical and other synthetic block layers.
  static func wholeName(_ name:String) -> Bool {
    name.utf8.count <= 32 && name.range(of:#"\A(nvme[0-9]+n[0-9]+|[sh]d[a-z]+|mmcblk[0-9]+)\z"#,
                                       options:.regularExpression) != nil
  }

  static func visible(_ field:String) throws -> Bool {
    switch field {
    case "0\n": return true
    case "1\n": return false
    default: throw Failure.unavailable
    }
  }

  static func writes(_ raw:String) throws -> [String:Int] {
    var result = [String:Int]()
    for line in raw.split(separator:"\n") {
      let fields = line.split(whereSeparator:\.isWhitespace)
      guard let first = fields.first else { continue }
      let id = try device(first)
      let values = fields.dropFirst().filter { $0.hasPrefix("wbytes=") }
      guard result.count < 512, result[id] == nil, values.count == 1,
            let value = Int(values[0].dropFirst(7)), value >= 0, "wbytes=\(value)" == values[0] else {
        throw Failure.unavailable
      }
      result[id] = value
    }
    // io.stat can be empty until first I/O. Empty is not measured zero.
    guard !result.isEmpty else { throw Failure.unavailable }
    return result
  }

  static func checked(_ before:Group, _ after:Group) throws {
    guard before.inode != 0, before.inode == after.inode, before.threads == after.threads,
          before.peak == after.peak, before.peak.map({ $0 >= before.threads.count }) ?? true,
          before.writes.keys == after.writes.keys,
          before.writes.allSatisfy({ id,value in value >= 0 && (after.writes[id] ?? -1) >= value }) else {
      throw Failure.changed
    }
  }

  /// Check the entire window against each whole disk. Never use an unrelated
  /// disk's writes to make an inconsistent device look plausible.
  static func total(_ disks:[String:Disk], _ final:[String:Disk],
                    groups:[(Group,Group)], excluded:Int, missing:Int, elapsed:Int) throws -> StorageLinuxAudit.Reading {
    guard !disks.isEmpty, disks.keys == final.keys,
          Set(disks.values.map(\.sequence)).count == disks.count else { throw Failure.changed }
    var host = [String:Int](), charged = [String:Int]()
    for (id,disk) in disks {
      guard let end = final[id], disk.sequence > 0, disk.sequence == end.sequence,
            disk.written >= 0, let bytes = diffCounter(end.written,disk.written) else { throw Failure.changed }
      host[id] = bytes
    }
    guard let diskBytes = measuredSum(host.values.map { $0 }) else { throw Failure.changed }
    var notes = [String]()
    var measured = 0, skipped = excluded, outside = false, uncertainPeak = false
    var seen = Set<UInt64>(), seenThreads = Set<Int>()
    for (before,after) in groups {
      try checked(before,after)
      guard seen.insert(before.inode).inserted, !before.threads.isEmpty,
            seenThreads.isDisjoint(with:before.threads) else { throw Failure.mixed }
      seenThreads.formUnion(before.threads)
      var hasDevice = false
      for (id,initial) in before.writes {
        guard host[id] != nil else { outside = true; continue }
        guard let delta = diffCounter(after.writes[id],initial),
              let sum = measuredSum([charged[id],delta]) else { throw Failure.changed }
        charged[id] = sum
        hasDevice = true
      }
      if hasDevice {
        measured += 1
        if before.peak != before.threads.count { uncertainPeak = true }
      } else { skipped += 1 }
    }
    let mismatch = charged.contains { id,amount in amount > (host[id] ?? -1) }
    if mismatch {
      notes.append("Group charges exceeded the surrounding disk change on at least one disk. Group totals were withheld.")
      skipped += measured
      measured = 0
    }
    if skipped > 0 || missing > 0 {
      notes.append("Some groups were shared, unreadable, changed during the check or had no matching disk.")
    }
    if outside { notes.append("Only whole disks were counted. Partition, stacked and unmatched device rows were skipped.") }
    if uncertainPeak { notes.append("A historical task peak was higher or unavailable. Short-lived tasks may have escaped observation.") }
    notes.append(StorageLinuxAudit.groupScope)
    notes.append("Disk and group bytes overlap. Neither determines SSD wear by application.")
    let partial = skipped > 0 || missing > 0 || outside || uncertainPeak || measured == 0
    return StorageLinuxAudit.Reading(state:partial ? "partial":"reported",
      notes:notes,elapsedMs:elapsed,diskBytes:diskBytes,groupBytes:measured > 0 ? measuredSum(charged.values.map { $0 }) : nil,
      groupsMeasured:measured,groupsExcluded:skipped,disksMeasured:disks.count,processesUnavailable:missing)
  }
}
