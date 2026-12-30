import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

/// An explicitly requested snapshot is reusable only by the same controller
/// and enrollment, with identical arguments. No catch-up loop or background
/// SSH polling runs here. All stored reports have passed both projections.
final class FleetToolCache:IndexDatabase {
  typealias Binding = FleetTools.Binding
  static var file:URL { support.appendingPathComponent("fleet-tools.sqlite") }
  static let maximumAge = 86_400
  struct Access { let state:String; let expiry:Int? }

  private init(write:Bool) throws {
    try super.init(url:Self.file,write:write,create:write)
    let schema = try scalar("PRAGMA user_version")
    if schema == 0 && write {
      try withTransaction {
        try run("""
          CREATE TABLE IF NOT EXISTS snapshots (
            target TEXT NOT NULL, actor TEXT NOT NULL, binding TEXT NOT NULL, scope TEXT NOT NULL,
            selector TEXT NOT NULL, checked INTEGER NOT NULL, expiry INTEGER NOT NULL, grantID TEXT NOT NULL,
            response TEXT NOT NULL, PRIMARY KEY(target,selector)
          ) WITHOUT ROWID;
          PRAGMA user_version=1;
          """)
      }
    } else if schema != 1 { throw Failure.incompatible }
  }

  private static func selector(_ query:FleetToolQuery) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return String(decoding:try encoder.encode(query),as:UTF8.self)
  }

  static func access(_ binding:Binding,now:Int) throws -> [FleetCapability:Access] {
    guard fm.fileExists(atPath:file.path) else { return [:] }
    let database = try FleetToolCache(write:false)
    let stmt = try database.prepare("""
      SELECT scope,expiry,checked,selector FROM snapshots
      WHERE target=? AND actor=? AND binding=? ORDER BY checked DESC
      """)
    defer { sqlite3_finalize(stmt) }
    try database.identity(stmt,binding)
    var states = [FleetCapability:Access]()
    try database.rows(stmt) { row in
      guard let scope = FleetCapability(rawValue:database.string(row,0)), states[scope] == nil,
            database.int(row,2) <= now+10 else { return }
      let end = database.int(row,1)
      let denied = database.string(row,3).hasPrefix("denied-")
      let state = denied ? "denied" : end <= now ? "expired" : "authorized"
      states[scope] = Access(state:state,expiry:denied ? nil : end)
    }
    // Timers without conditions never attest to Insights. When the
    // combined report is the only current receipt, make both expirations
    // available to the desktop's ordinary local authorization check.
    if states[.timers]?.state == "authorized", states[.insights]?.state != "authorized" {
      let detail = try database.prepare("""
        SELECT response,checked,expiry,grantID FROM snapshots
        WHERE target=? AND actor=? AND binding=? AND scope='timers'
          AND instr(selector,'"--details"') AND expiry>? AND checked<=?
        ORDER BY checked DESC LIMIT 1
        """)
      defer { sqlite3_finalize(detail) }
      try database.identity(detail,binding)
      try database.check(database.bind(detail,4,now))
      try database.check(database.bind(detail,5,now+10))
      try database.rows(detail) { row in
        guard sqlite3_column_bytes(row,0) <= 524_288,
              let page = try? JSONDecoder().decode(FleetInspection.self,from:Data(database.string(row,0).utf8)),
              page.query.timerDetails, page.valid(at:now), page.unavailable == nil,
              page.actor == binding.actor, page.target == binding.target,
              page.sampledAt == database.int(row,1), page.expiresAt == database.int(row,2),
              page.grant == database.string(row,3) else { return }
        states[.insights] = Access(state:"authorized",expiry:page.expiresAt)
      }
    }
    return states
  }

  private func identity(_ statement:OpaquePointer,_ binding:Binding) throws {
    try check(bind(statement,1,binding.target))
    try check(bind(statement,2,binding.actor))
    try check(bind(statement,3,binding.revision))
  }

  static func read(_ binding:Binding,query:FleetToolQuery,now:Int) throws -> FleetInspection {
    guard !query.liveOnly, query.quotaWait == nil, fm.fileExists(atPath:file.path) else { throw FleetTools.cacheMiss }
    let database = try FleetToolCache(write:false)
    let stmt = try database.prepare("""
      SELECT response,checked,expiry,grantID FROM snapshots
      WHERE target=? AND actor=? AND binding=? AND selector=? AND scope=? AND expiry>? AND checked<=?
      """)
    defer { sqlite3_finalize(stmt) }
    try database.identity(stmt,binding)
    try database.check(database.bind(stmt,4,selector(query)))
    try database.check(database.bind(stmt,5,query.permission.rawValue))
    try database.check(database.bind(stmt,6,now))
    try database.check(database.bind(stmt,7,now+10))
    var response:FleetInspection?
    try database.rows(stmt) { row in
      guard sqlite3_column_bytes(row,0) <= 524_288,
            let value = try? JSONDecoder().decode(FleetInspection.self,from:Data(database.string(row,0).utf8)),
            value.query == query, value.sampledAt == database.int(row,1), value.expiresAt == database.int(row,2),
            value.grant == database.string(row,3), value.valid(at:now), value.unavailable == nil,
            value.actor == binding.actor, value.target == binding.target,
            binding.report.map({ $0.platform == value.platform }) ?? true else {
        throw EngineFailure("Cached Fleet report does not match the current installation or request.",2)
      }
      response = value
    }
    guard let response else { throw FleetTools.cacheMiss }
    return response
  }

  /// An explanation and a routine quota refresh have different selectors.
  /// Consult only current receipts from the same grant, without polling a
  /// machine, changing any archived response or retaining wait operations.
  static func quotaUpdates(_ binding:Binding,after page:FleetInspection,now:Int) throws -> [FleetQuotaFreshness.Window] {
    guard page.query.permission == .insights, now < page.sampledAt+151,
          fm.fileExists(atPath:file.path) else { return [] }
    let database = try FleetToolCache(write:false)
    let stmt = try database.prepare("""
      SELECT response,checked,expiry,selector FROM snapshots
      WHERE target=? AND actor=? AND binding=? AND scope='insights' AND grantID=?
        AND checked>=? AND checked<=? AND expiry>? AND selector<>?
        AND (instr(selector,'"name":"quotas"') OR instr(selector,'"name":"accounts"')
             OR instr(selector,'"name":"resets"'))
      ORDER BY checked DESC LIMIT 128
      """)
    defer { sqlite3_finalize(stmt) }
    try database.identity(stmt,binding)
    try database.check(database.bind(stmt,4,page.grant))
    try database.check(database.bind(stmt,5,page.sampledAt))
    try database.check(database.bind(stmt,6,now+10))
    try database.check(database.bind(stmt,7,now))
    try database.check(database.bind(stmt,8,selector(page.query)))
    var result = [FleetQuotaFreshness.Window]()
    var bytes = 1_048_576
    try database.rows(stmt) { row in
      let count = Int(sqlite3_column_bytes(row,0))
      guard count <= min(bytes,524_288) else { throw FleetTools.corrupt }
      bytes -= count
      let value = try JSONDecoder().decode(FleetInspection.self,from:Data(database.string(row,0).utf8))
      guard value.valid(at:now), value.unavailable == nil, value.grant == page.grant,
            value.target == page.target, value.actor == page.actor, value.platform == page.platform,
            value.sampledAt == database.int(row,1), value.expiresAt == database.int(row,2),
            try selector(value.query) == database.string(row,3),
            [.quotas,.accounts,.resets].contains(value.query.name), value.query.quotaWait == nil,
            let raw = try JSONSerialization.jsonObject(with:value.data) as? ObjectMap else {
        throw FleetTools.corrupt
      }
      let checked = try FleetToolReports.checked(value.query,raw,at:value.sampledAt,quotaPace:value.quotaPace == true)
      result += FleetQuotaFreshness.windows(checked)
    }
    return result
  }

  static func save(_ binding:Binding,page:FleetInspection,now:Int) throws {
    // Transient readings and unavailable responses are never retained.
    // A verified change in grant still expires all former snapshots.
    if page.query.liveOnly || page.query.quotaWait == true || page.unavailable != nil {
      guard page.valid(at:now), page.target == binding.target, page.actor == binding.actor else { throw FleetTools.corrupt }
      guard fm.fileExists(atPath:file.path) else { return }
      try FleetToolCache(write:true).forget(target:binding.target,unless:page.grant)
      return
    }
    let key = try selector(page.query)
    let encoded = try JSONEncoder().encode(page)
    guard page.valid(at:now), page.target == binding.target, page.actor == binding.actor,
          encoded.count <= 524_288 else { throw FleetTools.corrupt }
    let database = try FleetToolCache(write:true)
    try database.withTransaction {
      // A grant replacement expires data from all former tool scopes.
      try database.forget(target:binding.target,unless:page.grant)
      try database.insert(binding,selector:key,scope:page.query.permission,at:page.sampledAt,
                          expiry:page.expiresAt,grant:page.grant,response:String(decoding:encoded,as:UTF8.self))
      try database.trim(now:now)
    }
  }

  static func withdraw(_ binding:Binding,permission:FleetCapability?,now:Int) throws {
    guard permission != nil || fm.fileExists(atPath:file.path) else { return }
    let database = try FleetToolCache(write:true)
    try database.withTransaction {
      // A verified denial could be a full withdrawal. Drop all earlier reads
      // from this binding without affecting a subsequent reenrollment.
      try database.forget(target:binding.target,binding:binding.revision)
      // A combined refusal does not identify which grant was missing.
      if let permission {
        try database.insert(binding,selector:"denied-"+permission.rawValue,scope:permission,
                            at:now,expiry:now,grant:"",response:"")
      }
      try database.trim(now:now)
    }
  }

  static func discard(target:String) throws {
    guard fm.fileExists(atPath:file.path) else { return }
    try FleetToolCache(write:true).forget(target:target)
  }

  private func forget(target:String,binding:String? = nil,unless grant:String? = nil) throws {
    let filter = binding != nil ? " AND binding=?" : grant != nil ? " AND grantID<>?" : ""
    let stmt = try prepare("DELETE FROM snapshots WHERE target=?" + filter)
    defer { sqlite3_finalize(stmt) }
    try check(bind(stmt,1,target))
    if let value = binding ?? grant { try check(bind(stmt,2,value)) }
    try step(stmt)
  }

  private func insert(_ binding:Binding,selector:String,scope:FleetCapability,at:Int,
                      expiry:Int,grant:String,response:String) throws {
    let stmt = try prepare("INSERT OR REPLACE INTO snapshots VALUES (?,?,?,?,?,?,?,?,?)")
    defer { sqlite3_finalize(stmt) }
    try identity(stmt,binding)
    try check(bind(stmt,4,scope.rawValue))
    try check(bind(stmt,5,selector))
    try check(bind(stmt,6,at))
    try check(bind(stmt,7,expiry))
    try check(bind(stmt,8,grant))
    try check(bind(stmt,9,response))
    try step(stmt)
  }

  private func trim(now:Int) throws {
    // A bounded global cache, including rejected requests. Expired responses
    // are filtered at read time even if no further refresh is performed.
    try run("""
      DELETE FROM snapshots WHERE checked < \(now-Self.maximumAge);
      DELETE FROM snapshots WHERE (target,selector) IN (
        SELECT target,selector FROM snapshots ORDER BY checked DESC,target,selector LIMIT -1 OFFSET 128
      );
      """)
  }
}
