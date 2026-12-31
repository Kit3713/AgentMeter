import Foundation

/// A report reads the minute archive once, never sampling processes or
/// traversing user folders. Date selections include a reading at its end
/// timestamp, the same convention used by disk --since and resource history.
struct StorageRange {
  let period: Range<Int>
  let week: Range<Int>
  let calendar: Calendar
  let hourly: Bool
  let labels: Bool
  let compact: Bool
  let csv: Bool
  let limit: Int

  init(_ args: [String], now: Int) throws {
    let fail = EngineFailure(StorageCommand.help)
    guard (1...32_503_680_000).contains(now) else { throw fail }
    var flags = Set<String>(), values = [String:String]()
    var it = args.makeIterator()
    while let arg = it.next() {
      guard flags.insert(arg).inserted else { throw fail }
      switch arg {
      case "--json","--labels","--compact","--csv": continue
      case "--since","--until","--limit","--timezone","--bucket":
        guard let next = it.next(), !next.isEmpty, !next.hasPrefix("--") else { throw fail }
        values[arg] = next
      default: throw fail
      }
    }
    guard !flags.contains("--csv") || (!flags.contains("--json") && !flags.contains("--compact")),
          let n = Int(values["--limit"] ?? "12"), (1...100).contains(n) else { throw fail }
    limit = n
    labels = flags.contains("--labels") && !StorageDisclosure.remote
    compact = flags.contains("--compact")
    csv = flags.contains("--csv")
    var cal = Calendar(identifier:.gregorian)
    if let id = values["--timezone"] {
      guard let zone = TimeZone(identifier:id) else { throw fail }
      cal.timeZone = zone
    }
    calendar = cal
    let since = values["--since"] ?? "7d"
    let until = values["--until"] ?? (since == "yesterday" ? "today" : nil)
    func time(_ s: String) -> Int? {
      if s == "7d" { return now + 1 - 604800 }
      if !s.isEmpty, s.utf8.allSatisfy({ (48...57).contains($0) }) { return Int(s) }
      return Report.moment(s,now,timeZone:cal.timeZone)
    }
    guard let start = time(since), let end = until.map(time) ?? (now+1),
          start >= 0, end > start, end <= now+1, end-start <= 366*86400 else { throw fail }
    period = start..<end
    week = max(0,now+1-604800)..<(now+1)
    switch values["--bucket"] {
    case "hour": guard end-start <= 31*86400 else { throw fail }; hourly = true
    case "day": hourly = false
    case nil: hourly = end-start <= 2*86400
    default: throw fail
    }
  }

  func slices() throws -> [Range<Int>] {
    var start = period.lowerBound, parts = [Range<Int>]()
    while start < period.upperBound {
      let date = Date(timeIntervalSince1970:Double(start))
      guard let next = calendar.dateInterval(of:hourly ? .hour : .day,for:date)?.end,
            let t = Int(exactly:next.timeIntervalSince1970), t > start, parts.count < 800 else {
        throw EngineFailure("Unable to resolve the storage period.",2)
      }
      let end = min(t,period.upperBound)
      parts.append(start..<end)
      start = end
    }
    return parts
  }
}

struct StorageSpan {
  static let tolerance = 1.05
  /// A truncated end timestamp can hide part of a second. The same error
  /// cannot recur independently on every adjacent interval. Track the
  /// earliest possible end offset after fitting each accepted duration.
  struct Timeline {
    private var last:Int?
    private var offset = 0.0
    mutating func accept(end:Int,seconds:Double) -> Bool {
      if let last {
        guard end > last else { return false }
        let next = max(0,offset + seconds - Double(end-last))
        guard next <= StorageSpan.tolerance + 1e-9 else { return false }
        offset = next
      }
      last = end
      return true
    }
  }
  private var seconds = 0.0
  private var end = 0
  var count: Int { Int(seconds.rounded()) }
  mutating func observe(_ duration:Double, through t:Int, in range:Range<Int>) {
    guard duration > 0, duration.isFinite else { return }
    let stop = t+1
    // Preserve subsecond durations until the final rounding. Sample end
    // stamps use integral seconds, so clipping every 60.5 s poll at a 60 s
    // timestamp boundary would report artificial holes. Bound the running
    // total by the actual extent of this window.
    let span = Double(max(0,stop - max(end,range.lowerBound)))
    let aligned = end > 0 && abs(span - duration) <= Self.tolerance ? duration : min(duration,span)
    seconds = min(Double(range.count),seconds + aligned)
    end = max(end,stop)
  }
}

