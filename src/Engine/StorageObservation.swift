import Foundation
import AgentMeterCore

/// Private local supplements to a minute's existing machine record. Never
/// include PIDs, paths, arguments, titles or recorded session identifiers.
/// Older archives have no supplement. Roll up only paired counter deltas.
struct StorageEvidence: Codable {
  struct Key: Hashable {
    let provider: String
    let executable: String
    let child: Bool

    static func label(_ value: String) -> String {
      guard !value.isEmpty, value.utf8.count <= 96,
            !value.contains("/"), !value.contains("\\"),
            !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
      else { return "Unknown" }
      return value
    }
    init(_ provider: String, _ executable: String, _ child: Bool) {
      self.provider = Self.label(provider)
      self.executable = Self.label(executable)
      self.child = child
    }
  }

  struct Writer: Codable {
    let provider: String
    let name: String
    let child: Bool
    var write: Int?
    var read: Int?
    var samples: Int
    var key: Key { Key(provider, name, child) }
    enum CodingKeys: String, CodingKey {
      case provider = "p", name = "n", child = "c", write = "w", read = "r", samples = "s"
    }

    init(_ key: Key, write: Int?, read: Int?, samples: Int = 1) {
      provider = key.provider
      name = key.executable
      child = key.child
      self.write = write
      self.read = read
      self.samples = samples
    }
    static func descending(_ a: Writer, _ b: Writer) -> Bool {
      if a.write != b.write { return (a.write ?? -1) > (b.write ?? -1) }
      if a.read != b.read { return (a.read ?? -1) > (b.read ?? -1) }
      if a.provider != b.provider { return a.provider < b.provider }
      if a.name != b.name { return a.name < b.name }
      return !a.child && b.child
    }
  }

  /// Archive size stays bounded even if a build spawns many different tools.
  /// The overall bytes are independent of the ranked breakdown.
  struct Ranking {
    var entries = [Key:Writer]()
    var truncated = false

    mutating func add(_ item: Writer) {
      guard (item.write ?? 0) >= 0, (item.read ?? 0) >= 0,
            (item.write ?? 0) > 0 || (item.read ?? 0) > 0, item.samples > 0 else { return }
      let key = item.key
      if let old = entries[key] {
        let (count, overflow) = old.samples.addingReportingOverflow(item.samples)
        let written = measuredSum([old.write,item.write])
        let read = measuredSum([old.read,item.read])
        if overflow || (written == nil && old.write != nil) || (read == nil && old.read != nil) {
          truncated = true
          return
        }
        entries[key] = Writer(key, write:written, read:read, samples:count)
      } else if entries.count < 4096 {
        entries[key] = Writer(key,write:item.write,read:item.read,samples:item.samples)
      } else {
        truncated = true
      }
    }
    func top(_ n: Int) -> [Writer] { Array(entries.values.sorted(by:Writer.descending).prefix(n)) }
  }

  static let maximumWriters = 16
  #if os(Windows)
  static let kind = "transfer"
  #elseif os(Linux) || os(macOS)
  static let kind = "storage"
  #else
  static let kind = "unknown"
  #endif
  var basis: String = Self.kind
  var host = 0.0
  var observed = 0.0
  var matched = 0.0
  var matchedHost: Int?
  var matchedProcess: Int?
  var peak: Double?
  var peakAt: Int?
  var sampled = 0
  var missing = 0
  // A lost endpoint is already included in missing. Only scalar counts
  // survive the poll. Older collectors did not distinguish these gaps.
  var lostProcessEndpoints:Int?
  var lostChildEndpoints:Int?
  var endpointCoveragePartial:Bool?
  // A mixed minute can retain matched subtotals from its clean polls.
  // Older minutes with gaps did not separate those contributions.
  var matchedExcludesGaps:Bool?
  var usableMatch:Bool { missing == 0 || matchedExcludesGaps == true }
  var directOnly = false
  var truncated = false
  var writers: [Writer] = []
  var work:[StorageWork]?
  var workLimited:Bool?
  var linuxTaskIO:Bool?
  var available: Int?
  var capacity: Int?

