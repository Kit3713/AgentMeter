import Foundation

/// Serialize changes across dashboards, collectors and independent CLI
/// processes. A wait never holds the writer lease while sleeping.
enum TimerStore {
  static var file:URL {
    support.appendingPathComponent("watchdogs",isDirectory:true).appendingPathComponent("timers.json")
  }
  static let limit = 256
  static let unavailable = EngineFailure("Cannot verify the local timer store. Check access and the system clock.",2)
  static let changed = EngineFailure("Timer changed or is no longer eligible. Check its status.",2)
  static let missing = EngineFailure("No matching timer. Use timer list to check the ID.",2)
  private static let maxBytes = 524_288
  private struct EarlierClock:LocalizedError {
    var errorDescription:String? { TimerStore.unavailable.message }
  }

  /// An independent CLI process can enter the queue just before a second
  /// ticks and acquire the lease after a writer whose clock already ticked.
  /// Re-read the actual clock only on this pre-transaction failure. Reviewed
  /// actions and Fleet captures must keep their original checked time.
  static func local<T>(now:Int,clock:()->Int,_ operation:(Int)throws->T) throws -> (value:T,at:Int) {
    var stamp = now
    // A burst may span more than one tick. Advance only on evidence that a
    // newer writer committed, and only within the original three-second cap.
    for _ in 0...3 {
      do { return (try operation(stamp),stamp) }
      catch is EarlierClock {
        let current = clock()
        guard current > stamp, current <= now+3 else { throw unavailable }
        stamp = current
      }
    }
    throw unavailable
  }

  private struct Ledger:Codable,Equatable {
    var version = 1
    var savedAt:Int
    var items = [WatchdogTimer]()
    // Acknowledgment and OS notification delivery are different operations.
    // A CLI status read or wait must never consume a desktop notification.
    var delivered = [String]()

    var valid:Bool {
      guard version == 1, (1...WatchdogTimer.lastTime).contains(savedAt), items.count <= limit,
            delivered.count <= items.count, Set(delivered).count == delivered.count,
            Set(items.map(\.id)).count == items.count, items.allSatisfy({ $0.valid(at:savedAt) }) else { return false }
      return Set(delivered).isSubset(of:Set(items.filter { $0.state == "expired" }.map(\.id)))
    }

    // A wall deadline can expire on any rule. Only the requested metric
    // rules need evidence, and each must be evaluated once under the lease.
    func needsObservation(_ now:Int,conditions:Bool,only id:String?) -> Bool {
      items.contains { row in
        guard row.state == "active" else { return false }
        if let due = row.deadline, due <= now { return true }
        return conditions && row.watch != nil && (id == nil || id == row.id)
      }
    }

    mutating func observe(_ now:Int,conditions:Bool,only id:String? = nil) {
      // Always advance wall deadlines, even when a scoped reader cannot
      // request measurements. Never collect evidence for unrelated rules.
      for i in items.indices where items[i].state == "active" {
        if let due = items[i].deadline, due <= now { items[i].state = "expired" }
      }
      guard conditions else { return }
      let watches = items.filter {
        $0.state == "active" && $0.watch != nil && (id == nil || $0.id == id)
      }
      guard !watches.isEmpty else { return }
      let evidence = (try? TimerEvidence.evaluate(watches,now:now)) ?? [:]
      for i in items.indices where items[i].state == "active" && items[i].watch != nil {
        if let id, items[i].id != id { continue }
        var next = items[i]
        let record = evidence[next.id] ?? .unavailable
        next.observation = record
        if let fired = record.triggeredAt {
          next.deadline = fired
          next.state = "expired"
        }
        if next.valid(at:now) { items[i] = next }
        else { items[i].observation = .unavailable }
      }
    }

    mutating func makeRoom() throws {
      guard items.count >= limit else { return }
      guard let index = items.indices.filter({ items[$0].finishedAt != nil }).min(by:{
        (items[$0].finishedAt ?? 0) < (items[$1].finishedAt ?? 0)
      }) else { throw EngineFailure("Timer limit reached. Cancel or acknowledge one before setting another.",2) }
      items.remove(at:index)
    }

    mutating func claim() -> [WatchdogTimer] {
      let sent = Set(delivered)
      let due = items.filter { $0.state == "expired" && !sent.contains($0.id) }
      delivered += due.map(\.id)
      return due
    }

