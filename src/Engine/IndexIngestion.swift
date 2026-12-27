import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif
#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#endif

/// The CLI and the Qt host share this bounded importer. A second writer never
/// advances the same file cursors concurrently. Cached reads remain available.
enum UsageIndex {
  /// Scope to one live reader. Cache only successfully completed JSONL file
  /// metadata and sorted directory entries. Re-stat on every poll, including
  /// files in an unchanged directory. Never retain event bodies.
  final class Cache {
    fileprivate let lock = NSLock()
    fileprivate var version:Int?
    fileprivate var rootKey:Int?
    fileprivate var database:URL?
    fileprivate var entries = [String:IndexMetadata]()
    private var folders = [String:(info:IndexMetadata, names:[String])]()
    private var nextSweep = 0.0
    private var used = 0
    private var names = 0
    private let maxBytes = 4 * 1024 * 1024

    fileprivate func start(url:URL, generation:Int, scope:Int) {
      let uptime = ProcessInfo.processInfo.systemUptime
      if version != generation || rootKey != scope || database != url || uptime >= nextSweep {
        entries.removeAll()
        folders.removeAll()
        used = 0
        names = 0
        nextSweep = uptime + 60
        database = url
        rootKey = scope
      }
      // Mark invalid until the importer successfully commits every chunk.
      version = nil
    }

    fileprivate func remember(_ path:String, _ info:IndexMetadata) {
      let bytes = path.utf8.count
      guard entries.count < 16384, used + bytes <= maxBytes else { return }
      if entries.updateValue(info,forKey:path) == nil { used += bytes }
    }

    fileprivate func children(_ path:String, _ info:IndexMetadata) -> [String]? {
      guard let prior = folders[path], prior.info == info else { return nil }
      return prior.names
    }

    fileprivate func remember(_ path:String, _ info:IndexMetadata, _ children:[String]) {
      guard folders.count < 1024, names + children.count <= 32768 else { return }
      let bytes = children.reduce(path.utf8.count) { $0 + $1.utf8.count }
      guard used + bytes <= maxBytes else { return }
      if let old = folders[path] {
        used -= old.names.reduce(path.utf8.count) { $0 + $1.utf8.count }
        names -= old.names.count
      }
      folders[path] = (info,children)
      used += bytes
      names += children.count
    }
  }

  static func update(now:Int, budgetMS:Int = 1000, url:URL = Archive.file, localOnly:Bool = false,
                     samples:[Load] = [], roots:[Int:[URL]]? = nil, cache:Cache? = nil) throws -> IndexResult {
    guard (0...600_000).contains(budgetMS) else { throw EngineFailure("Invalid index time budget.") }
    try IndexDatabase.ensureDirectory(url.deletingLastPathComponent())
    do {
      return try IndexLease.withWriter(url) {
        let db = try Archive(write:true,url:url,resolveSessions:false)
        return try update(db,now:now,budgetMS:budgetMS,localOnly:localOnly,samples:samples,roots:roots,cache:cache)
      }
    } catch IndexDatabase.Failure.busy {
      let reader = try Archive(url:url,resolveSessions:false)
      return IndexResult(now:now,generation:try reader.generation(),localOnly:localOnly,busy:true)
    }
  }
  static func update(_ db:Archive, now:Int, budgetMS:Int = 1000, localOnly:Bool = false,
                     samples:[Load] = [], roots:[Int:[URL]]? = nil, cache:Cache? = nil) throws -> IndexResult {
    cache?.lock.lock()
    defer { cache?.lock.unlock() }
    let scan = try IndexScan(db,now:now,budgetMS:budgetMS,localOnly:localOnly,roots:roots,cache:cache)
    let result = try scan.run(samples:samples)
    cache?.version = result.generation
    return result
  }
}