  /// A rollup emits one entry per process group. An inconsistent breakdown
  /// must not rewrite, exceed or duplicate the independent whole counters.
  func consistentWriters(_ load:Load) -> Bool {
    guard writers.count <= Self.maximumWriters else { return false }
    var seen = Set<Key>()
    var writes = load.written, reads = load.read, roots = load.direct, children = load.children
    func consume(_ n:Int?,from remaining:inout Int?) -> Bool {
      guard let n else { return true }
      guard n >= 0 else { return false }
      guard let limit = remaining else { return true }
      guard n <= limit else { return false }
      remaining = limit-n
      return true
    }
    for row in writers {
      guard seen.insert(row.key).inserted, row.samples > 0,
            (row.write ?? 0) > 0 || (row.read ?? 0) > 0,
            consume(row.write,from:&writes), consume(row.read,from:&reads) else { return false }
      if row.child {
        guard consume(row.write,from:&children) else { return false }
      } else if !consume(row.write,from:&roots) { return false }
    }
    return true
  }

  init() {}

  /// Ranking and launch detail occupy most of an active minute. Decode them
  /// only when requested, retaining the same scalar types and required fields
  /// for aggregate reports. Ordinary archive clients always get the full row.
  enum Detail { case totals, work, all }
  static let detailKey = CodingUserInfoKey(rawValue:"AgentMeter.storageDetail")!
  init(from decoder:Decoder) throws {
    let fields = try decoder.container(keyedBy:CodingKeys.self)
    basis = try fields.decode(String.self,forKey:.basis)
    host = try fields.decode(Double.self,forKey:.host)
    observed = try fields.decode(Double.self,forKey:.observed)
    matched = try fields.decode(Double.self,forKey:.matched)
    matchedHost = try fields.decodeIfPresent(Int.self,forKey:.matchedHost)
    matchedProcess = try fields.decodeIfPresent(Int.self,forKey:.matchedProcess)
    peak = try fields.decodeIfPresent(Double.self,forKey:.peak)
    peakAt = try fields.decodeIfPresent(Int.self,forKey:.peakAt)
    sampled = try fields.decode(Int.self,forKey:.sampled)
    missing = try fields.decode(Int.self,forKey:.missing)
    lostProcessEndpoints = try fields.decodeIfPresent(Int.self,forKey:.lostProcessEndpoints)
    lostChildEndpoints = try fields.decodeIfPresent(Int.self,forKey:.lostChildEndpoints)
    endpointCoveragePartial = try fields.decodeIfPresent(Bool.self,forKey:.endpointCoveragePartial)
    matchedExcludesGaps = try fields.decodeIfPresent(Bool.self,forKey:.matchedExcludesGaps)
    directOnly = try fields.decode(Bool.self,forKey:.directOnly)
    truncated = try fields.decode(Bool.self,forKey:.truncated)
    workLimited = try fields.decodeIfPresent(Bool.self,forKey:.workLimited)
    linuxTaskIO = try fields.decodeIfPresent(Bool.self,forKey:.linuxTaskIO)
    available = try fields.decodeIfPresent(Int.self,forKey:.available)
    capacity = try fields.decodeIfPresent(Int.self,forKey:.capacity)
    let detail = decoder.userInfo[Self.detailKey] as? Detail ?? .all
    if detail == .all { writers = try fields.decode([Writer].self,forKey:.writers) }
    else { _ = try fields.nestedUnkeyedContainer(forKey:.writers) }
    if detail != .totals { work = try fields.decodeIfPresent([StorageWork].self,forKey:.work) }
    else if fields.contains(.work), try !fields.decodeNil(forKey:.work) {
      _ = try fields.nestedUnkeyedContainer(forKey:.work)
    }
  }

