import Foundation

/// A local query that touches only the requested archive interval. Independent
/// of drive history, weekly thresholds, provider logs and directory walks.
enum StorageWriterReport {
  static let help = """
    agentmeter storage writers [--since 24h|7d|30d|90d|DATE|UNIX] [--until DATE|UNIX]
      [--by chain|run|category|tool|provider|folder|session|job] [--limit 1..100]
      [--filter-by GROUP --filter KEY] [--bucket hour|day] [--timezone ZONE]
      [--whole-samples] [--labels] [--compact] [--json | --csv]
    Rank writes (Windows process transfers) by observed launch chain or build run.
    --whole-samples excludes readings starting before the opening boundary.
    The denominator for coverage remains the entire selected interval.
    Use a row's key with --filter-by and --filter to follow that group in a second query.
    Example: storage writers --by run --filter-by chain --filter KEY --since 24h
    Names stay masked by default. CSV omits names and paths. Old totals, short-lived
    tools and unidentified parent chains can leave some AI bytes outside the ranking.
    """

  struct Selection {
    let group:StorageGroup
    let filterBy:StorageGroup?
    let filter:String?
    let range:StorageRange
    let csv:Bool
    let wholeSamples:Bool
    init(_ args:[String],now:Int) throws {
      var other = [String](), settings = [String:String]()
      var it = args.makeIterator()
      while let arg = it.next() {
        if arg == "--whole-samples" {
          guard settings[arg] == nil else { throw EngineFailure(help) }
          settings[arg] = ""
        } else if ["--by","--filter-by","--filter"].contains(arg) {
          guard settings[arg] == nil, let value = it.next(), !value.hasPrefix("-") else { throw EngineFailure(help) }
          settings[arg] = value
        } else { other.append(arg) }
      }
      guard let g = StorageGroup(rawValue:settings["--by"] ?? "chain") else { throw EngineFailure(help) }
      group = g
      wholeSamples = settings["--whole-samples"] != nil
      filter = settings["--filter"]
      filterBy = settings["--filter-by"].flatMap(StorageGroup.init(rawValue:))
      guard (filter == nil) == (settings["--filter-by"] == nil) else { throw EngineFailure(help) }
      if let filter, !StorageWork.Identity.token(filter) || filterBy == nil { throw EngineFailure(help) }
      range = try StorageRange(other,now:now)
      csv = range.csv
    }
  }

  private struct Amount {
    var write:Int?, direct:Int?, child:Int?, read:Int?
    var samples = 0
    var first:Int?, last:Int?
    var peak:Double?, peakAt:Int?
    var lead:StorageWork.Identity?
    var mixedPaths = false, mixedProviders = false, mixedCategories = false
    mutating func add(_ item:StorageWork, identity:Bool = false) throws {
      write = try StorageTotals.sum(write,item.write)
      read = try StorageTotals.sum(read,item.read)
      if item.id.child { child = try StorageTotals.sum(child,item.write) }
      else { direct = try StorageTotals.sum(direct,item.write) }
      first = min(first ?? item.first,item.first)
      last = max(last ?? item.last,item.last)
      if identity {
        if let lead {
          mixedPaths = mixedPaths || lead.chain != item.id.chain
          mixedProviders = mixedProviders || lead.provider != item.id.provider
          if !mixedCategories && (lead.child != item.id.child || lead.chain.last != item.id.chain.last) {
            mixedCategories = StorageGroup.category.parts(lead) != StorageGroup.category.parts(item.id)
          }
        } else { lead = item.id }
      }
      if item.peak > (peak ?? -1) { peak = item.peak; peakAt = item.peakAt }
      samples += item.count
    }
    var role:String { child == nil ? "direct" : direct == nil ? "child" : "mixed" }
    var json:ObjectMap {
      ["writeBytes":write as Any? ?? NSNull(),"directWriteBytes":direct as Any? ?? NSNull(),
       "childWriteBytes":child as Any? ?? NSNull(),"readBytes":read as Any? ?? NSNull(),
       "samples":samples,"firstAt":first as Any? ?? NSNull(),"lastAt":last as Any? ?? NSNull(),
       "peakWriteBps":peak as Any? ?? NSNull(),"peakAt":peakAt as Any? ?? NSNull()]
    }
  }

