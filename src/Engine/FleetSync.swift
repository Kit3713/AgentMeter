import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

/// Pages are complete UTC minutes, never deltas computed from the most
/// recent daily counters. Only the target's own archive can be exported.
enum FleetSync {
  /// Pair one accepted impact only. A running collector, a duplicate minute
  /// or a failed writer lease must not trigger another local evidence scan.
  static func observe(impact:Impact, now:Int, indexedPartial:Bool? = nil,
                      meter:() -> Meter?) -> ObjectMap {
    var accepted:Meter?
    let outcome = record(impact.load,now:now,indexedPartial:indexedPartial,prepare:{ _ in
      accepted = meter()
      return StorageWatch.shared.reading(impact,meter:accepted,now:now)
    },published:{ partial in
      try HeadlessSample(impact,meter:accepted,partial:partial).save(now:now)
    })
    if outcome["recorded"] as? Bool == true {
      // The ownership-only watcher meter has no usage totals. Read those
      // from the paired archive after its writer has released the lease.
      _ = TimerEvidence.withReadings(meter:nil,impact:impact,source:"archive") {
        TimerStore.observe(now:now,deliver:false)
      }
    }
    return outcome
  }

  // The opt-in headless watcher writes the same local samples as the
  // dashboard. It never publishes a dashboard snapshot or claims a work
  // queue, and yields to a running collector or an existing minute.
  static func observe(_ load: Load?, now: Int, indexedPartial: Bool? = nil) -> [String:Any] {
    record(load,now:now,indexedPartial:indexedPartial,prepare:{ $0 })
  }

  private static func record(_ load:Load?, now:Int, indexedPartial:Bool?,
                             prepare:(Load) -> Load, published:((Bool) throws -> Void)? = nil) -> ObjectMap {
    func skipped(_ reason: String) -> [String:Any] {
      ["state":reason, "recorded":false, "partial":true]
    }
    guard let load, (now-90...now+5).contains(load.t),
          (0.1...95).contains(load.seconds), (1...65_536).contains(load.cores) else {
      return skipped("unavailable")
    }
    do {
      try ensureSupport()
      let result:ObjectMap = try IndexLease.withWriter(Archive.file) {
        if let current = ExecutionSnapshot.read(Impact.self,Impact.file),
           ExecutionSnapshot.state(current.load.t,now:now) == "fresh" {
          return skipped("collector")
        }
        let db = try Archive(write:true,resolveSessions:false)
        let minute = load.t - load.t % 60
        if try !db.loads(minute,minute+60).isEmpty { return skipped("already-sampled") }
        let sample = prepare(load)
        let evidence = QuotaPatternHistory.evidence(receipts:QuotaBridge.localReceipts(at:now),now:now)
        let partial: Bool
        if let indexedPartial {
          // A Qt hub already ingested usage while making the same report.
          try db.save([],changes:[:],samples:[sample],quotaEvidence:evidence,
                      pairedIndexAt:indexedPartial ? nil : load.t)
          partial = indexedPartial
        } else {
          let update = try UsageIndex.update(db, now:now, budgetMS:400, samples:[sample],quotaEvidence:evidence)
          partial = update.partial
        }
        guard try db.loads(minute,minute+60).contains(where: { $0.t == load.t }) else {
          return skipped("unavailable")
        }
        var outcome:ObjectMap = ["state":"recorded", "recorded":true, "timestamp":load.t, "partial":partial]
        if let published {
          do { try published(partial); outcome["liveSample"] = true }
          catch { outcome["liveSample"] = false }
        }
        return outcome
      }
      if result["recorded"] as? Bool == true { StorageSchedule.runDue(now,profile:support) }
      return result
    } catch IndexDatabase.Failure.busy { return skipped("busy") }
    catch { return skipped("unavailable") }
  }

  struct Breakdown: Codable {
    let schema: Int
    let grant: String
    var expiresAt: Int
    let rows: [FleetTimeline.Partition]
    let omittedMinutes: [Int]
    static let limit = 4096