struct StorageTotals {
  let range: Range<Int>
  var host = StorageSpan(), app = StorageSpan(), matched = StorageSpan()
  var samples = 0, incomplete = 0, legacy = 0, mismatches = 0, missing = 0
  var lostProcessEndpoints:Int?, lostChildEndpoints:Int?
  var endpointCoveragePartial = false
  private(set) var surveyGap = false
  var directOnly = false, trimmed = false, capacityChanged = false
  var linuxInclusive = false
  var hostWrite: Int?, hostRead: Int?, written: Int?, read: Int?
  var direct: Int?, children: Int?, monitor: Int?
  var pairedWrites: Int?, pairedHost: Int?
  var peak: Double?, peakAt: Int?, first: Int?, last: Int?
  var firstSpace: Int?, lastSpace: Int?, spaceStart: Int?, spaceEnd: Int?, driveSize: Int?
  private var timeline = StorageSpan.Timeline()
  init(_ range:Range<Int>) { self.range = range }

  // End timestamps are integral seconds. Keep the full coverage denominator
  // even when an opening sample straddles the first inventory or drive check.
  func containsWholeSample(_ load:Load) -> Bool {
    range.contains(load.t) && load.seconds <= Double(load.t - range.lowerBound + 1)
  }

  static func sum(_ a: Int?, _ b: Int?) throws -> Int? {
    guard let b, b >= 0 else { return a }
    let (result,overflow) = (a ?? 0).addingReportingOverflow(b)
    guard !overflow else { throw EngineFailure("Storage byte total is too large. Narrow the date range.",2) }
    return result
  }