  /// The ranking and distinct-run counters have independent bounds. Reading
  /// past either limit can still update the selected and measured totals.
  private struct GroupAmount {
    var bytes = Amount()
    var runs = Set<String>()
    var limited = false
    mutating func add(_ item:StorageWork, total:inout Int, capped:inout Bool) throws {
      try bytes.add(item,identity:true)
      guard item.id.child else { return }
      if total < 131_072 {
        if runs.insert(item.id.run).inserted { total += 1 }
      } else if !runs.contains(item.id.run) {
        limited = true
        capped = true
      }
    }
  }
  private struct Bucket {
    let interval:Range<Int>
    var total = Amount()
    var host:Int?
    var measured = false
    var json:ObjectMap {
      var value = total.json
      value["from"] = interval.lowerBound
      value["until"] = interval.upperBound
      value["hostWriteBytes"] = host as Any? ?? NSNull()
      if measured && total.write == nil { value["writeBytes"] = 0 }
      return value
    }
  }

  private struct Table {
    let query:Selection
    var totals:StorageTotals
    var series:[Bucket]
    var tracked:Int?
    var selected = Amount()
    var groups = [[String]:GroupAmount]()
    var runs = Set<String>()
    var highlights = StorageWorkFindings()
    var current = 0
    var limited = false, lostPaths = false, invalid = false
    var noPaths = 0, groupRuns = 0
    var filters = [[String]:Bool]()
    init(_ options:Selection) throws {
      query = options
      totals = StorageTotals(options.range.period)
      series = options.range.compact || options.csv ? [] : try options.range.slices().map { Bucket(interval:$0) }
    }
    mutating func matches(_ id:StorageWork.Identity) throws -> Bool {
      guard let group = query.filterBy, let desired = query.filter else { return true }
      let key = group.parts(id)
      if let tested = filters[key] { return tested }
      let tested = try group.token(key) == desired
      if filters.count < 8192 { filters[key] = tested }
      return tested
    }

    mutating func record(_ load:Load) throws {
      if query.wholeSamples && !totals.containsWholeSample(load) { return }
      guard try totals.append(load) else { return }
      while current < series.count && load.t >= series[current].interval.upperBound { current += 1 }
      if current < series.count { series[current].host = try StorageTotals.sum(series[current].host,load.diskWrite) }
      guard let items = StorageWork.checked(load) else {
        if load.storage?.work == nil { noPaths += 1 } else { invalid = true }
        return
      }
      // checked() already bounded the sum by this minute's measured total.
      let bytes = items.reduce(0) { $0 + $1.write }
      if load.written != nil {
        tracked = try StorageTotals.sum(tracked,bytes)
        if current < series.count, load.written == bytes { series[current].measured = true }
      }
      if load.storage?.workLimited == true { lostPaths = true }
      for item in items where try matches(item.id) {
        try selected.add(item)
        if !query.csv { highlights.add(item) }
        if current < series.count { try series[current].total.add(item) }
        if item.id.child {
          if runs.count < 65_536 { runs.insert(item.id.run) }
          else if !runs.contains(item.id.run) { limited = true }
        }
        let group = query.group.parts(item.id)
        if groups.count >= 8192 && groups[group] == nil { limited = true; continue }
        try groups[group,default:GroupAmount()].add(item,total:&groupRuns,capped:&limited)
      }
    }

