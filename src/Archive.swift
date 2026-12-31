import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

// One background writer and independent read-only clients. Log positions and usage commit together.
final class Archive: IndexDatabase {
  static var file:URL { support.appendingPathComponent("activity.sqlite") }
  private(set) var version = 0
  private var hasHelpers = false
  private var hasTelemetry = false
  private var ids = [Int: Int]()
  private var lookup = [Int: Int]()
  private var parents = [Int:[String:String]]()
  private var visible: String { ids.values.map(String.init).joined(separator: ",") }
  private(set) var inserted = 0
  var pendingQuotaChanges = [(generation:Int, earliest:Int)]()

  init(write: Bool = false, url: URL = Archive.file, resolveSessions: Bool = true,
       registerSources: Bool = true) throws {
    try super.init(url:url, write:write, create:write)
    version = try IndexSchema.prepare(self, write:write)
    try rows("SELECT 1 FROM sqlite_master WHERE type='table' AND name='telemetry'") { _ in hasTelemetry = true }
    try rows("SELECT 1 FROM sqlite_master WHERE type='table' AND name='helper_links'") { _ in hasHelpers = true }
    try registerProfiles(write:write && registerSources)
    // Earlier versions indexed subagents by filename. Resolve them from existing
    // cursor metadata without discarding history or rereading transcripts.
    let claude = ids.keys.filter { sources[$0].kind == 1 }
    if resolveSessions && !claude.isEmpty {
      try rows("SELECT key FROM cursors WHERE key LIKE 'j1:%/subagents/%.jsonl'") { stmt in
        let path = String(string(stmt,0).dropFirst(3))
        guard let index = claude.first(where: { path.hasPrefix(sources[$0].url.path + "/") }) else { return }
        let file = URL(fileURLWithPath:path)
        let child = String(file.deletingPathExtension().lastPathComponent.suffix(10))
        let parent = sessionID(file,1)
        if let prior = parents[index]?[child], prior != parent {
          parents[index]?[child] = child
        } else { parents[index,default:[:]][child] = parent }
      }
    }
  }
  // Native versions wrote "~" while a Qt profile points to an absolute
  // directory. Use both spellings for lookup and retain the existing row ID.
  private func registerProfiles(write:Bool) throws {
    let lookupProfile = try prepare("SELECT id FROM profiles WHERE identity=?")
    defer { sqlite3_finalize(lookupProfile) }
    let prefix = home.path + "/"
    for i in sources.indices where sources[i].enabled {
      let source = sources[i]
      let folder = source.url.standardizedFileURL.path
      var aliases = [source.path]
      if folder != source.path { aliases.append(folder) }
      if folder.hasPrefix(prefix) { aliases.append("~/"+folder.dropFirst(prefix.count)) }
      var matched = false
      func find(_ path:String) throws {
        try check(bind(lookupProfile, 1, "\(source.kind)|\(path)"))
        try rows(lookupProfile) { s in
          matched = true
          let key = int(s,0)
          guard lookup[key] == nil else { return }
          ids[i] = key
          lookup[key] = i
        }
      }
      for path in aliases where !matched { try find(path) }
      if write && !matched {
        let insert = try prepare("INSERT OR IGNORE INTO profiles(identity) VALUES(?)")
        defer { sqlite3_finalize(insert) }
        try check(bind(insert, 1, "\(source.kind)|\(source.path)"))
        try step(insert)
        try find(source.path)
      }
    }
  }

  func profileID(_ source:Int) -> Int? { ids[source] }

