#if os(macOS) && !SWIFT_PACKAGE
import AppKit
import Foundation
import LocalAuthentication
import Security

/// Only the foreground native application can request an operator review.
/// No authentication result, key reference or reusable approval is returned.
@MainActor
enum PrivateReviewApple {
  static let sessionNotice = "Session only. Restarting AgentMeter or moving to another Mac requires a new public pin on each reporter. Earlier alerts will stay sealed."
  private static var session:ReviewRecipient?
  private static var current:ReviewOperation?

  /// A system authentication panel may take key-window and application focus.
  /// This is a pending challenge only. It can never authorize a reveal.
  static var awaitingOwner:Bool { current?.awaitingOwner == true }

  static func verificationMessage(_ error:Error) -> String? {
    (error as? ReviewError)?.errorDescription
  }

  /// A capability hint for the UI. Each protected operation independently
  /// requires the application's own provisioned data protection access group.
  static var persistentSupported:Bool { ReviewKeychain.accessGroup != nil }

  /// The only entry point that may create a persistent recipient.
  static func enroll() async throws -> Data {
    guard let group = ReviewKeychain.accessGroup else { throw ReviewError.provisioning }
    return try await approved("Set up private alert review on this Mac.") { operation in
      try ReviewKeychain(group:group,operation:operation).enroll()
    }
  }

  /// Only a deliberate choice starts a session. An error on the persistent
  /// path must never change which recipient the reporter is asked to trust.
  static func enrollSession() async throws -> Data {
    let existing = session
    let recipient = try await approved("Set up private alerts for this session only.") { _ in
      if let existing { return existing }
      return try ReviewRecipient.ephemeral()
    }
    session = recipient
    return recipient.modulus
  }

  static func forgetSession() {
    current?.cancel()
    session = nil
  }

  static func sessionPublicModulus() throws -> Data {
    try foreground()
    guard let session else { throw ReviewError.missing }
    return session.modulus
  }

  /// Public-only lookup. No generation, private reference or dialog.
  static func publicModulus() async throws -> Data {
    guard let group = ReviewKeychain.accessGroup else { throw ReviewError.provisioning }
    try foreground()
    guard current == nil else { throw ReviewError.busy }
    let operation = ReviewOperation()
    operation.context.interactionNotAllowed = true
    current = operation
    defer { operation.cancel(); current = nil }
    let pin = try await Task.detached(priority:.userInitiated) {
      try ReviewKeychain(group:group,operation:operation).enrolledPublicPin()
    }.value
    try operation.check()
    try foreground()
    guard let pin else { throw ReviewError.missing }
    return pin
  }

  static func verifyLocal() async throws {
    try await approved("Review private activity on this Mac.") { _ in () }
  }

  static func open(_ ciphertext:Data,modulus:Data) async throws -> Data {
    guard ciphertext.count == 384, ReviewRecipient.valid(modulus) else { throw ReviewError.sealed }
    if let key = session, key.modulus == modulus {
      return try await approved("Open this private alert for the current session.") { _ in
        try key.open(ciphertext,modulus:modulus)
      }
    }
    guard let group = ReviewKeychain.accessGroup else { throw ReviewError.missing }
    return try await approved("Open this private alert on this Mac.") { operation in
      let store = ReviewKeychain(group:group,operation:operation)
      guard try store.publicPin() == modulus, let recipient = try store.privateRecipient() else {
        throw ReviewError.missing
      }
      try operation.check()
      return try recipient.open(ciphertext,modulus:modulus)
    }
  }

  private static func foreground() throws {
    try Task.checkCancellation()
    guard let app = NSApp, app.isActive, !app.isHidden,
          NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
    else { throw ReviewError.foreground }
  }

  /// Another application always ends the challenge. macOS can activate the
  /// system's own authentication UI on the way to or from evaluatePolicy.
  /// Only tolerate that handoff during evaluation. A name alone is insufficient.
  nonisolated static func systemPrompt(_ bundle:String?,executable:URL?) -> Bool {
    guard let executable,executable.isFileURL else { return false }
    let path = executable.standardizedFileURL.path
    switch bundle {
    case "com.apple.LocalAuthentication.UIAgent":
      return path == "/System/Library/Frameworks/LocalAuthentication.framework/Support/coreautha.bundle/Contents/MacOS/coreautha"
    case "com.apple.LocalAuthenticationRemoteService":
      return path == "/System/Library/PrivateFrameworks/LocalAuthenticationUI.framework/Versions/A/XPCServices/LocalAuthenticationRemoteService.xpc/Contents/MacOS/LocalAuthenticationRemoteService"
    case "com.apple.SecurityAgent":
      return path == "/System/Library/Frameworks/Security.framework/Versions/A/MachServices/SecurityAgent.bundle/Contents/MacOS/SecurityAgent"
    default: return false
    }
  }