fileprivate struct IndexMetadata: Equatable {
  enum Kind { case file, directory, ignored }
  var kind:Kind
  var length: Int
  var mtime: Int
  var inode: Int

  init?(_ path:String) {
    #if os(macOS) || os(Linux)
    var info = stat()
    guard lstat(path,&info) == 0 else { return nil }
    switch info.st_mode & S_IFMT {
    case S_IFREG: kind = .file
    case S_IFDIR: kind = .directory
    default: kind = .ignored
    }
    length = Int(clamping:info.st_size)
    inode = Int(truncatingIfNeeded:info.st_ino)
    #if os(macOS)
    let time = info.st_mtimespec
    #else
    let time = info.st_mtim
    #endif
    mtime = Int(time.tv_sec) &* 1_000_000_000 &+ Int(time.tv_nsec)
    #else
    guard let attrs = try? fm.attributesOfItem(atPath:path),
          let type = attrs[.type] as? FileAttributeType else { return nil }
    switch type {
    case .typeRegular: kind = .file
    case .typeDirectory: kind = .directory
    default: kind = .ignored
    }
    let size = attrs[.size] as? NSNumber, modified = attrs[.modificationDate] as? Date
    if kind == .file && (size == nil || modified == nil) { return nil }
    length = size?.intValue ?? 0
    inode = (attrs[.systemFileNumber] as? NSNumber)?.intValue ?? 0
    mtime = Int(exactly:((modified?.timeIntervalSince1970 ?? 0) * 1_000_000_000).rounded()) ?? 0
    #endif
  }
}

private final class IndexScan {
  private let db:Archive
  private let lookup:OpaquePointer
  private let deadline:TimeInterval
  private let folders:[(profile:Int, root:URL)]
  private let signature:Int
  private let cache:UsageIndex.Cache?
  private var bookmark:IndexBookmark?
  private var result:IndexResult
  private var h = History()
  private var changes = [String:Int]()
  private var visited = 0
  private var bytesSinceCommit = 0
  private var writePending = false

  init(_ archive:Archive, now:Int, budgetMS:Int, localOnly:Bool, roots:[Int:[URL]]?, cache:UsageIndex.Cache?) throws {
    db = archive
    self.cache = cache
    result = IndexResult(now:now,localOnly:localOnly)
    deadline = budgetMS == 0 ? .infinity : ProcessInfo.processInfo.systemUptime + Double(budgetMS)/1000
    let profiles = sources
    var list = [(Int,URL)](), seen = Set<String>()
    for i in profiles.indices where profiles[i].enabled && (!localOnly || profiles[i].kind == 6) {
      let paths = roots.map { $0[i] ?? [] } ?? profiles[i].folders
      for root in paths {
        let folder = root.standardizedFileURL
        let key = folder.path
        // Both built-in Antigravity profiles consume one database.
        guard seen.insert(key).inserted, archive.profileID(i) != nil else { continue }
        list.append((i,folder))
      }
    }
    folders = list
    signature = LogReader.fingerprint(list.map { "\(profiles[$0.0].kind)|\(profiles[$0.0].key)|\($0.1.path)" }
      .joined(separator:"\u{0}").utf8)
    lookup = try archive.prepare("SELECT pos FROM cursors WHERE key=?")
    h.tick(now)
  }

  deinit { sqlite3_finalize(lookup) }

  private func cursor(_ key:String) throws -> Int? {
    if let value = changes[key] { return value }
    try db.check(db.bind(lookup,1,key))
    var value:Int?
    try db.rows(lookup) { value = db.int($0,0) }
    return value
  }

  private func set(_ key:String, _ value:Int) throws {
    if try cursor(key) != value { changes[key] = value }
  }

  private func flush(samples:[Load] = [], final:Bool = false) throws {
    try db.run("COMMIT")
    var state = result
    if !final { state.exhausted = true }
    try db.save(h.pending,changes:changes,samples:samples,names:h.renamed,timings:h.timings,
                toolCalls:h.toolCalls,helperLinks:h.helperLinks,labEvents:h.labEvents,turns:h.turns,
                quotas:h.quotas.values.flatMap { $0 },index:state)
    result.events += db.inserted
    changes.removeAll(keepingCapacity:true)
    h = History()
    h.tick(result.now)
    bytesSinceCommit = 0
    writePending = false
    if !final { try db.run("BEGIN") }
  }

