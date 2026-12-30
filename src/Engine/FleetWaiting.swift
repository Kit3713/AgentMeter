import Foundation

/// Aggregate only verified, still-open provider waits. The local collector's
/// process IDs, session keys, labels, job details and messages never travel.
struct FleetWaiting: Codable, Equatable, Sendable {
  struct Tool: Codable, Equatable, Sendable {
    let tool:String
    let count:Int
    let oldestWaitSince:Int
  }
  let observed:Int
  let tools:[Tool]

  func valid(at timestamp:Int) -> Bool {
    guard (1...4_102_444_800).contains(timestamp), observed > 0, observed <= timestamp+5,
          observed >= timestamp-90, tools.count <= 1 else { return false }
    // Only Claude currently supplies a verified decision signal.
    return tools.allSatisfy {
      $0.tool == "Claude" && (1...65_536).contains($0.count) && (1...observed).contains($0.oldestWaitSince)
    }
  }

  static func capture(_ meter:Meter, _ impact:Impact) -> Self? {
    let now = impact.load.t
    guard let waits = meter.waiting, waits.count <= 65_536, impact.rows.count <= 65_536,
          (1...4_102_444_800).contains(now), meter.updated == now, impact.load.visible > 0,
          MonitorCommand.valid(meter), meter.problems.isEmpty, impact.load.processScopeComplete != false,
          (impact.load.linked ?? 0) <= impact.rows.count else { return nil }
    if waits.isEmpty { return Self(observed:now,tools:[]) }
    let snapshot = ExecutionSnapshot(now:now,meter:meter,impact:impact)
    let resumed = Set(meter.recent.map(\.id))
    var oldest = now
    for wait in waits {
      guard !wait.running, !resumed.contains(wait.id), wait.last > 0, wait.last <= now,
            sources[wait.provider].kind == 1,
            ["Waiting","Waiting for input","Waiting for permission"].contains(wait.signal ?? ""),
            snapshot.process(for:wait) != nil else { return nil }
      oldest = min(oldest,wait.last)
    }
    return Self(observed:now,tools:[Tool(tool:"Claude",count:waits.count,oldestWaitSince:oldest)])
  }

  static let scope = "Verified Claude waits for input or permission. Local AI runtime activity cannot confirm a request for a decision."

  private static func unavailable(_ state:String) -> ObjectMap {
    let summary = state == "stale" ? "Wait report expired" :
      state == "partial" ? "Incomplete wait coverage" : "Wait status unavailable"
    return ["state":state,"count":NSNull(),"summary":summary]
  }

  // The underlying activity evidence expires after 90 seconds, sooner than
  // a general Fleet report. A recently received copy cannot extend that time.
  private func card(now:Int) -> ObjectMap {
    guard ExecutionSnapshot.state(observed,now:now) == "fresh" else { return Self.unavailable("stale") }
    let count = tools.reduce(0) { $0 + $1.count }
    let groups:[ObjectMap] = tools.map {
      ["tool":$0.tool,"count":$0.count,"oldestWaitSince":$0.oldestWaitSince,
       "oldestWaitSeconds":max(0,now-$0.oldestWaitSince)]
    }
    var row:ObjectMap = ["state":"current","count":count,"tools":groups,
                         "observed":observed,"validUntil":observed+91]
    if let first = tools.min(by:{ $0.oldestWaitSince < $1.oldestWaitSince }) {
      let age = max(0,now-first.oldestWaitSince)
      row["oldestWaitSince"] = first.oldestWaitSince
      row["oldestWaitSeconds"] = age
      row["summary"] = "\(first.tool) · \(count) waiting · oldest \(duration(age))"
    } else {
      row["summary"] = "No verified Claude waits"
    }
    return row
  }

  static func remote(_ report:MachineReport?,now:Int,fresh:Bool,partial:Bool) -> ObjectMap {
    guard let report else { return unavailable("unknown") }
    guard fresh, report.fresh(now) else { return unavailable("stale") }
    guard !partial, !report.partial else { return unavailable("partial") }
    guard let waiting = report.waiting, waiting.valid(at:report.timestamp) else { return unavailable("unknown") }
    return waiting.card(now:now)
  }

  /// Read the collector's committed pair without querying providers, starting
  /// a sampler, walking usage folders, or opening a writable index.
  static func local(now:Int) -> ObjectMap {
    let meter = ExecutionSnapshot.read(Meter.self,cache)
    if let meter, ExecutionSnapshot.state(meter.updated,now:now) == "fresh" {
      guard meter.waiting != nil else { return unavailable("unknown") }
      guard let sample = ExecutionSnapshot.read(Impact.self,Impact.file),
            let evidence = capture(meter,sample) else {
        return unavailable("partial")
      }
      return evidence.card(now:now)
    }
    if let headless = HeadlessSample.read(now:now) {
      guard !headless.partial else { return unavailable("partial") }
      guard let waiting = headless.waiting else { return unavailable("unknown") }
      return waiting.card(now:now)
    }
    return unavailable(meter == nil ? "unknown":"stale")
  }

  /// The inventory has already arbitrated SSH, shared-folder and linked-hub
  /// routes and excluded self and revoked registrations by installation ID.
  static func queue(inventory:MachineReport.Inventory, reports:[MachineReport], missing:[FleetPeer],
                    host:String?, filter:String, limit:Int, now:Int) throws -> ObjectMap {
    let policy = try FleetPolicy.load()
    var rows = [ObjectMap]()
    func append(_ alias:String,_ route:String,_ value:ObjectMap) {
      var row = value
      row["host"] = alias
      row["connection"] = route
      if let observed = value["observed"] as? Int { row["ageSeconds"] = max(0,now-observed) }
      // A covered zero remains discoverable when filtering by the provider.
      if value["state"] as? String == "current" { row["tool"] = "Claude" }
      let label = [alias,row["state"] as? String,row["tool"] as? String].compactMap { $0 }.joined(separator:" ")
      if filter.isEmpty || label.localizedCaseInsensitiveContains(filter) { rows.append(row) }
    }
    if host == nil || host?.lowercased() == "@local" { append("@local","local",local(now:now)) }
    let own = HubRole.load()?.name.lowercased()
    let paused = FleetHub.Pauses()
    for item in reports where item.id.lowercased() != own && policy?.accepts(item) != false {
      let route = FleetDashboard.route(inventory.connections[item.id.lowercased()])
      append(item.id,route,remote(item,now:now,fresh:!paused.contains(item.id,via:route),partial:item.partial))
    }
    for peer in missing where peer.id != own && policy?.devices[peer.id]?.revoked != true {
      append(peer.id,peer.hub == true ? "hub" : "ssh",unavailable("unknown"))
    }
    rows.sort { a,b in
      let first = a["oldestWaitSince"] as? Int ?? Int.max
      let second = b["oldestWaitSince"] as? Int ?? Int.max
      if first != second { return first < second }
      return (a["host"] as? String ?? "") < (b["host"] as? String ?? "")
    }
    let counts = rows.compactMap { $0["count"] as? Int }
    let count:Int? = counts.isEmpty ? nil : counts.reduce(0,+)
    var result:ObjectMap = [
      "asOf":now,"scope":scope,"localAI":"unknown","count":count as Any? ?? NSNull(),
      "coveredMachines":counts.count,"unknownMachines":rows.count-counts.count,
      "matches":rows.count,"rows":Array(rows.prefix(limit)),"truncated":rows.count>limit,
      "incomplete":inventory.unavailable || inventory.ignored>0 || counts.count<rows.count
    ]
    result["oldestWaitSeconds"] = rows.first?["oldestWaitSeconds"]
    return result
  }
}