  /// The callback can arrive before AppKit has restored the sheet. Wait only
  /// for that window, without bringing the app forward or repeating the prompt.
  private static func restoreFocus(_ window:NSWindow,operation:ReviewOperation) async throws {
    let limit = ContinuousClock.now.advanced(by:.seconds(2))
    while true {
      try operation.check()
      try Task.checkCancellation()
      guard !NSApp.isHidden,window.isVisible,!window.isMiniaturized else { throw ReviewError.foreground }
      if NSApp.keyWindow === window,window.occlusionState.contains(.visible),
         NSApp.isActive,NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
        return
      }
      guard ContinuousClock.now < limit else { throw ReviewError.foreground }
      try await Task.sleep(for:.milliseconds(25))
    }
  }

  /// A fresh LAContext per check. Nothing uses the key until macOS reports
  /// success and the original sheet owns the foreground again.
  private static func approved<T:Sendable>(_ reason:String,
                                           action:@escaping @Sendable (ReviewOperation) throws -> T) async throws -> T {
    try foreground()
    guard current == nil else { throw ReviewError.busy }
    guard let window = NSApp.keyWindow,window.isVisible,!window.isMiniaturized else { throw ReviewError.foreground }
    let operation = ReviewOperation()
    current = operation
    let app = NotificationCenter.default, workspace = NSWorkspace.shared.notificationCenter
    let listeners:[(NotificationCenter,Notification.Name)] = [
      (app,NSApplication.didHideNotification),(workspace,NSWorkspace.screensDidSleepNotification),
      (workspace,NSWorkspace.willSleepNotification),(workspace,NSWorkspace.sessionDidResignActiveNotification)
    ]
    var tokens = listeners.map { center,name in
      (center,center.addObserver(forName:name,object:nil,queue:nil) { _ in operation.cancel() })
    }
    tokens.append((app,app.addObserver(forName:NSApplication.didResignActiveNotification,object:nil,queue:nil) { _ in
      if !operation.awaitingOwner { operation.cancel() }
    }))
    tokens.append((workspace,workspace.addObserver(forName:NSWorkspace.didActivateApplicationNotification,
                                                    object:nil,queue:.main) { event in
      guard let other = event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
        operation.cancel()
        return
      }
      if other.processIdentifier == ProcessInfo.processInfo.processIdentifier { return }
      if operation.awaitingOwner,systemPrompt(other.bundleIdentifier,executable:other.executableURL) { return }
      operation.cancel()
    }))
    defer {
      operation.cancel()
      for (center,token) in tokens { center.removeObserver(token) }
      current = nil
    }
    return try await withTaskCancellationHandler {
      let context = operation.context
      context.touchIDAuthenticationAllowableReuseDuration = 0
      context.localizedReason = reason
      guard context.canEvaluatePolicy(.deviceOwnerAuthentication,error:nil) else {
        throw ReviewError.authentication
      }
      try operation.beginChallenge()
      do {
        guard try await context.evaluatePolicy(.deviceOwnerAuthentication,localizedReason:reason)
        else { throw ReviewError.authentication }
      } catch { throw ReviewError.authentication }
      try await restoreFocus(window,operation:operation)
      try operation.endChallenge()
      // The Keychain can use this operation's fresh authentication only.
      // It must fail rather than initiating another prompt on a worker.
      operation.context.interactionNotAllowed = true
      try foreground()
      let result = try await Task.detached(priority:.userInitiated) {
        try operation.check()
        return try action(operation)
      }.value
      try operation.check()
      try foreground()
      guard NSApp.keyWindow === window else { throw ReviewError.foreground }
      return result
    } onCancel: {
      operation.cancel()
    }
  }
}

private enum ReviewError:LocalizedError {
  case provisioning, authentication, foreground, busy, missing, protection, sealed
  var errorDescription:String? {
    switch self {
    case .provisioning: return "This build lacks the Mac Keychain entitlement for persistent private review."
    case .authentication: return "This Mac could not confirm your identity. The review remains locked."
    case .foreground: return "Bring AgentMeter to the foreground and try again."
    case .busy: return "Finish the current private review first."
    case .missing: return "This alert needs its original recipient. No replacement was created."
    case .protection: return "The Mac could not verify protected access to this recipient."
    case .sealed: return "This alert could not be opened for this recipient."
    }
  }
}

/// Invalidation can arrive on a different queue during an OS operation.
/// Cancellation only denies access. It never serves as authorization.
private final class ReviewOperation:@unchecked Sendable {
  let context = LAContext()
  private let lock = NSLock()
  private var cancelled = false
  private var prompting = false

  var awaitingOwner:Bool {
    lock.lock()
    defer { lock.unlock() }
    return prompting && !cancelled
  }

