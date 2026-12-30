import Foundation
import AgentMeterCore
#if os(Linux)
import Glibc
#endif

/// A history-only watcher has no dashboard projection. Derive just the live
/// ownership claims that the desktop can verify from local status metadata.
/// This temporary meter is never saved, published or used for token totals.
enum StorageWatchMeter {
  struct Owner {
    let born:UInt64
    let started:Int
    var jobs:[TerminalJob] = []
    var partial = false
  }

  private struct Status:Decodable {
    let pid:Int
    let sessionId:String
    let status:String?
    let statusUpdatedAt:Int?
  }

  #if os(macOS)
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
  #endif

  static func local(_ impact:Impact) -> Meter? {
    #if TESTING
    return nil
    #else
    func same(_ a:URL,_ b:URL) -> Bool {
      #if os(Windows)
      return a.standardizedFileURL.path.caseInsensitiveCompare(b.standardizedFileURL.path) == .orderedSame
      #else
      return a.standardizedFileURL.path == b.standardizedFileURL.path
      #endif
    }
    guard !StorageDevices.isolated, same(home,EngineContext.defaultHome),
          same(support,EngineContext.location(home)) else { return nil }
    #if os(Linux)
    // Match the Qt adapter's conversion of boot-relative process birth
    // ticks. Resolve once, and only if a candidate status claims a live PID.
    lazy var boot:Int64 = {
      guard let f = try? FileHandle(forReadingFrom:URL(fileURLWithPath:"/proc/stat")) else { return 0 }
      defer { try? f.close() }
      guard let contents = try? f.read(upToCount:4*1024*1024),
            let line = String(decoding:contents,as:UTF8.self).split(separator:"\n")
              .first(where:{ $0.hasPrefix("btime ") }) else { return 0 }
      return Int64(line.dropFirst(6)) ?? 0
    }()
    let hz = Int64(sysconf(Int32(_SC_CLK_TCK)))
    #endif
    return collect(impact,profiles:available,reportWaiting:true) { row, session in
      #if os(macOS)
      guard let pid = Int32(exactly:row.id),
            let (jobs,partial,owner) = terminalJobs(pid:pid,session:session) else { return nil }
      return Owner(born:owner,started:Int(owner/1_000_000),jobs:jobs,partial:partial)
      #elseif os(Linux)
      guard let born = row.born else { return nil }
      return Owner(born:born,started:Int(am_linux_started(boot,born,hz)))
      #elseif os(Windows)
      guard let born = row.born else { return nil }
      return Owner(born:born,started:Int(am_windows_started(born)))
      #else
      return nil
      #endif
    }
    #endif
  }

