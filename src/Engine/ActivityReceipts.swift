import Foundation

/// The last *already shared* day-to-date counter before a reporter's date
/// changes. No request for prior events, account names or session details.
/// A controller may retain this observation but never synthesize activity
/// between two snapshots or forward it to a second controller.
struct ActivityReceipt: Codable, Equatable {
  let start:Int
  let observed:Int
  let input:Int
  let cached:Int
  let output:Int
  let local:Int
  var total:Int { input + cached + output }
  var valid:Bool {
    guard (0...4_102_444_800).contains(start), (start...4_102_444_800).contains(observed),
          observed-start <= 90_000,
          [input,cached,output,local].allSatisfy({ (0...1_000_000_000_000).contains($0) }) else { return false }
    return local <= total
  }

  static func current(_ r:MachineReport) -> Self? {
    guard let start = r.usageDayStart ?? r.tokensSince, r.tokensPartial != true else { return nil }
    let row:Self
    if let tools = r.tools, !tools.isEmpty || r.tokens == nil {
      row = Self(start:start,observed:r.timestamp,input:tools.reduce(0){ $0+$1.input },
                 cached:tools.reduce(0){ $0+$1.cached },output:tools.reduce(0){ $0+$1.output },
                 local:tools.first(where:{ $0.id == "Local AI" })?.total ?? 0)
    } else if let tokens = r.tokens {
      let local = tokens.first(where:{ $0.provider == "Local AI" })
      row = Self(start:start,observed:r.timestamp,input:tokens.reduce(0){ $0+$1.input },
                 cached:tokens.reduce(0){ $0+$1.cached },output:tokens.reduce(0){ $0+$1.output },
                 local:(local?.uncached ?? 0)+(local?.cached ?? 0))
    } else { return nil }
    return row.valid ? row : nil
  }
}

enum ActivityReceipts {
  private struct Cache:Codable {
    var id:String, installation:String?, platform:String, days:[ActivityReceipt]
  }
  private static func file(_ id:String) -> URL {
    MachineReport.direct.appendingPathComponent(id+".day-totals")
  }
  static func clear(_ id:String) {
    if MachineReport.validName(id) { try? fm.removeItem(at:file(id)) }
  }
  /// A single installation can have several local registrations. Purge
  /// all of its retained day counters, even if an alias has gone offline.
  static func revoke(_ devices:[String:FleetDevice]) {
    guard !devices.isEmpty else { return }
    let targets = Set(devices.values.map(\.machineID))
    for name in devices.keys { clear(name) }
    for peer in FleetHub.list() where devices[peer.id] == nil {
      guard let data = HubRole.limited(file(peer.id),16_384),
            let stored = try? JSONDecoder().decode(Cache.self,from:data), stored.id == peer.id,
            let target = stored.installation, targets.contains(target) else { continue }
      clear(peer.id)
    }
  }
  static func read(_ report:MachineReport,now:Int) -> [ActivityReceipt] {
    guard MachineReport.validName(report.id),
          let d = HubRole.limited(file(report.id),16_384),
          let value = try? JSONDecoder().decode(Cache.self,from:d),
          report.id == value.id, report.platform == value.platform, report.machineID == value.installation,
          value.days.count <= 30, value.days.allSatisfy(\.valid),
          Set(value.days.map(\.start)).count == value.days.count else { return [] }
    return value.days.filter { $0.observed >= now-FleetTimeline.retention && $0.observed < report.timestamp }
  }
  // Only the first accepted poll of a new date writes the small sidecar.
  // Daily snapshots are private to this registration, even for legacy peers.
  static func record(_ previous:MachineReport?,replacingWith next:MachineReport) {
    guard let previous, previous.id == next.id, previous.machineID == next.machineID,
          previous.platform == next.platform else { clear(next.id); return }
    guard previous.timestamp < next.timestamp, let last = ActivityReceipt.current(previous),
          let boundary = next.usageDayStart ?? next.tokensSince, boundary > last.observed,
          last.observed >= next.timestamp-FleetTimeline.retention else { return }
    var days = read(previous,now:next.timestamp).filter { $0.start != last.start }
    days.append(last)
    let value = Cache(id:next.id,installation:next.machineID,platform:next.platform,days:Array(days.suffix(30)))
    if let bytes = try? JSONEncoder().encode(value) { try? HubRole.write(bytes,file(next.id)) }
  }
}
