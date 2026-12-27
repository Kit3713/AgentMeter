import Foundation

#if !canImport(ObjectiveC)
  func autoreleasepool<T>(_ body: () throws -> T) rethrows -> T { try body() }
#endif

/// One provider's totals since the reporting machine's local midnight.
struct TokenTotal: Codable, Equatable {
  let provider: String, input: Int, cached: Int, output: Int
  var uncached: Int { input + output }
  static let names = [0: "Codex", 1: "Claude Code", 4: "Grok", 6: "Local AI"]
  var valid: Bool {
    Self.names.values.contains(provider)
      && [input, cached, output].allSatisfy { (0...1_000_000_000_000_000).contains($0) }
  }
}

/// Today's fallback for a one-off report or an active headless watcher.
/// The shared file reader retains cursors in this instance only. Never attach
/// an archive, take the writer lease or create a second collector here.
final class TokenCounter {
  private let catalog: IndexCatalog
  private let folders: [IndexCatalog.Folder]
  private let reader = IndexFileReader(History())
  private var history: History { reader.history }
  private var snapshot: Meter?
  private var root = 0
  private var entries: FileManager.DirectoryEnumerator?
  private var unfinishedFile: URL?
  private var observedRoots = Set<Int>()
  private(set) var progress = IndexResult(now:0)

  var partial: Bool { progress.partial }
  var since: Int { history.today }
  var meter: Meter {
    if let snapshot { return snapshot }
    let value = history.snapshot(reuseTimeline:true).meter
    snapshot = value
    return value
  }

  init(_ roots: [Int:URL]? = nil, includeDetailedSources:Bool = false) {
    let catalog = IndexCatalog(roots:roots?.mapValues { [$0] })
    self.catalog = catalog
    // Plain --tokens retains its existing limited JSONL families. Only an
    // explicit detailed snapshot can include API feeds and Antigravity.
    // Unselected folders remain ownership boundaries in the catalog.
    folders = catalog.folders.filter { includeDetailedSources || TokenTotal.names[$0.kind] != nil }
  }

  func update(_ now:Int, budget:TimeInterval = 0) -> [TokenTotal] {
    let deadline = budget > 0 ? ProcessInfo.processInfo.systemUptime + budget : .infinity
    let previousDay = history.today
    history.tick(now)
    snapshot = nil
    if !progress.exhausted || previousDay != history.today {
      progress = IndexResult(now:now)
      root = 0
      entries = nil
      unfinishedFile = nil
    }
    history.since = history.today
    progress.now = now
    progress.exhausted = false
    read(until:deadline)
    history.clearBusySignals()
    for folder in folders where folder.kind == 1 {
      for q in QuotaBridge.receipts(folder.profile,now:now) where q.time <= now + 5 { history.observe(q) }
    }
    var totals = [Int:Counts]()
    let rows = meter.today
    for i in rows.indices where rows[i].total > 0 { totals[sources[i].kind,default:Counts()] += rows[i] }
    return totals.keys.sorted().compactMap { kind in
      guard let name = TokenTotal.names[kind], let c = totals[kind] else { return nil }
      return TokenTotal(provider:name, input:c.fresh, cached:c.cached, output:c.output)
    }
  }

  /// Resume the enumerator itself when a budget runs out. Earlier files do
  /// not consume every subsequent budget, even in a large nested directory.
  /// Rechecking metadata on the next complete pass catches newly appended
  /// records without reopening unchanged files or replaying old responses.
  private func read(until deadline:TimeInterval) {
    var advanced = false
    while root < folders.count {
      if advanced && ProcessInfo.processInfo.systemUptime >= deadline {
        progress.exhausted = true
        return
      }
      let folder = folders[root]
      if entries == nil {
        guard let info = IndexMetadata(folder.root.path) else {
          if observedRoots.contains(root) { progress.offline += 1 }
          root += 1
          continue
        }
        guard info.kind == .directory,
              let list = fm.enumerator(at:folder.root, includingPropertiesForKeys:[], options:.skipsHiddenFiles,
                                       errorHandler:{ [weak self] _,_ in
                                         self?.progress.unreadable += 1
                                         return true
                                       }) else {
          progress.unreadable += 1
          root += 1
          continue
        }
        observedRoots.insert(root)
        entries = list
      }
      let file:URL
      let resumed = unfinishedFile != nil
      if let pending = unfinishedFile {
        unfinishedFile = nil
        file = pending
      } else if let entry = entries?.nextObject() as? URL {
        file = IndexCatalog.normalized(entry)
      } else {
        entries = nil
        root += 1
        continue
      }
      advanced = true
      guard let metadata = IndexMetadata(file.path) else { progress.unreadable += 1; continue }
      if metadata.kind == .directory {
        if catalog.isRoot(file.path) { entries?.skipDescendants() }
        else if (entries?.level ?? 0) >= 128 { entries?.skipDescendants(); progress.unreadable += 1 }
        continue
      }
      guard metadata.kind == .file, folder.accepts(file.lastPathComponent) else { continue }
      if metadata.mtime / 1_000_000_000 < history.today {
        // A writer can leave today's records in the WAL without touching
        // the main file. The database reader opens the source read-only.
        guard folder.database, let wal = IndexMetadata(file.path+"-wal"),
              wal.kind == .file, wal.mtime / 1_000_000_000 >= history.today else { continue }
      }
      if !resumed { progress.files += 1 }
      do {
        let chunk = try reader.readChunk(file, profile:folder.profile, info:metadata)
        chunk.add(to:&progress)
        if chunk.more { unfinishedFile = file }
        // Drop archive-only arrays at each chunk boundary. Without an attached
        // archive this keeps live evidence, response deduplication and offsets.
        if folder.database || chunk.bytes > 0 || chunk.unreadable {
          try reader.commit()
          history.names.removeAll()
        }
      } catch { progress.unreadable += 1 }
    }
  }
}
