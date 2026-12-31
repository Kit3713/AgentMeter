import Foundation

extension FleetToolQuery {
  var supportsRetainedStorage:Bool { name == .storage || name == .footprint || name == .folders }
}

extension FleetProjection {
  private var expandedStorage:Bool { inspectionFormat == .expanded }
  private var retainedStorage:Bool { includeRetainedStorage && expandedStorage && query.supportsRetainedStorage }
  // Keep the report usable by the shared Storage views, but drop local
  // enrollment IDs, locations, schedule controls, credentials, paths and
  // untrusted free-form text. Only static labels and fixed enums travel.
  private static let sample = """
    from until samples firstSample lastSample measuredSeconds observerSeconds matchedSeconds coveragePct observerCoveragePct
    gapSeconds partial hostWriteBytes hostReadBytes aiWriteBytes aiReadBytes directWriteBytes childWriteBytes monitorWriteBytes
    peakWriteBps peakAt matchedHostWriteBytes matchedAIWriteBytes aiSharePct indirectPct otherWriteBytes startAvailableBytes
    endAvailableBytes spaceChangeBytes capacityFrom capacityUntil legacySamples directOnly missingProcessSamples writersTruncated
    trackedWriteBytes unlinkedWriteBytes selectedWriteBytes selectedDirectWriteBytes selectedChildWriteBytes runs
    breakdownPartial breakdownPct
    """.replacingOccurrences(of:"\n",with:" ")
  private static let amount = "writeBytes directWriteBytes childWriteBytes readBytes samples firstAt lastAt peakWriteBps peakAt"
  private static let budgetFields = "weeklyBytes days from until hostBytes aiBytes hostPct aiPct measuredSeconds observerSeconds partial warning over"
  private static let mediaFields = "hostBytesWritten hostBytesRead powerOnHours mediaErrors unsafeShutdowns readErrorsUncorrected writeErrorsUncorrected"
  private static let statusFields = "sampledAt readings denied unavailable truncated timedOut"
  private static let categories:Set<String> = ["AI clients","Build tools","IDEs","Compilers","Linkers","Test tools",
    "Package tools","Version control","Language services","Shells","Runtimes","File tools","Bundlers","Other tools","Mixed tools"]
  private static let folderGroups:Set<String> = [".build","DerivedData","target",".git","node_modules","build",
    "dist","Pods",".gradle",".venv","__pycache__","Shared links","Other"]

  private func storageSample(_ raw:ObjectMap) -> ObjectMap {
    let endpoints = expandedStorage ? " lostProcessEndpoints lostChildEndpoints endpointCoveragePartial" : ""
    var item = fields(raw,Self.sample + endpoints)
    checkCoverage(&item)
    if let lost = item["lostProcessEndpoints"] as? Int {
      if lost < 0 || lost > (item["missingProcessSamples"] as? Int ?? -1) {
        item["lostProcessEndpoints"] = nil
        item["lostChildEndpoints"] = nil
      } else if let children = item["lostChildEndpoints"] as? Int, children < 0 || children > lost {
        item["lostChildEndpoints"] = nil
      }
    } else if item["lostChildEndpoints"] is NSNumber { item["lostChildEndpoints"] = nil }
    item["comparison"] = allowed(raw["comparison"],["transfers","different-scopes","legacy-window","matched-intervals",
                                                   "unavailable","no-host-writes","inclusive-children"])
    return item
  }

  // Allow only percentages supplied by the observer, preserving missing
  // values and measured zeroes through export, validation and cache reads.
  private func checkCoverage(_ item:inout ObjectMap) {
    for key in ["coveragePct","observerCoveragePct","aiSharePct","indirectPct","breakdownPct"] {
      if let value = item[key] as? NSNumber, !(0...100).contains(value.doubleValue) { item[key] = nil }
    }
  }

  // Preserve older reports which omit operands. When the readings are
  // supplied, a percentage must describe those very same readings.
  private func checkComparison(_ item:inout ObjectMap, basis:String) {
    func agrees(_ value:Any?,_ part:Int,_ whole:Int) -> Bool {
      guard let number = value as? NSNumber, part >= 0, whole > 0, part <= whole else { return false }
      return abs(number.doubleValue - 100 * Double(part) / Double(whole)) < 1e-7
    }
    if let start = item["from"] as? Int, let end = item["until"] as? Int, start >= 0, end > start {
      for (field,key) in [("coveragePct","measuredSeconds"),("observerCoveragePct","observerSeconds")] {
        if item[field] is NSNumber, let seconds = item[key] as? Int, !agrees(item[field],seconds,end-start) {
          item[field] = nil
        }
      }
    }
    if item["indirectPct"] is NSNumber, let total = item["aiWriteBytes"] as? Int,
       let child = item["childWriteBytes"] as? Int, let direct = item["directWriteBytes"] as? Int,
       (!agrees(item["indirectPct"],child,total) || total-child != direct) {
      item["indirectPct"] = nil
    }
    if basis != "storage" {
      // Windows process transfers include network and other devices.
      for key in ["aiSharePct","otherWriteBytes"] where item[key] is NSNumber { item[key] = nil }
    } else if let host = item["matchedHostWriteBytes"] as? Int, let ai = item["matchedAIWriteBytes"] as? Int {
      let consistent = agrees(item["aiSharePct"],ai,host) &&
        host <= (item["hostWriteBytes"] as? Int ?? host) && ai <= (item["aiWriteBytes"] as? Int ?? ai) &&
        (item["matchedSeconds"] as? Int ?? 1) > 0
      if !consistent && item["aiSharePct"] is NSNumber { item["aiSharePct"] = nil }
      if item["otherWriteBytes"] is NSNumber,
         !consistent || (item["otherWriteBytes"] as? Int) != host-ai { item["otherWriteBytes"] = nil }
    }
  }