  func run(samples:[Load]) throws -> IndexResult {
    // One cursor snapshot per batch avoids acquiring and releasing SQLite's
    // read lock for every metadata comparison on a large unchanged tree.
    try db.run("BEGIN")
    defer { if sqlite3_get_autocommit(db.db) == 0 { try? db.run("ROLLBACK") } }
    try cache?.start(url:db.url,generation:db.generation(),scope:signature)
    try db.rows("SELECT bookmark FROM index_scan WHERE scope=\(result.localOnly ? 1 : 0)") { row in
      if let saved = try? JSONDecoder().decode(IndexBookmark.self,from:Data(db.string(row,0).utf8)),
         saved.roots == signature, folders.indices.contains(saved.root) {
        bookmark = saved
        result.unreadable = saved.unreadable
        result.unfinished = saved.unfinished
        result.oversized = saved.oversized
        result.offline = saved.offline ?? 0
      }
    }
    for i in folders.indices where i >= (bookmark?.root ?? 0) {
      let directory = folders[i].root
      let folder = directory.path
      // An absent default source is normal. Keep previous usage visible when
      // an indexed profile goes offline and mark its current coverage partial.
      guard let metadata = IndexMetadata(folder) else {
        let index = folders[i].profile
        if let id = db.profileID(index),
           !folders.contains(where:{ $0.profile == index && fm.fileExists(atPath:$0.root.path) }),
           try db.scalar("SELECT 1 FROM events WHERE src=\(id) LIMIT 1") != nil {
          result.offline += 1
        }
        continue
      }
      guard metadata.kind == .directory else { result.unreadable += 1; continue }
      if folders[..<i].contains(where:{ folder.hasPrefix($0.root.path + "/") }) { continue }
      try walk(folder,info:metadata,root:i,path:[])
      if result.exhausted { break }
    }
    if !result.exhausted { result.resume = nil }
    try flush(samples:samples,final:true)
    result.generation = try db.generation()
    return result
  }

