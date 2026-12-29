import Foundation
import AgentMeterCore
#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#endif

/// Local working-directory context, never a destination or file attribution.
/// Each enrollment gets an independent opaque ID. Revoking it drops the map
/// back to the folder even if the same selection is later enabled again.
struct StorageWorkFolder {
  struct Consent:Codable {
    let token:String
    let identity:StorageFolderIdentity
    var valid:Bool {
      UUID(uuidString:token)?.uuidString.lowercased() == token && identity.valid
    }
  }
  struct Selection {
    let path:String
    let alias:String
    let consent:Consent
  }
  static var supported:Bool {
    #if os(macOS) || os(Linux)
    return true
    #else
    return false
    #endif
  }

  /// One metadata check on the local opt-in file per poll. Keep the parsed
  /// selections only for this collector and only while the generation matches.
  private struct Generation:Equatable {
    let file:String
    let volume:UInt64
    let node:UInt64
    let size:Int64
    let seconds:Int
    let nanos:Int
    init?() {
      #if os(macOS) || os(Linux)
      file = StorageFolders.file.path
      var info = stat()
      guard lstat(file,&info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
            info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
            info.st_size > 0, info.st_size <= 512 * 1024 else { return nil }
      volume = UInt64(truncatingIfNeeded:info.st_dev)
      node = UInt64(info.st_ino)
      size = Int64(info.st_size)
      #if os(macOS)
      let modified = info.st_ctimespec
      #else
      let modified = info.st_ctim
      #endif
      seconds = Int(modified.tv_sec)
      nanos = Int(modified.tv_nsec)
      #else
      return nil
      #endif
    }
  }

  private var generation:Generation?
  private var selections = [Selection]()
  private var roots = [UInt8]()
  private var verified = [Int:Bool]()
  private var remaining = 0
  private var budget:UInt64 = 0
  static let maxChecks = 512

  static func labels() -> [String:String] {
    guard supported, let before = Generation(), let settings = try? StorageFolders.workDirectories(),
          before == Generation() else { return [:] }
    return Dictionary(uniqueKeysWithValues:settings.map { ($0.consent.token,$0.alias) })
  }

  /// Validate the root and every ancestor with the same volume and symlink
  /// policy used by folder scans. Stop before listing even the first child.
  static func identity(_ path:String) -> StorageFolderIdentity? {
    var seen = StorageFolderIdentity(volume:0,low:0), scan = AMStorageScan()
    am_storage_walk(path,10,256,1,&seen,{ context, entry in
      guard let context, let entry, entry.pointee.directory != 0 else { return -1 }
      if entry.pointee.depth < 0 { return 1 }
      if entry.pointee.depth == 0 {
        context.assumingMemoryBound(to:StorageFolderIdentity.self).pointee = StorageFolderIdentity(entry.pointee)
      }
      return 0
    }, &scan)
    return scan.status == AM_FOLDER_WALK_OK && seen.valid ? seen : nil
  }

  mutating func refresh(now:Int) {
    guard Self.supported, now > 0, !StorageDevices.isolated,
          home.standardizedFileURL.path == EngineContext.defaultHome.standardizedFileURL.path,
          support.standardizedFileURL.path == EngineContext.location(home).standardizedFileURL.path else {
      self = Self()
      return
    }
    refreshSelections()
  }

  mutating func refreshSelections() {
    guard let current = Generation() else { self = Self(); return }
    if current != generation {
      guard let settings = try? StorageFolders.workDirectories(), Generation() == current else {
        self = Self()
        return
      }
      generation = current
      selections = settings
      roots.removeAll(keepingCapacity:true)
      for folder in settings {
        roots.append(contentsOf:folder.path.utf8)
        roots.append(0)
      }
    }
    verified.removeAll(keepingCapacity:true)
    remaining = roots.isEmpty ? 0 : Self.maxChecks
    budget = 6_000_000
  }

  mutating func match(_ row:ImpactRow) -> String? {
    guard remaining > 0, budget > 0, let pid = Int32(exactly:row.id), pid > 0,
          let parent = Int32(exactly:row.parent), parent >= 0, let born = row.born, born != 0,
          !row.name.isEmpty, row.name.utf8.count <= 128, !row.name.utf8.contains(0) else { return nil }
    remaining -= 1
    let start = DispatchTime.now().uptimeNanoseconds
    defer {
      let elapsed = DispatchTime.now().uptimeNanoseconds &- start
      budget -= min(budget,elapsed)
    }
    var volume:UInt64 = 0
    let index = Int(am_storage_work_root(pid,parent,born,row.name,roots,roots.count,&volume))
    guard selections.indices.contains(index) else { return nil }
    let selected = selections[index]
    guard volume == selected.consent.identity.volume else { return nil }
    if verified[index] == nil {
      verified[index] = Self.identity(selected.path) == selected.consent.identity
    }
    guard verified[index] == true else { return nil }
    return selected.consent.token
  }
}
