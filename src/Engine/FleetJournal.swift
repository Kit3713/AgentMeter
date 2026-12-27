import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

/// The audit projection contains identifiers and controlled labels only. A
/// separate, short-lived plan row binds the preview and its preconditions.
final class FleetJournal: IndexDatabase {
  static var file: URL { support.appendingPathComponent("fleet-control.sqlite") }

  private var hasSubject = false

  init(write: Bool = true) throws {
    if write { try ensureSupport() }
    try super.init(url: Self.file, write: write, create: write)
    let schema = try scalar("PRAGMA user_version")
    if schema == 0 && write {
      try withTransaction {
        guard try scalar("PRAGMA user_version") == 0 else { return }
        try run("""
          CREATE TABLE IF NOT EXISTS plans (
            id TEXT PRIMARY KEY, issued INTEGER NOT NULL, phase TEXT NOT NULL,
            binding TEXT NOT NULL, data TEXT NOT NULL
          ) WITHOUT ROWID;
          CREATE TABLE IF NOT EXISTS audit (
            seq INTEGER PRIMARY KEY AUTOINCREMENT, observed INTEGER NOT NULL,
            actor TEXT NOT NULL, target TEXT NOT NULL, request TEXT NOT NULL,
            operation TEXT NOT NULL, outcome TEXT NOT NULL, subject TEXT
          );
          PRAGMA user_version=2;
          """)
      }
    } else if schema != 1 && schema != 2 { throw Failure.incompatible }
    if write && schema != 2 {
      try withTransaction {
        if try scalar("PRAGMA user_version") == 1 {
          try run("ALTER TABLE audit ADD COLUMN subject TEXT; PRAGMA user_version=2;")
        }
      }
    }
    hasSubject = try scalar("PRAGMA user_version") == 2
  }

  func audit(_ operation: String, _ outcome: String, actor: String, target: String, request: String,
             now: Int, subject: String? = nil) throws {
    guard FleetID.valid(actor), FleetID.valid(target), FleetID.valid(request), subject.map(FleetID.valid) != false,
          MachineReport.validName(operation), MachineReport.validName(outcome) else { throw Failure.database }
    let statement = try prepare("INSERT INTO audit(observed,actor,target,request,operation,outcome,subject) VALUES(?,?,?,?,?,?,?)")
    defer { sqlite3_finalize(statement) }
    try check(bind(statement, 1, now))
    for (i, value) in [actor, target, request, operation, outcome].enumerated() {
      try check(bind(statement, Int32(i + 2), value))
    }
    try check(bind(statement,7,subject ?? ""))
    try step(statement)
    try run("DELETE FROM audit WHERE seq <= (SELECT max(seq)-4096 FROM audit)")
  }

  func entries(limit: Int, request: String? = nil) throws -> [[String: Any]] {
    guard (1...4096).contains(limit) else { throw Failure.database }
    let condition = request == nil ? "" : "WHERE request=?1"
    let subject = hasSubject ? "subject" : "NULL"
    let statement = try prepare("""
      SELECT seq,observed,actor,target,request,operation,outcome,\(subject) FROM audit
      \(condition) ORDER BY seq DESC LIMIT \(limit)
      """)
    defer { sqlite3_finalize(statement) }
    if let request { try check(bind(statement, 1, request)) }
    var result = [[String:Any]]()
    try rows(statement) { row in
      var item: [String:Any] = ["sequence": int(row,0), "timestamp": int(row,1), "actor": string(row,2),
                                "target": string(row,3), "request": string(row,4), "operation": string(row,5),
                                "outcome": string(row,6)]
      let device = string(row,7)
      if FleetID.valid(device) { item["subject"] = device }
      result.append(item)
    }
    return result
  }

  func plan(_ request: String, binding: String) throws -> FleetTicket {
    let statement = try prepare("SELECT data FROM plans WHERE id=?1 AND binding=?2")
    defer { sqlite3_finalize(statement) }
    try check(bind(statement,1,request))
    try check(bind(statement,2,binding))
    var item: FleetTicket?
    try rows(statement) { row in
      item = try JSONDecoder().decode(FleetTicket.self, from: Data(string(row,0).utf8))
    }
    guard let item, item.id == request, item.valid else {
      throw EngineFailure("No matching request for this enrollment.", 2)
    }
    return item
  }

  /// The phase check makes submission single-use across multiple controllers
  /// and CLI processes. Commit a durable intent before changing outside state.
  func store(_ item: FleetTicket, binding: String, replacing prior: FleetTicket.Phase?, now: Int) throws {
    guard item.valid, FleetID.valid(binding) else { throw Failure.database }
    try withTransaction {
      if prior == nil {
        try run("DELETE FROM plans WHERE issued < \(now - 30 * 86400)")
        guard try scalar("SELECT count(*) FROM plans") ?? 0 < 4096 else {
          throw EngineFailure("Management request retention limit reached. Review the audit before continuing.", 2)
        }
      }
      if item.phase == .executing, binding == item.target, let evidence = item.effect.runtime {
        try run("CREATE TABLE IF NOT EXISTS consumed(lease TEXT PRIMARY KEY, expiry INTEGER NOT NULL) WITHOUT ROWID")
        try run("DELETE FROM consumed WHERE expiry < \(now)")
        let claim = try prepare("INSERT OR IGNORE INTO consumed VALUES(?,?)")
        defer { sqlite3_finalize(claim) }
        try check(bind(claim,1,evidence.lease))
        try check(bind(claim,2,evidence.expires))
        try step(claim)
        guard sqlite3_changes(db) == 1 else { throw FleetOperator.changed }
      }
      let sql = prior == nil
        ? "INSERT INTO plans(id,issued,phase,binding,data) VALUES(?1,?2,?3,?4,?5)"
        : "UPDATE plans SET phase=?3, data=?5 WHERE id=?1 AND issued=?2 AND binding=?4 AND phase=?6"
      let statement = try prepare(sql)
      defer { sqlite3_finalize(statement) }
      try check(bind(statement,1,item.id))
      try check(bind(statement,2,item.issued))
      try check(bind(statement,3,item.phase.rawValue))
      try check(bind(statement,4,binding))
      try check(bind(statement,5,String(decoding:try JSONEncoder().encode(item),as:UTF8.self)))
      if let prior { try check(bind(statement,6,prior.rawValue)) }
      try step(statement)
      guard sqlite3_changes(db) == 1 else { throw EngineFailure("Request already handled or superseded.", 2) }
      try audit(item.change.operation.rawValue, item.phase.rawValue, actor:item.actor, target:item.target,
                request:item.id, now:now)
    }
  }
}
