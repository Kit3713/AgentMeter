import Foundation

/// One foreground disk check per engine. A late cancellation must not
/// affect the next request or return a partially captured sample.
final class StorageAuditGate: @unchecked Sendable {
  private let lock = NSLock()
  private var active = false
  private var stopped = false

  func begin() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard !active else { return false }
    active = true
    stopped = false
    return true
  }
  func cancel() -> Int32 {
    lock.lock()
    defer { lock.unlock() }
    guard active else { return 0 }
    stopped = true
    return 1
  }
  func cancelled(finish:Bool = false) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if finish { active = false }
    return stopped || Task.isCancelled
  }
}
