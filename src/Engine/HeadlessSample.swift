import Foundation
import AgentMeterCore

/// One private, bounded process sample owned by fleet watch --history.
/// Keeping it separate from impact.json prevents the watcher from mistaking
/// itself for a competing dashboard. Only MachineReport can publish a summary.
struct HeadlessSample: Codable {
  let schema:Int
  let impact:Impact
  let partial:Bool
  let waiting:FleetWaiting?
  private let profiles:[String]
  private let decisions:[Agent]?
  // The reporter can verify overlapping waits without reopening the
  // archive. Individual times and identities never enter Fleet summaries.
  var timerWaitStarts:[Int]? { decisions?.map(\.last) }

  static var file:URL { support.appendingPathComponent("headless-sample.json") }
  private static let maxBytes = 2 * 1024 * 1024
  private static var binding:[String] {
    sources.indices.map { keys[$0] + (sources[$0].enabled ? "+" : "-") + QuotaBridge.binding($0) }
  }

  init(_ sample:Impact, meter:Meter?, partial:Bool) {
    schema = 1
    profiles = Self.binding
    var copy = sample
    copy.load.storage = nil
    impact = copy
    self.partial = partial
    waiting = meter.flatMap { FleetWaiting.capture($0,sample) }
    decisions = waiting == nil ? nil : meter?.waiting
  }

  private func valid(at now:Int) -> Bool {
    let l = impact.load
    guard (1...4_102_444_800).contains(now), schema == 1,
          profiles == Self.binding, (now-90...now).contains(l.t),
          (1...65_536).contains(l.cores), am_process_seconds(l.seconds),
          (0...10_000_000).contains(l.visible), l.physical >= 0,
          impact.rows.count <= 65_536, impact.rows.allSatisfy({ $0.id > 0 }),
          Set(impact.rows.map(\.id)).count == impact.rows.count,
          l.storage == nil, waiting?.valid(at:l.t) != false,
          decisions?.allSatisfy({ sources.indices.contains($0.provider) && !$0.running }) != false,
          (decisions?.count ?? 0) == (waiting?.tools.first?.count ?? 0)
    else { return false }
    let probe = MachineReport(name:"sample",platform:FleetInspection.platformName,sample:impact)
    return probe.valid
  }

  func save(now:Int) throws {
    guard valid(at:now) else { throw FleetPeer.Failure.rejected }
    let bytes = try JSONEncoder().encode(self)
    guard bytes.count <= Self.maxBytes else { throw FleetPeer.Failure.storage }
    try HubRole.write(bytes,Self.file)
  }

  static func read(now:Int) -> Self? {
    guard let d = HubRole.limited(file,maxBytes),
          let value = try? JSONDecoder().decode(Self.self,from:d),
          value.valid(at:now) else { return nil }
    return value
  }

  /// Use the same committed archive cutoff as the process sample. This does
  /// not call a provider, scan source files, or advance any ingestion cursor.
  func usage(now:Int) throws -> ViewData {
    let t = impact.load.t
    guard valid(at:now), midnight(t) == midnight(now) else { throw FleetPeer.Failure.rejected }
    var view = try MonitorCommand.fromArchive(t,partial:partial,matching:t)
    if let decisions { view.applyWaiting(decisions) }
    view.meter.attach(impact)
    return view
  }
}