  /// Scheduled work is never launched by a report. Forward the bounded
  /// status only, with no filesystem locations or executable actions.
  private func storageSchedule(_ raw:ObjectMap) -> ObjectMap? {
    guard let schedule = raw["schedule"] as? ObjectMap,
          let state = allowed(schedule["state"],["unavailable","manual","enabled"]) else { return nil }
    if state == "unavailable" { return ["state":state] }
    var view = fields(schedule,"everyHours nextAt lastAttempt")
    if state == "enabled" {
      guard let hours = view["everyHours"] as? Int, [6,24].contains(hours),
            let next = view["nextAt"] as? Int, (1...253_402_300_799).contains(next) else { return nil }
      if let last = view["lastAttempt"], !(last is NSNull) {
        guard let stamp = last as? Int, stamp > 0, stamp < next else { return nil }
      }
    } else {
      guard view.values.allSatisfy({ $0 is NSNull }) else { return nil }
    }
    view["state"] = state
    return view
  }

  private func media(_ raw:ObjectMap, interval:Bool = false) -> ObjectMap {
    let counters = Self.mediaFields + (expandedStorage ? " hostWriteCommands powerCycles" : "")
    var row = fields(raw,counters)
    for key in counters.split(separator:" ") {
      let field = String(key) + "Exact"
      if let s = raw[field] as? String, (1...48).contains(s.utf8.count), s.utf8.allSatisfy({ (48...57).contains($0) }) {
        row[field] = s
      }
      if raw[field] is NSNull { row[field] = NSNull() }
    }
    // Derive explanatory fields from bounded counters instead of forwarding
    // reporter text. Preserve older reports that did not supply the bounds.
    if expandedStorage, raw["hostBytesWrittenLowerExact"] != nil, let exact = row["hostBytesWrittenExact"] as? String,
       let units = StorageCounter(dataUnitBytes:exact), interval || units.text != "0",
       (row["hostBytesWritten"] as? Int) == Int(exact) {
      row.merge(units.writeBounds(interval:interval)) { _,new in new }
    }
    return row
  }

  // The reporter can retain more than the controller's 32 chart points.
  // Verify all visible points and recompute the change from the two endpoints.
  private func enduranceWindow(_ raw:ObjectMap, device:ObjectMap) -> ObjectMap? {
    let window = fields(raw,"from samples firstPercentUsed")
    guard device["driveID"] != nil, device["protocol"] as? String == "NVMe",
          let history = device["history"] as? [ObjectMap],
          let end = device["sampledAt"] as? Int, let last = device["percentUsed"] as? Int,
          let start = window["from"] as? Int, let first = window["firstPercentUsed"] as? Int,
          let count = window["samples"] as? Int,
          let result = StorageDeviceHistory.enduranceWindow(from:start,until:end,samples:count,
                                                             first:first,last:last) else { return nil }
    let visible = min(32,count-1)
    guard history.count >= visible else { return nil }
    var time = end, value = last
    for point in history.suffix(visible).reversed() {
      guard let at = point["sampledAt"] as? Int, at < time, at >= start,
            let used = point["percentUsed"] as? Int, used >= first, used <= value else { return nil }
      time = at
      value = used
    }
    if count-1 == visible {
      guard time == start, value == first else { return nil }
      if let older = history.dropLast(visible).last?["percentUsed"] as? Int,
         (0...254).contains(older) { return nil }
    } else if time-start < count-1-visible { return nil }
    return result
  }