  func positions() throws -> [String: Int] {
    var result = [String: Int]()
    try rows("SELECT key,pos FROM cursors") { result[string($0, 0)] = int($0, 1) }
    return result
  }
  func save(_ batch: [(String, Fact)], changes: [String: Int], samples: [Load],
    names: [String: String] = [:], timings: [(Int,String,[String:Int])] = [], toolCalls: [(Int,String,Set<Int>)] = [],
    helperLinks: [(Int,String,String,String)] = [], labEvents: [LabEvent] = [], turns: [ExecutionTurn] = [],
    quotas: [Sample] = [], quotaEvidence:[Sample] = [], index: IndexResult? = nil, joiningImport: Bool = false,
    pairedIndexAt: Int? = nil
  ) throws {
    inserted = 0
    if batch.isEmpty && changes.isEmpty && samples.isEmpty && names.isEmpty && timings.isEmpty &&
      toolCalls.isEmpty && helperLinks.isEmpty && labEvents.isEmpty && turns.isEmpty && quotas.isEmpty &&
      quotaEvidence.isEmpty && index == nil { return }
    var quotaChange:(generation:Int,earliest:Int)?
    try withTransaction(joiningImport:joiningImport) {
      let before = sqlite3_total_changes(db)
      let floor = try advanceRetention(at:index?.now ?? epoch())
      let pruned = sqlite3_total_changes(db) != before
      var dirty:Int? = pruned ? 0 : nil
      let encoder = JSONEncoder()
      let event = try prepare("INSERT OR IGNORE INTO events VALUES(?,?,?,?,?,?,?,?,?,?)")
      defer { sqlite3_finalize(event) }
      let extra = try prepare("""
        INSERT OR IGNORE INTO telemetry(src,eid,data)
        SELECT ?1,?2,?3 WHERE EXISTS (SELECT 1 FROM events WHERE src=?1 AND eid=?2)
        """)
      defer { sqlite3_finalize(extra) }
      func persist(_ profile: Int, _ id: String, _ fields: [String:Int]) throws {
        try check(bind(extra, 1, profile))
        try check(bind(extra, 2, id))
        try check(bind(extra, 3, String(decoding:try encoder.encode(fields), as:UTF8.self)))
        try step(extra)
      }
      var replayed = [Int:[String:(session:String,turn:String)]]()
      for (id, f) in batch {
        guard let profile = ids[f.source], f.time >= floor else { continue }
        try check(bind(event, 1, profile))
        try check(bind(event, 2, id))
        try check(bind(event, 3, f.time))
        try check(bind(event, 4, f.model))
        try check(bind(event, 5, String(f.session.drop(while: { $0 != "-" }).dropFirst())))
        try check(bind(event, 6, f.counts.fresh))
        try check(bind(event, 7, f.counts.cached))
        try check(bind(event, 8, f.counts.output))
        try check(bind(event, 9, f.counts.write))
        try check(bind(event, 10, f.counts.reasoning))
        try step(event)
        // The first response owns the usage and measurements. Later fragments
        // can contribute distinct tools, confirmed helper links and end times.
        guard sqlite3_changes(db) != 0 else {
          if !timings.isEmpty, let turn = f.turnKey {
            replayed[f.source,default:[:]][id] = (String(f.session.dropFirst(keys[f.source].count+1)),turn)
          }
          continue
        }
        inserted += 1
        dirty = min(dirty ?? f.time,f.time)
        if let fields = f.counts.telemetry, !fields.isEmpty { try persist(profile,id,fields) }
        if let key = f.turnKey, Self.validTurn(key) {
          let link = try prepare("INSERT OR IGNORE INTO response_turns VALUES(?,?,?)")
          defer { sqlite3_finalize(link) }
          try check(bind(link,1,profile)); try check(bind(link,2,id)); try check(bind(link,3,key))
          try step(link)
        }
      }
      let beforeDetails = sqlite3_total_changes(db)
      var timed = [(Int,String)]()
      if !timings.isEmpty {
        let lookup = try prepare("SELECT data FROM telemetry WHERE src=? AND eid=?")
        defer { sqlite3_finalize(lookup) }
        let merge = try prepare("UPDATE telemetry SET data=? WHERE src=? AND eid=?")
        defer { sqlite3_finalize(merge) }
        let decoder = JSONDecoder()
        for (source,candidate,fields) in timings {
          guard let profile = ids[source] else { continue }
          var id = candidate
          // After a restart the in-memory seen set can be empty. Resolve a
          // repeated response only when it would claim the turn's timing.
          // Normal appends need no extra lookup per response.
          if let old = replayed[source]?[candidate] {
            guard let last = try openResponse(source,old.session,turn:old.turn) else { continue }
            id = last.id
          }
          timed.append((source,id))
          try check(bind(lookup,1,profile)); try check(bind(lookup,2,id))
          var previous:[String:Int]?
          try rows(lookup) { previous = try decoder.decode([String:Int].self,from:Data(string($0,0).utf8)) }
          if var values = previous {
            values.merge(fields) { old,_ in old }
            guard values != previous else { continue }
            try check(bind(merge,1,String(decoding:try encoder.encode(values),as:UTF8.self)))
            try check(bind(merge,2,profile)); try check(bind(merge,3,id))
            try step(merge)
          } else { try persist(profile,id,fields) }
        }
      }
      if !toolCalls.isEmpty { try storeCalls(toolCalls) }
      if !helperLinks.isEmpty {
        // One owner per deduplicated response. Conflicting helper IDs are ambiguous.
        let link = try prepare("""
          INSERT OR IGNORE INTO helper_links(src,eid,parent,helper)
          SELECT ?1,?2,?3,?4 WHERE EXISTS(SELECT 1 FROM events WHERE src=?1 AND eid=?2 AND session=?3)
          """)
        defer { sqlite3_finalize(link) }
        let conflict = try prepare("""
          UPDATE helper_links SET helper=NULL
          WHERE src=?1 AND eid=?2 AND helper IS NOT NULL AND (parent<>?3 OR helper<>?4)
          """)
        defer { sqlite3_finalize(conflict) }
        for (source,id,parent,helper) in helperLinks {
          guard let profile = ids[source] else { continue }
          for statement in [link,conflict] {
            try check(bind(statement,1,profile)); try check(bind(statement,2,id))
            try check(bind(statement,3,String(parent.dropFirst(keys[source].count+1)))); try check(bind(statement,4,helper))
            try step(statement)
          }
        }
      }
      if sqlite3_total_changes(db) != beforeDetails {
        let changed = try prepare("SELECT t FROM events WHERE src=? AND eid=?")
        defer { sqlite3_finalize(changed) }
        func include(_ source:Int, _ id:String) throws {
          guard let profile = ids[source] else { return }
          try check(bind(changed,1,profile)); try check(bind(changed,2,id))
          try rows(changed) { dirty = min(dirty ?? Int.max,int($0,0)) }
        }
        for (source,id) in timed { try include(source,id) }
        for (source,id,_) in toolCalls { try include(source,id) }
        for (source,id,_,_) in helperLinks { try include(source,id) }
      }
      let beforeTurns = sqlite3_total_changes(db)
      if !turns.isEmpty { try storeTurns(turns, floor:floor) }
      if sqlite3_total_changes(db) != beforeTurns { dirty = 0 }
      if !labEvents.isEmpty || batch.contains(where:{ $0.1.counts.lab != nil }) {
        try storeLab(batch, labEvents, floor:floor)
      }
      let beforeQuotas = sqlite3_total_changes(db)
      if !quotas.isEmpty { try storeQuotas(quotas, floor:floor) }
      if !quotaEvidence.isEmpty { try storeQuotas(quotaEvidence, floor:floor, evidenceOnly:true) }
      let quotaChanged = sqlite3_total_changes(db) != beforeQuotas
      var cursorsChanged = false
      if !changes.isEmpty {
        let beforeCursors = sqlite3_total_changes(db)
        // Replaying unchanged positions should touch neither the cursor row
        // nor its unique index. Rotation can move a position backwards.
        let cursor = try prepare("""
          INSERT INTO cursors(key,pos) VALUES(?,?)
          ON CONFLICT(key) DO UPDATE SET pos=excluded.pos WHERE cursors.pos IS NOT excluded.pos
          """)
        defer { sqlite3_finalize(cursor) }
        for (k, n) in changes {
          try check(bind(cursor, 1, k))
          try check(bind(cursor, 2, n))
          try step(cursor)
        }
        cursorsChanged = sqlite3_total_changes(db) != beforeCursors
      }
      if !names.isEmpty {
        let beforeNames = sqlite3_total_changes(db)
        let title = try prepare("""
          INSERT OR REPLACE INTO names SELECT ?1,?2,?3
          WHERE (\(floor)=0 OR EXISTS(SELECT 1 FROM events WHERE src=?1 AND session=?2))
          AND NOT EXISTS(SELECT 1 FROM names WHERE src=?1 AND session=?2 AND title=?3)
          """)
        defer { sqlite3_finalize(title) }
        for (session, text) in names {
          let parts = session.split(separator: "-", maxSplits: 1)
          guard parts.count == 2, let i = keys.firstIndex(of: String(parts[0])), let profile = ids[i]
          else { continue }
          try check(bind(title, 1, profile))
          try check(bind(title, 2, String(parts[1])))
          try check(bind(title, 3, text))
          try step(title)
        }
        if sqlite3_total_changes(db) != beforeNames { dirty = 0 }
      }
      if !samples.isEmpty {
        var recorded = false
        let load = try prepare("INSERT OR REPLACE INTO machine VALUES(?,?)")
        defer { sqlite3_finalize(load) }
        for l in samples where l.t >= floor {
          try check(bind(load, 1, l.t))
          try check(bind(load, 2, String(decoding: try encoder.encode(l.archiveRow), as: UTF8.self)))
          try step(load)
          recorded = true
        }
        // A resource sample by itself proves nothing about usage coverage.
        // Only a full-source import paired with a committed sample can
        // confirm a quiet watcher without a separate write on idle polls.
        if recorded {
          if let index {
            if !index.localOnly && !index.busy { try markSampledIndex(index.now) }
          } else if let pairedIndexAt {
            try markSampledIndex(pairedIndexAt)
          }
        }
      }
      if let index { try saveCoverage(index, changed:cursorsChanged || inserted > 0) }
      if sqlite3_total_changes(db) != before {
        var auxiliary:Int?
        for l in samples { auxiliary = min(auxiliary ?? Int.max,l.t) }
        for q in quotas { auxiliary = min(auxiliary ?? Int.max,q.time) }
        for q in quotaEvidence { auxiliary = min(auxiliary ?? Int.max,q.time) }
        for e in labEvents { auxiliary = min(auxiliary ?? Int.max,e.time) }
        for (_,f) in batch where f.counts.lab != nil { auxiliary = min(auxiliary ?? Int.max,f.time) }
        try IndexSchema.markChanged(self,dirty:dirty,auxiliary:auxiliary)
        if dirty == 0 && !pruned {
          // A title or helper-link change invalidates all token groups.
          // Only a quota mutation can invalidate completed allowance days.
          let first = quotaChanged ? min(quotas.lazy.map(\.time).min() ?? Int.max,
                                         quotaEvidence.lazy.map(\.time).min() ?? Int.max) : Int.max
          quotaChange = (try generation(),first)
        }
      }
    }
    if let quotaChange {
      pendingQuotaChanges.append(quotaChange)
      if !joiningImport { finishQuotaChanges(committed:true) }
    }
  }

