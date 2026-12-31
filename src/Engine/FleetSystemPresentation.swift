import Foundation

/// Presentation for one selected machine, built from the validated report.
/// Never open a controller archive or use this computer's runtime preferences.
struct FleetSystemPresentation {
  private typealias Row = ObjectMap
  private var cards = [Row]()
  private var sections = [Row]()
  private var links = [[String:String]]()
  private var notes = [String]()
  private var builds = [Row]()
  private var findings = [Row]()
  private var observations = [Row]()

  private var result: Row? {
    guard !cards.isEmpty || !sections.isEmpty || !builds.isEmpty || !notes.isEmpty else { return nil }
    var result:Row = ["cards":cards, "sections":sections, "links":links, "notes":notes, "builds":builds, "findings":findings]
    if !observations.isEmpty { result["observations"] = observations }
    return result
  }
  private static func number(_ raw: Any?) -> Double? {
    guard let n = raw as? NSNumber, !isBoolean(n), n.doubleValue.isFinite else { return nil }
    return n.doubleValue
  }
  private static func value(_ raw: Any?, _ unit: String = "") -> String {
    guard let n = number(raw) else { return "—" }
    if unit == "bytes" || unit == "bytes/s" || unit == "%" {
      return IncidentDisplay.measurement(n,unit)
    }
    if let exact = raw as? Int { return exact.formatted() + unit }
    let text = n != 0 && abs(n) < 0.001 ? String(format:"%.6g",n) : n.formatted(.number.precision(.fractionLength(0...3)))
    return text + unit
  }
  private static func time(_ raw: Any?) -> String {
    guard let at = raw as? Int, (1...4_102_444_800).contains(at) else { return "—" }
    return dateAt(at).formatted(date:.abbreviated,time:.shortened)
  }
  private static func flag(_ raw: Any?) -> String {
    guard let n = raw as? NSNumber, isBoolean(n) else { return "—" }
    return n.boolValue ? "Yes" : "No"
  }
  private static func masked(_ kind:String, _ raw:Any?) -> String {
    guard let id = raw as? String, FleetID.valid(id) else { return kind + " —" }
    return kind + " " + id.prefix(8)
  }
  private mutating func card(_ label:String, _ value:String, _ detail:String) {
    cards.append(["label":label, "value":value, "detail":detail])
  }
  private mutating func table(_ title:String, _ columns:[String], _ rows:[[String]],
                              series:[String] = [], bars:[[Any?]] = [], timeline:Bool = false) {
    guard !rows.isEmpty else { return }
    var group:Row = ["title":title, "columns":columns, "rows":rows]
    if bars.count == rows.count, !series.isEmpty, bars.allSatisfy({ $0.count == series.count }) {
      group["bars"] = bars.map { entry in entry.map { Self.number($0) as Any? ?? NSNull() } }
      group["series"] = series
      group["mode"] = timeline ? "time" : "groups"
    }
    sections.append(group)
  }
  private mutating func link(_ name:FleetToolQuery.Name) {
    links.append(["title":name.titles.title, "tool":name.rawValue, "group":""])
  }

