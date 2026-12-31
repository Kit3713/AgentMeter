import AgentMeterCore
import Foundation

/// An explicit, local inventory of managed data, distinct from process
/// throughput and from the user's shared development directories.
enum StorageFootprint {
  /// A small time series survives periodic cleanups. Keep numeric totals for
  /// completed walks only, without filenames or a second copy of the rows.
  struct Point: Codable {
    let at:Int
    let allocated:Int
    let used:Int?
    var volume:UInt64?
    var capacity:Int?
    var valid:Bool {
      (1...253_402_300_799).contains(at) && allocated >= 0 && (used ?? 0) >= 0 &&
      (capacity.map { $0 > 0 && $0 >= (used ?? 0) } ?? true)
    }
    var json:ObjectMap {
      ["at":at,"allocatedBytes":allocated,"usedBytes":used as Any? ?? NSNull()]
    }
  }
  struct Root {
    let label: String
    let category: String
    let url: URL
  }
  struct Row: Codable {
    let label: String
    let category: String
    let state: String
    let files: Int
    let logical: Int?
    let allocated: Int?
    var growth: Int?
    let skippedLinks: Int
    let shared: Int
    let placeholders: Int
    var retained:StorageRetained?

    var json: ObjectMap {
      ["label":label,"category":category,"state":state,"files":files,
       "logicalBytes":logical as Any? ?? NSNull(),"allocatedBytes":allocated as Any? ?? NSNull(),
       "growthBytes":growth as Any? ?? NSNull(),"skippedLinks":skippedLinks,
       "sharedLinks":shared,"placeholders":placeholders]
    }
  }

  struct Record: Codable {
    var schema = 1
    var at: Int
    var rows: [Row] = []
    var used: Int?
    var logical: Int?
    var allocated: Int?
    var partial = false
    var growth: Int?
    var comparedAt: Int?
    var durationMs = 0
    var history:[Point]?
    // Carry a single complete baseline across interrupted scans. The chart
    // history still stores totals only. Keys are built-in tool labels.
    var carriedAllocations:[String:Int]?
    var carriedRetained:[String:StorageRetained]?
    var absent:[String]?
    // Kept on the reporter. Only a same-volume comparison leaves it.
    var volume:UInt64?
    var capacity:Int?

    /// The Windows compatibility API can return a caller quota for total
    /// bytes alongside volume-wide free bytes. Their difference has no
    /// consistent scope. Preserve the independent tool inventory in that case.
    mutating func captureCapacity(_ reading:AMStorageVolume) {
      used = nil
      capacity = nil
      guard reading.callerBasis == 0,
            let total = Int(exactly:reading.totalBytes), total > 0,
            let free = Int(exactly:reading.freeBytes), (0...total).contains(free) else { return }
      used = total - free
      capacity = total
    }

    var baseline:[String:Int]? {
      if partial { return history?.last == nil ? nil : carriedAllocations }
      var values = [String:Int]()
      for name in absent ?? [] { values[name] = 0 }
      for row in rows where row.state == "reported" { values[row.label] = row.allocated }
      return values
    }
    var retainedBaseline:[String:StorageRetained]? {
      if partial { return history?.last == nil ? nil : carriedRetained }
      var values = [String:StorageRetained]()
      for row in rows where row.state == "reported" { values[row.label] = row.retained?.baseline() }
      return values.isEmpty ? nil : values
    }
    var point:Point? {
      guard !partial, let allocated else { return nil }
      return Point(at:at,allocated:allocated,used:used,volume:volume,capacity:capacity)
    }

