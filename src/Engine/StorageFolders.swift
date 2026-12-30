import Foundation

/// Reports and selection edits only use saved records. A directory walk
/// requires an explicit scan or an individually enabled collector schedule.
enum StorageFolders {
  static let help = """
    agentmeter storage folders list [--labels] [--json]
    agentmeter storage folders add --path ABSOLUTE [--alias NAME] [--every-hours 6|24|off] [--apply] [--json]
    agentmeter storage folders scan (--id ID | --alias NAME | --all) [--budget-ms N] [--labels] [--json]
    agentmeter storage folders schedule (--id ID | --alias NAME) --every-hours 6|24|off [--apply] [--json]
    agentmeter storage folders context (--id ID | --alias NAME) --working-directory on|off [--apply] [--json]
    agentmeter storage folders history [--id ID | --alias NAME] [--labels] [--json]
    agentmeter storage folders remove (--id ID | --alias NAME) [--apply] [--json]

    Manual by default. A 6 or 24 hour schedule needs the desktop collector
    or an accepted local sample from agentmeter fleet watch --history.
    Manual scans accept a 1–30000 ms budget (default 5000).
    Repeat a manual scan to continue an unfinished build inventory. File
    creation times and current allocations are clues about retained files.
    Git object packs and other object files are subtotals of the selected
    folder. Shared storage and project growth cannot establish authorship.
    Working directory matching is off by default. On Mac and Linux it can
    associate a tool with a selected folder. File destinations remain unknown.
    Names stay hidden without --labels. Remove forgets saved measurements only.
    """
  static var file:URL { support.appendingPathComponent("storage-folders.json") }
  private static let maxFolders = 8
  private static let maxObservations = 64
  private static let maxBytes = 512 * 1024
  private static let maxDate = 253_402_300_799
  private static let invalid = EngineFailure("Invalid folder options. See agentmeter help storage.")
  private static let unavailable = EngineFailure("Saved folder measurements are unavailable. Check local storage.",2)

  private static func value<T>(_ n:T?) -> Any { n.map { $0 as Any } ?? NSNull() }
  private static func change(_ latest:Int?, _ previous:Int?) -> Int? {
    guard let latest, let previous, latest >= 0, previous >= 0 else { return nil }
    return latest - previous
  }
  private static func freed(_ growth:Int?) -> Any {
    guard let growth, growth != Int.min else { return NSNull() }
    return max(0,-growth)
  }

  /// Numeric history alone is retained for older dates. In particular it has
  /// no per-file names, directory identifiers, paths or command arguments.
  private struct Point:Codable {
    let at:Int
    let state:String
    let logical:Int?
    let allocated:Int?
    let growth:Int?
    let diskGrowth:Int?
    let baselineAt:Int?
    var automatic:Bool?
    var partial:Bool { state != "ready" }
    var row:ObjectMap {
      ["at":at,"state":state,"partial":partial,"logicalBytes":value(logical),
       "allocatedBytes":value(allocated),"growthBytes":value(growth),"freedBytes":freed(growth),
       "allocatedGrowthBytes":value(diskGrowth),"allocatedFreedBytes":freed(diskGrowth),
       "baselineAt":value(baselineAt),"automatic":automatic == true]
    }
  }

  private struct Portion:Codable {
    var name:String?
    let size:StorageFolderSize
    let growth:Int?
    let diskGrowth:Int?
    init(_ name:String?, size:StorageFolderSize, against prior:StorageFolderSize?) {
      self.name = name
      self.size = size
      growth = change(size.logicalBytes,prior?.logicalBytes)
      diskGrowth = change(size.allocatedBytes,prior?.allocatedBytes)
    }
    func row(named:Bool, partial:Bool) -> ObjectMap {
      var result:ObjectMap = ["files":size.files,"observedLogicalBytes":size.logicalBytes,
        "observedAllocatedBytes":value(size.allocatedBytes),"logicalBytes":value(partial ? nil : size.logicalBytes),
        "allocatedBytes":value(partial ? nil : size.allocatedBytes),"growthBytes":value(growth),
        "allocatedGrowthBytes":value(diskGrowth),"freedBytes":freed(growth)]
      if named, let name { result["name"] = name }
      return result
    }
  }

