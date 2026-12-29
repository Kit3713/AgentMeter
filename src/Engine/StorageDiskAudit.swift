import Foundation
import AgentMeterCore

/// Cancels only this host process's one foreground audit. The collector never
/// starts an audit and the GUI and CLI do not share a cancellation channel.
@_cdecl("am_engine_cancel_disk_audit")
public func cancelDiskAudit() -> Int32 {
  #if os(Linux)
    return StorageLinuxAudit.cancel()
  #elseif os(macOS)
    return StorageMacAudit.cancel()
  #else
    return am_disk_audit_cancel()
  #endif
}

enum StorageDiskAudit {
  @TaskLocal static var foregroundCLI = false
  static let help = """
    agentmeter storage audit --seconds 1..30 --start [--labels] [--json]
    Start one foreground, machine-wide sample with existing permissions.
    macOS compares process writes with available drive counters.
    Linux compares eligible AI cgroup charges and whole-disk writes.
    Windows matches completed disk events to your AI threads active for the full window.
    --labels reveals provider names and executable basenames in the Mac and Windows
    writer list. No trace file, written paths or command lines are requested. Delayed writes
    can remain unassigned. These observations cannot measure application-specific SSD wear.
    """
  typealias Capture = (Int32, Bool, inout AMDiskAuditTotals) -> Int32

  static let receiveWriter:AMDiskAuditWriterSink = { context, provider, chain, depth, role, bytes, count in
    guard let context, let provider, let chain, let label = String(validatingUTF8:provider),
          depth > 0, depth <= AM_PROCESS_MAX_ANCESTORS + 1,
          role == AM_DISK_DIRECT || role == AM_DISK_CHILD, bytes >= count, count > 0 else { return }
    var names = [String]()
    for i in 0..<Int(depth) {
      guard let name = chain[i], let value = String(validatingUTF8:name) else { return }
      names.append(value)
    }
    let writers = Unmanaged<StorageAuditWriters>.fromOpaque(context).takeUnretainedValue()
    writers.add(provider:label,chain:names,child:role == AM_DISK_CHILD,bytes:Int(bytes),count:Int(count))
  }

  private static func native(_ seconds:Int32, _ cli:Bool, _ totals:inout AMDiskAuditTotals,
                             _ writers:StorageAuditWriters) -> Int32 {
    #if os(Windows) && !TESTING
    // Desktop requests may provide an alternate data directory. A simulated
    // profile must never observe the computer running the test.
    guard !StorageDevices.isolated, let context = EngineContext.active,
          context.home.standardizedFileURL.path.caseInsensitiveCompare(EngineContext.defaultHome.standardizedFileURL.path) == .orderedSame,
          context.support.standardizedFileURL.path.caseInsensitiveCompare(EngineContext.location(context.home).standardizedFileURL.path) == .orderedSame else {
      return Int32(AM_DISK_AUDIT_UNAVAILABLE)
    }
    return withExtendedLifetime(writers) {
      am_disk_audit_run_ranked(seconds,cli ? 1 : 0,{ Task.isCancelled ? 1 : 0 },&totals,
                               receiveWriter,Unmanaged.passUnretained(writers).toOpaque())
    }
    #else
    return Int32(AM_DISK_AUDIT_UNAVAILABLE)
    #endif
  }

  static func action(_ args:[String], now:Int) throws -> ObjectMap {
    if args == ["--help"] || args == ["-h"] { return ["help":help] }
    #if os(Linux)
      return StorageLinuxAudit.run(seconds:try duration(args),now:now)
    #elseif os(macOS)
      return StorageMacAudit.run(seconds:Int(try duration(args)),now:now,labels:args.contains("--labels"))
    #else
      let writers = StorageAuditWriters()
      return try action(args,now:now,writers:writers) { seconds, cli, totals in
        native(seconds,cli,&totals,writers)
      }
    #endif
  }