    var valid: Bool {
      schema == 1 && at > 0 && at < 253_402_300_799 && rows.count <= 64 &&
      (absent ?? []).count <= 64 && (absent ?? []).allSatisfy { $0.utf8.count <= 96 } &&
      (carriedAllocations?.count ?? 0) <= 64 &&
      (carriedAllocations ?? [:]).allSatisfy { $0.key.utf8.count <= 96 && $0.value >= 0 } &&
      (carriedRetained ?? [:]).allSatisfy { $0.value.valid && $0.value.scope == StorageRetained.Scope.known($0.key) } &&
      (history ?? []).count <= 366 && (history ?? []).allSatisfy { $0.valid && $0.at < at } &&
      [used,logical,allocated].compactMap { $0 }.allSatisfy { $0 >= 0 } && point?.valid != false &&
      Set(rows.map(\.label)).count == rows.count &&
      rows.allSatisfy { row in
        row.files >= 0 && row.label.utf8.count <= 96 && row.category.utf8.count <= 48 &&
        [row.logical,row.allocated].compactMap { $0 }.allSatisfy { $0 >= 0 } &&
        row.retained.map { $0.valid && $0.scope == StorageRetained.Scope.known(row.label) } != false
      }
    }
    func render(now:Int, period:Range<Int>? = nil) -> ObjectMap {
      var pct:Double?
      if !partial, let used, used > 0, let allocated, allocated <= used { pct = 100 * Double(allocated) / Double(used) }
      let state = allocated == nil ? "unavailable" : partial ? "partial" : "reported"
      let points = (history ?? []) + [point].compactMap { $0 }
      let scans = StorageBalance.history(points)
      // A legacy scan can omit its volume or capacity. Resolve the last
      // known scope across that gap for earlier saved reports as well.
      let changed = point != nil && scans.last?["sameScope"] as? Bool == false
      let baseline = changed ? nil : comparedAt
      let note = "Known tool folders on the home volume. Subtotals are included once. Allocations can share blocks and include other work. Growth cannot establish authorship or recoverable space. A partial scan reports only observed files."
      let rendered = rows.map { row -> ObjectMap in
        var item = row.json
        if changed { item["growthBytes"] = NSNull() }
        item["retained"] = row.retained?.render(at:at,baselineAt:baseline,partial:partial || row.state != "reported",now:now)
        return item
      }
      var result:ObjectMap = ["schema":1,"at":at,"state":state,"usedBytes":used as Any? ?? NSNull(),
        "allocatedBytes":allocated as Any? ?? NSNull(),"logicalBytes":logical as Any? ?? NSNull(),
        "sharePct":pct as Any? ?? NSNull(),"growthBytes":(changed ? nil : growth) as Any? ?? NSNull(),
        "baselineAt":baseline as Any? ?? NSNull(),"durationMs":durationMs,
        "partial":partial,"stale":at > now+5 || now-at > 86400,
        "history":scans,"rows":rendered,"note":note,"asOf":now,
        "balance":StorageBalance.report(scans,period:period,now:now,partial:partial)]
      result["largestIncrease"] = StorageFootprint.largestIncrease(result)
      result["homeUsedChangeBytes"] = StorageFootprint.usedChange(result)
      return result
    }
  }

  /// The chart can show a week of device counters while the two completed
  /// folder scans are only an hour apart. Compare like endpoints here. The
  /// two quantities overlap and do not identify who wrote the other files.
  static func usedChange(_ report:ObjectMap) -> Int? {
    guard report["state"] as? String == "reported", report["partial"] as? Bool == false,
          let history = report["history"] as? [ObjectMap], history.count >= 2,
          let first = history.dropLast().last, let last = history.last, last["sameScope"] as? Bool != false,
          let from = first["at"] as? Int, let until = last["at"] as? Int, from > 0, until > from,
          report["baselineAt"] as? Int == from, report["at"] as? Int == until,
          let before = first["usedBytes"] as? Int, before >= 0,
          let after = last["usedBytes"] as? Int, after >= 0, report["usedBytes"] as? Int == after,
          let previous = first["allocatedBytes"] as? Int, previous >= 0,
          let current = last["allocatedBytes"] as? Int, current >= 0,
          report["allocatedBytes"] as? Int == current,
          report["growthBytes"] as? Int == current - previous else { return nil }
    return after - before
  }

  /// Rank the measured increase, independent of current folder size or net
  /// change. A cleanup in a different tool can outweigh this increase.
  static func largestIncrease(_ report:ObjectMap) -> ObjectMap? {
    guard report["state"] as? String == "reported", report["partial"] as? Bool == false,
          let start = report["baselineAt"] as? Int, let end = report["at"] as? Int,
          start > 0, end > start, report["growthBytes"] is Int,
          let rows = report["rows"] as? [ObjectMap] else { return nil }
    var amount = 0
    var winner:String?
    for row in rows {
      guard row["state"] as? String == "reported", let label = row["label"] as? String,
            let change = row["growthBytes"] as? Int, change > amount,
            let size = row["allocatedBytes"] as? Int, size >= change else { continue }
      amount = change
      winner = label
    }
    guard let winner else { return nil }
    return ["label":winner,"growthBytes":amount,"baselineAt":start,"at":end]
  }

