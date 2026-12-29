import Foundation

/// Explicit, in-process Linux measurement. No background observers or changes
/// to cgroup membership. Group totals are deliberately separate from process
/// writes and never appear in the AI percentage or per-device endurance data.
enum StorageLinuxAudit {
  static let source = "Linux cgroup v2 io.stat"
  static let groupScope = "Only groups observed with AI processes and their children qualify. Shared terminals are excluded. Brief membership changes, shared files or delayed writes can shift the charges. Some filesystems charge writeback to the root group."

  private static let gate = StorageAuditGate()
  static func cancel() -> Int32 { gate.cancel() }

  /// Only the code crosses the management channel. The controller supplies
  /// its own explanation without accepting a remote path or error string.
  enum GroupIssue:String,Codable,Error {
    case missing = "io-stat-missing"
    case empty = "io-stat-empty"

    var explanation:String {
      switch self {
      case .missing:
        return "Linux exposed no io.stat file for at least one eligible group. Check whether the I/O controller is available to that service. Process history is still useful."
      case .empty:
        return "At least one eligible group had no io.stat readings yet. Retry while a sustained build is writing to disk."
      }
    }
  }

  struct Reading {
    var state:String
    var notes:[String]
    var elapsedMs:Int?
    var diskBytes:Int?
    var groupBytes:Int?
    var groupsMeasured = 0
    var groupsExcluded = 0
    var disksMeasured = 0
    var processesUnavailable = 0
    var groupIssue:GroupIssue?

    func json(seconds:Int32,now:Int) -> ObjectMap {
      var row:ObjectMap = [
        "schema":1, "kind":"disk-audit", "requestedAt":now,
        "requestedSeconds":Int(seconds), "source":source, "platform":"Linux", "confidence":"group-only",
        "state":state, "partial":state != "reported", "notes":notes,
        "groupsMeasured":groupsMeasured, "groupsExcluded":groupsExcluded,
        "processesUnavailable":processesUnavailable, "disksMeasured":disksMeasured
      ]
      if let groupIssue {
        row["groupIssue"] = groupIssue.rawValue
        row["notes"] = [groupIssue.explanation] + notes
      }
      for key in ["aiWriteBytes","directWriteBytes","childWriteBytes","unassignedWriteBytes",
                  "completedWrites","unmatchedWrites","invalidEvents","eventsLost","buffersLost"] {
        row[key] = NSNull()
      }
      row["elapsedMs"] = elapsedMs as Any? ?? NSNull()
      row["hostBracketBytes"] = diskBytes as Any? ?? NSNull()
      row["observedWriteBytes"] = diskBytes as Any? ?? NSNull()
      row["groupWriteBytes"] = groupBytes as Any? ?? NSNull()
      return row
    }
  }

  static func run(seconds:Int32,now:Int) -> ObjectMap {
    let unavailable = Reading(state:"unavailable", notes:["Use a regular Linux profile with cgroup v2 block accounting."])
    #if os(Linux) && !TESTING
    guard (1...30).contains(seconds), !StorageDevices.isolated, let context = EngineContext.active,
          context.home.standardizedFileURL.path == EngineContext.defaultHome.standardizedFileURL.path,
          context.support.standardizedFileURL.path == EngineContext.location(context.home).standardizedFileURL.path
    else { return unavailable.json(seconds:seconds,now:now) }
    guard gate.begin() else {
      return Reading(state:"busy", notes:["A disk check is already running."]).json(seconds:seconds,now:now)
    }
    let reading = StorageLinuxReader.measure(seconds:Int(seconds),gate:gate)
    if gate.cancelled(finish:true) {
      return Reading(state:"cancelled", notes:["Disk check cancelled. All readings were discarded."]).json(seconds:seconds,now:now)
    }
    return reading.json(seconds:seconds,now:now)
    #else
    return unavailable.json(seconds:seconds,now:now)
    #endif
  }

  static func text(_ result:ObjectMap) -> String? {
    guard result["kind"] as? String == "disk-audit", result["source"] as? String == source else { return nil }
    var lines = ["Linux block I/O check · " + (result["state"] as? String ?? "unavailable")]
    if let elapsed = result["elapsedMs"] as? Int {
      lines.append("Whole disks \(bytes(result["observedWriteBytes"] as? Int)) in \(elapsed) ms")
      lines.append("AI groups \(bytes(result["groupWriteBytes"] as? Int)) · Measured \(result["groupsMeasured"] as? Int ?? 0) · Excluded \(result["groupsExcluded"] as? Int ?? 0)")
    }
    return (lines + (result["notes"] as? [String] ?? [])).joined(separator:"\n")
  }
}
