import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

/// The CLI and the Qt host share this bounded importer. A second writer never
/// advances the same file cursors concurrently. Cached reads remain available.
enum UsageIndex {
  fileprivate static let refreshSeconds = 60
  /// Scope to one live reader. Cache only successfully completed JSONL file
  /// metadata and sorted directory entries. Re-stat on every poll, including
  /// files in an unchanged directory. Never retain event bodies.
  final class Cache {
    fileprivate let uptime:() -> TimeInterval
    fileprivate let lock = NSLock()
    private(set) var hits = 0
    fileprivate var version:Int?
    fileprivate var rootKey:Int?
    fileprivate var database:URL?
    private var entries = [String:(info:IndexMetadata,checked:TimeInterval)]()
    private var folders = [String:(info:IndexMetadata, names:[String])]()
    private var started = 0.0
    private var nextSweep = 0.0
    private var used = 0
    private var names = 0
    private let maxBytes = 4 * 1024 * 1024

    init(uptime:@escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
      self.uptime = uptime
    }

    fileprivate func start(url:URL, generation:Int, scope:Int) {
      started = uptime()
      hits = 0
      let changed = version != generation || rootKey != scope || database != url
      if changed || started >= nextSweep {
        // A directory needs a periodic fresh listing. A successfully
        // re-statted file does not need its SQLite cursor looked up again
        // solely because that listing expired.
        if changed {
          entries.removeAll()
        } else {
          entries = entries.filter { started - $0.value.checked < Double(UsageIndex.refreshSeconds) }
        }
        folders.removeAll()
        used = entries.keys.reduce(0) { $0 + $1.utf8.count }
        names = 0
        nextSweep = started + Double(UsageIndex.refreshSeconds)
        database = url
        rootKey = scope
      }
      // Mark invalid until the importer successfully commits every chunk.
      version = nil
    }

    fileprivate func current(_ path:String, _ info:IndexMetadata) -> Bool {
      guard let prior = entries[path] else { return false }
      guard prior.info == info, started - prior.checked < Double(UsageIndex.refreshSeconds) else {
        // If the new file is incomplete, an old successful entry must not
        // hide its later completion at the old length and modification time.
        entries.removeValue(forKey:path)
        used -= path.utf8.count
        return false
      }
      entries[path]?.checked = started
      hits += 1
      return true
    }

    fileprivate func remember(_ path:String, _ info:IndexMetadata) {
      let bytes = path.utf8.count
      guard entries.count < 16384, used + bytes <= maxBytes else { return }
      if entries.updateValue((info,started),forKey:path) == nil { used += bytes }
    }

    fileprivate func children(_ path:String, _ info:IndexMetadata) -> [String]? {
      guard let prior = folders[path], prior.info == info else { return nil }
      return prior.names
    }

    fileprivate func remember(_ path:String, _ info:IndexMetadata, _ children:[String]) {
      if let old = folders.removeValue(forKey:path) {
        used -= old.names.reduce(path.utf8.count) { $0 + $1.utf8.count }
        names -= old.names.count
      }
      // A new profile's first log may arrive before its directory timestamp
      // changes. Never use an empty listing to rule out new activity.
      guard !children.isEmpty, folders.count < 1024, names + children.count <= 32768 else { return }
      #if os(Windows)
      // Some Windows filesystems expose no file ID, a coarse timestamp or a
      // delayed close-time update. Re-enumerate until the directory settles.
      guard info.inode != 0, info.mtime > 0, info.mtime % 1_000_000_000 != 0,
            Date().timeIntervalSince1970 - Double(info.mtime) / 1_000_000_000 >= 2 else { return }
      #endif
      let bytes = children.reduce(path.utf8.count) { $0 + $1.utf8.count }
      guard used + bytes <= maxBytes else { return }
      folders[path] = (info,children)
      used += bytes
      names += children.count
    }
  }

