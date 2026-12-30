import AgentMeterCore

/// One capture per process, or one for the device set. Only these short-lived
/// in-memory arrays hold raw TIDs, boot-relative birth ticks or device keys.
struct LinuxIOCapture {
  static let partialNote = "Some threads changed, were unreadable or exceeded the sampling limit. Counts include stable pairs and new threads with a verified start during the interval. Brief tasks can be missed."
  var counters:[AMLinuxIOCounter]
  var partial = false

  func delta(_ previous:Self?, disks:Bool = false) -> ProcessTracker.IntervalIO {
    guard let previous, !disks || (!partial && !previous.partial),
          let oldCount = Int32(exactly:previous.counters.count), let count = Int32(exactly:counters.count)
    else { return (nil,nil,true) }
    let d = am_linux_io_delta(previous.counters,oldCount,counters,count,disks ? 1 : 0)
    return (d.read >= 0 ? Int(d.read) : nil, d.written >= 0 ? Int(d.written) : nil,
            partial || previous.partial || d.partial != 0)
  }
}

#if os(Linux)
/// Restrict per-task reads to already routed AI processes and this observer.
/// Never sample unrelated task trees or fall back to process-wide /io.
final class LinuxLiveStorage {
  private var scratch = [AMLinuxIOCounter](repeating:AMLinuxIOCounter(),count:Int(AM_LINUX_IO_PER_PROCESS))
  private var prior = [Int:LinuxIOCapture]()
  private var next = [Int:LinuxIOCapture]()
  private var priorDisks:LinuxIOCapture?
  // Reuse the host poll's verified whole disks to check cgroup I/O.
  var sampledDisks:[AMLinuxIOCounter] { priorDisks?.counters ?? [] }
  private var remaining = Int32(AM_LINUX_IO_TASK_BUDGET)

  func startPoll() {
    prior = next
    next.removeAll()
    remaining = Int32(AM_LINUX_IO_TASK_BUDGET)
  }

  func tasks(_ record:Counter, paired:Bool) -> ProcessTracker.IntervalIO {
    guard let pid = Int32(exactly:record.pid), let parent = Int32(exactly:record.parent),
          !record.name.utf8.contains(0), remaining > 0 else { return (nil,nil,true) }
    let result = am_linux_io_tasks(pid,parent,record.born,record.name,&remaining,&scratch,Int32(AM_LINUX_IO_PER_PROCESS))
    guard result.count > 0 else { return (nil,nil,true) }
    let sample = LinuxIOCapture(counters:Array(scratch.prefix(Int(result.count))),partial:result.partial != 0)
    next[record.pid] = sample
    return sample.delta(paired ? prior[record.pid] : nil)
  }

  func disks(continuous:Bool) -> (read:Int?,write:Int?) {
    let result = am_linux_io_disks(&scratch,Int32(AM_LINUX_IO_DISKS))
    guard result.count > 0, result.partial == 0 else { priorDisks = nil; return (nil,nil) }
    let current = LinuxIOCapture(counters:Array(scratch.prefix(Int(result.count))))
    let delta = current.delta(continuous ? priorDisks : nil,disks:true)
    priorDisks = current
    return (delta.read,delta.written)
  }
}
#endif
