import CoreServices
import AgentMeterCore
import Foundation

final class Collector {
  let queue = DispatchQueue(label: "usage", qos: .utility)
  let h = History()
  lazy var probe = MacProbe()
  private var cacheRecovery = ResourceCacheRecovery()
  private lazy var files = IndexFileReader(h)
  private lazy var catalog = IndexCatalog(archive)
  private var archive:Archive? { files.archive }
  private var sweep:IndexResult?
  private var incomplete = [String:IndexChunk]()
  private var coverageDirty = false
  var trend = [Load](), samples = [Load]()
  var queueFiles = [URL]()
  var scanned = 0, lastScan = 0, lastPoll = 0
  let defaults = UserDefaults.standard
  var hidden = false
  var interval: Int {
    let floor = hidden && defaults.bool(forKey:"eco") ? 15 : 3
    return max(floor, min(60, defaults.integer(forKey: "interval")))
  }
  @discardableResult
  func commit() -> Bool {
    do {
      let indexing = !queueFiles.isEmpty || !changed.isEmpty
      var coverage:IndexResult?
      if var result = sweep, coverageDirty || files.pending || result.exhausted != indexing {
        result.now = h.now
        result.exhausted = indexing
        for item in incomplete.values { item.add(to:&result) }
        coverage = result
      }
      try files.commit(samples:samples,quotas:h.needsSave ? h.quotas.values.compactMap(\.last) : [],
                       coverage:coverage)
      sweep?.exhausted = indexing
      coverageDirty = false
      samples.removeAll()
      h.issues.remove("Could not save history")
      return true
    } catch {
      h.issues.insert("Could not save history")
      return false
    }
  }
  @discardableResult
  func restore() throws -> Meter? {
    let db = try Archive(write: true)
    let policy = try db.settings()
    if let days = policy["retentionDays"] {
      guard (1...36500).contains(days) else { throw Archive.Failure.incompatible }
      h.setRetention(days, cutoff: policy["retentionCutoff"] ?? 0)
    }
    h.names = db.names()
    h.restoring = true
    defer { h.restoring = false }
    // Only recent responses participate in live turn / helper attribution.
    // Avoid the additional joins over the entire week of retained events.
    let boundary = max(h.since, h.now - 1800)
    try db.visit(h.since,boundary) { id, f in
      h.record(id, f.source, f.model, f.session, f.time, f.counts)
    }
    try db.visit(boundary,h.now+121,helpers:true) { id, f in
      h.record(id,f.source,f.model,f.session,f.time,f.counts,turnKey:f.turnKey)
      if let helper = f.helper { h.child(f.session,helper,f.time,f.model) }
    }
    let archived = try h.restoreTurnSignals(from:db)
    var restored:Meter?
    if let previous = ExecutionSnapshot.read(Meter.self,cache), MonitorCommand.valid(previous) {
      h.resume(previous,excluding:archived)
      restored = previous
    }
    try files.attach(db)
    return restored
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
    if files.pending || !samples.isEmpty || coverageDirty { commit() }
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
    storageWindow.exclude(before:cutoff)
    // Republish through the ordinary sampling loop, including its live status
    // and hardware readings. Do not create another collector or timer.
    lastMinute = 0
    lastWrite = 0
    dirty = true
    return result
  }
  func profile(_ file:URL) -> Int? { catalog.folder(for:file)?.profile }
  var stream: FSEventStreamRef?, changed = Set<String>(), cycle = 0, lastWrite = 0, lastQuotas = 0,
    dirty = true, refreshing = false
  var lastMinute = 0
  private var hot = [String:IndexMetadata]()
  var lastDiscovery = 0
  // Notifications can coalesce during heavy writes. Stat recent files even with a live stream.
  func followRecent() {
    for (path, prior) in hot {
      guard let info = IndexMetadata(path), info.kind == .file, info.mtime / 1_000_000_000 >= h.now - 1800 else {
        hot.removeValue(forKey:path)
        continue
      }
      if info != prior { changed.insert(path) }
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
      for f in (try? fm.contentsOfDirectory(at:dir,includingPropertiesForKeys:[.contentModificationDateKey])) ?? []
        where f.pathExtension == "jsonl" && hot[f.path] == nil {
        guard let info = try? f.resourceValues(forKeys:[.contentModificationDateKey]),
          let date = info.contentModificationDate, stamp(date) >= h.now - 1800 else { continue }
        changed.insert(f.path)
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
    var previous:Meter?
    do {
      try ensureSupport()
      previous = try restore()
    } catch { h.issues.insert("History unavailable") }
    scan()
    if let data = try? Data(contentsOf: qfile),
      let samples = try? JSONDecoder().decode([String: [Sample]].self, from: data)
    {
      // Numeric source positions may have changed since the previous run.
      let changed = Set(previous.map { meter in
        meter.limits.filter { !meter.matchesQuotaBinding($0) }.map(\.provider)
      } ?? [])
      for series in samples.values {
        for var reading in series.suffix(QuotaPace.sampleLimit) where reading.time>=h.quotaStart && reading.time<=h.now+5 {
          if let id=reading.profileKey {
            guard let i=keys.firstIndex(of:id) else { continue }
            reading.provider=i
          } else if reading.provider>=5 { continue }
          guard available.contains(reading.provider), !changed.contains(reading.provider),
                QuotaPolicy.valid(reading) else { continue }
          h.quotas["\(reading.provider)-\(reading.minutes)",default:[]].append(reading)
        }
      }
    }
    // Resume recent readings from an earlier portable sweep. A cursor at
    // EOF cannot recover these from the provider log a second time.
    let series = try? archive?.quotaSeries(Array(sources.indices),now:h.now)
    let rows = series?.observations ?? []
    let retained = previous.map { meter in meter.limits.flatMap { meter.retainedQuotaSamples($0) } } ?? []
    h.quotaEvidence(rows + (series?.evidence ?? []) + retained)
    for sample in rows { h.observe(sample) }
    let roots = catalog.folders.map(\.root).filter { IndexMetadata($0.path)?.kind == .directory }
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
  // Remember only files with outstanding problems. Bound this list even on
  // a broken volume. A full sweep rechecks any overflow as well.
  private func track(_ path:String, _ item:IndexChunk) {
    if incomplete.removeValue(forKey:path) != nil { coverageDirty = true }
    guard item.partial else { return }
    coverageDirty = true
    if incomplete.count < 4096 { incomplete[path] = item }
    else { sweep?.unreadable += 1 }
  }

  func scan() {
    let first = lastScan == 0
    var pending = [(URL,Int)]()
    sweep = IndexResult(now:h.now)
    coverageDirty = true
    incomplete.removeAll()
    func collect() throws {
      sweep?.offline = try catalog.offline(archive)
      for folder in catalog.folders {
        guard let root = IndexMetadata(folder.root.path) else { continue }
        guard root.kind == .directory,
              let entries = fm.enumerator(at:folder.root,includingPropertiesForKeys:[],
                options:.skipsHiddenFiles,errorHandler:{ [weak self] _,_ in
                  self?.sweep?.unreadable += 1
                  return true
                }) else { sweep?.unreadable += 1; continue }
        for case let entry as URL in entries {
          let url = IndexCatalog.normalized(entry)
          let path = url.path
          if catalog.isRoot(path) { entries.skipDescendants(); continue }
          guard folder.accepts(url.lastPathComponent) else { continue }
          guard let info = IndexMetadata(path) else { sweep?.unreadable += 1; continue }
          guard info.kind == .file else { continue }
          let time = info.mtime / 1_000_000_000
          if !folder.database && time >= h.now - 1800 { hot[path] = info }
          let item = try files.readChunk(url,profile:folder.profile,info:info,inspectOnly:true)
          if item.more { pending.append((url,time)) } else { track(path,item) }
        }
      }
    }
    do {
      if let archive { try archive.withSnapshot(collect) } else { try collect() }
    } catch { sweep?.unreadable += 1 }
    if first {
      var budget = 16 * 1024 * 1024
      for path in hot.keys.sorted(by:{ (hot[$0]?.length ?? 0) < (hot[$1]?.length ?? 0) }) where budget > 0 {
        let file = URL(fileURLWithPath:path)
        guard let i = profile(file), sources[i].kind == 0,
              let info = hot[path], info.mtime / 1_000_000_000 >= h.now - 900 else { continue }
        files.logs.recoverTurn(file,i,budget:&budget)
      }
    }
    lastScan = epoch()
    queueFiles = pending.sorted { $0.1 < $1.1 }.map { $0.0 }
    scanned = 0
  }
  func batch() {
    // Back pressure on a failed archive write. Retry the same observations
    // on the next regular poll before staging another chunk.
    if files.shouldCommit && !commit() { batchRunning = false; return }
    let until = ProcessInfo.processInfo.systemUptime + 0.080
    var count = 0
    while count < 50, ProcessInfo.processInfo.systemUptime < until, let f = queueFiles.popLast() {
      count += 1
      if autoreleasepool(invoking:{ read(f) }) { queueFiles.append(f) } else { scanned += 1 }
      if files.shouldCommit && !commit() { batchRunning = false; return }
    }
    if queueFiles.isEmpty {
      batchRunning = false
      commit()
      dirty = true
      return
    }
    queue.asyncAfter(deadline: .now() + 0.10) { self.batch() }
  }
  @discardableResult
  func read(_ event:URL) -> Bool {
    let file = IndexCatalog.normalized(event)
    guard let folder = catalog.folder(for:file), folder.acceptsChange(file),
          let info = IndexMetadata(file.path), info.kind == .file else { return false }
    do {
      let item = try files.readChunk(file,profile:folder.profile,info:info)
      track(file.path,item)
      if !folder.database && info.mtime / 1_000_000_000 >= h.now - 1800 { hot[file.path] = info }
      return item.more
    } catch {
      track(file.path,IndexChunk(unreadable:true))
      return false
    }
  }
  static func terminalJobs(pid:Int32, session:String) -> ([TerminalJob],Bool,UInt64)? {
    StorageWatchMeter.terminalJobs(pid:pid,session:session)
  }
  private var waiting = [Agent]()
  private var statusComplete = true
  private var activeStatus = [URL:Int]()
  private var statusRoots = [Int:URL]()
  private var statusProfiles = [Int]()
  private var statusFiles:FileManager.DirectoryEnumerator?

  // A status file can be replaced during a write. Never follow a redirect,
  // block on a pipe, or hydrate a placeholder while polling for live jobs.
  private static func status(_ url:URL,remaining:inout Int) -> ObjectMap? {
    let flags = O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC
    let parent = open(url.deletingLastPathComponent().path,flags | O_DIRECTORY)
    guard parent >= 0 else { return nil }
    defer { close(parent) }
    var info = stat()
    let name = url.lastPathComponent
    guard fstatat(parent,name,&info,AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG,
          info.st_flags & UInt32(SF_DATALESS) == 0, info.st_uid == geteuid(),
          info.st_size > 0, info.st_size <= min(remaining,131_072) else { return nil }
    let fd = openat(parent,name,flags)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var current = stat()
    guard fstat(fd,&current) == 0, current.st_dev == info.st_dev, current.st_ino == info.st_ino,
          current.st_size == info.st_size else { return nil }
    remaining -= Int(info.st_size)
    let file = FileHandle(fileDescriptor:fd,closeOnDealloc:false)
    guard let bytes = try? file.read(upToCount:Int(info.st_size)+1), bytes.count == info.st_size,
          fstatat(parent,name,&current,AT_SYMLINK_NOFOLLOW) == 0,
          current.st_dev == info.st_dev, current.st_ino == info.st_ino, current.st_size == info.st_size,
          current.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec,
          current.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec else { return nil }
    return try? JSONSerialization.jsonObject(with:bytes) as? ObjectMap
  }

  // Prioritize a fresh check of live status files. Resume discovery on the
  // next pass if a large sessions folder exhausted this poll's budget.
  func busy(limit:Int = 256,budgetMS:Int = 50,
            lookup:(Int32,String) -> ([TerminalJob],Bool,UInt64)? = Collector.terminalJobs) {
    waiting.removeAll(keepingCapacity:true)
    h.clearBusySignals()
    let deadline = DispatchTime.now() + .milliseconds(budgetMS)
    var roots = [Int:URL]()
    for index in available where sources[index].kind == 1 {
      roots[index] = sources[index].configRoot?.appendingPathComponent("sessions",isDirectory:true)
    }
    if roots != statusRoots {
      statusRoots = roots
      activeStatus.removeAll()
      statusProfiles.removeAll()
      statusFiles = nil
    }
    statusComplete = statusProfiles.isEmpty
    if statusComplete { statusProfiles = roots.keys.sorted(by:>) }
    var bytes = 2*1024*1024, entries = limit
    let previous = activeStatus
    activeStatus.removeAll(keepingCapacity:true)
    func check(_ index:Int,_ file:URL) {
      guard let obj = Self.status(file,remaining:&bytes),
            let sid = obj["sessionId"] as? String, (1...128).contains(sid.utf8.count), !sid.utf8.contains(0),
            let pid = obj["pid"] as? Int32, pid > 0 else { statusComplete = false; return }
      guard let (jobs,partial,born) = lookup(pid,sid) else { return }
      let k = keys[index]+"-" + sid.suffix(10)
      let stamp = obj["statusUpdatedAt"] as? Int ?? 0
      let started = stamp > 10_000_000_000 ? stamp / 1000 : stamp
      let status = obj["status"] as? String ?? ""
      if let signal = ExecutionSnapshot.waitSignal(status), started >= Int(born / 1_000_000),
         started <= h.now, started >= (h.lastSeen[k]?.last ?? 0) {
        waiting.append(Agent(jobs:jobs, processBorn:born, jobsPartial:partial, signal:signal,
          processID:Int(pid), id:k, provider:index, model:h.lastSeen[k]?.model ?? "Claude", last:started))
      } else {
        guard status == "busy" || !jobs.isEmpty else { return }
        // A verified output descriptor can independently establish a live job.
        if jobs.isEmpty && started > 0 && started < Int(born / 1_000_000) { return }
        h.claudeBusy(String(k), started, pid:Int(pid),provider:index)
        if !jobs.isEmpty || (started > 0 && started <= h.now + 5) { h.lastSeen[k]?.processBorn = born }
        h.lastSeen[k]?.jobs = jobs
        h.lastSeen[k]?.jobsPartial = partial
        if status != "busy" {
          h.lastSeen[k]?.signal = "Live Claude terminal jobs"
          h.lastSeen[k]?.busySince = jobs.first?.start
        }
        if h.names[k] == nil, let title = obj["name"] as? String { h.name(k,title) }
      }
      if activeStatus.count < limit/2 { activeStatus[file] = index }
    }
    for (file,index) in previous {
      guard entries > 0, bytes > 0, DispatchTime.now() < deadline else { statusComplete = false; break }
      entries -= 1
      check(index,file)
    }
    while let index = statusProfiles.last, let directory = roots[index] {
      guard entries > 0, bytes > 0, DispatchTime.now() < deadline else { statusComplete = false; break }
      if statusFiles == nil {
        var info = stat()
        let found = lstat(directory.path,&info) == 0
        guard found && info.st_mode & S_IFMT == S_IFDIR else {
          if found || errno != ENOENT { statusComplete = false }
          statusProfiles.removeLast()
          continue
        }
        statusFiles = fm.enumerator(at:directory,includingPropertiesForKeys:[],
          options:.skipsSubdirectoryDescendants,errorHandler:{ [weak self] _,_ in
            self?.statusComplete = false
            return false
          })
        if statusFiles == nil { statusComplete = false }
      }
      guard let file = statusFiles?.nextObject() as? URL else {
        statusProfiles.removeLast()
        statusFiles = nil
        continue
      }
      entries -= 1
      if file.pathExtension == "json", previous[file] != index { check(index,file) }
    }
    for i in sources.indices where sources[i].kind==1 && sources[i].enabled {
      for l in QuotaBridge.receipts(i,now:h.now) where l.time <= h.now + 5 {
        if let prior = h.quotas["\(i)-\(l.minutes)"]?.last {
          if l.time >= prior.time && !QuotaPace.sameReading(prior,l) { dirty = true }
        } else { dirty = true }
        h.observe(l)
      }
    }
  }
  func applyWaiting(to data:inout ViewData) {
    data.applyWaiting(waiting)
    if !statusComplete {
      if waiting.isEmpty { data.meter.waiting = nil }
      data.meter.problems.append("Claude session status coverage is incomplete.")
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
      let week = h.quotas["\(i)-10080"]?.last, five = h.quotas["\(i)-300"]?.last
      if !force && QuotaPolicy.coveredByReceipts(i,five:five,week:week,now:now,cadence:cadence) { continue }
      if age >= 0 && age < (force ? 15 : cadence) { continue }
      checking.insert(key)
      let override = kind == 1 ? PlanProbe.claudeOverride(sources[i],root:root) : (i < 2 ? nil : root)
      DispatchQueue.global(qos:.utility).async {
        let (limits,problem) = PlanProbe.run(kind==1,root:override)
        self.queue.async {
          self.checking.remove(key)
          self.checked[key] = epoch()
          guard self.defaults.bool(forKey:"check"+family) else { return }
          self.h.now = epoch()
          self.h.issues = self.h.issues.filter { !$0.hasPrefix(key + " quota") }
          if let problem { self.h.issues.insert(i<2 ? problem : key+" quota unavailable for "+providers[i]) }
          for var l in limits {
            l.provider = i
            l.profileKey = keys[i]
            self.h.observe(l)
          }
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
  // Encode both snapshots before replacing either one. Readers match the
  // real capture times and never infer a pair across polls. Return whether
  // the regular archive commit is due, even if the cache write failed.
  func publishSnapshots(_ data:ViewData, lowWrite:Bool, cadence:Int) -> Bool {
    let scheduled = h.now < lastWrite || h.now - lastWrite >= max(lowWrite ? 60 : 15,cadence)
      || (dirty && queueFiles.isEmpty)
    guard scheduled || cacheRecovery.shouldPublish(data.impact?.load) else { return false }
    do {
      let encoder = JSONEncoder()
      let usage = try encoder.encode(h.cachedMeter(data.meter))
      if let impact = data.impact {
        try encoder.encode(impact).write(to:Impact.file,options:.atomic)
      } else if fm.fileExists(atPath:Impact.file.path) {
        try fm.removeItem(at:Impact.file)
      }
      try usage.write(to:cache,options:.atomic)
      cacheRecovery.didPublish(data.impact?.load)
      if scheduled { lastWrite = h.now; dirty = false }
      h.issues.remove("Cannot save CLI snapshot")
    } catch { h.issues.insert("Cannot save CLI snapshot") }
    if h.now / 60 != lastMinute {
      do {
        try HubRole.write(JSONEncoder().encode(data.time),Timeline.file)
        lastMinute = h.now / 60
        h.issues.remove("Cannot save timeline")
      } catch { h.issues.insert("Cannot save timeline") }
    }
    return scheduled
  }

  /// Clear the dirty flag only after a successful commit pass and quota
  /// snapshot. A failed replacement is retried on the next
  /// scheduled commit after a minute, never on each process poll.
  func persistQuotaSnapshot() {
    let message = "Cannot save quota history"
    let delay = h.issues.contains(message) ? 60 : 300
    guard h.needsSave,h.now < lastQuotas || h.now-lastQuotas >= delay else { return }
    lastQuotas = h.now
    do {
      try HubRole.write(JSONEncoder().encode(h.quotas),qfile)
      h.needsSave = false
      h.issues.remove(message)
    } catch { h.issues.insert(message) }
  }

  // Time spent projecting and saving this observation is part of the
  // poll interval. If that work overruns, queue one pass and skip missed ticks.
  static func nextPoll(acquired:DispatchTime,interval:Int,now:DispatchTime = .now()) -> DispatchTime {
    max(now,acquired + .seconds(interval))
  }

  func run() {
    var acquired = DispatchTime.now()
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
        if files.shouldCommit && !commit() { break }
        changed.remove(path)
        if read(URL(fileURLWithPath:path)) { changed.insert(path) }
      }
      // Resolve session files before the sample. Keep the wall stamp and
      // uptime together at acquisition, including after slow file reads.
      h.tick(epoch())
      busy()
      if wasBusy != Set(h.lastSeen.values.filter { $0.running }.map { $0.id }) { dirty = true }
      let measurement: Impact?
      if defaults.bool(forKey: "monitor") {
        let custom = Set(
          (defaults.string(forKey: "extra") ?? "").lowercased().split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces)
          })
        if probe.tracker.last.isEmpty { dirty = true }
        let children = defaults.bool(forKey: "children")
        acquired = .now()
        measurement = probe.sample(children:children,extra:custom)
      } else {
        acquired = .now()
        measurement = nil
      }
      h.tick(measurement?.load.t ?? epoch())
      var data = h.snapshot(reuseTimeline: h.now / 60 == lastMinute)
      applyWaiting(to:&data)
      data.meter.checks = checked
      data.indexing = queueFiles.count
      data.scanned = scanned
      data.names = h.names
      if data.indexing > 0 { data.meter.problems.append("Indexing local history") }
      else if !incomplete.isEmpty || (sweep?.offline ?? 0) > 0 || (sweep?.unreadable ?? 0) > 0 {
        data.meter.problems.append("Usage index is incomplete.")
      }
      if var impact = measurement {
        let l = impact.load
        if l.seconds > 0 && l.seconds <= 95 {
          trend.append(l)
          trend.removeAll { $0.t < h.now - 3600 }
        }
        impact.thresholds = ResourceThresholds(
          cpu: defaults.integer(forKey: "cpu"), memory: defaults.integer(forKey: "ram"),
          writes: defaults.integer(forKey: "writes"))
        data.meter.attach(impact)
        data.impact = impact
        data.trend = trend
      } else {
        if !probe.tracker.last.isEmpty { probe = MacProbe(); dirty = true }
        trend.removeAll()
      }
      // The live pair can be read while storage attribution, capacity checks
      // and the archive transaction run on this same serial writer queue.
      let scheduled = publishSnapshots(data,lowWrite:defaults.bool(forKey:"lowWrite"),cadence:interval)
      if let impact = data.impact {
        storageWindow.observe(impact,profile:support,meter:data.meter)
      } else { storageWindow.flush(capacity:false) }
      if !storageWindow.pending.isEmpty {
        samples.append(contentsOf:storageWindow.pending)
        if samples.count > 60 { samples.removeFirst(samples.count-60) }
        storageWindow.committed()
      }
      if scheduled && commit() { persistQuotaSnapshot() }
      let timers = TimerEvidence.withReadings(meter:data.meter,impact:data.impact) {
        TimerStore.observe(now:h.now,deliver:WatchdogNotices.available && defaults.bool(forKey:"notifyTimers"))
      }
      data.timers = timers.summary
      if !timers.events.isEmpty { WatchdogNotices.post(count:timers.events.count) }
      let copy = data
      DispatchQueue.main.async { self.publish?(copy) }
      cycle += 1
    }
    queue.asyncAfter(deadline: Self.nextPoll(acquired:acquired,interval:interval)) { self.run() }
  }
  var batchRunning = false
  private var storageWindow = StorageWindow()
  static func average(_ items: [Load]) -> Load { Load.rollup(items) }
}
