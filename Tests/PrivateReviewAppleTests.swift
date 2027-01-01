#if os(macOS) && PRIVATE_REVIEW_APPLE_TESTS && !SWIFT_PACKAGE
import Foundation
import Security
#if canImport(AgentMeterCore)
import AgentMeterCore
#endif

/// Standalone test. Import SharedCore/include/GuardSeal.h as the bridging
/// header and link GuardSeal.o. No Keychain or LocalAuthentication requests.
@main
enum PrivateReviewAppleTests {
  private enum Failure:Error { case expectedRejection, invalidOutput }

  private static func require(_ value:Bool) throws {
    if !value { throw Failure.invalidOutput }
  }

  private static func refused(_ operation:() throws -> Data) throws {
    do { _ = try operation() } catch { return }
    throw Failure.expectedRejection
  }

  private static func seal(_ message:Data,for pin:Data) throws -> Data {
    var bytes = [UInt8](repeating:0,count:384)
    let success = pin.withUnsafeBytes { publicBytes in
      message.withUnsafeBytes { clear in
        am_guard_seal(publicBytes.bindMemory(to:UInt8.self).baseAddress,pin.count,
                      clear.bindMemory(to:UInt8.self).baseAddress,message.count,&bytes,384)
      }
    }
    guard success == 1 else { throw Failure.invalidOutput }
    return Data(bytes)
  }

  @MainActor
  static func main() throws {
    let auth = "com.apple.LocalAuthentication.UIAgent"
    let system = URL(fileURLWithPath:"/System/Library/Frameworks/LocalAuthentication.framework/Support/coreautha.bundle/Contents/MacOS/coreautha")
    try require(PrivateReviewApple.systemPrompt(auth,executable:system))
    try require(!PrivateReviewApple.systemPrompt(auth,executable:nil))
    try require(!PrivateReviewApple.systemPrompt("com.example.Other",executable:system))
    try require(!PrivateReviewApple.systemPrompt(auth,executable:URL(fileURLWithPath:"/tmp/coreautha")))
    try require(!PrivateReviewApple.awaitingOwner)
    let first = try PrivateReviewApple.syntheticRecipient()
    let second = try PrivateReviewApple.syntheticRecipient()
    try require(first.pin != second.pin)
    for recipient in [first,second] {
      try require(recipient.pin.count == 384 && recipient.pin[0] & 128 != 0 && recipient.pin[383] & 1 == 1)
      for length in [1,64,300] {
        let message = Data((0..<length).map { UInt8(truncatingIfNeeded:$0) })
        let sealed = try seal(message,for:recipient.pin)
        try require(sealed.count == 384)
        try require(try recipient.open(sealed,recipient.pin) == message)
        try refused { try recipient.open(Data(sealed.dropFirst()),recipient.pin) }
        try refused { try recipient.open(sealed + Data([0]),recipient.pin) }
        var damaged = sealed
        damaged[200] ^= 1
        try refused { try recipient.open(damaged,recipient.pin) }
      }
    }
    let message = Data("synthetic alert".utf8)
    let sealed = try seal(message,for:first.pin)
    try refused { try first.open(sealed,second.pin) }
    try refused { try second.open(sealed,second.pin) }
    try refused { try first.open(sealed,Data(first.pin.dropLast())) }
    try refused { try first.open(Data(repeating:0,count:384),first.pin) }
    try refused { try seal(Data(),for:first.pin) }
    try refused { try seal(Data(repeating:1,count:301),for:first.pin) }
    // The native OAEP primitive can accept a larger payload than the alert
    // protocol. Independently check that the recipient enforces the limit.
    guard let overLimit = SecKeyCreateEncryptedData(first.publicKey,.rsaEncryptionOAEPSHA256,
                                                    Data(repeating:1,count:301) as CFData,nil) as Data?
    else { throw Failure.invalidOutput }
    try refused { try first.open(overLimit,first.pin) }
    try refused { try PrivateReviewApple.sessionPublicModulus() }
    print("PASS • Mac private alert recipient and GuardSeal interoperability with two ephemeral keys")
  }
}
#endif
