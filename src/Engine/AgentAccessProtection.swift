import Foundation
#if os(Windows)
import AgentMeterCore
#endif

/// Only the new hourly request-count buckets pass through here. Directory and
/// file ownership are checked by AgentAccessFiles. Neither storage mode
/// prevents other software running under the same account from reading data.
enum AgentAccessProtection {
  #if os(Windows)
  static let protection = "dpapi"
  #else
  // The desktop and CLI do not share a provisioned Keychain access group.
  static let protection = "owner"
  #endif
  private static let clearLimit = 512
  private static let sealedLimit = 8192

  static func seal(_ bytes:Data,slot:Int,directory:URL) throws -> Data {
    try transform(bytes,slot:slot,directory:directory,sealing:true)
  }

  static func open(_ bytes:Data,slot:Int,directory:URL) throws -> Data {
    try transform(bytes,slot:slot,directory:directory,sealing:false)
  }

  private static func transform(_ bytes:Data,slot:Int,directory:URL,sealing:Bool) throws -> Data {
    guard (0..<AgentAccessJournal.hours).contains(slot), !bytes.isEmpty,
          bytes.count <= (sealing ? clearLimit : sealedLimit), directory.isFileURL,
          try AgentAccessFiles.exists(directory,directory:true) else { throw AgentAccess.unavailable }
    #if os(Windows)
    // An isolated fixture has its own verified root. Never let an environment
    // flag alone disable encryption for a production bucket.
    if !AgentAccess.isFixture(directory) {
      let registered = try AgentAccessFiles.registeredSupport().appendingPathComponent("AgentAccess",isDirectory:true)
      guard directory.standardizedFileURL == registered.standardizedFileURL else { throw AgentAccess.unavailable }
      let capacity = sealing ? sealedLimit : clearLimit
      var output = Data(count:capacity)
      let written = bytes.withUnsafeBytes { source in
        output.withUnsafeMutableBytes { destination in
          let input = source.bindMemory(to:UInt8.self).baseAddress
          let target = destination.bindMemory(to:UInt8.self).baseAddress
          if sealing { return am_access_bucket_seal(Int32(slot),input,source.count,target,capacity) }
          return am_access_bucket_open(Int32(slot),input,source.count,target,capacity)
        }
      }
      // An unavailable Windows profile or rejected ciphertext must never
      // cause an unprotected replacement or an attempt to parse plaintext.
      guard (1...capacity).contains(written) else { throw AgentAccess.unavailable }
      output.count = written
      return output
    }
    #endif
    guard bytes.count <= clearLimit else { throw AgentAccess.unavailable }
    return bytes
  }
}
