import Foundation
import AgentMeterCore

/// The reporter only accepts the canonical public part of a viewer key.
/// This is not an SSH key. There is no private-key loader in the engine.
struct GuardPublicKey: Equatable {
  let modulus:Data
  let pin:String
  var encoded:String {
    "am1_" + modulus.base64EncodedString().replacingOccurrences(of:"+",with:"-")
      .replacingOccurrences(of:"/",with:"_")
  }

  static func validPin(_ text:String) -> Bool {
    text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }
  static let invalid = EngineFailure("Use the complete public recipient from Security & Privacy and verify its fingerprint.",2)

  init(_ bytes:Data) throws {
    guard bytes.count == 384, let first = bytes.first, first & 128 != 0,
          let last = bytes.last, last & 1 == 1, let fingerprint = try? AppUpdate.checksum(bytes)
      else { throw Self.invalid }
    modulus = bytes
    pin = fingerprint
  }
  init(encoded:String) throws {
    guard encoded.utf8.count == 516, encoded.hasPrefix("am1_"),
          let data = Data(base64Encoded:String(encoded.dropFirst(4))
            .replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/"))
    else { throw Self.invalid }
    try self.init(data)
    guard self.encoded == encoded else { throw Self.invalid }
  }

  /// A person can copy this fixed, non-applying preview to the reporter.
  /// No alias, path, shell syntax, PIN or plan revision comes from a peer.
  func preview(controller:String,reporter:String,notifications:Bool = true) throws -> String {
    guard FleetID.valid(controller),FleetID.valid(reporter),controller != reporter else { throw Self.invalid }
    return "agentmeter manage approve-alerts \(controller) --expected-id \(reporter) --recipient \(encoded) --hours 1" +
      (notifications ? " --notifications" : "")
  }

  func seal(_ data:Data) throws -> Data {
    var output = [UInt8](repeating:0,count:384)
    let ok = modulus.withUnsafeBytes { raw in
      data.withUnsafeBytes { bytes in
        am_guard_seal(raw.bindMemory(to:UInt8.self).baseAddress,raw.count,
                      bytes.bindMemory(to:UInt8.self).baseAddress,bytes.count,&output,384)
      }
    }
    guard ok == 1 else { throw GuardReviewPermit.unavailable }
    return Data(output)
  }
}

/// One recipient at a time. Replacing either the parent Fleet grant or
/// the recipient requires a new explicit start of the single watcher.
struct GuardReviewPermit: Codable, Equatable {
  let actor:String, target:String, parent:String, revision:String, recipient:String
  let issued:Int, expires:Int
  var additional:Int? = nil
  // Older approvals omit this field and never authorize the generic channel.
  var notifications:Bool? = nil
  var scope:GuardOptions { GuardOptions(rawValue:additional ?? 0) }

  static let unavailable = EngineFailure("Private review needs a running watch, a matching recipient and a current, separate administrator approval on this reporter.",2)
  static let requirement = "Use a connected AgentMeter 0.9.5 or newer reporter and an administrator enrollment with separate private review approval."

