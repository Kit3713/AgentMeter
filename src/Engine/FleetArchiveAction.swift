import Foundation

/// These counts cover all indexed profiles, including disabled accounts.
/// An opaque revision binds a restore to the reviewed backup contents.
struct FleetArchiveEvidence:Codable,Equatable {
  let generation:Int, recoveryBytes:Int
  let events:Int, samples:Int, days:Int?
  let nextEvents:Int, nextSamples:Int, nextDays:Int?, cutoff:Int?
  let revision:String
  var sourceAt:Int?, sourceBytes:Int?, sourceVersion:Int?, sourceRevision:String?

  var json:ObjectMap {
    var result:ObjectMap = [
      "generation":generation,"recoveryBytes":recoveryBytes,"events":events,"samples":samples,
      "days":days as Any? ?? NSNull(),"nextEvents":nextEvents,"nextSamples":nextSamples,
      "nextDays":nextDays as Any? ?? NSNull(),"cutoff":cutoff as Any? ?? NSNull()
    ]
    result["sourceAt"] = sourceAt
    result["sourceBytes"] = sourceBytes
    result["sourceVersion"] = sourceVersion
    return result
  }
}

/// The recovery snapshot remains on the reporter. Restoring it is a new
/// reviewed operation, never an automatic reversal of a retention setting.
struct FleetArchiveReceipt:Codable,Equatable {
  let completedAt:Int, generation:Int, events:Int, samples:Int, days:Int?
  let recoveryID:String
  func valid(for change:FleetChange,from:Int,until:Int) -> Bool {
    guard FleetArchiveAction.valid(change), completedAt >= from, completedAt < until,
          (1...9_007_199_254_740_991).contains(generation), events >= 0, samples >= 0,
          FleetID.valid(recoveryID), recoveryID != change.value,
          days.map({ (1...36500).contains($0) }) != false else { return false }
    return change.operation != .indexRetention || days == Int(change.value ?? "")
  }
  func matches(_ reviewed:FleetArchiveEvidence) -> Bool {
    generation > reviewed.generation && events == reviewed.nextEvents &&
      samples == reviewed.nextSamples && days == reviewed.nextDays
  }
  var json:ObjectMap {
    ["completedAt":completedAt,"generation":generation,"events":events,"samples":samples,
     "days":days as Any? ?? NSNull(),"recoveryID":recoveryID]
  }
}

enum FleetArchiveAction {
  static let busy = EngineFailure("Index busy. Let the writer finish or quit the target’s Mac collector, then request a new preview. No automatic retry.",2)
  private static let unavailable = EngineFailure("Cannot verify this archive or its recovery copy. Check the target's index, free space and backup list.",2)
  private static let maxStamp = 4_102_444_800
  private static let maxNumber = 9_007_199_254_740_991
  private static let kinds = ["manual","migration","retention","recovery"]
  private static let limit = 12

  static func valid(_ change:FleetChange) -> Bool {
    guard let value = change.value else { return false }
    switch change.operation {
    case .indexRetention:
      if value == "all" { return true }
      guard value.utf8.count <= 5, let days = Int(value) else { return false }
      return (1...36500).contains(days) && value == String(days)
    case .restoreIndex: return FleetID.valid(value)
    default: return false
    }
  }

  private static func tag(_ key:[UInt8], _ data:[UInt8]) throws -> String {
    let digest = try FleetPrivacy.mac(key:key,input:data)
    return digest.prefix(16).map { String(format:"%02x",$0) }.joined()
  }

  /// Only names selected by IndexBackup.list or returned by capture are used
  /// locally. Check regular files and reject attached SQLite journals. Finished
  /// AgentMeter backups use journal_mode=DELETE and have no live sidecars.
  private struct Backup {
    let url:URL, name:String, kind:String, createdAt:Int, bytes:Int
    let identity:String
    init?(_ name:String) {
      let fields = name.split(separator:"-",maxSplits:2)
      guard fields.count == 3, kinds.contains(String(fields[0])),
            let created = Int(fields[1]), (1...maxStamp).contains(created) else { return nil }
      let file = IndexBackup.directory(Archive.file).appendingPathComponent(name)
      guard let attributes = try? fm.attributesOfItem(atPath:file.path),
            attributes[.type] as? FileAttributeType == .typeRegular,
            (attributes[.referenceCount] as? NSNumber)?.intValue ?? 1 == 1,
            let size = (attributes[.size] as? NSNumber)?.intValue, (1...maxNumber).contains(size),
            let stamp = attributes[.modificationDate] as? Date,
            !["-wal","-shm","-journal"].contains(where:{ fm.fileExists(atPath:file.path+$0) }) else { return nil }
      self.name = name
      url = file
      kind = String(fields[0])
      createdAt = created
      bytes = size
      let inode = (attributes[.systemFileNumber] as? NSNumber)?.stringValue ?? "-"
      identity = "index-backup/v1/\(name)/\(inode)/\(size)/\(stamp.timeIntervalSince1970.bitPattern)"
    }
    func id(_ key:[UInt8]) throws -> String { try tag(key,Array(identity.utf8)) }
    func row(_ key:[UInt8]) throws -> ObjectMap {
      ["id":try id(key),"createdAt":createdAt,"kind":kind,"bytes":bytes]
    }

