import Foundation
import AgentMeterCore

/// Only explicit links can identify the same subscription on two computers.
/// Neither that link nor an account key or user-assigned profile label leaves
/// this projection. The cutoff applies to the particular provider and window.
struct GlanceWindow {
  let host:String
  let kind:Int
  let ordinal:Int
  let link:String?
  let minutes:Int
  let left:Double
  let observed:Int
  let reset:Int
  let until:Int
  let forecast:GlanceForecast?

  init?(host:String,kind:Int,ordinal:Int,link:String?,minutes:Int,used:Double,
        observed:Int,reset:Int,now:Int,pace:QuotaPace? = nil) {
    guard (0...3).contains(kind), QuotaPolicy.windows.contains(minutes),
          QuotaPolicy.validReset(reset,after:observed), (0...100).contains(used),
          am_quota_fresh(Int32(kind),Int32(minutes),used,Int64(reset),Int64(observed),Int64(now)) else { return nil }
    self.host = host
    self.kind = kind
    self.ordinal = ordinal
    self.link = link.flatMap { Source.validLink($0) ? $0 : nil }
    self.minutes = minutes
    let balance = QuotaPolicy.amounts(from:0,to:used)
    // Preserve a real fractional reading even when display rounding, or
    // subtracting a very small positive amount from 100, reaches an endpoint.
    left = used == 0 ? 100 : min(Double(100).nextDown,balance.left/balance.scale)
    self.observed = observed
    self.reset = reset
    if let pace,pace.minutes == minutes,pace.asOf == observed,pace.reset == reset,
       pace.usedPct == used {
      forecast = GlanceForecast.window(pace,at:now)
    } else if pace == nil {
      // With only a balance and a deadline we can show a sustainable
      // hourly budget. A conflicting pace must never become a projection.
      let window:ObjectMap = ["minutes":minutes,"usedPct":used,"observed":observed,
        "reset":reset,"validUntil":observed+Int(am_quota_lifetime(Int32(kind)))]
      forecast = GlanceForecast(QuotaGuidance.plan([window],at:now),at:now)
    } else { forecast = nil }
    until = min(reset,observed + Int(am_quota_lifetime(Int32(kind))),forecast?.validUntil ?? reset)
  }
  static func label(kind:Int,ordinal:Int) -> String {
    let families = ["Codex","Claude","AG Gemini","AG Claude/GPT","Grok"]
    let family = families.indices.contains(kind) ? families[kind] : "Plan"
    return ordinal > 1 ? family + " " + String(ordinal) : family
  }
  var label:String { Self.label(kind:kind,ordinal:ordinal) }
  func row(fleet:Bool) -> ObjectMap {
    let name = fleet ? (host == "@local" ? "Local" : host) + " · " + label : label
    var result:ObjectMap = ["provider":kind,"label":name,"leftPct":left,"minutes":minutes,"reset":reset]
    if let forecast {
      result["forecast"] = forecast.text
      result["forecastUntil"] = min(until,forecast.validUntil)
    }
    return result
  }
  static func tighter(_ a:Self,_ b:Self) -> Bool {
    if a.left != b.left { return a.left < b.left }
    if a.reset != b.reset { return a.reset < b.reset }
    if a.kind != b.kind { return a.kind < b.kind }
    if a.minutes != b.minutes { return a.minutes < b.minutes }
    return a.host == b.host ? a.ordinal < b.ordinal : a.host < b.host
  }
}

/// Numeric data only. Bounds and missing-value semantics are shared between
/// the native and Qt hosts, whether rendered once or on a subscription.
struct GlanceReading {
  let host:String
  var observed:Int?, until:Int?, staleAt:Int?
  var partial = false, estimatedSystem = false, noAI = false
  var waitingComplete = false
  var activityAt:Int?
  var cores = 0
  var values = [GlanceMetric:Double]()
  var windows = [GlanceWindow]()

  mutating func include(_ at:Int,until end:Int) {
    observed = min(observed ?? at,at)
    until = min(until ?? end,end)
  }
  mutating func stale(_ at:Int) {
    guard (1...QuotaPolicy.lastTimestamp).contains(at) else { return }
    staleAt = max(staleAt ?? at,at)
    partial = true
  }
  mutating func append(_ window:GlanceWindow,limit:Int) {
    windows.append(window)
    include(window.observed,until:min(limit,window.until))
  }
  mutating func timers(_ summary:TimerSummary,at stamp:Int,now:Int) {
    guard summary.valid(at:stamp), (now-150...now+10).contains(summary.asOf),
          summary.nextDeadline.map({ $0 > now }) != false else { partial = true; return }
    values[.expired] = Double(summary.expired)
    values[.active] = Double(summary.active)
    values[.next] = summary.nextDeadline.map(Double.init)
    include(summary.asOf,until:min(summary.asOf+151,summary.nextDeadline ?? Int.max))
  }
  mutating func wait(_ observation:FleetWaiting,at stamp:Int,now:Int) {
    guard observation.valid(at:stamp), ExecutionSnapshot.state(observation.observed,now:now) == "fresh" else {
      partial = true
      return
    }
    values[.waiting] = Double(observation.tools.reduce(0) { $0 + $1.count })
    waitingComplete = true
    include(observation.observed,until:observation.observed+91)
  }
  mutating func power(_ sample:PowerSample?) {
    guard let sample, sample.valid else { return }
    estimatedSystem = sample.systemMeasured != true
    values[.systemPower] = sample.systemW
    values[.aiPower] = sample.aiW
    values[.localPower] = sample.localTotalW
    partial = partial || sample.partial || sample.coverage < 1
  }
  mutating func resources(cpu:Double?,memory:Int?,runtimeCPU:Double?,runtimeMemory:Int?,
                          writes:Int?,children:Int?,windows:Bool) {
    func bytes(_ count:Int?) -> Double? {
      guard let count, (0...1_000_000_000_000_000).contains(count) else { return nil }
      return Double(count)
    }
    values[.cpu] = MachineReport.cpu(cpu)
    values[.localCPU] = MachineReport.cpu(runtimeCPU)
    values[.memory] = bytes(memory)
    values[.localMemory] = bytes(runtimeMemory)
    values[windows ? .transfers : .writes] = bytes(writes)
    values[windows ? .childTransfers : .childWrites] = bytes(children)
  }

