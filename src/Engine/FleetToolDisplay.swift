import Foundation

/// Format reports on the controller. An inspected machine supplies projected
/// measurements, never menus, captions, actions or navigation instructions.
struct FleetToolDisplay {
  typealias Row = ObjectMap
  let query:FleetToolQuery
  let result:Row
  var rows = [Row]()
  var notes = [String]()
  var partial = false

  private func records(_ name:String) -> [Row] { result[name] as? [Row] ?? [] }
  private func object(_ name:String) -> Row { result[name] as? Row ?? [:] }
  private func number(_ input:Any?,_ suffix:String = "") -> String {
    guard let value = input as? NSNumber, !isBoolean(value) else { return "—" }
    if let count = value as? Int { return count.formatted() + suffix }
    let n = value.doubleValue
    if abs(n) > 0 && abs(n) < 0.001 { return String(format:"%.6g",n) + suffix }
    return n.formatted(.number.precision(.fractionLength(0...3))) + suffix
  }
  private func cost(_ v:Any?) -> String {
    guard let n = v as? NSNumber, !isBoolean(n) else { return "—" }
    let x = n.doubleValue
    if x != 0 && abs(x) < 0.000001 { return x < 0 ? "−<$0.000001" : "<$0.000001" }
    return x.formatted(.currency(code:"USD").precision(.fractionLength(2...6)))
  }
  private func size(_ input:Any?) -> String {
    guard let value = input as? NSNumber, !isBoolean(value) else { return "—" }
    for (scale,unit) in [(1e12," TB"), (1e9," GB"), (1e6," MB"), (1e3," kB")] where abs(value.doubleValue) >= scale {
      return number(value.doubleValue/scale,unit)
    }
    return number(value," B")
  }
  private func bool(_ input:Any?) -> String {
    guard let value = input as? Bool else { return "—" }
    return value ? "Yes" : "No"
  }
  private func time(_ v:Any?) -> String {
    guard let timestamp = v as? Int, (1...4_102_444_800).contains(timestamp) else { return "—" }
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    return formatter.string(from:Date(timeIntervalSince1970:Double(timestamp)))
  }
  private func text(_ value:Any?) -> String { value as? String ?? "—" }
  private func masked(_ label:String,_ value:Any?) -> String {
    guard let id = value as? String else { return label }
    return FleetID.valid(id) ? label + " " + id.prefix(8) : id
  }
  private mutating func show(_ title:String,_ value:String,_ note:String) {
    rows.append(["title":title,"value":value,"note":note])
  }
  private func group(_ row:Row) -> String {
    masked(query.by?.capitalized ?? "Group",row["key"])
  }
  private func mix(_ record:Row) -> String {
    "\(number(record["input"])) input · \(number(record["cached"])) cached · \(number(record["output"])) output"
  }

