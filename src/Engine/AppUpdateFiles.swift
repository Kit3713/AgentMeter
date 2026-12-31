import Foundation
#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#elseif os(Windows)
import WinSDK
#endif

/// Addresses are derived from a validated UUID and a release asset name.
/// The history contains no paths and a directory listing never issues a grant.
struct AppUpdateFiles {
  struct Stamp:Codable,Equatable {
    let folder:String, package:String, length:Int, modified:Int
    let application:String?, inventory:String?
  }
  let root:URL, folder:URL, package:URL, app:URL?
  var destination:URL { app ?? package }

  init(root:URL,id:String,asset:String,target:AppUpdate.Target) {
    self.root = root
    folder = root.appendingPathComponent("updates",isDirectory:true).appendingPathComponent(id,isDirectory:true)
    package = folder.appendingPathComponent(asset)
    app = target.unpacked ? folder.appendingPathComponent("AgentMeter.app",isDirectory:true) : nil
  }

  /// Foundation's file number can be unavailable on Windows. Inspect the
  /// object itself, reject reparse points and require a single link for files.
  static func identity(_ url:URL,directory:Bool = false) throws -> String {
    #if os(Windows)
    let handle = url.path.withCString(encodedAs:UTF16.self) {
      CreateFileW($0,0,DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),nil,
                  DWORD(OPEN_EXISTING),DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT),nil)
    }
    guard let handle, handle != INVALID_HANDLE_VALUE else { throw AppUpdate.integrity }
    defer { CloseHandle(handle) }
    var info = BY_HANDLE_FILE_INFORMATION()
    guard GetFileInformationByHandle(handle,&info),
          info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_OFFLINE | FILE_ATTRIBUTE_DEVICE) == 0,
          (info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0) == directory,
          directory || info.nNumberOfLinks == 1, info.nFileIndexHigh != 0 || info.nFileIndexLow != 0 else {
      throw AppUpdate.integrity
    }
    return "\(info.dwVolumeSerialNumber):\(info.nFileIndexHigh):\(info.nFileIndexLow)"
    #else
    var info = stat()
    guard lstat(url.path,&info) == 0, info.st_uid == geteuid(),
          info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG), directory || info.st_nlink == 1 else {
      throw AppUpdate.integrity
    }
    return "\(info.st_dev):\(info.st_ino)"
    #endif
  }

  private func directoryID() throws -> String {
    _ = try Self.identity(root,directory:true)
    _ = try Self.identity(folder.deletingLastPathComponent(),directory:true)
    return try Self.identity(folder,directory:true)
  }

  /// Routine activity listing uses metadata only. Always read the actual
  /// bytes on confirmation, including every file in an extracted Mac app.
  func inspect(_ stamp:Stamp) throws {
    guard try directoryID() == stamp.folder, try Self.identity(package) == stamp.package,
          let info = IndexMetadata(package.path), info.kind == .file,
          info.length == stamp.length, info.mtime == stamp.modified else { throw AppUpdate.integrity }
    if let app, IndexMetadata(app.path) != nil {
      guard try Self.identity(app,directory:true) == stamp.application else { throw AppUpdate.integrity }
    }
  }

  func snapshot(digest:String) throws -> Stamp {
    let directory = try directoryID()
    let file = try Self.identity(package)
    guard let info = IndexMetadata(package.path), try AppUpdate.checksum(package) == digest,
          try Self.identity(package) == file, IndexMetadata(package.path) == info else { throw AppUpdate.integrity }
    let appID = try app.map { try Self.identity($0,directory:true) }
    let inventory = try app.map { try contents($0).digest }
    return Stamp(folder:directory,package:file,length:info.length,modified:info.mtime,
                 application:appID,inventory:inventory)
  }

  private struct Node {
    let url:URL, directory:Bool, identity:String
  }
  private func contents(_ app:URL) throws -> (nodes:[Node],digest:String) {
    var nodes = [Node](), rows = ["AgentMeter.app"], bytes = 0, failed = false
    guard let walk = fm.enumerator(at:app,includingPropertiesForKeys:nil,options:[],errorHandler:{ _,_ in
      failed = true
      return false
    }) else { throw AppUpdate.integrity }
    for case let child as URL in walk {
      let name = child.lastPathComponent
      guard nodes.count < 128, name.utf8.count <= 255,
            name.range(of:#"\A[A-Za-z0-9._-]+\z"#,options:.regularExpression) != nil,
            let info = IndexMetadata(child.path), info.kind != .ignored else { throw AppUpdate.integrity }
      let dir = info.kind == .directory
      let physical = try Self.identity(child,directory:dir)
      var hash = "directory"
      if !dir {
        guard (0...AppUpdate.maximum).contains(info.length) else { throw AppUpdate.integrity }
        bytes += info.length
        guard bytes <= AppUpdate.maximum*2 else { throw AppUpdate.integrity }
        hash = info.length == 0 ? "empty" : try AppUpdate.checksum(child)
      }
      nodes.append(Node(url:child,directory:dir,identity:physical))
      rows.append("\(child.path.dropFirst(app.path.count)) \(physical) \(hash)")
    }
    guard !failed else { throw AppUpdate.integrity }
    return (nodes,try AppUpdate.checksum(Data(rows.sorted().joined(separator:"\n").utf8)))
  }

  var inUse:Bool {
    var locations = [Bundle.main.executableURL]
    #if os(Linux)
    if let image = ProcessInfo.processInfo.environment["APPIMAGE"] { locations.append(URL(fileURLWithPath:image)) }
    #endif
    let prefix = folder.standardizedFileURL.resolvingSymlinksInPath().path + "/"
    return locations.compactMap { $0 }.contains { $0.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(prefix) }
  }

  /// Remove individual verified leaves and empty directories only. Moved
  /// apps, additional files in the staging folder and unrelated paths survive.
  func remove(_ stamp:Stamp,digest:String) throws {
    try inspect(stamp)
    guard !inUse, try AppUpdate.checksum(package) == digest else { throw AppUpdate.integrity }
    if let app, IndexMetadata(app.path) != nil {
      let inventory = try contents(app)
      guard inventory.digest == stamp.inventory, let appID = stamp.application else { throw AppUpdate.integrity }
      for node in inventory.nodes.reversed() {
        guard try directoryID() == stamp.folder, try Self.identity(app,directory:true) == appID else {
          throw AppUpdate.integrity
        }
        try Self.remove(node.url,id:node.identity,directory:node.directory)
      }
      try Self.remove(app,id:appID,directory:true)
    }
    try inspect(stamp)
    try Self.remove(package,id:stamp.package,directory:false)
    try? Self.remove(folder,id:stamp.folder,directory:true)
  }

  private static func remove(_ item:URL,id:String,directory:Bool) throws {
    guard try identity(item,directory:directory) == id else { throw AppUpdate.integrity }
    #if os(Windows)
    let removed = item.path.withCString(encodedAs:UTF16.self) { directory ? RemoveDirectoryW($0) : DeleteFileW($0) }
    #else
    let removed = (directory ? rmdir(item.path) : unlink(item.path)) == 0
    #endif
    guard removed else {
      throw EngineFailure("Could not remove the saved download. Close any app using it and check its permissions.",2)
    }
  }
}
