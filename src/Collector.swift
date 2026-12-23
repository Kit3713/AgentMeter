import CoreServices
import Foundation

final class Collector {
  let queue = DispatchQueue(label: "usage", qos: .utility)
  let h = History()
  var probe = MacProbe()
  var archive: Archive?
  var trend = [Load](), samples = [Load]()
  var queueFiles = [URL](), positions = [String: Int](), changes = [String: Int]()
  var scanned = 0, lastScan = 0, lastPoll = 0
  let defaults = UserDefaults.standard
  var hidden = false
  var interval: Int {
    let floor = hidden && defaults.bool(forKey:"eco") ? 15 : 3
    return max(floor, min(60, defaults.integer(forKey: "interval")))
  }
  func position(_ key: String, _ value: Int) {
    if positions[key] != value {
      positions[key] = value
      changes[key] = value
    }
  }
  func commit() {
    guard let archive else {
      h.pending.removeAll()
      samples.removeAll()
      return
    }
    do {
      try archive.save(h.pending, changes: changes, samples: samples, names: h.renamed)
      h.renamed.removeAll()
      changes.removeAll()
      samples.removeAll()
      h.pending.removeAll()
      h.issues.remove("Could not save history")
    } catch { h.issues.insert("Could not save history") }
  }
  func restore() throws {
    let db = try Archive(write: true)
    archive = db
    positions = try db.positions()
    h.names = db.names()
    h.restoring = true
    defer { h.restoring = false }
    try db.visit(h.since, h.now + 121) { id, f in
      h.record(id, f.source, f.model, f.session, f.time, f.counts)
    }
    if let data = try? Data(contentsOf:cache), let previous = try? JSONDecoder().decode(Meter.self,from:data),
       previous.today.count == sources.count { h.resume(previous) }
  }
  lazy var ag = AGReader(h)
  lazy var logs = LogReader(h)
  let roots = Array(Set(available.flatMap { sources[$0].folders })).filter { fm.isReadableFile(atPath: $0.path) }
  func profile(_ file: URL) -> Int? {
    let path = file.path
    // A source the user added for a folder wins over the built-in ones.
    return available.first { path.hasPrefix(sources[$0].url.path + "/") }
      ?? available.first { i in sources[i].folders.contains { path.hasPrefix($0.path + "/") } }
  }
  var stream: FSEventStreamRef?, changed = Set<String>(), cycle = 0, lastWrite = 0, lastQuotas = 0,
    dirty = true, refreshing = false
  var lastMinute = 0
  var hot = [String: UInt64]()
  var lastDiscovery = 0
  // Notifications can coalesce during heavy writes. Stat recent files even with a live stream.
  func followRecent() {
    for (path, size) in hot {
      var info = stat()
      if stat(path, &info) != 0 || info.st_mtimespec.tv_sec < h.now - 1800 {
        hot.removeValue(forKey:path)
      } else if info.st_size != size {
        changed.insert(path)
      }
    }
    guard h.now - lastDiscovery >= 30 else { return }
    lastDiscovery = h.now
    let parts = dayKey(h.now).replacingOccurrences(of:"-",with:"/")
    for i in available where sources[i].kind == 0 {
      let dir = sources[i].url.appendingPathComponent(parts)
      for f in (try? fm.contentsOfDirectory(at:dir,includingPropertiesForKeys:[.contentModificationDateKey,.fileSizeKey])) ?? []
        where f.pathExtension == "jsonl" && hot[f.path] == nil {
        guard let info = try? f.resourceValues(forKeys:[.contentModificationDateKey,.fileSizeKey]),
          let date = info.contentModificationDate, stamp(date) >= h.now - 1800 else { continue }
        if positions["j0:" + f.path] != info.fileSize { changed.insert(f.path) }
        hot[f.path] = UInt64(info.fileSize ?? 0)
      }
    }
  }
  var publish: ((ViewData) -> Void)?
  let qfile = support.appendingPathComponent("windows.json")
  func start() {
    queue.async { self.begin() }
  }
  func begin() {
    do {
      try ensureSupport()
      try restore()
    } catch { h.issues.insert("History unavailable") }
    scan()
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
    let first = lastScan == 0
    var files = [(URL, Int)]()
    for root in roots {
      guard let i = profile(root.appendingPathComponent("item")),
        let e = fm.enumerator(
          at: root,
          includingPropertiesForKeys: [
            .contentModificationDateKey, .fileSizeKey, .isRegularFileKey,
          ], options: .skipsHiddenFiles)
      else { continue }
      let kind = sources[i].kind
      for case let url as URL in e
      where url.pathExtension == ([2, 3].contains(kind) ? "db" : "jsonl") {
        if kind == 4 && url.lastPathComponent != "updates.jsonl" { continue }
        guard
          let info = try? url.resourceValues(forKeys: [
            .contentModificationDateKey, .fileSizeKey, .isRegularFileKey,
          ]), info.isRegularFile == true, let date = info.contentModificationDate
        else { continue }
        let t = stamp(date)
        if !first && t < lastScan - 10 && url.pathExtension != "db" { continue }
        if url.pathExtension == "jsonl", t >= h.now - 1800 {
          hot[url.path] = UInt64(info.fileSize ?? 0)
        }
        if url.pathExtension == "jsonl" && positions["j\(kind):" + url.path] == info.fileSize {
          continue
        }
        if url.pathExtension == "db" && positions["m\(AGReader.cursor(i)):" + url.path] == t
          && !fm.fileExists(atPath: url.path + "-wal")
        {
          continue
        }
        files.append((url, t))
      }
    }
    lastScan = epoch()
    queueFiles = files.sorted { $0.1 < $1.1 }.map { $0.0 }
    scanned = 0
  }
  func batch() {
    let until = ProcessInfo.processInfo.systemUptime + 0.080
    var count = 0
    while count < 50, ProcessInfo.processInfo.systemUptime < until, let f = queueFiles.popLast() {
      count += 1
      autoreleasepool { read(f) }
      if logs.more.remove(f.path) != nil { queueFiles.append(f) } else { scanned += 1 }
    }
    if queueFiles.isEmpty {
      batchRunning = false
      commit()
      dirty = true
      return
    }
    if h.pending.count >= 2500 || changes.count >= 500 { commit() }
    queue.asyncAfter(deadline: .now() + 0.10) { self.batch() }
  }
  func read(_ f: URL) {
    guard let i = profile(f),
      let info = try? f.resourceValues(forKeys: [
        .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey,
      ]), info.isSymbolicLink == false, info.isRegularFile == true
    else { return }
    let kind = sources[i].kind
    if kind == 4 && f.lastPathComponent != "updates.jsonl" { return }
    if f.pathExtension == "db" {
      guard kind == 2 || kind == 3 else { return }
      let id = AGReader.cursorID(f, i)
      let k = "a" + id
      ag.offsets[id] = positions[k]
      ag.read(f, profile: i)
      if let n = ag.offsets[id] { position(k, n) }
      if !ag.failures.contains(id), let date = info.contentModificationDate {
        position("m\(AGReader.cursor(i)):" + f.path, stamp(date))
      }
    } else if f.pathExtension == "jsonl" && kind != 2 && kind != 3 {
      let key = "j\(kind):" + f.path
      logs.offsets[f.path] = UInt64(max(0, positions[key] ?? 0))
      logs.read(f, kind == 1, profile: i)
      if let offset = logs.offsets[f.path] { position(key, Int(offset)) }
      if let date = info.contentModificationDate, stamp(date) > h.now - 1800 {
        hot[f.path] = UInt64(info.fileSize ?? 0)
      }
    }
  }
  func busy() {
    for (k, a) in h.lastSeen
    where a.running && (sources[a.provider].kind != 0 || h.now - a.last > 900) {
      h.lastSeen[k]?.running = false
      h.lastSeen[k]?.signal = nil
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
        let started = obj["statusUpdatedAt"] as? Int ?? h.now
        h.claudeBusy(String(k), started > 10_000_000_000 ? started / 1000 : started)
        if h.names[k] == nil, let title = obj["name"] as? String { h.name(k, title) }
      }
    }
    if let data = try? Data(contentsOf: support.appendingPathComponent("claude-limits.json")),
      let list = try? JSONDecoder().decode([Sample].self, from: data)
    {
      if sources[1].enabled {
        for l in list where l.provider == 1 { h.observe(l) }
      }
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
        if self.defaults.bool(forKey:"poll") { self.ag.limits(value) }
        self.refreshing = false
        self.dirty = true
      }
    }
  }
  func run() {
    autoreleasepool {
      h.tick(epoch())
      if !defaults.bool(forKey:"poll") {
        for key in ["2-300","3-300","2-10080","3-10080"] { h.quotas.removeValue(forKey:key) }
        h.issues.remove("AG quota unavailable")
        lastPoll = 0
      }
      if defaults.bool(forKey: "poll"), h.now - lastPoll >= 180,
        available.contains(2) || available.contains(3)
      {
        lastPoll = h.now
        poll()
      }
      if queueFiles.isEmpty && h.now - lastScan >= (stream == nil ? 45 : 900) { scan() }
      if !queueFiles.isEmpty && (cycle == 0 || !batchRunning) {
        batchRunning = true
        batch()
      }
      followRecent()
      let wasBusy = Set(h.lastSeen.values.filter { $0.running }.map { $0.id })
      let paths = Array(changed.prefix(24))
      for path in paths {
        changed.remove(path)
        read(URL(fileURLWithPath: path))
        if logs.more.remove(path) != nil { changed.insert(path) }
      }
      h.tick(epoch())
      busy()
      if wasBusy != Set(h.lastSeen.values.filter { $0.running }.map { $0.id }) { dirty = true }
      var data = h.snapshot(reuseTimeline: h.now / 60 == lastMinute)
      data.indexing = queueFiles.count
      data.scanned = scanned
      data.names = h.names
      if data.indexing > 0 { data.meter.problems.append("Indexing local history") }
      if defaults.bool(forKey: "monitor") {
        let custom = Set(
          (defaults.string(forKey: "extra") ?? "").lowercased().split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces)
          })
        if probe.tracker.last.isEmpty { dirty = true }
        var impact = probe.sample(h.now, children: defaults.bool(forKey: "children"), extra: custom)
        let l = impact.load
        if l.seconds > 0 && l.seconds <= 95 {
          trend.append(l)
          trend.removeAll { $0.t < h.now - 3600 }
          window.append(l)
          if window.reduce(0, { $0 + $1.seconds }) >= 60 {
            let minute = Self.average(window)
            samples.append(minute)
            window.removeAll()
          }
        }
        impact.notes += impact.warnings(
          cpu: defaults.integer(forKey: "cpu"), memory: defaults.integer(forKey: "ram"),
          writes: defaults.integer(forKey: "writes"))
        for (key, a) in data.activity
        where a.current.requests >= 3 && a.previous.requests >= 3 && a.delta > 100000
          && a.current.counts.uncached > 3 * a.previous.counts.uncached
        {
          impact.notes.append(
            key + " used " + compact(a.current.counts.uncached)
              + " tokens excluding reads in 15 min, up from " + compact(a.previous.counts.uncached)
              + ".")
        }
        data.impact = impact
        data.trend = trend
      } else {
        if !probe.tracker.last.isEmpty { probe = MacProbe(); dirty = true }
        trend.removeAll()
        window.removeAll()
      }
      if h.now - lastWrite >= max(defaults.bool(forKey:"lowWrite") ? 60 : 15, interval) || (dirty && queueFiles.isEmpty) {
        commit()
        if h.now / 60 != lastMinute {
          try? JSONEncoder().encode(data.time).write(to: Timeline.file, options: .atomic)
          lastMinute = h.now / 60
        }
        do {
          if let impact = data.impact {
            try JSONEncoder().encode(impact).write(to: Impact.file, options: .atomic)
          } else if fm.fileExists(atPath: Impact.file.path) {
            try fm.removeItem(at: Impact.file)
          }
          try JSONEncoder().encode(data.meter).write(to: cache, options: .atomic)
          lastWrite = h.now
        } catch { h.issues.insert("Cannot save CLI snapshot") }
        dirty = false
      }
      if h.needsSave && h.now - lastQuotas >= 300 {
        try? JSONEncoder().encode(h.quotas).write(to: qfile, options: .atomic)
        lastQuotas = h.now
        h.needsSave = false
      }
      let copy = data
      DispatchQueue.main.async { self.publish?(copy) }
      cycle += 1
    }
    queue.asyncAfter(deadline: .now() + Double(interval)) { self.run() }
  }
  var batchRunning = false
  var window = [Load]()
  static func average(_ items: [Load]) -> Load {
    var result = items.last!
    func total(_ key: KeyPath<Load, Int?>) -> Int? { measuredSum(items.map { $0[keyPath: key] }) }
    func mean(_ key: KeyPath<Load, Double?>) -> Double? {
      let known = items.filter { $0[keyPath: key] != nil }
      let dt = known.reduce(0) { $0 + $1.seconds }
      return dt > 0 ? known.reduce(0) { $0 + ($1[keyPath: key] ?? 0) * $1.seconds } / dt : nil
    }
    result.seconds = items.reduce(0) { $0 + $1.seconds }
    result.cpu = mean(\.cpu)
    result.systemGPUPercent = mean(\.systemGPUPercent)
    result.runtimeGPUMsPerSecond = mean(\.runtimeGPUMsPerSecond)
    result.aiGPUMsPerSecond = mean(\.aiGPUMsPerSecond)
    result.runtimeGPUProcesses = nil
    result.runtimeCPU = mean(\.runtimeCPU)
    result.runtimeRead = total(\.runtimeRead)
    result.runtimeWritten = total(\.runtimeWritten)
    result.directCPU = mean(\.directCPU)
    result.childCPU = mean(\.childCPU)
    result.peakCPUPercent = items.compactMap { $0.machineShare }.max()
    result.peakMemoryBytes = items.compactMap { $0.memory }.max()
    result.systemCPU = mean(\.systemCPU)
    result.read = total(\.read)
    result.written = total(\.written)
    result.direct = total(\.direct)
    result.children = total(\.children)
    result.other = total(\.other)
    result.diskRead = total(\.diskRead)
    result.diskWrite = total(\.diskWrite)
    result.monitorCPU = mean(\.monitorCPU)
    result.monitorWrites = total(\.monitorWrites)
    return result
  }
}