  // Reconcile the claimed trend with every visible cumulative reading.
  // Older or very large counters may lack a signed chart value. The
  // current exact counter and the elapsed-time checks remain authoritative.
  private func writeTrend(_ raw:ObjectMap, device:ObjectMap) -> ObjectMap? {
    let values = fields(raw,"from samples hostBytesWritten")
    guard device["driveID"] != nil, device["protocol"] as? String == "NVMe",
          let history = device["history"] as? [ObjectMap],
          let end = device["sampledAt"] as? Int, let status = device["state"] as? String,
          status == "fresh" || status == "stale",
          let start = values["from"] as? Int, let count = values["samples"] as? Int,
          let bytes = values["hostBytesWritten"] as? Int,
          let trend = StorageDeviceHistory.writeTrend(from:start,until:end,samples:count,
                                                      bytes:bytes,fresh:status == "fresh"),
          let exact = device["hostBytesWrittenExact"] as? String,
          let current = StorageCounter(dataUnitBytes:exact), Int(exact) == device["hostBytesWritten"] as? Int,
          let delta = StorageCounter(dataUnitBytes:String(bytes)),
          let initial = current.subtract(delta), initial.text != "0" else { return nil }
    let visible = min(count-1,32)
    guard history.count >= visible else { return nil }
    var time = end, upper = current
    for point in history.suffix(visible).reversed() {
      guard let stamp = point["sampledAt"] as? Int, stamp < time, stamp >= start else { return nil }
      if let value = point["hostBytesWritten"] as? Int {
        guard let counter = StorageCounter(dataUnitBytes:String(value)),
              counter >= initial, counter <= upper else { return nil }
        upper = counter
      } else {
        // The bounded chart does not carry 128-bit decimal companions.
        guard point["hostBytesWritten"] is NSNull, Int(upper.bytes) == nil else { return nil }
      }
      time = stamp
    }
    if count-1 == visible {
      guard time == start, upper == initial || Int(initial.bytes) == nil else { return nil }
    } else if time-start < count-1-visible { return nil }
    return trend
  }

  private func devices(_ raw:ObjectMap) throws -> ObjectMap {
    var result = fields(raw,"sampledAt")
    result["schedule"] = storageSchedule(raw)
    result["observationState"] = allowed(raw["observationState"],["unavailable"])
    for key in ["native","import"] {
      guard let status = raw[key] as? ObjectMap else { continue }
      var detail = fields(status,Self.statusFields)
      detail["state"] = state(status)
      result[key] = detail
    }
    let volumes = raw["volumes"] as? [ObjectMap] ?? []
    result["volumes"] = volumes.prefix(2).map { volume -> ObjectMap in
      var item = fields(volume,"totalBytes freeBytes availableBytes sameAsSystem callerQuotaBasis")
      item["role"] = allowed(volume["role"],["system","data"])
      item["state"] = state(volume)
      item["source"] = allowed(volume["source"],["statvfs","GetDiskFreeSpaceExW","GetDiskSpaceInformationW"])
      return item
    }
    let readings = raw["devices"] as? [ObjectMap] ?? []
    // Count the same readings exposed to the reviewer. A warning on a drive
    // outside the two overview rows must still be visible. Older snapshots
    // have no alerts field and remain readable without inventing a zero.
    if raw["alerts"] is ObjectMap {
      let warnings:Set<String> = ["failed","warning"]
      var current = 0, historical = 0
      for reading in readings.prefix(32) {
        if reading["state"] as? String == "fresh", allowed(reading["health"],warnings) != nil {
          current += 1
        } else if reading["state"] as? String == "stale", allowed(reading["observedHealth"],warnings) != nil {
          historical += 1
        }
      }
      result["alerts"] = ["current":current,"historical":historical]
    }
    result["devices"] = try readings.prefix(32).map { reading -> ObjectMap in
      var item = media(reading)
      if let id = reading["driveID"] as? String, FleetID.valid(id) {
        item["driveID"] = try secret(id,section:"drive")
      }
      let flags = "sampledAt ageSeconds staleAfterSeconds percentUsed percentUsedAtLeast hostBytesPerDataUnit temperatureC temperatureAlarm availableSparePct spareThresholdPct criticalWarning"
      item.merge(fields(reading,flags)) { _,new in new }
      item["origin"] = allowed(reading["origin"],["imported","native"])
      if let value = reading["source"] as? String, let source = StorageDeviceReading.Source(rawValue:value) {
        item["source"] = source.rawValue
      }
      item["protocol"] = allowed(reading["protocol"],["NVMe","ATA","SCSI","unknown"])
      item["scope"] = allowed(reading["scope"],["imported device","NVMe sensor","logged NVMe device","physical device",
                                              "system volume NVMe device","NVMe controller"])
      for key in ["state","health","observedHealth"] { item[key] = state(reading,key) }
      if expandedStorage, reading["hostBytesRounding"] as? String == "up",
         item["hostBytesPerDataUnit"] as? Int == StorageCounter.bytesPerUnit {
        item["hostBytesRounding"] = "up"
      }
      if expandedStorage, reading["criticalWarningReasons"] != nil, let mask = item["criticalWarning"] as? Int,
         (0...255).contains(mask) {
        item["criticalWarningReasons"] = StorageDeviceReading.warningReasons(mask)
      }
      if expandedStorage, reading["spareMarginPoints"] != nil, let spare = item["availableSparePct"] as? Int,
         let threshold = item["spareThresholdPct"] as? Int, (0...100).contains(spare), (0...100).contains(threshold) {
        item["spareMarginPoints"] = spare - threshold
      }
      if let change = reading["change"] as? ObjectMap {
        var delta = media(change,interval:true)
        delta.merge(fields(change,"seconds previousAt percentUsedPoints")) { _,new in new }
        delta["state"] = state(change)
        if let observed = change["observed"] as? ObjectMap, item["origin"] as? String == "native" {
          var context = storageSample(observed)
          context["scope"] = "whole-machine"
          context["ioKind"] = allowed(observed["ioKind"],["storage","transfer","unknown"])
          delta["observed"] = context
        }
        item["change"] = delta
      }
      if let series = reading["history"] as? [ObjectMap] {
        item["history"] = series.suffix(32).map { fields($0,"sampledAt percentUsed hostBytesWritten mediaErrors") }
      }
      if expandedStorage, let window = reading["enduranceWindow"] as? ObjectMap {
        item["enduranceWindow"] = enduranceWindow(window,device:item)
      }
      if expandedStorage, let trend = reading["writeTrend"] as? ObjectMap {
        item["writeTrend"] = writeTrend(trend,device:item)
      }
      return item
    }
    return result
  }

