import Foundation
import AgentMeterCore

/// The local secret never leaves this profile. Neither the controller nor
/// this mapping needs a database of raw model, session or helper strings.
struct FleetPrivacy {
  static var file: URL { support.appendingPathComponent("fleet-privacy.key") }
  static let unavailable = EngineFailure("Fleet details require a private local key and a supported system HMAC provider.",2)

  private let key: [UInt8]
  private let owner: [String]
  private var cache = [[UInt8]:String]()

  init(actor:String, target:String) throws {
    guard FleetID.valid(actor), FleetID.valid(target), actor != target else { throw FleetOperator.denied }
    key = try Self.localKey()
    owner = ["AgentMeter/Fleet/v1",target,actor]
  }

  static func localKey() throws -> [UInt8] {
    let url = Self.file
    // The caller holds the same target policy lease as grant and deny.
    if !fm.fileExists(atPath:url.path) {
      var random = SystemRandomNumberGenerator()
      let bytes = (0..<32).map { _ in UInt8.random(in:.min ... .max,using:&random) }
      try HubRole.write(Data(bytes),url)
    }
    #if !os(Windows)
    let attrs = try fm.attributesOfItem(atPath:url.path)
    guard let mode = attrs[.posixPermissions] as? NSNumber, mode.uint32Value & 0o077 == 0,
          let user = attrs[.ownerAccountID] as? NSNumber, user.uint32Value == getuid() else { throw Self.unavailable }
    #endif
    guard let bytes = HubRole.limited(url,32), bytes.count == 32 else { throw Self.unavailable }
    return Array(bytes)
  }

  static func mac(key:[UInt8], input:[UInt8]) throws -> [UInt8] {
    var digest = [UInt8](repeating:0,count:32)
    let ok = am_fleet_hmac_sha256(key,key.count,input,input.count,&digest,32)
    guard ok == 1 else { throw unavailable }
    return digest
  }

  /// Never reuse a local writer identifier across controllers or grants.
  func reportKey(grant: String) throws -> [UInt8] {
    guard FleetID.valid(grant) else { throw FleetOperator.denied }
    return try Self.mac(key:key,input:Array((owner + ["inspect",grant]).joined(separator:"/").utf8))
  }

  private mutating func opaque(_ fields:[String]) throws -> String {
    var bytes = [UInt8]()
    // Encode unambiguous UTF-8 fields using byte lengths. No delimiter can
    // move a supplied identifier into another controller, domain or profile.
    for field in owner + fields {
      guard field.utf8.count <= 16_384 else { throw Self.unavailable }
      var length = UInt32(field.utf8.count).bigEndian
      withUnsafeBytes(of:&length) { bytes.append(contentsOf:$0) }
      bytes.append(contentsOf:field.utf8)
    }
    // Swift string equality can normalize different byte sequences. Index
    // the exact bytes submitted to the provider regardless of input order.
    if let value = cache[bytes] { return value }
    let digest = try Self.mac(key:key,input:bytes)
    let alphabet = Array("0123456789abcdef".utf8)
    let id = String(decoding:digest.prefix(16).flatMap { [alphabet[Int($0 >> 4)],alphabet[Int($0 & 15)]] },as:UTF8.self)
    if cache.count < 2048 && bytes.count <= 1024 { cache[bytes] = id }
    return id
  }

  mutating func dimensions(_ fact:Fact, source:Source) throws -> FleetTimeline.Dimensions {
    let scope = [String(source.kind),source.key]
    let model = fact.model.isEmpty ? nil : try opaque(scope + ["model",fact.model])
    let session = fact.session.isEmpty || fact.session == source.key + "-" ? nil
      : try opaque(scope + ["session",fact.session])
    let ambiguous = fact.helperAmbiguous == true
    var helper:String?
    if let session, let child = fact.helper, !child.isEmpty, !ambiguous {
      helper = try opaque(scope + ["helper",session,child])
    }
    return .init(modelID:model,sessionID:session,helperID:helper,helperAmbiguous:ambiguous)
  }
}