  static var file:URL { support.appendingPathComponent("storage-footprint.json") }

  /// An allowlist only. Do not infer ownership from arbitrary filenames,
  /// repositories, generic package caches or a file's modification time.
  static var roots: [Root] {
    var result = [Root(label:"AgentMeter",category:"Monitoring data",url:support)]
    func add(_ name:String, _ kind:String, _ relative:String) {
      result.append(Root(label:name, category:kind, url:home.appendingPathComponent(relative)))
    }
    add("Ollama","Models",".ollama/models")
    add("LM Studio","Models",".lmstudio/models")
    add("Hugging Face","Model cache",".cache/huggingface/hub")
    add("Codex sessions","Session history",".codex/sessions")
    add("Codex archive","Session history",".codex/archived_sessions")
    add("Codex logs","Logs",".codex/log")
    add("Codex worktrees","Worktrees",".codex/worktrees")
    add("Claude Code","Session history",".claude/projects")
    add("Claude file history","File history",".claude/file-history")
    add("Claude debug logs","Logs",".claude/debug")
    add("Claude versions","Tool versions",".local/share/claude/versions")
    add("Antigravity","App data",".gemini/antigravity")
    add("Antigravity CLI","Session history",".gemini/antigravity-cli/conversations")
    add("Gemini CLI","App data",".gemini/tmp")
    add("Grok","Session history",".grok/sessions")
    add("AgentMeter feeds","Usage logs",".agentmeter/feeds")
    #if os(macOS)
    let appSupport = "Library/Application Support"
    let cache = "Library/Caches"
    #elseif os(Windows)
    let appSupport = "AppData/Roaming"
    let cache = "AppData/Local"
    #else
    let appSupport = ".config"
    let cache = ".cache"
    #endif
    for name in ["Codex","Claude","LM Studio","Antigravity","Cursor"] {
      add(name + " desktop","App data",appSupport + "/" + name)
    }
    #if os(macOS)
    add("Codex cache","App cache",cache + "/com.openai.codex")
    add("Claude cache","App cache",cache + "/com.anthropic.claudefordesktop")
    add("Ollama cache","App cache",cache + "/com.electron.ollama")
    #else
    for name in ["Codex","Claude","Ollama"] { add(name + " cache","App cache",cache + "/" + name + "/Cache") }
    #endif
    return result
  }

  /// Read just the identity of the home directory. Skip every descendant.
  static func volume(_ base:URL) -> UInt64? {
    guard let path = try? StorageFolderPath.normalized(base.path) else { return nil }
    var id: UInt64 = 0, outcome = AMStorageScan()
    am_storage_walk(path,300,256,1,&id,{ ptr, entry in
      guard let ptr, let entry else { return -1 }
      if entry.pointee.depth < 0 { return 1 }
      if entry.pointee.depth == 0 { ptr.assumingMemoryBound(to:UInt64.self).pointee = entry.pointee.volume }
      return 0
    }, &outcome)
    return id == 0 ? nil : id
  }