  func valid(for policy:FleetPolicy) -> Bool {
    guard scope.valid, notifications != false,
          [actor,target,parent,revision].allSatisfy(FleetID.valid), actor != target, target == policy.machineID,
          (1...4_102_444_800).contains(issued), expires > issued, expires-issued <= 86_400,
          policy.enabled != false, let grant = policy.grants[actor],
          grant.role == .administrator, grant.revision == parent, grant.expires >= expires,
          grant.allow.isSuperset(of:[.insights,.aiPrivacy]), recipient.utf8.count == 516,
          recipient.hasPrefix("am1_"), recipient.utf8.allSatisfy({ (65...90).contains($0) ||
            (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }) else { return false }
    return true
  }
  func current(in policy:FleetPolicy,at now:Int) -> Bool {
    policy.privateReview == self && !policy.suspended && issued <= now && now < expires && valid(for:policy)
  }
  func authorized(in policy:FleetPolicy,at now:Int,pin:String) throws -> GuardPublicKey {
    guard current(in:policy,at:now), let key = try? GuardPublicKey(encoded:recipient),
          key.pin == pin else { throw Self.unavailable }
    return key
  }

  static func change(_ options:FleetControlCommand.Options, expected:String?, policy:inout FleetPolicy,
                     actor:String, now:Int) throws -> ObjectMap {
    let prior = policy.privateReview
    let previewRequired = EngineFailure("Preview the change first. Apply with --expected REVISION and confirm the displayed --pin FINGERPRINT.",2)
    guard FleetID.valid(actor), actor != policy.machineID, !options.apply || expected != nil else { throw previewRequired }
    if options.action == "withdraw-alerts" {
      try options.check(1,change:true)
      guard prior?.actor == actor else { throw unavailable }
      policy.privateReview = nil
      return ["controller":actor,"effect":"Withdraw private review. The collector will discard the in-memory watch. Existing Fleet permissions stay unchanged."]
    }
    try options.check(1,Set(["--recipient","--hours","--pin","--expected-id","--notifications"] + GuardOptions.flagNames),change:true)
    let flags = options.values
    let notify = flags["--notifications"] != nil
    if let reporter = flags["--expected-id"], reporter != policy.machineID { throw FleetOperator.changed }
    let scope = GuardOptions(Array(flags.keys))
    guard scope.supportedLocally else {
      throw EngineFailure("Sensitive file access notices require a supported Linux or Windows reporter.",2)
    }
    guard let raw = flags["--recipient"], let hours = Int(flags["--hours"] ?? "1"),
          (1...24).contains(hours), let grant = policy.grants[actor],
          grant.role == .administrator, grant.allow.isSuperset(of:[.insights,.aiPrivacy]),
          grant.expires > now, !policy.suspended else {
      throw EngineFailure("Use a current administrator grant with insights and ai-privacy, a viewer public key and 1 to 24 hours.",2)
    }
    let key = try GuardPublicKey(encoded:raw)
    guard !options.apply || flags["--pin"] == key.pin, flags["--pin"].map({ $0 == key.pin }) != false else {
      throw previewRequired
    }
    // This consistency token is not a credential. The independently
    // compared pin and the watcher's launch arguments remain mandatory.
    // An apply cannot extend the grant beyond the previewed end time.
    let start:Int
    if let expected {
      guard let prefix = expected.split(separator:".",maxSplits:1).first,
            let time = Int(prefix),time >= 1,time <= now,time > now-300 else {
        throw FleetOperator.changed
      }
      start = time
    } else { start = now }
    let end = min(grant.expires,start+hours*3600)
    var fields = ["AgentMeter/alert-approval/1",policy.machineID,policy.revision,actor,grant.revision,
                  key.pin,String(scope.rawValue),String(hours),String(start),String(end)]
    if notify { fields.append("notifications") }
    let revision = String(start) + "." + (try AppUpdate.checksum(Data(fields.joined(separator:"/").utf8)))
    guard expected == nil || expected == revision else { throw FleetOperator.changed }
    // Validate the actual provider with non-sensitive data before saving.
    _ = try key.seal(Data("AgentMeter recipient check v1".utf8))
    let permit = Self(actor:actor,target:policy.machineID,parent:grant.revision,revision:FleetID.make(),
                      recipient:raw,issued:now,expires:end,
                      additional:scope.isEmpty ? nil : scope.rawValue,notifications:notify ? true : nil)
    policy.privateReview = permit
    let notification = notify
      ? " This controller can also check for a generic important reminder without an identity prompt. Omit --notifications from both preview and apply to disable it."
      : " Generic notifications are off."
    return ["controller":actor,"pin":key.pin,"expires":permit.expires,
            "revision":revision,"reviewUntil":min(end,start+300),
            "verify":"Only approve a fingerprint you checked directly in your trusted desktop. The reporter cannot verify who controls a supplied key.",
            "replacesApproval":prior != nil,"scope":scope.description,
            "notifications":notify,
            "launchOptions":GuardOptions.flagNames.filter { flags[$0] != nil },
            "effect":"Allow one viewer to request encrypted notices and coverage. This replaces any earlier viewer. Start the single watcher separately with --private-alerts and the verified fingerprint. No event details can be read by CLI." + notification]
  }
}
