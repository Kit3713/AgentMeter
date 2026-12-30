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

/// The dashboard and a bounded sweep must agree on which profile owns a
/// file. An explicitly selected root takes precedence over a provider's
/// implicit sibling. A nested root is traversed only by its own profile.
struct IndexCatalog {
  struct Folder {
    let profile:Int
    let root:URL
    let prefix:String
    let kind:Int
    var database:Bool { kind == 2 || kind == 3 }
    func accepts(_ name:String) -> Bool {
      name.hasSuffix(database ? ".db" : ".jsonl") && (kind != 4 || name == "updates.jsonl")
    }

    /// Notifications can arrive after a directory has been replaced. Check
    /// each containing directory just as a regular file walk would.
    func acceptsChange(_ file:URL) -> Bool {
      guard accepts(file.lastPathComponent), file.path.hasPrefix(prefix) else { return false }
      let parts = file.path.dropFirst(prefix.count).split(separator:"/")
      guard !parts.isEmpty, parts.count <= 128, !parts.contains(where:{ $0.hasPrefix(".") }),
            IndexMetadata(root.path)?.kind == .directory else { return false }
      var directory = prefix
      for part in parts.dropLast() {
        directory += part
        guard IndexMetadata(directory)?.kind == .directory else { return false }
        directory += "/"
      }
      return true
    }
  }
  let folders:[Folder]
  let signature:Int
  private let paths:Set<String>
  private let byDepth:[Folder]
  private let configured:[Int:[URL]]

  init(_ db:Archive? = nil, localOnly:Bool = false, roots:[Int:[URL]]? = nil) {
    let profiles = sources
    var primary = [Folder](), extra = [Folder](), candidates = [Int:[URL]]()
    for i in profiles.indices where profiles[i].enabled && (!localOnly || profiles[i].kind == 6) {
      guard db == nil || db?.profileID(i) != nil else { continue }
      let dirs = roots.map { $0[i] ?? [] } ?? profiles[i].folders
      for (n,url) in dirs.enumerated() {
        let root = url.standardizedFileURL, path = root.path
        let folder = Folder(profile:i,root:root,prefix:path.hasSuffix("/") ? path : path+"/",kind:profiles[i].kind)
        candidates[i,default:[]].append(root)
        if roots == nil && n != 0 { extra.append(folder) } else { primary.append(folder) }
      }
    }
    var seen = Set<String>()
    let selected = (primary + extra).filter { seen.insert($0.root.path).inserted }
    folders = selected
    paths = seen
    configured = candidates
    byDepth = selected.sorted { $0.prefix.utf8.count > $1.prefix.utf8.count }
    signature = LogReader.fingerprint(selected.map {
      "\(profiles[$0.profile].kind)|\(profiles[$0.profile].key)|\($0.root.path)"
    }.joined(separator:"\u{0}").utf8)
  }

  // On macOS a directory enumerator and FSEvents may return /private/var
  // for a configured /var root. Use the same spelling as the directory
  // catalog and the portable walker for ownership and cursor keys.
  static func normalized(_ file:URL) -> URL {
    #if os(macOS)
    if file.path.hasPrefix("/private/") { return file.standardizedFileURL }
    #endif
    return file
  }
  func isRoot(_ path:String) -> Bool { paths.contains(path) }
  func folder(for file:URL) -> Folder? {
    let path = Self.normalized(file).path
    return byDepth.first { path.hasPrefix($0.prefix) }
  }

  // An absent default source is normal. A previously indexed profile that
  // loses all its folders is offline. Keep its committed usage visible.
  func offline(_ db:Archive?) throws -> Int {
    guard let db else { return 0 }
    var count = 0
    for (profile,roots) in configured {
      guard !roots.contains(where:{ fm.fileExists(atPath:$0.path) }), let id = db.profileID(profile) else { continue }
      if try db.scalar("SELECT 1 FROM events WHERE src=\(id) LIMIT 1") != nil { count += 1 }
    }
    return count
  }
}