  private struct Detail:Codable {
    var files:Int
    var directories:Int
    var entries:Int
    var durationMs:Int
    var hardLinks:Int
    var sharedWithEarlier:Int
    var symlinks:Int
    var mounts:Int
    var placeholders:Int
    var special:Int
    var denied:Int
    var errors:Int
    var depthLimit:Int
    var truncated:Bool
    var issues:[String]
    var observed:Int?
    var observedDisk:Int?
    var groups:[Portion]
    var largest:[Portion]
    var largestComplete:Bool
    var retained:StorageRetained?

    init(_ m:StorageFolderMeasurement, prior:Reference?) {
      files = m.files
      directories = m.directories
      entries = m.entries
      durationMs = m.durationMs
      hardLinks = m.hardLinks
      sharedWithEarlier = m.sharedWithEarlier
      symlinks = m.symlinks
      mounts = m.mounts
      placeholders = m.placeholders
      special = m.special
      denied = m.denied
      errors = m.errors
      depthLimit = m.depthLimit
      truncated = m.truncated
      issues = m.issues
      observed = m.observedLogicalBytes
      observedDisk = m.observedAllocatedBytes
      var names = Set(m.categories.keys)
      if let prior { names.formUnion(prior.groups.keys) }
      groups = names.sorted().map { key in
        // A complete inventory exhaustively covers the fixed categories.
        // Missing groups in a partial pass are never treated as zero.
        Portion(key,size:m.categories[key] ?? StorageFolderSize(),
                against:prior.map { $0.groups[key] ?? StorageFolderSize() })
      }.sorted {
        if $0.size.ranksBefore($1.size) { return true }
        if $1.size.ranksBefore($0.size) { return false }
        return ($0.name ?? "") < ($1.name ?? "")
      }
      largest = m.largest.map { child in
        let old = prior?.children.first { $0.id == child.identity }
        return Portion(child.name,size:child.size,against:old?.size)
      }
      largestComplete = m.largestComplete
      retained = m.retained?.valid == true ? m.retained : nil
      retained?.compare(prior?.retained)
    }
  }

  private struct Reference:Codable {
    struct Child:Codable {
      var id:StorageFolderIdentity
      var size:StorageFolderSize
    }
    let id:StorageFolderIdentity
    let at:Int
    let logical:Int
    let allocated:Int?
    let groups:[String:StorageFolderSize]
    let children:[Child]
    var artifacts:[String:Int]?
    var artifactsAt:Int?
    var retained:StorageRetained?
  }

  private struct Schedule:Codable {
    let hours:Int
    let enabledAt:Int
    var next:Int
    init(hours:Int, now:Int) {
      self.hours = hours
      enabledAt = now
      next = now + hours*3600
    }
    var valid:Bool {
      (hours == 6 || hours == 24) && (1...maxDate).contains(enabledAt) &&
        next >= enabledAt + hours*3600 && next <= maxDate + hours*3600
    }
  }

  private struct Folder:Codable {
    let id:String
    let path:String
    let alias:String
    var reference:Reference?
    var details:Detail?
    var samples = [Point]()
    var schedule:Schedule?
    var workConsent:StorageWorkFolder.Consent?
    var analysis:StorageBuildEvidence?
    var progress:[StorageFolderProgress.Page]?

