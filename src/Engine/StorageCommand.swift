import Foundation

/// Keep expensive work behind an explicit command. The normal overview never
/// walks directories, probes SMART, starts another sampler or calls a peer.
enum StorageCommand {
  static let help = """
    agentmeter storage [--since 24h|7d|30d|90d|YYYY-MM-DD|UNIX] [--until YYYY-MM-DD|UNIX]
      [--timezone ZONE] [--bucket hour|day] [--limit 1..100] [--labels] [--compact] [--json | --csv]
    agentmeter storage budget [--weekly-tb 1.5|off] [--apply] [--json]
    agentmeter storage writers [--since RANGE] [--until END] [--by chain|run|category|tool|provider|folder|session|job]
      [--filter-by GROUP --filter KEY] [--whole-samples] [--labels] [--limit 1..100] [--json | --csv]
    agentmeter storage audit --seconds 1..30 --start [--labels] [--json]   Foreground OS disk check
    agentmeter storage footprint [scan] [--json]
    agentmeter storage health [--refresh | --import FILE [--import FILE ...] | --clear] [--json]
    agentmeter storage (health|footprint) schedule --every-hours 6|24|off [--apply] [--json]
    agentmeter storage folders list [--labels] [--json]
    agentmeter storage folders add --path ABSOLUTE [--alias NAME] [--every-hours 6|24|off] [--apply] [--json]
    agentmeter storage folders schedule (--id ID | --alias NAME) --every-hours 6|24|off [--apply] [--json]
    agentmeter storage folders context (--id ID | --alias NAME) --working-directory on|off [--apply] [--json]
    agentmeter storage folders scan (--id ID | --alias NAME | --all) [--budget-ms N] [--json]
    agentmeter storage folders history [--id ID | --alias NAME] [--json]
    agentmeter storage folders remove (--id ID | --alias NAME) [--apply] [--json]

    The default seven days are the preceding 168 hours. A sample is assigned
    to its end timestamp in [since, until). Up to 366 days, 31 for hourly output.
    The optional budget compares measured writes with a user threshold in
    decimal TB over the latest 168 hours. No wear rating or quota is assumed.
    --labels reveals local process and directory names. CSV includes time
    buckets only. --compact omits labels, charts, devices and directory scans.
    footprint scan measures allocated space in known AI data folders by metadata.
    Details include Codex worktrees, Cursor state databases and local model
    caches. A registered project scan also breaks out Git objects and packs.
    The balance compares home usage and tool allocation over the same complete
    scans. Build analysis ranks the files still present from the largest rise.
    For writers, --whole-samples excludes any reading crossing the opening
    boundary while retaining the entire selected span for coverage.
    Repeat a manual folder scan to continue a large inventory.
    Each schedule is manual by default. Regular health checks can wake a device.
    Folder changes never delete the files being measured. A shared project's
    growth does not prove the agent caused it. Health snapshots are device-wide.
    """

  static func run(_ args:[String], now:Int) throws -> ObjectMap {
    if EngineContext.active == nil {
      let context = try EngineContext.fixture() ?? EngineContext.nativeCatalog(metadataOnly:true)
      return try EngineContext.$active.withValue(context) { try run(args,now:now) }
    }
    let tail = Array(args.dropFirst())
    if let first = args.first, let topic = StorageSchedule.Topic(rawValue:first), tail.first == "schedule" {
      return try StorageSchedule.command(topic,Array(tail.dropFirst()),now:now)
    }
    switch args.first {
    case "budget": return try StorageBudget.command(tail)
    case "writers": return try StorageWriterReport.read(tail,now:now)
    case "health": return try StorageReport.withObservations(StorageDevices.action(tail,now:now),now:now)
    case "audit": return try StorageDiskAudit.action(tail,now:now)
    case "folders": return try StorageFolders.action(tail,now:now)
    case "footprint": return try StorageReport.withRiseActivity(StorageFootprint.action(tail,now:now),now:now)
    default: break
    }
    let options = try StorageRange(args,now:now)
    let configured = try? StorageBudget.read()
    var result = try StorageReport.read(options,budget:configured?.weeklyBytes,now:now)
    if configured == nil {
      result["budget"] = ["state":"unavailable"]
      result["notes"] = (result["notes"] as? [String] ?? []) + ["The local write budget could not be read."]
    }
    if args.contains("--csv") { return ["csv":StorageReport.csv(result)] }
    if !options.compact {
      do {
        result["folders"] = try StorageFolders.report(now:now, since:options.period.lowerBound,
                                                      until:options.period.upperBound, labels:options.labels)
      } catch {
        result["folders"] = ["state":"unavailable","folders":[]] as ObjectMap
        result["notes"] = (result["notes"] as? [String] ?? []) + ["Saved folder readings are unavailable."]
      }
    }
    return result
  }