  static func duration(_ args:[String]) throws -> Int32 {
    var seconds:Int32?
    var start = false, json = false, labels = false
    var options = args.makeIterator()
    while let option = options.next() {
      switch option {
      case "--start" where !start: start = true
      case "--json" where !json: json = true
      case "--labels" where !labels: labels = true
      case "--seconds" where seconds == nil:
        guard let raw = options.next(), raw.utf8.count <= 2,
              let value = Int32(raw), String(value) == raw,
              (1...Int32(AM_DISK_AUDIT_MAX_SECONDS)).contains(value) else { throw EngineFailure(help) }
        seconds = value
      default: throw EngineFailure(help)
      }
    }
    guard start, let seconds else { throw EngineFailure(help) }
    return seconds
  }

  static func action(_ args:[String], now:Int, writers:StorageAuditWriters? = nil, capture:Capture) throws -> ObjectMap {
    if args == ["--help"] || args == ["-h"] { return ["help":help] }
    let seconds = try duration(args)
    var totals = AMDiskAuditTotals()
    let status = Task.isCancelled ? Int32(AM_DISK_AUDIT_CANCELLED) : capture(seconds,foregroundCLI,&totals)
    var result:ObjectMap = ["schema":1,"kind":"disk-audit","requestedAt":now,
      "requestedSeconds":Int(seconds),"source":"Windows ETW DiskIo","platform":"Windows","confidence":"audit-only",
      "partial":true,"writers":[ObjectMap](),"writersTruncated":false,"otherWriterBytes":NSNull()]
    for key in ["elapsedMs","observedWriteBytes","aiWriteBytes","directWriteBytes","childWriteBytes",
                "unassignedWriteBytes","hostBracketBytes","completedWrites","unmatchedWrites",
                "eventsLost","buffersLost","invalidEvents"] { result[key] = NSNull() }
    func unavailable(_ state:String, _ message:String) -> ObjectMap {
      result["state"] = state
      result["notes"] = [message]
      return result
    }
    switch Int(status) {
    case AM_DISK_AUDIT_REPORTED: break
    case AM_DISK_AUDIT_UNAVAILABLE:
      return unavailable("unavailable","The audit requires Windows 10 or 11 and a regular local profile.")
    case AM_DISK_AUDIT_DENIED:
      return unavailable("denied","Windows did not grant disk event access. No permissions were changed.")
    case AM_DISK_AUDIT_BUSY:
      return unavailable("busy","An audit is already running or Windows has no available session.")
    case AM_DISK_AUDIT_CANCELLED:
      return unavailable("cancelled","Disk audit cancelled. Its measurements were discarded.")
    case AM_DISK_AUDIT_NO_TARGETS:
      return unavailable("no-targets","No eligible AI process threads were available. No trace was started.")
    case AM_DISK_AUDIT_STOP_FAILED:
      return unavailable("error","Windows could not confirm that the AgentMeter disk audit session stopped. Ask the system administrator to check it before trying again.")
    default:
      return unavailable("error","Windows could not complete this disk audit. No measurements are available.")
    }
    let observed = totals.observedWriteBytes
    let direct = totals.directWriteBytes, child = totals.childWriteBytes
    let lost = totals.eventsLost > 0 || totals.buffersLost > 0
    let discrepancy = totals.mismatch != 0 || (totals.hostBracketBytes >= 0 && observed > totals.hostBracketBytes)
    let linked = !lost && !discrepancy && totals.invalidEvents == 0 && totals.elapsedMs > 0 &&
      totals.completedWrites > 0 && direct >= 0 && child >= 0 &&
      direct <= observed && child <= observed-direct
    let partial = totals.partial != 0 || !linked || totals.hostBracketBytes < 0
    result["state"] = partial ? "partial" : "reported"
    result["partial"] = partial
    result["elapsedMs"] = Int(totals.elapsedMs)
    result["eventsLost"] = Int(totals.eventsLost)
    result["buffersLost"] = Int(totals.buffersLost)
    result["invalidEvents"] = Int(totals.invalidEvents)
    result["completedWrites"] = Int(totals.completedWrites)
    result["unmatchedWrites"] = Int(totals.unmatchedWrites)
    if totals.hostBracketBytes >= 0 { result["hostBracketBytes"] = Int(totals.hostBracketBytes) }
    if observed >= 0 {
      result["observedWriteBytes"] = Int(observed)
      result["unassignedWriteBytes"] = Int(observed)
      if linked {
        result["aiWriteBytes"] = Int(direct + child)
        result["directWriteBytes"] = Int(direct)
        result["childWriteBytes"] = Int(child)
        result["unassignedWriteBytes"] = Int(observed - direct - child)
        (writers ?? StorageAuditWriters()).render(into:&result,direct:Int(direct),children:Int(child),
          countKey:"completedWrites",labels:args.contains("--labels"))
      }
    }
    var notes = [String]()
    if lost { notes.append("Windows dropped events or buffers. All observed writes remain unassigned.") }
    if discrepancy { notes.append("The disk event total exceeded the surrounding host counter change. Attribution was withheld.") }
    if totals.invalidEvents > 0 { notes.append("Some disk events could not be decoded reliably.") }
    if observed < 0 { notes.append("No disk write completions could be verified.") }
    if totals.hostBracketBytes < 0 { notes.append("The independent host disk counter was unavailable.") }
    if !linked && observed >= 0 && !lost && !discrepancy && totals.invalidEvents == 0 {
      notes.append("No reliable issuing-thread measurement was available.")
    }
    if linked && totals.partial != 0 { notes.append("Only a subset of eligible threads or write requests could be verified.") }
    notes.append("Audit only. Counts completed disk requests issued by your AI threads active throughout this sample. All other writes, including delayed system writes, remain unassigned.")
    notes.append("These bytes measure Windows disk requests. They cannot establish original file ownership or physical flash wear.")
    result["notes"] = notes
    return result
  }

