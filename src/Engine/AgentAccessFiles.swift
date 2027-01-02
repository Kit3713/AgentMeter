import Foundation
#if os(Windows)
import WinSDK
import AgentMeterCore
#elseif os(Linux)
import Glibc
#else
import Darwin
#endif

/// Policy lives in the registered OS account, not a caller-selected HOME,
/// XDG, CLI profile, workspace or reports folder. Atomic replacements occur
/// in the same private directory. No chmod of existing files or ancestors.
enum AgentAccessFiles {
  static func registeredSupport() throws -> URL {
    #if os(Windows)
    var path = [UInt16](repeating:0,count:32768)
    let end = path.withUnsafeMutableBufferPointer { am_access_local_data($0.baseAddress,$0.count) }
    guard end > 0, end < path.count, path[end] == 0 else { throw AgentAccess.unavailable }
    return URL(fileURLWithPath:String(decoding:path[..<end],as:UTF16.self),isDirectory:true)
      .appendingPathComponent("AgentMeter/AgentMeterDesktop",isDirectory:true)
    #else
    var record = passwd(), result:UnsafeMutablePointer<passwd>?
    var buffer = [CChar](repeating:0,count:65_536)
    let home = try buffer.withUnsafeMutableBufferPointer { bytes -> String in
      guard let address = bytes.baseAddress,
            getpwuid_r(geteuid(),&record,address,bytes.count,&result) == 0,
            result != nil, let directory = record.pw_dir,
            let home = String(validatingUTF8:directory), home.hasPrefix("/"),home != "/" else {
        throw AgentAccess.unavailable
      }
      return home
    }
    return EngineContext.location(URL(fileURLWithPath:home,isDirectory:true))
    #endif
  }

  /// Distinguish missing from unreadable. A dangling link, shared file,
  /// device or non-directory parent is never equivalent to a fresh install.
  static func exists(_ url:URL,directory:Bool = false,privateMode:Bool = true) throws -> Bool {
    #if os(Windows)
    let attrs = url.path.withCString(encodedAs:UTF16.self) { GetFileAttributesW($0) }
    if attrs == DWORD.max {
      let error = GetLastError()
      guard error == DWORD(ERROR_FILE_NOT_FOUND) || error == DWORD(ERROR_PATH_NOT_FOUND) else {
        throw AgentAccess.unavailable
      }
      return false
    }
    _ = try AppUpdateFiles.identity(url,directory:directory)
    #else
    var info = stat()
    if lstat(url.path,&info) != 0 {
      guard errno == ENOENT else { throw AgentAccess.unavailable }
      return false
    }
    guard info.st_uid == geteuid(), info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
          directory || info.st_nlink == 1, !privateMode || info.st_mode & 0o077 == 0 else {
      throw AgentAccess.unavailable
    }
    #endif
    return true
  }

  static func ensure(_ directory:URL) throws {
    let support = directory.deletingLastPathComponent()
    if try !exists(support,directory:true,privateMode:false) { try IndexDatabase.ensureDirectory(support) }
    guard try exists(support,directory:true,privateMode:false) else { throw AgentAccess.unavailable }
    #if os(Windows)
    if try !exists(directory,directory:true) {
      try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false)
    }
    #else
    guard mkdir(directory.path,0o700) == 0 || errno == EEXIST else { throw AgentAccess.unavailable }
    #endif
    guard try exists(directory,directory:true) else { throw AgentAccess.unavailable }
  }

  static func read(_ url:URL,limit:Int) throws -> Data {
    #if os(Windows)
    let before = try AppUpdateFiles.identity(url)
    let file = try FileHandle(forReadingFrom:url)
    defer { try? file.close() }
    guard let data = try file.read(upToCount:limit+1), !data.isEmpty, data.count <= limit,
          try AppUpdateFiles.identity(url) == before else { throw AgentAccess.unavailable }
    #else
    let fd = open(url.path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw AgentAccess.unavailable }
    let file = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
    defer { try? file.close() }
    var info = stat()
    guard fstat(fd,&info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFREG,
          info.st_nlink == 1, info.st_mode & 0o077 == 0, info.st_size > 0, info.st_size <= limit,
          let data = try file.read(upToCount:limit+1), data.count == info.st_size else {
      throw AgentAccess.unavailable
    }
    #endif
    return data
  }

  static func replace(_ bytes:Data,at target:URL) throws {
    _ = try exists(target)
    #if os(Windows)
    try StateFile.replace(bytes,to:target)
    #else
    let temp = target.deletingLastPathComponent().appendingPathComponent(".access-" + UUID().uuidString)
    let fd = open(temp.path,O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC,0o600)
    guard fd >= 0 else { throw AgentAccess.unavailable }
    let file = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
    var moved = false
    defer { if !moved { try? file.close(); _ = unlink(temp.path) } }
    try file.write(contentsOf:bytes)
    try file.close()
    guard rename(temp.path,target.path) == 0 else { throw AgentAccess.unavailable }
    moved = true
    #endif
  }

  static func locked<T>(in directory:URL,_ operation:() throws -> T) throws -> T {
    let base = directory.appendingPathComponent("writer")
    let lease = base.appendingPathExtension("lock")
    if try !exists(lease) {
      #if !os(Windows)
      // SQLite otherwise uses the calling process's umask for the empty
      // coordination file. Do not change that process-wide setting.
      let fd = open(lease.path,O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW,0o600)
      if fd >= 0 { close(fd) }
      guard try exists(lease) else { throw AgentAccess.unavailable }
      #endif
    }
    return try IndexLease.withLock(base,waitMilliseconds:300,operation)
  }
}