  static func shared(_ name:FleetToolQuery.Name, report:ObjectMap) -> ObjectMap? {
    guard let at = report["timestamp"] as? Int, (1...4_102_444_800).contains(at) else { return nil }
    var page = Self()
    let transfers = report["platform"] as? String == "Windows"
    let observation = report["fresh"] as? Bool == true ? "At capture" : "Historical"
    switch name {
    case .savings,.local:
      page.card("Runtime CPU",value(report["runtimeCPUPercent"],"%"),observation + " · Host share")
      page.card("Runtime memory",value(report["runtimeMemoryBytes"],"bytes"),observation)
      let runtimes = (report["runtimes"] as? [String] ?? []).filter { LocalEngine.isLocal($0) }
      let tools = (report["tools"] as? [Row] ?? []).filter {
        guard let id = $0["id"] as? String, !id.utf8.contains(0) else { return false }
        return id == "Local AI" || LocalEngine.isLocal(id)
      }
      let labels = Set(runtimes + tools.compactMap { $0["id"] as? String }).sorted()
      let rows = labels.map { id -> [String] in
        let row = tools.first { $0["id"] as? String == id } ?? [:]
        return [id,value(row["processes"]),value(row["cpuPercent"],"%"),value(row["memoryBytes"],"bytes"),
                value(row["readBps"],"bytes/s"),value(row["writeBps"],"bytes/s"),value(row["gpuMsPerSecond"]," ms/s")]
      }
      page.table("Detected runtimes",["Runtime","Processes","CPU","Memory",transfers ? "Inbound":"Read",
                                      transfers ? "Outbound":"Written","GPU time"],rows)
      if labels.isEmpty { page.notes.append("No runtime names were recorded in this report.") }
      if transfers { page.notes.append("Process transfers include network and device activity.") }
      let samples = (report["history"] as? [[Int]] ?? []).suffix(60)
      var bins = [Int:Double]()
      for point in samples where point.count == 5 && point[0] > 0 && point[0] <= at && (0...1000).contains(point[4]) {
        bins[point[0]/60] = Double(point[4])/10
      }
      if let first = bins.keys.min(), bins.count > 1 {
        let minutes = Array(max(first,at/60-59)...(at/60))
        page.table("Runtime CPU by minute",["Time","CPU"],minutes.map {
          [time($0*60),value(bins[$0],"%")]
        },series:["Runtime CPU · %"],bars:minutes.map { [bins[$0]] },timeline:true)
      }
      if report["tokensPartial"] as? Bool != true, let usage = report["localUsage"] as? [[String:Int]],
         let savings = Savings(reported:usage) {
        let periods = savings.periods.map { period -> Row in
          var row:Row = period.numeric
          row["period"] = period.id
          row["total"] = period.counts.total
          return row
        }
        page.tokenTable(periods,prices:false)
      }
      let usage = tools.compactMap { item -> [String]? in
        guard let name = item["id"] as? String, let count = item["records"] as? Int, count > 0 else { return nil }
        let reads = CacheReading(item["cached"] as? Int ?? -1,known:item["cacheKnown"] as? Int,records:count)
        return [name,value(item["input"]),reads.label,value(item["output"]),value(count)]
      }
      page.table("Local AI feed since reporter midnight",["Tool","Input","Cache reads","Output","Records"],usage)
      if !usage.isEmpty && report["tokensPartial"] as? Bool == true { page.notes.append("Local usage coverage is partial.") }
      if !usage.isEmpty || report["localUsage"] != nil { page.notes.append(LabCommand.originNote) }
      page.notes.append("Runtime activity alone cannot establish how many tokens a model generated.")
    case .diagnose:
      let labels = ["cpuPct":"AI CPU","memoryBytes":"AI memory","writeBps":transfers ? "AI transfers":"AI writes",
                    "runtimeCPUPercent":"Runtime CPU","coverage":"Report coverage"]
      let rows = (report["diagnostics"] as? [Row] ?? []).compactMap { item -> [String]? in
        guard let metric = item["metric"] as? String, let title = labels[metric] else { return nil }
        let unit = item["unit"] as? String == "percent" ? "%" : item["unit"] as? String ?? ""
        let state = (item["state"] as? String ?? "unknown").replacingOccurrences(of:"-",with:" ")
        if state != "within range", let action = item["action"] as? String {
          let message = state == "insufficient" ? action : title + " · " + action
          if !page.notes.contains(message) { page.notes.append(message) }
          let targets = ["cpuPct":"cpu","runtimeCPUPercent":"cpu","memoryBytes":"ram","writeBps":"disk","coverage":"settings"]
          let current = report["fresh"] as? Bool == true
          let warning = current && ["high","increase","partial"].contains(state)
          var finding:Row = ["check":title,"reading":current ? state : "Historical · " + state,
                             "severity":warning ? "warning":"info","hint":action]
          finding["target"] = targets[metric]
          page.observations.append(finding)
        }
        return [title,state,value(item["recentMedian"],unit),value(item["baselineMedian"],unit),
                value(item["recentSamples"]) + " / " + value(item["baselineSamples"])]
      }
      page.table("Recent and baseline medians",["Signal","Status","Last 5 min","Prior 15 min","Samples"],rows)
      page.card("Linked processes",value(report["linked"]),observation)
      page.card("Measured processes",value(report["measured"]),observation)
    default: return nil
    }
    let status = report["fresh"] as? Bool == true ? "Shared reading" : "Historical shared reading"
    page.notes.insert(status + " · " + time(at),at:0)
    return page.result
  }

