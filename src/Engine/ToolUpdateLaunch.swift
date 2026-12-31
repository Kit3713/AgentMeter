import Dispatch
import Foundation

extension ToolUpdate {
  /// A successful spawn can still mean the package manager immediately
  /// rejected its arguments, the installation or the available release.
  /// Keep the existing one-use review. Never stop a running updater.
  static func request(_ run: (@escaping @Sendable (Int32) -> Void) throws -> Void) throws {
    let result = LaunchResult()
    do { try run { status in result.finish(status) } }
    catch { throw unavailable }
    if result.failedPromptly() {
      throw EngineFailure("The updater exited unsuccessfully. Recheck the installed version and its update channel.",2)
    }
  }

  /// The callback may outlive this request. Only the numeric exit status
  /// reaches the observer. Do not retain the process or any console text.
  private final class LaunchResult: @unchecked Sendable {
    private let finished = DispatchSemaphore(value:0)
    private let lock = NSLock()
    private var status:Int32?

    func finish(_ value:Int32) {
      lock.lock()
      defer { lock.unlock() }
      guard status == nil else { return }
      status = value
      finished.signal()
    }

    func failedPromptly() -> Bool {
      guard finished.wait(timeout:.now() + .milliseconds(250)) == .success else { return false }
      lock.lock()
      defer { lock.unlock() }
      return status != 0
    }
  }
}