  // Rebuild the interval from the reporter's numeric snapshots. A writer
  // button must never accept an unrelated time range from a cached payload.
  private func riseActivity(_ raw:ObjectMap,peak:ObjectMap,now:Int) -> ObjectMap? {
    let sample = storageSample(raw)
    var result = fields(sample,StorageRiseActivity.counters)
    guard let range = StorageRiseActivity.range(peak,now:now),
          let first = result["firstSample"] as? Int, let last = result["lastSample"] as? Int,
          range.contains(first), range.contains(last), first <= last,
          raw["wholeSamples"] as? Bool == true,
          result["from"] as? Int == range.lowerBound,
          result["until"] as? Int == range.upperBound,
          let count = result["samples"] as? Int, (1...range.count).contains(count),
          let host = result["measuredSeconds"] as? Int, (0...range.count).contains(host),
          let app = result["observerSeconds"] as? Int, (0...range.count).contains(app),
          host > 0 || app > 0, let partial = result["partial"] as? Bool,
          partial || (host == range.count && app == range.count),
          let basis = allowed(raw["ioKind"],["storage","transfer"]),
          raw["scope"] as? String == "whole-machine" else { return nil }
    for field in ["hostWriteBytes","aiWriteBytes","directWriteBytes","childWriteBytes","missingProcessSamples","legacySamples"] {
      if let value = result[field], !(value is NSNull) {
        guard let n = value as? Int, n >= 0 else { return nil }
      }
    }
    result["coveragePct"] = 100 * Double(host) / Double(range.count)
    result["observerCoveragePct"] = 100 * Double(app) / Double(range.count)
    result["wholeSamples"] = true
    result["comparison"] = sample["comparison"]
    result["scope"] = "whole-machine"
    result["ioKind"] = basis
    return result
  }

  private func allocation(_ raw:ObjectMap,period:Range<Int>? = nil) -> ObjectMap {
    let columns = "at usedBytes allocatedBytes logicalBytes sharePct growthBytes baselineAt durationMs partial stale"
    var report = fields(raw,columns + (expandedStorage ? " asOf" : ""))
    report["state"] = state(raw)
    report["schedule"] = storageSchedule(raw)
    let history = raw["history"] as? [ObjectMap] ?? []
    let balance = expandedStorage && raw["balance"] != nil
    let measurements = "at allocatedBytes usedBytes" + (expandedStorage ? " sameScope" : "")
    let samples = history.suffix(balance ? 367 : 64).map { fields($0,measurements) }
    report["history"] = samples
    if balance, let now = report["asOf"] as? Int {
      var rebuilt = StorageBalance.report(samples,period:period,now:now,partial:report["partial"] as? Bool != false)
      if var peak = rebuilt["peak"] as? ObjectMap,
         let original = (raw["balance"] as? ObjectMap)?["peak"] as? ObjectMap,
         original["from"] as? Int == peak["from"] as? Int,
         original["until"] as? Int == peak["until"] as? Int,
         let observed = original["observed"] as? ObjectMap {
        peak["observed"] = riseActivity(observed,peak:peak,now:now)
        rebuilt["peak"] = peak
      }
      report["balance"] = rebuilt
    }
    // These are product-defined labels, never aliases configured by a user.
    let roots = Dictionary(uniqueKeysWithValues:StorageFootprint.roots.map { ($0.label,$0.category) })
    let entries = raw["rows"] as? [ObjectMap] ?? []
    report["rows"] = entries.prefix(64).compactMap { entry -> ObjectMap? in
      guard let name = entry["label"] as? String, let category = roots[name] else { return nil }
      var item = fields(entry,"files logicalBytes allocatedBytes growthBytes skippedLinks sharedLinks placeholders")
      item["label"] = name
      item["category"] = category
      item["state"] = state(entry)
      if retainedStorage, let scope = StorageRetained.Scope.known(name),
         let detail = entry["retained"] as? ObjectMap {
        item["retained"] = retainedDetail(detail,scope:scope,parent:item,at:report["at"],
          baseline:report["baselineAt"],partial:report["partial"] as? Bool != false || item["state"] as? String != "reported")
      }
      return item
    }
    // Recompute from allowlisted tool rows. A reporter cannot inject a
    // private display name. Older responses need not have this field.
    if raw["largestIncrease"] != nil { report["largestIncrease"] = StorageFootprint.largestIncrease(report) }
    if raw["homeUsedChangeBytes"] != nil { report["homeUsedChangeBytes"] = StorageFootprint.usedChange(report) }
    return report
  }