    func rendered(now:Int) throws -> ObjectMap {
      let order = groups.sorted { a,b in
        let x = a.value.bytes.write ?? 0, y = b.value.bytes.write ?? 0
        return x != y ? x > y : a.key.lexicographicallyPrecedes(b.key)
      }
      let combined = totals.written
      let rest = combined.map { max(0,$0-(tracked ?? 0)) }
      let visible = selected.write ?? (tracked == nil ? nil : 0)
      let missing = lostPaths || invalid || (rest ?? 0) > 0 || noPaths > 0 || totals.linuxInclusive
      var summary = totals.json
      summary["trackedWriteBytes"] = tracked as Any? ?? NSNull()
      summary["unlinkedWriteBytes"] = rest as Any? ?? NSNull()
      summary["selectedWriteBytes"] = visible as Any? ?? NSNull()
      summary["selectedDirectWriteBytes"] = selected.direct as Any? ?? NSNull()
      summary["selectedChildWriteBytes"] = selected.child as Any? ?? NSNull()
      summary["runs"] = runs.count
      summary["legacySamples"] = noPaths
      summary["partial"] = totals.partial || missing || limited
      summary["breakdownPartial"] = missing || limited
      if !totals.linuxInclusive, let combined, combined > 0, let tracked {
        summary["breakdownPct"] = 100 * Double(tracked) / Double(combined)
      } else { summary["breakdownPct"] = NSNull() }
      var labels = StorageWriterLabels(query.range.labels)
      var rows = [ObjectMap]()
      for (key,entry) in order.prefix(query.range.limit) {
        let amount = entry.bytes
        guard let id = amount.lead else { continue }
        var item = amount.json
        item["key"] = try query.group.token(key)
        item["title"] = labels.title(query.group,id)
        item["runs"] = entry.runs.count
        item["runsLimited"] = entry.limited
        item["role"] = amount.role
        let category = amount.mixedCategories ? "Mixed tools" : StorageGroup.category.parts(id)[0]
        let provider = amount.mixedProviders ? "Multiple clients" : labels.provider(id)
        item["category"] = category
        item["provider"] = provider
        item["chain"] = amount.mixedPaths ? [] : id.chain.map { labels.tool($0) }
        let launcher = labels.tool(id.chain[id.anchor])
        let role = amount.role == "direct" ? "Direct" : amount.role == "child" ? "Child" : "Direct + child"
        item["subtitle"] = [provider,role,category].joined(separator:" · ")
        if !totals.linuxInclusive, let selectedBytes = selected.write, selectedBytes > 0 {
          item["sharePct"] = 100 * Double(amount.write ?? 0) / Double(selectedBytes)
        } else { item["sharePct"] = NSNull() }
        let evidence:String
        switch query.group {
        case .folder: evidence = id.folder == nil ? "No matching opted-in working directory." :
          "Same opted-in working directory at both samples. File destinations are unknown."
        case .session: evidence = id.session == nil ? "No unique session-to-process match." :
          "One active provider session matched the process lifetime at both samples."
        case .job: evidence = id.job == nil ? "No matching provider job." :
          "A provider terminal job matched this child and its AI owner at both samples."
        case .run:
          evidence = id.child ? "Observed \(launcher) lifetime and its linked tools. Includes each writer's own bytes once."
            : "Direct client process with a stable start identity."
        default:
          evidence = amount.role == "direct" ? "Same AI process lifetime at both samples." :
            "OS process lifetimes and parent links matched at both samples. Activity at the same time alone does not qualify."
        }
        item["evidence"] = evidence
        rows.append(item)
      }
      var notes = [String]()
      if totals.samples == 0 { notes.append("No measurements in this range.") }
      if noPaths > 0 { notes.append("Some older samples recorded totals without launch paths. Their bytes remain unlinked.") }
      if invalid { notes.append("Inconsistent writer detail was excluded.") }
      if missing || totals.missing > 0 || totals.partial {
        notes.append("Only observed deltas are included. Short-lived tools, changing parents and gaps can leave activity unmeasured.")
      }
      if totals.directOnly { notes.append("Child tracking was disabled during part of this range.") }
      if limited || lostPaths { notes.append("The detail limit was reached. Some launch chains or runs are missing.") }
      if StorageEvidence.kind == "transfer" {
        notes.append("Windows process transfers include network and device I/O. Use a foreground disk check for verified disk requests.")
      } else {
        notes.append("Process bytes and disk counters have different scopes. A process link cannot establish SSD wear.")
      }
      #if os(Linux)
      if totals.linuxInclusive { notes.append("Earlier Linux process totals can include completed children more than once.") }
      #endif
      let findings = try highlights.render(labels:query.range.labels,total:totals.linuxInclusive ? nil : visible)
      var result:ObjectMap = [
        "schema":1,"kind":"storage-writers","source":"archive","from":totals.range.lowerBound,
        "until":totals.range.upperBound,"asOf":now,"by":query.group.rawValue,
        "ioKind":StorageEvidence.kind,"bucket":query.range.hourly ? "hour" : "day",
        "timeZone":query.range.calendar.timeZone.identifier,"summary":summary,"matches":groups.count,
        "limited":limited || rows.count < groups.count || lostPaths,"rows":rows,
        "notes":notes,"findings":findings
      ]
      if totals.linuxInclusive { ArchiveProcessIO.markInclusive(&result) }
      if query.wholeSamples { result["wholeSamples"] = true }
      if !query.range.compact { result["series"] = series.map(\.json) }
      if let group = query.filterBy { result["filterBy"] = group.rawValue }
      return result
    }
  }