  // Merge split assistant blocks without assuming a SQLite JSON extension.
  private func storeCalls(_ updates:[(Int,String,Set<Int>)]) throws {
    let call = try prepare("""
      INSERT OR IGNORE INTO tool_calls VALUES(?1,?2,?3)
      """)
    defer { sqlite3_finalize(call) }
    let previous = try prepare("""
      SELECT data FROM events LEFT JOIN telemetry USING(src,eid) WHERE src=? AND eid=?
      """)
    defer { sqlite3_finalize(previous) }
    let total = try prepare("SELECT COUNT(*) FROM tool_calls WHERE src=? AND eid=?")
    defer { sqlite3_finalize(total) }
    let update = try prepare("INSERT OR REPLACE INTO telemetry VALUES(?,?,?)")
    defer { sqlite3_finalize(update) }
    let encoder = JSONEncoder(), decoder = JSONDecoder()
    for (source,id,calls) in updates {
      guard let profile = ids[source], !calls.isEmpty else { continue }
      for stmt in [previous,call,total,update] {
        try check(bind(stmt,1,profile)); try check(bind(stmt,2,id))
      }
      var fields: [String:Int]?
      try rows(previous) { s in
        let raw = string(s,0)
        fields = raw.isEmpty ? [:] : try decoder.decode([String:Int].self, from:Data(raw.utf8))
      }
      guard var fields else { continue }
      var changed = false
      for token in calls {
        try check(bind(call,3,token)); try step(call)
        if sqlite3_changes(db) > 0 { changed = true }
      }
      if changed {
        var count = 0
        try rows(total) { count = int($0,0) }
        if count <= (fields["tool-calls"] ?? 0) { continue }
        fields["tool-calls"] = count
        try check(bind(update,3,String(decoding:try encoder.encode(fields),as:UTF8.self)))
        try step(update)
      }
    }
  }

