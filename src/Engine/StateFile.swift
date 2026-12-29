import Foundation
#if os(Windows)
import WinSDK
#endif

/// Replace a complete local snapshot. Callers still own their existing
/// writer lease, identity checks, permissions and size limits.
enum StateFile {
  enum Move { case published, busy, failed }

  /// Windows can briefly deny a rename while a reader has a handle open.
  /// Stage once. Retry the move only, for at most 515 ms of backoff.
  /// A permanent failure leaves the prior file available.
  static func publish(_ data:Data,to url:URL,
                      pause:(Double) -> Void = { Thread.sleep(forTimeInterval:$0) },
                      move:(URL,URL) -> Move) throws {
    let parent = url.deletingLastPathComponent()
    let staged = parent.appendingPathComponent(".am-state-" + UUID().uuidString + ".tmp")
    try data.write(to:staged,options:.withoutOverwriting)
    var published = false
    defer { if !published { try? FileManager.default.removeItem(at:staged) } }
    for delay in [0,5,10,20,40,80,120,120,120] {
      if delay > 0 { pause(Double(delay)/1000) }
      switch move(staged,url) {
      case .published: published = true; return
      case .busy: continue
      case .failed: throw EngineFailure("Could not save the local file. Check permissions and available space.",2)
      }
    }
    throw EngineFailure("The local file is still in use or not writable. Check access and retry.",2)
  }

  static func replace(_ data:Data,to url:URL) throws {
    #if os(Windows)
    try publish(data,to:url,move:windowsMove)
    #else
    try data.write(to:url,options:.atomic)
    #endif
  }

  #if os(Windows)
  private static func windowsMove(_ staged:URL,_ destination:URL) -> Move {
    // Same-directory rename only. Never delete a destination as a fallback,
    // copy across volumes or schedule a future move at system restart.
    func failure(_ status:DWORD) -> Move {
      switch status {
      case DWORD(ERROR_SHARING_VIOLATION), DWORD(ERROR_LOCK_VIOLATION),
           DWORD(ERROR_ACCESS_DENIED), DWORD(ERROR_USER_MAPPED_FILE): return .busy
      default: return .failed
      }
    }
    return staged.path.withCString(encodedAs:UTF16.self) { source in
      destination.path.withCString(encodedAs:UTF16.self) { target in
        let attrs = GetFileAttributesW(target)
        if attrs == DWORD.max {
          let code = GetLastError()
          if code != DWORD(ERROR_FILE_NOT_FOUND) { return failure(code) }
        } else if attrs & DWORD(FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT |
                                FILE_ATTRIBUTE_DEVICE | FILE_ATTRIBUTE_READONLY) != 0 {
          return .failed
        }
        if MoveFileExW(source,target,DWORD(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
          return .published
        }
        return failure(GetLastError())
      }
    }
  }
  #endif
}
