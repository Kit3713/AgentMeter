import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

/// Pages are complete UTC minutes, never deltas computed from the most
/// recent daily counters. Only the target's own archive can be exported.
enum FleetSync {
  struct Page: Codable {
    let from: Int, until: Int
    let points: [[Int]]
    let usage: [FleetTimeline.Usage]
    let partial: Bool

    func matches(_ request: FleetRequest) -> Bool {
      guard request.kind == .sync, let start = request.since, let end = request.until,
            from == start, from < until, until <= end, until % 60 == 0,
            points.count <= 1440, usage.count <= 12_000, request.usage || usage.isEmpty else { return false }
      var previous = -1
      for p in points {
        guard p.count == 5, p[0] >= from, p[0] < until, p[0]/60 > previous,
              (-1...1010).contains(p[1]), (-1...1010).contains(p[4]),
              (-1...1_000_000_000_000_000).contains(p[2]),
              (-1...1_000_000_000_000_000).contains(p[3]) else { return false }
        previous = p[0]/60
      }
      var seen = Set<String>(), breakdown = [String:Bool]()
      for row in usage {
        let key = "\(row.minute):\(row.provider)"
        let named = row.account != nil
        guard row.valid, row.minute >= from, row.minute < until, row.partial == partial,
              breakdown[key].map({ $0 == named }) != false,
              seen.insert(key + ":" + (row.account ?? "")).inserted else { return false }
        breakdown[key] = named
      }
      return true
    }
  }

  static func export(_ request: FleetRequest, now: Int) throws -> Page {
    guard request.valid, let start = request.since, let requestedEnd = request.until else { throw FleetOperator.denied }
    // Bound even a dense, many-account export before allocating aggregates.
    let distinct = min(40, sources.filter { $0.kind == 0 || $0.kind == 1 }.count + 4)
    let span = request.usage ? min(1440, 12_000 / max(1,distinct)) : 1440
    let end = min(requestedEnd, now/60*60, start + span*60)
    guard end > start else { throw FleetOperator.changed }
    let db = try Archive(resolveSessions:false)
    return try db.withSnapshot {
      let coverage = try db.coverage()
      // lastIndexed is the most recent change. A quiet but complete
      // archive does not update it on every poll.
      let partial = request.usage && (coverage["partial"] as? Bool) != false
      var points = [Int:[Int]]()
      for load in try db.loads(start,end) where load.t >= start && load.t < end && load.seconds > 0 {
        func tenths(_ value: Double?) -> Int { value.flatMap { Int(exactly:($0 * 10).rounded()) } ?? -1 }
        points[load.t / 60] = [load.t, tenths(load.machineShare), load.memory ?? -1,
                              perSecond(load.written,load.seconds) ?? -1, tenths(load.share(load.runtimeCPU))]
      }
      var rows = [String:FleetTimeline.Usage]()
      if request.usage {
        let providers = ["Codex", "Claude", "Antigravity", "Antigravity", "Grok", "Other", "Local AI"]
        var invalid = false
        try db.visit(start,end) { _, fact in
          guard !invalid, sources.indices.contains(fact.source) else { return }
          let source = sources[fact.source]
          guard providers.indices.contains(source.kind) else { invalid = true; return }
          let provider = providers[source.kind]
          let account = source.kind <= 1 ? source.fleetID ?? source.key : nil
          let minute = fact.time / 60 * 60
          let key = "\(minute):\(provider):\(account ?? "")"
          let c = fact.counts
          guard [c.fresh,c.cached,c.output].allSatisfy({ (0...100_000_000_000).contains($0) }) else {
            invalid = true; return
          }
          var row = rows[key] ?? FleetTimeline.Usage(minute:minute, provider:provider, account:account,
                                fresh:0, cached:0, output:0, records:0, partial:partial)
          row.fresh += c.fresh; row.cached += c.cached; row.output += c.output; row.records += 1
          guard row.valid else { invalid = true; return }
          rows[key] = row
        }
        guard !invalid else { throw FleetOperator.unavailable }
      }
      let result = Page(from:start, until:end, points:points.keys.sorted().compactMap { points[$0] },
                        usage:rows.keys.sorted().compactMap { rows[$0] }, partial:partial)
      guard result.matches(request), try JSONEncoder().encode(result).count <= 3_900_000 else {
        throw FleetOperator.unavailable
      }
      return result
    }
  }