  func beginChallenge() throws {
    lock.lock()
    defer { lock.unlock() }
    guard !cancelled,!prompting else { throw ReviewError.authentication }
    prompting = true
  }

  func endChallenge() throws {
    lock.lock()
    defer { lock.unlock() }
    guard !cancelled,prompting else { throw ReviewError.authentication }
    prompting = false
  }

  func cancel() {
    lock.lock()
    cancelled = true
    lock.unlock()
    context.invalidate()
  }

  func check() throws {
    lock.lock()
    defer { lock.unlock() }
    if cancelled { throw ReviewError.authentication }
  }
}

/// Immutable OS key reference. The session reference lives only in this
/// process. A persistent reference is fetched anew for each private review.
private final class ReviewRecipient:@unchecked Sendable {
  private let key:SecKey
  let modulus:Data

  static func ephemeral() throws -> ReviewRecipient {
    let attributes:[CFString:Any] = [
      kSecAttrKeyType:kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits:3072,
      // Select the modern SecKey implementation explicitly on macOS.
      // Both keys remain transient and require no keychain access group.
      kSecUseDataProtectionKeychain:true, kSecAttrIsPermanent:false
    ]
    guard let key = SecKeyCreateRandomKey(attributes as CFDictionary,nil) else { throw ReviewError.protection }
    return try ReviewRecipient(key)
  }

  init(_ privateKey:SecKey) throws {
    guard SecKeyGetBlockSize(privateKey) == 384,
          SecKeyIsAlgorithmSupported(privateKey,.decrypt,.rsaEncryptionOAEPSHA256),
          let publicKey = SecKeyCopyPublicKey(privateKey) else { throw ReviewError.protection }
    self.key = privateKey
    self.modulus = try Self.publicModulus(publicKey)
  }

  static func valid(_ bytes:Data) -> Bool {
    guard bytes.count == 384,let first = bytes.first,first & 0x80 != 0,
          let last = bytes.last,last & 1 == 1 else { return false }
    return bytes.contains { $0 != first }
  }

  static func publicModulus(_ publicKey:SecKey) throws -> Data {
    guard let attributes = SecKeyCopyAttributes(publicKey) as? [String:Any],
          attributes[kSecAttrKeyClass as String] as? String == kSecAttrKeyClassPublic as String,
          attributes[kSecAttrKeyType as String] as? String == kSecAttrKeyTypeRSA as String,
          attributes[kSecAttrKeySizeInBits as String] as? Int == 3072,
          let der = SecKeyCopyExternalRepresentation(publicKey,nil) as Data? else { throw ReviewError.protection }
    // Security.framework exports an RSA public key as PKCS #1. Accept only
    // the fixed positive 3072-bit INTEGER and exponent 65537 used by GuardSeal.
    let prefix:[UInt8] = [0x30,0x82,0x01,0x8a,0x02,0x82,0x01,0x81,0x00]
    let exponent:[UInt8] = [0x02,0x03,0x01,0x00,0x01]
    guard der.count == prefix.count + 384 + exponent.count, der.starts(with:prefix),
          der.suffix(exponent.count).elementsEqual(exponent) else { throw ReviewError.protection }
    let value = Data(der.dropFirst(prefix.count).prefix(384))
    guard valid(value) else { throw ReviewError.protection }
    return value
  }

  func open(_ ciphertext:Data,modulus expected:Data) throws -> Data {
    guard ciphertext.count == 384, expected == modulus,
          let clear = SecKeyCreateDecryptedData(key,.rsaEncryptionOAEPSHA256,ciphertext as CFData,nil) as Data?,
          (1...300).contains(clear.count) else { throw ReviewError.sealed }
    return clear
  }
}

/// https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains
/// Developer ID distribution needs an embedded provisioning profile that
/// authorizes the app ID. Never fall back to the file-based login Keychain.
private struct ReviewKeychain {
  let group:String
  let operation:ReviewOperation
  private static let tag = Data("io.github.kit3713.AgentMeter.private-review.rsa3072.v1".utf8)

  static var accessGroup:String? {
    let bundle = "io.github.kit3713.AgentMeter"
    guard Bundle.main.bundleIdentifier == bundle,
          let task = SecTaskCreateFromSelf(nil),
          let id = SecTaskCopyValueForEntitlement(task,"com.apple.application-identifier" as CFString,nil) as? String,
          id.hasSuffix("."+bundle),id.utf8.count == bundle.utf8.count+11,
          id.utf8.prefix(10).allSatisfy({ (48...57).contains($0) || (65...90).contains($0) })
    else { return nil }
    return id
  }

  private var base:[CFString:Any] {
    [kSecUseDataProtectionKeychain:true,kSecUseAuthenticationContext:operation.context,
     kSecAttrAccessGroup:group,kSecAttrSynchronizable:false,kSecAttrApplicationTag:Self.tag]
  }

