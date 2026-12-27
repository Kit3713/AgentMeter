import Foundation

enum IndexCommand {
  static let help = """
    agentmeter index [status|preview|verify] [--json]
    agentmeter index update [--budget-ms 1..600000] [--json]
    agentmeter index watch --count N --interval SECONDS [--json]
    agentmeter index backup [--json]
    agentmeter index restore --backup NAME [--apply] [--json]
    agentmeter index retention --days N|all [--apply] [--json]
    agentmeter index retention --days N|all --backup-first --revision REV --apply [--json]

    Status, preview and verify read cached history. Update imports configured
    local sources in bounded batches. It does not contact providers. Repeat an
    update with budgetExhausted=true to continue the same backfill. The default
    budget is 1000 ms, checked between files and chunks. Watch samples immediately
    then after each interval. Count and interval must be positive integers whose
    product does not exceed 3600. Its totals span all samples. A schema upgrade backs
    up an existing archive first. Use status to list available backup names.
    Restore and retention preview their effects until you pass --apply. Keep
    1..36500 local calendar days including today, or all (the default). Retention
    leaves source files and separate backups alone. For guarded changes, pass
    the preview revision with --backup-first to require a verified snapshot
    and reject stale previews. Quit the active collector before making changes.
    Exit 1 indicates invalid input, 2 unavailable data.
    """

  static func run(_ args:[String], now:Int) throws -> [String:Any] {
    try run(args,now:now,url:Archive.file)
  }

  static func run(_ args:[String], now:Int, url:URL) throws -> [String:Any] {
    var options = args
    if let i = options.firstIndex(of:"--json") { options.remove(at:i) }
    let action = options.isEmpty ? "status" : options.removeFirst()
    let apply = options.contains("--apply")
    if let i = options.firstIndex(of:"--apply") {
      guard ["restore","retention"].contains(action) else { throw EngineFailure(help) }
      options.remove(at:i)
    }
    do {
      var result:[String:Any]
      switch action {
      case "status","preview","verify":
        guard options.isEmpty else { throw EngineFailure(help) }
        result = try status(url,verify:action == "verify")
      case "update":
        let budget:Int
        if options.isEmpty { budget = 1000 }
        else if options.count == 2, options[0] == "--budget-ms", let n = Int(options[1]), (1...600000).contains(n) {
          budget = n
        } else { throw EngineFailure(help) }
        let update = try UsageIndex.update(now:now,budgetMS:budget,url:url)
        guard !update.busy else { throw IndexDatabase.Failure.busy }
        result = update.json
      case "watch":
        result = try watch(options,now:now,url:url)
      case "backup":
        guard options.isEmpty else { throw EngineFailure(help) }
        let db = try IndexDatabase(url:url)
        result = ["backup":try IndexBackup.capture(db,kind:"manual")]
      case "restore":
        guard options.count == 2, options[0] == "--backup" else { throw EngineFailure(help) }
        result = try IndexBackup.restore(url,name:options[1],apply:apply)
      case "retention":
        var revision:String?
        if let first = options.firstIndex(of:"--backup-first") {
          options.remove(at:first)
          guard apply, let flag = options.firstIndex(of:"--revision"),
                options.indices.contains(flag+1), (1...128).contains(options[flag+1].utf8.count),
                !options[flag+1].hasPrefix("-") else { throw EngineFailure(help) }
          revision = options[flag+1]
          options.removeSubrange(flag...flag+1)
        }
        guard options.count == 2, options[0] == "--days" else { throw EngineFailure(help) }
        let days:Int?
        if options[1] == "all" { days = nil }
        else if let n = Int(options[1]), (1...36500).contains(n) { days = n }
        else { throw EngineFailure(help) }
        if apply {
          result = try IndexLease.withWriter(url) {
            if let revision {
              let preview = try Archive(url:url,resolveSessions:false)
              guard preview.version == IndexSchema.version else {
                throw EngineFailure("Update the index before changing retention.",2)
              }
              let db = try Archive(write:true,url:url,resolveSessions:false)
              return try applyRetention(days,revision:revision,to:db,now:now)
            }
            return try Archive(write:true,url:url,resolveSessions:false).retention(days,at:now,apply:true)
          }
        } else {
          result = try Archive(url:url,resolveSessions:false).retention(days,at:now,apply:false)
        }
      default:
        throw EngineFailure(help)
      }
      result["action"] = action
      result["schema"] = 1
      return result
    } catch let error as EngineFailure { throw error }
    catch IndexDatabase.Failure.busy { throw EngineFailure("Index busy. Use cached queries or quit the active collector.",2) }
    catch IndexDatabase.Failure.incompatible { throw EngineFailure("Incompatible history schema. Check the installed version.",2) }
    catch IndexDatabase.Failure.backup { throw EngineFailure("Could not copy the history archive. Check free space and permissions.",2) }
    catch { throw EngineFailure("History unavailable. Check the data folder or use index update to create a new archive.",2) }
  }