  private mutating func usage(_ meter:Meter,now:Int) {
    partial = partial || !meter.problems.isEmpty
    values[.busy] = Double(meter.busyCount)
    if meter.problems.isEmpty { activityAt = meter.updated }
    include(meter.updated,until:meter.updated+91)
    guard midnight(meter.updated) == midnight(now) else { return }
    var tokens = 0
    for index in sources.indices where sources[index].kind == 6 && sources[index].enabled {
      let c = meter.today[index]
      for n in [c.fresh,c.cached,c.output] {
        let (next,overflow) = tokens.addingReportingOverflow(n)
        guard n >= 0, !overflow, next <= 1_000_000_000_000_000 else { partial = true; return }
        tokens = next
      }
    }
    if tokens > 0 {
      values[.localTokens] = Double(tokens)
      include(meter.updated,until:midnight(now,1))
    }
  }

  private mutating func allowances(_ meter:Meter?,now:Int) {
    // Accept already-delivered status-line receipts. Do not open the activity
    // database, enumerate source folders, inspect account files or start a CLI.
    let limits = meter.map { m in
      m.limits.filter { $0.time <= m.updated+5 && m.matchesQuotaBinding($0) }
    } ?? []
    let receipts = QuotaBridge.localReceipts(at:now)
    let latest = QuotaPolicy.latest(limits + receipts,now:now,allowStale:true)
    var ordinals = [Int:Int]()
    for i in sources.indices where QuotaPolicy.supported(i) {
      let kind = sources[i].kind
      ordinals[kind,default:0] += 1
      for span in QuotaPolicy.windows {
        guard let sample = latest[QuotaBridge.key(i,span)] else { continue }
        let matches = meter?.limit(i,span).map { QuotaPace.sameReading($0,sample) } == true
        guard let row = GlanceWindow(host:host,kind:kind,ordinal:ordinals[kind] ?? 1,link:sources[i].fleetID,
            minutes:span,used:sample.used,observed:sample.time,reset:sample.reset,now:now,
            pace:matches ? meter?.pace(i,span,at:now) : nil) else {
          if sample.time <= now { stale(sample.time) }
          continue
        }
        append(row,limit:row.until)
      }
    }
  }

  static func local(now:Int) -> Self {
    var reading = Self(host:"@local")
    let snapshot = ExecutionSnapshot.read(Meter.self,cache)
    let meter = snapshot.flatMap { item -> Meter? in
      guard MonitorCommand.valid(item), item.recent.count <= 65_536,
            item.limits.count <= 1024 else { return nil }
      guard ExecutionSnapshot.state(item.updated,now:now) == "fresh" else {
        if item.updated <= now { reading.stale(item.updated) }
        return nil
      }
      return item
    }
    if let meter { reading.usage(meter,now:now) }
    reading.allowances(meter,now:now)

    let saved = ExecutionSnapshot.read(Impact.self,Impact.file)
    let current = saved.flatMap { ExecutionSnapshot.state($0.load.t,now:now) == "fresh" ? $0 : nil }
    let watcher = current == nil ? HeadlessSample.read(now:now) : nil
    if let impact = current ?? watcher?.impact {
      let load = impact.load
      if (1...65_536).contains(load.cores), impact.rows.count <= 65_536, load.t > 0 {
        let paired = (0.1...95).contains(load.seconds)
        let local = impact.localRows
        reading.cores = load.cores
        reading.noAI = impact.noAIDetected == true
        reading.resources(cpu:paired ? load.machineShare : nil,memory:load.memory,
          runtimeCPU:paired ? load.share(load.runtimeCPU ?? cpuSum(local)) : nil,
          runtimeMemory:load.runtimeMemory ?? measuredSum(local.map(\.memory)),
          writes:paired ? load.storageRateBytes(\.written) : nil,
          children:paired ? load.storageRateBytes(\.children) : nil,
          windows:FleetInspection.platformName == "Windows")
        if !local.isEmpty || (load.visible > 0 && load.processScopeComplete == true) {
          reading.values[.runtimes] = Double(Set(local.map(\.provider)).count)
        }
        if paired { reading.power(load.power) }
        reading.partial = reading.partial || load.processScopeComplete == false || watcher?.partial == true
          || impact.rows.contains { $0.taskIOPartial == true }
        reading.include(load.t,until:load.t+91)
        if let meter, let waits = FleetWaiting.capture(meter,impact) {
          reading.wait(waits,at:load.t,now:now)
        } else if let watcher, !watcher.partial, let waits = watcher.waiting {
          reading.wait(waits,at:load.t,now:now)
        }
      } else { reading.partial = true }
    } else if let saved, saved.load.t <= now { reading.stale(saved.load.t) }
    // An absent timer store does not establish a fresh collector. Peek evaluates
    // elapsed countdowns in memory without updating conditions or acknowledgments.
    if fm.fileExists(atPath:TimerStore.file.path), let timers = TimerStore.peek(now:now),
       timers.active > 0 || timers.expired > 0 || reading.until != nil {
      reading.timers(timers,at:now,now:now)
    }
    return reading
  }
}