  mutating func render(stale:Bool,platform:String) -> Row {
    let summary = object("summary"), total = object("overall"), coverage = object("coverage")
    let archive = coverage["archive"] as? Row ?? [:]
    let ranged = query.name.period || query.name == .incidents || query.name == .finance
    let rangeStart = result["from"] ?? result["since"]
    if ranged, rangeStart != nil {
      notes.append("\(time(rangeStart)) – \(time(result["until"])) · End excluded · Controller time zone")
    }
    if stale { notes.append("Historical snapshot. Check the observation time before acting.") }
    partial = [result,coverage,archive,summary].contains { $0["partial"] as? Bool == true } ||
      (coverage["gapSeconds"] as? Int ?? 0) > 0
    if result["truncated"] as? Bool == true || result["limited"] as? Bool == true {
      notes.append("Some groups are outside this list. Refine the period or increase the limit.")
    }
    let transfer = platform == "Windows"
    let processLabel = transfer ? "AI transfers" : "AI process writes"
    let data = records("rows")
    switch query.name {
    case .summary:
      show("Estimated activity",number(result["estimatedAgents"]),"\(number(result["busy"])) busy · \(number(result["recentCount"])) recent")
      show("Tokens today",number(result["totalToday"]),"\(number(result["perMinute"])) per minute · Snapshot \(time(result["asOf"]))")
    case .agents:
      show("Active sessions",number(result["estimatedAgents"]),"\(number(result["busy"])) busy · \(number(result["terminalJobs"])) terminal jobs")
      for entry in records("sessions") {
        show(masked("Session",entry["id"]),number(entry["tokens"])," \(text(entry["state"])) · \(masked("Model",entry["model"])) · \(time(entry["last"]))")
      }
    case .tree:
      show("Total tokens",number(total["total"]),"\(number(total["records"])) records · Add direct values only")
      for entry in data {
        let direct = entry["direct"] as? Row ?? [:], inclusive = entry["inclusive"] as? Row ?? [:]
        let name = masked(text(entry["kind"]).capitalized,entry["id"])
        let amount = entry["kind"] as? String == "process" ? size(direct["writtenBytes"]) : number(direct["total"])
        let basis = entry["kind"] as? String == "process" ? (transfer ? "transfers" : "writes") : "tokens"
        var note = "\(text(entry["state"])) · Direct \(basis) · \(number(inclusive["total"])) inclusive tokens"
        if let parent = entry["parent"] { note += " · " + masked("Parent",parent) }
        show(name,amount,note)
      }
    case .history:
      for entry in data { show(time(entry["start"]),number(entry["total"]),"Tokens in \(query.by ?? "1d")") }
    case .tokens:
      for (label,key) in [("Today","today"),("Seven days","week")] {
        let value = object(key)
        show(label,number(value["total"]),mix(value))
      }
      for value in data { show(masked("Account",value["key"]),number(value["total"]),mix(value)) }
    case .accounts:
      for account in records("accounts") {
        show(masked(text(account["provider"]).capitalized,account["account"]),number(account["total"]),mix(account))
      }
    case .quotas:
      for entry in records("windows") {
        let span = entry["minutes"] as? Int == 300 ? "5h" : "7d"
        let label = masked("Account",entry["account"]) + " · " + span
        show(label,number(entry["remainingPct"],"%"),"\(text(entry["state"])) · Observed \(time(entry["observed"])) · Reset \(time(entry["reset"]))")
      }
      notes.append("Remaining allowance at the time of the reading. A missing percentage is unknown.")
    case .analytics:
      let label = query.metric ?? "total"
      for (index,item) in ([total]+data).enumerated() {
        let prior = item["previous"] as? Row
        let title = index == 0 ? "Overall" : group(item)
        show(title,number(item["value"]),"\(label) · \(number(item["known"]))/\(number(item["records"])) reported · Previous \(number(prior?["value"]))")
      }
    case .query, .models:
      show("Total tokens",number(total["total"]),mix(total))
      for item in data {
        var note = mix(item)
        if query.name == .models { note += " · \(number(item["decode-tps"])) decode tok/s" }
        show(group(item),number(item["total"]),note)
      }
    case .tps:
      show("Observed output",number(result["observedTPS"]," tok/s"),"Last complete minute")
      for item in data {
        show(masked("Model",item["key"]),number(item["observedTPS"]," tok/s"),"\(number(item["decodeTPS"])) decode tok/s · \(number(item["decodeSamples"])) measurements")
      }
    case .impact, .disk:
      show("Host writes",size(result["diskWrite"]),"\(number(result["diskWriteSamples"])) measured intervals")
      show(processLabel,size(result["written"]),"\(size(result["direct"])) direct · \(size(result["children"])) child tools")
      show("Average AI CPU",number(result["averageCPUPercent"],"%"),"\(number(result["averageCPUCores"])) cores · Peak \(number(result["peakCPUPercent"],"%"))")
      show("Peak AI memory",size(result["peakMemoryBytes"]),"\(number(result["samples"])) samples")
      show("Coverage",number(coverage["measuredSeconds"]," s"),"\(number(coverage["gapSeconds"])) missing seconds")
      if transfer { notes.append("Windows process transfers can include network and device I/O.") }
      if result["legacyProcessIO"] as? Bool == true { notes.append("Earlier Linux process counters can include completed children more than once.") }
    case .diagnose:
      let monitor = object("monitor")
      show("AgentMeter CPU",number(monitor["cpuPct"],"%"),"\(size(monitor["memoryBytes"])) memory")
      show("Unreadable sources",number(result["readErrors"]),"Last sample \(time(result["asOf"]))")
      for entry in records("diagnostics") {
        show("Finding",text(entry["severity"]),"Inspect details on the reporting machine.")
      }
    case .incidents:
      show("Findings",number(result["matches"]),"\(number(result["assessed"])) assessments · Cost-specific alerts excluded")
      for item in data {
        let name = text(item["rule"]).replacingOccurrences(of:"-",with:" ").capitalized
        show(name,number(item["observed"]),"\(text(item["severity"])) · Baseline \(number(item["baseline"])) · \(number(item["samples"])) observations")
      }
    case .lab:
      if result["state"] as? String == "no-source" { notes.append("No local AI source is configured.") }
      show("Observations",number(result["observations"]),"\(number(result["remoteExcluded"])) remote excluded")
      for item in data {
        let stats = item["metrics"] as? [String:Row] ?? [:]
        let p95 = stats["ttft-ms"]?["p95"]
        let label = text(item["runtime"]) + " · " + masked("Model",item["model"])
        let info = "\(number(item["completed"])) completed · \(number(item["failures"])) failures · P95 first token \(number(p95," ms"))"
        show(label,number(item["weightedDecodeTPS"]," tok/s"),info)
      }
    case .finance:
      show("API equivalent",cost(total["estimatedUSD"]),"\(number(total["pricedRecords"])) priced · \(number(total["unpricedRecords"])) unpriced")
      show("Bills entered",cost(object("observed")["billedUSD"]),"Ledger entries only")
      show("Monthly fees",cost(object("subscriptions")["monthlyUSD"]),"Configured subscriptions")
      let local = object("local")
      show("Local operating cost",cost(local["operatingUSD"]),"Measured lower bound \(cost(local["minimumOperatingUSD"]))")
      for item in data {
        show(group(item),cost(item["estimatedUSD"]),"\(number(item["records"])) records · \(number(item["unpricedRecords"])) unpriced")
      }
    case .prices:
      for item in data {
        guard let rates = item["rates"] as? [Double], rates.count == 8 else { continue }
        show(masked("Model",item["model"]),cost(rates[0]),"Input per million · \(cost(rates[1])) cached · \(cost(rates[2])) output")
      }
    case .savings:
      for item in records("periods") {
        let rates = (item["cost"] as? Row ?? [:]).sorted { $0.key < $1.key }
        let info = rates.map { $0.key + " " + cost($0.value) }.joined(separator:" · ")
        show(text(item["period"]),number(item["total"]," tokens"),info)
      }
      notes.append("Separate API scenarios. These amounts are not additive.")
    case .storage, .writers:
      show("Host writes",size(summary["hostWriteBytes"]),"\(number(summary["coveragePct"],"%")) coverage")
      show(processLabel,size(summary["aiWriteBytes"]),"\(size(summary["directWriteBytes"])) direct · \(size(summary["childWriteBytes"])) child tools")
      for entry in data { show(text(entry["title"]),size(entry["writeBytes"]),text(entry["subtitle"])) }
      notes += result["notes"] as? [String] ?? []
    case .health:
      for volume in records("volumes") {
        show(text(volume["role"]).capitalized,size(volume["availableBytes"]),"Available of \(size(volume["totalBytes"]))")
      }
      for item in records("devices") {
        let label = text(item["source"])
        show(label,number(item["percentUsed"],"%"),"Endurance used · \(text(item["health"])) · \(time(item["sampledAt"]))")
        show("Lifetime host writes",size(item["hostBytesWritten"]),"\(number(item["temperatureC"]," °C")) · \(number(item["mediaErrors"])) media errors")
        if item["state"] as? String == "stale" { partial = true }
      }
      if records("devices").isEmpty { notes.append("The target has no saved health reading.") }
      notes.append("Wear is a drive-wide estimate. Lifetime bytes are device counters, not AI totals.")
    case .footprint:
      show("Known AI allocation",size(result["allocatedBytes"]),"\(text(result["state"])) · Measured \(time(result["at"]))")
      for item in data { show(text(item["label"]),size(item["allocatedBytes"]),"Change \(size(item["growthBytes"]))") }
    case .folders:
      for item in records("folders") {
        show(masked("Folder",item["id"]),size(item["allocatedBytes"]),"\(text(item["state"])) · Change \(size(item["allocatedGrowthBytes"])) · \(time(item["lastScan"]))")
        for category in item["categories"] as? [Row] ?? [] {
          show("  " + text(category["name"]),size(category["allocatedBytes"]),"Change \(size(category["allocatedGrowthBytes"]))")
        }
      }
      notes.append("Folder growth alone cannot establish which process produced a file.")
    case .budget:
      show("Weekly threshold",size(result["weeklyBytes"]),"Host \(size(result["hostBytes"])) · \(number(result["hostPct"],"%")) of threshold")
      show(processLabel,size(result["aiBytes"]),"\(number(result["observerSeconds"])) seconds measured")
    case .sources:
      for item in records("sources") {
        show(masked("Source",item["key"]),text(item["state"]),"Configured source · Path withheld")
      }
    case .index:
      show("Archive present",bool(result["exists"]),"Recorded events \(time(coverage["firstEvent"])) – \(time(coverage["lastEvent"]))")
      show("Schema version",number(result["currentVersion"]),"Target \(number(result["targetVersion"])) · Migration required \(bool(result["migrationRequired"]))")
      show("Coverage",text(coverage["state"]),"Last indexed \(time(coverage["lastIndexed"])) · \(number(coverage["unreadable"])) unreadable")
    case .settings:
      let thresholds = object("thresholds")
      show("Automatic polling",number(result["pollSeconds"]," s"),"Suspended \(bool(result["suspended"]))")
      show("Enabled sources",number(result["enabledSources"]),"Of \(number(result["sources"])) configured")
      show("Child tracking",bool(result["includeChildren"]),"Observed \(time(result["asOf"]))")
      show("Resource thresholds",number(thresholds["cpuPct"],"% CPU"),"\(number(thresholds["ramPct"],"% RAM")) · \(number(thresholds["writeMBps"]," MB/s"))")
    case .local:
      show("Configured",bool(result["configured"]),"Usage feed readable \(bool(result["readable"]))")
    }
    return ["title":query.name.titles.title,"subtitle":query.name.titles.description,"partial":partial,
            "rows":rows,"notes":notes]
  }
}