  /// The native dashboard calls this on the collector's serial queue, where
  /// it already has exclusive ownership. Other hosts acquire the lease above.
  static func applyRetention(_ days:Int?, revision:String, to db:Archive, now:Int) throws -> [String:Any] {
    try db.retention(days,at:now,apply:true,revision:revision)
  }

  private static func watch(_ options:[String], now:Int, url:URL) throws -> [String:Any] {
    guard options.count == 4, Set([options[0],options[2]]) == Set(["--count","--interval"]),
          let count = Int(options[options[0] == "--count" ? 1 : 3]), (1...3600).contains(count),
          let interval = Int(options[options[0] == "--interval" ? 1 : 3]), (1...3600).contains(interval),
          count * interval <= 3600 else { throw EngineFailure(help) }
    let start = ProcessInfo.processInfo.systemUptime
    var total = IndexResult(now:now)
    try IndexDatabase.ensureDirectory(url.deletingLastPathComponent())
    try IndexLease.withWriter(url) {
      let db = try Archive(write:true,url:url,resolveSessions:false)
      let cache = UsageIndex.Cache()
      for sample in 0..<count {
        if sample > 0 { Thread.sleep(forTimeInterval:TimeInterval(interval)) }
        let at = now + Int(ProcessInfo.processInfo.systemUptime - start)
        let update = try UsageIndex.update(db,now:at,cache:cache)
        total.now = at
        total.files += update.files
        total.events += update.events
        total.bytes += update.bytes
        total.unreadable += update.unreadable
        total.offline += update.offline
        total.unfinished += update.unfinished
        total.oversized += update.oversized
        total.exhausted = total.exhausted || update.exhausted
        total.generation = update.generation
      }
    }
    var summary = total.json
    summary["samples"] = count
    summary["interval"] = interval
    summary["durationMS"] = Int(((ProcessInfo.processInfo.systemUptime-start)*1000).rounded())
    return summary
  }

  private static func status(_ url:URL, verify:Bool) throws -> [String:Any] {
    let exists = fm.fileExists(atPath:url.path)
    var result:[String:Any] = ["exists":exists,"backups":IndexBackup.list(url),
      "targetVersion":IndexSchema.version, "currentVersion":NSNull(), "migrationRequired":false,
      "backupBeforeMigration":false]
    guard exists else {
      if verify { throw EngineFailure("No history archive to verify.",2) }
      return result
    }
    let reader = try Archive(url:url,resolveSessions:false)
    try reader.withSnapshot {
      let migration = reader.version < IndexSchema.version
      result["currentVersion"] = reader.version
      result["migrationRequired"] = migration
      result["backupBeforeMigration"] = migration
      result["coverage"] = try reader.coverage()
      result["generation"] = try reader.generation()
      if verify {
        try IndexSchema.verify(reader)
        result["integrity"] = "ok"
      }
    }
    return result
  }
}