    mutating func append(_ m:StorageFolderMeasurement, now:Int, automatic:Bool = false) {
      let same = reference?.id == m.identity
      let previous = same && !m.partial ? reference : nil
      if !automatic || !same || analysis?.resumable == true {
        analysis = m.analysis
        analysis?.compare(previous?.artifacts,at:previous?.artifactsAt ?? previous?.at)
      }
      progress = m.progress
      var detail = Detail(m,prior:previous)
      if !same, reference != nil, !m.partial {
        detail.issues.append("The folder identity changed. A new baseline was saved.")
      }
      let point = Point(at:now,state:m.state,logical:m.logicalBytes,allocated:m.allocatedBytes,
        growth:change(m.logicalBytes,previous?.logical),diskGrowth:change(m.allocatedBytes,previous?.allocated),
        baselineAt:previous?.at,automatic:automatic)
      samples.append(point)
      if samples.count > maxObservations { samples.removeFirst(samples.count-maxObservations) }
      if let hours = schedule?.hours { schedule?.next = now + hours*3600 }
      details = detail
      if !m.partial, let id = m.identity, let logical = m.logicalBytes {
        reference = Reference(id:id,at:now,logical:logical,allocated:m.allocatedBytes,groups:m.categories,
          children:m.largest.map { Reference.Child(id:$0.identity,size:$0.size) },
          artifacts:m.analysis?.baseline ?? previous?.artifacts,
          artifactsAt:m.analysis?.baseline != nil ? now : previous?.artifactsAt,retained:m.retained?.baseline())
      }
    }

    func row(now:Int,since:Int,until:Int,labels:Bool) -> ObjectMap {
      let selected = samples.filter { $0.at >= since && $0.at < until }
      let point = selected.last
      let latest = point != nil && point?.at == samples.last?.at ? details : nil
      let age = point.flatMap { now >= $0.at ? now-$0.at : nil }
      let stale = point != nil && (age == nil || (age ?? 0) >= 86_400)
      let state:String
      switch point?.state {
      case "ready": state = stale ? "stale" : "ready"
      case "partial": state = "partial"
      case nil: state = samples.isEmpty ? "unscanned" : "outsideRange"
      default: state = "unavailable"
      }
      var issues = latest?.issues ?? []
      if stale { issues.append("Saved reading is old or the clock changed. Scan again to refresh.") }
      if point != nil && latest == nil { issues.append("Only the latest scan has a folder breakdown.") }
      var result:ObjectMap = ["id":id,"state":state,"scanState":value(point?.state),
        "lastScan":value(point?.at ?? samples.last?.at),"ageSeconds":value(age),"stale":stale,
        "partial":point?.partial ?? false,"truncated":latest?.truncated ?? false,"issues":issues,
        "logicalBytes":value(point?.logical),"allocatedBytes":value(point?.allocated),
        "observedLogicalBytes":value(latest?.observed ?? point?.logical),
        "observedAllocatedBytes":value(latest?.observedDisk ?? point?.allocated),
        "growthBytes":value(point?.growth),"freedBytes":freed(point?.growth),
        "allocatedGrowthBytes":value(point?.diskGrowth),"allocatedFreedBytes":freed(point?.diskGrowth),
        "baselineAt":value(point?.baselineAt),"history":selected.map(\.row)]
      if labels { result["alias"] = alias }
      if latest != nil, let analysis, analysis.sampledAt >= since, analysis.sampledAt < until {
        result["analysis"] = analysis.render()
      }
      result["scheduled"] = schedule != nil
      result["workingDirectorySupported"] = StorageWorkFolder.supported
      result["workingDirectoryEnabled"] = workConsent != nil && StorageWorkFolder.supported
      result["everyHours"] = value(schedule?.hours)
      result["nextScan"] = value(schedule?.next)
      result["lastAutomatic"] = samples.last?.automatic == true
      let measured = latest?.observed != nil
      result["files"] = value(measured ? latest?.files : nil)
      result["directories"] = value(measured ? latest?.directories : nil)
      result["entries"] = value(latest?.entries)
      result["durationMs"] = value(latest?.durationMs)
      result["hardLinks"] = value(latest?.hardLinks)
      result["sharedWithEarlier"] = value(latest?.sharedWithEarlier)
      result["skippedLinks"] = value(latest?.symlinks)
      result["skippedMounts"] = value(latest?.mounts)
      result["skippedPlaceholders"] = value(latest?.placeholders)
      result["skippedSpecial"] = value(latest?.special)
      result["denied"] = value(latest?.denied)
      result["readErrors"] = value(latest?.errors)
      result["depthLimit"] = value(latest?.depthLimit)
      result["largestComplete"] = latest?.largestComplete == true && point?.partial == false
      result["categories"] = latest?.groups.map { $0.row(named:true,partial:point?.partial == true) } ?? []
      if let point, let latest {
        result["retained"] = latest.retained?.render(at:point.at,baselineAt:point.baselineAt,partial:point.partial,now:now)
      }
      result["largest"] = latest?.largest.map { $0.row(named:labels,partial:point?.partial == true) } ?? []
      // Distinct commands can finish in the same second. Compare sequence
      // positions so replacing a folder never manufactures a zero delta.
      let first = selected.lastIndex(where:{ !$0.partial && $0.baselineAt == nil }) ??
        selected.firstIndex(where:{ !$0.partial })
      let baseline = first.map { selected[$0] }
      let comparable = point?.partial == false && first.map { $0+1 < selected.endIndex } == true
      let growth = comparable ? change(point?.logical,baseline?.logical) : nil
      result["windowGrowthBytes"] = value(growth)
      result["windowFreedBytes"] = freed(growth)
      result["windowAllocatedGrowthBytes"] = value(comparable ? change(point?.allocated,baseline?.allocated) : nil)
      result["windowBaselineAt"] = value(comparable ? baseline?.at : nil)
      return result
    }
  }

