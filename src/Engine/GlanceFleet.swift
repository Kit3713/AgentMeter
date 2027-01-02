import Foundation

extension GlanceReading {
  private static func safeHost(_ alias:String) -> String {
    MachineReport.validName(alias) && !FleetID.valid(alias.lowercased()) ? alias : "Machine"
  }

  /// Use the same identity arbitration as the dashboard. MachineReport.combined
  /// deduplicates direct, folder and linked-hub snapshots and marks paused routes.
  static func document(_ options:GlanceCommand.Options,folder:URL?,now:Int) -> ObjectMap {
    if options.target == .local { return local(now:now).presentation(options,now:now) }
    let placeholder:Self
    switch options.target {
    case .machine(let name): placeholder = Self(host:safeHost(name))
    case .fleet: placeholder = Self(host:"@fleet")
    default: placeholder = Self(host:"Machine")
    }
    let policy:FleetPolicy?
    do { policy = try FleetPolicy.load() }
    catch { return placeholder.presentation(options,now:now,blocked:true) }
    let inventory = MachineReport.combined(folder,now:now)
    let own = HubRole.load()?.name.lowercased()
    let reports = inventory.items.filter {
      $0.id.lowercased() != own && policy?.accepts($0) != false && $0.valid
    }
    func denied() -> ObjectMap { placeholder.presentation(options,now:now,blocked:true) }
    func selected(_ candidates:[MachineReport]) -> ObjectMap {
      guard candidates.count == 1, let item = candidates.first else { return placeholder.presentation(options,now:now) }
      if case .machine(let name) = options.target {
        return remote(item,now:now,alias:name).presentation(options,now:now)
      }
      return remote(item,now:now).presentation(options,now:now)
    }
    switch options.target {
    case .installation(let id):
      // Public SSH summaries can carry a stable installation identity even
      // when detailed reads were never enabled. A folder alone cannot pin it.
      let enrolled = policy?.devices.values.contains { !$0.revoked && $0.machineID == id } == true
      let direct = inventory.directAliases.values.contains(id)
      guard enrolled || direct else { return denied() }
      return selected(reports.filter { $0.machineID == id })
    case .machine(let name):
      let alias = name.lowercased()
      if let pin = policy?.devices[alias] {
        guard !pin.revoked else { return denied() }
        return selected(reports.filter { $0.machineID == pin.machineID })
      }
      if let id = inventory.directAliases[alias] { return selected(reports.filter { $0.machineID == id }) }
      return selected(reports.filter { $0.id.lowercased() == alias })
    case .fleet:
      var readings = [local(now:now)]
      for item in reports { readings.append(remote(item,now:now)) }
      let aliases = Set(reports.map { $0.id.lowercased() }).union(inventory.directAliases.keys)
      let missing = FleetHub.list().filter {
        $0.hub != true && $0.id != own && policy?.devices[$0.id]?.revoked != true && !aliases.contains($0.id)
      }
      let result = combined(readings,missing:missing.count,incomplete:inventory.unavailable,now:now)
      return result.presentation(options,now:now)
    case .local: return placeholder.presentation(options,now:now)
    }
  }

  static func remote(_ item:MachineReport,now:Int,alias:String? = nil) -> Self {
    var reading = Self(host:safeHost(alias ?? item.id))
    guard item.valid else { return reading }
    guard item.fresh(now) else {
      if item.timestamp <= now { reading.stale(item.timestamp) }
      return reading
    }
    reading.include(item.timestamp,until:item.timestamp+151)
    reading.cores = item.cores
    reading.partial = item.partial
    reading.noAI = item.noAIDetected == true
    reading.resources(cpu:item.aiCPUPercent,memory:item.aiMemoryBytes,runtimeCPU:item.runtimeCPUPercent,
                      runtimeMemory:item.runtimeMemoryBytes,writes:item.writeBytesPerSecond,
                      children:item.childWriteBytesPerSecond,windows:item.platform == "Windows")
    if !item.runtimes.isEmpty || item.noAIDetected == true {
      reading.values[.runtimes] = Double(Set(item.runtimes).count)
    }
    if let totals = item.tools?.first(where:{ $0.id == "Local AI" }), totals.total > 0 {
      reading.values[.localTokens] = Double(totals.total)
    }
    reading.power(item.power)
    if let timers = item.timers { reading.timers(timers,at:item.timestamp,now:now) }
    if let busy = item.busy {
      reading.values[.busy] = Double(busy)
      if !item.partial { reading.activityAt = item.timestamp }
    }
    if !item.partial, let wait = item.waiting { reading.wait(wait,at:item.timestamp,now:now) }

    var accounts = [Int:[String:Int]]()
    for row in item.readings?["quotas"] ?? [] {
      let data = row.values
      guard data["uncapped"] == nil else { continue }
      guard let kind = data["sourceIndex"].flatMap(Int.init(exactly:)),
            let span = data["minutes"].flatMap(Int.init(exactly:)),
            let used = data["usedPct"], let time = data["observed"].flatMap(Int.init(exactly:)),
            time <= item.timestamp+5, let reset = data["reset"].flatMap(Int.init(exactly:)) else {
        reading.partial = true
        continue
      }
      let key = row.account ?? ""
      let ordinal = accounts[kind]?[key] ?? (accounts[kind]?.count ?? 0)+1
      accounts[kind,default:[:]][key] = ordinal
      if let q = GlanceWindow(host:reading.host,kind:kind,ordinal:ordinal,link:row.account,
                             minutes:span,used:used,observed:time,reset:reset,now:now,
                             pace:row.quotaPace(at:now)) {
        reading.append(q,limit:item.timestamp+151)
      } else { reading.partial = true }
    }
    if item.readings?["quotas"]?.isEmpty != false { reading.savedQuotas(item,now:now) }
    return reading
  }

