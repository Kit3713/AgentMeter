import CoreServices
import Foundation

final class Collector {
  let queue = DispatchQueue(label: "usage", qos: .utility)
  let h = History()
  let drive = Drive()
  lazy var ag = AGReader(h)
  lazy var logs = LogReader(h)
  let roots = Array(Set(available.map { sources[$0].url }))
  func profile(_ file: URL) -> Int? {
    let path = file.path
    return available.first { path.hasPrefix(sources[$0].url.path + "/") }
  }
  var stream: FSEventStreamRef?, changed = Set<String>(), cycle = 0, lastWrite = 0, lastQuotas = 0,
    dirty = true, refreshing = false
  var lastMinute = 0
  var previous = 0
  var hot = [String: UInt64]()
  var publish: ((ViewData) -> Void)?
  let qfile = support.appendingPathComponent("windows.json")
  func start() {
    queue.async { self.begin() }
  }
  func begin() {
    try? ensureSupport()
    if let data = try? Data(contentsOf: qfile),
      let samples = try? JSONDecoder().decode([String: [Sample]].self, from: data)
    {
      h.quotas = samples.mapValues {
        $0.filter { $0.time >= self.h.since && available.contains($0.provider) }
      }
    }
    guard !roots.isEmpty else {
      run()
      return
    }
    var context = FSEventStreamContext(
      version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil,
      copyDescription: nil)
    stream = FSEventStreamCreate(
      nil,
      { _, info, n, paths, _, _ in
        guard let info = info else { return }
        let selfRef = Unmanaged<Collector>.fromOpaque(info).takeUnretainedValue()
        let list = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
        for i in 0..<n {
          let f = String(cString: list[i])
          if f.hasSuffix(".jsonl") || f.hasSuffix(".db") { selfRef.changed.insert(f) }
          if f.hasSuffix(".db-wal") { selfRef.changed.insert(String(f.dropLast(4))) }
        }
      }, &context, roots.map { $0.path } as CFArray,
      FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1,
      FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
    )
    if let stream = stream {
      FSEventStreamSetDispatchQueue(stream, queue)
      if !FSEventStreamStart(stream) { self.stream = nil }
    }
    run()
  }
  func scan() {
    var files = [(URL, Int)]()
    for root in roots {
      guard let i = available.first(where: { sources[$0].url == root }) else { continue }
      guard
        let e = fm.enumerator(
          at: root, includingPropertiesForKeys: [.contentModificationDateKey],
          options: .skipsHiddenFiles)
      else { continue }
      for case let url as URL in e
      where url.pathExtension == ([2, 3].contains(sources[i].kind) ? "db" : "jsonl") {
        if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey])
          .contentModificationDate, stamp(date) >= max(h.since, cycle == 0 ? h.since : h.now - 300)
        {
          files.append((url, stamp(date)))
        }
      }
    }
    for (file, _) in files.sorted(by: { $0.1 < $1.1 }) { autoreleasepool { read(file) } }
  }
  func read(_ f: URL) {
    guard (try? f.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else {
      return
    }
    guard let i = profile(f) else { return }
    let kind = sources[i].kind
    if kind == 4 && f.lastPathComponent != "updates.jsonl" { return }
    if f.pathExtension == "db" {
      guard kind == 2 || kind == 3 else { return }
      guard
        let modified = try? f.resourceValues(forKeys: [.contentModificationDateKey])
          .contentModificationDate, stamp(modified) >= h.since
      else { return }
      ag.read(f, profile: i)
    } else {
      logs.read(f, kind == 1, profile: i)
      if let info = try? f.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
        let modified = info.contentModificationDate, stamp(modified) > h.now - 1800
      {
        hot[f.path] = UInt64(info.fileSize ?? 0)
      }
    }
  }
  func busy() {
    for (k, a) in h.lastSeen
    where a.running && (sources[a.provider].kind != 0 || h.now - a.last > 900) {
      h.lastSeen[k]?.running = false
    }
    if available.contains(1) {
      let dir = home.appendingPathComponent(".claude/sessions")
      for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
      where f.pathExtension == "json" {
        guard let d = try? Data(contentsOf: f),
          let obj = try? JSONSerialization.jsonObject(with: d) as? ObjectMap,
          let sid = obj["sessionId"] as? String, obj["status"] as? String == "busy",
          let pid = obj["pid"] as? Int32, pid > 0, kill(pid, 0) == 0
        else { continue }
        let k = "CC-" + sid.suffix(10)
        h.lastSeen[k]?.running = true
      }
    }
    if let data = try? Data(contentsOf: support.appendingPathComponent("claude-limits.json")),
      let list = try? JSONDecoder().decode([Sample].self, from: data)
    {
      for l in list where l.provider == 1 && available.contains(1) { h.observe(l) }
    }
  }
  func poll() {
    guard !refreshing else { return }
    refreshing = true
    DispatchQueue.global(qos: .background).async {
      let p = Process()
      let out = Pipe()
      p.executableURL = [
        home.appendingPathComponent(".local/bin/agy"),
        URL(fileURLWithPath: "/opt/homebrew/bin/agy"), URL(fileURLWithPath: "/usr/local/bin/agy"),
      ].first { fm.isExecutableFile(atPath: $0.path) }
      p.arguments = ["usage"]
      p.standardOutput = out
      p.standardInput = FileHandle.nullDevice
      p.standardError = FileHandle.nullDevice
      var raw = ""
      if p.executableURL != nil, (try? p.run()) != nil {
        DispatchQueue.global().asyncAfter(deadline: .now() + 20) {
          if p.isRunning { p.terminate() }
        }
        raw = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
      }
      let value = raw
      self.queue.async {
        self.h.now = epoch()
        self.ag.limits(value)
        self.refreshing = false
        self.dirty = true
      }
    }
  }
  func run() {
    autoreleasepool {
      h.tick(epoch())
      if cycle % 90 == 0 && (available.contains(2) || available.contains(3)) { poll() }
      if cycle % 60 == 0 || (stream == nil && cycle % 3 == 0) {
        scan()
        dirty = true
      }
      for (path, size) in hot {
        var info = stat()
        if stat(path, &info) != 0 || info.st_mtimespec.tv_sec < h.now - 1800 {
          hot.removeValue(forKey: path)
        } else if info.st_size != size {
          changed.insert(path)
        }
      }
      if !changed.isEmpty {
        for path in changed { read(URL(fileURLWithPath: path)) }
        changed.removeAll()
        dirty = true
      }
      h.tick(epoch())
      if dirty || cycle % 5 == 0
        || (lastWrite > 0 && h.now - lastWrite >= 12 && previous != h.seen.count)
      {
        busy()
        var data = h.snapshot()
        drive.sample(h.now, !data.meter.recent.isEmpty)
        data.disk = drive.series
        let ready = data
        if h.now / 60 != lastMinute {
          try? JSONEncoder().encode(data.time).write(to: Timeline.file, options: .atomic)
          lastMinute = h.now / 60
        }
        DispatchQueue.main.async { self.publish?(ready) }
        if ((dirty || previous != h.seen.count) && h.now - lastWrite >= 10)
          || h.now - lastWrite >= 45
        {
          do {
            try h.flush()
            try JSONEncoder().encode(data.meter).write(to: cache, options: .atomic)
            lastWrite = h.now
            previous = h.seen.count
          } catch { h.issues.insert("Cannot save CLI snapshot") }
        }
        if h.needsSave && h.now - lastQuotas >= 150 {
          try? JSONEncoder().encode(h.quotas).write(to: qfile, options: .atomic)
          lastQuotas = h.now
          h.needsSave = false
        }
        dirty = false
      }
      cycle += 1
    }
    queue.asyncAfter(deadline: .now() + 2) { self.run() }
  }
}