  private func protection() throws -> SecAccessControl {
    // A software RSA key needs user presence for retrieval of the keychain
    // item. Secure Enclave private-key operations require a different key type.
    guard let acl = SecAccessControlCreateWithFlags(nil,kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                   .userPresence,nil) else { throw ReviewError.protection }
    return acl
  }

  private func record(_ kind:CFString,includeReference:Bool) throws -> [String:Any]? {
    try operation.check()
    var query = base
    query[kSecClass] = kSecClassKey
    query[kSecAttrKeyClass] = kind
    query[kSecReturnAttributes] = true
    if includeReference { query[kSecReturnRef] = true }
    query[kSecMatchLimit] = kSecMatchLimitAll
    var raw:CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary,&raw)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess,let records = raw as? [[String:Any]],records.count == 1,
          let item = records.first else { throw ReviewError.protection }
    if kind == kSecAttrKeyClassPrivate && includeReference {
      guard let acl = item[kSecAttrAccessControl as String] as AnyObject?,
            CFGetTypeID(acl) == SecAccessControlGetTypeID(),
            CFEqual(acl,try protection()) else { throw ReviewError.protection }
    }
    return item
  }

  private func reference(_ kind:CFString) throws -> SecKey? {
    guard let item = try record(kind,includeReference:true) else { return nil }
    guard let ref = item[kSecValueRef as String] as AnyObject?,
          CFGetTypeID(ref) == SecKeyGetTypeID() else { throw ReviewError.protection }
    return (ref as! SecKey)
  }

  /// A partial creation can leave a public item without its private peer.
  /// Only ask the Keychain for the peer's metadata. Both application labels
  /// are assigned by Security.framework from the corresponding public key.
  func enrolledPublicPin() throws -> Data? {
    guard let publicKey = try reference(kSecAttrKeyClassPublic) else { return nil }
    guard let attributes = SecKeyCopyAttributes(publicKey) as? [String:Any],
          let label = attributes[kSecAttrApplicationLabel as String] as? Data, !label.isEmpty,
          let metadata = try record(kSecAttrKeyClassPrivate,includeReference:false),
          metadata[kSecAttrApplicationLabel as String] as? Data == label else { throw ReviewError.missing }
    return try ReviewRecipient.publicModulus(publicKey)
  }

  func publicPin() throws -> Data? {
    guard let key = try reference(kSecAttrKeyClassPublic) else { return nil }
    return try ReviewRecipient.publicModulus(key)
  }

  func privateRecipient() throws -> ReviewRecipient? {
    guard let key = try reference(kSecAttrKeyClassPrivate) else { return nil }
    return try ReviewRecipient(key)
  }

  func enroll() throws -> Data {
    let pin = try publicPin()
    if let existing = try privateRecipient() {
      guard existing.modulus == pin else { throw ReviewError.protection }
      return existing.modulus
    }
    // Never rekey on permission failure, cancellation or a partial record.
    guard pin == nil else { throw ReviewError.missing }
    try operation.check()
    var attributes = base
    attributes[kSecAttrKeyType] = kSecAttrKeyTypeRSA
    attributes[kSecAttrKeySizeInBits] = 3072
    attributes[kSecPublicKeyAttrs] = [kSecAttrIsPermanent:true,
                                      kSecAttrAccessible:kSecAttrAccessibleWhenUnlockedThisDeviceOnly] as [CFString:Any]
    attributes[kSecPrivateKeyAttrs] = [kSecAttrIsPermanent:true,kSecAttrAccessControl:try protection(),
                                       kSecAttrIsExtractable:false] as [CFString:Any]
    guard let created = SecKeyCreateRandomKey(attributes as CFDictionary,nil),
          let publicKey = SecKeyCopyPublicKey(created) else { throw ReviewError.protection }
    let expected = try ReviewRecipient.publicModulus(publicKey)
    guard try publicPin() == expected, try privateRecipient()?.modulus == expected else {
      throw ReviewError.protection
    }
    return expected
  }
}

#if PRIVATE_REVIEW_APPLE_TESTS
extension PrivateReviewApple {
  /// Exposes only freshly generated test keys through a narrow closure, never
  /// a production reference or a path to the real Keychain.
  static func syntheticRecipient() throws -> (pin:Data,open:(Data,Data)throws -> Data,publicKey:SecKey) {
    let ephemeral = try ReviewRecipient.ephemeral()
    return (ephemeral.modulus,{ try ephemeral.open($0,modulus:$1) },try ephemeral.syntheticPublicKey())
  }
}

private extension ReviewRecipient {
  func syntheticPublicKey() throws -> SecKey {
    guard let value = SecKeyCopyPublicKey(key) else { throw ReviewError.protection }
    return value
  }
}
#endif
#endif