    /// Metadata suffices for browsing. A restore additionally binds all bytes
    /// of the selected snapshot. Use the platform's bounded MAC primitive on
    /// fixed-size blocks and authenticate the ordered block manifest.
    func revision(_ key:[UInt8], checkpoint:() throws -> Void) throws -> String {
      let file = try FileHandle(forReadingFrom:url)
      defer { try? file.close() }
      var manifest = Array("index-content/v1/\(bytes)/".utf8)
      var remaining = bytes
      while remaining > 0 {
        try checkpoint()
        let n = min(remaining,1_048_576)
        guard manifest.count <= 1_048_576, let data = try file.read(upToCount:n), data.count == n else {
          throw unavailable
        }
        manifest += try FleetPrivacy.mac(key:key,input:Array(data))
        remaining -= n
      }
      guard try file.read(upToCount:1)?.isEmpty != false,
            Backup(name)?.identity == identity else { throw FleetOperator.changed }
      return try tag(key,manifest)
    }
  }

  static func backups(_ input:ObjectMap,key:[UInt8]?,into output:inout ObjectMap) throws {
    guard input["backups"] != nil else { return } // Older masked reports.
    if let key {
      guard key.count == 32, let names = input["backups"] as? [String] else { throw FleetTools.corrupt }
      let allowed = Set(IndexBackup.list(Archive.file))
      let local = names.filter { allowed.contains($0) }.compactMap(Backup.init).sorted {
        $0.createdAt == $1.createdAt ? $0.name < $1.name : $0.createdAt > $1.createdAt
      }
      output["backups"] = try local.prefix(limit).map { try $0.row(key) }
      output["backupCount"] = local.count
      output["backupsTruncated"] = local.count > limit
    } else {
      guard let rows = input["backups"] as? [ObjectMap], let count = input["backupCount"] as? Int,
            count >= 0, rows.count == min(count,limit),
            input["backupsTruncated"] as? Bool == (count > limit) else { throw FleetTools.corrupt }
      var seen = Set<String>(), last = maxStamp
      output["backups"] = try rows.map { row -> ObjectMap in
        guard let id = row["id"] as? String, FleetID.valid(id), seen.insert(id).inserted,
              let kind = row["kind"] as? String, kinds.contains(kind),
              let at = row["createdAt"] as? Int, (1...last).contains(at),
              let bytes = row["bytes"] as? Int, (1...maxNumber).contains(bytes) else { throw FleetTools.corrupt }
        last = at
        return ["id":id,"kind":kind,"createdAt":at,"bytes":bytes]
      }
      output["backupCount"] = count
      output["backupsTruncated"] = count > limit
    }
  }

  private static func effect(_ change:FleetChange, _ e:FleetArchiveEvidence) -> FleetEffect? {
    guard valid(change), FleetID.valid(e.revision), (0..<maxNumber).contains(e.generation),
          (1...maxNumber).contains(e.recoveryBytes), e.days.map({ (1...36500).contains($0) }) != false,
          e.nextDays.map({ (1...36500).contains($0) }) != false,
          [e.events,e.samples,e.nextEvents,e.nextSamples].allSatisfy({ (0...maxNumber).contains($0) }),
          e.cutoff.map({ (-3_155_760_000...maxStamp).contains($0) }) != false else { return nil }
    func policy(_ n:Int?) -> String { n.map { "\($0) calendar days" } ?? "all history" }
    let before = "\(e.events) usage records, \(e.samples) samples · \(policy(e.days)) · \(1+(e.recoveryBytes-1)/1_048_576) MiB recovery copy"
    let after:String
    if change.operation == .indexRetention {
      guard e.nextDays == Int(change.value ?? ""), (e.nextDays == nil) == (e.cutoff == nil),
            e.events >= e.nextEvents, e.samples >= e.nextSamples,
            e.sourceAt == nil, e.sourceVersion == nil, e.sourceBytes == nil, e.sourceRevision == nil else { return nil }
      let boundary = e.cutoff.map { " before " + ISO8601DateFormatter().string(from:Date(timeIntervalSince1970:Double($0))) } ?? ""
      after = "Keep \(policy(e.nextDays)) · expire \(e.events-e.nextEvents) usage records and \(e.samples-e.nextSamples) samples\(boundary)"
    } else {
      guard let stamp = e.sourceAt, (1...maxStamp).contains(stamp),
            let bytes = e.sourceBytes, (1...maxNumber).contains(bytes),
            let version = e.sourceVersion, (0...IndexSchema.version).contains(version),
            e.sourceRevision.map(FleetID.valid) == true else { return nil }
      let date = ISO8601DateFormatter().string(from:Date(timeIntervalSince1970:Double(stamp)))
      after = "Restore \(date) · \(e.nextEvents) usage records, \(e.nextSamples) samples · \(policy(e.nextDays))"
    }
    return FleetEffect(before:before,after:after,archive:e)
  }