  init(_ sample: Impact, batch:StorageWork.Batch? = nil) {
    let l = sample.load
    guard am_process_seconds(l.seconds) else { return }
    directOnly = sample.includeChildren == false
    // An incomplete process survey does not say how many candidates were
    // omitted. Preserve measured deltas without inventing a loss count.
    let surveyGap = l.processScopeComplete == false ||
      batch?.incompleteInventory == true || batch?.priorIncomplete == true
    if surveyGap { endpointCoveragePartial = true }
    #if os(Linux)
    linuxTaskIO = sample.ioSource == "Linux paired task storage counters"
    #endif
    if let batch {
      work = batch.leading
      workLimited = batch.truncated ? true : nil
      if batch.endpointsChecked {
        lostProcessEndpoints = batch.departed
        lostChildEndpoints = batch.departedChildren
        missing = batch.departed
      }
      if !batch.endpointsChecked || (!directOnly && batch.departedChildren == nil) {
        endpointCoveragePartial = true
      }
    }
    var ranking = Ranking()
    var ambiguousGaps = Set<Int>()
    let deduplicate = batch?.incompleteInventory == true && sample.rows.count <= StorageWorkTracker.processLimit
    for row in sample.rows where !directOnly || !row.child {
      if row.written != nil { sampled += 1 }
      if row.written == nil || row.taskIOPartial == true {
        if !deduplicate || ambiguousGaps.insert(row.id).inserted { missing += 1 }
      }
      guard (row.written ?? 0) > 0 || (row.read ?? 0) > 0 else { continue }
      ranking.add(Writer(Key(row.provider,row.name,row.child),write:row.written,read:row.read))
    }
    writers = ranking.top(Self.maximumWriters)
    truncated = ranking.truncated || ranking.entries.count > writers.count
    if let linked = l.linked, linked > sample.rows.count {
      missing += min(1_000_000,linked - sample.rows.count)
    }
    if let bytes = l.diskWrite, bytes >= 0 { host = l.seconds }
    if let bytes = l.written, bytes >= 0 {
      observed = l.seconds
      peak = Double(bytes) / l.seconds
      peakAt = l.t
      // Keep every measured delta, including verified Linux thread starts.
      // Compare with host bytes only when the poll has no known gaps.
      if host > 0 && basis == "storage" && missing == 0 && !surveyGap {
        matched = l.seconds
        matchedHost = l.diskWrite
        matchedProcess = bytes
      }
    }
  }

  init(_ items: [StorageEvidence]) {
    var ranking = Ranking()
    var batch = StorageWork.Batch()
    #if os(Linux)
    linuxTaskIO = !items.isEmpty && items.allSatisfy { $0.linuxTaskIO == true }
    #endif
    for value in items {
      host += value.host
      observed += value.observed
      if value.usableMatch { matched += value.matched }
      sampled += value.sampled
      missing += value.missing
      if value.endpointCoveragePartial == true { endpointCoveragePartial = true }
      directOnly = directOnly || value.directOnly
      truncated = truncated || value.truncated
      if let next = value.peak, next > (peak ?? -1) { peak = next; peakAt = value.peakAt }
      for writer in value.writers { ranking.add(writer) }
      if value.workLimited == true { workLimited = true }
      if let paths = value.work { for row in paths { batch.add(row) } }
    }
    lostProcessEndpoints = measuredSum(items.map(\.lostProcessEndpoints))
    lostChildEndpoints = measuredSum(items.map(\.lostChildEndpoints))
    if lostProcessEndpoints != nil && items.contains(where:{ $0.lostProcessEndpoints == nil }) {
      endpointCoveragePartial = true
    }
    matchedHost = measuredSum(items.map { $0.usableMatch ? $0.matchedHost : nil })
    matchedProcess = measuredSum(items.map { $0.usableMatch ? $0.matchedProcess : nil })
    if (missing > 0 || endpointCoveragePartial == true) && matched > 0 { matchedExcludesGaps = true }
    writers = ranking.top(Self.maximumWriters)
    truncated = truncated || ranking.truncated || ranking.entries.count > writers.count
    if items.contains(where:{ $0.work != nil }) { work = batch.leading }
    if batch.truncated { workLimited = true }
  }

