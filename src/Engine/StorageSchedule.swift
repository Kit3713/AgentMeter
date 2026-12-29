import Foundation

/// Local opt-ins only. A background check requires an explicit schedule for
/// the feature, a real collector profile and an elapsed interval. This is not
/// an OS job. Gaps while the app isn't running are never backfilled.
enum StorageSchedule {
  enum Topic:String, Codable, CaseIterable { case health, footprint }

  struct Rule:Codable {
    var hours:Int
    var start:Int
    var attempt:Int?
    var valid:Bool {
      [6,24].contains(hours) && (1...32_503_680_000).contains(start) &&
        (attempt.map { (start...32_503_680_000).contains($0) } ?? true)
    }
    func next(_ latest:Int?) -> Int {
      max(start,attempt ?? 0,latest ?? 0) + hours * 3600
    }
  }
  struct Config:Codable {
    var schema = 1
    var rules = [String:Rule]()
    var valid:Bool {
      schema == 1 && rules.allSatisfy { Topic(rawValue:$0.key) != nil && $0.value.valid }
    }
  }
  static var file:URL { support.appendingPathComponent("storage-schedules.json") }
  private static let invalid = EngineFailure("Invalid storage schedule. Use --every-hours 6, 24 or off. Add --apply to save.")
  private static func read() throws -> Config {
    let config = try StorageFile.read(Config.self,from:file) ?? Config()
    guard config.valid else { throw EngineFailure("Saved check schedules are unavailable.",2) }
    return config
  }
  private static func latest(_ topic:Topic) -> Int? {
    switch topic {
    case .health: return (try? StorageDeviceStore.read(imported:false))?.sampledAt
    case .footprint:
      guard let reading = try? StorageFile.read(StorageFootprint.Record.self,from:StorageFootprint.file),
            reading.valid else { return nil }
      return reading.at
    }
  }
  private static func render(_ rule:Rule?, latest:Int?) -> ObjectMap {
    ["state":rule == nil ? "manual" : "enabled",
     "everyHours":rule?.hours as Any? ?? NSNull(),
     "lastAttempt":rule?.attempt as Any? ?? NSNull(),
     "nextAt":rule?.next(latest) as Any? ?? NSNull()]
  }
  static func status(_ topic:Topic, latest:Int?) -> ObjectMap {
    do { return render(try read().rules[topic.rawValue],latest:latest) }
    catch { return ["state":"unavailable"] }
  }
  static func setting(_ topic:Topic) throws -> String {
    try read().rules[topic.rawValue].map { String($0.hours) } ?? "off"
  }
  static func command(_ topic:Topic,_ args:[String], now:Int, expected:String? = nil) throws -> ObjectMap {
    guard (1...32_503_680_000).contains(now), args.filter({$0 == "--json"}).count <= 1,
          args.filter({$0 == "--apply"}).count <= 1 else { throw invalid }
    let flags = args.filter { $0 != "--json" && $0 != "--apply" }
    let apply = args.contains("--apply")
    guard flags.count == 2, flags[0] == "--every-hours", ["6","24","off"].contains(flags[1]) else {
      throw invalid
    }
    let requested = Int(flags[1])
    func edit() throws -> ObjectMap {
      var value = try read()
      let old = value.rules[topic.rawValue]
      if let expected, expected != (old.map { String($0.hours) } ?? "off") { throw FleetOperator.changed }
      if requested != old?.hours {
        value.rules[topic.rawValue] = requested.map { Rule(hours:$0,start:now) }
        if apply { try StorageFile.write(value,to:file) }
      }
      var reply = render(value.rules[topic.rawValue],latest:latest(topic))
      reply["applied"] = apply
      reply["topic"] = topic.rawValue
      reply["schema"] = 1
      return reply
    }
    if !apply { return try edit() }
    try IndexDatabase.ensureDirectory(support)
    return try IndexLease.withLock(file,edit)
  }

  /// Reserve an attempt under the cross-process lock. Retrying a slow or
  /// denied device on every poll would itself create disk traffic. Keep
  /// only one due task per tick and do not catch up missed intervals.
  @discardableResult
  static func performDue(now:Int, _ perform:(Topic) throws -> Void) throws -> Bool {
    guard (1...32_503_680_000).contains(now), fm.fileExists(atPath:file.path) else { return false }
    func due(_ config:Config) -> Topic? {
      Topic.allCases.first {
        guard let entry = config.rules[$0.rawValue], now >= entry.next(nil) else { return false }
        return now >= entry.next(latest($0))
      }
    }
    guard due(try read()) != nil else { return false }
    return try IndexLease.withLock(file) {
      var config = try read()
      guard let topic = due(config) else { return false }
      config.rules[topic.rawValue]?.attempt = now
      try StorageFile.write(config,to:file)
      try perform(topic)
      return true
    }
  }

  private static func enabled(_ profile:URL, includeProjects:Bool) -> Bool {
    !StorageDevices.isolated && profile == support &&
      (fm.fileExists(atPath:file.path) || (includeProjects && fm.fileExists(atPath:StorageFolders.file.path)))
  }

  /// Both collectors run at most one opted-in check on a successful tick.
  /// Headless callers already run off the UI thread. Finish any due check
  /// before a one-shot watcher exits, after releasing the archive lease.
  static func runDue(_ now:Int, profile:URL, includeProjects:Bool = true) {
    guard enabled(profile,includeProjects:includeProjects) else { return }
    var attempted = false
    _ = try? performDue(now:now) { topic in
      attempted = true
      switch topic {
      case .health: _ = try StorageDevices.action(["--refresh"],now:now)
      case .footprint: _ = try StorageFootprint.action(["scan"],now:now)
      }
    }
    if !attempted && includeProjects { _ = try? StorageFolders.runDue(now:now) }
  }

  static func enqueue(_ now:Int, profile:URL, includeProjects:Bool) {
    guard enabled(profile,includeProjects:includeProjects) else { return }
    let context = EngineContext.active
    DispatchQueue.global(qos:.utility).async {
      EngineContext.$active.withValue(context) {
        runDue(now,profile:profile,includeProjects:includeProjects)
      }
    }
  }
}
