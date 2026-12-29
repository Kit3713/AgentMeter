import Foundation
#if os(Linux)
import Glibc
#endif

/// The operating-system adapter supplies only short, read-only kernel fields.
/// The same checks run against an in-memory filesystem in the portable tests.
struct StorageLinuxReader {
  typealias Accounting = StorageLinuxAccounting
  typealias Failure = Accounting.Failure
  typealias Reading = StorageLinuxAudit.Reading
  let read:(String) throws -> String
  let inode:(String) throws -> UInt64
  let current:(Int) -> Counter?
  let disks:() throws -> [String:Accounting.Disk]
  var clock:() -> Double = { ProcessInfo.processInfo.systemUptime }
  var pause:(Double) -> Void = { Thread.sleep(forTimeInterval:$0) }

  private func location(_ id:Int) throws -> String {
    try Accounting.path(read("/proc/\(id)/cgroup"))
  }

  private func snapshot(_ path:String, _ rows:[ImpactRow], _ gate:StorageAuditGate) throws -> Accounting.Group {
    let root = "/sys/fs/cgroup" + path
    let first = try inode(root)
    guard first > 0, try read(root+"/cgroup.type") == "domain\n" else { throw Failure.unsupported }
    let targets = Set(rows.map(\.id))
    let direct = Set(rows.filter { !$0.child && $0.root == $0.id }.map(\.id))
    guard !direct.isEmpty, targets.count == rows.count,
          rows.allSatisfy({ direct.contains($0.root) && (!$0.child || targets.contains($0.parent)) }) else {
      throw Failure.mixed
    }
    func verify() throws -> (threads:Set<Int>,peak:Int?) {
      try Accounting.leaf(read(root+"/cgroup.stat"))
      guard try Accounting.members(read(root+"/cgroup.procs")) == targets else { throw Failure.mixed }
      let threads = try Accounting.members(read(root+"/cgroup.threads"))
      // pids.current includes threads, even if our PID namespace hides them.
      guard targets.isSubset(of:threads), try read(root+"/pids.current") == "\(threads.count)\n" else { throw Failure.mixed }
      // A new peak catches additional entrants even if they departed before
      // the next poll. Older kernels may lack this read-only counter.
      let peak:Int?
      do {
        let field = try read(root+"/pids.peak")
        guard let n = Int(field.dropLast()), n >= threads.count, field == "\(n)\n" else { throw Failure.changed }
        peak = n
      } catch Failure.absent { peak = nil }
      for row in rows {
        guard !gate.cancelled(), let record = current(row.id), record.pid == row.id,
              record.born > 0, record.born == row.born, record.name == row.name,
              record.parent == row.parent, try location(row.id) == path else { throw Failure.changed }
      }
      return (threads,peak)
    }
    let members = try verify()
    let raw:String
    do { raw = try read(root+"/io.stat") }
    catch Failure.absent { throw StorageLinuxAudit.GroupIssue.missing }
    guard !raw.allSatisfy(\.isWhitespace) else { throw StorageLinuxAudit.GroupIssue.empty }
    let counts = try Accounting.writes(raw)
    guard try verify() == members, try inode(root) == first else { throw Failure.changed }
    return Accounting.Group(inode:first,threads:members.threads,writes:counts,peak:members.peak)
  }

  func measure(rows:[ImpactRow],seconds:Int,gate:StorageAuditGate) -> Reading {
    let unavailable = Reading(state:"unavailable", notes:["Linux block accounting needs stable device counters and an isolated cgroup v2 with readable io.stat and membership."])
    let denied = Reading(state:"denied", notes:["Linux denied access to the required counters. No permissions were changed."])
    let cancelled = Reading(state:"cancelled", notes:["Disk check cancelled. All readings were discarded."])
    guard !rows.isEmpty else { return Reading(state:"no-targets",notes:["No recognized AI processes were available."]) }
    guard rows.count <= 512, (1...30).contains(seconds) else { return unavailable }
    var paths = [String:[ImpactRow]]()
    var missing = 0, blocked = false, mixed = false
    for row in rows {
      if gate.cancelled() { return cancelled }
      do {
        guard row.id > 0, (row.born ?? 0) > 0 else { throw Failure.changed }
        paths[try location(row.id),default:[]].append(row)
      } catch {
        if case Failure.denied = error { blocked = true }
        missing += 1
      }
    }
    guard !paths.isEmpty, paths.count <= 32 else { return blocked ? denied : unavailable }
    let start = clock(), wall = Date()
    do {
      let host = try disks()
      guard !host.isEmpty else { return unavailable }
      var live = [String:(first:Accounting.Group,latest:Accounting.Group)]()
      var groupIssue:StorageLinuxAudit.GroupIssue?
      func rejected() -> Reading {
        if blocked { return denied }
        if let groupIssue {
          return Reading(state:"unavailable",notes:[],groupsExcluded:paths.count,
                         processesUnavailable:missing,groupIssue:groupIssue)
        }
        if mixed {
          return Reading(state:"no-targets",notes:["No AI group was isolated. Shared terminals and groups containing unrelated, hidden or unverified processes were skipped."],
                         groupsExcluded:paths.count,processesUnavailable:missing)
        }
        return unavailable
      }
      func poll(initial:Bool) throws {
        for (path,targets) in paths where initial || live[path] != nil {
          guard !gate.cancelled(), clock() - start <= Double(seconds)+1.5 else { throw Failure.changed }
          do {
            let next = try snapshot(path,targets,gate)
            if let previous = live[path] {
              try Accounting.checked(previous.latest,next)
              live[path] = (previous.first,next)
            } else if initial { live[path] = (next,next) }
          } catch {
            // A group that missed even one check never re-enters this sample.
            live[path] = nil
            if case Failure.mixed = error { mixed = true }
            if case Failure.denied = error { blocked = true }
            if let issue = error as? StorageLinuxAudit.GroupIssue, groupIssue != .missing { groupIssue = issue }
          }
        }
      }
      try poll(initial:true)
      guard !live.isEmpty else { return rejected() }
      let until = clock() + Double(seconds)
      repeat {
        let next = min(clock()+0.5,until)
        while clock() < next {
          if gate.cancelled() { return cancelled }
          pause(max(0,min(0.05,next-clock())))
        }
        try poll(initial:false)
        if gate.cancelled() { return cancelled }
        guard !live.isEmpty else { return rejected() }
      } while clock() < until
      let final = try disks()
      let elapsed = clock()-start
      guard elapsed >= Double(seconds), elapsed <= Double(seconds)+1.5,
            abs(Date().timeIntervalSince(wall)-elapsed) <= 2 else { return unavailable }
      var result = try Accounting.total(host,final,groups:Array(live.values),excluded:paths.count-live.count,
                                        missing:missing,elapsed:Int((elapsed*1000).rounded()))
      result.groupIssue = groupIssue
      return result
    } catch Failure.denied { return denied }
    catch { return gate.cancelled() ? cancelled : unavailable }
  }
}