  /// Sorted siblings give a stable resume point across process restarts.
  /// Never follow a directory symlink into another profile.
  private func walk(_ directory:String, info:IndexMetadata, root:Int, path:[String]) throws {
    guard path.count < 128 else { result.unreadable += 1; return }
    let names:[String]
    if let cached = cache?.children(directory,info) {
      names = cached
    } else {
      let folder = URL(fileURLWithPath:directory,isDirectory:true)
      guard let entries = try? fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:[],options:.skipsHiddenFiles)
      else { result.unreadable += 1; return }
      names = entries.map(\.lastPathComponent).sorted()
      cache?.remember(directory,info,names)
    }
    let profile = folders[root].profile, kind = sources[profile].kind
    let database = [2,3].contains(kind)
    let prefix = directory.hasSuffix("/") ? directory : directory+"/"
    for name in names {
      if let saved = bookmark, saved.root == root {
        let item = path + [name]
        if item.lexicographicallyPrecedes(saved.path), !saved.path.starts(with:item) { continue }
      }
      // One non-following stat supplies both file type and cursor metadata.
      let full = prefix + name
      guard let node = IndexMetadata(full) else { result.unreadable += 1; continue }
      if node.kind == .directory {
        if folders[..<root].contains(where:{ full == $0.root.path }) { continue }
        try walk(full,info:node,root:root,path:path+[name])
        if result.exhausted { return }
        continue
      }
      guard node.kind == .file, name.hasSuffix(database ? ".db" : ".jsonl"),
            kind != 4 || name == "updates.jsonl" else { continue }
      let prior = result
      var more = false
      repeat {
        let timedOut = visited > 0 && ProcessInfo.processInfo.systemUptime >= deadline
        if timedOut || writePending {
          result.resume = IndexBookmark(roots:signature,root:root,path:path+[name],unfinished:result.unfinished,
                                        unreadable:result.unreadable,oversized:result.oversized,offline:result.offline)
          if timedOut {
            result.exhausted = true
            return
          }
          try flush()
        }
        visited += 1
        if !more { result.files += 1 }
        if !database && !more && cache?.entries[full] == node { break }
        guard let metadata = more ? IndexMetadata(full) : node, metadata.kind == .file else {
          result.unreadable += 1
          break
        }
        let file = URL(fileURLWithPath:full,isDirectory:false)
        if database { more = try readDatabase(file,profile:profile,info:metadata) }
        else { more = try readLog(file,profile:profile,info:metadata) }
        if !database && !more && result.unreadable == prior.unreadable &&
            result.unfinished == prior.unfinished && result.oversized == prior.oversized {
          cache?.remember(full,metadata)
        }
        writePending = h.pending.count + h.turns.count + h.labEvents.count >= 2000 ||
          changes.count >= 500 || bytesSinceCommit >= 4 * 1024 * 1024
      } while more
    }
  }

  private func readLog(_ file:URL, profile:Int, info:IndexMetadata) throws -> Bool {
    let path = file.path, kind = sources[profile].kind
    let key = "j\(kind):" + path
    let helper = kind == 1 && file.pathComponents.contains("subagents")
    let primary = helper ? "helper1:"+path : key
    let old = try cursor(primary)
    let inode = try cursor("inode:"+path)
    let owner = try cursor("owner:"+path)
    guard let source = db.profileID(profile) else { return false }
    let rotated = (inode != nil && inode != info.inode) || (owner != nil && owner != source)
    let start = rotated ? 0 : max(0,old ?? 0)
    let priorSkips = rotated ? 0 : try cursor("oversized:"+path) ?? 0
    let skipping = try !rotated && cursor("discard:"+path) == 1
    if !rotated, old != nil, try cursor("mtime:"+path) == info.mtime,
       try start == info.length || cursor("partial:"+path) == info.length {
      if start < info.length || skipping { result.unfinished += 1 }
      result.oversized += priorSkips
      return false
    }
    let reader = LogReader(h)
    reader.offsets[path] = UInt64(start)
    if start > 0 { reader.checkpoints[path] = try cursor("check:"+path) }
    if skipping { reader.discarding.insert(path) }
    if kind == 0 { try reader.resumeResponse(file,profile,from:db) }
    guard let progress = reader.readProgress(file,kind == 1,profile:profile,recoverHeader:owner == nil) else {
      result.unreadable += 1
      return false
    }
    let position = Int(clamping:reader.offsets[path] ?? 0)
    let more = reader.more.contains(path)
    let delta = max(0,position - Int(clamping:progress.start))
    guard !more || delta > 0 else { result.unreadable += 1; return false }
    result.bytes += delta
    bytesSinceCommit += delta
    try set(key,position)
    if helper { try set(primary,position) }
    try set("inode:"+path,info.inode)
    try set("mtime:"+path,info.mtime)
    try set("owner:"+path,source)
    if let checkpoint = reader.checkpoints[path] { try set("check:"+path,checkpoint) }
    let discarding = reader.discarding.contains(path)
    if discarding || skipping || rotated { try set("discard:"+path,discarding ? 1 : 0) }
    let skipped = (progress.start == 0 ? 0 : priorSkips) + progress.skipped
    if skipped > 0 || priorSkips > 0 || rotated { try set("oversized:"+path,skipped) }
    if more {
      if try cursor("partial:"+path) != nil { try set("partial:"+path,-1) }
    } else {
      result.oversized += skipped
      if position < progress.length || discarding {
        result.unfinished += 1
        try set("partial:"+path,Int(clamping:progress.length))
      } else if try cursor("partial:"+path) != nil { try set("partial:"+path,-1) }
    }
    return more
  }

  private func readDatabase(_ file:URL, profile:Int, info:IndexMetadata) throws -> Bool {
    guard UUID(uuidString:file.deletingPathExtension().lastPathComponent) != nil else { return false }
    let id = AGReader.cursorID(file,profile), key = "a"+id
    let marker = "m\(AGReader.cursor(profile)):" + file.path
    let inode = try cursor("inode:"+file.path)
    let rotated = inode != nil && inode != info.inode
    let wal = fm.fileExists(atPath:file.path+"-wal")
    if !rotated, !wal, try cursor("metadata:"+file.path) == info.mtime, try cursor(marker) != nil { return false }
    let reader = AGReader(h)
    if !rotated { reader.offsets[id] = try cursor(key) }
    let more = reader.read(file,profile:profile,rowLimit:256)
    if reader.failures.contains(id) { result.unreadable += 1; return false }
    if let value = reader.offsets[id] { try set(key,value) }
    try set("inode:"+file.path,info.inode)
    if !more {
      try set(marker,info.mtime/1_000_000_000)
      try set("metadata:"+file.path,info.mtime)
    }
    return more
  }
}