  private mutating func tokenTable(_ rows:[Row], prices:Bool) {
    let periods = rows.prefix(4).compactMap { $0["period"] as? String }
    guard !periods.isEmpty, periods.count == rows.count else { return }
    let labels = [("Tokens","total"),("Fresh input","input"),("Cache reads","cached"),("Output","output"),
                  ("Requests","records"),("Long prompts","longPrompts"),("Long input","longInput"),
                  ("Long cache reads","longCached"),("Long output","longOutput")]
    table("Local AI feed for comparison",["Measurement"] + periods,labels.map { label,key in
      [label] + rows.map { Self.value($0[key]) }
    })
    guard prices else { return }
    let quotes = ClaudePrice.list.map { price in
      [price.name] + rows.map { row -> String in
        let costs = row["cost"] as? Row
        return Self.number(costs?[price.name]).map(ClaudePrice.dollars) ?? "—"
      }
    }
    table("Estimated Claude API equivalent",["USD · List prices"] + periods,quotes)
    notes.append("These estimates cover the same feed. Actual costs depend on the provider and subscription. " + LabCommand.originNote)
  }

  static func managed(_ name:FleetToolQuery.Name,report:ObjectMap,platform:String) -> ObjectMap? {
    var page = Self()
    let transfer = platform == "Windows"
    let rows = report["rows"] as? [Row] ?? []
    switch name {
    case .savings:
      page.tokenTable(report["periods"] as? [Row] ?? [],prices:true)
      if page.sections.isEmpty { page.notes.append("There are no recorded local requests in this report.") }
      page.link(.local)
    case .local:
      page.card("Configured",flag(report["configured"]),"Usage feed")
      page.card("Readable",flag(report["readable"]),"On this machine")
      page.link(.savings)
    case .diagnose:
      let monitor = report["monitor"] as? Row ?? [:]
      page.card("AgentMeter CPU",value(monitor["cpuPct"],"%"),"Share of this machine")
      page.card("AgentMeter memory",value(monitor["memoryBytes"],"bytes"),"Process footprint")
      page.card(transfer ? "Transfers":"Process writes",value(monitor["writeBps"],"bytes/s"),"AgentMeter")
      page.card("Unreadable sources",value(report["readErrors"]),time(report["asOf"]))
      let issues = report["diagnostics"] as? [Row] ?? []
      // Route only fixed finding identifiers. A reporter cannot supply an
      // arbitrary destination, instruction or action.
      page.observations = issues.map { item in
        let label = item["check"] as? String ?? "Source check"
        let target:String, hint:String
        switch label {
        case "High AI CPU","System thermal state","Process CPU","Sampling":
          target = "cpu"; hint = "Compare AI load with the whole computer in Performance."
        case "High AI memory":
          target = "ram"; hint = "Compare memory usage by process in Performance."
        case "High AI writes","Host disk","Process I/O","Rate sampling":
          target = "disk"; hint = "Check coverage and the busiest writers in Storage."
        case "Agents to review","Busy signal":
          target = "agents"; hint = "Check for stalled tasks and unanswered prompts."
        case "Indexing","Session tokens increased":
          target = "history"; hint = "Review recent usage and collection gaps."
        default:
          target = "settings"; hint = "Check collection settings on this computer."
        }
        return ["check":label,"severity":item["severity"] as? String == "warning" ? "warning":"info",
                "target":target,"hint":hint]
      }
      page.table("Current observations",["Check","Severity"],issues.map {
        [$0["check"] as? String ?? "Source check",$0["severity"] as? String ?? "—"]
      })
      if issues.isEmpty { page.notes.append("No findings were included in this snapshot.") }
      if report["linkedProcesses"] != nil {
        page.table("AI process activity",["Scope","Processes",transfer ? "Outbound":"Writes"],[
          ["All linked",value(report["linkedProcesses"]),value(report["writeBps"],"bytes/s")],
          ["Direct",value(report["directProcesses"]),value(report["directWriteBps"],"bytes/s")],
          ["Child processes",value(report["childProcesses"]),value(report["childWriteBps"],"bytes/s")]
        ])
        page.table("Host measurements",["AI CPU","AI memory",transfer ? "Inbound":"Reads","Host writes"],[
          [value(report["cpuPct"],"%"),value(report["memoryBytes"],"bytes"),
           value(report["readBps"],"bytes/s"),value(report["diskWriteBps"],"bytes/s")]
        ])
      }
      page.thresholds(report)
      if transfer { page.notes.append("Windows transfers can include network and device activity.") }
      page.link(.alerts)
      page.link(.index)
    case .settings:
      page.card("Automatic polling",value(report["pollSeconds"]," s"),"Suspended · " + flag(report["suspended"]))
      page.card("Enabled sources",value(report["enabledSources"]),value(report["sources"]) + " configured")
      page.card("Child tracking",flag(report["includeChildren"]),time(report["asOf"]))
      page.thresholds(report)
      page.link(.sources)
      page.link(.accounts)
      page.notes.append("Source folders and sign-in details stay on the selected machine. Display preferences belong to each desktop.")
    case .incidents,.incidentCosts:
      page.card("Findings",value(report["matches"]),name == .incidentCosts ? "Cost alerts only" : "Excludes cost alerts")
      page.card("Active",value(report["active"]),value(report["suppressed"]) + " suppressed")
      page.card("Checks",value(report["assessed"]),report["replay"] as? Bool == true ? "Replay" : "At capture")
      page.incidents(rows)
      if let overhead = report["overhead"] as? Row {
        page.table("AgentMeter median",["CPU","Memory",transfer ? "Transfers":"Writes"],[
          [value(overhead["cpuPercent"],"%"),value(overhead["memoryBytes"],"bytes"),
           value(overhead["writeBytesPerSecond"],"bytes/s")]
        ])
      }
      page.link(name == .incidents ? .incidentCosts : .incidents)
    case .lab,.compare,.devices:
      page.lab(name,report:report)
    default: return nil
    }
    return page.result
  }
  private mutating func thresholds(_ report:Row) {
    guard let limits = report["thresholds"] as? Row else {
      notes.append("The selected report does not include resource thresholds.")
      return
    }
    table("Resource thresholds",["CPU","Memory","Writes"],[
      [Self.value(limits["cpuPct"],"%"),Self.value(limits["ramPct"],"%"),Self.value(limits["writeMBps"]," MB/s")]
    ])
  }