  static func cursor(key: String, usage: Bool, file: URL = FleetTimeline.file) throws -> Int? {
    guard let db = try FleetTimeline.database(file,write:false),
          try db.scalar("SELECT count(*) FROM sqlite_master WHERE type='table' AND name='synced'") == 1 else { return nil }
    let query = try db.prepare("SELECT through FROM synced WHERE key=?1 AND usage=?2")
    defer { sqlite3_finalize(query) }
    try db.check(db.bind(query,1,key))
    try db.check(db.bind(query,2,usage ? 1 : 0))
    var through: Int?
    try db.rows(query) { row in through = db.int(row,0) }
    return through
  }

  private static func retryAfter(_ key: String, usage: Bool) throws -> Int? {
    guard let db = try FleetTimeline.database(FleetTimeline.file,write:false),
          try db.scalar("SELECT count(*) FROM sqlite_master WHERE name='retry_sync' AND type='table'") == 1 else { return nil }
    let query = try db.prepare("SELECT retry FROM retry_sync WHERE key=?1 AND usage=?2")
    defer { sqlite3_finalize(query) }
    try db.check(db.bind(query,1,key))
    try db.check(db.bind(query,2,usage ? 1:0))
    var retry:Int?
    try db.rows(query) { row in retry = db.int(row,0) }
    return retry
  }

  @discardableResult
  static func ingest(_ page: Page, request: FleetRequest, report: MachineReport, now: Int,
                     file: URL = FleetTimeline.file) throws -> Bool {
    guard request.valid, page.matches(request), report.machineID == request.target, report.valid,
          report.fresh(now), let db = try FleetTimeline.database(file,write:true) else {
      throw FleetOperator.changed
    }
    let key = request.target
    try db.withTransaction {
      try db.run("""
        CREATE TABLE IF NOT EXISTS synced (
          key TEXT NOT NULL, usage INTEGER NOT NULL, through INTEGER NOT NULL,
          PRIMARY KEY(key,usage)
        ) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS retry_sync (
          key TEXT NOT NULL, usage INTEGER NOT NULL, retry INTEGER NOT NULL,
          PRIMARY KEY(key,usage)
        ) WITHOUT ROWID;
        """)
      let entry = try db.prepare("INSERT OR IGNORE INTO hosts VALUES(?,?,?,?,?,?,?)")
      defer { sqlite3_finalize(entry) }
      try db.check(db.bind(entry,1,key))
      try db.check(db.bind(entry,2,report.id))
      try db.check(db.bind(entry,3,report.platform))
      try db.check(db.bind(entry,4,report.agentMeterVersion ?? ""))
      try db.check(db.bind(entry,5,report.timestamp))
      try db.check(db.bind(entry,6,report.partial ? 1 : 0))
      try db.check(db.bind(entry,7,"ssh"))
      try db.step(entry)
      try FleetTimeline.savePoints(db,key:key,points:page.points,now:now)
      if request.usage {
        // Complete pages replace the same span atomically, so a late record
        // or newly linked account cannot be counted under two identities.
        let predicate = page.partial ? " AND partial=1" : ""
        let erase = try db.prepare("DELETE FROM usage WHERE key=?1 AND minute>=?2 AND minute<?3" + predicate)
        defer { sqlite3_finalize(erase) }
        try db.check(db.bind(erase,1,key))
        try db.check(db.bind(erase,2,page.from))
        try db.check(db.bind(erase,3,page.until))
        try db.step(erase)
        // A partial replay can recover new minutes but cannot mix a new
        // account breakdown into an existing complete provider-minute.
        let insert = try db.prepare("""
          INSERT INTO usage SELECT ?1,?2,?3,?4,?5,?6,?7,?8,?9
          WHERE ?9=0 OR NOT EXISTS (
            SELECT 1 FROM usage WHERE key=?1 AND minute=?2 AND provider=?3 AND partial=0
          )
          """)
        defer { sqlite3_finalize(insert) }
        try db.check(db.bind(insert,1,key))
        for row in page.usage {
          try db.check(db.bind(insert,2,row.minute))
          try db.check(db.bind(insert,3,row.provider))
          try db.check(db.bind(insert,4,row.account ?? ""))
          for (i,n) in [row.fresh,row.cached,row.output,row.records,row.partial ? 1:0].enumerated() {
            try db.check(db.bind(insert,Int32(5+i),n))
          }
          try db.step(insert)
        }
      }
      let retry = try db.prepare("INSERT OR REPLACE INTO retry_sync VALUES(?,?,?)")
      defer { sqlite3_finalize(retry) }
      try db.check(db.bind(retry,1,key))
      try db.check(db.bind(retry,2,request.usage ? 1:0))
      try db.check(db.bind(retry,3,page.partial ? now + 900 : 0))
      try db.step(retry)
      if !page.partial {
        let cursor = try db.prepare("""
          INSERT INTO synced VALUES(?,?,?) ON CONFLICT(key,usage)
          DO UPDATE SET through=max(synced.through,excluded.through)
          WHERE synced.through >= ?4
          """)
        defer { sqlite3_finalize(cursor) }
        try db.check(db.bind(cursor,1,key))
        try db.check(db.bind(cursor,2,request.usage ? 1 : 0))
        try db.check(db.bind(cursor,3,page.until))
        try db.check(db.bind(cursor,4,page.from))
        try db.step(cursor)
      }
      try db.run("DELETE FROM retry_sync WHERE retry <= \(now)")
      try FleetTimeline.expire(db,now:now)
      try db.run("DELETE FROM synced WHERE through < \(now - FleetTimeline.retention)")
    }
    return true
  }

