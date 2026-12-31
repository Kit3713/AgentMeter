#if os(macOS)
import Foundation

/// A short, opt-in comparison on macOS. All three counter families have
/// different scopes. Never turn one into an estimate of NAND writes.
enum StorageMacAudit {
  private static let gate = StorageAuditGate()
  static func cancel() -> Int32 { gate.cancel() }

  private static func base(_ seconds:Int, _ now:Int, _ state:String, _ notes:[String]) -> ObjectMap {
    var result:ObjectMap = [
      "schema":1,"kind":"disk-audit","platform":"macOS","source":"macOS process and NVMe counters",
      "confidence":"counter-comparison","state":state,"partial":state != "reported",
      "requestedAt":now,"requestedSeconds":seconds,"notes":notes
    ]
    for k in ["elapsedMs","observedWriteBytes","controllerWriteBytes","aiWriteBytes","directWriteBytes",
              "childWriteBytes","unassignedWriteBytes","sampledProcesses","unpairedProcesses"] {
      result[k] = NSNull()
    }
    return result
  }

  /// Resolve only a unique, same-controller delta. A second controller,
  /// partial inventory or changed hardware makes the comparison ambiguous.
  static func deviceBytes(_ a:StorageDeviceHistory, _ b:StorageDeviceHistory) -> Int? {
    for batch in [a,b] {
      guard batch.valid, batch.current.count == 1, batch.denied == 0, batch.unavailable == 0,
            !batch.truncated, !batch.timedOut, batch.current[0].source == .apple else { return nil }
    }
    let change = b.current[0].change(from:a.current[0],now:b.sampledAt)
    return change["hostBytesWritten"] as? Int
  }

  static let pollsPerSecond = 4

  /// Skip expired slots on a busy host. Leave enough spacing for the
  /// shared sampler's 100 ms minimum, including before the last poll.
  static func deadline(slot:Int, slots:Int, start:Double, previous:Double, now:Double) -> Double? {
    let target = start + Double(slot) / Double(pollsPerSecond)
    if slot == slots { return max(target, previous + 0.125) }
    return target > now && target - previous >= 0.125 ? target : nil
  }

  /// Keep one process graph and bounded counts, without saving a graph or
  /// constructing an archive ranking for every quarter-second interval.
  struct Window {
    private struct Lifetime:Hashable {
      let pid:Int
      let birth:UInt64?
      init(_ row:ImpactRow) { pid = row.id; birth = row.born }
    }
    private var previous = Set<Lifetime>()
    private var sampled = Set<Lifetime>()
    private var missed = Set<Lifetime>()
    private var countsKnown = true
    private var surveyGap = false
    private var tracker = StorageWorkTracker()
    private var records = [Load]()
    private let writers = StorageAuditWriters()

    init(baseline:Impact? = nil) {
      if let baseline {
        surveyGap = baseline.load.processScopeComplete == false
        previous = Set(baseline.rows.map(Lifetime.init))
        _ = tracker.observe(baseline,matchFolders:false,subsecondAudit:true)
      }
    }

    mutating func add(_ sample:Impact, finalReadings:Set<Int> = []) {
      records.append(sample.load)
      if sample.load.processScopeComplete == false { surveyGap = true }
      if countsKnown {
        var current = Set<Lifetime>()
        for row in sample.rows {
          let key = Lifetime(row)
          previous.remove(key)
          if row.written == nil { missed.insert(key) } else { sampled.insert(key) }
          if !finalReadings.contains(row.id) { current.insert(key) }
        }
        // A process that vanished after the baseline or a successful
        // interval is also missing an endpoint. Never invent its tail.
        missed.formUnion(previous)
        previous = current
        countsKnown = sampled.count <= 65_536 && missed.count <= 65_536
      }
      let batch = tracker.observe(sample,matchFolders:false,subsecondAudit:true)
      for item in batch.leading {
        writers.add(provider:item.id.provider,chain:item.id.chain,child:item.id.child,bytes:item.write,count:item.count)
      }
    }