#if os(Linux)
extension StorageLinuxReader {
  private static func failure() -> Failure {
    switch errno {
    case EACCES, EPERM: return .denied
    case ENOENT: return .absent
    default: return .unavailable
    }
  }

  private static func kernelText(_ path:String) throws -> String {
    let fd = open(path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw failure() }
    defer { _ = close(fd) }
    if path.hasPrefix("/proc/") {
      var owner = stat()
      guard fstat(fd,&owner) == 0, owner.st_uid == geteuid() else { throw Failure.denied }
    }
    var buffer = [UInt8](repeating:0,count:4096)
    var value = [UInt8]()
    while true {
      let n = buffer.withUnsafeMutableBytes { Glibc.read(fd,$0.baseAddress,$0.count) }
      guard n >= 0 else { throw failure() }
      if n == 0 { break }
      guard value.count+n <= 65_536 else { throw Failure.unavailable }
      value.append(contentsOf:buffer.prefix(n))
    }
    guard let field = String(bytes:value,encoding:.utf8) else { throw Failure.unavailable }
    return field
  }

  private static func identity(_ path:String) throws -> UInt64 {
    var info = stat()
    guard lstat(path,&info) == 0 else { throw failure() }
    guard info.st_mode & S_IFMT == S_IFDIR else { throw Failure.unavailable }
    return UInt64(info.st_ino)
  }

  private static func wholeDisks() throws -> [String:Accounting.Disk] {
    let devices = try fm.contentsOfDirectory(atPath:"/sys/block")
    guard devices.count <= 512 else { throw Failure.unavailable }
    var values = [String:Accounting.Disk]()
    for name in devices {
      let root = "/sys/block/" + name
      guard Accounting.wholeName(name), fm.fileExists(atPath:root+"/device"),
            !fm.fileExists(atPath:root+"/partition"),
            try fm.contentsOfDirectory(atPath:root+"/slaves").isEmpty else { continue }
      do {
        guard try Accounting.visible(kernelText(root+"/hidden")) else { continue }
      } catch Failure.absent {
        // Older kernels can lack the flag. The name and topology checks still apply.
      }
      func sequence() throws -> UInt64 {
        let raw = try kernelText(root+"/diskseq")
        guard let value = UInt64(raw.trimmingCharacters(in:.whitespacesAndNewlines)), value > 0 else {
          throw Failure.unavailable
        }
        return value
      }
      let generation = try sequence()
      let id = try Accounting.device(kernelText(root+"/dev").trimmingCharacters(in:.whitespacesAndNewlines)[...])
      guard values[id] == nil, let bytes = try LinuxProbe.diskBytes(kernelText(root+"/stat")),
            try sequence() == generation else { throw Failure.changed }
      values[id] = Accounting.Disk(sequence:generation,written:bytes.write)
    }
    return values
  }

  // The standalone hardware fixture uses these same kernel readers with
  // only its own verified workers. The app keeps its normal AI selection.
  static func live(_ probe:LinuxProbe) -> Self {
    Self(read:kernelText,inode:identity,current:probe.current,disks:wholeDisks)
  }

  static func measure(seconds:Int,gate:StorageAuditGate) -> Reading {
    guard getuid() == geteuid(), !gate.cancelled() else {
      return Reading(state:"unavailable",notes:["A regular local Linux profile is required."])
    }
    let probe = LinuxProbe()
    let sample = probe.sample(epoch(),children:true)
    guard sample.load.visible > 0 else {
      return Reading(state:"unavailable",notes:["Process counters are unavailable for this account."])
    }
    return live(probe).measure(rows:sample.rows,seconds:seconds,gate:gate)
  }
}
#endif