  private static func validTurn(_ key:String) -> Bool {
    key.utf8.count == 16 && key.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  private func storeTurns(_ turns:[ExecutionTurn], floor:Int) throws {
    let insert = try prepare("INSERT OR IGNORE INTO turns VALUES(?,?,?,?,?,?)")
    defer { sqlite3_finalize(insert) }
    let update = try prepare("""
      UPDATE turns SET started=CASE WHEN started IS NULL OR ?4<started THEN ?4 ELSE started END,
        ended=CASE WHEN ended IS NULL OR ?5>ended THEN ?5 ELSE ended END,
        aborted=max(aborted,?6) WHERE src=?1 AND session=?2 AND turn=?3
        AND ((?4 IS NOT NULL AND (started IS NULL OR ?4<started))
          OR (?5 IS NOT NULL AND (ended IS NULL OR ?5>ended)) OR ?6>aborted)
      """)
    defer { sqlite3_finalize(update) }
    for t in turns {
      guard let profile = ids[t.source], Self.validTurn(t.key),
            t.session.hasPrefix(keys[t.source]+"-") else { continue }
      let start = t.started.flatMap { $0 >= floor ? $0 : nil }, end = t.ended.flatMap { $0 >= floor ? $0 : nil }
      if start == nil && end == nil { continue }
      for stmt in [insert,update] {
        try check(bind(stmt,1,profile)); try check(bind(stmt,2,String(t.session.dropFirst(keys[t.source].count+1))))
        try check(bind(stmt,3,t.key)); try check(bind(stmt,4,start)); try check(bind(stmt,5,end))
        try check(bind(stmt,6,t.aborted ? 1 : 0))
        try step(stmt)
        if sqlite3_changes(db) > 0 { break }
      }
    }
  }

  private func storeLab(_ batch:[(String,Fact)], _ events:[LabEvent], floor:Int) throws {
    let insert = try prepare("INSERT OR IGNORE INTO lab_events VALUES(?,?,?,?,?)")
    defer { sqlite3_finalize(insert) }
    let encoder = JSONEncoder()
    func add(_ source:Int, _ id:String, _ time:Int, _ model:String, _ data:LabEvidence) throws {
      guard let profile = ids[source], time >= floor else { return }
      try check(bind(insert,1,profile)); try check(bind(insert,2,id)); try check(bind(insert,3,time))
      try check(bind(insert,4,model)); try check(bind(insert,5,String(decoding:try encoder.encode(data),as:UTF8.self)))
      try step(insert)
    }
    for (id,f) in batch {
      if let lab = f.counts.lab { try add(f.source,id,f.time,f.model,lab) }
    }
    for e in events { try add(e.source,e.id,e.time,e.model,e.evidence) }
  }

  private func storeQuotas(_ quotas:[Sample], floor:Int, evidenceOnly:Bool = false) throws {
    // A native usage commit can run several times before the legacy quota
    // snapshot is due. Repeating the same measurement must be a read-only no-op.
    let lookup = try prepare("SELECT data FROM quota_samples WHERE src=? AND minutes=? AND t=?")
    defer { sqlite3_finalize(lookup) }
    let insert = try prepare("INSERT OR REPLACE INTO quota_samples VALUES(?,?,?,?)")
    defer { sqlite3_finalize(insert) }
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    encoder.outputFormatting = .sortedKeys
    func encode(_ row:Sample) throws -> String {
      if evidenceOnly {
        let receipt = QuotaPatternReceipt(reading:row,binding:QuotaBridge.binding(row.provider))
        return String(decoding:try encoder.encode(receipt),as:UTF8.self)
      }
      return String(decoding:try encoder.encode(row),as:UTF8.self)
    }
    for var q in quotas {
      guard let profile = ids[q.provider], q.time >= floor, [300,10080].contains(q.minutes) else { continue }
      if evidenceOnly && !QuotaPolicy.valid(q) { continue }
      try check(bind(lookup,1,profile)); try check(bind(lookup,2,q.minutes)); try check(bind(lookup,3,q.time))
      var prior:String?
      try rows(lookup) { s in prior = sqlite3_column_bytes(s,0) <= 4096 ? string(s,0) : "" }
      var encoded = try encode(q)
      if let prior {
        if prior == encoded { continue }
        let bytes = Data(prior.utf8)
        let archived = try? decoder.decode(QuotaPatternReceipt.self,from:bytes)
        // A history-only receipt cannot evict a normal session reading
        // for the same account, window and second.
        if evidenceOnly && archived == nil { continue }
        // A replacement in the same second can erase the only higher usage
        // observation that proves an early refill. Keep that boundary even
        // when a later index pass replays the same provider value.
        var boundary = true
        if var old = archived?.reading ?? (try? decoder.decode(Sample.self,from:bytes)) {
          old.provider = q.provider
          boundary = old.beginsPaceInterval == true || !QuotaPolicy.valid(old) ||
            (archived != nil && archived?.binding != QuotaBridge.binding(q.provider)) ||
            QuotaPace.newInterval(q,after:old)
        }
        if boundary {
          q.beginsPaceInterval = true
          encoded = try encode(q)
          if prior == encoded { continue }
        }
      }
      try check(bind(insert,1,profile)); try check(bind(insert,2,q.minutes)); try check(bind(insert,3,q.time))
      try check(bind(insert,4,encoded))
      try step(insert)
    }
  }
  // Titles are optional. An index written by an earlier version has no names table.
  func names() -> [String: String] {
    var result = [String: String]()
    try? rows("SELECT src,session,title FROM names WHERE src IN (\(visible))") { s in
      if let i = lookup[int(s, 0)] { result[keys[i] + "-" + string(s, 1)] = string(s, 2) }
    }
    return result
  }
  func eventQuery(_ start:Int, _ end:Int, only:Set<Int>?, helpers:Bool, lab:Bool) -> String? {
    let selected = only.map { $0.compactMap { ids[$0] }.map(String.init).joined(separator:",") } ?? visible
    if selected.isEmpty { return nil }
    // A profile-first scan across several profiles must sort all selected
    // rows by time. Stream the time index instead to avoid temp-file writes.
    let order = version > 0 && selected.contains(",") ? " INDEXED BY eventTime" : ""
    var join = hasTelemetry ? " LEFT JOIN telemetry USING(src,eid)" : ""
    var field = hasTelemetry ? "telemetry.data" : "NULL"
    if helpers && hasHelpers {
      join += " LEFT JOIN helper_links USING(src,eid)"
      field += ",helper_links.helper,helper_links.eid IS NOT NULL AND helper_links.helper IS NULL"
    } else { field += ",NULL,0" }
    if helpers && version > 0 {
      join += " LEFT JOIN response_turns USING(src,eid)"
      field += ",response_turns.turn"
    } else { field += ",NULL" }
    if lab && version > 0 {
      join += " LEFT JOIN lab_events USING(src,eid,t,model)"
      field += ",lab_events.data"
    } else { field += ",NULL" }
    return """
      SELECT src,eid,t,model,session,fresh,cached,output,w,r,\(field) FROM events\(order)\(join)
      WHERE t>=\(start) AND t<\(end) AND src IN (\(selected)) ORDER BY t
      """
  }

  func visit(_ start: Int, _ end: Int, only: Set<Int>? = nil, helpers: Bool = false, lab: Bool = false,
             _ block: (String, Fact) throws -> Void) throws {
    guard let sql = eventQuery(start,end,only:only,helpers:helpers,lab:lab) else { return }
    let decoder = JSONDecoder()
    try rows(sql) { s in
      guard let i = lookup[int(s, 0)] else { return }
      var c = Counts(fresh:int(s,5),cached:int(s,6),output:int(s,7),write:optionalInt(s,8),reasoning:optionalInt(s,9))
      if sqlite3_column_type(s,10) != SQLITE_NULL {
        c.telemetry = try? decoder.decode([String:Int].self,from:Data(string(s,10).utf8))
      }
      if lab && sqlite3_column_type(s,14) != SQLITE_NULL {
        c.lab = try? decoder.decode(LabEvidence.self,from:Data(string(s,14).utf8))
      }
      let session = string(s,4)
      let parent = parents[i]?[session] ?? session
      let child = string(s,11), conflicting = int(s,12) != 0, turn = string(s,13)
      let helper = child.isEmpty ? (parent != session ? session : nil) : child
      try block(string(s,1), Fact(time:int(s,2), source:i, model:string(s,3), session:keys[i]+"-"+parent, counts:c,
        helper:conflicting ? nil : helper, helperAmbiguous:conflicting ? true : nil, turnKey:turn.isEmpty ? nil : turn))
    }
  }

  /// Restore the previous calendar days without materializing old sessions,
  /// response IDs or telemetry. Project into minutes as rows are streamed,
  /// avoiding both a large in-memory deduplication set and a SQLite sort.
  func minuteTotals(_ start:Int, _ end:Int) throws -> [Int:[Int:Counts]] {
    guard start < end, !ids.isEmpty else { return [:] }
    let order = version > 0 ? " INDEXED BY eventTime" : ""
    var result = [Int:[Int:Counts]]()
    try rows("""
      SELECT t,src,fresh,cached,output,w,r FROM events\(order)
      WHERE t>=\(start) AND t<\(end) AND src IN (\(visible))
      """) { s in
      guard let i = lookup[int(s,1)] else { return }
      let t = int(s,0)
      result[t - t % 60,default:[:]][i,default:Counts()] += Counts(
        fresh:int(s,2), cached:int(s,3), output:int(s,4), write:optionalInt(s,5), reasoning:optionalInt(s,6))
    }
    return result
  }

  func eventCount(_ start:Int, _ end:Int, limit:Int) throws -> Int {
    guard !ids.isEmpty, limit > 0 else { return 0 }
    return try scalar("""
      SELECT COUNT(*) FROM (SELECT 1 FROM events WHERE t>=\(start) AND t<\(end)
      AND src IN (\(visible)) LIMIT \(limit))
      """) ?? 0
  }

  /// Resume only the last response of this source and short session when
  /// the corresponding turn has no closing boundary. The parser must still
  /// match the exact local turn fingerprint before attaching any timing.
  func openResponse(_ source:Int, _ session:String, turn:String? = nil) throws -> (turn:String,id:String)? {
    guard version > 0, let profile = ids[source] else { return nil }
    let filter = turn == nil ? "" : " AND response_turns.turn=?"
    let stmt = try prepare("""
      SELECT response_turns.turn, events.eid, turns.ended FROM events
      LEFT JOIN response_turns USING(src,eid) LEFT JOIN turns USING(src,session,turn)
      WHERE events.src=? AND events.session=?\(filter) ORDER BY events.t DESC, events.rowid DESC LIMIT 1
      """)
    defer { sqlite3_finalize(stmt) }
    try check(bind(stmt,1,profile)); try check(bind(stmt,2,session))
    if let turn { try check(bind(stmt,3,turn)) }
    var pair:(turn:String,id:String)?
    try rows(stmt) { row in
      let key = string(row,0)
      if Self.validTurn(key), optionalInt(row,2) == nil { pair = (key,string(row,1)) }
    }
    return pair
  }

  func visitTurns(_ start:Int, _ end:Int, _ block:(ExecutionTurn) -> Void) throws {
    guard version > 0 && !ids.isEmpty else { return }
    try rows("""
      SELECT src,session,turn,started,ended,aborted FROM turns WHERE src IN (\(visible)) AND
        ((started>=\(start) AND started<\(end)) OR (ended>=\(start) AND ended<\(end))
          OR (started<\(start) AND ended>=\(end)))
      ORDER BY coalesce(started,ended),src,session,turn
      """) { s in
      guard let source = lookup[int(s,0)] else { return }
      let ended = optionalInt(s,4).flatMap { $0 < end ? $0 : nil }
      block(ExecutionTurn(source:source, session:keys[source]+"-"+string(s,1), key:string(s,2),
                          started:optionalInt(s,3), ended:ended, aborted:ended != nil && int(s,5) != 0))
    }
  }

  func visitLab(_ start:Int, _ end:Int, lifecycleOnly:Bool = false, _ block:(LabEvent) throws -> Void) throws {
    guard version > 0 && !ids.isEmpty else { return }
    let decoder = JSONDecoder()
    try rows("""
      SELECT src,eid,t,model,lab_events.data,fresh,cached,output,w,r,telemetry.data FROM lab_events INDEXED BY labTime
      LEFT JOIN events USING(src,eid,t,model) LEFT JOIN telemetry USING(src,eid)
      WHERE t>=\(start) AND t<\(end) AND src IN (\(visible)) \(lifecycleOnly ? "AND events.eid IS NULL" : "") ORDER BY t,src,eid
      """) { s in
      guard let source = lookup[int(s,0)],
        let evidence = try? decoder.decode(LabEvidence.self,from:Data(string(s,4).utf8)) else { return }
      var counts:Counts?
      if let fresh = optionalInt(s,5) {
        counts = Counts(fresh:fresh,cached:int(s,6),output:int(s,7),write:optionalInt(s,8),reasoning:optionalInt(s,9))
        if sqlite3_column_type(s,10) != SQLITE_NULL {
          counts?.telemetry = try? decoder.decode([String:Int].self,from:Data(string(s,10).utf8))
        }
        counts?.lab = evidence
      }
      try block(LabEvent(source:source,id:string(s,1),time:int(s,2),model:string(s,3),evidence:evidence,counts:counts))
    }
  }

  func quotaSamples(_ start:Int, _ end:Int) throws -> [Sample] {
    guard version > 0 && !ids.isEmpty else { return [] }
    var result = [Sample]()
    let decoder = JSONDecoder()
    try rows("""
      SELECT src,t,minutes,data FROM quota_samples INDEXED BY quotaTime
      WHERE t>=\(start) AND t<\(end) AND src IN (\(visible)) ORDER BY t
      """) { s in
      guard let provider = lookup[int(s,0)],
            var sample = try? decoder.decode(Sample.self,from:Data(string(s,3).utf8)),
            sample.time == int(s,1), sample.minutes == int(s,2),
            sample.profileKey == nil || sample.profileKey == keys[provider] else { return }
      sample.provider = provider
      result.append(sample)
    }
    return result
  }

  /// Use the (src, minutes, t) primary key backwards. One busy profile
  /// cannot evict the history of a quieter allowance or force a full scan.
  func quotaHistory(_ profiles:[Int], now:Int) throws -> [Sample] {
    try quotaSeries(profiles,now:now).observations
  }

  /// A retained provider check can help measure pace after a restart only
  /// when the account still has an independently confirmed reading.
  func quotaSeries(_ profiles:[Int], now:Int) throws -> (observations:[Sample],evidence:[Sample]) {
    guard version > 0, !ids.isEmpty, (1...253_402_300_799).contains(now) else { return ([],[]) }
    let statement = try prepare("""
      SELECT t,data FROM quota_samples WHERE src=?1 AND minutes=?2 AND t>=?3 AND t<?4
        ORDER BY t DESC LIMIT ?5
      """)
    defer { sqlite3_finalize(statement) }
    let decoder = JSONDecoder()
    var result = [Sample](), evidence = [Sample]()
    try check(bind(statement,3,now-QuotaPace.lookback))
    try check(bind(statement,4,now+6))
    try check(bind(statement,5,QuotaPace.sampleLimit))
    for provider in Set(profiles).sorted() where QuotaPolicy.supported(provider) {
      guard let source = ids[provider] else { continue }
      let binding = QuotaBridge.binding(provider)
      try check(bind(statement,1,source))
      for window in QuotaPolicy.windows {
        try check(bind(statement,2,window))
        let offset = result.count, saved = evidence.count
        try rows(statement) { s in
          guard (1...4096).contains(sqlite3_column_bytes(s,1)), let bytes = sqlite3_column_text(s,1),
                let entry = QuotaPatternReceipt.unpack(Data(bytes:bytes,count:Int(sqlite3_column_bytes(s,1))),
                                                      binding:binding,decoder:decoder),
                entry.point.minutes == window, entry.point.time == int(s,0) else { return }
          var sample = entry.point
          sample.provider = provider
          guard QuotaPolicy.valid(sample) else { return }
          if entry.evidence { evidence.append(sample) }
          else { result.append(sample) }
        }
        result[offset...].reverse()
        evidence[saved...].reverse()
      }
    }
    return (result,evidence)
  }

  // The unique (src,eid) event owns its tokens. Both optional tables have
  // exactly one row per event. Do not join turns, tools or session names.
  // Resolve helper identities only for grouping inside this read transaction.
  func quotaActivity(_ provider:Int,from:Int,through end:Int,limit:Int,
                     visit:(String,String,String,Int,Counts) throws -> Void) throws -> Bool {
    guard version > 0, let source = ids[provider], QuotaPolicy.supported(provider),
          from > 0, end > from, end-from <= QuotaPace.lookback,
          (1...QuotaExplanation.limit).contains(limit) else { throw Failure.database }
    let meta = hasTelemetry ? "telemetry.data" : "NULL"
    let join = hasTelemetry ? "LEFT JOIN telemetry USING(src,eid)" : ""
    let helper = hasHelpers ? "helper_links.helper" : "NULL"
    let owner = hasHelpers ? """
      CASE WHEN helper_links.eid IS NULL THEN 0
           WHEN helper_links.helper IS NULL OR helper_links.parent IS NOT events.session THEN 2
           ELSE 1 END
      """ : "2"
    let link = hasHelpers ? "LEFT JOIN helper_links USING(src,eid)" : ""
    let statement = try prepare("""
      SELECT events.model,events.session,\(helper),\(owner),fresh,cached,output,\(meta)
        FROM events INDEXED BY profileTime \(join) \(link)
        WHERE events.src=?1 AND events.t>?2 AND events.t<=?3 ORDER BY events.t DESC LIMIT ?4
      """)
    defer { sqlite3_finalize(statement) }
    try check(bind(statement,1,source))
    try check(bind(statement,2,from))
    try check(bind(statement,3,end))
    try check(bind(statement,4,limit+1))
    var count = 0
    let decoder = JSONDecoder()
    try rows(statement) { s in
      count += 1
      guard count <= limit else { return }
      for index:Int32 in [4,5,6] {
        guard sqlite3_column_type(s,index) == SQLITE_INTEGER,
              (0...QuotaExplanation.maxTokens).contains(int(s,index)) else { throw Failure.database }
      }
      var counts = Counts(fresh:int(s,4),cached:int(s,5),output:int(s,6))
      if sqlite3_column_type(s,7) != SQLITE_NULL && sqlite3_column_bytes(s,7) <= 16_384 {
        counts.telemetry = try? decoder.decode([String:Int].self,from:Data(string(s,7).utf8))
      }
      func label(_ index:Int32) -> String {
        (1...512).contains(sqlite3_column_bytes(s,index)) ? string(s,index) : ""
      }
      try visit(label(0),label(1),label(2),int(s,3),counts)
    }
    return count > limit
  }

  func coverage() throws -> [String:Any] {
    var result = [String:Any]()
    for (key,fn) in [("firstEvent","MIN"),("lastEvent","MAX")] {
      let value = try scalar("SELECT \(fn)(t) FROM events WHERE src IN (\(visible))")
      result[key] = value as Any? ?? NSNull()
    }
    let meta = try settings()
    for key in ["retentionDays","retentionCutoff","lastIndexed","unreadable","unfinished","oversized","offline"] {
      result[key] = meta[key] as Any? ?? NSNull()
    }
    result["partial"] = meta["partial"].map { $0 != 0 } as Any? ?? NSNull()
    return result
  }
  func visitLoads(_ start:Int, _ end:Int, storage:StorageEvidence.Detail = .all,
                  detailIn:Range<Int>? = nil, _ visit:(Load) throws -> Void) throws {
    let decoder = JSONDecoder()
    decoder.userInfo[StorageEvidence.detailKey] = storage
    let totals = JSONDecoder()
    totals.userInfo[StorageEvidence.detailKey] = StorageEvidence.Detail.totals
    // A weekly budget or drive baseline may extend beyond the visible report.
    // Keep one indexed pass but avoid allocating detail arrays in that tail.
    try rows("SELECT t,data FROM machine WHERE t>=\(start) AND t<\(end) ORDER BY t") { s in
      guard let bytes = sqlite3_column_text(s,1) else { return }
      let data = Data(bytes:bytes,count:Int(sqlite3_column_bytes(s,1)))
      let stamp = int(s,0)
      let reader = detailIn?.contains(stamp) == false ? totals : decoder
      // A misplaced payload cannot move another interval into this query.
      if let item = try? reader.decode(Load.self,from:data), item.t == stamp {
        try visit(item)
      }
    }
  }
  func loads(_ start: Int, _ end: Int) throws -> [Load] {
    var result = [Load]()
    try visitLoads(start,end) { result.append($0) }
    return result
  }
  // One indexed query for rolling and calendar views. Disjoint time ranges
  // count each event once without a GROUP BY sort or per-record Swift objects.
  func costBuckets(_ indices: [Int], boundaries: [Int], from: Int, now: Int, threshold: Int,
                   visit: (Savings.Period, Int) -> Void) throws {
    let list = Set(indices.compactMap { ids[$0] }).sorted().map(String.init).joined(separator: ",")
    guard !list.isEmpty else { return }
    guard (0...253_402_300_799).contains(now), from >= 0, from <= now, (1...6).contains(boundaries.count) else { throw Failure.database }
    let edges = Set(boundaries.filter { $0 > from && $0 <= now } + [from, now + 1]).sorted()
    let long = "(fresh + cached > \(threshold))"
    // Telemetry is a compact, flat [String:Int] encoded in save(). Match
    // only the complete integer marker, in any key order, on the same
    // source and response ID. Avoid a JSON extension dependency on older
    // SQLite installations. Legacy feeds without the marker remain eligible.
    let location = hasTelemetry ? """
      AND NOT EXISTS (SELECT 1 FROM telemetry WHERE telemetry.src=events.src AND telemetry.eid=events.eid
        AND telemetry.data GLOB '*"remote-execution":1[,}]*')
      """ : ""
    let ranges = zip(edges, edges.dropFirst()).map { start, end in
      """
      SELECT MIN(t), COUNT(*), SUM(fresh), SUM(cached), SUM(output),
             SUM(CASE WHEN \(long) THEN fresh ELSE 0 END),
             SUM(CASE WHEN \(long) THEN cached ELSE 0 END),
             SUM(CASE WHEN \(long) THEN output ELSE 0 END), SUM(\(long))
      FROM events WHERE src IN (\(list)) AND t>=\(start) AND t<\(end) \(location)
      """
    }
    try rows(ranges.joined(separator:" UNION ALL ")) { s in
      guard let first = optionalInt(s, 0) else { return }
      for i in Int32(1)...Int32(8) {
        guard let n = optionalInt(s, i), (0...1_000_000_000_000_000).contains(n) else { throw Failure.database }
      }
      let counts = Counts(fresh:int(s,2), cached:int(s,3), output:int(s,4))
      let higher = Counts(fresh:int(s,5), cached:int(s,6), output:int(s,7))
      visit(Savings.Period(id:"", counts:counts, longCounts:higher, records:int(s,1), longRecords:int(s,8)), first)
    }
  }
}
