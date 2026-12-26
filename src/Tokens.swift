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

/// Counts today's usage from local JSONL logs with the same reader as the desktop app.
/// Keeps nothing on disk and exports no session, model, account label or path.
final class TokenCounter {
  private let h = History()
  private lazy var reader = LogReader(h)
  private let profiles: [(index: Int, root: URL)]
  private(set) var partial = false
  var meter: Meter { h.snapshot().meter }
  var since: Int { h.today }

  init(_ roots: [Int: URL]? = nil) {
    let found = roots ?? Dictionary(uniqueKeysWithValues: available.map { ($0, sources[$0].url) })
    profiles = found.filter { TokenTotal.names[sources[$0.key].kind] != nil }
      .sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
  }

  /// Read what was appended since the last call. A nonzero budget stops early and marks the totals partial.
  func update(_ now: Int, budget: TimeInterval = 0) -> [TokenTotal] {
    h.tick(now)
    h.since = h.today
    let stop = ProcessInfo.processInfo.systemUptime + budget
    partial = false
    var visited = Set<String>()  // Profiles may overlap. The first one owns a file.
    scan: for (index, root) in profiles {
      for url in logs(root, sources[index].kind) where visited.insert(url.path).inserted {
        repeat {
          if budget > 0 && ProcessInfo.processInfo.systemUptime > stop {
            partial = true
            break scan
          }
          reader.more.remove(url.path)
          autoreleasepool { reader.read(url, sources[index].kind == 1, profile: index) }
          h.renamed.removeAll()
          h.names.removeAll()
          h.pending.removeAll()
          h.timings.removeAll()
          h.labEvents.removeAll()
          h.turns.removeAll()
          h.toolCalls.removeAll()
          h.helperLinks.removeAll()
        } while reader.more.contains(url.path)
      }
    }
    for (i,_) in profiles where sources[i].kind==1 { for q in ClaudeFeed.readings(i) { h.observe(q) } }
    var totals = [Int: Counts]()
    for (time, rows) in h.buckets where time >= h.today {
      for (index, counts) in rows { totals[sources[index].kind, default: Counts()] += counts }
    }
    return totals.keys.sorted().compactMap { kind in
      guard let name = TokenTotal.names[kind], let c = totals[kind] else { return nil }
      return TokenTotal(provider: name, input: c.fresh, cached: c.cached, output: c.output)
    }
  }

  private func logs(_ root: URL, _ kind: Int) -> [URL] {
    let fields: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
    guard let list = fm.enumerator(at: root, includingPropertiesForKeys: Array(fields), options: .skipsHiddenFiles)
    else { return [] }
    var result = [URL]()
    for case let url as URL in list where url.pathExtension == "jsonl" {
      if kind == 4 && url.lastPathComponent != "updates.jsonl" { continue }
      guard let info = try? url.resourceValues(forKeys: fields), info.isRegularFile == true, info.isSymbolicLink == false,
        let date = info.contentModificationDate, stamp(date) >= h.today else { continue }
      result.append(url)
    }
    return result
  }
}