  mutating func append(_ l: Load) throws -> Bool {
    guard range.contains(l.t), l.t > 0, (0.1...160).contains(l.seconds) else {
      incomplete += 1
      return false
    }
    let extra = l.storage
    // A copied Windows archive can contain transfer counters on a host
    // measuring storage I/O (or vice versa). Never merge these byte totals.
    guard extra == nil || extra?.basis == StorageEvidence.kind else {
      mismatches += 1
      return false
    }
    let diskTime = l.storageSeconds(\.diskWrite) ?? 0
    let processTime = l.storageSeconds(\.written) ?? 0
    guard l.diskWrite == nil || diskTime > 0,
          l.written == nil || processTime > 0 else { incomplete += 1; return false }
    // An overlapping capture can come from another collector or a backwards
    // clock adjustment. Only a usable row may advance the accepted timeline.
    guard timeline.accept(end:l.t,seconds:l.seconds) else {
      incomplete += 1
      return false
    }
    if l.processScopeComplete == false || extra?.endpointCoveragePartial == true {
      surveyGap = true
      endpointCoveragePartial = true
    }
    if ArchiveProcessIO.inclusive(l) { linuxInclusive = true }
    samples += 1
    if first == nil { first = l.t }
    last = l.t
    hostRead = try Self.sum(hostRead,l.diskRead)
    hostWrite = try Self.sum(hostWrite,l.diskWrite)
    monitor = try Self.sum(monitor,l.monitorWrites)
    written = try Self.sum(written,l.written)
    read = try Self.sum(read,l.read)
    direct = try Self.sum(direct,l.direct)
    children = try Self.sum(children,l.children)

    if let e = extra {
      if let free = e.available, free >= 0, let total = e.capacity, total > 0, free <= total {
        if let size = driveSize, size != total { capacityChanged = true }
        if firstSpace == nil { firstSpace = free; spaceStart = l.t; driveSize = total }
        lastSpace = free
        spaceEnd = l.t
      }
      trimmed = trimmed || e.truncated
      directOnly = directOnly || e.directOnly
      // Up to 120 polls can each lose 8192 prior lifetimes and observe
      // 8192 different unpaired lifetimes. Bound malformed archive counts.
      let gaps = min(max(0,e.missing),2_000_000)
      missing += gaps
      if let losses = e.lostProcessEndpoints, (0...gaps).contains(losses),
         e.lostChildEndpoints.map({ (0...losses).contains($0) }) ?? true {
        lostProcessEndpoints = try Self.sum(lostProcessEndpoints,losses)
        lostChildEndpoints = try Self.sum(lostChildEndpoints,e.lostChildEndpoints)
        if !e.directOnly && e.lostChildEndpoints == nil { endpointCoveragePartial = true }
      } else { endpointCoveragePartial = true }
      if e.endpointCoveragePartial == true { endpointCoveragePartial = true }
    } else {
      legacy += 1
      endpointCoveragePartial = true
    }
    host.observe(StorageTiming.visible(l,\.host,seconds:diskTime,in:range),through:l.t,in:range)
    app.observe(StorageTiming.visible(l,\.observed,seconds:processTime,in:range),through:l.t,in:range)
    if diskTime + 0.001 < l.seconds || processTime + 0.001 < l.seconds ||
       extra?.endpointCoveragePartial == true { incomplete += 1 }
    if let n = l.written, n >= 0, processTime > 0 {
      let speed = extra?.peak ?? (Double(n) / processTime)
      if speed >= 0, speed.isFinite, speed > (peak ?? -1) {
        peak = speed
        peakAt = extra?.peakAt ?? l.t
      }
    }
    // Legacy rows contain only totals for a recorded window. Label that
    // coarser alignment separately. New rows carry coincident subtotals.
    let both = extra?.matched ?? min(processTime,diskTime)
    if StorageEvidence.kind == "storage", both > 0, extra?.usableMatch != false,
       l.processScopeComplete != false || extra?.matchedExcludesGaps == true,
       both <= min(processTime,diskTime) + 0.001,
       let numerator = extra == nil ? l.written : extra?.matchedProcess,
       let denominator = extra == nil ? l.diskWrite : extra?.matchedHost,
       numerator >= 0, numerator <= (l.written ?? -1),
       denominator >= 0, denominator <= (l.diskWrite ?? -1) {
      matched.observe(StorageTiming.visible(l,\.matched,seconds:both,in:range),through:l.t,in:range)
      pairedWrites = try Self.sum(pairedWrites,numerator)
      pairedHost = try Self.sum(pairedHost,denominator)
    }
    return true
  }

  var partial: Bool {
    incomplete > 0 || missing > 0 || surveyGap || directOnly || mismatches > 0 || linuxInclusive ||
      host.count < range.count || app.count < range.count
  }
  var comparison: String {
    guard StorageEvidence.kind == "storage" else { return "transfers" }
    if linuxInclusive { return "inclusive-children" }
    guard mismatches == 0, matched.count > 0, let disk = pairedHost, let process = pairedWrites else { return "unavailable" }
    if process > disk { return "different-scopes" }
    if disk == 0 { return "no-host-writes" }
    if process == 0 && (missing > 0 || surveyGap) { return "unavailable" }
    return legacy > 0 ? "legacy-window" : "matched-intervals"
  }
  var ratio:Double? {
    guard !linuxInclusive, let bytes = pairedWrites, let disk = pairedHost, disk > 0, bytes <= disk, mismatches == 0,
          matched.count > 0, bytes > 0 || (missing == 0 && !surveyGap) else { return nil }
    return 100 * Double(bytes) / Double(disk)
  }
  var spaceChange: Int? {
    guard !capacityChanged, let a = firstSpace, let b = lastSpace, spaceStart != spaceEnd else { return nil }
    return a-b
  }
  var indirect:Double? {
    guard !directOnly, !linuxInclusive, mismatches == 0, let n = written, n > 0, let d = direct,
          let c = children, d <= n, c == n - d, c > 0 || (missing == 0 && !surveyGap) else { return nil }
    return 100 * Double(c) / Double(n)
  }