  /// Only the enabled profiles' sibling sessions directories are considered.
  /// Abandon an incomplete scan rather than choosing the first of conflicting
  /// owners. The normal ExecutionSnapshot checks still apply to every claim.
  static func collect(_ impact:Impact, profiles:[Int], budgetMS:Int = 50, reportWaiting:Bool = false,
                      owner:(ImpactRow,String) -> Owner?) -> Meter? {
    let now = impact.load.t
    guard (1...32_503_680_000).contains(now), impact.rows.count <= 8192, budgetMS > 0 else { return nil }
    var clients = [Int:ImpactRow]()
    for row in impact.rows where !row.child && row.provider == "Claude" && row.id > 0 &&
        row.root == row.id && (row.born ?? 0) > 0 && ProcessTracker.brand(row.name) == "Claude" {
      guard clients.updateValue(row,forKey:row.id) == nil else { return nil }
    }
    // Reuse this bounded pass for the headless decision count. A missing
    // provider file or an ambiguous owner cannot establish zero waits.
    var agents = [Agent](), waits = [Agent]()
    var claimed = Set<Int>()
    var complete = impact.rows.filter { !$0.child && $0.provider == "Claude" }.count == clients.count
    func result() -> Meter? {
      let covered = reportWaiting && complete && claimed.count == clients.count &&
        impact.load.processScopeComplete == true && impact.load.visible > 0
      guard !agents.isEmpty || covered else { return nil }
      let empty = Array(repeating:Counts(),count:sources.count)
      var meter = Meter(updated:now,today:empty,week:empty,recent:agents,perMinute:0,projectedHour:0,
                        limits:[],exhaust:[:],days:[:],models:[:],problems:[],profileKeys:keys)
      if covered {
        let waiting = Set(waits.map(\.id))
        meter.recent.removeAll { waiting.contains($0.id) }
        meter.waiting = waits
      }
      return meter
    }
    guard !clients.isEmpty else { return result() }
    let deadline = DispatchTime.now() + .milliseconds(budgetMS)
    var entries = 256, bytes = 2*1024*1024
    let decoder = JSONDecoder()
    for index in profiles where sources.indices.contains(index) && sources[index].enabled && sources[index].kind == 1 {
      guard DispatchTime.now() < deadline else { return nil }
      guard let root = sources[index].configRoot?.appendingPathComponent("sessions",isDirectory:true),
            let path = try? StorageFolderPath.normalized(root.path) else { continue }
      // Check direct children without reading file data first. A local
      // sessions directory can still contain offloaded cloud placeholders.
      var identity = StorageFolderIdentity(volume:0,low:0), scan = AMStorageScan()
      am_storage_walk(path,10,UInt32(max(1,entries)),1,&identity,{ context, item in
        guard let context, let item else { return -1 }
        if item.pointee.depth > 0 { return 0 }
        if item.pointee.depth == 0 {
          context.assumingMemoryBound(to:StorageFolderIdentity.self).pointee = StorageFolderIdentity(item.pointee)
        }
        return 1
      },&scan)
      if scan.status == AM_FOLDER_WALK_MISSING { continue }
      guard scan.status == AM_FOLDER_WALK_OK, identity.valid, scan.examined <= entries,
            scan.denied == 0, scan.errors == 0, scan.symlinks == 0, scan.mounts == 0,
            scan.placeholders == 0, scan.special == 0, DispatchTime.now() < deadline else { return nil }
      let directory = URL(fileURLWithPath:path,isDirectory:true)
      var incomplete = false
      guard let iterator = fm.enumerator(at:directory,includingPropertiesForKeys:[],
                                        options:.skipsSubdirectoryDescendants,
                                        errorHandler:{ _,_ in incomplete = true; return false }) else { return nil }
      for case let file as URL in iterator {
        entries -= 1
        guard entries >= 0, DispatchTime.now() < deadline else { return nil }
        guard file.pathExtension == "json", file.deletingLastPathComponent().path == directory.path else { continue }
        guard let data = HubRole.limited(file,min(131_072,bytes)) else { return nil }
        bytes -= data.count
        guard let status = try? decoder.decode(Status.self,from:data),
              let row = clients[status.pid], (1...128).contains(status.sessionId.utf8.count),
              !status.sessionId.utf8.contains(0) else { continue }
        let stamp = status.statusUpdatedAt ?? 0
        let at = stamp > 10_000_000_000 ? stamp / 1000 : stamp
        guard at <= now+5, let live = owner(row,status.sessionId), live.born == row.born,
              live.started > 0, live.started <= now else { continue }
        let state = status.status ?? ""
        let signal = ExecutionSnapshot.waitSignal(state)
        let waiting = signal != nil && at <= now
        let key = keys[index]+"-"+status.sessionId.suffix(10)
        if reportWaiting, at >= live.started, at <= now, signal != nil || state == "busy" || state == "idle" {
          if !claimed.insert(row.id).inserted { complete = false }
          if let signal {
            waits.append(Agent(jobs:live.jobs,processBorn:live.born,jobsPartial:live.partial,signal:signal,
                               processID:row.id,id:key,provider:index,model:"",last:at))
          }
        }
        guard !live.jobs.isEmpty || (at >= live.started && (state == "busy" || waiting)) else { continue }
        agents.append(Agent(jobs:live.jobs,processBorn:live.born,jobsPartial:live.partial,
                            processID:row.id,id:key,provider:index,model:"",last:now))
      }
      guard !incomplete, DispatchTime.now() < deadline, StorageWorkFolder.identity(path) == identity else { return nil }
    }
    return result()
  }
}
