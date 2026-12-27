import CoreServices
import AgentMeterCore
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
      h.helperLinks.removeAll()
      h.labEvents.removeAll()
      h.pending.removeAll()
      h.timings.removeAll()
      h.turns.removeAll()
      h.toolCalls.removeAll()
      samples.removeAll()
      return
    }
    do {
      try archive.save(h.pending, changes: changes, samples: samples, names: h.renamed, timings: h.timings, toolCalls: h.toolCalls, helperLinks:h.helperLinks, labEvents:h.labEvents, turns:h.turns,
        quotas:h.needsSave ? h.quotas.values.compactMap(\.last) : [])
      h.helperLinks.removeAll()
      h.labEvents.removeAll()
      h.timings.removeAll()
      h.turns.removeAll()
      h.toolCalls.removeAll()
      h.renamed.removeAll()
      changes.removeAll()
      samples.removeAll()
      h.pending.removeAll()
      h.issues.remove("Could not save history")
    } catch { h.issues.insert("Could not save history") }
  }
  func restore() throws {
    let db = try Archive(write: true)
    let policy = try db.settings()
    if let days = policy["retentionDays"] {
      guard (1...36500).contains(days) else { throw Archive.Failure.incompatible }
      h.setRetention(days, cutoff: policy["retentionCutoff"] ?? 0)
    }
    archive = db
    positions = try db.positions()
    h.names = db.names()
    h.restoring = true
    defer { h.restoring = false }
    try db.visit(h.since, h.now + 121) { id, f in
      h.record(id, f.source, f.model, f.session, f.time, f.counts)
    }
    if let data = try? Data(contentsOf:cache), let previous = try? JSONDecoder().decode(Meter.self,from:data),
       previous.matchesProfiles { h.resume(previous) }
  }

  /// The running collector owns the writer lock. Never contend with our own
  /// lock or mutate a second connection behind the collector's live caches.
  func applyRetention(_ days: Int?, revision: String) throws -> [String: Any] {
    dispatchPrecondition(condition: .onQueue(queue))
    guard lockFD >= 0, let archive else {
      throw EngineFailure("This window does not own the index. Quit the other collector and reopen AgentMeter.", 2)
    }
    guard queueFiles.isEmpty, !batchRunning else {
      throw EngineFailure("Indexing is in progress. Wait for it to finish, then preview retention again.", 2)
    }
    if !h.pending.isEmpty || !changes.isEmpty || !samples.isEmpty || !h.renamed.isEmpty ||
       !h.toolCalls.isEmpty || !h.turns.isEmpty || !h.helperLinks.isEmpty || !h.timings.isEmpty || !h.labEvents.isEmpty {
      commit()
    }
    guard !h.issues.contains("Could not save history") else {
      throw EngineFailure("Pending history could not be saved. Check storage and preview the change again.", 2)
    }
    let now = epoch()
    let result = try IndexCommand.applyRetention(days, revision: revision, to: archive, now: now)
    h.tick(now)
    let cutoff = result["cutoff"] as? Int ?? 0
    h.setRetention(days, cutoff: cutoff)
    h.names = archive.names()
    trend.removeAll { $0.t < cutoff }
    window.removeAll { $0.t < cutoff }
    // Republish through the ordinary sampling loop, including its live status
    // and hardware readings. Do not create another collector or timer.
    lastMinute = 0
    lastWrite = 0
    dirty = true
    return result
  }
  lazy var ag = AGReader(h)
  lazy var logs = LogReader(h)
  private var recoveredResponses = Set<String>()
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
      } else if info.st_size != size || positions["mtime:" + path] != info.st_mtimespec.tv_sec * 1_000_000_000 + info.st_mtimespec.tv_nsec
        || positions["inode:" + path] != Int(truncatingIfNeeded:info.st_ino) {
        changed.insert(path)
      }
    }
    guard h.now - lastDiscovery >= 30 else { return }
    lastDiscovery = h.now
    // Poll only active project folders when Claude writes new subagent files.
    var folders = Set<URL>()
    for path in hot.keys {
      let file = URL(fileURLWithPath:path)
      guard let i = profile(file), sources[i].kind == 1 else { continue }
      let directory = file.deletingLastPathComponent()
      if directory.lastPathComponent == "subagents" { folders.insert(directory) }
      else {
        folders.insert(directory)
        folders.insert(file.deletingPathExtension().appendingPathComponent("subagents"))
      }
    }
    for dir in folders where (try? dir.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) == false {
      for f in (try? fm.contentsOfDirectory(at:dir,includingPropertiesForKeys:[.contentModificationDateKey])) ?? []
        where f.pathExtension == "jsonl" && hot[f.path] == nil {
        if let date = try? f.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate,
           stamp(date) >= h.now - 1800 { changed.insert(f.path) }
      }
    }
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
  // Only the Mac collector writes snapshots. Readers and the status line stay independent.
  private var lockFD:Int32 = -1
  func start() {
    queue.async { self.acquire(12) }
  }
  func claimWriter() throws -> Bool {
    dispatchPrecondition(condition: .onQueue(queue))
    guard lockFD == -1 else { return false }
    try ensureSupport()
    let fd = open(support.appendingPathComponent("collector.lock").path,
                  O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw Archive.Failure.database }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      close(fd)
      return false
    }
    lockFD = fd
    return true
  }
  private func acquire(_ attempts:Int) {
    guard lockFD == -1 else { return }
    do {
      if try claimWriter() {
        DispatchQueue.main.async { self.onAcquired?() }
        begin()
        return
      }
      // Save and reopen briefly overlaps the outgoing app.
      if attempts > 0 {
        queue.asyncAfter(deadline:.now()+0.25) { self.acquire(attempts-1) }
      } else {
        DispatchQueue.main.async {
          if self.onDuplicate?() != true {
            self.onBlocked?("The collector is busy. Open AgentMeter from the menu bar, or quit the previous copy before updating.")
          }
        }
      }
    } catch {
      DispatchQueue.main.async { self.onBlocked?("AgentMeter cannot access its Application Support folder.") }
    }
  }
  var onAcquired: (()->Void)?
  var onDuplicate: (()->Bool)?
  var onBlocked: ((String)->Void)?
  deinit { if lockFD >= 0 { close(lockFD) } }
  func begin() {
    do {
      try ensureSupport()
      try restore()
    } catch { h.issues.insert("History unavailable") }
    scan()
    if let data = try? Data(contentsOf: qfile),
      let samples = try? JSONDecoder().decode([String: [Sample]].self, from: data)
    {
      // Numeric source positions may have changed since the previous run.
      for series in samples.values {
        for var reading in series where reading.time>=h.quotaStart {
          if let id=reading.profileKey {
            guard let i=keys.firstIndex(of:id) else { continue }
            reading.provider=i
          } else if reading.provider>=5 { continue }
          guard available.contains(reading.provider) else { continue }
          h.quotas["\(reading.provider)-\(reading.minutes)",default:[]].append(reading)
        }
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
        // One incremental pass over today's pre-upgrade helper logs only.
        let recover = (kind == 1 && url.pathComponents.contains("subagents") && t >= h.today
          && positions["helper1:" + url.path] != info.fileSize)
          || (kind == 0 && t >= h.today && h.names[keys[i] + "-" + sessionID(url,0)] == nil && first)
        if !recover && url.pathExtension == "jsonl" && positions["j\(kind):" + url.path] == info.fileSize,
           t < h.now - 1800, positions["mtime:" + url.path].map({ $0 / 1_000_000_000 == t }) ?? true {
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
    if first {
      var budget = 16 * 1024 * 1024
      for path in hot.keys.sorted(by:{ (hot[$0] ?? 0) < (hot[$1] ?? 0) }) where budget > 0 {
        let file = URL(fileURLWithPath:path)
        guard let i = profile(file), sources[i].kind == 0,
              let date = try? file.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate,
              stamp(date) >= h.now - 900 else { continue }
        logs.recoverTurn(file,i,budget:&budget)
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
    if h.pending.count >= 2500 || h.helperLinks.count >= 2500 || h.turns.count >= 2500 ||
       h.labEvents.count >= 2500 || changes.count >= 500 { commit() }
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
      let helper = kind == 1 && f.pathComponents.contains("subagents")
        && (info.contentModificationDate.map(stamp) ?? 0) >= h.today
      let linkKey = "helper1:" + f.path
      logs.offsets[f.path] = UInt64(max(0, positions[helper ? linkKey : key] ?? 0))
      var metadata = stat()
      guard stat(f.path,&metadata) == 0 else { return }
      let inode = Int(truncatingIfNeeded:metadata.st_ino)
      if let old = positions["inode:" + f.path], old != inode { logs.offsets[f.path] = 0 }
      logs.checkpoints[f.path] = positions["check:" + f.path]
      if kind == 0, let archive, recoveredResponses.insert(f.path).inserted {
        try? logs.resumeResponse(f, i, from:archive)
      }
      let discardKey = "discard:" + f.path
      if positions[discardKey] == 1 && (logs.offsets[f.path] ?? 0) > 0 { logs.discarding.insert(f.path) }
      else { logs.discarding.remove(f.path) }
      logs.read(f, kind == 1, profile: i)
      if logs.discarding.contains(f.path) || positions[discardKey] == 1 {
        position(discardKey, logs.discarding.contains(f.path) ? 1 : 0)
      }
      if let checkpoint = logs.checkpoints[f.path] { position("check:" + f.path,checkpoint) }
      position("inode:" + f.path,inode)
      position("mtime:" + f.path,metadata.st_mtimespec.tv_sec * 1_000_000_000 + metadata.st_mtimespec.tv_nsec)
      if let offset = logs.offsets[f.path] {
        if helper { position(linkKey,Int(offset)) }
        if !helper || !logs.more.contains(f.path) || Int(offset) > (positions[key] ?? 0) { position(key, Int(offset)) }
      }
      if let date = info.contentModificationDate, stamp(date) > h.now - 1800 {
        hot[f.path] = UInt64(info.fileSize ?? 0)
      }
    }
  }
  static func terminalJobs(pid:Int32, session:String) -> ([TerminalJob],Bool,UInt64)? {
    guard !session.utf8.contains(0) else { return nil }
    var rows = [AMJob](repeating:AMJob(), count:256)
    var partial:Int32 = 0
    var ownerBorn:UInt64 = 0
    let n = am_claude_jobs_snapshot(pid,session,&rows,256,&partial,&ownerBorn)
    guard n >= 0 else { return nil }
    let jobs = rows.prefix(Int(n)).map { row -> TerminalJob in
      let id = withUnsafeBytes(of: row.key) { String(decoding:$0.prefix { $0 != 0 },as:UTF8.self) }
      let labels = ["Codex","Antigravity","Claude","Other AI"]
      let tools = labels.indices.filter { row.tools & (1 << $0) != 0 }.map { labels[$0] }
      return TerminalJob(id:id,pid:Int(row.pid),start:Int(row.start),tools:tools,processBorn:row.born)
    }
    return (jobs.sorted { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start },partial != 0,ownerBorn)
  }
  private var waiting = [Agent]()
  func busy() {
    waiting.removeAll(keepingCapacity:true)
    for (k, a) in h.lastSeen
    where a.running && (sources[a.provider].kind != 0 || h.now - a.last > 900) {
      h.lastSeen[k]?.jobs = nil
      h.lastSeen[k]?.jobsPartial = nil
      h.lastSeen[k]?.running = false
      h.lastSeen[k]?.busySince = nil
      h.lastSeen[k]?.processID = nil
      h.lastSeen[k]?.processBorn = nil
      h.lastSeen[k]?.signal = nil
    }
    for index in available where sources[index].kind==1 {
      guard let dir=sources[index].configRoot?.appendingPathComponent("sessions") else { continue }
      for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
      where f.pathExtension == "json" {
        guard let d = try? Data(contentsOf: f),
          let obj = try? JSONSerialization.jsonObject(with: d) as? ObjectMap,
          let sid = obj["sessionId"] as? String, !sid.isEmpty,
          let pid = obj["pid"] as? Int32, pid > 0,
          let (jobs,partial,born) = Self.terminalJobs(pid:pid,session:sid)
        else { continue }
        let k = keys[index]+"-" + sid.suffix(10)
        let stamp = obj["statusUpdatedAt"] as? Int ?? 0
        let started = stamp > 10_000_000_000 ? stamp / 1000 : stamp
        let status = obj["status"] as? String ?? ""
        if let signal = ExecutionSnapshot.waitSignal(status), started >= Int(born / 1_000_000),
           started <= h.now, started >= (h.lastSeen[k]?.last ?? 0) {
          waiting.append(Agent(jobs:jobs, processBorn:born, jobsPartial:partial, signal:signal,
            processID:Int(pid), id:k, provider:index, model:h.lastSeen[k]?.model ?? "Claude", last:started))
          continue
        }
        guard status == "busy" || !jobs.isEmpty else { continue }
        // A recycled PID may still have a stale session file. A verified output
        // descriptor for this session can independently establish a live job.
        if jobs.isEmpty && started > 0 && started < Int(born / 1_000_000) { continue }
        h.claudeBusy(String(k), started, pid:Int(pid),provider:index)
        if !jobs.isEmpty || (started > 0 && started <= h.now + 5) {
          h.lastSeen[k]?.processBorn = born
        }
        h.lastSeen[k]?.jobs = jobs
        h.lastSeen[k]?.jobsPartial = partial
        if obj["status"] as? String != "busy" {
          h.lastSeen[k]?.signal = "Live Claude terminal jobs"
          h.lastSeen[k]?.busySince = jobs.first?.start
        }
        if h.names[k] == nil, let title = obj["name"] as? String { h.name(k, title) }
      }
    }
    for i in sources.indices where sources[i].kind==1 && sources[i].enabled {
      for l in ClaudeFeed.readings(i) {
        if l.time > (h.quotas["\(i)-\(l.minutes)"]?.last?.time ?? 0) { dirty=true }
        h.observe(l)
      }
    }
  }
  var checking = Set<String>()
  var checked = [String:Int]()
  func checkPlans(force:Bool = false) {
    let now = epoch()
    let cadence = max(60,min(300,defaults.integer(forKey:"planSeconds")))
    if defaults.bool(forKey:"poll"), (available.contains(2) || available.contains(3)),
       now < lastPoll || now-lastPoll >= (force ? 15 : cadence) {
      lastPoll = now
      poll()
    }
    for i in sources.indices where [0,1].contains(sources[i].kind) {
      let kind=sources[i].kind
      let family=kind==1 ? "Claude":"Codex"
      let key=i<2 ? family : keys[i]
      guard sources[i].enabled, let root=sources[i].configRoot,
            (i<2 || available.contains(i)), defaults.bool(forKey:"check"+family) else {
        checked.removeValue(forKey:key)
        h.issues = h.issues.filter { !$0.hasPrefix(key+" quota") }
        continue
      }
      guard checking.count<2, !checking.contains(key) else { continue }
      let age = now - (checked[key] ?? 0)
      let local = h.quotas["\(i)-10080"]?.last
      if !force && local?.feed == nil, let local, local.valid(now), now-local.time < min(120,cadence) { continue }
      if age >= 0 && age < (force ? 15 : cadence) { continue }
      checking.insert(key)
      DispatchQueue.global(qos:.utility).async {
        let (limits,problem) = PlanProbe.run(kind==1,root:i<2 ? nil : root)
        self.queue.async {
          self.checking.remove(key)
          self.checked[key] = epoch()
          guard self.defaults.bool(forKey:"check"+family) else { return }
          self.h.now = epoch()
          self.h.issues = self.h.issues.filter { !$0.hasPrefix(key + " quota") }
          if let problem { self.h.issues.insert(i<2 ? problem : key+" quota unavailable for "+providers[i]) }
          for var l in limits { l.provider=i; self.h.observe(l) }
          self.dirty = true
        }
      }
    }
  }
  func poll() {
    guard !refreshing else { return }
    refreshing = true
    DispatchQueue.global(qos: .background).async {
      let (readings,problem) = PlanProbe.read(.agy)
      self.queue.async {
        self.h.now = epoch()
        if self.defaults.bool(forKey:"poll") {
          for reading in readings { self.h.observe(reading) }
          if problem != nil { self.h.issues.insert("AG quota unavailable") }
          else { self.h.issues.remove("AG quota unavailable") }
        }
        self.checked["Antigravity"] = epoch()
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
        checked.removeValue(forKey:"Antigravity")
      }
      checkPlans()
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
      if !waiting.isEmpty {
        data.meter.waiting = waiting
        let ids = Set(waiting.map(\.id))
        data.meter.recent.removeAll { ids.contains($0.id) }
      }
      data.meter.checks = checked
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
        data.meter.attach(impact)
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
    result.workerProcesses = nil
    // Integrate only measured intervals. A measured zero is different from a gap.
    let observed = items.reduce(0.0) { $0 + ($1.runtimeObservedSeconds ?? 0) }
    let cpuTime = items.reduce(0.0) { $0 + ($1.runtimeCPU ?? 0) * ($1.runtimeObservedSeconds ?? 0) }
    result.runtimeObservedSeconds = observed
    result.runtimeCPU = observed > 0 ? cpuTime / observed : nil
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