  private struct Store:Codable {
    var version = 1
    var folders = [Folder]()
    func due(_ now:Int) -> Int? {
      folders.indices.filter { index in
        guard let schedule = folders[index].schedule else { return false }
        return schedule.next <= now && (folders[index].samples.last?.at ?? 0) <= now
      }.min { (folders[$0].schedule?.next ?? Int.max) < (folders[$1].schedule?.next ?? Int.max) }
    }

    mutating func scan(_ index:Int, using walker:StorageFolderWalk, now:Int, automatic:Bool) throws {
      let excluded = Set(folders.indices.filter { $0 != index }.compactMap { folders[$0].reference?.id })
      let original = folders[index]
      // A collector schedule never starts a diagnostic or overwrites an
      // unfinished foreground pass. A selected folder remains opt-in.
      if automatic, let analysis = original.analysis, analysis.resumable,
         now-analysis.startedAt <= StorageFolderProgress.lifetime {
        if let hours = original.schedule?.hours { folders[index].schedule?.next = now + hours*3600 }
        return
      }
      var request:StorageFolderWalk.Diagnostic?
      if !automatic {
        let current = StorageWorkFolder.identity(original.path)
        let same = current != nil && current == original.reference?.id
        var peak:ObjectMap?
        if let current, current.volume == StorageFootprint.volume(home) {
          let report = StorageFootprint.report(now:now,period:max(0,now-604_800)..<(now+1))
          peak = (report["balance"] as? ObjectMap)?["peak"] as? ObjectMap
        }
        let window = StorageBuildEvidence.Window.choose(now:now,previous:same ? original.reference?.at : nil,peak:peak)
        request = .init(folder:original.id,now:now,window:window,earlier:original.analysis,pages:original.progress ?? [])
      }
      let measured = try walker.measure(original.path,excluding:excluded,diagnostic:request,retained:.project)
      folders[index].append(measured,now:now,automatic:automatic)
    }

