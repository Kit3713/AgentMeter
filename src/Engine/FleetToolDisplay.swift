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
  private func cents(_ v:Any?) -> String {
    guard let amount = v as? Int else { return "—" }
    return cost(Double(amount)/100)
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
  private mutating func retainedStorage(_ item:Row) {
    guard let detail = item["retained"] as? Row else { return }
    let previous = detail["baselineAt"] as? Int
    let heading = detail["partial"] as? Bool == true ? "Partial metadata scan" : "File metadata"
    for row in detail["rows"] as? [Row] ?? [] {
      var note = "\(heading) · \(time(detail["at"])) · \(number(row["files"])) files · \(size(row["logicalBytes"])) logical"
      if let previous { note += " · Change \(size(row["growthBytes"])) since \(time(previous))" }
      show("  " + text(row["name"]),size(row["allocatedBytes"]),note)
    }
    let caveat = "Subtotals are included in each folder. Shared blocks and other workloads can affect the numbers."
    if !notes.contains(caveat) { notes.append(caveat) }
  }
  private mutating func action(_ kind:String,_ item:Row) {
    guard let id = item["id"] as? String, FleetID.valid(id), !rows.isEmpty else { return }
    let last = rows.count-1
    rows[last]["actionID"] = id
    rows[last]["actionKind"] = kind
    rows[last]["state"] = item["state"] as? String
    if kind == "folder", let analysis = item["analysis"] as? Row {
      rows[last]["resumable"] = analysis["resumable"] as? Bool
    }
  }
  /// Only copied opaque IDs. The controller chooses the destination report
  /// and revalidates all filters before retrieving a second page.
  private mutating func selectors(_ fields:[String:Any?]) {
    guard let index = rows.indices.last else { return }
    var filters = [String:String]()
    for (field,item) in fields {
      if let value = item as? String, FleetID.valid(value) { filters["--"+field] = value }
    }
    guard !filters.isEmpty else { return }
    rows[index]["filters"] = filters
    let lines = Dictionary(grouping:filters.keys,by:{ filters[$0] ?? "" }).map { id,names in
      names.sorted().joined(separator:" / ") + " " + id
    }
    rows[index]["note"] = ([text(rows[index]["note"])] + lines.sorted()).joined(separator:"\n")
  }
  private mutating func groupSelector(_ item:Row) {
    switch query.by ?? "account-model" {
    case "model": selectors(["model":item["key"],"left":item["key"],"right":item["key"]])
    case "account-model","provider-model": selectors(["left":item["key"],"right":item["key"]])
    case "account","session","helper","agent","project","task": selectors([query.by ?? "":item["key"]])
    default: break
    }
  }
  private func group(_ row:Row) -> String {
    if row["unassigned"] as? Bool == true { return "Unassigned" }
    return masked(query.by?.capitalized ?? "Group",row["key"])
  }
  private func mix(_ record:Row) -> String {
    "\(number(record["input"])) input · \(number(record["cached"])) cached · \(number(record["output"])) output"
  }
  private func measurement(_ item:Row) -> String {
    guard query.details, let data = item["distributions"] as? Row else { return "" }
    var parts = [String]()
    for (key,label) in [("ttft-ms","First token"),("turn-ms","Turn"),("decode-tps","Decode"),("inputWithReads","Input")] {
      guard let dist = data[key] as? Row, let p95 = dist["p95Bin"] as? Int,
            let bounds = dist["upperInclusive"] as? [Int], let last = bounds.last else { continue }
      let range = bounds.indices.contains(p95) ? "≤ " + number(bounds[p95]) : "> " + number(last)
      parts.append(label + " P95 " + range + " " + text(dist["unit"]) + " · " + number(dist["samples"]) + " samples")
    }
    return parts.isEmpty ? "" : "\n" + parts.joined(separator:"\n")
  }
  /// Translate a validated rule into controller-owned guidance. A report
  /// never supplies free-form instructions or local session descriptions.
  private func guidance(_ rule:IncidentObservation.Rule) -> (cause:String,step:String) {
    switch rule {
    case .failures,.blocks:
      return ("Several stops in one session may have different causes.",
              "Review the session’s stop reasons and tool handoffs before retrying.")
    case .agent:
      return ("A busy session can be waiting for approval, running a long operation or missing events.",
              "Check for a prompt and compare the next activity sample before concluding the session stalled.")
    case .subprocess:
      return ("An active job with quiet counters may be waiting for input, a lock or the network.",
              "Check the terminal and the execution tree. Confirm progress with another sample.")
    case .tokens:
      return ("Larger prompts, longer responses or more sessions can raise token use.",
              "Compare input, output and active sessions over the same periods.")
    case .cache:
      return ("A changed prefix, cache expiry or a new task can reduce cache reuse.",
              "Compare fresh and cached input for the affected sessions.")
    case .cost:
      return ("Volume, cache misses or a rate change can raise the API estimate.",
              "Compare cost components and dated prices. Check actual billing separately.")
    case .speed:
      return ("Other workloads or thermal limits can slow similar requests.",
              "Compare matched requests and device load in Model lab before attributing a slowdown to an update.")
    case .runtimeFailure:
      return ("The runtime reported failed requests that may have different causes.",
              "Review the runtime and client error counts for the affected model.")
    case .oom:
      return ("Model allocations or concurrent requests may have exhausted memory.",
              "Check context size, concurrency and device memory in Local AI.")
    case .cpu,.cpuIncrease:
      return ("A build, more agents or a different mix of tools can increase CPU use.",
              "Compare provider CPU with the busiest child processes over the same intervals.")
    case .runtimeCPU:
      return ("A local model may be loading or serving requests. CPU alone cannot establish inference.",
              "Compare loaded models with recorded requests in Local AI.")
    case .memory:
      return ("More workers, resident models or shared pages can raise process memory totals.",
              "Compare worker counts with available host memory before attributing pressure.")
    case .pressure,.swap:
      return ("All applications share host memory. Swap can remain allocated after earlier pressure.",
              "Review available RAM, swap and the largest resident applications together.")
    case .writes:
      return ("Builds and cache updates can produce bursts of process writes.",
              "Compare direct and child rates with independent drive counters in Storage.")
    case .children:
      return ("Compilers or tests launched by an agent can produce most of its writes.",
              "Trace the busiest child in Write attribution. Its writes already count in the AI total.")
    case .coverage:
      return ("The collector may have stopped or missed an update.",
              "Check the last observation and collector status on the reporting machine.")
    }
  }
  private func incidentMetrics(_ evidence:Row,unit:String) -> String {
    var metrics = ["basis","method","state"].compactMap { evidence[$0] as? String }
    for (key,label) in [("atLeast","At least"),("atMost","At most"),("minimum","Minimum"),
                        ("minimumIncrease","Minimum increase"),("medianAbsoluteDeviation","Median absolute deviation")] {
      if let value = evidence[key] as? NSNumber {
        metrics.append(label + " " + IncidentDisplay.measurement(value.doubleValue,unit))
      }
    }
    for (key,label,suffix) in [
      ("minimumFactor","Minimum factor","×"),("minimumSeconds","Quiet threshold"," s"),
      ("minimumJobSeconds","Job age threshold"," s"),("minimumQuietSeconds","Quiet threshold"," s"),
      ("sampleSeconds","Sample"," s"),("cpuCores","CPU"," cores"),("baselineCores","Earlier CPU"," cores"),
      ("minimumRecordsPerWindow","Minimum records per window",""),("assumedRecords","Assumed prices"," records"),
      ("freshInput","Fresh input"," tokens"),("baselineFreshInput","Earlier fresh input"," tokens"),
      ("context","Context"," tokens"),("concurrency","Concurrency",""),("inputBand","Input band",""),
      ("outputBand","Output band",""),("cachedBand","Cached band","")
    ] where evidence[key] != nil {
      metrics.append(label + " " + number(evidence[key],suffix))
    }
    if let value = evidence["readBytes"] { metrics.append("Read " + size(value)) }
    if let value = evidence["writtenBytes"] { metrics.append("Written " + size(value)) }
    if let value = evidence["lastAt"] { metrics.append("Latest sample " + time(value)) }
    if let value = evidence["lastActivity"] { metrics.append("Last activity " + time(value)) }
    return metrics.joined(separator:" · ")
  }
  private mutating func sessionDetails(_ session:Row,transfer:Bool) {
    func process(_ row:Row) -> String {
      if row["processID"] == nil { return "No verified process in the same sample" }
      let measure = transfer ? "transferred" : "written"
      return "\(size(row["writtenBytes"])) \(measure) in \(number(row["sampleSeconds"]," s")) · \(number(row["cpuPercent"],"% CPU")) · \(size(row["memoryBytes"])) memory"
    }
    let latest = session["last15m"] as? Row
    let previous = session["previous15m"] as? Row
    if latest != nil || previous != nil {
      show("  Last 15 minutes",number(latest?["total"]," tokens"),"\(number(session["records15m"])) records · Previous \(number(previous?["total"])) tokens")
    }
    if let review = session["review"] as? Row {
      var reason = "\(number(review["failed"])) failed · \(number(review["blocked"])) blocked · \(number(review["limited"])) limited"
      if review["longRun"] as? Bool == true { reason += " · Busy for at least 15 minutes" }
      if review["cacheBeforePct"] != nil {
        reason += " · Cache reads \(number(review["cacheBeforePct"],"%")) → \(number(review["cacheAfterPct"],"%"))"
      }
      show("  Outcome coverage",number(review["reported"]," reported"),reason)
    }
    if session["partial"] as? Bool == true || session["jobsPartial"] as? Bool == true || session["truncated"] as? Bool == true { partial = true }
    show("  Client process",text(session["resourceState"]),process(session))
    for row in session["jobs"] as? [Row] ?? [] {
      let tools = (row["tools"] as? [String] ?? []).joined(separator:" + ")
      show(tools.isEmpty ? "  Terminal job" : "  Job · " + tools,time(row["start"]),process(row))
      selectors(["root":row["root"],"pid":row["processID"]])
      if row["partial"] as? Bool == true { partial = true }
    }
    if session["jobsPartial"] as? Bool == true { show("  Job coverage","Partial","Some jobs could not be checked.") }
    if session["truncated"] as? Bool == true { show("  Detail limit","Partial","Some models, helpers or jobs are outside this list.") }
    for row in session["children"] as? [Row] ?? [] {
      show("  " + masked("Helper",row["key"]),time(row["time"]),masked("Model",row["model"]))
      selectors(["helper":row["key"],"root":row["root"],"model":row["model"]])
    }
    for model in session["models15m"] as? [Row] ?? [] {
      show("  " + masked("Model",model["key"]),number(model["total"]," tokens"),"Last 15 minutes · " + mix(model))
      selectors(["model":model["key"]])
    }
  }

  mutating func render(stale:Bool,platform:String,at now:Int = epoch(),freshUntil:Int? = nil,explain:Bool = false) -> Row {
    let summary = object("summary"), total = object("overall"), coverage = object("coverage")
    let archive = coverage["archive"] as? Row ?? [:]
    let ranged = query.name.period || query.name == .incidents || query.name == .incidentCosts || query.name == .finance
    let rangeStart = result["from"] ?? result["since"]
    if ranged, rangeStart != nil {
      notes.append("\(time(rangeStart)) – \(time(result["until"])) · End excluded · Controller time zone")
    }
    if stale { notes.append("Historical snapshot. Check the observation time before acting.") }
    if result["sampleSource"] as? String == "archive", [.summary,.tokens,.history].contains(query.name) {
      notes.append("Recorded usage through \(time(result["asOf"])). Missing records can reflect inactivity or gaps in collection.")
      if query.name == .summary {
        notes.append("Live agent counts and plan windows need a current dashboard snapshot.")
      } else if query.name == .history, (coverage["emptyBuckets"] as? Int ?? 0) > 0 {
        notes.append("\(number(coverage["emptyBuckets"])) of \(number(coverage["buckets"])) intervals had no records and are omitted.")
      }
    }
    if query.nativeSample { notes.append("One paired process sample. This measurement is not cached.") }
    let comparison = object("comparison")
    if let from = comparison["from"] {
      notes.append("Comparison period \(time(from)) – \(time(comparison["until"]))")
    }
    if let offset = result["offset"] as? Int, offset > 0 {
      notes.append("Skipping \(number(offset)) rows. Totals include the entire selection.")
    }
    if let selections = query.selections, !selections.isEmpty {
      notes.append(selections.keys.sorted().map { selections[$0] == "" ? $0 : $0 + " " + text(selections[$0]) }.joined(separator:" · "))
    }
    partial = [result,coverage,archive,summary].contains { $0["partial"] as? Bool == true } ||
      (coverage["gapSeconds"] as? Int ?? 0) > 0
    if result["truncated"] as? Bool == true || result["limited"] as? Bool == true {
      notes.append("Some groups are outside this list. Refine the period or increase the limit.")
    }
    let transfer = platform == "Windows"
    let processLabel = transfer ? "AI transfers" : "AI process writes"
    let activity = FleetActivityPresentation.managed(query,report:result,platform:platform,stale:stale,
                                                    at:now,freshUntil:freshUntil)
    let data = records("rows")
    if query.name == .storage || query.name == .footprint {
      let footprint = query.name == .storage ? object("footprint") : result
      if let balance = footprint["balance"] as? Row, let peak = balance["peak"] as? Row,
         let at = peak["observed"] as? Row {
        let kind = at["ioKind"] as? String == "transfer" ? "AI transfers" : "AI process writes"
        show("Largest unexplained increase",size(peak["gapBytes"]),"\(time(peak["from"])) – \(time(peak["until"])) · Home change minus tool growth")
        show("  Host writes",size(at["hostWriteBytes"]),"\(number(at["coveragePct"],"%")) coverage")
        show("  " + kind,size(at["aiWriteBytes"]),"\(size(at["directWriteBytes"])) direct · \(size(at["childWriteBytes"])) child · \(number(at["observerCoveragePct"],"%")) coverage")
        if at["partial"] as? Bool == true { notes.append("Whole-machine readings during the rise are incomplete.") }
        if at["comparison"] as? String == "inclusive-children" { notes.append("Older Linux counters can count children twice.") }
        if at["ioKind"] as? String == "transfer" { notes.append("Transfers can include network and other devices.") }
        notes.append("Activity during a rise cannot identify the owner of the retained files.")
      }
    }
    var doctor:Row?
    switch query.name {
    case .doctor:
      var panel = DeveloperDiagnostics.display(object("doctor"),now:now)
      if let coverage = result["observerCoverage"] as? Row { AIObserverCoverage.append(coverage,to:&panel) }
      doctor = panel
      rows += panel["rows"] as? [Row] ?? []
      notes += panel["notes"] as? [String] ?? []
      if stale { notes.append("Saved installation inventory. Refresh the report to check installed versions.") }
    case .timers:
      let totals = object("summary")
      let count = number(totals["active"]) + " active · " + number(totals["expired"]) + " expired"
      show(stale ? "Timers at capture" : "Timers",count,time(result["asOf"]))
      notes.append(query.timerDetails ? FleetToolTimers.complete : FleetToolTimers.limited)
      if stale { notes.append("Saved reading. Refresh to check timer status.") }
      for item in data {
        let title = masked(text(item["mode"]).capitalized,item["id"])
        var info = ["Checked " + time(item["checkedAt"])]
        if let end = item["deadline"] { info.append("Deadline " + time(end)) }
        if let watch = item["watch"] as? Row,
           let metric = TimerWatch.choices.first(where:{ $0.id == watch["metric"] as? String }) {
          info.append(metric.title)
        }
        show(title,text(item["state"]).capitalized,info.joined(separator:" · "))
        selectors(["timer":item["id"]])
      }
    case .summary:
      show("Estimated activity",number(result["estimatedAgents"]),"\(number(result["busy"])) busy · \(number(result["recentCount"])) recent")
      show("Tokens today",number(result["totalToday"]),"\(number(result["perMinute"])) per minute · Snapshot \(time(result["asOf"]))")
      for limit in records("validLimits") {
        let window = limit["minutes"] as? Int == 300 ? "5h" : "7d"
        show(masked("Account",limit["key"]),number(limit["remaining"],"% left"),window + " · Reset " + time(limit["reset"]))
        selectors(["account":limit["key"]])
      }
    case .brief:
      show("Estimated activity",number(result["estimatedAgents"]),"\(number(result["busy"])) busy · \(number(result["tokensPerMinute"])) tokens/min")
      show("AI CPU",number(result["aiCPUPercent"],"%"),"\(size(result["memoryBytes"])) memory · \(size(result["writeBytesPerSecond"]))/s")
      for item in records("top") {
        let label = text(item["provider"]) + " · " + text(item["process"])
        let field = item["cpuPercent"] != nil ? number(item["cpuPercent"],"%") : item["memoryBytes"] != nil
          ? size(item["memoryBytes"]) : size(item["writeBytesPerSecond"]) + "/s"
        show(label,field,text(item["link"]))
      }
      if result["impactFresh"] as? Bool != true { partial = true; notes.append("No fresh process sample.") }
    case .alerts:
      show("Alert count",number(result["alertCount"]),"\(number(result["collectionWarnings"])) collection warnings included")
      if query.details {
        let status = text(result["quotaState"])
        let active = "\(number(result["validWindows"])) of \(number(result["reportedWindows"])) windows observed"
        show("Quota coverage",stale ? "At capture · " + status : status,active)
        if status != "fresh" {
          partial = true
          if status == "not reported" { notes.append("The snapshot has no recorded quota windows.") }
          else if status == "expired" { notes.append("Every recorded quota window has passed its reset time.") }
          else { notes.append("Some quota readings are unavailable or stale.") }
        }
        for row in records("windows") {
          let label = masked("Account",row["account"])
          let span = row["minutes"] as? Int == 300 ? "5h" : "7d"
          let timing = row["projectedAt"] is NSNull ? "Low allowance" : "Projected exhaustion " + time(row["projectedAt"])
          show(label,number(row["remainingPct"],"% left"),span + " · " + timing + " · Reset " + time(row["reset"]))
          selectors(["account":row["account"]])
        }
        if status == "fresh" && records("windows").isEmpty {
          notes.append("No quota alert was triggered in the observed windows.")
        }
      }
      notes.append("Inspect Diagnostics for specific issues. Free-form warning text remains on the target.")
    case .claude:
      let usage = object("todayAllClaudeAccounts")
      show("Claude today",number(usage["total"]),mix(usage))
      for item in records("primaryQuota") {
        show("Primary account · " + number(item["minutes"]," min"),number(item["remainingPct"],"% left"),"Reset \(time(item["reset"]))")
      }
    case .helpers:
      show("Tokens today",number(result["total"]),"\(number(result["matches"])) helper and unattributed groups")
      for entry in data {
        show(masked("Group",entry["key"]),number(entry["total"]),"\(number(entry["records"])) records · \(number(entry["output"])) output")
        selectors(["helper":entry["key"]])
      }
    case .agents:
      show("Active sessions",number(result["estimatedAgents"]),"\(number(result["busy"])) busy · \(number(result["terminalJobs"])) terminal jobs")
      for entry in records("sessions") {
        var note = "\(text(entry["state"])) · \(masked("Model",entry["model"])) · \(time(entry["last"]))"
        if let signal = entry["signal"] as? String { note += " · " + signal }
        if let busy = entry["busySince"] { note += " · Busy since " + time(busy) }
        if let capacity = entry["contextCapacity"] { note += " · Context " + number(capacity," tokens") }
        show(masked("Session",entry["id"]),number(entry["tokens"]),note)
        selectors(["session":entry["id"],"model":entry["model"],"account":entry["key"],
                   "pid":entry["processID"],"root":entry["root"]])
        if query.details { sessionDetails(entry,transfer:transfer) }
      }
      if query.details {
        notes.append("Client and job measurements cover each process directly. Use the execution tree for related descendants.")
        if transfer { notes.append("Windows transfers include network and device I/O.") }
      }
      if query.selections != nil { notes.append("Machine totals precede the selected session filters.") }
    case .tree:
      show("Total tokens",number(total["total"]),"\(number(total["records"])) records · Add direct values only")
      if let sample = coverage["sampleAt"] {
        show(processLabel,size(total["writtenBytes"]),"\(number(total["writtenKnown"]))/\(number(total["processes"])) processes · \(number(coverage["sampleSeconds"]," s")) ending \(time(sample))")
        notes.append("Process activity is one sample. Token counts cover the selected interval.")
      } else {
        notes.append("No current process counters. Resource coverage · " + text(coverage["resources"]))
      }
      for entry in data {
        let direct = entry["direct"] as? Row ?? [:], inclusive = entry["inclusive"] as? Row ?? [:]
        let depth = min(12,max(0,entry["depth"] as? Int ?? 0))
        let prefix = depth == 0 ? "" : String(repeating:"  ",count:depth) + "↳ "
        let title = entry["tool"] as? String ?? text(entry["kind"]).capitalized
        let name = prefix + masked(title,entry["id"])
        let process = entry["kind"] as? String == "process"
        let amount = process ? size(direct["writtenBytes"]) : number(direct["total"])
        let basis = process ? (transfer ? "transfers" : "writes") : "tokens"
        var note = "\(text(entry["state"])) · Direct \(basis)"
        if let tokens = inclusive["total"] { note += " · \(number(tokens)) inclusive tokens" }
        if let count = inclusive["processes"] as? Int, count > 0 {
          let measure = transfer ? "transferred" : "written"
          note += " · \(size(inclusive["writtenBytes"])) \(measure) in branch (\(number(inclusive["writtenKnown"]))/\(count) observed)"
        }
        if let parent = entry["parent"] { note += " · " + masked("Parent",parent) }
        if let code = entry["evidence"] as? String, let detail = ExecutionCommand.evidence[code] { note += "\n" + detail }
        show(name,amount,note)
        selectors(["root":entry["id"],"account":entry["account"],"model":entry["model"],
                   "session":entry["session"],"helper":entry["helper"],"pid":entry["processID"]])
      }
    case .history:
      let accounts = result["keys"] as? [String] ?? []
      if query.details {
        for id in accounts {
          show(masked("Account",id),"", "Tokens per interval appear below.")
          selectors(["account":id])
        }
      }
      for entry in data {
        let counts = entry["counts"] as? [Int] ?? []
        let detail = zip(accounts,counts).map { masked("Account",$0) + " " + number($1) }
        let label = "Tokens in \(query.by ?? "1d")"
        show(time(entry["start"]),number(entry["total"]),([label]+detail).joined(separator:" · "))
      }
    case .tokens:
      for (label,key) in [("Today","today"),("Seven days","week")] {
        let value = object(key)
        show(label,number(value["total"]),mix(value))
      }
      for value in data {
        show(masked("Account",value["key"]),number(value["total"]),mix(value))
        selectors(["account":value["key"]])
      }
    case .accounts:
      for account in records("accounts") {
        show(masked(text(account["provider"]).capitalized,account["account"]),number(account["total"]),mix(account))
        selectors(["account":account["account"]])
        for window in account["windows"] as? [Row] ?? [] {
          let span = window["minutes"] as? Int == 300 ? "5h remaining" : "7d remaining"
          let state = window["superseded"] as? Bool == true ? "Newer reading available" : text(window["state"])
          show("  " + span,number(window["remainingPct"],"%"),state + " · Reset " + time(window["reset"]))
        }
        for model in account["models"] as? [Row] ?? [] {
          show("  " + masked("Model",model["key"]),number(model["total"]),mix(model))
          selectors(["model":model["key"]])
        }
      }
    case .quotas,.resets:
      for entry in records("windows") {
        let span = entry["minutes"] as? Int == 300 ? "5h" : "7d"
        let label = masked("Account",entry["account"]) + " · " + span
        let state = entry["superseded"] as? Bool == true ? "Newer reading available" : text(entry["state"])
        var note = "\(state) · Observed \(time(entry["observed"])) · Reset \(time(entry["reset"]))"
        if let source = entry["source"] as? String, FleetQuotaPace.sources.contains(source) { note += " · " + source }
        show(label,number(entry["remainingPct"],"%"),note)
        selectors(["account":entry["account"]])
      }
      notes.append("Remaining allowance at the time of the reading. A missing percentage is unknown.")
      if query.name == .quotas && query.quotaWait != true {
        notes.append("Scripts can use the full account ID to wait for usage to fall below a threshold.")
        notes.append("agentmeter manage wait HOST ACCOUNT_ID --window 7d --below 80 --timeout 600 --source live")
      }
    case .analytics,.analyticsCosts:
      let label = query.metric ?? "total"
      for (index,item) in ([total]+data).enumerated() {
        let prior = item["previous"] as? Row
        let title = index == 0 ? "Overall" : group(item)
        let note = "\(label) · \(number(item["known"]))/\(number(item["records"])) reported · Previous \(number(prior?["value"]))"
        show(title,number(item["value"]),note + measurement(item))
        if index > 0 { groupSelector(item) }
      }
    case .query, .queryCosts:
      if query.pair {
        let metrics = object("metrics")
        notes.append("Deltas are left minus right. Percent differences use percentage points.")
        for measure in Report.Values().comparison(with:Report.Values()) {
          guard let item = metrics[measure.key] as? Row else { continue }
          let left = "\(number(item["left"])) (\(number(item["leftSamples"])) samples)"
          let right = "\(number(item["right"])) (\(number(item["rightSamples"])) samples)"
          show(measure.label,number(item["delta"]),"Left \(left) · Right \(right)")
        }
        break
      }
      let label = query.metric ?? "total"
      for (index,item) in ([total]+data).enumerated() {
        var note = "\(label) · \(number(item["known"]))/\(number(item["records"])) reported · \(number(item["total"])) tokens"
        if query.comparePeriod { note += " · Previous \(number(item["previous"])) · Change \(number(item["delta"]))" }
        show(index == 0 ? "Overall" : group(item),number(item["value"]),note + measurement(item))
        if index > 0 { groupSelector(item) }
      }
    case .models:
      show("Total tokens",number(total["total"]),mix(total))
      for item in data {
        var note = mix(item)
        if query.name == .models { note += " · \(number(item["decode-tps"])) decode tok/s" }
        show(group(item),number(item["total"]),note + measurement(item))
        groupSelector(item)
      }
    case .tps:
      show("Observed output",number(result["observedTPS"]," tok/s"),"Last complete minute")
      for item in data {
        show(masked("Model",item["key"]),number(item["observedTPS"]," tok/s"),"\(number(item["decodeTPS"])) decode tok/s · \(number(item["decodeSamples"])) measurements")
        groupSelector(item)
      }
    case .impact, .disk:
      if let stamp = result["sampleEnd"] {
        show("Host writes",size(result["diskWrite"]),"\(number(result["seconds"]," s")) ending \(time(stamp))")
        show(processLabel,size(result["written"]),"\(size(result["read"])) read")
        show("AI CPU",number(result["cpuPercent"],"%"),"\(size(result["memoryBytes"])) memory")
        show("Overlapping usage",number(result["tokens"]," tokens"),"\(number(result["records"])) records · Time overlap alone cannot identify the writer")
        for model in records("tokensByModel") {
          show(masked("Account and model",model["key"]),number(model["tokens"]),"Tokens during the sample")
          selectors(["left":model["key"],"right":model["key"]])
        }
        if transfer { notes.append("Windows process transfers can include network and device I/O.") }
        if result["legacyProcessIO"] as? Bool == true { notes.append("Earlier Linux counters can include completed children more than once.") }
        break
      }
      show("Host writes",size(result["diskWrite"]),"\(number(result["diskWriteSamples"])) measured intervals")
      show(processLabel,size(result["written"]),"\(size(result["direct"])) direct · \(size(result["children"])) child tools")
      show("Average AI CPU",number(result["averageCPUPercent"],"%"),"\(number(result["averageCPUCores"])) cores · Peak \(number(result["peakCPUPercent"],"%"))")
      show("Peak AI memory",size(result["peakMemoryBytes"]),"\(number(result["samples"])) samples")
      show("Coverage",number(coverage["measuredSeconds"]," s"),"\(number(coverage["gapSeconds"])) missing seconds")
      if transfer { notes.append("Windows process transfers can include network and device I/O.") }
      if result["legacyProcessIO"] as? Bool == true { notes.append("Earlier Linux process counters can include completed children more than once.") }
    case .impactLive,.diskLive:
      if let activity {
        rows += FleetActivityPresentation.metricRows(activity)
        notes += FleetActivityPresentation.metricNotes(activity)
      }
      if query.selections != nil {
        let matched = object("matched")
        show("Matching processes",number(matched["processes"]),"\(size(matched["writeBps"]))/s written · Machine totals above include all workloads")
      }
      for (index,item) in records(query.by == "provider" ? "clients" : "rows").enumerated() {
        let source = item["provider"] as? String ?? "Other"
        let label = query.by == "provider" ? source : source + " · " + (item["name"] as? String ?? "Process \(index+1)")
        let depth = min(8,max(0,item["depth"] as? Int ?? 0))
        let prefix = depth == 0 ? "" : String(repeating:"  ",count:depth) + "↳ "
        let primary:String
        switch query.selections?["--sort"] ?? (query.name == .impactLive ? "cpu" : "write") {
        case "cpu": primary = number(item["cpuPct"],"% CPU")
        case "ram": primary = size(item["memoryBytes"])
        case "gpu": primary = number(item["gpuMsPerSecond"]," GPU ms/s")
        case "read": primary = size(item["readBps"]) + "/s read"
        default: primary = size(item["writeBps"]) + "/s written"
        }
        let io = "\(size(item["readBps"]))/s read · \(size(item["writeBps"]))/s written"
        show(prefix + label,primary,"\(number(item["cpuPct"],"% CPU")) · \(size(item["memoryBytes"])) memory · " + io)
        selectors(["pid":item["processID"]])
      }
      if transfer { notes.append("Process rates include non-storage transfers.") }
    case .diagnose:
      let monitor = object("monitor")
      show("AgentMeter CPU",number(monitor["cpuPct"],"%"),"\(size(monitor["memoryBytes"])) memory")
      show("Unreadable sources",number(result["readErrors"]),"Last sample \(time(result["asOf"]))")
      for entry in records("diagnostics") {
        show(entry["check"] as? String ?? "Source check",text(entry["severity"]),"Inspect details on the reporting machine.")
      }
    case .incidents,.incidentCosts:
      let replay = result["replay"] as? Bool == true
      let scope = query.name == .incidents ? "Cost-specific alerts excluded" : "Cost-specific alerts"
      show("Findings",number(result["matches"]),"\(number(result["assessed"])) assessments · \(scope)")
      if replay { notes.append("Historical replay. Live session checks and current acknowledgements are unavailable.") }
      for item in data {
        guard let rule = IncidentObservation.Rule(rawValue:text(item["rule"])) else { continue }
        let name = rule.rawValue.replacingOccurrences(of:"-",with:" ").capitalized
        let unit = item["unit"] as? String ?? ""
        let tips = guidance(rule)
        let value = IncidentDisplay.measurement((item["observed"] as? NSNumber)?.doubleValue,unit)
        var note = "\(text(item["state"])) · \(text(item["severity"])) · \(text(item["confidence"])) confidence"
        note += "\n\(number(item["samples"])) observations"
        if !unit.isEmpty { note += " · " + unit }
        if let baseline = item["baseline"] as? NSNumber {
          note += " · Baseline " + IncidentDisplay.measurement(baseline.doubleValue,unit)
          note += " (\(number(item["baselineSamples"])) earlier samples)"
        }
        if item["from"] != nil && item["until"] != nil {
          note += "\n" + time(item["from"]) + " – " + time(item["until"])
          if item["baseline"] is NSNumber, let from = item["baselineFrom"] {
            note += " · Baseline since " + time(from)
          }
        }
        if query.details {
          if let evidence = item["evidence"] as? Row {
            let metrics = incidentMetrics(evidence,unit:unit)
            if !metrics.isEmpty { note += "\n" + metrics }
          }
          note += "\n" + tips.cause
        }
        if rule == .writes || rule == .children || rule == .subprocess {
          note += transfer ? "\nWindows process transfers can include network and device I/O."
                           : "\nProcess writes alone cannot establish physical drive writes."
        }
        note += "\n" + tips.step
        if let until = item["acknowledgedUntil"] { note += " · Acknowledged until " + time(until) }
        if let next = item["nextNotification"] { note += " · Next notice " + time(next) }
        if let id = item["id"] as? String { note += "\nIncident ID " + id }
        show(name,value,note)
        if let evidence = item["evidence"] as? Row {
          selectors(["account":evidence["account"],"model":evidence["model"]])
        }
        if !stale && !replay { action("incident",item) }
      }
    case .devices:
      for (index,item) in records("devices").enumerated() {
        let title = text(item["source"]) + " · " + String(index+1)
        show(title,number(item["busyPct"],"% busy"),"\(size(item["vramUsedBytes"])) of \(size(item["vramTotalBytes"])) VRAM")
        show("Temperature",number(item["temperatureC"]," °C"),text(item["state"]))
        show("Device power",number(item["powerW"]," W"),item["powerScope"] as? String ?? "Scope unavailable")
        if let workers = item["workerMemory"] as? Row {
          show("Worker memory",size(workers["bytes"]),"\(number(workers["measured"]))/\(number(workers["eligible"])) eligible processes measured")
        }
        if item["state"] as? String != "reported" { partial = true }
      }
      if records("devices").isEmpty {
        partial = true
        for (adapter,status) in object("adapters").sorted(by:{ $0.key < $1.key }) { show(adapter,text(status),"No available device measurements") }
      }
      notes.append("Device readings include all workloads. They cannot establish that a model is performing inference.")
    case .lab, .compare:
      if result["state"] as? String == "no-source" { notes.append("No local AI source is configured.") }
      if result["state"] as? String == "no-records" { notes.append("No recorded local requests in this period.") }
      if query.name == .compare {
        let dimension = query.modelComparison ? "Model revision" : "Runtime"
        notes.append("\(dimension) \(query.before ?? "—") → \(query.after ?? "—") · Only comparable recorded workloads qualify.")
        if data.isEmpty { notes.append("No matched versions. Check hardware, load, settings and coverage.") }
      }
      show("Observations",number(result["observations"]),"\(number(result["remoteExcluded"])) remote excluded")
      for item in data {
        let stats = item["metrics"] as? [String:Row] ?? [:]
        let p95 = stats["ttft-ms"]?["p95"]
        let runtime = text(item["runtime"]) + ((item["runtimeVersion"] as? String).map { " " + $0 } ?? "")
        let label = runtime + " · " + masked("Model",item["model"])
        if let energy = item["efficiency"] as? Row {
          show(label + " · Output tokens/J",text(energy["value"]),text(energy["detail"]))
        }
        let info = "\(number(item["completed"])) completed · \(number(item["failures"])) failures · P95 first token \(number(p95," ms"))"
        if query.details {
          let names = [("hardwareID","Host"),("backendID","Backend"),("quantizationID","Precision")]
          let description = names.compactMap { field,name in
            item[field].map { masked(name,$0) }
          }.joined(separator:" · ")
          show(masked("Configuration",item["cohortID"]),number(item["contextTokens"]," context tokens"),
               description.isEmpty ? "Configuration details unavailable" : description)
        }
        if query.name == .compare {
          show(label,text(item["assessment"]),"\(number(item["beforeRequests"])) before · \(number(item["afterRequests"])) after")
          selectors(["model":item["model"],"account":item["account"]])
          if query.details {
            let old = item["beforeMedianTokens"] as? Row, new = item["afterMedianTokens"] as? Row
            show("  Workload",text(item["confidence"]),"Median input \(number(old?["input"])) → \(number(new?["input"])) · Output \(number(old?["output"])) → \(number(new?["output"]))")
          }
          for (metric,change) in stats.sorted(by:{ $0.key < $1.key }) {
            let before = change["before"] as? Row, after = change["after"] as? Row
            show(metric,number(change["medianChangePct"],"%"),"P50 \(number(before?["p50"])) → \(number(after?["p50"])) · \(text(change["state"]))")
          }
        } else {
          show(label,number(item["weightedDecodeTPS"]," tok/s"),info)
          selectors(["model":item["model"],"account":item["account"],"before":item["modelRevision"],"after":item["modelRevision"]])
          if query.details {
            show("  Starts",number(item["cold"]," cold"),"\(number(item["warm"])) warm · \(number(item["unknownStart"])) unknown · \(number(item["restarts"])) restarts")
            for guide in LabStatistics.guide {
              guard let name = guide["key"], let metric = stats[name] else { continue }
              let unit = guide["unit"].map { $0.isEmpty ? "" : " " + $0 } ?? ""
              let description = "\(number(metric["samples"])) samples · P95 \(number(metric["p95"],unit)) · P99 \(number(metric["p99"],unit))"
              show("  " + (guide["label"] ?? name),number(metric["p50"],unit) + " median",description)
            }
            if let points = item["timeline"] as? [Row], let last = points.last {
              show("  Latest interval",time(last["from"]),"\(number(last["completed"])) completions · \(number(last["failures"])) failures · \(number(last["restarts"])) restarts")
            }
          }
        }
      }
    case .financeSettings,.financeValidate:
      show("Settings valid",bool(result["valid"]),"\(number(result["plans"])) plans · \(number(result["bills"])) bills")
      show("Budgets",number(result["budgets"]),"\(number(result["allocations"])) allocations")
      if query.name == .financeSettings && result["hardwareEstimate"] != nil {
        let budget = object("apiBudget"), hardware = object("hardwareEstimate")
        if budget.isEmpty { show("Monthly API budget","Off","No global API-equivalent budget") }
        else { show("Monthly API budget",cents(budget["limitCents"]),"Warning at \(number(budget["warnPct"],"%"))") }
        show("Electricity rate",cost(result["usdPerKWh"]),"USD per kWh")
        if result["monthlyKWhBudget"] != nil {
          let limit = result["monthlyKWhBudget"]
          show("Local AI energy budget",limit is NSNumber ? number(limit," kWh") : "Off","Monthly goal")
          if result["idleWatts"] != nil {
            let idle = result["idleWatts"]
            show("Power calibration",idle is NSNumber ? number(idle," W idle") + " · " + number(result["loadWatts"]," W load") : "Off",
                 "Full CPU load excludes discrete GPU power")
          }
          for (key,title) in [("electricityBudget","Electricity budget"),("localBudget","Operating budget")] {
            let goal = object(key)
            show(title,goal.isEmpty ? "Off" : cents(goal["limitCents"]),
                 goal.isEmpty ? "No monthly budget" : "Monthly warning at " + number(goal["warnPct"],"%"))
          }
        }
        if hardware.isEmpty { show("Hardware estimate","Off","Amortization is unavailable.") }
        else {
          let period = "\(number(hardware["months"])) months from \(text(hardware["from"]))"
          let share = number(hardware["allocationPct"],"%")
          show("Hardware purchase",cents(hardware["purchaseCents"]),"\(period) · \(share) allocated to AI")
        }
      } else {
        show("Hardware configured",bool(result["hardware"]),"Electricity configured \(bool(result["electricity"]))")
      }
    case .financeBackups:
      show("Cost backup entries",number(result["backupCount"]),"Files stay on the target. A restore requires a separate administrator preview and approval.")
      if result["backupsTruncated"] as? Bool == true { notes.append("Use --offset and --limit for additional backup entries.") }
      if result["partial"] as? Bool == true { notes.append("Some files on this page have missing or invalid metadata.") }
      for entry in records("backups") {
        let label = entry["kind"] as? String == "finance" ? "Cost settings" : "Price history"
        show(label,size(entry["bytes"]),time(entry["createdAt"]) + "\nBackup ID " + text(entry["id"]))
        if !stale { action("finance-backup",entry) }
      }
    case .finance:
      show("API equivalent",cost(total["estimatedUSD"]),"\(number(total["pricedRecords"])) priced · \(number(total["unpricedRecords"])) unpriced")
      show("Bills entered",cost(object("observed")["billedUSD"]),"Ledger entries only")
      let fees = object("subscriptions")
      show("Monthly fees",cost(fees["monthlyUSD"]),"Configured subscriptions")
      let local = object("local")
      let modeled = local["energySource"] as? String == "modeled-runtime"
      show("Local operating cost",cost(local["operatingUSD"]),modeled ? "Includes estimated local AI energy" :
           "Measured lower bound \(cost(local["minimumOperatingUSD"]))")
      show("Electricity",cost(local["electricityUSD"]),"\(number(local["kWh"]," kWh")) · \(text(local["energySource"]))")
      show("Hardware",cost(local["amortizationUSD"]),"Allocated amortization for the elapsed month")
      for item in FinanceDisplay().energyRows(local,budgets:records("budgets")) {
        show(text(item["title"]),text(item["value"]),text(item["note"]) + " · " + text(item["detail"]))
      }
      let forecast = object("forecast")
      let explanation = ["estimate":"Priced activity","closed-month":"Month complete",
                         "incomplete-history":"Incomplete usage history","incomplete-pricing":"Missing prices",
                         "insufficient-history":"Need three consecutive prior days of priced usage"]
      show("API forecast",cost(forecast["projectedUSD"]),explanation[text(forecast["state"])] ?? "Unavailable")
      for item in records("budgets") {
        if local["energyBudget"] != nil, let basis = item["basis"] as? String, ["electricity","local"].contains(basis) { continue }
        let scope = item["basis"] as? String == "api" ? "API" : text(item["basis"]).capitalized
        let label = scope + " budget" + (item["project"] == nil ? "" : " · " + masked("Project",item["project"]))
        let value = item["usedUSD"] is NSNull && item["minimumUSD"] != nil
          ? "At least " + cost(item["minimumUSD"]) : cost(item["usedUSD"])
        show(label,value,"Limit \(cost(item["limitUSD"])) · \(text(item["state"]))")
        selectors(["project":item["project"]])
      }
      let plans = fees["plans"] as? [Row] ?? []
      if query.planWindows {
        notes.append("Plan windows use saved readings on the selected machine. This live report is not cached.")
        if plans.isEmpty { show("Plan windows","No active plans","No subscription is configured for this month.") }
      }
      for plan in plans {
        var note = "\(number(plan["availableAccounts"]))/\(number(plan["accounts"])) accounts available · \(number(plan["tokens"])) tokens"
        note += " · API equivalent " + FinanceDisplay().planEstimate(plan)
        if query.planWindows, !stale, let guidance = plan["planGuidance"] as? Row,
           let summary = QuotaGuidance.current(guidance,at:now), let title = summary["title"] as? String {
          note += " · " + title
          if let detail = summary["detail"] as? String { note += " · " + detail }
        }
        show(masked("Plan",plan["id"]),cost(plan["monthlyUSD"]),note)
        if query.planWindows {
          for window in plan["windows"] as? [Row] ?? [] {
            let title = window["minutes"] as? Int == 300 ? "  5-hour window" : "  7-day window"
            let value:String
            switch window["state"] as? String {
            case "fresh": value = number(window["usedPct"],"% used")
            case "uncapped": value = "No 5-hour cap"
            case "historical": value = "Past month"
            case "conflict": value = "Conflicting readings"; partial = true
            case "clock mismatch": value = "Clock mismatch"; partial = true
            case "reset passed": value = "Reset passed"; partial = true
            case "stale": value = "Stale"; partial = true
            default: value = "Unknown"; partial = true
            }
            var info = [String]()
            if let observed = window["observed"] { info.append("Observed " + time(observed)) }
            if let reset = window["reset"] { info.append("Reset " + time(reset)) }
            if !stale, let pace = FinancePlanPace.display(window,at:now) {
              if let title = pace["title"] as? String, title != value { info.append(title) }
              if let detail = pace["detail"] as? String { info.append(detail) }
            }
            if window["state"] as? String == "historical" { info.append("Current limits do not describe a past month.") }
            show(title,value,info.joined(separator:" · "))
          }
        }
      }
      for alternative in local["alternatives"] as? [Row] ?? [] {
        show(masked("API scenario",alternative["model"]),cost(alternative["estimatedUSD"]),"Difference from local cost \(cost(alternative["differenceUSD"]))")
      }
      notes.append("API estimates, subscriptions and recorded bills are separate views. Avoid adding them together.")
      for item in data {
        show(group(item),cost(item["estimatedUSD"]),"\(number(item["records"])) records · \(number(item["unpricedRecords"])) unpriced")
        groupSelector(item)
      }
    case .prices:
      if query.details {
        show("Price catalog",number(result["matches"]," rates"),"\(number(result["overrideCount"])) overrides · \(number(result["revisionCount"])) revisions · \(number(result["unpricedCount"])) unpriced")
      }
      for item in data {
        guard let rates = item["rates"] as? [Double], rates.count == 8 else { continue }
        var info = "Input per million · \(cost(rates[1])) cached · \(cost(rates[2])) output"
        if query.details {
          info += "\n\(text(item["origin"])) · \(cost(rates[3])) short write · \(cost(rates[4])) long write"
          if rates[5] > 0 {
            info += "\nAbove \(number(rates[5])) tokens · Input × \(number(rates[6])) · Output × \(number(rates[7]))"
          }
        }
        show(masked("Model",item["model"]),cost(rates[0]),info)
        selectors(["model":item["model"]])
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
      if let lost = summary["lostProcessEndpoints"] as? Int {
        let suffix = summary["endpointCoveragePartial"] as? Bool == true ? " · limited coverage" : ""
        show("Missed final samples",number(lost),"\(number(summary["lostChildEndpoints"])) child tools\(suffix)")
      }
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
        if let span = item["enduranceWindow"] as? Row {
          show("Firmware estimate",number(span["firstPercentUsed"],"%") + " → " + number(span["lastPercentUsed"],"%"),
               "\(time(span["from"])) – \(time(span["until"])) · \(number(span["samples"])) readings")
        }
        if let trend = item["writeTrend"] as? Row {
          show("Average host writes",size(trend["averageHostWriteBytesPerDay"]) + "/day",
               "\(time(trend["from"])) – \(time(trend["until"])) · \(number(trend["samples"])) readings")
        }
        if let delta = item["change"] as? Row, let lower = delta["hostBytesWrittenLower"] as? Int,
           let upper = delta["hostBytesWrittenUpper"] as? Int {
          show("Host write range",size(lower) + " – " + size(upper),"Counter rounding · Since \(time(delta["previousAt"]))")
        }
        if let margin = item["spareMarginPoints"] as? Int {
          show("Spare margin",number(margin," points"),"Spare capacity above the device threshold")
        }
        if let reasons = item["criticalWarningReasons"] as? [String] { notes += reasons }
        if item["state"] as? String == "stale" { partial = true }
      }
      if records("devices").isEmpty { notes.append("The target has no saved health reading.") }
      notes.append("The SSD estimates lifetime endurance used. A percentage can stay unchanged across writes. Device counters include all workloads.")
    case .footprint:
      show("Known AI allocation",size(result["allocatedBytes"]),"\(text(result["state"])) · Measured \(time(result["at"]))")
      if let gap = result["balance"] as? Row, gap["state"] as? String == "reported" {
        show("Unexplained change",size(gap["gapBytes"]),"\(time(gap["from"])) – \(time(gap["until"])) · Home used minus known tool growth")
        if let peak = gap["peak"] as? Row, peak["observed"] == nil,
           peak["gapBytes"] as? Int != gap["gapBytes"] as? Int {
          show("Largest rise",size(peak["gapBytes"]),"\(time(peak["from"])) – \(time(peak["until"]))")
        }
        if gap["scopeVerified"] as? Bool != true { notes.append("Earlier measurements lack comparable volume identities.") }
        notes.append("The difference can include other apps and shared blocks. Inspect registered build folders for evidence.")
      }
      if let change = result["homeUsedChangeBytes"] as? Int {
        show("Home volume change",size(change),"Change since \(time(result["baselineAt"])) · AI folders \(size(result["growthBytes"]))")
      }
      for item in data {
        show(text(item["label"]),size(item["allocatedBytes"]),"Change \(size(item["growthBytes"]))")
        retainedStorage(item)
      }
    case .folders:
      for item in records("folders") {
        let timing = item["scheduled"] as? Bool == true ? "Every \(number(item["everyHours"])) h" : "Manual"
        var note = "\(text(item["state"])) · Change \(size(item["allocatedGrowthBytes"])) · \(time(item["lastScan"])) · \(timing)"
        if let id = item["id"] as? String { note += "\nFolder ID " + id }
        show(masked("Folder",item["id"]),size(item["allocatedBytes"]),note)
        if !stale { action("folder",item) }
        retainedStorage(item)
        if let analysis = item["analysis"] as? Row {
          let progress = analysis["resumable"] as? Bool == true ? " · Continue scan to finish" : ""
          show("  Files created",size(analysis["createdBytes"]),"\(time(analysis["from"])) – \(time(analysis["until"])) · Current allocation\(progress)")
          if let bytes = analysis["createdPrivateBytes"] as? Int {
            show("  Private allocation",size(bytes),"APFS private bytes in those files")
          }
          for row in analysis["rows"] as? [Row] ?? [] where (row["createdBytes"] as? Int ?? 0) > 0 {
            show("  " + text(row["name"]),size(row["createdBytes"]),"Created in period · Total \(size(row["allocatedBytes"]))")
          }
        }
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
        selectors(["account":item["key"]])
      }
    case .index,.indexPreview,.indexVerify:
      show("Archive present",bool(result["exists"]),"Recorded events \(time(coverage["firstEvent"])) – \(time(coverage["lastEvent"]))")
      show("Schema version",number(result["currentVersion"]),"Target \(number(result["targetVersion"])) · Migration required \(bool(result["migrationRequired"]))")
      show("Coverage",text(coverage["state"]),"Last indexed \(time(coverage["lastIndexed"])) · \(number(coverage["unreadable"])) unreadable")
      if query.name == .indexVerify { show("Integrity",text(result["integrity"]),"Read-only SQLite check") }
      if query.name == .index, let count = result["backupCount"] {
        let note = result["backupsTruncated"] as? Bool == true ? "Showing the 12 newest verified entries." : "Recovery files remain on the selected machine."
        show("Archive backups",number(count),note)
        for item in records("backups") {
          guard let id = item["id"] as? String, FleetID.valid(id) else { continue }
          show(text(item["kind"]).capitalized + " backup",size(item["bytes"]),time(item["createdAt"]) + "\nBackup ID " + id)
          if !stale { action("backup",item) }
        }
      }
    case .settings:
      let thresholds = object("thresholds")
      show("Automatic polling",number(result["pollSeconds"]," s"),"Suspended \(bool(result["suspended"]))")
      show("Enabled sources",number(result["enabledSources"]),"Of \(number(result["sources"])) configured")
      show("Child tracking",bool(result["includeChildren"]),"Observed \(time(result["asOf"]))")
      show("Resource thresholds",number(thresholds["cpuPct"],"% CPU"),"\(number(thresholds["ramPct"],"% RAM")) · \(number(thresholds["writeMBps"]," MB/s"))")
    case .local:
      show("Configured",bool(result["configured"]),"Usage feed readable \(bool(result["readable"]))")
    }
    var display:Row = ["title":query.name.titles.title,"subtitle":query.name.titles.description,"partial":partial,
                       "rows":rows,"notes":notes]
    if let usage = MachineUsagePanel.managed(query:query,report:result,stale:stale,at:now,explain:explain) { display["usage"] = usage }
    display["doctor"] = doctor
    display["activity"] = activity
    display["system"] = FleetSystemPresentation.managed(query.name,report:result,platform:platform)
    return display
  }
}