    func matches(_ request:FleetRequest, page:Page) -> Bool {
      guard request.wantsDetails, request.usage, schema == 1, FleetID.valid(grant),
            expiresAt > request.at - 10, expiresAt <= request.at + 720*3600 + 30,
            rows.count <= Self.limit, omittedMinutes.count <= 1440 else { return false }
      if page.partial { return rows.isEmpty && omittedMinutes.isEmpty }
      let omitted = Set(omittedMinutes)
      guard omitted.count == omittedMinutes.count, omitted.isSubset(of:Set(page.usage.map(\.minute))) else {
        return false
      }
      var groups = Dictionary(grouping:rows,by: { $0.usage.group })
      for total in page.usage where !omitted.contains(total.minute) {
        guard let parts = groups.removeValue(forKey:total.group),
              FleetTimeline.reconciles(parts,with:total) else { return false }
      }
      return groups.isEmpty
    }
  }

  struct Page: Codable {
    let from: Int, until: Int
    let points: [[Int]]
    let usage: [FleetTimeline.Usage]
    let partial: Bool
    // A target may have pruned the beginning of this interval. A missing
    // source prefix must never erase the controller's earlier observations.
    var availableFrom: Int?
    var details: Breakdown?
    var covered: Int { availableFrom ?? from }

    func matches(_ request: FleetRequest) -> Bool {
      guard request.kind == .sync, let start = request.since, let end = request.until,
            from == start, from < until, until <= end, until % 60 == 0,
            covered >= from, covered <= until, covered % 60 == 0,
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
        guard row.valid, row.minute >= covered, row.minute < until, row.partial == partial,
              breakdown[key].map({ $0 == named }) != false,
              seen.insert(key + ":" + (row.account ?? "")).inserted else { return false }
        breakdown[key] = named
      }
      return details?.matches(request,page:self) ?? true
    }
  }

  static func export(_ request:FleetRequest, now:Int, grant:FleetGrant? = nil) throws -> Page {
    guard request.valid, let start = request.since, let requestedEnd = request.until else { throw FleetOperator.denied }
    if request.wantsDetails, grant?.permits(.details,now:now) != true { throw FleetOperator.denied }
    // Bound even a dense, many-account export before allocating aggregates.
    let distinct = min(40, sources.filter { $0.kind == 0 || $0.kind == 1 }.count + 4)
    let span = request.usage ? min(1440, 12_000 / max(1,distinct)) : 1440
    var end = min(requestedEnd, now/60*60, start + span*60)
    guard end > start else { throw FleetOperator.changed }
    let db = try Archive(resolveSessions:request.wantsDetails)
    return try db.withSnapshot {
      let coverage = try db.coverage()
      // lastIndexed is the most recent change. A quiet but complete
      // archive does not update it on every poll.
      let partial = request.usage && (coverage["partial"] as? Bool) != false
      let retained = min(end,max(start,coverage["retentionCutoff"] as? Int ?? start))
      let covered = min(end,(retained + 59)/60*60)
      var points = [Int:[Int]]()
      for load in try db.loads(start,end) where load.t >= start && load.t < end && load.seconds >= 0.1 {
        func tenths(_ value: Double?) -> Int { MachineReport.cpu(value).flatMap { Int(exactly:($0 * 10).rounded()) } ?? -1 }
        points[load.t / 60] = [load.t, tenths(load.machineShare), load.memory ?? -1,
                              perSecond(load.written,load.seconds) ?? -1, tenths(load.share(load.runtimeCPU))]
      }
      var rows = [String:FleetTimeline.Usage]()
      var breakdown:FleetSync.Breakdown?
      if request.usage {
        let providers = ["Codex", "Claude", "Antigravity", "Antigravity", "Grok", "Other", "Local AI"]
        var privacy = request.wantsDetails && !partial ? try FleetPrivacy(actor:request.actor,target:request.target) : nil
        var partitions = [FleetTimeline.Usage.Group:[FleetTimeline.Dimensions:FleetTimeline.Usage]]()
        var detailCount = 0, omitted = Set<Int>()
        enum Limit: Error { case stop(Int) }
        func add(_ fact:Fact) throws {
          guard sources.indices.contains(fact.source) else { throw FleetOperator.unavailable }
          let source = sources[fact.source]
          guard providers.indices.contains(source.kind) else { throw FleetOperator.unavailable }
          let provider = providers[source.kind]
          let account = source.kind <= 1 ? source.fleetID ?? source.key : nil
          let minute = fact.time / 60 * 60
          let key = "\(minute):\(provider):\(account ?? "")"
          let c = fact.counts
          guard [c.fresh,c.cached,c.output].allSatisfy({ (0...100_000_000_000).contains($0) }) else {
            throw FleetOperator.unavailable
          }
          let empty = FleetTimeline.Usage(minute:minute,provider:provider,account:account,
                                         fresh:0,cached:0,output:0,records:0,partial:partial)
          func sum(_ prior:FleetTimeline.Usage?) throws -> FleetTimeline.Usage {
            var row = prior ?? empty
            row.fresh += c.fresh; row.cached += c.cached; row.output += c.output; row.records += 1
            guard row.valid else { throw FleetOperator.unavailable }
            return row
          }
          rows[key] = try sum(rows[key])
          guard !omitted.contains(minute), let detail = try privacy?.dimensions(fact,source:source) else { return }
          let prior = partitions[empty.group]?[detail]
          if prior == nil {
            guard detailCount < Breakdown.limit else {
              // Never split a minute. If that minute alone is too dense,
              // retain its totals but explicitly omit its entire breakdown.
              guard minute == covered else { throw Limit.stop(minute) }
              omitted.insert(minute)
              partitions.removeAll()
              detailCount = 0
              return
            }
            detailCount += 1
          }
          partitions[empty.group,default:[:]][detail] = try sum(prior)
        }
        do {
          try db.visit(covered,end,helpers:privacy != nil) { _, fact in try add(fact) }
        } catch Limit.stop(let boundary) {
          end = boundary
          rows = rows.filter { $0.value.minute < boundary }
          points = points.filter { $0.key < boundary/60 }
          partitions = partitions.filter { $0.key.minute < boundary }
        }
        if request.wantsDetails, let grant {
          let items = partitions.values.flatMap { group in
            group.map { FleetTimeline.Partition(usage:$0.value,detail:$0.key) }
          }
          breakdown = Breakdown(schema:1,grant:grant.revision,expiresAt:grant.expires,
                                rows:items,omittedMinutes:omitted.sorted())
        }
      }
      let result = Page(from:start, until:end, points:points.keys.sorted().compactMap { points[$0] },
                        usage:rows.keys.sorted().compactMap { rows[$0] }, partial:partial,
                        availableFrom:covered > start ? covered : nil,details:breakdown)
      guard result.matches(request), try JSONEncoder().encode(result).count <= 3_900_000 else {
        throw FleetOperator.unavailable
      }
      return result
    }
  }

  static func cursor(key: String, usage: Bool, details: Bool = false, file: URL = FleetTimeline.file) throws -> Int? {
    guard let db = try FleetTimeline.database(file,write:false),
          try db.scalar("SELECT count(*) FROM sqlite_master WHERE type='table' AND name='synced'") == 1 else { return nil }
    let query = try db.prepare("SELECT through FROM synced WHERE key=?1 AND usage=?2")
    defer { sqlite3_finalize(query) }
    try db.check(db.bind(query,1,key))
    try db.check(db.bind(query,2,details ? 2 : usage ? 1 : 0))
    var through: Int?
    try db.rows(query) { row in through = db.int(row,0) }
    return through
  }

  private static func retryAfter(_ key: String, usage: Bool, details:Bool) throws -> Int? {
    guard let db = try FleetTimeline.database(FleetTimeline.file,write:false),
          try db.scalar("SELECT count(*) FROM sqlite_master WHERE name='retry_sync' AND type='table'") == 1 else { return nil }
    let query = try db.prepare("SELECT retry FROM retry_sync WHERE key=?1 AND usage=?2")
    defer { sqlite3_finalize(query) }
    try db.check(db.bind(query,1,key))
    try db.check(db.bind(query,2,details ? 2 : usage ? 1:0))
    var retry:Int?
    try db.rows(query) { row in retry = db.int(row,0) }
    return retry
  }

  // First-time peers start with a day. Previously synchronized peers that
  // slept past retention need all remaining pages, even if another machine
  // synchronized in the meantime. Zero keeps only that distinction for an
  // enrolled, absent peer. No samples or access receipts are renewed here.
  private static func expireCursors(_ db:IndexDatabase, now:Int, resuming key:String) throws {
    let first = now/60*60 - FleetTimeline.retention
    var expired = [String]()
    try db.rows("SELECT DISTINCT key FROM synced WHERE through < \(first)") { row in
      expired.append(db.string(row,0))
    }
    guard !expired.isEmpty else { return }
    let devices = try FleetPolicy.load()?.devices ?? [:]
    let enrolled = Set(devices.values.filter { !$0.revoked }.map(\.machineID))
    for id in expired {
      let keep = id == key || enrolled.contains(id)
      let start = id == key ? first : 0
      let sql = keep
        ? "UPDATE synced SET through=\(start) WHERE key=?1 AND through < \(first) AND through != \(start)"
        : "DELETE FROM synced WHERE key=?1 AND through < \(first)"
      let statement = try db.prepare(sql)
      defer { sqlite3_finalize(statement) }
      try db.check(db.bind(statement,1,id))
      try db.step(statement)
    }
  }

  @discardableResult
  static func ingest(_ page: Page, request: FleetRequest, report: MachineReport, now: Int, binding:String? = nil,
                     file: URL = FleetTimeline.file) throws -> FleetDetailReceipt? {
    if request.wantsDetails {
      guard let policy = try FleetPolicy.load(), policy.publicID == request.actor,
            let device = policy.devices[report.id.lowercased()], device.machineID == request.target,
            !device.revoked, device.revision == binding, device.synchronization.permitsDetails else {
        throw FleetOperator.denied
      }
    }
    guard request.valid, page.matches(request), report.machineID == request.target, report.valid,
          report.fresh(now) else {
      throw FleetOperator.changed
    }
    let key = request.target
    if request.wantsDetails, let binding {
      // A replacement grant or a legacy reporter cannot reaffirm a prior
      // receipt, even when a competing writer delays the cache transaction.
      try FleetDetailReceipt.invalidate(key:key,binding:binding,keeping:page.details?.grant,file:file)
    }
    guard let db = try FleetTimeline.database(file,write:true) else { throw FleetOperator.changed }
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
      let entry = try db.prepare(FleetTimeline.hostStatement)
      defer { sqlite3_finalize(entry) }
      try FleetTimeline.saveHost(db,entry,report:report,route:"ssh")
      try expireCursors(db,now:now,resuming:key)
      try FleetTimeline.savePoints(db,key:key,points:page.points,now:now)
      if request.usage {
        try FleetDetailReceipt.save(db,request:request,page:page,binding:binding,now:now)
        // Complete pages replace the same span atomically, so a late record
        // or newly linked account cannot be counted under two identities.
        let predicate = page.partial ? " AND partial=1" : ""
        let erase = try db.prepare("DELETE FROM usage WHERE key=?1 AND minute>=?2 AND minute<?3" + predicate)
        defer { sqlite3_finalize(erase) }
        try db.check(db.bind(erase,1,key))
        try db.check(db.bind(erase,2,page.covered))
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
      let unsupported = request.wantsDetails && page.details == nil
      try db.check(db.bind(retry,2,request.wantsDetails ? 2 : request.usage ? 1:0))
      try db.check(db.bind(retry,3,page.partial || unsupported ? now + 900 : 0))
      try db.step(retry)
      if !page.partial {
        let cursor = try db.prepare("""
          INSERT INTO synced VALUES(?,?,?) ON CONFLICT(key,usage)
          DO UPDATE SET through=max(synced.through,excluded.through)
          WHERE synced.through >= ?4
          """)
        defer { sqlite3_finalize(cursor) }
        try db.check(db.bind(cursor,1,key))
        try db.check(db.bind(cursor,3,page.until))
        try db.check(db.bind(cursor,4,page.from))
        for lane in page.details != nil ? [1,2] : [request.usage ? 1:0] {
          try db.check(db.bind(cursor,2,lane))
          try db.step(cursor)
        }
      }
      try db.run("DELETE FROM retry_sync WHERE retry <= \(now)")
      try FleetTimeline.expire(db,now:now)
    }
    return page.details != nil ? try FleetDetailReceipt.confirm(db,key:key) : nil
  }

  static func run(_ options: FleetControlCommand.Options, now: Int, automatic: Bool = false,
                  revision: String? = nil, transport: FleetExchange.Transport = FleetExchange.send) throws -> [String:Any] {
    try options.check(1, ["--since","--until","--sync","--expected-id"])
    guard let mode = FleetDevice.Sync(rawValue: options.values["--sync"] ?? "history"), mode.automatic else {
      throw EngineFailure(FleetControlCommand.help)
    }
    let target = try FleetExchange.Destination(options.positional[0],now:now,mutation:false)
    if let expected = options.values["--expected-id"], expected != target.target { throw FleetOperator.changed }
    guard let device = target.device, let report = target.report else { throw FleetOperator.unavailable }
    guard mode != .details || device.synchronization.permitsDetails else {
      throw EngineFailure("Enroll this machine with manual-details or details before requesting a breakdown.",2)
    }
    // Serialize response acquisition and ingestion per installation. A
    // late reply must not replace a newer page written by another watcher.
    let lock = support.appendingPathComponent("fleet-sync-" + device.machineID)
    do {
      return try IndexLease.withLock(lock) {
        try synchronize(options, target:target, device:device, report:report, now:now,
                        automatic:automatic, mode:mode, revision:revision, transport:transport)
      }
    } catch IndexDatabase.Failure.busy {
      throw EngineFailure("A synchronization is already in progress. Wait for it to finish.",2)
    }
  }

  private static func synchronize(_ options: FleetControlCommand.Options, target: FleetExchange.Destination,
                                  device: FleetDevice, report: MachineReport, now: Int, automatic: Bool,
                                  mode: FleetDevice.Sync, revision: String?,
                                  transport: FleetExchange.Transport) throws -> [String:Any] {
    let usage = mode.includesUsage
    let details = mode == .details
    let end = now / 60 * 60
    var prior = try cursor(key:device.machineID,usage:usage,details:details)
    var continuing = false
    if details, prior != nil {
      if let db = try FleetTimeline.database(FleetTimeline.file,write:false),
         let receipt = try FleetDetailReceipt.load(db,key:device.machineID),
         receipt.actor == target.actor, receipt.binding == device.revision, receipt.expiresAt > now {
        continuing = receipt.continuing
      } else { prior = nil }
    }
    if automatic {
      guard !target.suspended, mode == device.synchronization, revision == device.revision else {
        throw FleetOperator.changed
      }
      let retry = try retryAfter(device.machineID,usage:usage,details:details)
      if (!continuing && (prior ?? 0) > end - 900) || (retry ?? 0) > now { return ["current":true] }
    }
    let earliest = end - FleetTimeline.retention
    var start = max(earliest, (prior ?? (end - 86_400)) - (prior == nil || continuing ? 0 : 300))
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
                               at:now, since:start, until:min(until,start + 86_400), usage:usage,
                               details:details ? true:nil)
    let journal = try FleetJournal()
    let began = ProcessInfo.processInfo.systemUptime
    var refused = false
    do {
      try target.checkBinding(now:now, mutation:false, automatic:automatic)
      let response = try transport(device.channel,request)
      let finish = now + Int(ProcessInfo.processInfo.systemUptime - began)
      if response.refusedDetails(request,now:finish) {
        refused = true
        try FleetDetailReceipt.discard(key:device.machineID,binding:device.revision)
        throw FleetOperator.denied
      }
      guard response.matches(request,now:finish), var page = response.page else { throw FleetOperator.changed }
      // Never grant the controller extra time when the reporter clock is
      // ahead. Conservatively include outbound transit in that difference.
      page.details?.expiresAt -= max(0,response.at - request.at)
      let receipt = try IndexLease.withLock(FleetPolicy.file) {
        try target.checkBinding(now:finish, mutation:false, automatic:automatic)
        return try ingest(page,request:request,report:report,now:finish,binding:device.revision)
      }
      try journal.audit(details ? "details":"sync","received",actor:target.actor,target:device.machineID,request:request.id,now:finish)
      let minutes = (page.until - page.from)/60
      let gaps = minutes - page.points.count
      var result:[String:Any] = ["host":target.alias, "from":page.from, "until":page.until, "points":page.points.count,
              "minutes":minutes, "missingMinutes":gaps, "usagePartial":page.partial,
              "usageRows":page.usage.count, "partial":page.partial || page.covered > page.from || gaps > 0,
              "availableFrom":page.covered, "hasMore":page.until < until,
              "request":request.id]
      if details {
        result["detailRows"] = page.details?.rows.count ?? 0
        result["detailsUntil"] = receipt?.expiresAt
        result["omittedDetailMinutes"] = page.details?.omittedMinutes.count ?? 0
        let state = page.details == nil ? "unsupported" :
          page.partial || page.details?.omittedMinutes.isEmpty == false ? "partial" : "complete"
        result["detailCoverage"] = state
        if state != "complete" { result["partial"] = true }
      }
      return result
    } catch {
      try? journal.audit(details ? "details":"sync",refused ? "rejected":"unavailable",actor:target.actor,target:device.machineID,request:request.id,now:now)
      throw error
    }
  }
}