    // A steady stream below a threshold does not require a write every
    // second. Keep the latest clear reading for the caller, checkpoint it
    // periodically, and persist all active streaks and transitions at once.
    func needsSave(after old:Self,now:Int) -> Bool {
      if self == old { return false }
      guard now-old.savedAt < 60, delivered == old.delivered, items.count == old.items.count else { return true }
      for (prior,item) in zip(old.items,items) where prior != item {
        guard let a = prior.observation, let b = item.observation,
              a.state == b.state, a.source == b.source, a.reset == b.reset,
              a.state == "clear" || a.state == "stale" else { return true }
        var restored = item
        restored.observation = a
        if restored != prior { return true }
      }
      return false
    }
  }

  private static func safe(_ url:URL) throws {
    guard (try? fm.destinationOfSymbolicLink(atPath:url.path)) == nil else { throw unavailable }
    if fm.fileExists(atPath:url.path) {
      guard try fm.attributesOfItem(atPath:url.path)[.type] as? FileAttributeType == .typeRegular else {
        throw unavailable
      }
    }
  }

  private static func load(_ url:URL,now:Int) throws -> Ledger {
    try safe(url)
    guard fm.fileExists(atPath:url.path) else { return Ledger(savedAt:now) }
    let data:Data?
    do {
      let handle = try FileHandle(forReadingFrom:url)
      defer { try? handle.close() }
      data = try handle.read(upToCount:maxBytes+1)
    }
    guard let data, data.count <= maxBytes,
          let ledger = try? JSONDecoder().decode(Ledger.self,from:data), ledger.valid else { throw unavailable }
    guard ledger.savedAt <= now else { throw EarlierClock() }
    return ledger
  }

  private static func transact<T>(now:Int,write:Bool = true,creating:Bool = false,
                                  conditions:Bool = true,only id:String? = nil,reading:Bool = false,
                                  _ body:(inout Ledger) throws -> T) throws -> T {
    let url = file, directory = url.deletingLastPathComponent()
    guard (1...WatchdogTimer.lastTime).contains(now) else { throw unavailable }
    do {
      if !fm.fileExists(atPath:directory.path) && !(creating && write) {
        guard (try? fm.destinationOfSymbolicLink(atPath:directory.path)) == nil else { throw unavailable }
        var empty = Ledger(savedAt:now)
        return try body(&empty)
      }
      try IndexDatabase.ensureDirectory(directory)
      try safe(url.appendingPathExtension("lock"))
      // StateFile publishes a complete replacement. Plain countdown reads
      // can use the last committed snapshot while a writer prepares the next.
      // An expiry, condition update or notification claim that can persist
      // must instead read again under the lease, before evaluating evidence.
      if reading {
        var snapshot = try load(url,now:now)
        if !write || !snapshot.needsObservation(now,conditions:conditions,only:id) {
          if !write { snapshot.observe(now,conditions:conditions,only:id) }
          return try body(&snapshot)
        }
      }
      // Give competing saves a bounded turn. Keep read-only Fleet previews
      // short and never retry a command that has already entered its body.
      var entered = false
      do {
        return try IndexLease.withLock(url,waitMilliseconds:write ? 2500 : 600) {
          entered = true
          let original = try load(url,now:now)
          var next = original
          next.observe(now,conditions:conditions,only:id)
          let value = try body(&next)
          if write && next.needsSave(after:original,now:now) {
            next.savedAt = now
            guard next.valid else { throw unavailable }
            let data = try JSONEncoder().encode(next)
            guard data.count <= maxBytes else { throw unavailable }
            try StateFile.replace(data,to:url)
          }
          return value
        }
      } catch IndexDatabase.Failure.busy where !entered {
        throw EngineFailure("Timer store is busy. Try again shortly.",2)
      }
    } catch let failure as EngineFailure { throw failure }
    catch let early as EarlierClock { throw early }
    catch { throw unavailable }
  }

  static func rows(now:Int,includeConditions:Bool = true,persist:Bool = true,only id:String? = nil) throws -> [WatchdogTimer] {
    try transact(now:now,write:persist,conditions:includeConditions,only:id,reading:true) { state in
      WatchdogTimer.ordered(state.items.filter { (id == nil || $0.id == id) && (includeConditions || $0.watch == nil) })
    }
  }