  // These rows subdivide a count already in a parent. Require a matching
  // scan and fixed labels, and reject impossible sums before displaying them.
  private func retainedDetail(_ raw:ObjectMap,scope:StorageRetained.Scope,parent:ObjectMap,
                              at:Any?,baseline:Any?,partial:Bool) -> ObjectMap? {
    var result = fields(raw,"at baselineAt partial")
    guard raw["source"] as? String == "file-metadata", raw["scope"] as? String == scope.rawValue,
          let end = result["at"] as? Int, (1...253_402_300_799).contains(end), end == at as? Int,
          result["partial"] as? Bool == partial, let rows = raw["rows"] as? [ObjectMap],
          !rows.isEmpty, rows.count <= StorageRetained.Group.allCases.count else { return nil }
    if let start = result["baselineAt"] as? Int {
      guard !partial, start > 0, start < end, start == baseline as? Int else { return nil }
    } else if !(result["baselineAt"] is NSNull) { return nil }
    var seen = Set<StorageRetained.Group>()
    var groups = [ObjectMap]()
    for row in rows {
      guard let name = row["name"] as? String, name.utf8.count <= 64,
            let group = StorageRetained.Group(rawValue:name), scope.permits(group),
            seen.insert(group).inserted else { return nil }
      var entry = fields(row,"files logicalBytes allocatedBytes logicalGrowthBytes growthBytes")
      guard let files = entry["files"] as? Int, (0...100_000_000).contains(files),
            let logical = entry["logicalBytes"] as? Int, logical >= 0,
            entry["allocatedBytes"] is NSNull || (entry["allocatedBytes"] as? Int ?? -1) >= 0,
            files > 0 || (logical == 0 && entry["allocatedBytes"] as? Int == 0) else { return nil }
      for (key,bytes) in [("logicalGrowthBytes","logicalBytes"),("growthBytes","allocatedBytes")] {
        if let value = entry[key] {
          guard result["baselineAt"] is Int, let delta = value as? Int, let number = entry[bytes] as? Int,
                delta <= number, !number.subtractingReportingOverflow(delta).overflow else { return nil }
        }
      }
      guard (entry["logicalGrowthBytes"] is Int) == (result["baselineAt"] is Int) else { return nil }
      entry["name"] = group.rawValue
      groups.append(entry)
    }
    for key in ["files","logicalBytes","allocatedBytes"] {
      let observed = scope == .project && key != "files" ? "observed" + key.prefix(1).uppercased() + key.dropFirst() : key
      guard let parentBytes = parent[observed] as? Int else {
        if key == "allocatedBytes" && parent[observed] is NSNull { continue }
        return nil
      }
      guard let amount = measuredSum(groups.map { $0[key] as? Int }), amount <= parentBytes,
            scope == .project || key == "files" || amount == parentBytes else { return nil }
    }
    result["source"] = "file-metadata"
    result["scope"] = scope.rawValue
    result["rows"] = groups
    if raw["writers"] != nil {
      result["writers"] = StorageRetained.writers(from:result["baselineAt"] as? Int,at:end,now:inspectionAt ?? end)
    }
    return result
  }

  /// Forward product-defined build buckets and measurements only. File IDs,
  /// resume markers, link tables and user-provided labels stay on the host.
  private func buildAnalysis(_ raw:ObjectMap) -> ObjectMap? {
    let numbers = "files allocatedBytes privateBytes createdBytes createdPrivateBytes unchangedBytes changedBytes unknownAllocationFiles unknownCreatedBytes unknownModifiedBytes fullCloneBytes coveragePct privateCoveragePct"
    func amount(_ data:ObjectMap) -> ObjectMap? {
      let projected = fields(data,numbers)
      guard let files = projected["files"] as? Int, (0...100_000_000).contains(files) else { return nil }
      let limit = projected["allocatedBytes"] as? Int ?? 0
      guard limit >= 0 else { return nil }
      for (name,field) in projected where !(field is NSNull) {
        if name.hasSuffix("Pct") {
          guard let n = field as? NSNumber, (0...100).contains(n.doubleValue) else { return nil }
        } else if name.hasSuffix("Bytes") {
          guard let n = field as? Int, n >= 0, n <= limit else { return nil }
        }
      }
      let created = projected["createdBytes"] as? Int ?? 0
      guard (projected["unchangedBytes"] as? Int ?? 0) <= created,
            (projected["createdPrivateBytes"] as? Int ?? 0) <= created,
            (projected["changedBytes"] as? Int ?? 0) <= limit-created else { return nil }
      return projected
    }
    var result = fields(raw,"from until startedAt sampledAt baselineAt passes entries resumable")
    guard let state = allowed(raw["state"],["in-progress","partial","reported"]),
          let resume = result["resumable"] as? Bool, resume == (state == "in-progress"),
          let basis = allowed(raw["basis"],["footprint","previous-scan","last-day"]),
          let start = result["from"] as? Int, let end = result["until"] as? Int,
          let began = result["startedAt"] as? Int, let at = result["sampledAt"] as? Int,
          start >= 0, start < end, end <= began, began <= at, at < 253_402_300_800,
          let passes = result["passes"] as? Int, (1...StorageFolderProgress.maxPasses).contains(passes),
          let entries = result["entries"] as? Int, (0...500_000_000).contains(entries),
          let total = amount(raw), let rows = raw["rows"] as? [ObjectMap],
          rows.count <= StorageBuildEvidence.categories.count else { return nil }
    if let baseline = result["baselineAt"] as? Int, baseline < 1 || baseline > began || state != "reported" { return nil }
    result.merge(total) { _,v in v }
    result["state"] = state
    result["basis"] = basis
    var seen = Set<String>()
    var groups = [ObjectMap]()
    for row in rows {
      guard let label = allowed(row["name"],StorageBuildEvidence.categories), seen.insert(label).inserted,
            var group = amount(row) else { return nil }
      group["name"] = label
      if let growth = fields(row,"growthBytes")["growthBytes"] as? Int {
        guard result["baselineAt"] is Int, growth != Int.min,
              growth <= (group["allocatedBytes"] as? Int ?? 0) else { return nil }
        group["growthBytes"] = growth
      } else if row["growthBytes"] is NSNull { group["growthBytes"] = NSNull() }
      groups.append(group)
    }
    for key in ["files","allocatedBytes","privateBytes","createdBytes","createdPrivateBytes","unchangedBytes","changedBytes"] {
      let groupValues = groups.compactMap { $0[key] as? Int }
      if !groupValues.isEmpty {
        guard let sum = measuredSum(groupValues.map { Optional($0) }), sum == (total[key] as? Int ?? 0) else { return nil }
      }
    }
    result["rows"] = groups
    return result
  }