  var json: ObjectMap {
    func value(_ n: Any?) -> Any { n ?? NSNull() }
    var d:ObjectMap = [
      "from":range.lowerBound,"until":range.upperBound,"samples":samples,
      "measuredSeconds":host.count,"observerSeconds":app.count,"matchedSeconds":matched.count,
      "coveragePct":100 * Double(host.count) / Double(range.count),
      "observerCoveragePct":100 * Double(app.count) / Double(range.count),
      "gapSeconds":max(0,range.count-host.count),"partial":partial,
      "hostWriteBytes":value(hostWrite),"hostReadBytes":value(hostRead),
      "aiWriteBytes":value(written),"aiReadBytes":value(read),
      "directWriteBytes":value(direct),"childWriteBytes":value(children),
      "monitorWriteBytes":value(monitor),"peakWriteBps":value(peak),"peakAt":value(peakAt)
    ]
    d["firstSample"] = value(first)
    d["lastSample"] = value(last)
    d["comparison"] = comparison
    d["matchedHostWriteBytes"] = value(pairedHost)
    d["matchedAIWriteBytes"] = value(pairedWrites)
    d["aiSharePct"] = value(ratio)
    d["indirectPct"] = value(indirect)
    if ratio != nil, let a = pairedHost, let b = pairedWrites { d["otherWriteBytes"] = a-b }
    else { d["otherWriteBytes"] = NSNull() }
    d["startAvailableBytes"] = value(firstSpace)
    d["endAvailableBytes"] = value(lastSpace)
    d["spaceChangeBytes"] = value(spaceChange)
    d["capacityFrom"] = value(spaceStart)
    d["capacityUntil"] = value(spaceEnd)
    d["legacySamples"] = legacy
    d["directOnly"] = directOnly
    d["missingProcessSamples"] = missing
    d["lostProcessEndpoints"] = value(lostProcessEndpoints)
    d["lostChildEndpoints"] = value(lostChildEndpoints)
    d["endpointCoveragePartial"] = value(samples > 0 ? endpointCoveragePartial : nil)
    d["writersTruncated"] = trimmed
    return d
  }
}


/// Join drive deltas to complete, contemporaneous machine observations. A
/// drive counter is per controller, whereas process counters are host-wide.
/// An imported report may have come from a different host.
private struct StorageIntervals {
  private var indices = [Int:Int]()
  private var totals = [StorageTotals]()
  var ranges: [Range<Int>] { totals.map(\.range) }

  init(_ document:ObjectMap, now:Int) {
    guard let rows = document["devices"] as? [ObjectMap] else { return }
    for (index,row) in rows.enumerated() {
      guard row["origin"] as? String == "native",
            let delta = row["change"] as? ObjectMap, let state = delta["state"] as? String,
            state == "measured" || state == "historical",
            let start = delta["previousAt"] as? Int, let end = row["sampledAt"] as? Int,
            start > 0, start < end, end <= now, end < Int.max, now-start <= 90*86400 else { continue }
      // A sample ending exactly at the first check predates the delta.
      let range = (start+1)..<(end+1)
      if let id = totals.firstIndex(where:{ $0.range == range }) { indices[index] = id }
      else { indices[index] = totals.count; totals.append(StorageTotals(range)) }
    }
  }

  mutating func observe(_ l:Load) throws {
    for i in totals.indices where totals[i].range.contains(l.t) {
      // Never prorate or include bytes from a minute crossing the baseline.
      if totals[i].containsWholeSample(l) {
        _ = try totals[i].append(l)
      }
    }
  }