  static func text(_ result:ObjectMap) -> String? {
    if let writers = StorageWriterReport.text(result) { return writers }
    if let log = StorageDiskAudit.text(result) { return log }
    if result["volumes"] != nil { return StorageDevices.text(result) }
    func unit(_ value:Any?) -> String {
      guard let n = value as? Int else { return "—" }
      for (suffix,divisor) in [("TB",1e12),("GB",1e9),("MB",1e6),("kB",1e3)] {
        if abs(Double(n)) >= divisor { return String(format:"%.2f ",Double(n)/divisor)+suffix }
      }
      return "\(n) B"
    }
    func stamp(_ value:Any?) -> String {
      guard let value = value as? Int, (0...253_402_300_799).contains(value) else { return "—" }
      return ISO8601DateFormatter().string(from:Date(timeIntervalSince1970:Double(value)))
    }
    var writerWindows = Set<Range<Int>>()
    func retained(_ parent:ObjectMap) -> [String] {
      guard let detail = parent["retained"] as? ObjectMap, let rows = detail["rows"] as? [ObjectMap],
            !rows.isEmpty else { return [] }
      var heading = "  Included subtotals · File metadata · " + stamp(detail["at"])
      if detail["partial"] as? Bool == true { heading += " · Partial scan" }
      if let baseline = detail["baselineAt"] as? Int { heading += " · Change since " + stamp(baseline) }
      var lines = [heading]
      for row in rows {
        let name = row["name"] as? String ?? "Other"
        var amount = unit(row["allocatedBytes"]) + " on disk"
        if let n = row["growthBytes"] as? Int { amount += " · Change " + (n > 0 ? "+" : "") + unit(n) }
        amount += " · " + unit(row["logicalBytes"]) + " logical"
        if let n = row["logicalGrowthBytes"] as? Int { amount += " · Change " + (n > 0 ? "+" : "") + unit(n) }
        lines.append("    \(name) · \(amount) · \(row["files"] as? Int ?? 0) files")
      }
      if let range = detail["writers"] as? ObjectMap, let a = range["from"] as? Int,
         let b = range["until"] as? Int, a < b, writerWindows.insert(a..<b).inserted {
        lines.append("  Writers between scans · agentmeter storage writers --since \(a) --until \(b) --whole-samples --by chain")
      }
      return lines
    }
    func evidence(_ rows:[ObjectMap]) -> [String] {
      var lines = [String]()
      for row in rows {
        let key = row["alias"] as? String ?? row["id"] as? String ?? "Folder"
        let split = retained(row)
        guard let analysis = row["analysis"] as? ObjectMap else {
          // An opted-in scheduled scan has current subtotals even if the
          // user has never requested a manual creation-time analysis.
          if !split.isEmpty { lines += [key] + split }
          continue
        }
        let range = stamp(analysis["from"]) + " – " + stamp(analysis["until"])
        lines.append("\(key) · \(analysis["state"] as? String ?? "unavailable") · \(analysis["entries"] as? Int ?? 0) entries")
        lines += split
        lines.append("Retained files created in \(range) · \(unit(analysis["createdBytes"]))")
        if let n = analysis["createdPrivateBytes"] as? Int { lines.append("APFS private allocation in those files · \(unit(n))") }
        if let unknown = analysis["unknownCreatedBytes"] as? Int, unknown > 0 {
          lines.append("Unknown creation times · \(unit(unknown))")
        }
        for group in analysis["rows"] as? [ObjectMap] ?? [] {
          let label = group["name"] as? String ?? "Other"
          lines.append("\(label) · Allocated \(unit(group["allocatedBytes"])) · Created \(unit(group["createdBytes"])) · Net change \(unit(group["growthBytes"]))")
        }
        if let t = analysis["baselineAt"] as? Int { lines.append("Net changes since \(stamp(t))") }
        if analysis["resumable"] as? Bool == true { lines.append("Repeat the scan to continue. These are measured subtotals.") }
      }
      if !lines.isEmpty { lines.append("Surviving files can reflect other workloads and share blocks. Creation times cannot prove authorship.") }
      return lines
    }
    func growthLeader(_ data:ObjectMap) -> String? {
      guard let top = data["largestIncrease"] as? ObjectMap, let name = top["label"] as? String else { return nil }
      return "Largest increase since prior complete scan · \(name) · +\(unit(top["growthBytes"]))"
    }
    func scanComparison(_ data:ObjectMap) -> String? {
      guard let home = data["homeUsedChangeBytes"] as? Int, let tools = data["growthBytes"] as? Int else { return nil }
      func change(_ n:Int) -> String { (n > 0 ? "+" : "") + unit(n) }
      return "Between complete scans · AI folders \(change(tools)) · Home volume used \(change(home))"
    }
    func changes(_ data:ObjectMap) -> [String] {
      guard let comparison = data["balance"] as? ObjectMap, let gap = comparison["gapBytes"] as? Int,
            let from = comparison["from"] as? Int, let until = comparison["until"] as? Int else { return [] }
      let status = comparison["stale"] as? Bool == true ? " · historical" : ""
      var result = ["Change in home space used minus tool growth · \(unit(gap)) · \(stamp(from)) – \(stamp(until))\(status)"]
      if let peak = comparison["peak"] as? ObjectMap, let size = peak["gapBytes"] as? Int,
         let a = peak["from"] as? Int, let b = peak["until"] as? Int, a != from || b != until {
        result.append("Largest unexplained increase · \(unit(size)) · \(stamp(a)) – \(stamp(b))")
      }
      if let peak = comparison["peak"] as? ObjectMap, let samples = peak["observed"] as? ObjectMap,
         let a = samples["from"] as? Int, let b = samples["until"] as? Int {
        let kind = samples["ioKind"] as? String == "transfer" ? "AI transfers" : "AI process writes"
        let coverage = (samples["observerCoveragePct"] as? Double).map { String(format:"%.1f%%",$0) } ?? "—"
        result.append("During that rise · \(unit(samples["hostWriteBytes"])) host writes · \(unit(samples["aiWriteBytes"])) \(kind)")
        result.append("Direct \(unit(samples["directWriteBytes"])) · Child \(unit(samples["childWriteBytes"])) · Process coverage \(coverage)")
        if samples["ioKind"] as? String == "transfer" { result.append("Transfers can include network and device traffic.") }
        if samples["comparison"] as? String == "inclusive-children" { result.append("Earlier Linux counters can include children twice.") }
        result.append("Whole-machine activity and retained space are separate measurements.")
        result.append("Inspect this interval · agentmeter storage writers --since \(a) --until \(b) --whole-samples --by chain")
      }
      if comparison["scopeVerified"] as? Bool != true { result.append("Earlier scans lack a volume identity.") }
      return result + ["This difference has no confirmed owner. Use storage folders scan to investigate build files."]
    }
    if let rows = result["rows"] as? [ObjectMap], let note = result["note"] as? String {
      var lines = ["AI tool folders · \(result["state"] as? String ?? "unavailable")" +
                   (result["stale"] as? Bool == true ? " · stale" : "")]
      if let total = result["allocatedBytes"] as? Int {
        var amount = "Allocated \(unit(total))"
        if let pct = result["sharePct"] as? Double {
          amount += String(format:" · %.2f%% of used space",pct) + " (\(unit(result["usedBytes"])))"
        }
        if scanComparison(result) == nil, let growth = result["growthBytes"] as? Int { amount += " · Change \(unit(growth))" }
        lines.append(amount)
      }
      if let line = scanComparison(result) { lines.append(line) }
      lines += changes(result)
      if let line = growthLeader(result) { lines.append(line) }
      for row in rows {
        var line = "\(row["label"] as? String ?? "Folder") · \(unit(row["allocatedBytes"]))"
        if let growth = row["growthBytes"] as? Int { line += " · Change \(unit(growth))" }
        if let state = row["state"] as? String, state != "reported" { line += " · " + state }
        lines.append(line)
        lines += retained(row)
      }
      return (lines + [note]).joined(separator:"\n")
    }
    if let rows = result["folders"] as? [ObjectMap], result["scanned"] as? Bool == true {
      let output = evidence(rows)
      if !output.isEmpty && rows.allSatisfy({ $0["analysis"] != nil }) { return output.joined(separator:"\n") }
    }
    guard let s = result["summary"] as? ObjectMap else { return nil }
    let label = result["ioKind"] as? String == "transfer" ? "AI transfers":"AI-linked process writes"
    var lines = ["Host writes \(unit(s["hostWriteBytes"])) · \(label) \(unit(s["aiWriteBytes"]))",
                 "Direct \(unit(s["directWriteBytes"])) · Children \(unit(s["childWriteBytes"])) · AgentMeter \(unit(s["monitorWriteBytes"]))"]
    if let share = s["indirectPct"] as? Double {
      lines.append(String(format:"Child tools generated %.1f%% of measured ",share) + label + ".")
    }
    if let lost = s["lostProcessEndpoints"] as? Int {
      let count = (s["lostChildEndpoints"] as? Int).map(String.init) ?? "unknown"
      let status = s["endpointCoveragePartial"] as? Bool == true ? " · partial coverage" : ""
      lines.append("Missed final readings \(lost) · Child tools \(count)\(status)")
    }
    if let alert = result["writerFinding"] as? ObjectMap, let title = alert["title"] as? String,
       let detail = alert["detail"] as? String {
      lines.append("\(title) · \(detail) · \(unit(alert["writeBytes"]))")
    }
    if let p = s["aiSharePct"] as? Double {
      lines.append(String(format:"Matched process/host bytes %.1f%% over %.1f hours",p,Double(s["matchedSeconds"] as? Int ?? 0)/3600))
    }
    lines.append(String(format:"Host coverage %.1f%% · Process coverage %.1f%%",s["coveragePct"] as? Double ?? 0,s["observerCoveragePct"] as? Double ?? 0))
    if let footprint = result["footprint"] as? ObjectMap, footprint["allocatedBytes"] is Int {
      lines.append("AI data allocated \(unit(footprint["allocatedBytes"])) · \(footprint["state"] as? String ?? "")")
      if let line = scanComparison(footprint) { lines.append(line) }
      lines += changes(footprint)
      if let line = growthLeader(footprint) { lines.append(line) }
      for row in footprint["rows"] as? [ObjectMap] ?? [] where row["retained"] != nil {
        lines.append(row["label"] as? String ?? "Folder")
        lines += retained(row)
      }
    }
    if let hardware = result["devices"] as? ObjectMap,
       let volumes = hardware["volumes"] as? [ObjectMap], let drive = volumes.first {
      lines.append("Available \(unit(drive["availableBytes"])) of \(unit(drive["totalBytes"])) · Net space consumed \(unit(s["spaceChangeBytes"]))")
    }
    if let folders = result["folders"] as? ObjectMap { lines += evidence(folders["folders"] as? [ObjectMap] ?? []) }
    if let settings = result["budget"] as? ObjectMap, settings["weeklyBytes"] is Int {
      lines.append("7-day host writes \(unit(settings["hostBytes"])) of \(unit(settings["weeklyBytes"]))" +
                   (settings["warning"] as? Bool == true ? " · Check budget":""))
    }
    for row in result["writers"] as? [ObjectMap] ?? [] {
      lines.append("\(row["provider"] as? String ?? "") · \(row["name"] as? String ?? "") · \(row["role"] as? String ?? "") · \(unit(row["writeBytes"]))")
    }
    return (lines + (result["notes"] as? [String] ?? [])).joined(separator:"\n")
  }
}