  private func folders(_ raw:ObjectMap) throws -> ObjectMap {
    var result = fields(raw,"at since until count partial stale onDemand")
    let folders = raw["folders"] as? [ObjectMap] ?? []
    result["folders"] = try folders.prefix(8).map { item -> ObjectMap in
      let info = "lastScan ageSeconds stale partial truncated logicalBytes allocatedBytes observedLogicalBytes observedAllocatedBytes growthBytes freedBytes allocatedGrowthBytes allocatedFreedBytes baselineAt files directories entries windowGrowthBytes windowFreedBytes windowAllocatedGrowthBytes windowBaselineAt"
      var row = fields(item,info)
      row.merge(fields(item,"everyHours scheduled nextScan")) { _,v in v }
      if expandedStorage {
        row.merge(fields(item,"hardLinks sharedWithEarlier skippedLinks skippedMounts skippedPlaceholders skippedSpecial denied readErrors depthLimit workingDirectorySupported workingDirectoryEnabled largestComplete lastAutomatic")) { _,v in v }
        if let data = item["analysis"] as? ObjectMap { row["analysis"] = buildAnalysis(data) }
        if retainedStorage, let detail = item["retained"] as? ObjectMap {
          row["retained"] = retainedDetail(detail,scope:.project,parent:row,at:row["lastScan"],
            baseline:row["baselineAt"],partial:row["partial"] as? Bool != false)
        }
      }
      row["state"] = state(item)
      row["id"] = try secret(item["id"],section:"storage-folder")
      let categories = item["categories"] as? [ObjectMap] ?? []
      row["categories"] = categories.prefix(20).compactMap { source -> ObjectMap? in
        guard let name = allowed(source["name"],Self.folderGroups) else { return nil }
        var category = fields(source,"files logicalBytes allocatedBytes growthBytes allocatedGrowthBytes observedLogicalBytes observedAllocatedBytes")
        category["name"] = name
        return category
      }
      if expandedStorage, let largest = item["largest"] as? [ObjectMap] {
        row["largest"] = largest.prefix(12).map {
          fields($0,"files logicalBytes allocatedBytes growthBytes allocatedGrowthBytes observedLogicalBytes observedAllocatedBytes")
        }
      }
      if let samples = item["history"] as? [ObjectMap] {
        row["history"] = samples.suffix(32).map { fields($0,"at partial logicalBytes allocatedBytes growthBytes allocatedGrowthBytes") }
      }
      return row
    }
    return result
  }

  private func alias(_ text:String,kind:String) -> Bool {
    guard text.hasPrefix(kind+" "), text.utf8.count <= kind.utf8.count+7,
          let n = Int(text.dropFirst(kind.count+1)), n > 0 else { return false }
    return text == "\(kind) \(n)"
  }
  private func tool(_ label:String) -> Bool {
    label.utf8.count <= 96 && !label.utf8.contains(0) && (StorageTool.known(label) || alias(label,kind:"Tool"))
  }
  private func provider(_ name:String) -> Bool {
    Self.providers.contains(name) || ["LocalAI","GPT4All","KoboldCpp","Multiple clients"].contains(name) || alias(name,kind:"Source")
  }