  static func scan(_ roots:[Root], now:Int, prior:Record?, budgetMS:Int = 10000,
                   entryLimit:Int = 250000) throws -> Record {
    let start = ProcessInfo.processInfo.systemUptime
    let walker = StorageFolderWalk(budgetMS:budgetMS,entryLimit:entryLimit)
    var record = Record(at:now)
    let baseline = prior.flatMap { $0.valid && $0.at < now ? $0.baseline : nil }
    let retainedBaseline = baseline != nil ? prior?.retainedBaseline : nil
    var absent = [String]()
    guard let volume = volume(home) else { throw EngineFailure("Home volume is unavailable for measurement.",2) }
    record.volume = volume
    var v = AMStorageVolume()
    if !StorageDevices.isolated, am_storage_volume(home.path,&v) == AM_STORAGE_REPORTED {
      record.captureCapacity(v)
    }
    for root in roots {
      let r = try walker.measure(root.url.path,retained:StorageRetained.Scope.known(root.label))
      guard r.state != "missing" else { absent.append(root.label); continue }
      let same = r.volume == volume
      let logical = same ? r.observedUniqueLogicalBytes : nil
      let allocated = same ? r.observedUniqueAllocatedBytes : nil
      let complete = !r.partial && same && allocated != nil
      var growth: Int?
      if complete, let current = allocated, let previous = baseline?[root.label] {
        growth = current - previous
      }
      let state = complete ? "reported" : r.volume != nil && !same ? "other-volume" :
        r.state == "ready" ? "partial" : r.state
      var retained = same && r.retained?.valid == true ? r.retained : nil
      if complete { retained?.compare(retainedBaseline?[root.label]) }
      record.rows.append(.init(label:root.label,category:root.category,state:state,files:r.files,
        logical:logical,allocated:allocated,growth:growth,skippedLinks:r.symlinks,
        shared:r.hardLinks+r.sharedWithEarlier,placeholders:r.placeholders,retained:retained))
      if !complete { record.partial = true }
    }
    // An empty, completed scan is genuine zero in this scope. Failed reads
    // or a timeout before the first file provide no such information.
    record.logical = record.rows.isEmpty ? 0 : measuredSum(record.rows.map(\.logical))
    record.allocated = record.rows.isEmpty ? 0 : measuredSum(record.rows.map(\.allocated))
    if record.allocated == nil { record.partial = true }
    if let old = prior, old.at <= now, old.valid {
      var points = old.history ?? []
      if let point = old.point, point.at < now { points.append(point) }
      record.history = Array(points.suffix(366))
      if let before = points.last, let after = record.point,
         StorageBalance.history(points + [after]).last?["sameScope"] as? Bool != false {
        record.growth = after.allocated - before.allocated
        record.comparedAt = before.at
      }
    }
    if record.partial {
      if record.history?.last != nil {
        record.carriedAllocations = baseline
        record.carriedRetained = retainedBaseline
      }
    } else { record.absent = absent }
    if record.comparedAt == nil {
      for i in record.rows.indices { record.rows[i].growth = nil }
    }
    record.rows.sort {
      if $0.allocated != $1.allocated { return ($0.allocated ?? -1) > ($1.allocated ?? -1) }
      return $0.label < $1.label
    }
    record.durationMs = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
    return record
  }

  static func report(now:Int,period:Range<Int>? = nil) -> ObjectMap {
    var result = saved(now:now,period:period)
    result["schedule"] = StorageSchedule.status(.footprint,latest:result["at"] as? Int)
    return result
  }

  private static func saved(now:Int,period:Range<Int>?) -> ObjectMap {
    do {
      if let value = try StorageFile.read(Record.self,from:file), value.valid { return value.render(now:now,period:period) }
      if !fm.fileExists(atPath:file.path) {
        return ["schema":1,"state":"not-scanned","partial":true,"rows":[ObjectMap](),
                "note":"Choose Measure AI data to scan known local tool folders by metadata."]
      }
    } catch {}
    return ["schema":1,"state":"unavailable","partial":true,"rows":[ObjectMap](),
            "note":"Saved AI allocation readings are unavailable."]
  }

  static func action(_ args:[String], now:Int) throws -> ObjectMap {
    var options = args
    if let i = options.firstIndex(of:"--json") { options.remove(at:i) }
    if options.isEmpty { return report(now:now) }
    guard options == ["scan"] else { throw EngineFailure(StorageCommand.help) }
    try IndexDatabase.ensureDirectory(support)
    return try IndexLease.withLock(file) {
      let previous = try StorageFile.read(Record.self,from:file)
      guard previous?.valid != false else { throw EngineFailure("Saved AI allocation readings are unavailable.",2) }
      let value = try scan(roots,now:now,prior:previous?.valid == true ? previous : nil)
      try StorageFile.write(value,to:file)
      var result = value.render(now:now)
      result["schedule"] = StorageSchedule.status(.footprint,latest:now)
      return result
    }
  }
}