    func checked() throws {
      guard version == 1, folders.count <= maxFolders,
            Set(folders.map(\.id)).count == folders.count,
            Set(folders.compactMap { $0.workConsent?.token }).count == folders.compactMap(\.workConsent).count,
            Set(folders.map { $0.alias.lowercased() }).count == folders.count else { throw unavailable }
      for (i,f) in folders.enumerated() {
        let states = ["ready","partial","denied","unavailable","missing","blocked","budget"]
        guard UUID(uuidString:f.id) != nil, StorageFolderPath.safeName(f.alias) == f.alias,
              f.workConsent?.valid != false,
              f.schedule?.valid != false,
              f.analysis?.valid != false,
              f.details?.retained?.valid != false, f.reference?.retained?.valid != false,
              f.details?.retained.map({ $0.scope == .project }) != false,
              f.reference?.retained.map({ $0.scope == .project && $0.identity == f.reference?.id }) != false,
              StorageFolderProgress.validPages(f.progress ?? []),
              (f.analysis?.resumable == true) == !(f.progress ?? []).isEmpty,
              f.progress.map({ $0.count == f.analysis?.passes }) ?? true,
              f.reference?.artifacts?.allSatisfy({ StorageBuildEvidence.categories.contains($0.key) && $0.value >= 0 }) != false,
              f.reference?.artifactsAt.map({ $0 > 0 && $0 <= (f.reference?.at ?? 0) }) ?? true,
              (try? StorageFolderPath.normalized(f.path)) == f.path,
              (try? StorageFolders.validate(f.path)) != nil,
              !folders[..<i].contains(where:{ StorageFolderPath.overlaps($0.path,f.path) }),
              f.samples.count <= maxObservations, (f.details?.largest.count ?? 0) <= 12,
              (f.details?.groups.count ?? 0) <= 20,
              (f.reference?.children.count ?? 0) <= 12, (f.reference?.groups.count ?? 0) <= 20,
              f.samples.allSatisfy({ states.contains($0.state) && (1...maxDate).contains($0.at) && ($0.logical ?? 0) >= 0 &&
                ($0.allocated ?? 0) >= 0 && $0.growth != Int.min && $0.diskGrowth != Int.min }),
              zip(f.samples,f.samples.dropFirst()).allSatisfy({ $0.at <= $1.at }) else { throw unavailable }
        if let details = f.details {
          guard details.issues.count <= 20, details.issues.allSatisfy({
            $0.range(of:#"\A[A-Za-z0-9 .,-]{1,160}\z"#, options:.regularExpression) != nil
          }), (details.groups + details.largest).allSatisfy({ portion in
            portion.name.map { StorageFolderPath.safeName($0) == $0 } ?? true
          }) else { throw unavailable }
        }
      }
    }
  }

  private static func validate(_ path:String) throws {
    let data = try StorageFolderPath.normalized(support.path)
    guard !StorageFolderPath.overlaps(path,data) else {
      throw EngineFailure("Choose a folder outside AgentMeter's data directory and its parents.")
    }
  }

  private static func load() throws -> Store {
    do {
      if fm.fileExists(atPath:support.path) {
        guard try fm.attributesOfItem(atPath:support.path)[.type] as? FileAttributeType == .typeDirectory else {
          throw unavailable
        }
      }
      guard let bytes = try FinanceFile.data(file) else { return Store() }
      guard bytes.count <= maxBytes else { throw unavailable }
      let value = try JSONDecoder().decode(Store.self,from:bytes)
      try value.checked()
      return value
    } catch { throw unavailable }
  }

  private static func edit(apply:Bool = true, _ block:(inout Store) throws -> ObjectMap) throws -> ObjectMap {
    if !apply {
      var preview = try load()
      return try block(&preview)
    }
    do {
      try IndexDatabase.ensureDirectory(support)
      return try IndexLease.withLock(file) {
        var store = try load()
        let original = store.folders.flatMap { $0.progress ?? [] }
        var saved = false
        defer {
          let updated = store.folders.flatMap { $0.progress ?? [] }
          let keep = Set((saved ? updated : original).map(\.key))
          for page in (saved ? original : updated) where !keep.contains(page.key) { page.discard() }
        }
        let result = try block(&store)
        if result.isEmpty { return result }
        try store.checked()
        let bytes = try JSONEncoder().encode(store)
        guard bytes.count <= maxBytes else { throw unavailable }
        try HubRole.write(bytes,file)
        saved = true
        return result
      }
    } catch let e as EngineFailure { throw e }
    catch IndexDatabase.Failure.busy { throw EngineFailure("Another folder operation is in progress.",2) }
    catch { throw unavailable }
  }