  private func writer(_ raw:ObjectMap) throws -> ObjectMap {
    guard let token = raw["key"] as? String, FleetToolQuery.validFilter(token),
          let category = allowed(raw["category"],Self.categories), let origin = raw["provider"] as? String, provider(origin),
          let chain = raw["chain"] as? [String], chain.count <= 49, chain.allSatisfy(tool),
          let role = allowed(raw["role"],["direct","child","mixed"]),
          let amount = raw["writeBytes"] as? Int, amount > 0 else { throw FleetTools.corrupt }
    let label = raw["title"] as? String ?? ""
    let components = label.components(separatedBy:" · ")
    let valid:Bool
    switch query.by {
    case "chain": valid = !chain.isEmpty && label == chain.joined(separator:" → ")
    case "category": valid = Self.categories.contains(label)
    case "provider": valid = provider(label)
    case "tool": valid = tool(label)
    case "folder": valid = label == "No folder match" || alias(label,kind:"Folder")
    case "job": valid = label == "No job match" || alias(label,kind:"Job")
    case "session": valid = label == "No session match" || alias(label,kind:"Session")
    case "run":
      valid = components.count == 2 && tool(components[0]) && (alias(components[1],kind:"Run") || alias(components[1],kind:"Client"))
    default: valid = false
    }
    guard valid else { throw FleetTools.corrupt }
    var item = fields(raw,Self.amount + " runs runsLimited sharePct")
    item["category"] = category
    item["provider"] = origin
    item["chain"] = chain
    item["role"] = role
    item["key"] = token
    item["title"] = label
    item["subtitle"] = [origin,role == "direct" ? "Direct" : role == "child" ? "Child" : "Direct + child",category].joined(separator:" · ")
    let matched = !label.hasPrefix("No ")
    switch query.by {
    case "folder": item["evidence"] = matched ? "Same opted-in working directory at both polls. File destinations are unknown." : "No folder match."
    case "job","session": item["evidence"] = matched ? "Verified provider identity and process lifetime at both polls." : "No unique match."
    default: item["evidence"] = "Matched process lifetimes and ownership. Includes each writer’s own bytes once."
    }
    return item
  }