  static func update(now:Int, budgetMS:Int = 1000, url:URL = Archive.file, localOnly:Bool = false,
                     samples:[Load] = [], quotaEvidence:[Sample] = [],
                     roots:[Int:[URL]]? = nil, cache:Cache? = nil) throws -> IndexResult {
    guard (0...600_000).contains(budgetMS) else { throw EngineFailure("Invalid index time budget.") }
    try IndexDatabase.ensureDirectory(url.deletingLastPathComponent())
    do {
      return try IndexLease.withWriter(url) {
        let db = try Archive(write:true,url:url,resolveSessions:false)
        return try update(db,now:now,budgetMS:budgetMS,localOnly:localOnly,samples:samples,
                          quotaEvidence:quotaEvidence,roots:roots,cache:cache)
      }
    } catch IndexDatabase.Failure.busy {
      let reader = try Archive(url:url,resolveSessions:false)
      return IndexResult(now:now,generation:try reader.generation(),localOnly:localOnly,busy:true)
    }
  }
  static func update(_ db:Archive, now:Int, budgetMS:Int = 1000, localOnly:Bool = false,
                     samples:[Load] = [], quotaEvidence:[Sample] = [],
                     roots:[Int:[URL]]? = nil, cache:Cache? = nil) throws -> IndexResult {
    cache?.lock.lock()
    defer { cache?.lock.unlock() }
    let scan = try IndexScan(db,now:now,budgetMS:budgetMS,localOnly:localOnly,roots:roots,cache:cache)
    let result = try scan.run(samples:samples,quotaEvidence:localOnly ? [] : quotaEvidence)
    cache?.version = result.generation
    return result
  }
}

private final class IndexScan {
  private let db:Archive
  private let uptime:() -> TimeInterval
  private let deadline:TimeInterval
  private let catalog:IndexCatalog
  private var folders:[IndexCatalog.Folder] { catalog.folders }
  private var signature:Int { catalog.signature }
  private let cache:UsageIndex.Cache?
  private var bookmark:IndexBookmark?
  private var deferred:IndexBookmark.Deferred?
  private var sweepStarted:Int
  private var result:IndexResult
  private let files = IndexFileReader(History())
  private var progressed = false
  private var committedBytes = 0
  private var chunks = 0
  private var batchStart:TimeInterval
  private var previousCacheSize:Int?

  init(_ archive:Archive, now:Int, budgetMS:Int, localOnly:Bool, roots:[Int:[URL]]?, cache:UsageIndex.Cache?) throws {
    db = archive
    self.cache = cache
    result = IndexResult(now:now,localOnly:localOnly)
    sweepStarted = now
    uptime = cache?.uptime ?? { ProcessInfo.processInfo.systemUptime }
    batchStart = uptime()
    deadline = budgetMS == 0 ? .infinity : batchStart + Double(budgetMS)/1000
    catalog = IndexCatalog(archive,localOnly:localOnly,roots:roots)
    try files.attach(archive)
    files.history.tick(now)
  }

  private func flush(samples:[Load] = [], quotaEvidence:[Sample] = [], final:Bool = false) throws {
    var state = result
    if !final { state.exhausted = true }
    // Retain only SQLite pages across parser batches, never transcript bytes
    // or a second set of usage events. A mixed-time import otherwise rewrites
    // the same index pages at the end of every small chunk. Change the soft
    // cache limit only for a large pass and restore it before the next poll.
    if !final, previousCacheSize == nil, result.bytes >= 4 * 1024 * 1024 {
      previousCacheSize = try db.scalar("PRAGMA cache_size")
      if previousCacheSize != nil { try db.run("PRAGMA cache_size=-24576") }
    }
    result.events += try files.commit(samples:samples,quotaEvidence:quotaEvidence,
                                      coverage:state,resetHistory:true,joiningImport:true)
    chunks += 1
    let uptime = self.uptime()
    guard final || result.bytes - committedBytes >= 16 * 1024 * 1024 || chunks >= 16 ||
      uptime - batchStart >= 1.5 else { return }
    try db.run("COMMIT")
    db.finishQuotaChanges(committed:true)
    if !final {
      batchStart = uptime
      committedBytes = result.bytes
      chunks = 0
      try db.run("BEGIN")
    }
  }

  private func returning(to file:IndexBookmark.Deferred) -> IndexBookmark {
    IndexBookmark(roots:signature,root:file.root,path:file.path,unfinished:file.unfinished,
      unreadable:file.unreadable,oversized:file.oversized,offline:result.offline,started:sweepStarted)
  }