  private static func render(_ folders:[Folder],now:Int,since:Int,until:Int,labels:Bool) -> ObjectMap {
    let rows = folders.map { $0.row(now:now,since:since,until:until,labels:labels) }
    return ["schema":1,"at":now,"since":since,"until":until,"folders":rows,"count":rows.count,
            "labels":labels,"partial":rows.contains { $0["partial"] as? Bool == true },
            "stale":rows.contains { $0["stale"] as? Bool == true },
            "onDemand":!folders.contains { $0.schedule != nil },
            "note":"Saved local observations. Separate folder totals can include shared files."]
  }

  static func report(now:Int, since:Int, until:Int, labels:Bool) throws -> ObjectMap {
    guard (1...maxDate).contains(now), since >= 0, until > since else { throw invalid }
    return render(try load().folders,now:now,since:since,until:until,labels:labels)
  }

  static func workDirectories() throws -> [StorageWorkFolder.Selection] {
    try load().folders.compactMap { folder in
      guard let consent = folder.workConsent else { return nil }
      return StorageWorkFolder.Selection(path:folder.path,alias:folder.alias,consent:consent)
    }
  }

  /// A desktop collector or headless history watcher can run due work.
  /// Recheck the selection under the writer lock to avoid duplicate scans.
  /// One attempt consumes the interval, even if the result is partial.
  @discardableResult
  static func runDue(now:Int) throws -> Bool {
    guard (1...maxDate).contains(now) else { throw invalid }
    guard try load().due(now) != nil else { return false }
    let completed = try edit { store in
      guard let index = store.due(now) else { return [:] }
      let scanner = StorageFolderWalk(budgetMS:2_000,entryLimit:50_000)
      try store.scan(index,using:scanner,now:now,automatic:true)
      return ["scanned":true]
    }
    return completed["scanned"] as? Bool == true
  }

  private struct Options {
    let action:String
    var id:String?
    var alias:String?
    var path:String?
    var apply = false
    var labels = false
    var all = false
    var budget = 5_000
    var hours:Int?
    var workingDirectory:Bool?