  static func validate(_ candidate:FleetEffect,for change:FleetChange) -> Bool {
    guard let evidence = candidate.archive else { return false }
    return effect(change,evidence) == candidate
  }

  private struct State {
    let generation:Int, version:Int, events:Int, samples:Int, days:Int?, cutoff:Int?, bytes:Int
    init(_ db:IndexDatabase) throws {
      guard let schema = try IndexSchema.inspect(db),
            let pages = try db.scalar("PRAGMA page_count"), (1...4_294_967_294).contains(pages),
            let size = try db.scalar("PRAGMA page_size"), (512...65536).contains(size),
            let count = try db.scalar("SELECT count(*) FROM events") else { throw unavailable }
      version = schema
      generation = try IndexSchema.generation(db)
      events = count
      bytes = pages * size
      let machine = try db.scalar("SELECT 1 FROM sqlite_master WHERE type='table' AND name='machine'") != nil
      guard machine || schema < IndexSchema.version else { throw unavailable }
      samples = machine ? try db.scalar("SELECT count(*) FROM machine") ?? 0 : 0
      days = schema > 0 ? try db.scalar("SELECT value FROM index_state WHERE key='retentionDays'") : nil
      cutoff = schema > 0 ? try db.scalar("SELECT value FROM index_state WHERE key='retentionCutoff'") : nil
    }
  }

  private static func key(_ policy:FleetPolicy, actor:String, grant:FleetGrant) throws -> [UInt8] {
    if actor == policy.machineID {
      return try FleetPrivacy.mac(key:FleetPrivacy.localKey(),input:Array(("local/index/"+grant.revision).utf8))
    }
    return try FleetPrivacy(actor:actor,target:policy.machineID).reportKey(grant:grant.revision)
  }

  static func preview(_ change:FleetChange,policy:FleetPolicy,actor:String,now:Int) throws -> FleetEffect {
    try review(change,policy:policy,actor:actor,ticket:nil,current:{ now }).0
  }

  static func commit(_ ticket:FleetTicket,policy:FleetPolicy,current:() -> Int) throws -> FleetArchiveReceipt {
    guard ticket.valid, ticket.phase == .executing, ticket.instance == nil, ticket.target == policy.machineID,
          ticket.revision == policy.revision, ticket.grant == policy.grants[ticket.actor]?.revision,
          ticket.issued <= current()+10, current() < ticket.expires else { throw FleetOperator.changed }
    guard let receipt = try review(ticket.change,policy:policy,actor:ticket.actor,ticket:ticket,current:current).1
    else { throw FleetOperator.changed }
    return receipt
  }