  static func text(_ result:ObjectMap) -> String? {
    guard result["kind"] as? String == "disk-audit" else { return nil }
    #if os(Linux)
      if let text = StorageLinuxAudit.text(result) { return text }
    #elseif os(macOS)
      if result["platform"] as? String == "macOS" { return StorageMacAudit.text(result) }
    #endif
    guard result["source"] as? String == "Windows ETW DiskIo" else { return nil }
    func bytes(_ key:String) -> String {
      guard let n = result[key] as? Int else { return "—" }
      return "\(n) B"
    }
    var lines = ["Windows disk write audit · " + (result["state"] as? String ?? "unavailable")]
    if let elapsed = result["elapsedMs"] as? Int {
      lines.append("Observed \(bytes("observedWriteBytes")) in \(elapsed) ms · AI-linked \(bytes("aiWriteBytes")) · Unassigned \(bytes("unassignedWriteBytes"))")
      lines.append("Direct \(bytes("directWriteBytes")) · Children \(bytes("childWriteBytes"))")
      lines.append("Host counter change \(bytes("hostBracketBytes")) · Lost events \(result["eventsLost"] as? Int ?? 0) · Lost buffers \(result["buffersLost"] as? Int ?? 0)")
      for row in result["writers"] as? [ObjectMap] ?? [] {
        guard let chain = row["chain"] as? [String], let provider = row["provider"] as? String,
              let role = row["role"] as? String, let n = row["writeBytes"] as? Int,
              let requests = row["completedWrites"] as? Int else { continue }
        lines.append("\(provider) · \(chain.joined(separator:" → ")) · \(role) · \(n) B · \(requests) writes")
      }
      if let other = result["otherWriterBytes"] as? Int, other > 0 {
        lines.append("Other verified writers \(other) B")
      }
    }
    return (lines + (result["notes"] as? [String] ?? [])).joined(separator:"\n")
  }
}