enum StorageFile {
  static func read<T:Decodable>(_ type:T.Type, from url:URL) throws -> T? {
    guard fm.fileExists(atPath:url.path) else { return nil }
    let attrs = try fm.attributesOfItem(atPath:url.path)
    guard attrs[.type] as? FileAttributeType == .typeRegular,
          let n = attrs[.size] as? NSNumber, n.intValue > 0, n.intValue <= 262_144 else {
      throw EngineFailure("Expected a small local storage settings file.",2)
    }
    guard let data = HubRole.limited(url,262_144) else { throw EngineFailure("Unable to read storage settings.",2) }
    return try JSONDecoder().decode(T.self,from:data)
  }

  static func write<T:Encodable>(_ value:T, to url:URL) throws {
    let data = try JSONEncoder().encode(value)
    guard data.count <= 262_144 else { throw EngineFailure("Storage metadata exceeds the local size limit.",2) }
    try HubRole.write(data,url)
  }
}

struct StorageBudget:Codable {
  var schema = 1
  var weeklyBytes:Int?
  static var path:URL { support.appendingPathComponent("storage-budget.json") }
  static func read() throws -> Self {
    let value = try StorageFile.read(Self.self,from:path) ?? Self()
    guard value.schema == 1, value.weeklyBytes.map({ (1_000_000_000...100_000_000_000_000_000).contains($0) }) ?? true else {
      throw EngineFailure("Invalid write budget.",2)
    }
    return value
  }
  static func bytes(_ s:String) throws -> Int? {
    if s == "off" { return nil }
    let parts = s.split(separator:".",omittingEmptySubsequences:false)
    guard (1...2).contains(parts.count), s.utf8.count <= 10,
          parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy({ (48...57).contains($0) }) }),
          let whole = Int(parts[0]), whole <= 100000,
          parts.count == 1 || parts[1].count <= 3 else { throw EngineFailure(StorageCommand.help) }
    let fractional = parts.count == 1 ? "" : String(parts[1])
    let gb = whole*1000 + (Int(fractional + String(repeating:"0",count:3-fractional.count)) ?? 0)
    guard (1...100_000_000).contains(gb) else { throw EngineFailure("Use 0.001 to 100000 TB, or off.") }
    return gb*1_000_000_000
  }
  static func setting(_ bytes:Int?) -> String {
    guard let n = bytes else { return "off" }
    let gb = n/1_000_000_000
    var value = String(gb/1000)
    if gb%1000 != 0 {
      var suffix = String(format:"%03d",gb%1000)
      while suffix.last == "0" { suffix.removeLast() }
      value += "." + suffix
    }
    return value
  }
  static func command(_ args:[String],expected:String? = nil) throws -> ObjectMap {
    var options = args
    if let i = options.firstIndex(of:"--json") { options.remove(at:i) }
    let apply = options.contains("--apply")
    if let i = options.firstIndex(of:"--apply") { options.remove(at:i) }
    let changed = options.count == 2 && options[0] == "--weekly-tb"
    guard changed || (options.isEmpty && !apply) else { throw EngineFailure(StorageCommand.help) }
    let desired = changed ? try bytes(options[1]) : nil
    func perform() throws -> ObjectMap {
      let previous = try read()
      if let expected, expected != setting(previous.weeklyBytes) { throw FleetOperator.changed }
      let next = changed ? StorageBudget(weeklyBytes:desired) : previous
      if apply, next.weeklyBytes != previous.weeklyBytes { try StorageFile.write(next,to:path) }
      return ["schema":1,"weeklyBytes":next.weeklyBytes as Any? ?? NSNull(),"applied":apply,
              "previousBytes":previous.weeklyBytes as Any? ?? NSNull(),"days":7]
    }
    if !apply { return try perform() }
    try IndexDatabase.ensureDirectory(support)
    return try IndexLease.withLock(path,perform)
  }
}
