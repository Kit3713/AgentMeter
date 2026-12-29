import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

extension FleetTimeline {
  struct Dimensions: Codable, Hashable {
    let modelID: String?
    let sessionID: String?
    let helperID: String?
    var helperAmbiguous = false

    var valid: Bool {
      [modelID,sessionID,helperID].compactMap { $0 }.allSatisfy(FleetID.valid) &&
        (helperID == nil || (sessionID != nil && !helperAmbiguous))
    }
  }

  /// An aggregate without a partition is a single fallback row. Nil detail
  /// means unavailable. A nil helper in supplied detail means no known helper.
  struct DetailRow: Equatable {
    let usage: Usage
    let detail: Dimensions?
    var expiresAt: Int? = nil
  }

  struct Partition: Codable, Equatable {
    var usage: Usage
    let detail: Dimensions
    var valid: Bool { usage.valid && !usage.partial && detail.valid }
  }

  // The same equality check protects transport, local storage and analytics.
  // No arithmetic can exceed Int.max given the per-row and collection limits.
  static func reconciles(_ parts:[Partition], with total:Usage) -> Bool {
    guard total.valid, !total.partial, !parts.isEmpty, parts.count <= maxPoints else { return false }
    var seen = Set<Dimensions>()
    var fresh = 0, cached = 0, output = 0, records = 0
    for part in parts {
      let value = part.usage
      guard part.valid, value.group == total.group, seen.insert(part.detail).inserted else { return false }
      fresh += value.fresh
      cached += value.cached
      output += value.output
      records += value.records
    }
    return fresh == total.fresh && cached == total.cached && output == total.output && records == total.records
  }

  /// Preserve historical access during an outage, not beyond the last attested
  /// grant or the current local enrollment. Never refresh an SSH peer on read.
  static func detailedUsage(key:String, since:Int, until:Int, file:URL = file,
                            now:Int = epoch()) throws -> [DetailRow] {
    let lower = max(since,now-retention)
    guard FleetID.valid(key), lower < until, let db = try database(file,write:false) else { return [] }
    let started = ProcessInfo.processInfo.systemUptime
    func authorization() throws -> FleetDetailReceipt? {
      guard let policy = try FleetPolicy.load(), let actor = policy.publicID,
            let device = policy.devices.values.first(where: { $0.machineID == key }),
            !device.revoked, device.synchronization.permitsDetails,
            let receipt = try FleetDetailReceipt.load(db,key:key),
            receipt.actor == actor, receipt.binding == device.revision,
            receipt.issued <= now + 10,
            receipt.expiresAt > now + Int(ProcessInfo.processInfo.systemUptime - started) else { return nil }
      return receipt
    }

    var authority: FleetDetailReceipt?
    let rows = try db.withSnapshot { () -> [DetailRow] in
      let totals = try usage(db,key:key,lower:lower,until:until)
      guard !totals.isEmpty, let grant = try authorization() else {
        return totals.map { DetailRow(usage:$0,detail:nil) }
      }
      authority = grant
      let query = try db.prepare("""
        SELECT minute,provider,account,model,session,helper,ambiguous,fresh,cached,output,records
        FROM usage_details WHERE key=?1 AND minute>=?2 AND minute+60<=?3
        ORDER BY minute,provider,account,model,session,helper,ambiguous LIMIT \(maxPoints+1)
        """)
      defer { sqlite3_finalize(query) }
      try db.check(db.bind(query,1,key))
      try db.check(db.bind(query,2,lower))
      try db.check(db.bind(query,3,until))
      var groups = [Usage.Group:[Partition]]()
      var count = 0
      try db.rows(query) { st in
        guard count < maxPoints else { throw EngineFailure("Narrow the Fleet detail interval.",2) }
        func text(_ column:Int32) -> String? {
          let value = db.string(st,column)
          return value.isEmpty ? nil : value
        }
        let item = Usage(minute:db.int(st,0),provider:db.string(st,1),account:text(2),
                         fresh:db.int(st,7),cached:db.int(st,8),output:db.int(st,9),
                         records:db.int(st,10),partial:false)
        let detail = Dimensions(modelID:text(3),sessionID:text(4),helperID:text(5),helperAmbiguous:db.int(st,6) != 0)
        groups[item.group,default:[]].append(Partition(usage:item,detail:detail))
        count += 1
      }
      var result = [DetailRow]()
      for total in totals {
        if let parts = groups[total.group], reconciles(parts,with:total) {
          result += parts.map { DetailRow(usage:$0.usage,detail:$0.detail,expiresAt:grant.expiresAt) }
        } else {
          result.append(DetailRow(usage:total,detail:nil))
        }
        guard result.count <= maxPoints else { throw EngineFailure("Narrow the Fleet detail interval.",2) }
      }
      return result
    }
    // A controller may revoke access while a long query holds a read snapshot.
    if let authority, try authorization() != authority {
      return try usage(key:key,since:since,until:until,file:file,now:now).map { DetailRow(usage:$0,detail:nil) }
    }
    return rows
  }
}