  mutating func captureCapacity() {
    guard let value = StorageDevices.systemCapacity() else { return }
    capacity = value.total
    available = value.available
  }
}

extension Impact {
  func storageReading(capacity: Bool = false, batch:StorageWork.Batch? = nil) -> Load {
    var value = load
    var evidence = StorageEvidence(self,batch:batch)
    if capacity { evidence.captureCapacity() }
    value.storage = evidence
    return value
  }
}

/// Combine the *interval deltas* for all polls in each window. Prior Qt
/// collectors persisted only the first poll of each minute. Never multiply
/// a short sample by the missing time, or bridge a sleep/monitor-off gap.
struct StorageWindow {
  private var tracker = StorageWorkTracker()
  private var items: [Load] = []
  private var duration = 0.0
  private var gap = 0.0
  private var profile: URL?
  private var lastScheduleCheck: Int?
  private var timeline = StorageSpan.Timeline()
  private(set) var pending: [Load] = []

  mutating func observe(_ impact: Impact, profile: URL, capacity: Bool = true, meter:Meter? = nil) {
    if profile != self.profile { self = Self(); self.profile = profile }
    let l = impact.load
    if capacity, !StorageDevices.isolated,
       lastScheduleCheck.map({ l.t < $0 || l.t - $0 >= 300 }) ?? true {
      lastScheduleCheck = l.t
      StorageSchedule.enqueue(l.t,profile:profile,includeProjects:true)
    }
    let valid = am_process_seconds(l.seconds) && l.t > 0
    var nextGap = 0.0
    if let last = items.last {
      let separation = Double(l.t) - Double(last.t) - l.seconds
      nextGap = max(0,gap+separation)
      // If the polls cannot fit one contiguous window, retain both
      // measurements as separate rows. A gap adds no observed seconds.
      if !valid || l.t <= last.t || separation < -StorageSpan.tolerance ||
          nextGap > StorageSpan.tolerance + 1e-9 {
        flush(capacity:false)
        nextGap = 0
      }
    }
    let batch = tracker.observe(impact,meter:meter,matchFolders:capacity)
    // Once two polls have been merged the archive cannot detect their
    // overlap. Retain the previous end across both flush and commit.
    guard valid, timeline.accept(end:l.t,seconds:l.seconds) else { return }
    gap = nextGap
    let reading = impact.storageReading(batch:batch)
    items.append(reading)
    duration += l.seconds
    if duration >= 60 || items.count >= 120 { flush(capacity:capacity) }
  }

  mutating func flush(capacity: Bool = true) {
    guard !items.isEmpty else { return }
    var value = Load.rollup(items)
    if capacity { value.storage?.captureCapacity() }
    // If the archive remains unavailable, drop old, uncommitted measurements
    // instead of growing without bound. Gaps stay visible in the history.
    if pending.count >= 8 { pending.removeFirst() }
    pending.append(value)
    items.removeAll(keepingCapacity:true)
    duration = 0
    gap = 0
  }

  mutating func committed() { pending.removeAll(keepingCapacity:true) }

  mutating func exclude(before cutoff: Int) {
    pending.removeAll { $0.t < cutoff }
    items.removeAll { $0.t < cutoff }
    duration = items.reduce(0) { $0 + $1.seconds }
    gap = 0
    for (previous,next) in zip(items,items.dropFirst()) {
      gap = max(0,gap+Double(next.t-previous.t)-next.seconds)
    }
  }
}

