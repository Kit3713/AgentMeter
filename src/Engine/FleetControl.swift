import Foundation
import AgentMeterCore

/// Local administrative commands share the same parser and result schema
/// across desktop and headless clients. Observation is always the default.
enum FleetControlCommand {
  static let help = """
    agentmeter manage [list] [--host HOST] [--group NAME] [--tag TAG] [--limit 1..64] [--json]
    agentmeter manage identity [--apply]
    agentmeter manage history HOST [--since TIME] [--until TIME] [--limit 1..43200]
    Read the local cache without contacting peers. Use identity --apply to create an
    opaque installation ID for new reports. This grants no management rights.
    """

  struct Options {
    let action: String
    var values = [String:String]()
    var positional = [String]()
    var apply = false

    init(_ args: [String]) throws {
      var items = args.filter { $0 != "--json" }
      action = items.first?.hasPrefix("--") == false ? items.removeFirst() : "list"
      var it = items.makeIterator()
      while let token = it.next() {
        guard !token.utf8.contains(0), token.utf8.count <= 256 else { throw EngineFailure(help) }
        if token == "--apply" {
          guard !apply else { throw EngineFailure(help) }
          apply = true
        } else if token.hasPrefix("--") {
          guard values[token] == nil, let value = it.next(), !value.isEmpty, !value.hasPrefix("--"),
                !value.utf8.contains(0), value.utf8.count <= 1024 else { throw EngineFailure(help) }
          values[token] = value
        } else { positional.append(token) }
      }
    }

    func check(_ count: Int, _ keys: Set<String> = [], change: Bool = false) throws {
      guard positional.count == count, Set(values.keys).isSubset(of: keys), change || !apply else {
        throw EngineFailure(help)
      }
    }

    func limit(_ maximum: Int, default fallback: Int) throws -> Int {
      guard let limit = Int(values["--limit"] ?? String(fallback)), (1...maximum).contains(limit) else {
        throw EngineFailure("Expected a limit from 1 to \(maximum).")
      }
      return limit
    }
  }

  static func run(_ args:[String], now:Int, payload:[String:Any] = [:]) throws -> [String:Any] {
    if payload["fleetAction"] != nil {
      guard args.isEmpty else { throw EngineFailure("Invalid fleet request.") }
      return try FleetBridge.respond(payload, now: now)
    }
    let options = try Options(args)
    let result: [String: Any]
    switch options.action {
    case "list":
      result = try list(options, now: now)
    case "identity":
      try options.check(0, change: true)
      if options.apply {
        try ensureSupport()
        try IndexLease.withLock(FleetPolicy.file) {
          if try FleetPolicy.load() == nil { try FleetPolicy().save() }
        }
      }
      let policy = try FleetPolicy.load()
      result = ["machineID": policy?.machineID as Any? ?? NSNull(), "version": AM_VERSION,
                "enrolled": policy != nil, "grants": policy?.grants.count ?? 0,
                "intervalSeconds": policy?.pollSeconds ?? 60, "suspended": policy?.suspended ?? false]
    case "history":
      result = try history(options, now: now)
    default: throw EngineFailure(help)
    }
    return result.merging(["schema": 1, "command": "manage", "action": options.action]) { old, _ in old }
  }

  private static func list(_ options: Options, now: Int) throws -> [String: Any] {
    try options.check(0, ["--host","--group","--tag","--limit"])
    let policy = try FleetPolicy.load()
    let limit = try options.limit(64, default: 64)
    let peers = FleetHub.list()
    let entries = try FleetTimeline.hosts(now: now, since: now - 151, until: now + 1)
    let rows = entries.compactMap { host -> [String: Any]? in
      let alias = host.id.lowercased()
      let device = policy?.devices[alias]
      if let key = options.values["--host"], key.lowercased() != alias && key != host.machineID { return nil }
      if let group = options.values["--group"], device?.group != group { return nil }
      if let tag = options.values["--tag"], device?.tags.contains(tag) != true { return nil }
      let peer = peers.first { $0.id == alias }
      let direct = peer?.hub != true && host.route == "ssh" && peer != nil
      var row: [String:Any] = [
        "host": host.id, "state": host.state, "partial": host.partial, "tags": device?.tags ?? [],
        "machineID": host.machineID as Any? ?? NSNull(), "version": host.version as Any? ?? NSNull(),
        "platform": host.platform as Any? ?? NSNull(), "connection": host.route as Any? ?? NSNull(),
        "timestamp": host.timestamp as Any? ?? NSNull(), "group": device?.group as Any? ?? NSNull(),
        "role": device?.role.rawValue ?? "observer", "enrolled": device?.revoked == false,
        "controlRoute": direct && device?.machineID == host.machineID && device?.revoked == false &&
          host.state == "fresh" && peer.map(FleetHub.paused) != true
      ]
      if let peer {
        row["paused"] = FleetHub.paused(peer)
        if let retry = FleetRetry.load(peer) {
          row["failures"] = retry.failures
          row["retryAt"] = retry.next
        }
      }
      return row
    }
    return ["matches": rows.count, "rows": Array(rows.prefix(limit)), "asOf": now]
  }

  private static func history(_ options: Options, now: Int) throws -> [String: Any] {
    try options.check(1, ["--since", "--until", "--limit"])
    let limit = try options.limit(43_200, default: 60)
    guard let from = Report.moment(options.values["--since"] ?? "1d", now),
          let until = options.values["--until"].map({ Report.moment($0, now) }) ?? (now + 1),
          from >= 0, from < until, until <= now + 1 else { throw EngineFailure("Invalid time interval.") }
    let alias = options.positional[0].lowercased()
    let hosts = try FleetTimeline.hosts(now: now, since: from, until: until)
    guard let host = hosts.first(where: { $0.id.lowercased() == alias || $0.machineID == alias }) else {
      throw EngineFailure("No matching cached fleet host.", 2)
    }
    let rows = host.history.suffix(limit).map { point -> [String: Any] in
      func value(_ i: Int, _ scale: Double = 1) -> Any {
        guard point[i] >= 0 else { return NSNull() }
        return Double(point[i]) / scale
      }
      return ["timestamp":point[0], "cpuPct":value(1,10), "memoryBytes":value(2),
              "writeBps":value(3), "runtimeCPUPercent":value(4,10)]
    }
    return ["host": host.id, "state": host.state, "from": from, "until": until, "rows": rows,
            "partial": host.partial, "truncated": host.truncated || host.history.count > limit,
            "writeBasis": host.platform == "Windows" ? "process transfers" : "process storage"]
  }
}