/// A receipt is valid for one installation, controller, enrollment revision
/// and expiring target grant. A label or network route is never sufficient.
struct FleetDetailReceipt: Equatable {
  let actor: String
  let binding: String
  let grant: String
  let issued: Int
  let expiresAt: Int
  let continuing: Bool

  static func available(_ db:IndexDatabase) throws -> Bool {
    try db.scalar("SELECT count(*) FROM sqlite_master WHERE name='detail_grants' AND type='table'") == 1
  }

  // A controller can revoke this small allow-list entry independently of the
  // cache writer. Readers must have both a matching receipt and its SQLite
  // transaction. A crash between committing rows and authorizing them leaves
  // those rows inaccessible. The first three fields are fixed-width IDs.
  private var confirmation:Data { Data((binding + actor + grant + String(expiresAt)).utf8) }
  private static func confirmationFile(_ file:URL,key:String) -> URL {
    file.appendingPathExtension("grant-" + key)
  }

  static func load(_ db:IndexDatabase,key:String) throws -> Self? {
    guard FleetID.valid(key), let receipt = try stored(db,key:key),
          HubRole.limited(confirmationFile(db.url,key:key),128) == receipt.confirmation else { return nil }
    return receipt
  }

  static func confirm(_ db:IndexDatabase,key:String) throws -> Self {
    guard FleetID.valid(key), let receipt = try stored(db,key:key) else { throw FleetOperator.denied }
    let destination = confirmationFile(db.url,key:key)
    if HubRole.limited(destination,128) != receipt.confirmation {
      try HubRole.write(receipt.confirmation,destination)
    }
    return receipt
  }

  private static func stored(_ db:IndexDatabase,key:String) throws -> Self? {
    guard try available(db) else { return nil }
    let select = try db.prepare("SELECT actor,binding,grantID,issued,expires,continuing FROM detail_grants WHERE key=?1")
    defer { sqlite3_finalize(select) }
    try db.check(db.bind(select,1,key))
    var value:Self?
    try db.rows(select) { row in
      let receipt = Self(actor:db.string(row,0),binding:db.string(row,1),grant:db.string(row,2),
                         issued:db.int(row,3),expiresAt:db.int(row,4),continuing:db.int(row,5) != 0)
      if [receipt.actor,receipt.binding,receipt.grant].allSatisfy(FleetID.valid),
         (1...4_102_444_800).contains(receipt.issued), receipt.expiresAt > receipt.issued,
         receipt.expiresAt <= receipt.issued + 720*3600 + 10 { value = receipt }
    }
    return value
  }
}

extension FleetDetailReceipt {
  // Additive tables leave legacy archives readable by aggregate-only clients.
  // The owning sync transaction also creates the independent cursor tables.
  private static func prepare(_ db:IndexDatabase) throws {
    try db.run("""
      CREATE TABLE IF NOT EXISTS detail_grants(
        key TEXT PRIMARY KEY, actor TEXT NOT NULL, binding TEXT NOT NULL,
        grantID TEXT NOT NULL, issued INTEGER NOT NULL, expires INTEGER NOT NULL, continuing INTEGER NOT NULL
      ) WITHOUT ROWID;
      CREATE TABLE IF NOT EXISTS usage_details(
        key TEXT NOT NULL, minute INTEGER NOT NULL, provider TEXT NOT NULL, account TEXT NOT NULL,
        model TEXT NOT NULL, session TEXT NOT NULL, helper TEXT NOT NULL, ambiguous INTEGER NOT NULL,
        fresh INTEGER NOT NULL, cached INTEGER NOT NULL, output INTEGER NOT NULL, records INTEGER NOT NULL,
        PRIMARY KEY(key,minute,provider,account,model,session,helper,ambiguous)
      ) WITHOUT ROWID;
      CREATE INDEX IF NOT EXISTS expire_details ON usage_details(minute);
      """)
  }

  private static func erase(_ db:IndexDatabase,key:String) throws {
    for sql in ["DELETE FROM usage_details WHERE key=?1","DELETE FROM detail_grants WHERE key=?1",
                "DELETE FROM synced WHERE key=?1 AND usage=2","DELETE FROM retry_sync WHERE key=?1 AND usage=2"] {
      let stmt = try db.prepare(sql)
      defer { sqlite3_finalize(stmt) }
      try db.check(db.bind(stmt,1,key))
      try db.step(stmt)
    }
  }