struct IndexMetadata: Equatable {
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

/// A read can stop at a chunk boundary, at a partial line, or at EOF.
/// A metadata-only inspection returns more=true when a read is necessary.
struct IndexChunk {
  var more = false
  var bytes = 0
  var unfinished = false
  var oversized = 0
  var unreadable = false
  var partial:Bool { unfinished || oversized > 0 || unreadable }
  func add(to result:inout IndexResult) {
    result.bytes += bytes
    result.oversized += oversized
    if unfinished { result.unfinished += 1 }
    if unreadable { result.unreadable += 1 }
  }
}

/// A single-queue importer with an optional archive. The native collector
/// keeps its live History even if the database cannot be opened. The portable
/// sweep drops its in-memory aggregates after each successful transaction.
final class IndexFileReader {
  private(set) var archive:Archive?
  private(set) var history:History
  private(set) var logs:LogReader
  private var ag:AGReader
  private var lookup:OpaquePointer?
  private var changes = [String:Int]()
  private var bytesSinceCommit = 0

  init(_ h:History) {
    history = h
    logs = LogReader(h)
    ag = AGReader(h)
  }

  func attach(_ db:Archive) throws {
    guard archive == nil, changes.isEmpty else { throw Archive.Failure.database }
    lookup = try db.prepare("SELECT pos FROM cursors WHERE key=?")
    archive = db
    logs.captureQuotas = true
  }

  deinit { sqlite3_finalize(lookup) }

  var pending:Bool {
    let h = history
    return !changes.isEmpty || !logs.stagedQuotas.isEmpty || !h.pending.isEmpty || !h.renamed.isEmpty || !h.toolCalls.isEmpty ||
      !h.turns.isEmpty || !h.helperLinks.isEmpty || !h.timings.isEmpty || !h.labEvents.isEmpty
  }

  var shouldCommit:Bool {
    let h = history
    return logs.quotaBatchFull || (archive != nil && changes.count >= 500) || bytesSinceCommit >= 4 * 1024 * 1024 ||
      h.pending.count + h.turns.count + h.labEvents.count + h.helperLinks.count +
        h.timings.count + h.toolCalls.count >= 2000
  }

  private func cursor(_ key:String) throws -> Int? {
    if let value = changes[key] { return value }
    guard let db = archive, let lookup else { return nil }
    try db.check(db.bind(lookup,1,key))
    var value:Int?
    do { try db.rows(lookup) { value = db.int($0,0) } }
    catch { sqlite3_reset(lookup); throw error }
    return value
  }

  @discardableResult
  func commit(samples:[Load] = [], quotas:[Sample] = [], quotaEvidence:[Sample] = [], coverage:IndexResult? = nil,
              resetHistory:Bool = false, joiningImport:Bool = false) throws -> Int {
    let h = history
    if let db = archive {
      try db.save(h.pending,changes:changes,samples:samples,names:h.renamed,timings:h.timings,
                  toolCalls:h.toolCalls,helperLinks:h.helperLinks,labEvents:h.labEvents,
                  turns:h.turns,quotas:logs.stagedQuotas + quotas,quotaEvidence:quotaEvidence,
                  index:coverage,joiningImport:joiningImport)
      changes.removeAll(keepingCapacity:true)
    }
    // A failed transaction leaves both observations and cursors available
    // for retry. With no archive, keep only live state and in-memory cursors.
    if resetHistory {
      history = History()
      history.tick(h.now)
      ag = AGReader(history)
    } else {
      h.helperLinks.removeAll()
      h.labEvents.removeAll()
      h.timings.removeAll()
      h.turns.removeAll()
      h.toolCalls.removeAll()
      h.renamed.removeAll()
      h.pending.removeAll()
    }
    if archive != nil {
      logs = LogReader(history)
      logs.captureQuotas = true
    }
    bytesSinceCommit = 0
    return archive?.inserted ?? 0
  }

  func readChunk(_ file:URL, profile:Int, info:IndexMetadata, inspectOnly:Bool = false) throws -> IndexChunk {
    if !inspectOnly && logs.quotaBatchFull { throw Archive.Failure.busy }
    guard info.kind == .file else { return IndexChunk(unreadable:true) }
    guard archive == nil || archive?.profileID(profile) != nil else { return IndexChunk() }
    if [2,3].contains(sources[profile].kind) {
      return try readDatabase(file,profile:profile,info:info,inspectOnly:inspectOnly)
    }
    return try readLog(file,profile:profile,info:info,inspectOnly:inspectOnly)
  }