  private func finding(_ raw:ObjectMap) -> ObjectMap? {
    guard let key = raw["key"] as? String, FleetToolQuery.validFilter(key),
          let title = raw["title"] as? String, title.utf8.count < 256,
          let total = raw["writeBytes"] as? Int, total > 0 else { return nil }
    let pair = title.components(separatedBy:" → ")
    guard pair.count == 2, provider(pair[0]), tool(pair[1]) else { return nil }
    var detail = "Measured child activity"
    if let text = raw["detail"] as? String, text.utf8.count < 192 {
      let parts = text.components(separatedBy:" · ")
      if parts.count == 2, parts[1].range(of:#"\A[0-9]{1,3}[.][0-9]% of AI (process writes|transfers)\z"#,options:.regularExpression) != nil {
        let repeated = parts[0].components(separatedBy:" observed ")
        let valid = repeated.count == 2 && repeated[0].range(of:#"\A[0-9]{1,4}[+]?\z"#,options:.regularExpression) != nil
          && repeated[1].hasSuffix(" runs") && tool(String(repeated[1].dropLast(5)))
        if valid || parts[0] == "Largest child chain" { detail = text }
      }
    }
    return ["by":"chain","key":key,"title":title,"detail":detail,"writeBytes":total]
  }

  /// Older reporters included writer percentages even when completed children
  /// could be counted twice. Correct the display after validating the exact
  /// wire document, so old cached observations still pass the schema check.
  static func checkedStorage(_ checked:ObjectMap) -> ObjectMap {
    guard var summary = checked["summary"] as? ObjectMap,
          summary["comparison"] as? String == "inclusive-children" else { return checked }
    var result = checked
    ArchiveProcessIO.markInclusive(&result)
    result["notes"] = (checked["notes"] as? [String] ?? []) +
      ["Earlier Linux process counters can include completed children again. Their write percentages are unavailable."]
    for key in ["aiSharePct","indirectPct","otherWriteBytes","breakdownPct"] where summary[key] != nil {
      summary[key] = NSNull()
    }
    summary["partial"] = true
    if summary["breakdownPartial"] != nil { summary["breakdownPartial"] = true }
    result["summary"] = summary
    if result["comparable"] != nil { result["comparable"] = false }
    result["writerFinding"] = nil
    if result["findings"] != nil { result["findings"] = [ObjectMap]() }
    for (field,key) in [("rows","sharePct"),("series","aiSharePct")] {
      if var rows = result[field] as? [ObjectMap] {
        for i in rows.indices where rows[i][key] != nil { rows[i][key] = NSNull() }
        result[field] = rows
      }
    }
    // A historic selection can be unrelated to the current weekly alert.
    // Only infer that the same counters affect the week when it contains
    // the entire selection. Keep the independently measured host warning.
    if var budget = checked["budget"] as? ObjectMap,
       let start = checked["from"] as? Int, let end = checked["until"] as? Int,
       let lower = budget["from"] as? Int, let upper = budget["until"] as? Int,
       lower <= start, end <= upper {
      budget["aiPct"] = NSNull()
      budget["partial"] = true
      let host = (budget["hostPct"] as? NSNumber)?.doubleValue ?? 0
      budget["warning"] = host >= 80
      budget["over"] = host >= 100
      result["budget"] = budget
    }
    return result
  }

  func storage(_ input:ObjectMap) throws -> ObjectMap {
    switch query.name {
    case .health: return try devices(input)
    case .footprint: return allocation(input)
    case .folders: return try folders(input)
    case .budget: return fields(input,Self.budgetFields)
    case .storage, .writers: break
    default: throw FleetTools.invalid
    }
    guard let summary = input["summary"] as? ObjectMap, let basis = allowed(input["ioKind"],["storage","transfer","unknown"]),
          let bucket = allowed(input["bucket"],["hour","day"]), let series = input["series"] as? [ObjectMap],
          series.count <= (bucket == "hour" ? 31*24+2 : 92) else {
      throw FleetTools.corrupt
    }
    var result = fields(input,"from until asOf comparable archivePresent writerGroups writersLimited matches limited")
    var aggregate = storageSample(summary)
    checkComparison(&aggregate,basis:basis)
    result["summary"] = aggregate
    if basis != "storage", result["comparable"] as? Bool == true { result["comparable"] = false }
    result["source"] = "archive"
    result["bucket"] = bucket
    // Echo the caller's verified zone. Do not disclose the reporter's
    // geographic default. Foundation can normalize UTC to GMT.
    if let requested = query.selections?["--timezone"], let actual = input["timeZone"] as? String {
      guard FleetToolQuery.zones.contains(requested),
            actual == requested || TimeZone(identifier:requested)?.identifier == actual else {
        throw FleetTools.corrupt
      }
      result["timeZone"] = requested
    }
    result["ioKind"] = basis
    if expandedStorage {
      result["ioSource"] = allowed(input["ioSource"],["macOS process storage counters",
        "Windows process transfers (file, network and device)","Linux paired task storage counters"])
      result["diskSource"] = allowed(input["diskSource"],["macOS disk0","Windows PhysicalDisk total","Linux whole block devices"])
    }
    let columns = "from until hostWriteBytes aiWriteBytes monitorWriteBytes partial measuredSeconds observerSeconds coveragePct observerCoveragePct " + Self.amount
    let comparison = "matchedSeconds matchedHostWriteBytes matchedAIWriteBytes aiSharePct spaceChangeBytes"
    result["series"] = series.map { row -> ObjectMap in
      var point = fields(row,columns)
      if query.name == .storage {
        // Missing CSV values are blank. Avoid hundreds of repeated null
        // comparisons on an empty month of hourly readings.
        for (name,value) in fields(row,comparison) where !(value is NSNull) {
          point[name] = value
        }
        if basis != "storage" {
          point["aiSharePct"] = nil
        }
      }
      checkCoverage(&point)
      checkComparison(&point,basis:basis)
      return point
    }
    let note = basis == "transfer" ? "Windows process transfers include network and other device I/O." :
      "Process writes and host writes have different scopes. An application share of SSD wear is unavailable."
    var notes = [note]
    if summary["partial"] as? Bool == true { notes.append("Coverage is incomplete. Only observed intervals contribute.") }
    if summary["directOnly"] as? Bool == true { notes.append("Child tracking was disabled during part of this range.") }
    if (summary["legacySamples"] as? Int ?? 0) > 0 { notes.append("Some older readings lack launch detail.") }
    result["notes"] = notes
    if query.name == .storage {
      if let info = input["devices"] as? ObjectMap { result["devices"] = try devices(info) }
      if let scan = input["footprint"] as? ObjectMap, let from = result["from"] as? Int,
         let until = result["until"] as? Int, from >= 0, until > from {
        result["footprint"] = allocation(scan,period:from..<until)
      }
      if let folder = input["folders"] as? ObjectMap { result["folders"] = try folders(folder) }
      if let budget = input["budget"] as? ObjectMap { result["budget"] = fields(budget,Self.budgetFields) }
      if let insight = input["writerFinding"] as? ObjectMap { result["writerFinding"] = finding(insight) }
      let leaders = input["writers"] as? [ObjectMap] ?? []
      result["writers"] = leaders.prefix(query.limit).enumerated().map { i,entry -> ObjectMap in
        var row = fields(entry,"writeBytes readBytes samples")
        row["role"] = allowed(entry["role"],["child","direct"])
        let label = entry["name"] as? String ?? ""
        let source = entry["provider"] as? String ?? ""
        row["name"] = tool(label) ? label : "Writer \(i+1)"
        row["provider"] = provider(source) ? source : "Other"
        return row
      }
    } else {
      guard let groups = input["rows"] as? [ObjectMap], groups.count <= query.limit else { throw FleetTools.corrupt }
      if query.wholeSamples {
        guard expandedStorage, input["wholeSamples"] as? Bool == true else { throw FleetTools.corrupt }
        result["wholeSamples"] = true
      }
      result["kind"] = "storage-writers"
      result["by"] = query.by
      result["filterBy"] = query.filterBy
      result["rows"] = try groups.map(writer)
      result["findings"] = (input["findings"] as? [ObjectMap] ?? []).prefix(3).compactMap(finding)
    }
    return result
  }
}