  static func run(_ options: FleetControlCommand.Options, now: Int, automatic: Bool = false,
                  transport: FleetExchange.Transport = FleetExchange.send) throws -> [String:Any] {
    try options.check(1, ["--since","--until","--sync"])
    guard let mode = FleetDevice.Sync(rawValue: options.values["--sync"] ?? "history"), mode != .off else {
      throw EngineFailure(FleetControlCommand.help)
    }
    let usage = mode == .usage
    let target = try FleetExchange.Destination(options.positional[0],now:now,mutation:false)
    guard let device = target.device, let report = target.report else { throw FleetOperator.unavailable }
    let end = now / 60 * 60
    let prior = try cursor(key:device.machineID,usage:usage)
    if automatic {
      let retry = try retryAfter(device.machineID,usage:usage)
      if (prior ?? 0) > end - 900 || (retry ?? 0) > now { return ["current":true] }
    }
    let earliest = end - FleetTimeline.retention
    var start = max(earliest, (prior ?? (end - 86_400)) - (prior == nil ? 0 : 300))
    if let raw = options.values["--since"] {
      guard let t = FleetControlCommand.moment(raw,now:now), t >= 0, t <= end else { throw EngineFailure(FleetControlCommand.help) }
      start = max(earliest,(t + 59) / 60 * 60)
    }
    var until = end
    if let raw = options.values["--until"] {
      guard let t = FleetControlCommand.moment(raw,now:now), t >= 0, t <= now + 1 else { throw EngineFailure(FleetControlCommand.help) }
      until = min(end, t / 60 * 60)
    }
    guard until > start else { throw EngineFailure("Select at least one complete minute.") }
    let request = FleetRequest(kind:.sync, id:FleetID.make(), actor:target.actor, target:target.target,
                               at:now, since:start, until:min(until,start + 86_400), usage:usage)
    let journal = try FleetJournal()
    let began = ProcessInfo.processInfo.systemUptime
    do {
      let response = try transport(device.channel,request)
      let finish = now + Int(ProcessInfo.processInfo.systemUptime - began)
      guard response.matches(request,now:finish), let page = response.page else { throw FleetOperator.changed }
      try IndexLease.withLock(FleetPolicy.file) {
        try target.checkBinding(now:finish, mutation:false)
        try ingest(page,request:request,report:report,now:finish)
      }
      try journal.audit("sync","received",actor:target.actor,target:device.machineID,request:request.id,now:finish)
      return ["host":target.alias, "from":page.from, "until":page.until, "points":page.points.count,
              "usageRows":page.usage.count, "partial":page.partial, "hasMore":page.until < until,
              "request":request.id]
    } catch {
      try? journal.audit("sync","unavailable",actor:target.actor,target:device.machineID,request:request.id,now:now)
      throw error
    }
  }
}
