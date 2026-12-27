import Foundation

/// An installation identifier is a correlation hint, never a credential. The
/// administrator binds a controller to a restricted SSH key on the target.
enum FleetID {
  static func make() -> String {
    UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
  }

  static func valid(_ id: String) -> Bool {
    id.utf8.count == 32 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  static func validVersion(_ s: String) -> Bool {
    s.utf8.count <= 17 && s.range(of: #"\A[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}\z"#,
                                  options: .regularExpression) != nil
  }
}

enum FleetCapability: String, Codable, CaseIterable {
  case history, usage, configuration, maintenance, runtime, update
}

enum FleetRole: String, Codable {
  case observer, operations = "operator", administrator

  var maximum: Set<FleetCapability> {
    switch self {
    case .observer: return [.history, .usage]
    case .operations: return [.history, .usage, .configuration, .maintenance, .runtime]
    case .administrator: return Set(FleetCapability.allCases)
    }
  }
}

struct FleetGrant: Codable, Equatable {
  let role: FleetRole
  let allow: Set<FleetCapability>
  let revision: String
  let expires: Int

  var valid: Bool {
    FleetID.valid(revision) && !allow.isEmpty && allow.isSubset(of: role.maximum) &&
      (1...4_102_444_800).contains(expires)
  }

  func permits(_ operation: FleetCapability, now: Int) -> Bool {
    valid && now < expires && allow.contains(operation)
  }
}

struct FleetDevice: Codable, Equatable {
  let machineID: String
  let role: FleetRole
  let channel: String
  let revision: String
  var group: String?
  var tags: [String]
  var revoked: Bool
  enum Sync: String, Codable { case off, history, usage }
  var sync: Sync? = nil
  var synchronization: Sync { sync ?? .off }

  var valid: Bool {
    FleetID.valid(machineID) && FleetID.valid(revision) &&
      FleetPeer(host: channel, windows: false, models: false).valid &&
      (group.map(MachineReport.validName) ?? true) &&
      tags.count <= 16 && tags.allSatisfy(MachineReport.validName) &&
      Set(tags).count == tags.count
  }
}

/// This configuration is read locally even by the headless watcher. Nothing
/// here is imported from arbitrary reports, phone feeds or linked aggregators.
struct FleetPolicy: Codable, Equatable {
  let schema: Int
  let machineID: String
  var devices = [String: FleetDevice]()
  var grants = [String: FleetGrant]()
  var pollSeconds = 60
  var suspended = false
  var revision = FleetID.make()
  var approvedSlots = [String: String]()

  static var file: URL { support.appendingPathComponent("fleet-policy.json") }
  static let invalid = EngineFailure("Fleet policy is unreadable or incompatible. Check the local configuration.", 2)

  init(machineID: String = FleetID.make()) {
    self.schema = 1
    self.machineID = machineID
  }

  var valid: Bool {
    schema == 1 && FleetID.valid(machineID) && FleetID.valid(revision) &&
      (60...900).contains(pollSeconds) && pollSeconds % 60 == 0 &&
      devices.count <= 64 && devices.allSatisfy { alias, device in
        MachineReport.validName(alias) && alias == alias.lowercased() && device.valid && device.machineID != machineID
      } &&
      Set(devices.values.map(\.machineID)).count == devices.count &&
      grants.count <= 64 && grants.allSatisfy { FleetID.valid($0.key) && $0.value.valid } &&
      approvedSlots.count <= 8 && approvedSlots.allSatisfy { FleetID.validVersion($0.key) && $0.value.utf8.count == 64 && $0.value.allSatisfy(\.isHexDigit) }
  }

  static func load(_ file: URL = file) throws -> Self? {
    guard let attrs = try? fm.attributesOfItem(atPath: file.path) else {
      if fm.fileExists(atPath: file.path) { throw invalid }
      return nil
    }
    guard attrs[.type] as? FileAttributeType == .typeRegular,
          let data = HubRole.limited(file, 131_072),
          let policy = try? JSONDecoder().decode(Self.self, from: data), policy.valid else { throw invalid }
    return policy
  }

  func save(_ file: URL = file) throws {
    guard valid else { throw Self.invalid }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    try HubRole.write(encoder.encode(self), file)
    guard try Self.load(file) == self else { throw Self.invalid }
  }

  /// A different installation at an enrolled alias requires a new explicit
  /// enrollment. A folder or federation route can supply data, never authority.
  func accepts(_ report: MachineReport) -> Bool {
    if let pin = devices[report.id.lowercased()], pin.revoked || report.machineID != pin.machineID { return false }
    if let machine = report.machineID {
      if machine == machineID { return false }
      if devices.values.contains(where: { $0.machineID == machine && $0.revoked }) { return false }
    }
    return true
  }
}

/// Retry timing is local to an SSH registration. A manual refresh can test
/// recovery immediately. A pause or revocation always wins.
struct FleetRetry: Codable, Equatable {
  let attempted: Int
  let failures: Int
  let next: Int

  static func file(_ peer: FleetPeer) -> URL {
    FleetHub.root.appendingPathComponent(peer.id + ".retry")
  }

  static func load(_ peer: FleetPeer) -> Self? {
    guard let data = HubRole.limited(file(peer), 256),
          let item = try? JSONDecoder().decode(Self.self, from: data),
          (0...6).contains(item.failures), (0...4_102_444_800).contains(item.attempted),
          item.next >= item.attempted, item.next - item.attempted <= 900 else { return nil }
    return item
  }

  static func next(previous: Self?, success: Bool, now: Int, cadence: Int) -> Self {
    let failures = success ? 0 : min(6, (previous?.failures ?? 0) + 1)
    let delay = min(900, cadence * (1 << max(0, failures - 1)))
    return Self(attempted: now, failures: failures, next: now + delay)
  }

  func delayed(at now: Int) -> Bool {
    now >= attempted - 10 && now < next
  }

  static func clear(_ peer: FleetPeer) {
    let path = file(peer)
    if fm.fileExists(atPath: path.path) { try? fm.removeItem(at: path) }
  }

  static func record(_ peer: FleetPeer, success: Bool, now: Int, cadence: Int) throws {
    guard peer.valid, FleetHub.list().contains(peer) else { return }
    if success && cadence == 60 { clear(peer); return }
    let state = next(previous: load(peer), success: success, now: now, cadence: cadence)
    try HubRole.write(JSONEncoder().encode(state), file(peer))
  }
}