  static func status(_ id:String,now:Int) throws -> WatchdogTimer {
    guard FleetID.valid(id) else { throw missing }
    return try transact(now:now,only:id,reading:true) { state in
      guard let row = state.items.first(where:{ $0.id == id }) else { throw missing }
      return row
    }
  }

  static func summary(now:Int) -> TimerSummary? {
    try? transact(now:now,reading:true) { TimerSummary($0.items,now:now) }
  }

  static func peek(now:Int) -> TimerSummary? {
    try? transact(now:now,write:false,conditions:false,reading:true) { TimerSummary($0.items,now:now) }
  }

  static func observe(now:Int,deliver:Bool) -> (summary:TimerSummary?,events:[WatchdogTimer]) {
    (try? transact(now:now) { state in
      (TimerSummary(state.items,now:now),deliver ? state.claim() : [])
    }) ?? (nil,[])
  }

  static func collect(now:Int) -> [WatchdogTimer] {
    observe(now:now,deliver:true).events
  }

  static func change(_ action:String,id:String,durationSeconds:Int? = nil,mode:String = "countdown",
                     watch:TimerWatch? = nil,name:String? = nil,expectedGeneration:Int? = nil,
                     expectedDeadline:Int? = nil,expectedState:String? = nil,expectedReset:Int? = nil,
                     allowConditions:Bool = true,now:Int,apply:Bool,preserveLocalAlert:Bool = false,
                     review:(WatchdogTimer?,WatchdogTimer)throws->Void = { _,_ in })
      throws -> (before:WatchdogTimer?,after:WatchdogTimer) {
    guard FleetID.valid(id), name.map(WatchdogTimer.validName) != false else { throw changed }
    let result = try transact(now:now,write:apply,creating:action == "set",
                              conditions:allowConditions && action != "set",only:id) { state -> (WatchdogTimer?,WatchdogTimer)? in
      if action == "set" {
        if let watch, watch.valid, !watch.supported(on:FleetInspection.platformName) {
          throw EngineFailure("Windows cannot isolate process storage writes. Choose host-writes for measured disk activity.",2)
        }
        guard let seconds = durationSeconds, (0...WatchdogTimer.maximumDuration).contains(seconds),
              now+seconds <= WatchdogTimer.lastTime, expectedGeneration == nil, expectedDeadline == nil,
              expectedState == nil, !state.items.contains(where:{ $0.id == id }) else { throw changed }
        let item = WatchdogTimer(id:id,name:name,mode:mode,watch:watch,createdAt:now,checkedAt:now,
            durationSeconds:seconds,deadline:watch == nil ? now+seconds : nil,generation:1,state:"active")
        guard allowConditions || watch == nil, item.valid(at:now) else { throw changed }
        try state.makeRoom()
        try review(nil,item)
        state.items.insert(item,at:0)
        return (nil,item)
      }
      guard name == nil, durationSeconds == nil, watch == nil, mode == "countdown",
            let index = state.items.firstIndex(where:{ $0.id == id }) else { throw missing }
      let prior = state.items[index]
      guard allowConditions || prior.watch == nil,
            expectedGeneration == nil || prior.observation?.reset == expectedReset,
            expectedGeneration.map({ $0 == prior.generation }) != false,
            expectedDeadline.map({ $0 == prior.deadline }) != false,
            expectedState.map({ $0 == prior.state }) != false else { throw changed }
      // A CLI check-in or cancellation may be the first observer of a brief
      // threshold crossing. Preserve the alert before rejecting the edit.
      // A preview or a reviewed Fleet operation cannot take this path.
      if preserveLocalAlert, apply, expectedGeneration == nil, prior.state == "expired",
         action == "check-in" || action == "cancel" { return nil }
      var item = prior
      item.generation += 1
      switch (action,prior.state) {
      case ("check-in","active"):
        item.checkedAt = now
        item.deadline = item.watch == nil ? now+item.durationSeconds : nil
        item.observation = nil
      case ("cancel","active"):
        item.state = "canceled"
        item.finishedAt = now
      case ("acknowledge","expired"):
        item.state = "acknowledged"
        item.finishedAt = now
        state.delivered.removeAll { $0 == id }
      default: throw changed
      }
      guard item.valid(at:now) else { throw changed }
      try review(prior,item)
      state.items[index] = item
      return (prior,item)
    }
    guard let result else { throw changed }
    return result
  }
}