  private func readLog(_ file:URL, profile:Int, info:IndexMetadata, inspectOnly:Bool) throws -> IndexChunk {
    let path = file.path, kind = sources[profile].kind
    let key = "j\(kind):" + path
    let helper = kind == 1 && file.pathComponents.contains("subagents")
    let primary = helper ? "helper1:"+path : key
    let old = try cursor(primary), inode = try cursor("inode:"+path)
    let owner = try cursor("owner:"+path), mtime = try cursor("mtime:"+path)
    let source = archive?.profileID(profile) ?? profile
    let rotated = (inode != nil && inode != info.inode) || (owner != nil && owner != source)
    let start = rotated ? 0 : max(0,old ?? 0)
    let priorSkips = try cursor("oversized:"+path) ?? 0
    let skipping = try cursor("discard:"+path) == 1
    if !rotated, owner != nil, old != nil, mtime == info.mtime,
       try start == info.length || cursor("partial:"+path) == info.length {
      return IndexChunk(unfinished:start < info.length || skipping,oversized:priorSkips)
    }
    if inspectOnly { return IndexChunk(more:true) }

    // Finish all fallible cursor queries before parsing any new usage.
    let checkpoint = try cursor("check:"+path), partial = try cursor("partial:"+path)
    let shared = helper ? try cursor(key) : old
    logs.offsets[path] = UInt64(start)
    logs.checkpoints[path] = start > 0 ? checkpoint : nil
    if !rotated && skipping { logs.discarding.insert(path) } else { logs.discarding.remove(path) }
    if kind == 0, let archive { try logs.resumeResponse(file,profile,from:archive) }
    guard let progress = logs.readProgress(file,kind == 1,profile:profile,recoverHeader:owner == nil) else {
      return IndexChunk(unreadable:true)
    }
    let position = Int(clamping:logs.offsets[path] ?? 0)
    let more = logs.more.remove(path) != nil
    let delta = max(0,position - Int(clamping:progress.start))
    guard !more || delta > 0 else { return IndexChunk(unreadable:true) }
    bytesSinceCommit += delta
    if shared != position { changes[key] = position }
    if helper && old != position { changes[primary] = position }
    if inode != info.inode { changes["inode:"+path] = info.inode }
    if mtime != info.mtime { changes["mtime:"+path] = info.mtime }
    if owner != source { changes["owner:"+path] = source }
    if let updated = logs.checkpoints[path], updated != checkpoint { changes["check:"+path] = updated }
    let discarding = logs.discarding.contains(path)
    if discarding != skipping { changes["discard:"+path] = discarding ? 1 : 0 }
    let skipped = (progress.start == 0 ? 0 : priorSkips) + progress.skipped
    if skipped != priorSkips { changes["oversized:"+path] = skipped }
    let unfinished = !more && (position < progress.length || discarding)
    let length = unfinished ? Int(clamping:progress.length) : -1
    if (partial ?? -1) != length { changes["partial:"+path] = length }
    return IndexChunk(more:more,bytes:delta,unfinished:unfinished,oversized:more ? 0 : skipped)
  }

  private func readDatabase(_ file:URL, profile:Int, info:IndexMetadata, inspectOnly:Bool) throws -> IndexChunk {
    guard UUID(uuidString:file.deletingPathExtension().lastPathComponent) != nil else { return IndexChunk() }
    let id = AGReader.cursorID(file,profile), key = "a"+id
    let marker = "m\(AGReader.cursor(profile)):" + file.path
    let inode = try cursor("inode:"+file.path)
    let rotated = inode != nil && inode != info.inode
    let mtime = try cursor("metadata:"+file.path), stamp = try cursor(marker)
    if !rotated, mtime == info.mtime, stamp != nil, !fm.fileExists(atPath:file.path+"-wal") {
      return IndexChunk()
    }
    if inspectOnly { return IndexChunk(more:true) }
    let old = try cursor(key)
    ag.offsets[id] = rotated ? nil : old
    let more = ag.read(file,profile:profile,rowLimit:256)
    let value = ag.offsets.removeValue(forKey:id) ?? -1
    if ag.failures.contains(id) { return IndexChunk(unreadable:true) }
    if value != old { changes[key] = value }
    if inode != info.inode { changes["inode:"+file.path] = info.inode }
    // A partially imported database can lose its WAL between passes. Do not
    // publish its final mtime until the last batch of rows was consumed.
    let updated = more ? -1 : info.mtime
    if mtime != updated { changes["metadata:"+file.path] = updated }
    if !more && stamp != info.mtime/1_000_000_000 { changes[marker] = info.mtime/1_000_000_000 }
    return IndexChunk(more:more)
  }
}