  func run(samples:[Load],quotaEvidence:[Sample]) throws -> IndexResult {
    // One cursor snapshot per batch avoids acquiring and releasing SQLite's
    // read lock for every metadata comparison on a large unchanged tree.
    try db.run("BEGIN")
    defer {
      if sqlite3_get_autocommit(db.db) == 0 { try? db.run("ROLLBACK") }
      db.finishQuotaChanges(committed:false)
      if let previousCacheSize { try? db.run("PRAGMA cache_size=\(previousCacheSize)") }
    }
    try cache?.start(url:db.url,generation:db.generation(),scope:signature)
    try db.rows("SELECT bookmark FROM index_scan WHERE scope=\(result.localOnly ? 1 : 0)") { row in
      if var saved = try? JSONDecoder().decode(IndexBookmark.self,from:Data(db.string(row,0).utf8)),
         saved.roots == signature, folders.indices.contains(saved.root) {
        sweepStarted = saved.started ?? result.now
        if let earlier = saved.deferred, folders.indices.contains(earlier.root) {
          // An unbounded request can finish the deferred file and the
          // remaining suffix together, with no duplicate directory walk.
          if deadline.isFinite { deferred = earlier }
          else { saved = returning(to:earlier) }
        }
        bookmark = saved
        result.unreadable = saved.unreadable
        result.unfinished = saved.unfinished
        result.oversized = saved.oversized
      }
    }
    result.offline = try catalog.offline(db)
    for i in folders.indices where i >= (bookmark?.root ?? 0) {
      let directory = folders[i].root
      let folder = directory.path
      guard let metadata = IndexMetadata(folder) else { continue }
      guard metadata.kind == .directory else { result.unreadable += 1; continue }
      try walk(folder,info:metadata,root:i,path:[])
      if result.exhausted { break }
    }
    if !result.exhausted {
      if let earlier = deferred {
        // All later roots got their turn. Prefer the unfinished file for
        // another pass. Periodically wrap at this boundary so a constantly
        // growing file cannot hide new activity earlier in the catalog.
        let recent = sweepStarted > 0 && sweepStarted <= result.now &&
          result.now - sweepStarted < UsageIndex.refreshSeconds
        result.resume = recent ? returning(to:earlier) : nil
        result.exhausted = true
      } else { result.resume = nil }
    }
    try flush(samples:samples,quotaEvidence:quotaEvidence,final:true)
    result.generation = try db.generation()
    return result
  }

  /// Sorted siblings give a stable resume point across process restarts.
  /// Never follow a directory symlink into another profile.
  private func walk(_ directory:String, info:IndexMetadata, root:Int, path:[String]) throws {
    guard path.count < 128 else { result.unreadable += 1; progressed = true; return }
    let names:[String]
    if let cached = cache?.children(directory,info) {
      names = cached
    } else {
      let folder = URL(fileURLWithPath:directory,isDirectory:true)
      guard let entries = try? fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:[],options:.skipsHiddenFiles)
      else { result.unreadable += 1; progressed = true; return }
      names = entries.map(\.lastPathComponent).sorted()
      cache?.remember(directory,info,names)
    }
    let source = folders[root], database = source.database
    if names.isEmpty { progressed = true; return }
    let prefix = directory.hasSuffix("/") ? directory : directory+"/"
    let first = bookmark?.firstIndex(in:names,root:root,under:path) ?? 0
    for name in names[first...] {
      func next() -> IndexBookmark {
        IndexBookmark(roots:signature,root:root,path:path+[name],unfinished:result.unfinished,
          unreadable:result.unreadable,oversized:result.oversized,offline:result.offline,deferred:deferred,
          started:sweepStarted)
      }
      if progressed && uptime() >= deadline {
        result.resume = next()
        result.exhausted = true
        return
      }
      // One non-following stat supplies both file type and cursor metadata.
      let full = prefix + name
      guard let node = IndexMetadata(full) else { result.unreadable += 1; progressed = true; continue }
      if node.kind == .directory {
        if catalog.isRoot(full) { progressed = true; continue }
        try walk(full,info:node,root:root,path:path+[name])
        if result.exhausted { return }
        continue
      }
      // A directory of unrelated files still consumes the polling budget.
      // Never count the bookmark's ancestor directories as forward progress.
      progressed = true
      guard node.kind == .file, source.accepts(name) else { continue }
      var more = false
      repeat {
        if more && uptime() >= deadline {
          // An actively growing log can outpace a bounded poll forever.
          // Yield to its next sibling, retaining the cursor and the first
          // deferred position in the same transaction.
          if deferred == nil {
            deferred = IndexBookmark.Deferred(root:root,path:path+[name],unfinished:result.unfinished,
              unreadable:result.unreadable,oversized:result.oversized)
          }
          break
        }
        if files.shouldCommit {
          result.resume = next()
          try flush()
        }
        if !more { result.files += 1 }
        if !database && !more && cache?.current(full,node) == true { break }
        guard let metadata = more ? IndexMetadata(full) : node, metadata.kind == .file else {
          result.unreadable += 1
          break
        }
        let file = URL(fileURLWithPath:full,isDirectory:false)
        let chunk = try files.readChunk(file,profile:source.profile,info:metadata)
        chunk.add(to:&result)
        more = chunk.more
        if !database && !more && !chunk.partial { cache?.remember(full,metadata) }
      } while more
    }
  }
}