  func render(_ document:ObjectMap) -> ObjectMap {
    guard !indices.isEmpty, var rows = document["devices"] as? [ObjectMap] else { return document }
    var result = document
    for (row,index) in indices {
      let value = totals[index]
      guard value.samples > 0, value.host.count > 0 || value.app.count > 0,
            var delta = rows[row]["change"] as? ObjectMap else { continue }
      var observed = value.json.filter { key,_ in
        ["samples","hostWriteBytes","aiWriteBytes","directWriteBytes","childWriteBytes",
         "monitorWriteBytes","measuredSeconds","observerSeconds","coveragePct",
         "observerCoveragePct","partial","firstSample","lastSample","legacySamples",
         "directOnly","missingProcessSamples","lostProcessEndpoints","lostChildEndpoints",
         "endpointCoveragePartial"].contains(key)
      }
      observed["from"] = value.range.lowerBound-1
      observed["until"] = value.range.upperBound-1
      observed["scope"] = "whole-machine"
      observed["ioKind"] = StorageEvidence.kind
      delta["observed"] = observed
      rows[row]["change"] = delta
    }
    result["devices"] = rows
    return result
  }
}

enum StorageReport {
  /// Combine overlapping ranges so several controllers and the weekly budget
  /// can share one indexed pass, even on a full 90-day archive.
  private static func merged(_ ranges:[Range<Int>]) -> [Range<Int>] {
    var result = [Range<Int>]()
    for range in ranges.sorted(by:{ $0.lowerBound < $1.lowerBound }) {
      if let last = result.last, last.upperBound >= range.lowerBound {
        result[result.count-1] = last.lowerBound..<max(last.upperBound,range.upperBound)
      } else { result.append(range) }
    }
    return result
  }

  static func withObservations(_ devices:ObjectMap, now:Int) -> ObjectMap {
    var intervals = StorageIntervals(devices,now:now)
    guard !intervals.ranges.isEmpty, fm.fileExists(atPath:Archive.file.path) else { return devices }
    do {
      let db = try Archive(resolveSessions:false)
      try db.withSnapshot {
        for span in merged(intervals.ranges) {
          try db.visitLoads(span.lowerBound,span.upperBound,storage:.totals) { try intervals.observe($0) }
        }
      }
      return intervals.render(devices)
    } catch {
      // Preserve useful device evidence if the unrelated monitor archive
      // cannot be read. Never report zero process writes in that case.
      var report = devices
      report["observationState"] = "unavailable"
      return report
    }
  }

  /// A standalone allocation request needs just one bounded totals query.
  /// The dashboard adds the same observations during its existing pass.
  static func withRiseActivity(_ footprint:ObjectMap,now:Int) -> ObjectMap {
    guard var rise = StorageRiseActivity(footprint,now:now),
          fm.fileExists(atPath:Archive.file.path) else { return footprint }
    do {
      let db = try Archive(resolveSessions:false)
      try db.withSnapshot {
        try db.visitLoads(rise.range.lowerBound,rise.range.upperBound,storage:.totals) { rise.observe($0) }
      }
      return rise.render(footprint)
    } catch { return footprint }
  }