  /// A basic machine report may omit the windows. Only reuse an inspected
  /// report for the same verified installation, current grant and selector.
  private mutating func savedQuotas(_ item:MachineReport,now:Int) {
    guard let id = item.machineID, fm.fileExists(atPath:FleetToolCache.file.path),
          let binding = try? FleetTools.Binding(item.id,expected:id),
          binding.live(now), binding.report?.timestamp == item.timestamp,
          let access = try? FleetToolCache.access(binding,now:now), access[.insights]?.state == "authorized",
          let result = try? FleetTools.inspect(binding,query:FleetDashboard.query(.quotas),source:"cached",now:now),
          let meta = result["fleet"] as? ObjectMap, meta["stale"] as? Bool == false,
          meta["quotaSuperseded"] as? Bool != true, let until = meta["freshUntil"] as? Int, until > now,
          let rows = result["windows"] as? [ObjectMap] else { return }
    var ordinals = [Int:[String:Int]]()
    for row in rows where row["state"] as? String == "fresh" {
      guard let family = row["provider"] as? String,
            let kind = ["Codex":0,"Claude":1,"Claude Code":1][family],
            let account = row["account"] as? String, FleetID.valid(account),
            let minutes = QuotaPolicy.number(row["minutes"]) as? Int,
            let used = QuotaPolicy.number(row["usedPct"])?.doubleValue,
            let observed = QuotaPolicy.number(row["observed"]) as? Int,
            let reset = QuotaPolicy.number(row["reset"]) as? Int else { partial = true; continue }
      let ordinal = ordinals[kind]?[account] ?? (ordinals[kind]?.count ?? 0)+1
      ordinals[kind,default:[:]][account] = ordinal
      let pace = (row["pace"] as? ObjectMap).flatMap { QuotaPace.checked($0,window:row,at:now) }
      if let q = GlanceWindow(host:host,kind:kind,ordinal:ordinal,link:nil,minutes:minutes,
                              used:used,observed:observed,reset:reset,now:now,pace:pace) {
        append(q,limit:until)
      }
    }
  }

  /// Rates and amounts add only across compatible reporting machines. CPU
  /// shares are weighted by measured core capacity. Child rates stay separate
  /// from inclusive AI totals and Windows transfers stay separate from writes.
  static func combined(_ readings:[Self],missing:Int,incomplete:Bool,now:Int) -> Self {
    var result = Self(host:"@fleet")
    let live = readings.filter { ($0.until ?? 0) > now && (!$0.values.isEmpty || !$0.windows.isEmpty) }
    guard !live.isEmpty else {
      result.staleAt = readings.compactMap(\.staleAt).max()
      return result
    }
    result.partial = incomplete || missing > 0 || live.count != readings.count || live.contains(where:\.partial)
    result.waitingComplete = !incomplete && missing == 0 && live.count == readings.count &&
      live.allSatisfy(\.waitingComplete)
    if result.waitingComplete && live.allSatisfy({ $0.activityAt != nil }) {
      result.activityAt = live.compactMap(\.activityAt).min()
    }
    result.estimatedSystem = live.contains(where:\.estimatedSystem)
    result.noAI = !incomplete && missing == 0 && live.count == readings.count && live.allSatisfy(\.noAI)
    result.observed = live.compactMap(\.observed).min()
    result.until = live.compactMap(\.until).min()
    result.values[.reporting] = Double(live.count)
    result.values[.total] = Double(readings.count + missing)
    for metric in Metric.allCases {
      let values = live.compactMap { row -> (Double,Int)? in
        row.values[metric].map { ($0,row.cores) }
      }
      guard !values.isEmpty else { continue }
      if values.count < live.count && metric != .next { result.partial = true }
      switch metric {
      case .cpu,.localCPU:
        let capacity = values.reduce(0) { $0 + $1.1 }
        if capacity > 0 {
          result.values[metric] = values.reduce(0.0) { $0 + $1.0 * Double($1.1) } / Double(capacity)
        }
      case .next: result.values[metric] = values.map(\.0).min()
      case .left,.reset,.reporting,.total: break
      default: result.values[metric] = values.reduce(0.0) { $0 + $1.0 }
      }
    }
    var linked = [String:GlanceWindow]()
    for row in live {
      for w in row.windows {
        guard let link = w.link else { result.windows.append(w); continue }
        let key = "\(w.kind)/\(link)/\(w.minutes)"
        if let old = linked[key], old.observed > w.observed ||
           (old.observed == w.observed && !GlanceWindow.tighter(w,old)) { continue }
        linked[key] = w
      }
    }
    result.windows.append(contentsOf:linked.values)
    return result
  }
}