  private mutating func incidents(_ rows:[Row]) {
    for (index,row) in rows.enumerated() {
      guard let code = row["rule"] as? String, let rule = IncidentObservation.Rule(rawValue:code) else { continue }
      let title = rule.rawValue.replacingOccurrences(of:"-",with:" ").capitalized
      let unit = row["unit"] as? String ?? ""
      let observed = Self.number(row["observed"]), baseline = Self.number(row["baseline"])
      var finding:Row = ["index":index,"title":title,"state":row["state"] as? String ?? "—",
                         "severity":row["severity"] as? String ?? "—","confidence":row["confidence"] as? String ?? "—",
                         "observed":IncidentDisplay.measurement(observed,unit),
                         "baseline":IncidentDisplay.measurement(baseline,unit)]
      if let observed, let baseline, observed >= 0, baseline >= 0 {
        let peak = max(observed,baseline)
        finding["observedFraction"] = peak > 0 ? observed/peak : 0
        finding["baselineFraction"] = peak > 0 ? baseline/peak : 0
      }
      findings.append(finding)
    }
    if rows.isEmpty { notes.append("No findings in the available observations. Review coverage before drawing conclusions.") }
  }

  private mutating func lab(_ name:FleetToolQuery.Name, report:Row) {
    if name == .devices {
      let devices = report["devices"] as? [Row] ?? []
      if devices.isEmpty {
        notes.append("The selected device check returned no measurements.")
        let adapters = report["adapters"] as? Row ?? [:]
        table("Sensor access",["Adapter","Status"],adapters.keys.sorted().map { [$0,adapters[$0] as? String ?? "—"] })
      }
      for (i,device) in devices.enumerated() {
        let label = (device["source"] as? String ?? "Device") + " " + String(i+1)
        table(label + " · " + (device["state"] as? String ?? "—"),["Busy","VRAM used","VRAM total","Temperature","Power"],[
          [Self.value(device["busyPct"],"%"),Self.value(device["vramUsedBytes"],"bytes"),
           Self.value(device["vramTotalBytes"],"bytes"),Self.value(device["temperatureC"]," °C"),Self.value(device["powerW"]," W")]
        ])
        if let scope = device["powerScope"] as? String { notes.append(label + " · " + scope) }
        if let worker = device["workerMemory"] as? Row {
          table(label + " · Worker VRAM",["Measured","Eligible","Memory"],[
            [Self.value(worker["measured"]),Self.value(worker["eligible"]),Self.value(worker["bytes"],"bytes")]
          ])
        }
      }
      notes.append("Device sensors · " + Self.time(report["sampledAt"]))
      link(.lab)
      return
    }
    let compare = name == .compare
    let rows = report["rows"] as? [Row] ?? []
    card("Observations",Self.value(report["observations"]),"Local AI feed")
    card("Remote excluded",Self.value(report["remoteExcluded"]),"Marked by Ollama")
    notes.append(LabCommand.originNote)
    if compare {
      card("Unmatched",Self.value(report["unmatchedRequests"]),"Excluded from pairs")
    } else {
      card("Missing metadata",Self.value(report["withoutMetadata"]),"At collection")
    }
    if report["incompleteHistory"] as? Bool == true { notes.append("History is incomplete. Findings may be unavailable.") }
    for (index,row) in rows.enumerated() {
      let runtime = row["runtime"] as? String ?? "Runtime"
      let version = row["runtimeVersion"] as? String
      var labels = [runtime + (version.map { " " + $0 } ?? ""), Self.masked("Model",row["model"])]
      if row["state"] != nil { labels.append(row["state"] as? String ?? "—") }
      if row["cohortID"] != nil { labels.append(Self.masked("Configuration",row["cohortID"])) }
      let title = labels.joined(separator:" · ")
      var measurements = Self()
      let context = Self.value(row["contextTokens"]," context tokens")
      var details = [context]
      for (key,label) in [("hardwareID","Host"),("backendID","Backend"),("quantizationID","Precision")] where row[key] != nil {
        details.append(Self.masked(label,row[key]))
      }
      if row["lastAt"] != nil { details.append("Last observed " + Self.time(row["lastAt"])) }
      let subtitle = details.joined(separator:" · ")
      let metrics = row["metrics"] as? [String:Row] ?? [:]
      var percentiles = [[String]]()
      var selectable = [["key":"completed","label":"Completions"]]
      if let item = row["efficiency"] as? Row, let value = item["value"] as? String,
         let detail = item["detail"] as? String {
        measurements.card("Output tokens/J",value,"Exporter-attributed request energy")
        measurements.notes.append(detail)
      }
      for guide in LabStatistics.guide {
        guard let key = guide["key"], let metric = metrics[key] else { continue }
        let unit = guide["unit"] ?? ""
        let label = (guide["label"] ?? key) + (unit.isEmpty ? "" : " · " + unit)
        if compare {
          let old = metric["before"] as? Row ?? [:], new = metric["after"] as? Row ?? [:]
          percentiles.append([label,Self.value(old["p50"]),Self.value(new["p50"]),Self.value(old["p95"]),
                              Self.value(new["p95"]),Self.value(metric["medianChangePct"],"%"),metric["state"] as? String ?? "—"])
        } else {
          let fields = ["samples","p50","p90","p95","p99"].map { Self.value(metric[$0]) }
          percentiles.append([label] + fields)
          if ["decode-tps","prefill-tps","reported-tps","ttft-ms","queue-ms","load-ms"].contains(key) {
            selectable.append(["key":key,"label":label])
          }
        }
      }
      if compare {
        let assessment = (row["assessment"] as? String ?? "Unknown").replacingOccurrences(of:"-",with:" ")
        measurements.notes.append(assessment + " · " + (row["confidence"] as? String ?? "Unknown") + " confidence")
        measurements.table("Comparable requests",["Before","After","Concurrent","Waiting"],[
          [Self.value(row["beforeRequests"]),Self.value(row["afterRequests"]),Self.value(row["concurrency"]),Self.value(row["queueDepth"])]
        ])
        measurements.table("Before and after",["Metric","P50 before","P50 after","P95 before","P95 after","Change","Assessment"],percentiles)
      } else {
        measurements.card("Requests",Self.value(row["requests"]),Self.value(row["completed"]) + " completed")
        measurements.card("Decode · tok/s",Self.value(row["weightedDecodeTPS"]),"Weighted output")
        measurements.card("Prefill · tok/s",Self.value(row["weightedPrefillTPS"]),"Weighted input")
        measurements.card("Failures",Self.value(row["failures"]),Self.value(row["outOfMemory"]) + " out of memory")
        measurements.table("Request starts",["Cold","Warm","Unknown","Restarts","Energy"],[
          [Self.value(row["cold"]),Self.value(row["warm"]),Self.value(row["unknownStart"]),
           Self.value(row["restarts"]),Self.value(row["energyWh"]," Wh")]
        ])
        measurements.table("Request percentiles",["Measurement","Samples","P50","P90","P95","P99"],percentiles)
      }
      builds.append(["index":index,"label":title,"subtitle":subtitle,"choices":selectable,
                     "panel":measurements.result ?? [:]])
    }
    if name != .lab { link(.lab) }
    if name != .compare { link(.compare) }
    link(.devices)
  }
}