    init(_ args:[String]) throws {
      action = args.first.flatMap { $0.hasPrefix("--") ? nil : $0 } ?? "list"
      var input = args[...]
      if input.first == action { input = input.dropFirst() }
      var seen = Set<String>()
      while let option = input.popFirst() {
        guard seen.insert(option).inserted else { throw invalid }
        switch option {
        case "--json": continue
        case "--apply": apply = true
        case "--labels": labels = true
        case "--all": all = true
        case "--alias","--id","--path","--budget-ms","--every-hours","--working-directory":
          guard let raw = input.popFirst(), !raw.hasPrefix("--") else { throw invalid }
          switch option {
          case "--alias":
            guard let clean = StorageFolderPath.safeName(raw) else { throw EngineFailure("Use a short display alias without path separators or control characters.") }
            alias = clean
          case "--id":
            guard let uuid = UUID(uuidString:raw) else { throw invalid }
            id = uuid.uuidString.lowercased()
          case "--path":
            let selected = try StorageFolderPath.normalized(raw)
            try validate(selected)
            path = selected
          case "--every-hours":
            guard ["6","24","off"].contains(raw) else { throw invalid }
            hours = Int(raw)
          case "--working-directory":
            guard raw == "on" || raw == "off" else { throw invalid }
            workingDirectory = raw == "on"
          default:
            guard let n = Int(raw), (1...30_000).contains(n) else { throw invalid }
            budget = n
          }
        default: throw invalid
        }
      }
      let allowed:Set<String>
      switch action {
      case "add":
        allowed = ["--alias","--path","--apply","--every-hours"]
        guard path != nil else { throw EngineFailure("Choose --path and use --apply to save the selection.") }
      case "remove":
        allowed = ["--alias","--id","--apply"]
        guard id != nil || alias != nil else { throw EngineFailure("Choose one folder and use --apply to stop tracking it.") }
      case "schedule":
        allowed = ["--alias","--id","--apply","--every-hours"]
        guard seen.contains("--every-hours"), id != nil || alias != nil else {
          throw EngineFailure("Choose one folder and --every-hours 6, 24 or off.")
        }
      case "context":
        allowed = ["--alias","--id","--apply","--working-directory"]
        guard workingDirectory != nil, id != nil || alias != nil else {
          throw EngineFailure("Choose one folder and --working-directory on or off.")
        }
      case "scan":
        allowed = ["--alias","--id","--all","--budget-ms"]
        guard all != (id != nil || alias != nil) else { throw EngineFailure("Select one folder or use --all to scan every selection.") }
      case "list","history": allowed = ["--alias","--id"]
      default: throw invalid
      }
      guard id == nil || alias == nil, seen.subtracting(["--json","--labels"]).isSubset(of:allowed) else { throw invalid }
    }

    func matches(_ f:Folder) -> Bool {
      if let id { return id == f.id }
      if let alias { return f.alias.lowercased() == alias.lowercased() }
      return true
    }

    func selected(_ store:Store) throws -> [Folder] {
      let rows = store.folders.filter(matches)
      if rows.isEmpty && (action == "scan" || alias != nil || id != nil) {
        throw EngineFailure("No matching tracked folder. Use storage folders list --labels.")
      }
      return rows
    }
  }

