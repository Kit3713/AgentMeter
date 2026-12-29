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

  static func summarize(seconds:Int, now:Int, elapsed:Double, samples:[Impact],
                        before:StorageDeviceHistory, after:StorageDeviceHistory) -> ObjectMap {
    guard !samples.isEmpty, elapsed.isFinite, elapsed >= Double(seconds)*0.95,
          elapsed <= Double(seconds)+2, after.sampledAt > before.sampledAt,
          abs(Double(after.sampledAt-before.sampledAt) - elapsed) < 2,
          samples.allSatisfy({ $0.load.seconds > 0 && $0.load.seconds < 3 }) else {
      return base(seconds,now,"unavailable",["The sampling interval was interrupted. Repeat it while the computer is awake."])
    }
    // Keep only processes with stable ownership and monotonic counters between
    // consecutive polls. A process can disappear before a later poll.
    let records = samples.map { $0.storageReading() }
    let total = Load.rollup(records)
    let devices = deviceBytes(before,after)
    let rows = samples.flatMap(\.rows)
    struct Lifetime: Hashable { let pid:Int; let birth:UInt64? }
    let sampled = Set(rows.filter { $0.written != nil }.map { Lifetime(pid:$0.id,birth:$0.born) })
    let missed = Set(rows.filter { $0.written == nil }.map { Lifetime(pid:$0.id,birth:$0.born) })
    let missingWindow = records.contains { $0.diskWrite == nil || $0.written == nil }
    let incomplete = !missed.isEmpty || missingWindow || devices == nil || total.diskWrite == nil ||
      total.written == nil || (total.written ?? 0) > (total.diskWrite ?? Int.max)
    var notes = [String]()
    if devices == nil { notes.append("One matching NVMe controller could not be confirmed at both endpoints.") }
    if total.written == nil { notes.append("No stable AI process write counters were observed.") }
    if missingWindow || !missed.isEmpty {
      notes.append("One or more counters were unavailable or warming up. Only measured intervals contribute.")
    }
    if let ai = total.written, let host = total.diskWrite, ai > host {
      notes.append("Process counters exceed the host disk change in this sample. Their scopes and timing differ.")
    }
    notes.append("macOS charges process disk I/O across volumes. The disk0 counter and surrounding NVMe host writes include every workload. Deferred writes and short-lived tools can fall outside the sample.")
    notes.append("NVMe host writes are rounded in 512,000-byte units. These counters cannot establish a process share of flash wear.")
    let state = total.written == nil && total.diskWrite == nil && devices == nil ? "unavailable" :
      incomplete ? "partial" : "reported"
    var result = base(seconds,now,state,notes)
    result["elapsedMs"] = Int((elapsed * 1000).rounded())
    result["observedWriteBytes"] = total.diskWrite
    result["controllerWriteBytes"] = devices
    result["aiWriteBytes"] = total.written
    result["directWriteBytes"] = total.direct
    result["childWriteBytes"] = total.children
    result["sampledProcesses"] = sampled.count
    result["unpairedProcesses"] = missed.count
    result["samples"] = records.count
    result["controllerSeconds"] = after.sampledAt - before.sampledAt
    // Assigning nil to a Swift dictionary removes a key. Keep unknown byte
    // fields present in JSON so consumers can distinguish them from zeros.
    for key in ["observedWriteBytes","controllerWriteBytes","aiWriteBytes","directWriteBytes","childWriteBytes"] {
      if result[key] == nil { result[key] = NSNull() }
    }
    return result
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
      let probe = MacProbe()
      let before = StorageDevices.refresh(now:epoch(),transientKey:key)
      let clock = ProcessInfo.processInfo
      let start = clock.systemUptime
      var tracker = StorageWorkTracker()
      let writers = StorageAuditWriters()
      _ = tracker.observe(probe.sample(epoch(),children:true),matchFolders:false)
      var samples = [Impact]()
      for second in 1...seconds {
        let deadline = start + Double(second)
        while clock.systemUptime < deadline {
          if gate.cancelled() { return cancelled }
          Thread.sleep(forTimeInterval:max(0,min(0.05,deadline - clock.systemUptime)))
        }
        guard !gate.cancelled() else { return cancelled }
        let measurement = probe.sample(epoch(),children:true)
        samples.append(measurement)
        let batch = tracker.observe(measurement,matchFolders:false)
        for item in batch.leading {
          writers.add(provider:item.id.provider,chain:item.id.chain,child:item.id.child,bytes:item.write,count:item.count)
        }
        if measurement.load.seconds <= 0 { break }
      }
      let elapsed = clock.systemUptime-start
      guard !gate.cancelled() else { return cancelled }
      let after = StorageDevices.refresh(now:epoch(),transientKey:key)
      var report = summarize(seconds:seconds,now:now,elapsed:elapsed,samples:samples,before:before,after:after)
      if report["aiWriteBytes"] is Int {
        writers.render(into:&report,direct:report["directWriteBytes"] as? Int ?? 0,
                       children:report["childWriteBytes"] as? Int ?? 0,countKey:"samples",labels:labels)
      }
      return report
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
      for row in result["writers"] as? [ObjectMap] ?? [] {
        let chain = (row["chain"] as? [String] ?? []).joined(separator:" → ")
        lines.append("\(chain) · \(bytes(row["writeBytes"] as? Int))")
      }
    }
    return (lines + (result["notes"] as? [String] ?? [])).joined(separator:"\n")
  }
}
#endif