  static func read(_ selection:StorageRange, budget:Int?, now:Int) throws -> ObjectMap {
    let range = selection.period
    var totals = StorageTotals(range)
    var week = StorageTotals(selection.week)
    let parts = selection.compact ? [] : try selection.slices()
    var series = parts.map(StorageTotals.init)
    var ranking = StorageEvidence.Ranking()
    let details = !selection.compact && !selection.csv
    let devices = details ? StorageDevices.report(now:now) : [:]
    let footprint = details ? StorageFootprint.report(now:now,period:range) : [:]
    var rise = StorageRiseActivity(footprint,now:now)
    var insights = StorageWorkFindings()
    var intervals = StorageIntervals(devices,now:now)
    var bucket = 0
    var notes = [String]()
    let archivePresent = fm.fileExists(atPath:Archive.file.path)
    if archivePresent {
      do {
        let db = try Archive(resolveSessions:false)
        try db.withSnapshot {
          let separateWeek = !selection.csv && selection.week != range
          let span = merged([range] + (separateWeek ? [selection.week] : []) + intervals.ranges)
          for interval in span {
            try db.visitLoads(interval.lowerBound,interval.upperBound,
                              storage:details ? .all : .totals,detailIn:range) { load in
              try intervals.observe(load)
              rise?.observe(load)
              if separateWeek && selection.week.contains(load.t) { _ = try week.append(load) }
              guard range.contains(load.t), try totals.append(load), !selection.compact else { return }
              while bucket < parts.count && load.t >= parts[bucket].upperBound { bucket += 1 }
              if bucket < parts.count { _ = try series[bucket].append(load) }
              guard details else { return }
              if let evidence = load.storage {
                if evidence.consistentWriters(load) {
                  for item in evidence.writers { ranking.add(item) }
                } else {
                  ranking.truncated = true
                }
              }
              if let rows = StorageWork.checked(load) {
                for item in rows { insights.add(item) }
              }
            }
          }
        }
      } catch let error as EngineFailure { throw error }
      catch { throw EngineFailure("Storage history unavailable. Check the local index.",2) }
    }
    if selection.csv { return ["series":series.map(\.json)] }
    if selection.week == range { week = totals }
    if totals.samples == 0 {
      notes.append("No readings in this period. Enable process monitoring in the dashboard or run fleet watch --history on a headless host.")
    } else if totals.partial {
      notes.append("Only observed intervals are included. Gaps, unpaired processes and short-lived tools can leave writes unmeasured.")
    }
    if totals.directOnly { notes.append("Child tracking was off for part of this period.") }
    if let count = totals.lostProcessEndpoints, count > 0 {
      let children = totals.lostChildEndpoints.map { " · \($0) from child processes" } ?? ""
      notes.append("Missing final readings · \(count) total\(children). These are included in missing process samples. A process disappeared from observation or its ID was reused before the next poll.")
    }
    if totals.endpointCoveragePartial {
      notes.append("Some readings lack consecutive process inventories. Lost endpoint counts cover only checked pairs.")
    }
    if totals.legacy > 0 {
      notes.append("Earlier samples have aggregate counters only. Their comparisons use saved windows. Writer history starts with the new collector.")
    }
    switch totals.comparison {
    case "transfers":
      notes.append("Process transfers include file, network and other device activity. A disk-write percentage is unavailable.")
    case "inclusive-children":
      notes.append("Earlier Linux process counters can include completed children again. Their write percentages are unavailable.")
    case "different-scopes":
      notes.append("Process writes exceed host writes in the matched windows. Their scopes differ, so the percentage is unavailable.")
    default:
      notes.append("The ratio compares process and host bytes over matched intervals. Cached, deferred and other-volume writes can differ. SSD wear is drive-wide.")
      if totals.missing > 0 || totals.surveyGap {
        notes.append("The ratio excludes polls with known process gaps and older windows that combine them with complete polls. Measured bytes still count toward totals. Gaps can hide activity, so a zero share is withheld.")
      }
    }
    if totals.capacityChanged { notes.append("Storage capacity changed. Space growth cannot be compared across these readings.") }
    if totals.mismatches > 0 { notes.append("Readings with a different platform counter were excluded. A combined percentage is unavailable.") }
    #if os(Linux)
    if week.linuxInclusive {
      notes.append("The last seven days include older Linux counters. Only host writes can trigger the weekly alert.")
    }
    notes.append("Linux charges writes when pages are dirtied. Cancellations and delayed writeback can change what reaches a disk.")
    #endif
    if totals.trimmed || ranking.truncated {
      notes.append("Some process groups were omitted by the ranking limit or a consistency check. Overall byte counts include all measured processes.")
    }
    func percent(_ value:Int?) -> Any {
      guard let budget, budget > 0, let value else { return NSNull() }
      return 100 * Double(value) / Double(budget)
    }
    let hostPct = percent(week.hostWrite)
    let processPct = StorageEvidence.kind == "storage" && !week.linuxInclusive ? percent(week.written) : NSNull()
    let budgetDoc:ObjectMap = [
      "weeklyBytes":budget as Any? ?? NSNull(), "days":7, "from":selection.week.lowerBound,
      "until":selection.week.upperBound, "hostBytes":week.hostWrite as Any? ?? NSNull(),
      "aiBytes":week.written as Any? ?? NSNull(), "hostPct":hostPct,"aiPct":processPct,
      "measuredSeconds":week.host.count,"observerSeconds":week.app.count,"partial":week.partial,
      "warning":(hostPct as? Double ?? 0) >= 80 || (processPct as? Double ?? 0) >= 80,
      "over":(hostPct as? Double ?? 0) >= 100 || (processPct as? Double ?? 0) >= 100
    ]
    var result:ObjectMap = [
      "schema":1,"source":"archive","from":range.lowerBound,"until":range.upperBound,
      "asOf":now,"ioSource":ResourceSource.io,"diskSource":ResourceSource.disk,"ioKind":StorageEvidence.kind,
      "comparable":totals.ratio != nil,"summary":totals.json,"budget":budgetDoc,"notes":notes,
      "bucket":selection.hourly ? "hour":"day","timeZone":selection.calendar.timeZone.identifier,
      "archivePresent":archivePresent
    ]
    if totals.linuxInclusive { ArchiveProcessIO.markInclusive(&result) }
    if !selection.compact {
      result["devices"] = intervals.render(devices)
      result["footprint"] = rise?.render(footprint) ?? footprint
      if !totals.linuxInclusive {
        result["writerFinding"] = try insights.render(labels:selection.labels,total:totals.written).first
      }
      var providers = [String:String]()
      let rows:[ObjectMap] = ranking.top(selection.limit).enumerated().map { index,item in
        if providers[item.provider] == nil { providers[item.provider] = "Source \(providers.count + 1)" }
        let knownTool = StorageDisclosure.remote && StorageTool.known(item.name)
        let knownProvider = StorageDisclosure.remote && ProcessTracker.brand(item.name) == item.provider
        let executable = knownTool ? StorageTool.base(item.name) : "Writer \(index+1)"
        return ["name":selection.labels ? item.name : executable,
                "provider":selection.labels || knownProvider ? item.provider : providers[item.provider] ?? "Unknown",
                "role":item.child ? "child":"direct", "samples":item.samples,
                "writeBytes":item.write as Any? ?? NSNull(),"readBytes":item.read as Any? ?? NSNull()]
      }
      result["writers"] = rows
      result["writerGroups"] = ranking.entries.count
      result["writersLimited"] = totals.trimmed || ranking.truncated || rows.count < ranking.entries.count
      result["series"] = series.map(\.json)
    }
    return result
  }

  static func csv(_ result:ObjectMap,context:AnalyticsExport.Context = .init(),basis:String = StorageEvidence.kind) -> String {
    let fields = ["from","until","samples","measuredSeconds","observerSeconds","matchedSeconds",
                  "hostWriteBytes","aiWriteBytes","directWriteBytes","childWriteBytes","monitorWriteBytes",
                  "matchedHostWriteBytes","matchedAIWriteBytes","aiSharePct","spaceChangeBytes","partial"]
    let values = (result["series"] as? [ObjectMap] ?? []).map { series in
      // All exported columns are numeric, booleans and a fixed source label.
      // Free-form names, paths and aliases never reach the spreadsheet.
      let row = fields.map { key -> String in
        guard let v = series[key] as? NSNumber, v.doubleValue.isFinite else { return "" }
        return isBoolean(v) ? String(v.boolValue) : v.stringValue
      }
      return (context.values + [basis] + row).joined(separator:",")
    }
    let header = (context.headings + ["ioKind"] + fields).joined(separator:",")
    return ([header] + values).joined(separator:"\r\n") + "\r\n"
  }
}
