import Foundation

extension FleetProjection {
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
  private static let categories:Set<String> = ["AI clients","Build tools","Compilers","Linkers","Test tools",
    "Package tools","Version control","Language services","Shells","Runtimes","File tools","Bundlers","Other tools","Mixed tools"]
  private static let folderGroups:Set<String> = [".build","DerivedData","target",".git","node_modules","build",
    "dist","Pods",".gradle",".venv","__pycache__","Shared links","Other"]

  private func storageSample(_ raw:ObjectMap) -> ObjectMap {
    var item = fields(raw,Self.sample)
    item["comparison"] = allowed(raw["comparison"],["transfers","different-scopes","legacy-window","matched-intervals",
                                                   "unavailable","no-host-writes","inclusive-children"])
    return item
  }

  private func media(_ raw:ObjectMap) -> ObjectMap {
    var row = fields(raw,Self.mediaFields)
    for key in Self.mediaFields.split(separator:" ") {
      let field = String(key) + "Exact"
      if let s = raw[field] as? String, (1...48).contains(s.utf8.count), s.utf8.allSatisfy({ (48...57).contains($0) }) {
        row[field] = s
      }
      if raw[field] is NSNull { row[field] = NSNull() }
    }
    return row
  }

  private func devices(_ raw:ObjectMap) -> ObjectMap {
    var result = fields(raw,"sampledAt")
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
    result["devices"] = readings.prefix(32).map { reading -> ObjectMap in
      var item = media(reading)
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
      if let change = reading["change"] as? ObjectMap {
        var delta = media(change)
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
      return item
    }
    return result
  }

  private func allocation(_ raw:ObjectMap) -> ObjectMap {
    var report = fields(raw,"at usedBytes allocatedBytes logicalBytes sharePct growthBytes baselineAt durationMs partial stale")
    report["state"] = state(raw)
    let history = raw["history"] as? [ObjectMap] ?? []
    report["history"] = history.suffix(64).map { fields($0,"at allocatedBytes usedBytes") }
    // These are product-defined labels, never aliases configured by a user.
    let roots = Dictionary(uniqueKeysWithValues:StorageFootprint.roots.map { ($0.label,$0.category) })
    let entries = raw["rows"] as? [ObjectMap] ?? []
    report["rows"] = entries.prefix(64).compactMap { entry -> ObjectMap? in
      guard let name = entry["label"] as? String, let category = roots[name] else { return nil }
      var item = fields(entry,"files logicalBytes allocatedBytes growthBytes skippedLinks sharedLinks placeholders")
      item["label"] = name
      item["category"] = category
      item["state"] = state(entry)
      return item
    }
    return report
  }

  private func folders(_ raw:ObjectMap) throws -> ObjectMap {
    var result = fields(raw,"at since until count partial stale onDemand")
    let folders = raw["folders"] as? [ObjectMap] ?? []
    result["folders"] = try folders.prefix(8).map { item -> ObjectMap in
      let info = "lastScan ageSeconds stale partial truncated logicalBytes allocatedBytes observedLogicalBytes observedAllocatedBytes growthBytes freedBytes allocatedGrowthBytes allocatedFreedBytes baselineAt files directories entries windowGrowthBytes windowFreedBytes windowAllocatedGrowthBytes windowBaselineAt"
      var row = fields(item,info)
      row.merge(fields(item,"everyHours scheduled nextScan")) { _,v in v }
      row["state"] = state(item)
      row["id"] = try secret(item["id"],section:"storage-folder")
      let categories = item["categories"] as? [ObjectMap] ?? []
      row["categories"] = categories.prefix(20).compactMap { source -> ObjectMap? in
        guard let name = allowed(source["name"],Self.folderGroups) else { return nil }
        var category = fields(source,"files logicalBytes allocatedBytes growthBytes allocatedGrowthBytes observedLogicalBytes observedAllocatedBytes")
        category["name"] = name
        return category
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

  func storage(_ input:ObjectMap) throws -> ObjectMap {
    switch query.name {
    case .health: return devices(input)
    case .footprint: return allocation(input)
    case .folders: return try folders(input)
    case .budget: return fields(input,Self.budgetFields)
    case .storage, .writers: break
    default: throw FleetTools.invalid
    }
    guard let summary = input["summary"] as? ObjectMap, let basis = allowed(input["ioKind"],["storage","transfer","unknown"]),
          let bucket = allowed(input["bucket"],["hour","day"]), let series = input["series"] as? [ObjectMap], series.count <= 128 else {
      throw FleetTools.corrupt
    }
    var result = fields(input,"from until asOf comparable archivePresent writerGroups writersLimited matches limited")
    result["summary"] = storageSample(summary)
    result["source"] = "archive"
    result["bucket"] = bucket
    result["ioKind"] = basis
    result["series"] = series.map { fields($0,"from until hostWriteBytes aiWriteBytes directWriteBytes childWriteBytes monitorWriteBytes partial measuredSeconds observerSeconds samples " + Self.amount) }
    let note = basis == "transfer" ? "Windows process transfers include network and other device I/O." :
      "Process writes and host writes have different scopes. An application share of SSD wear is unavailable."
    var notes = [note]
    if summary["partial"] as? Bool == true { notes.append("Coverage is incomplete. Only observed intervals contribute.") }
    if summary["directOnly"] as? Bool == true { notes.append("Child tracking was disabled during part of this range.") }
    if (summary["legacySamples"] as? Int ?? 0) > 0 { notes.append("Some older readings lack launch detail.") }
    result["notes"] = notes
    if query.name == .storage {
      if let info = input["devices"] as? ObjectMap { result["devices"] = devices(info) }
      if let scan = input["footprint"] as? ObjectMap { result["footprint"] = allocation(scan) }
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
      result["kind"] = "storage-writers"
      result["by"] = query.by
      result["filterBy"] = query.filterBy
      result["rows"] = try groups.map(writer)
      result["findings"] = (input["findings"] as? [ObjectMap] ?? []).prefix(3).compactMap(finding)
    }
    return result
  }
}