    func report(seconds:Int, now:Int, elapsed:Double, before:StorageDeviceHistory,
                after:StorageDeviceHistory, labels:Bool = false) -> ObjectMap {
      guard (1...30).contains(seconds), !records.isEmpty, records.count <= seconds * pollsPerSecond,
            elapsed.isFinite, elapsed >= Double(seconds)*0.95, elapsed <= Double(seconds)+2,
            before.sampledAt > 0, after.sampledAt > before.sampledAt,
            abs(Double(after.sampledAt-before.sampledAt) - elapsed) < 2,
            records.allSatisfy({ $0.seconds >= 0.1 && $0.seconds < 3 }),
            abs(records.reduce(0) { $0 + $1.seconds } - elapsed) < 0.25 else {
        return base(seconds,now,"unavailable",["The sampling interval was interrupted. Repeat it while the computer is awake."])
      }
      let total = Load.rollup(records)
      let devices = deviceBytes(before,after)
      let usable = total.written != nil && measuredSum([total.direct,total.children]) == total.written
      let missingWindow = records.contains { $0.diskWrite == nil || $0.written == nil }
      let skipped = records.count < seconds * pollsPerSecond
      let incomplete = skipped || surveyGap || !countsKnown || !missed.isEmpty || missingWindow || devices == nil ||
        total.diskWrite == nil || !usable || (total.written ?? 0) > (total.diskWrite ?? Int.max)
      var notes = [String]()
      if devices == nil { notes.append("One matching NVMe controller could not be confirmed at both endpoints.") }
      if !usable { notes.append("No reliable AI process write total was available.") }
      if missingWindow || !missed.isEmpty {
        notes.append("Some counters were warming up, unavailable or lost when a process exited. Only measured intervals contribute.")
      }
      if skipped { notes.append("The Mac missed one or more scheduled polls. Short tasks may be missing.") }
      if surveyGap { notes.append("A process inventory was incomplete. Additional processes may be missing from the observed counts.") }
      if !countsKnown { notes.append("The process count limit was reached. Distinct counts are unavailable.") }
      if let ai = total.written, let host = total.diskWrite, usable && ai > host {
        notes.append("Process counters exceed the host disk change in this sample. Their scopes and timing differ.")
      }
      notes.append("macOS charges process disk I/O across volumes. The disk0 counter and surrounding NVMe host writes include every workload. Deferred writes and short-lived tools can fall outside the sample.")
      notes.append("NVMe host writes are rounded up in 512,000-byte units. Even an unchanged counter can hide 511,488 bytes. These counters cannot establish a process share of flash wear.")
      let state = !usable && total.diskWrite == nil && devices == nil ? "unavailable" :
        incomplete ? "partial" : "reported"
      var result = base(seconds,now,state,notes)
      result["elapsedMs"] = Int((elapsed * 1000).rounded())
      if let value = total.diskWrite { result["observedWriteBytes"] = value }
      if let devices { result["controllerWriteBytes"] = devices }
      if usable {
        result["aiWriteBytes"] = total.written
        if let direct = total.direct { result["directWriteBytes"] = direct }
        if let children = total.children { result["childWriteBytes"] = children }
        writers.render(into:&result,direct:total.direct ?? 0,children:total.children ?? 0,countKey:"samples",labels:labels)
      }
      if countsKnown {
        result["sampledProcesses"] = sampled.count
        result["unpairedProcesses"] = missed.count
      }
      result["samples"] = records.count
      result["controllerSeconds"] = after.sampledAt - before.sampledAt
      return result
    }
  }

  static func summarize(seconds:Int, now:Int, elapsed:Double, samples:[Impact],
                        before:StorageDeviceHistory, after:StorageDeviceHistory) -> ObjectMap {
    var window = Window()
    for sample in samples { window.add(sample) }
    return window.report(seconds:seconds,now:now,elapsed:elapsed,before:before,after:after)
  }

  static func run(seconds:Int, now:Int, labels:Bool = false) -> ObjectMap {
    let unavailable = base(seconds,now,"unavailable",["A regular local macOS profile is required."])
    #if TESTING
    return unavailable
    #else
    guard (1...30).contains(seconds), !StorageDevices.isolated, let c = EngineContext.active,
          c.home.standardizedFileURL.path == EngineContext.defaultHome.standardizedFileURL.path,
          c.support.standardizedFileURL.path == EngineContext.location(c.home).standardizedFileURL.path
    else { return unavailable }
    guard gate.begin() else { return base(seconds,now,"busy",["An audit is already running."]) }
    let cancelled = base(seconds,now,"cancelled",["Disk check cancelled. No sample was saved."])
    let value: ObjectMap = {
      guard !gate.cancelled() else { return cancelled }
      // No persistent device key, archive mutation or live collector changes.
      let key = (0..<32).map { _ in UInt8.random(in:.min ... .max) }
      let probe = MacProbe(diskOnly:true)
      let before = StorageDevices.refresh(now:epoch(),transientKey:key)
      let clock = ProcessInfo.processInfo
      let start = clock.systemUptime
      var window = Window(baseline:probe.sample(epoch(),children:true))
      var previous = start
      let slots = seconds * pollsPerSecond
      for slot in 1...slots {
        guard let due = deadline(slot:slot,slots:slots,start:start,previous:previous,now:clock.systemUptime)
        else { continue }
        while clock.systemUptime < due {
          if gate.cancelled() { return cancelled }
          Thread.sleep(forTimeInterval:max(0,min(0.05,due - clock.systemUptime)))
        }
        guard !gate.cancelled() else { return cancelled }
        previous = clock.systemUptime
        let measurement = probe.sample(epoch(),children:true)
        window.add(measurement,finalReadings:probe.finalReadings)
        if measurement.load.seconds <= 0 { break }
      }
      let elapsed = clock.systemUptime-start
      guard !gate.cancelled() else { return cancelled }
      let after = StorageDevices.refresh(now:epoch(),transientKey:key)
      return window.report(seconds:seconds,now:now,elapsed:elapsed,before:before,after:after,labels:labels)
    }()
    return gate.cancelled(finish:true) ? cancelled : value
    #endif
  }

  static func text(_ result:ObjectMap) -> String? {
    guard result["platform"] as? String == "macOS", result["kind"] as? String == "disk-audit" else { return nil }
    func value(_ key:String) -> String { bytes(result[key] as? Int) }
    var lines = ["Mac disk check · " + (result["state"] as? String ?? "unavailable")]
    if let ms = result["elapsedMs"] as? Int {
      lines.append("Over \(ms) ms · disk0 \(value("observedWriteBytes")) · NVMe host writes \(value("controllerWriteBytes"))")
      lines.append("AI processes \(value("aiWriteBytes")) · Direct \(value("directWriteBytes")) · Children \(value("childWriteBytes"))")
      if let polls = result["samples"] as? Int, let paired = result["sampledProcesses"] as? Int,
         let missed = result["unpairedProcesses"] as? Int {
        lines.append("\(polls) intervals · \(paired) processes measured · \(missed) with missing intervals")
      }
      for row in result["writers"] as? [ObjectMap] ?? [] {
        let chain = (row["chain"] as? [String] ?? []).joined(separator:" → ")
        lines.append("\(chain) · \(bytes(row["writeBytes"] as? Int))")
      }
    }
    return (lines + (result["notes"] as? [String] ?? [])).joined(separator:"\n")
  }
}
#endif
