import Foundation

/// The UI can show historical sessions outside the activity scopes. Only
/// callers that have today's individual session rows offer the all/today view.
enum AgentScope: Int32 {
  case recent = 1, running, attention, waiting, all

  init?(_ name:String) {
    switch name {
    case "recent": self = .recent
    case "running": self = .running
    case "attention": self = .attention
    case "waiting": self = .waiting
    case "all", "today": self = .all
    default: return nil
    }
  }
}

struct AgentActivity {
  let now:Int, last:Int
  let running:Bool, flagged:Bool, waiting:Bool, local:Bool

  // Recent includes the two-minute boundary. Stop and cache evidence comes
  // from the open-left rolling window (now - 900, now]. A long running job
  // can require review even with no recent response.
  static let reviewSeconds = 900
  static func inReviewWindow(_ time:Int, now:Int) -> Bool {
    time > now-reviewSeconds && time <= now
  }
  static func isRecent(_ time:Int, now:Int) -> Bool { time > 0 && time >= now-120 && time <= now }
  private var recent:Bool { Self.isRecent(last,now:now) }
  func includes(_ scope:AgentScope, inPeriod:Bool) -> Bool {
    if scope == .all { return inPeriod || running || recent || waiting }
    guard !local else { return false }
    if waiting || scope == .waiting { return waiting && scope == .waiting }
    switch scope {
    case .running: return running
    case .recent: return running || recent
    case .attention: return flagged && (running || Self.inReviewWindow(last,now:now))
    default: return false
    }
  }
  var label:StaticString {
    if waiting { return "waiting" }
    if running { return "busy" }
    if recent { return "recent" }
    return last > 0 && last <= now ? "quiet" : "unknown"
  }
}

extension Agent {
  func activity(at now:Int, waiting:Bool = false) -> AgentActivity {
    AgentActivity(now:now,last:last,running:running,flagged:review?.flagged == true,
                  waiting:waiting || reportedWait == true,
                  local:!sources.indices.contains(provider) || sources[provider].kind == 6)
  }
  func activityState(now:Int, waiting:Bool = false) -> String {
    activity(at:now,waiting:waiting).label.description
  }
  func visible(_ scope:String, now:Int, waiting:Bool = false) -> Bool {
    guard let selected = AgentScope(scope) else { return false }
    return activity(at:now,waiting:waiting).includes(selected,inPeriod:counts.total > 0)
  }
  func matches(_ text:String, title:String = "") -> Bool {
    guard !text.isEmpty else { return true }
    let source = sources.indices.contains(provider) ? sources[provider] : nil
    let search = AgentSearch(key:id,provider:source?.desktopName,sourceKey:source?.key,
      name:title,model:model,signal:signal,review:review?.summary,pid:processID,jobs:jobs ?? [],
      children:(children ?? []).map { ($0.id,$0.model) })
    return search.matches(text)
  }
}

extension Meter {
  /// Machine-wide counts precede any view, search or limit. The collector
  /// has already removed verified waits and local inference from recent.
  var activityTotals: [String:Int] {
    let busy = busyCount
    return ["busy":busy,"recentOnly":recent.count-busy,"recentSubagents":childCount,"terminalJobs":jobCount]
  }
}

extension ViewData {
  /// Keep the session's recorded usage. A verified wait takes priority over
  /// a recent usage record, including in the native table and Qt projection.
  mutating func applyWaiting(_ waits:[Agent]) {
    meter.waiting = waits
    guard !waits.isEmpty else { return }
    var byID = Dictionary(waits.map { ($0.id,$0) },uniquingKeysWith:{ $0.last >= $1.last ? $0 : $1 })
    meter.waiting = byID.values.sorted { $0.last == $1.last ? $0.id < $1.id : $0.last > $1.last }
    meter.recent.removeAll { byID[$0.id] != nil }
    meter.quietReview?.removeAll { byID[$0.id] != nil }
    for i in agents.indices {
      guard let wait = byID.removeValue(forKey:agents[i].id) else { continue }
      agents[i].reportedWait = true
      agents[i].last = max(agents[i].last,wait.last)
      agents[i].signal = wait.signal
      agents[i].processID = wait.processID
      agents[i].processBorn = wait.processBorn
      agents[i].jobs = wait.jobs
      agents[i].jobsPartial = wait.jobsPartial
      agents[i].running = false
      agents[i].busySince = nil
    }
    // A permission request can precede the session's first usage event.
    for var wait in byID.values {
      wait.reportedWait = true
      wait.running = false
      wait.busySince = nil
      agents.append(wait)
    }
    agents.sort { $0.last == $1.last ? $0.id < $1.id : $0.last > $1.last }
  }
}