extension Load {
  static func rollup(_ items: [Load]) -> Load {
    var result = items.last!
    func total(_ key: KeyPath<Load, Int?>) -> Int? { measuredSum(items.map { $0[keyPath: key] }) }
    func mean(_ key: KeyPath<Load, Double?>) -> Double? {
      let known = items.filter { $0[keyPath: key] != nil }
      let dt = known.reduce(0) { $0 + $1.seconds }
      return dt > 0 ? known.reduce(0) { $0 + ($1[keyPath: key] ?? 0) * $1.seconds } / dt : nil
    }
    result.seconds = items.reduce(0) { $0 + $1.seconds }
    result.power = PowerSample.rollup(items)
    result.powerSlices = PowerSlices.make(items,total:result)
    // Weight a second rollup by the actual observation time as well. A
    // missing CPU measurement cannot extend the preceding reading.
    func weightedMean(_ value:KeyPath<Load,Double?>,_ duration:KeyPath<Load,Double?>) -> (Double?,Double?) {
      var dt = 0.0, sum = 0.0
      for item in items {
        guard let rate = item[keyPath:value], let seconds = item[keyPath:duration] else { continue }
        dt += seconds
        sum += rate * seconds
      }
      guard dt > 0, sum.isFinite else { return (nil,nil) }
      return (sum/dt,dt < result.seconds ? dt : nil)
    }
    (result.cpu,result.cpuObservedSeconds) = weightedMean(\.cpu,\.processCPUDuration)
    let mixedCapacity = items.contains { $0.cores != result.cores || $0.meanMachineShare != nil }
    result.meanMachineShare = mixedCapacity ? Load.averageCPU(items) : nil
    result.sampleSkew = items.contains { $0.sampleSkew == true } ? true : result.cpu.map { _ in false }
    (result.systemGPUPercent,result.gpuObservedSeconds) = weightedMean(\.systemGPUPercent,\.hostGPUDuration)
    (result.aiGPUMsPerSecond,result.linkedGPUObservedSeconds) = weightedMean(\.aiGPUMsPerSecond,\.linkedGPUDuration)
    // A subset calculated on fewer seconds can exceed its parent. Retain
    // the linked rate and compare the worker subset only on matching time.
    let matchedWorkers = items.allSatisfy { item in
      guard item.linkedGPUDuration != nil else { return true }
      guard let workers = item.runtimeGPUMsPerSecond, let linked = item.aiGPUMsPerSecond else { return false }
      return workers >= 0 && workers <= linked
    }
    result.runtimeGPUMsPerSecond = matchedWorkers
      ? weightedMean(\.runtimeGPUMsPerSecond,\.linkedGPUDuration).0 : nil
    result.runtimeGPUProcesses = nil
    result.workerProcesses = nil
    // Integrate only measured intervals. A measured zero is different from a gap.
    var observed = 0.0, cpuTime = 0.0
    for item in items {
      guard let value = item.runtimeCPU, value >= 0, value.isFinite,
            let seconds = item.runtimeObservedSeconds, seconds > 0, seconds <= item.seconds else { continue }
      observed += seconds
      cpuTime += value * seconds
    }
    result.runtimeObservedSeconds = observed
    result.runtimeCPU = observed > 0 ? cpuTime / observed : nil
    result.runtimeRead = total(\.runtimeRead)
    result.runtimeWritten = total(\.runtimeWritten)
    result.directCPU = mean(\.directCPU)
    result.childCPU = mean(\.childCPU)
    result.peakCPUPercent = items.compactMap { $0.peakCPUPercent ?? $0.machineShare }.max()
    result.peakMemoryBytes = items.compactMap { $0.peakMemoryBytes ?? $0.memory }.max()
    (result.systemCPU,result.systemCPUObservedSeconds) = weightedMean(\.systemCPU,\.hostCPUDuration)
    result.read = total(\.read)
    result.written = total(\.written)
    result.direct = total(\.direct)
    result.children = total(\.children)
    result.other = total(\.other)
    result.diskRead = total(\.diskRead)
    result.diskWrite = total(\.diskWrite)
    result.monitorCPU = mean(\.monitorCPU)
    result.monitorWrites = total(\.monitorWrites)
    let evidence = items.compactMap(\.storage)
    result.storage = evidence.isEmpty ? nil : StorageEvidence(evidence)
    result.ioTiming = StorageTiming.rollup(items,total:result)
    return result
  }
}
