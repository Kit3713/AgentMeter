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
    let release = #"\A[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}(?:-[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*)?(?:\+[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*)?\z"#
    return s.utf8.count <= 64 && s.range(of:release,options:.regularExpression) != nil
  }
}

enum FleetCapability: String, Codable, CaseIterable {
  case history, usage, details, configuration, maintenance, runtime, update
  // Independent of history synchronization. An existing grant never
  // acquires permission to read a new family of reports.
  case storage, insights, costs, timers
  case aiPrivacy = "ai-privacy"
  case toolUpdates = "tool-updates"
  case timerControl = "timer-control"
  case storageControl = "storage-control", costControl = "costs-control"
  case storagePurge = "storage-purge"
  case archiveControl = "archive-control"
  case financeRestore = "finance-restore"
  case indexControl = "index-control", incidentControl = "incident-control"
}

enum FleetRole: String, Codable {
  case observer, operations = "operator", administrator

  var maximum: Set<FleetCapability> {
    switch self {
    case .observer: return [.history, .usage, .details, .storage, .insights, .costs, .timers, .aiPrivacy]
    case .operations: return FleetRole.observer.maximum.union([.configuration, .maintenance, .runtime,
                                                               .storageControl,.costControl,.indexControl,.incidentControl,
                                                               .timerControl])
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
      (!allow.contains(.usage) || allow.contains(.history)) &&
      (!allow.contains(.details) || allow.contains(.usage)) &&
      (!allow.contains(.timerControl) || allow.contains(.timers)) &&
      (!allow.contains(.storageControl) || allow.contains(.storage)) &&
      (!allow.contains(.storagePurge) || allow.contains(.storageControl)) &&
      (!allow.contains(.archiveControl) || allow.contains(.indexControl)) &&
      (!allow.contains(.costControl) || allow.contains(.costs)) &&
      (!allow.contains(.financeRestore) || allow.contains(.costControl)) &&
      (allow.isDisjoint(with:[.indexControl,.incidentControl,.aiPrivacy,.toolUpdates]) || allow.contains(.insights)) &&
      (1...4_102_444_800).contains(expires)
  }

  func permits(_ operation: FleetCapability, now: Int) -> Bool {
    valid && now < expires && allow.contains(operation)
  }
}

// Keep the optional grants outside the original permission array. An
// older reporter can still read the policy. Re-saving it there safely drops
// this opt-in. A prior Insights grant never acquires it on upgrade.
extension FleetGrant {
  private enum CodingKeys:String,CodingKey { case role,allow,revision,expires,aiPrivacy,toolUpdates }
  init(from decoder:Decoder) throws {
    let raw = try decoder.container(keyedBy:CodingKeys.self)
    var scopes = try raw.decode(Set<FleetCapability>.self,forKey:.allow)
    guard scopes.isDisjoint(with:[.aiPrivacy,.toolUpdates]) else {
      throw DecodingError.dataCorruptedError(forKey:.allow,in:raw,debugDescription:"Use the separate optional permissions.")
    }
    if try raw.decodeIfPresent(Bool.self,forKey:.aiPrivacy) == true { scopes.insert(.aiPrivacy) }
    if try raw.decodeIfPresent(Bool.self,forKey:.toolUpdates) == true { scopes.insert(.toolUpdates) }
    self.init(role:try raw.decode(FleetRole.self,forKey:.role),allow:scopes,
              revision:try raw.decode(String.self,forKey:.revision),expires:try raw.decode(Int.self,forKey:.expires))
  }
  func encode(to encoder:Encoder) throws {
    var raw = encoder.container(keyedBy:CodingKeys.self)
    try raw.encode(role,forKey:.role)
    try raw.encode(allow.subtracting([.aiPrivacy,.toolUpdates]),forKey:.allow)
    try raw.encode(revision,forKey:.revision)
    try raw.encode(expires,forKey:.expires)
    if allow.contains(.aiPrivacy) { try raw.encode(true,forKey:.aiPrivacy) }
    if allow.contains(.toolUpdates) { try raw.encode(true,forKey:.toolUpdates) }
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
  enum Sync: String, Codable {
    case off, history, usage, details, manualDetails = "manual-details"
    var includesUsage: Bool { self == .usage || self == .details }
    var permitsDetails: Bool { self == .details || self == .manualDetails }
    var automatic: Bool { self != .off && self != .manualDetails }
  }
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
  var enabled: Bool?
  var publicID: String? { enabled == false ? nil : machineID }
  var suspended = false
  var revision = FleetID.make()
  var approvedSlots = [String: String]()
  var privateReview:GuardReviewPermit?

  static var file: URL { support.appendingPathComponent("fleet-policy.json") }
  static let invalid = EngineFailure("Fleet policy is unreadable or incompatible. Check the local configuration.", 2)

  init(machineID: String = FleetID.make()) {
    self.schema = 1
    self.machineID = machineID
  }

  var valid: Bool {
    schema == 1 && FleetID.valid(machineID) && FleetID.valid(revision) &&
      (enabled != false || (grants.isEmpty && devices.values.allSatisfy(\.revoked))) &&
      (60...900).contains(pollSeconds) && pollSeconds % 60 == 0 &&
      devices.count <= 64 && devices.allSatisfy { alias, device in
        MachineReport.validName(alias) && alias == alias.lowercased() && device.valid && device.machineID != machineID
      } &&
      Set(devices.values.map(\.machineID)).count == devices.count &&
      grants.count <= 64 && grants.allSatisfy { FleetID.valid($0.key) && $0.value.valid } &&
      (privateReview?.valid(for:self) ?? true) &&
      approvedSlots.count <= 8 && approvedSlots.allSatisfy { FleetID.validVersion($0.key) && $0.value.utf8.count == 64 && $0.value.allSatisfy(\.isHexDigit) }
  }

  static func load(_ file: URL = file) throws -> Self? {
    let attrs: [FileAttributeKey:Any]
    do { attrs = try fm.attributesOfItem(atPath:file.path) }
    catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
      return nil
    } catch { throw invalid }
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

  static func file(_ peer: FleetPeer, sync: Bool = false) -> URL {
    FleetHub.root.appendingPathComponent(peer.id + (sync ? ".sync-retry" : ".retry"))
  }

  static func load(_ peer: FleetPeer, sync: Bool = false) -> Self? {
    guard let data = HubRole.limited(file(peer, sync:sync), 256),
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

  static func clear(_ peer: FleetPeer, sync: Bool? = nil) {
    for field in sync.map({ [$0] }) ?? [false,true] {
      let path = file(peer,sync:field)
      if fm.fileExists(atPath:path.path) { try? fm.removeItem(at:path) }
    }
  }

  static func record(_ peer: FleetPeer, success: Bool, now: Int, cadence: Int, sync: Bool = false) throws {
    guard peer.valid, FleetHub.list().contains(peer) else { return }
    if success && cadence == 60 { clear(peer,sync:sync); return }
    let state = next(previous:load(peer,sync:sync),success:success,now:now,cadence:cadence)
    try HubRole.write(JSONEncoder().encode(state),file(peer,sync:sync))
  }
}