/// Qt supplies the same display fields using its existing opaque session and
/// helper labels. Search never needs a transcript, filesystem path or raw ID.
private struct AgentSearch {
  let key:String
  let provider:String?, sourceKey:String?, name:String?, model:String?, signal:String?, review:String?
  let pid:Int?
  let jobs:[TerminalJob]
  let children:[(String,String)]

  func matches(_ text:String) -> Bool {
    let term = text.trimmingCharacters(in:.whitespacesAndNewlines)
    if term.isEmpty { return true }
    func hit(_ s:String?) -> Bool { s?.localizedCaseInsensitiveContains(term) == true }
    if hit(key) || hit(provider) || hit(sourceKey) || hit(name) || hit(model) ||
       hit(signal) || hit(review) || hit(pid.map(String.init)) { return true }
    if jobs.contains(where:{ hit("\($0.id) \($0.pid) \($0.label)") }) { return true }
    return children.contains { hit("\($0.1) \($0.0)") }
  }
}

// Only the opaque scope handle crosses the boundary on the hot path.
@_cdecl("am_engine_v1_agent_scope")
public func desktopAgentScope(_ name:UnsafePointer<CChar>?) -> Int32 {
  guard let name else { return 0 }
  return AgentScope(String(cString:name))?.rawValue ?? 0
}

@_cdecl("am_engine_v1_agent_visible")
public func desktopAgentVisible(_ scope:Int32, _ now:Int64, _ last:Int64, _ running:Int32,
                                _ flagged:Int32, _ waiting:Int32, _ local:Int32, _ inPeriod:Int32) -> Int32 {
  guard let selection = AgentScope(rawValue:scope), now > 0 else { return 0 }
  let state = AgentActivity(now:Int(now),last:Int(last),running:running != 0,flagged:flagged != 0,
                            waiting:waiting != 0,local:local != 0)
  return state.includes(selection,inPeriod:inPeriod != 0) ? 1 : 0
}

@_cdecl("am_engine_v1_agent_state")
public func desktopAgentState(_ now:Int64, _ last:Int64, _ running:Int32, _ waiting:Int32) -> UnsafePointer<UInt8> {
  AgentActivity(now:max(0,Int(now)),last:Int(last),running:running != 0,flagged:false,
                waiting:waiting != 0,local:false).label.utf8Start
}

@_cdecl("am_engine_v1_agent_matches")
public func desktopAgentMatches(_ key:UnsafePointer<CChar>?, _ term:UnsafePointer<CChar>?,
                                _ bytes:UnsafePointer<UInt8>?, _ size:Int64) -> Int32 {
  guard let key, let term, let bytes, size > 0, size <= EngineBridge.inputLimit,
        let row = try? JSONSerialization.jsonObject(with:Data(bytes:bytes,count:Int(size))) as? ObjectMap
  else { return 0 }
  let jobs = (row["jobs"] as? [ObjectMap] ?? []).compactMap { job -> TerminalJob? in
    guard let id = job["id"] as? String, let pid = job["pid"] as? Int else { return nil }
    return TerminalJob(id:id,pid:pid,start:0,tools:job["tools"] as? [String] ?? [])
  }
  let childModels = row["childModels"] as? [String:String] ?? [:]
  let search = AgentSearch(key:String(cString:key),provider:nil,sourceKey:row["sourceKey"] as? String,
    name:row["name"] as? String,model:row["lastModel"] as? String,signal:row["signal"] as? String,
    review:row["reviewSummary"] as? String,pid:row["pid"] as? Int,jobs:jobs,
    children:(row["children"] as? [String] ?? []).map { ($0,childModels[$0] ?? "") })
  return search.matches(String(cString:term)) ? 1 : 0
}