  /// A read-only preview also tests the actual writer lease. A running Mac
  /// collector owns it for its lifetime. Never open a competing writer.
  private static func review(_ change:FleetChange,policy:FleetPolicy,actor:String,ticket:FleetTicket?,
                             current:() -> Int) throws -> (FleetEffect,FleetArchiveReceipt?) {
    let now = current()
    guard valid(change), (1...maxStamp).contains(now), let grant = policy.grants[actor],
          grant.role == .administrator, grant.permits(.archiveControl,now:now),
          grant.permits(.indexControl,now:now), grant.permits(.insights,now:now) else { throw FleetOperator.denied }
    let expires = min(ticket?.expires ?? grant.expires,grant.expires)
    let start = ProcessInfo.processInfo.systemUptime
    // An apply includes another read-only preview and then the mutation.
    // Leave time within the 55 s Fleet transport deadline for both phases.
    let budget:TimeInterval = ticket == nil ? 20 : 25
    func checkpoint() throws {
      guard current() < expires, ProcessInfo.processInfo.systemUptime-start < budget else { throw FleetOperator.changed }
    }
    do {
      let key = try key(policy,actor:actor,grant:grant)
      let url = Archive.file
      return try IndexLease.withWriter(url) {
        let reader = try Archive(url:url,resolveSessions:false)
        guard reader.version == IndexSchema.version else { throw unavailable }
        let keep = Int(change.value ?? "")
        let (old,policyPreview) = try reader.withSnapshot {
          let state = try State(reader)
          let plan = change.operation == .indexRetention ? try reader.retention(keep,at:now,apply:false) : nil
          return (state,plan)
        }
        let inode = (try fm.attributesOfItem(atPath:url.path)[.systemFileNumber] as? NSNumber)?.stringValue ?? "-"
        let target = "archive/v1/\(inode)/\(old.version)/\(old.generation)/\(old.days ?? 0)/\(old.cutoff ?? 0)/\(old.events)/\(old.samples)/\(old.bytes)"
        let revision = try tag(key,Array(target.utf8))

        func approved(_ evidence:FleetArchiveEvidence, run:() throws -> String) throws -> (FleetEffect,FleetArchiveReceipt?) {
          guard let effect = effect(change,evidence) else { throw FleetOperator.changed }
          try checkpoint()
          guard let ticket else { return (effect,nil) }
          guard ticket.effect == effect else { throw FleetOperator.changed }
          let name = try run()
          guard let recovery = Backup(name) else { throw unavailable }
          // Reopen what was published. A copy, transaction or readback failure
          // never produces a verified receipt. The journal records uncertainty.
          let db = try IndexDatabase(url:url)
          let after = try db.withSnapshot {
            try IndexSchema.verify(db)
            return try State(db)
          }
          try checkpoint()
          let receipt = FleetArchiveReceipt(completedAt:current(),generation:after.generation,events:after.events,
                                            samples:after.samples,days:after.days,recoveryID:try recovery.id(key))
          guard after.version == IndexSchema.version, after.cutoff == evidence.cutoff,
                receipt.valid(for:change,from:ticket.issued,until:expires),receipt.matches(evidence)
          else { throw FleetOperator.changed }
          return (effect,receipt)
        }

        if let plan = policyPreview {
          guard let local = plan["revision"] as? String, let events = plan["eventsToExpire"] as? Int,
                let samples = plan["samplesToExpire"] as? Int else { throw unavailable }
          let cutoff = plan["cutoff"] as? Int
          guard old.days != keep || old.cutoff != cutoff || events > 0 || samples > 0 else {
            throw EngineFailure("No retention change is necessary.",2)
          }
          let evidence = FleetArchiveEvidence(generation:old.generation,recoveryBytes:old.bytes,
              events:old.events,samples:old.samples,days:old.days,nextEvents:old.events-events,
              nextSamples:old.samples-samples,nextDays:keep,cutoff:cutoff,revision:revision)
          return try approved(evidence) {
            // Keep profile registration out of this operation. The guarded
            // retention transaction verifies its revision and backs up before
            // deleting any rows. Check the reporter's local day again.
            let writer = try Archive(write:true,url:url,resolveSessions:false,registerSources:false)
            let result = try writer.retention(keep,at:current(),apply:true,revision:local,checkpoint:checkpoint)
            guard let name = result["backup"] as? String else { throw unavailable }
            return name
          }
        }

        var selection:Backup?
        for name in IndexBackup.list(url) {
          guard let entry = Backup(name), try entry.id(key) == change.value else { continue }
          guard selection == nil else { throw FleetOperator.changed }
          selection = entry
        }
        guard let backup = selection else { throw FleetOperator.changed }
        // 32-byte tags for 1 MiB blocks must fit the bounded 1 MiB manifest.
        guard backup.bytes <= 32 * 1_073_741_824 else {
          throw EngineFailure("Backups over 32 GiB require local recovery on the target.",2)
        }
        let source = try IndexDatabase(url:backup.url)
        return try source.withSnapshot {
          try checkpoint()
          try IndexSchema.verify(source)
          let next = try State(source)
          let content = try backup.revision(key,checkpoint:checkpoint)
          let evidence = FleetArchiveEvidence(generation:old.generation,recoveryBytes:old.bytes,
              events:old.events,samples:old.samples,days:old.days,nextEvents:next.events,nextSamples:next.samples,
              nextDays:next.days,cutoff:next.cutoff,revision:revision,sourceAt:backup.createdAt,
              sourceBytes:backup.bytes,sourceVersion:next.version,sourceRevision:content)
          return try approved(evidence) {
            // A missing or damaged target is a local repair situation. Never
            // create a new empty target or skip the verified recovery copy.
            let target = try IndexDatabase(url:url,write:true)
            guard try IndexSchema.generation(target) == old.generation else { throw FleetOperator.changed }
            let name = try IndexBackup.capture(target,kind:"recovery",checkpoint:checkpoint)
            guard Backup(backup.name)?.identity == backup.identity else { throw FleetOperator.changed }
            try IndexBackup.publish(source,to:target,checkpoint:checkpoint)
            return name
          }
        }
      }
    } catch IndexDatabase.Failure.busy { throw busy }
    catch let error as EngineFailure { throw error }
    catch { throw unavailable }
  }
}