  static func invalidate(key:String, binding:String, keeping grant:String? = nil, file:URL) throws {
    guard FleetID.valid(key), FleetID.valid(binding) else { throw FleetOperator.denied }
    let url = confirmationFile(file,key:key)
    guard let existing = HubRole.limited(url,128), existing.starts(with:binding.utf8) else { return }
    if let grant, existing.dropFirst(64).starts(with:grant.utf8) { return }
    // Invalidate even if another writer prevents immediate SQL cleanup.
    // If the file itself is busy, still try to revoke the SQLite half.
    try? fm.removeItem(at:url)
  }

  static func discard(key:String, binding:String, file:URL = FleetTimeline.file) throws {
    try invalidate(key:key,binding:binding,file:file)
    guard fm.fileExists(atPath:file.path), let db = try FleetTimeline.database(file,write:true) else { return }
    try db.withTransaction {
      if try stored(db,key:key)?.binding == binding { try erase(db,key:key) }
    }
  }

  static func expire(_ db:IndexDatabase, before:Int, now:Int) throws {
    guard try available(db) else { return }
    try db.run("""
      DELETE FROM usage_details WHERE minute < \(before);
      DELETE FROM usage_details WHERE key IN (SELECT key FROM detail_grants WHERE expires <= \(now));
      DELETE FROM synced WHERE usage=2 AND key IN (SELECT key FROM detail_grants WHERE expires <= \(now));
      DELETE FROM detail_grants WHERE expires <= \(now);
      """)
  }

  static func save(_ db:IndexDatabase, request:FleetRequest, page:FleetSync.Page,
                   binding:String?, now:Int) throws {
    let key = request.target
    if let detail = page.details {
      guard let binding, FleetID.valid(binding), detail.expiresAt > now else { throw FleetOperator.denied }
      try prepare(db)
      let current = try load(db,key:key)
      let expires:Int
      if let current, current.actor == request.actor, current.binding == binding, current.grant == detail.grant,
         current.expiresAt > now {
        // Later requests with less transit time may never extend a grant.
        expires = min(current.expiresAt,detail.expiresAt)
      } else {
        // A replacement grant cannot renew access to a previous grant's rows.
        try erase(db,key:key)
        expires = detail.expiresAt
      }
      let upsert = try db.prepare("INSERT OR REPLACE INTO detail_grants VALUES(?,?,?,?,?,?,?)")
      defer { sqlite3_finalize(upsert) }
      for (i,s) in [key,request.actor,binding,detail.grant].enumerated() {
        try db.check(db.bind(upsert,Int32(i+1),s))
      }
      try db.check(db.bind(upsert,5,request.at))
      try db.check(db.bind(upsert,6,expires))
      try db.check(db.bind(upsert,7,page.until < (request.until ?? page.until) ? 1:0))
      try db.step(upsert)
    } else {
      guard try available(db) else { return }
      if request.wantsDetails {
        // A legacy peer supplied no current authority to retain detail.
        try erase(db,key:key)
        return
      }
    }
    // A partial index never replaces a previously complete minute. A new
    // authoritative aggregate-only page invalidates its prior partition.
    guard !page.partial else { return }
    let remove = try db.prepare("DELETE FROM usage_details WHERE key=?1 AND minute>=?2 AND minute<?3")
    defer { sqlite3_finalize(remove) }
    try db.check(db.bind(remove,1,key))
    try db.check(db.bind(remove,2,page.covered))
    try db.check(db.bind(remove,3,page.until))
    try db.step(remove)
    guard let detail = page.details else { return }
    let insert = try db.prepare("INSERT INTO usage_details VALUES(?,?,?,?,?,?,?,?,?,?,?,?)")
    defer { sqlite3_finalize(insert) }
    try db.check(db.bind(insert,1,key))
    for item in detail.rows {
      let row = item.usage, d = item.detail
      try db.check(db.bind(insert,2,row.minute))
      for (i,s) in [row.provider,row.account ?? "",d.modelID ?? "",d.sessionID ?? "",d.helperID ?? ""].enumerated() {
        try db.check(db.bind(insert,Int32(i+3),s))
      }
      for (i,n) in [d.helperAmbiguous ? 1:0,row.fresh,row.cached,row.output,row.records].enumerated() {
        try db.check(db.bind(insert,Int32(i+8),n))
      }
      try db.step(insert)
    }
  }
}