  static func read(_ args:[String],now:Int) throws -> ObjectMap {
    let options = try Selection(args,now:now)
    var table = try Table(options)
    if fm.fileExists(atPath:Archive.file.path) {
      do {
        let db = try Archive(resolveSessions:false)
        let period = options.range.period
        try db.withSnapshot {
          try db.visitLoads(period.lowerBound,period.upperBound,storage:.work) { try table.record($0) }
        }
      } catch let failure as EngineFailure { throw failure }
      catch { throw EngineFailure("Writer history unavailable. Check the local index.",2) }
    }
    let result = try table.rendered(now:now)
    if !options.csv { return result }
    return ["csv":csv(result)]
  }

  static func csv(_ result:ObjectMap,context:AnalyticsExport.Context = .init()) -> String {
    // The numeric export deliberately omits even opted-in process names and
    // folder titles. Only an opaque group key and fixed roles remain.
    let columns = ["key","role","writeBytes","directWriteBytes","childWriteBytes","readBytes","samples",
                   "runs","sharePct","firstAt","lastAt","peakWriteBps","peakAt"]
    let rows = (result["rows"] as? [ObjectMap] ?? []).map { row in
      let values = columns.map { key -> String in
        if key == "key", let value = row[key] as? String, StorageWork.Identity.token(value) { return value }
        if key == "role", let value = row[key] as? String, ["direct","child","mixed"].contains(value) { return value }
        guard let number = row[key] as? NSNumber, number.doubleValue.isFinite else { return "" }
        return number.stringValue
      }
      return (context.values + values).joined(separator:",")
    }
    return ([(context.headings + columns).joined(separator:",")] + rows).joined(separator:"\r\n")+"\r\n"
  }

  static func text(_ result:ObjectMap) -> String? {
    guard result["kind"] as? String == "storage-writers", let summary = result["summary"] as? ObjectMap else { return nil }
    let kind = result["ioKind"] as? String == "transfer" ? "AI transfers" : "AI process writes"
    var lines = ["\(kind) \(bytes(summary["aiWriteBytes"] as? Int)) · Direct \(bytes(summary["directWriteBytes"] as? Int)) · Children \(bytes(summary["childWriteBytes"] as? Int))",
                 "Selected \(bytes(summary["selectedWriteBytes"] as? Int)) · Unlinked \(bytes(summary["unlinkedWriteBytes"] as? Int))"]
    for item in result["rows"] as? [ObjectMap] ?? [] {
      let title = item["title"] as? String ?? "Writer"
      let key = item["key"] as? String ?? ""
      let count = item["runs"] as? Int ?? 0
      let detail = count == 0 ? "" : (count == 1 ? " · 1 run" : " · \(count) runs")
      lines.append("\(bytes(item["writeBytes"] as? Int)) · \(title)\(detail) · \(key)")
    }
    return (lines + (result["notes"] as? [String] ?? [])).joined(separator:"\n")
  }
}