  /// The controller sees only a count and a fingerprint of random enrollment
  /// IDs. A newly added or replaced selection requires a fresh preview.
  private static func batchIdentity(_ store:Store) -> String {
    let ids = store.folders.map(\.id).sorted()
    let tag = UInt64(truncatingIfNeeded:LogReader.fingerprint(ids.joined(separator:"/").utf8))
    return "\(ids.count) folders · \(String(tag,radix:16))"
  }
  static func batchIdentity() throws -> String {
    let store = try load()
    guard !store.folders.isEmpty else { throw EngineFailure("No development folders are registered on this machine.",2) }
    return batchIdentity(store)
  }
  static func action(_ args:[String], now:Int, expected:String? = nil) throws -> ObjectMap {
    guard (1...maxDate).contains(now) else { throw invalid }
    let options = try Options(args)
    func rows(_ store:Store) throws -> ObjectMap {
      render(try options.selected(store),now:now,since:0,until:maxDate+1,labels:options.labels)
    }
    switch options.action {
    case "list","history": return try rows(load())
    case "add":
      guard let path = options.path else { throw invalid }
      return try edit(apply:options.apply) { store in
        guard store.folders.count < maxFolders else { throw EngineFailure("Track up to eight development folders.") }
        guard !store.folders.contains(where:{ StorageFolderPath.overlaps(path,$0.path) }) else {
          throw EngineFailure("This folder overlaps a tracked selection.")
        }
        func taken(_ name:String) -> Bool { store.folders.contains { $0.alias.lowercased() == name.lowercased() } }
        let alias:String
        if let requested = options.alias {
          guard !taken(requested) else { throw EngineFailure("That display alias is already in use.") }
          alias = requested
        } else if let leaf = path.split(separator:"/").last.flatMap({ StorageFolderPath.safeName(String($0)) }),
                  !taken(leaf), !leaf.hasPrefix("--") {
          alias = leaf
        } else {
          alias = (1...maxFolders).map { "Folder \($0)" }.first(where:{ !taken($0) }) ?? "Folder"
        }
        var reply:ObjectMap = ["schema":1,"at":now,"added":options.apply,"applied":options.apply,"scanned":false]
        let schedule = options.hours.map { Schedule(hours:$0,now:now) }
        reply["everyHours"] = value(schedule?.hours)
        reply["nextScan"] = value(schedule?.next)
        if options.apply {
          let id = UUID().uuidString.lowercased()
          store.folders.append(Folder(id:id,path:path,alias:alias,schedule:schedule))
          reply["id"] = id
        }
        if options.labels { reply["alias"] = alias }
        return reply
      }
    case "schedule":
      return try edit(apply:options.apply) { store in
        guard let i = store.folders.firstIndex(where:options.matches) else {
          throw EngineFailure("No matching tracked folder. Use storage folders list --labels.")
        }
        if let expected, expected != (store.folders[i].schedule.map { String($0.hours) } ?? "off") {
          throw FleetOperator.changed
        }
        let schedule = options.hours.map { Schedule(hours:$0,now:now) }
        let old = store.folders[i].schedule
        if options.apply { store.folders[i].schedule = schedule }
        return ["schema":1,"at":now,"id":store.folders[i].id,"applied":options.apply,"scanned":false,
                "previousHours":value(old?.hours),"everyHours":value(schedule?.hours),
                "scheduled":schedule != nil,"nextScan":value(schedule?.next)]
      }
    case "context":
      guard let desired = options.workingDirectory else { throw invalid }
      guard !desired || StorageWorkFolder.supported else {
        throw EngineFailure("Working directory matching is unavailable on this system.",2)
      }
      return try edit(apply:options.apply) { store in
        guard let i = store.folders.firstIndex(where:options.matches) else {
          throw EngineFailure("No matching tracked folder. Use storage folders list --labels.")
        }
        let previous = store.folders[i].workConsent
        if options.apply {
          if desired {
            guard let root = StorageWorkFolder.identity(store.folders[i].path) else {
              throw EngineFailure("Choose an existing, accessible local folder without symbolic links.",2)
            }
            guard previous == nil || previous?.identity == root else {
              throw EngineFailure("Folder identity changed. Turn matching off and re-enable it for the new folder.",2)
            }
            if previous == nil {
              store.folders[i].workConsent = .init(token:UUID().uuidString.lowercased(),identity:root)
            }
          } else { store.folders[i].workConsent = nil }
        }
        return ["schema":1,"at":now,"id":store.folders[i].id,"applied":options.apply,"scanned":false,
                "workingDirectorySupported":StorageWorkFolder.supported,
                "previouslyEnabled":previous != nil,"workingDirectoryEnabled":desired]
      }
    case "remove":
      return try edit(apply:options.apply) { store in
        guard let target = try options.selected(store).first else { throw invalid }
        if options.apply { store.folders.removeAll { $0.id == target.id } }
        return ["schema":1,"at":now,"removed":options.apply,"applied":options.apply,"id":target.id,"scanned":false,
                "observations":target.samples.count]
      }
    case "scan":
      return try edit { store in
        if let expected, expected != batchIdentity(store) { throw FleetOperator.changed }
        let selection = try options.selected(store)
        guard selection.allSatisfy({ ($0.samples.last?.at ?? 0) <= now }) else {
          throw EngineFailure("The clock moved backwards. Check local time before taking a new measurement.",2)
        }
        let scanner = StorageFolderWalk(budgetMS:options.budget,entryLimit:2_000_000,depthLimit:256)
        for index in store.folders.indices where options.matches(store.folders[index]) {
          try store.scan(index,using:scanner,now:now,automatic:false)
        }
        var result = try rows(store)
        result["scanned"] = true
        result["budgetMs"] = options.budget
        return result
      }
    default: throw invalid
    }
  }
}
