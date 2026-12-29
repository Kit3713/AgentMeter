import Foundation

/// Both dashboards receive these display rows only after the controller has
/// verified a scoped read or sanitized a shared report. Never consult local
/// collectors, profiles or PID tables to fill a gap on another machine.
struct FleetActivityPresentation {
  typealias Row = ObjectMap
  typealias Name = FleetToolQuery.Name
  private let transfer:Bool
  private var metrics = [Row]()
  private var notes = [String]()
  private var columns = [String]()
  private var rows = [Row]()
  private var charts = [Row]()
  private var chartSource:String?
  private var empty = "No matching observations. Try a different range or filter."
  private var write:String { transfer ? "Transfers" : "Writes" }
  private var read:String { transfer ? "In" : "Read" }
  private var out:String { transfer ? "Out" : "Write" }

  private init(platform:String) { transfer = platform == "Windows" }

  private static func value(_ x:Any?) -> Double? {
    guard let n = x as? NSNumber, !isBoolean(n), n.doubleValue.isFinite, n.doubleValue >= 0 else { return nil }
    return n.doubleValue
  }

  private func number(_ x:Any?, _ unit:String = "") -> String {
    guard let n = Self.value(x) else { return "—" }
    if let integer = x as? Int { return integer.formatted() + unit }
    return n.formatted(.number.precision(.fractionLength(0...2))) + unit
  }

  private func amount(_ x:Any?, rate:Bool = false) -> String {
    guard var n = Self.value(x) else { return "—" }
    let units = ["B","kB","MB","GB","TB","PB","EB"]
    var index = 0
    while n >= 1000 && index < units.count-1 {
      index += 1
      n /= 1000
    }
    let label = n > 0 && n < 0.01 ? "<0.01" : number(n)
    return label + " " + units[index] + (rate ? "/s" : "")
  }

  private func time(_ x:Any?) -> String {
    guard let n = Self.value(x), (1...4_102_444_800).contains(n) else { return "—" }
    return Date(timeIntervalSince1970:n).formatted(date:.abbreviated,time:.standard)
  }

  private func masked(_ label:String, _ x:Any?) -> String {
    guard let id = x as? String, FleetID.valid(id) else { return "—" }
    return label + " " + String(id.prefix(8))
  }

  private mutating func stat(_ title:String,_ value:String,_ note:String) {
    metrics.append(["title":title,"value":value,"note":note])
  }

  private mutating func add(_ cells:[String], _ detail:[String], depth:Int = 0, direct:[String]? = nil,
                            directNote:[String]? = nil, selector:String? = nil) {
    var row:Row = ["cells":cells,"depth":min(12,max(0,depth)),
                   "note":detail.filter { !$0.isEmpty }.joined(separator:"\n")]
    row["direct"] = direct
    row["directNote"] = directNote?.filter { !$0.isEmpty }.joined(separator:"\n")
    if let selector, FleetID.valid(selector) { row["selector"] = selector }
    rows.append(row)
  }

  private func result(_ name:Name, stale:Bool) -> Row {
    var context = notes
    if stale { context.insert("Historical observation. Counts and rates describe the saved sample.",at:0) }
    if transfer && ![.summary,.helpers].contains(name) {
      context.append("Windows process transfers include file, network and device I/O. Host disk writes are measured separately.")
    }
    var doc:Row = ["tool":name.rawValue,"title":name.titles.title,"metrics":metrics,"columns":columns,
                   "rows":rows,"notes":context,"charts":charts,"empty":empty,"historical":stale]
    doc["chartSource"] = chartSource
    return doc
  }

  static func managed(_ query:FleetToolQuery,report:Row,platform:String,stale:Bool) -> Row? {
    var p = Self(platform:platform)
    switch query.name {
    case .agents: p.agents(report,details:query.details)
    case .tree: p.tree(report)
    case .impactLive,.diskLive: p.resources(report,disk:query.name == .diskLive,shared:false)
    case .impact,.disk: p.archive(report,disk:query.name == .disk)
    default: return nil
    }
    if let from = report["from"], let until = report["until"] {
      p.notes.append(p.time(from) + " – " + p.time(until) + " · End excluded · Controller time zone")
    }
    if report["partial"] as? Bool == true { p.notes.append("Partial coverage. Only reported counters are shown.") }
    if report["truncated"] as? Bool == true { p.notes.append("Some rows were omitted. Narrow the filters or increase the limit.") }
    return p.result(query.name,stale:stale)
  }

  static func shared(_ name:Name,report:Row) -> Row? {
    guard let platform = report["platform"] as? String, let at = report["timestamp"] as? Int,
          (1...4_102_444_800).contains(at), let fresh = report["fresh"] as? Bool else { return nil }
    var p = Self(platform:platform)
    switch name {
    case .agents,.tree: p.sharedAgents(report,tree:name == .tree)
    case .impactLive,.diskLive: p.resources(report,disk:name == .diskLive,shared:true)
    default: return nil
    }
    if name != .tree { p.history(report["history"] as? [[Int]] ?? [],at:at,disk:name == .diskLive) }
    if report["partial"] as? Bool == true || report["truncated"] as? Bool == true {
      p.notes.append("Partial shared report. Some readings may be absent.")
    }
    var doc = p.result(name,stale:!fresh)
    doc["chartSource"] = "Shared observations through " + p.time(at) + " · Latest sample per minute"
    return doc
  }

  private mutating func history(_ points:[[Int]],at:Int,disk:Bool) {
    let definitions = disk ? [(3,"AI " + write.lowercased(),"B/s"),(1,"AI CPU","%")] :
                             [(1,"AI CPU","%"),(2,"AI memory","B")]
    for (index,title,unit) in definitions {
      var readings = [Row]()
      var previous = 0
      for point in points.suffix(60) where point.count == 5 {
        let t = point[0], raw = point[index]
        guard t > previous, t <= at, t > at-3600, raw >= 0,
              raw <= (unit == "%" ? 1000 : 1_000_000_000_000_000) else { continue }
        previous = t
        let v = Double(raw) / (unit == "%" ? 10 : 1)
        let text = unit == "%" ? number(v,"%") : amount(v,rate:unit == "B/s")
        readings.append(["time":t,"value":v,"text":text])
      }
      if !readings.isEmpty { charts.append(["title":title,"style":unit,"points":readings]) }
    }
  }

  private func process(_ r:Row) -> String {
    guard let token = r["processID"] as? String, FleetID.valid(token) else { return "No verified process in this sample." }
    let status = r["partial"] as? Bool == true ? " · partial" : ""
    return "\(number(r["cpuPercent"],"% CPU")) · \(amount(r["memoryBytes"])) RAM · \(amount(r["readBytes"])) \(read.lowercased()) · \(amount(r["writtenBytes"])) \(out.lowercased()) in \(number(r["sampleSeconds"]," s"))\(status)"
  }

  private mutating func agents(_ r:Row,details:Bool) {
    stat("Active agents",number(r["estimatedAgents"]),"Machine estimate")
    stat("Busy",number(r["busy"]),number(r["recentOnly"]) + " recent")
    stat("Subagents",number(r["recentSubagents"]),"Last two minutes")
    stat("Terminal jobs",number(r["terminalJobs"]),number(r["matches"]) + " matching sessions")
    columns = ["Session","State","Tokens","15m excl.","Previous","CPU","Memory"]
    let items = r["sessions"] as? [Row] ?? []
    for row in items.prefix(100) {
      let label = masked(row["provider"] as? String ?? "Session",row["id"])
      let now = row["last15m"] as? Row ?? [:], prior = row["previous15m"] as? Row ?? [:]
      let counts = row["counts"] as? Row ?? [:]
      var info = ["\(masked("Account",row["key"])) · \(masked("Model",row["model"])) · Last signal \(time(row["last"]))"]
      if let signal = row["signal"] as? String { info.append(signal) }
      if let start = row["busySince"] { info.append("Busy since " + time(start)) }
      if details {
        info.append("\(number(counts["input"])) input · \(number(counts["cached"])) cached · \(number(counts["output"])) output · \(number(counts["thinking"])) reasoning · \(number(row["contextCapacity"])) context capacity")
        info.append("Last 15 minutes · \(number(row["records15m"])) records · \(number(now["output"])) output · \(number(now["uncached"])) excluding cache reads")
        info.append(process(row))
        if let review = row["review"] as? Row {
          info.append("\(number(review["reported"])) outcomes reported · \(number(review["failed"])) failed · \(number(review["blocked"])) blocked · \(number(review["limited"])) limited")
        }
        for model in (row["models15m"] as? [Row] ?? []).prefix(16) {
          info.append(masked("Model",model["key"]) + " · " + number(model["total"]) + " tokens in the last 15 minutes")
        }
        for job in (row["jobs"] as? [Row] ?? []).prefix(16) {
          let tools = (job["tools"] as? [String] ?? []).joined(separator:" + ")
          info.append((tools.isEmpty ? "Job" : tools) + " · " + time(job["start"]) + " · " + process(job))
        }
        for helper in (row["children"] as? [Row] ?? []).prefix(16) {
          info.append(masked("Helper",helper["key"]) + " · " + masked("Model",helper["model"]) + " · " + time(helper["time"]))
        }
        if row["jobsPartial"] as? Bool == true || row["truncated"] as? Bool == true ||
           (row["models15m"] as? [Row] ?? []).count > 16 { info.append("Some job, model or helper details are missing.") }
      }
      add([label,(row["state"] as? String)?.capitalized ?? "—",number(row["tokens"]),
           number(now["uncached"]),number(prior["uncached"]),number(row["cpuPercent"],"%"),amount(row["memoryBytes"])],
          info,selector:row["id"] as? String)
    }
    notes.append(details ? "15-minute figures exclude cache reads. Process counters cover the directly matched client." :
                    "Select Details for 15-minute comparisons, jobs and matched processes.")
  }

  private mutating func sharedAgents(_ r:Row,tree:Bool) {
    let tools = r["tools"] as? [Row] ?? []
    stat("Active agents",number(r["estimatedAgents"]),"Shared estimate")
    stat("Busy",number(r["busy"]),"At capture")
    stat("Subagents",number(r["subagents"]),"At capture")
    stat("Terminal jobs",number(r["jobs"]),"At capture")
    let readings = r["readings"] as? Row ?? [:]
    let agents = readings["agents"] as? [Row] ?? []
    if tree {
      columns = ["Launcher","Launched tool","Count"]
      let launches = r["launches"] as? [String:[String:Int]] ?? [:]
      for key in launches.keys.sorted() {
        for (tool,n) in (launches[key] ?? [:]).sorted(by:{ $0.key < $1.key }) where rows.count < 96 {
          add([key,tool,number(n)],["Shared tool-family launch count. Individual parent links require an execution report."])
        }
      }
      empty = "No launch counts were shared. A managed execution report can show verified branches."
      notes.append("Only tool-family launches are shared. Session trees and branch counters require a managed execution report.")
    } else if !agents.isEmpty {
      columns = ["Session","State","Tokens","15m excl.","Jobs","Helpers"]
      for (i,item) in agents.prefix(96).enumerated() {
        let v = item["values"] as? Row ?? [:]
        let state = Self.value(v["running"]).map { $0 == 1 ? "Running" : "Recent" } ?? "—"
        add([(item["tool"] as? String ?? "Session") + " · \(i+1)",state,number(v["total"]),
             number(v["last15mUncached"]),number(v["jobs"]),number(v["subagents"])],
            ["Last signal \(time(v["last"])) · \(number(v["input"])) input · \(number(v["cached"])) cached · \(number(v["output"])) output",
             "\(number(v["last15mOutput"])) output in the last 15 minutes · \(number(v["contextCapacity"])) context capacity"])
      }
      notes.append("15-minute figures exclude cache reads. Session numbers are local to this report.")
    } else {
      columns = ["Client","Agents","Processes","Children","CPU","Memory"]
      for tool in tools.prefix(96) {
        add([tool["id"] as? String ?? "—",number(tool["agents"]),number(tool["processes"]),number(tool["children"]),
             number(tool["cpuPercent"],"%"),amount(tool["memoryBytes"])],["Shared totals by client."])
      }
      empty = "This reporter did not share individual sessions or client totals. A managed session report can show individual agents."
      if !tools.isEmpty {
        notes.append("This shared report includes client totals only. A managed session report can show individual agents.")
      }
    }
  }

  private mutating func tree(_ r:Row) {
    let all = r["overall"] as? Row ?? [:], coverage = r["coverage"] as? Row ?? [:]
    stat("Matched tokens",number(all["total"]),number(all["records"]) + " records")
    stat("Sampled CPU",number(all["cpuPercent"],"%"),number(all["cpuCores"]," cores"))
    stat("Memory",amount(all["memoryBytes"]),number(all["processes"]) + " processes")
    stat("AI " + write.lowercased(),amount(all["writtenBytes"]),number(all["writtenKnown"]) + " measured")
    columns = ["Execution","State","Tokens","CPU","Memory",read,out]
    for row in (r["rows"] as? [Row] ?? []).prefix(100) {
      let kind = (row["kind"] as? String)?.capitalized ?? "Node"
      let label = masked(row["tool"] as? String ?? kind,row["id"])
      let state = (row["outcome"] as? String ?? row["state"] as? String)?.capitalized ?? "—"
      func counters(_ key:String) -> ([String],[String]) {
        let t = row[key] as? Row ?? [:]
        let cells = [label,state,number(t["total"]),number(t["cpuPercent"],"%"),amount(t["memoryBytes"]),
                     amount(t["readBytes"]),amount(t["writtenBytes"])]
        var lines = [kind + " · " + (row["provider"] as? String ?? "—") + " · " + masked("Model",row["model"]) +
                     " · Confidence " + (row["confidence"] as? String ?? "—")]
        if let code = row["evidence"] as? String, let evidence = ExecutionCommand.evidence[code] { lines.append(evidence) }
        if let parent = row["parent"] { lines.append(masked("Parent",parent)) }
        if row["started"] != nil {
          lines.append("Started \(time(row["started"])) · \(number(row["elapsedSeconds"]," s")) elapsed · \(number(row["idleSeconds"]," s")) waiting")
        }
        if (t["records"] as? Int ?? 0) > 0 {
          lines.append("\(number(t["input"])) input · \(number(t["cached"])) cached · \(number(t["output"])) output · \(number(t["toolCalls"])) tool calls · \(number(t["failed"])) failed · \(number(t["blocked"])) blocked")
        }
        if (t["processes"] as? Int ?? 0) > 0 {
          lines.append("\(number(t["processes"])) processes · \(number(t["cpuKnown"])) reporting CPU · \(number(t["writtenKnown"])) reporting \(write.lowercased()) · \(number(t["cpuCores"]," cores"))")
        }
        return (cells,lines)
      }
      let branch = counters("inclusive"), direct = counters("direct")
      add(branch.0,branch.1,depth:row["depth"] as? Int ?? 0,direct:direct.0,directNote:direct.1,selector:row["id"] as? String)
    }
    if let t = coverage["sampleAt"] {
      notes.append("Resources · \(number(coverage["sampleSeconds"]," s")) ending \(time(t)) · \(number(coverage["unboundProcesses"])) unassigned processes")
    } else {
      notes.append("Process coverage · " + (coverage["resources"] as? String ?? "unavailable"))
    }
    notes.append("Branch includes descendants. Only direct counters can be added across rows.")
  }

  private mutating func resources(_ report:Row,disk:Bool,shared:Bool) {
    let r = shared ? report : report["impact"] as? Row ?? [:]
    let sample = number(report["sampleSeconds"]," s")
    let count = number(r[shared ? "linked" : "linkedProcesses"])
    let observed = number(r[shared ? "measured" : "cpuSamples"])
    let reads = r[shared ? "readBytesPerSecond" : "readBps"]
    let writes = r[shared ? "writeBytesPerSecond" : "writeBps"]
    let host = r[shared ? "diskWriteBytesPerSecond" : "diskWriteBps"]
    let cpu = r[shared ? "aiCPUPercent" : (r["cpuPctRaw"] is NSNumber ? "cpuPctRaw" : "cpuPct")]
    if disk {
      stat("AI clients",amount(r[shared ? "directWriteBytesPerSecond" : "directWriteBps"],rate:true),"Direct " + write.lowercased())
      stat("Child tools",amount(r[shared ? "childWriteBytesPerSecond" : "childWriteBps"],rate:true),"Linked " + write.lowercased())
      stat("AI " + write.lowercased(),amount(writes,rate:true),read + " " + amount(reads,rate:true))
      stat("Host disk",amount(host,rate:true),"All disk writes")
    } else {
      stat("AI CPU",number(cpu,"%"),"System " + number(r["systemCPUPercent"],"%"))
      stat("AI memory",amount(r[shared ? "aiMemoryBytes" : "memoryBytes"]),shared ?
            "Runtime " + amount(r["runtimeMemoryBytes"]) : "Installed " + amount(r["physicalBytes"]))
      stat(transfer ? "Incoming" : "AI reads",amount(reads,rate:true),sample + " sample")
      stat(transfer ? "Outgoing" : "AI writes",amount(writes,rate:true),"Disk " + amount(host,rate:true))
    }
    var scope = "\(observed) / \(count) linked processes reporting CPU · \(sample) sample"
    if !shared {
      scope += " · \(number(r["writeSamples"])) reporting \(write.lowercased())"
      if r["includeChildren"] as? Bool == false { scope += " · Direct clients only" }
    }
    notes.append(scope)
    if r["systemGPUPercent"] is NSNumber || r["aiGPUMsPerSecond"] is NSNumber {
      notes.append("System GPU \(number(r["systemGPUPercent"],"%")) · Linked GPU \(number(r["aiGPUMsPerSecond"]," ms/s")) · Runtime \(number(r["runtimeGPUMsPerSecond"]," ms/s"))")
    }
    if r["sampleSkew"] as? Bool == true { notes.append("Counters were sampled at different instants. CPU can exceed the observed host load.") }
    let readings = report["readings"] as? Row ?? [:]
    let sharedRows = readings["processes"] as? [Row] ?? []
    let grouped = shared ? sharedRows.isEmpty : report["clients"] is [Row]
    let values = shared ? (grouped ? report["tools"] as? [Row] ?? [] : sharedRows) :
                          report[grouped ? "clients" : "rows"] as? [Row] ?? []
    columns = [grouped ? "Client" : "Process",grouped ? "Count" : "Role","CPU","Memory",read + "/s",out + "/s","GPU ms/s"]
    for (index,entry) in values.prefix(100).enumerated() {
      let v = entry["values"] as? Row ?? entry
      let provider = entry[shared ? (grouped ? "id" : "tool") : "provider"] as? String ?? "Other"
      let role = (v["child"] as? Bool).map { $0 ? "Child" : "Direct" } ?? "—"
      let name = entry["name"] as? String ?? "Process \(index+1)"
      let label = grouped ? provider : provider + " · " + name
      let cpu = v["cpuPctRaw"] as? NSNumber ?? v["cpuPct"] as? NSNumber ?? v["cpuPercent"] as? NSNumber
      var info = [grouped ? "\(number(v["tools"] ?? v["children"])) child tools" : "Provider · " + provider]
      if let token = entry["processID"] { info.append(masked("Process reference",token)) }
      if !shared {
        info.append("\(read) \(amount(v["read"])) · \(out) \(amount(v["written"])) over \(sample)")
        if !grouped { info.append("Direct \(amount(v["directWriteBps"],rate:true)) · Children \(amount(v["childWriteBps"],rate:true))") }
      }
      add([label,grouped ? number(v["processes"] ?? v["count"]) : role,number(cpu,"%"),
           amount(v["memoryBytes"]),amount(v["readBps"],rate:true),amount(v["writeBps"],rate:true),
           number(v["gpuMsPerSecond"])],info,depth:v["depth"] as? Int ?? 0,selector:entry["processID"] as? String)
    }
    if let subset = report["matched"] as? Row, let n = subset["processes"] as? Int {
      notes.append("Matching \(n) processes · \(number(subset["cpuPct"],"% CPU")) · \(amount(subset["memoryBytes"])) memory · \(amount(subset["writeBps"],rate:true)) \(write.lowercased()). Totals above cover the full sample.")
    }
    if shared { empty = "The reporter did not share process or client details." }
  }

  private mutating func archiveCharts(_ r:Row,disk:Bool) {
    guard let data = r["series"] as? [Row] else {
      notes.append("Choose Details for a chart of this period on reporters running 0.8.1 or later.")
      return
    }
    let io = [("readBps",transfer ? "Incoming" : "AI reads","B/s"),("writeBps","AI " + write.lowercased(),"B/s")]
    let split = [("directWriteBps","Direct " + write.lowercased(),"B/s"),("childWriteBps","Child " + write.lowercased(),"B/s")]
    let cpu = [("cpuPercent","AI CPU · mean","%"),("peakMemoryBytes","Peak AI memory","B")]
    for (key,title,unit) in (disk ? io + split : cpu + io) {
      var points = [Row]()
      for row in data.prefix(ResourceSeries.limit) {
        guard let t = row["sampleEnd"] as? Int, let v = Self.value(row[key]) else { continue }
        let text = unit == "%" ? number(v,"%") : amount(v,rate:unit == "B/s")
        points.append(["time":t,"value":v,"text":text])
      }
      if !points.isEmpty {
        charts.append(["title":title,"style":unit,"points":points,"bars":points.count > 6])
      }
    }
    chartSource = "Archive · \(data.count) nonempty time buckets · Latest sample time shown for each bucket"
  }

  private mutating func archive(_ r:Row,disk:Bool) {
    let c = r["coverage"] as? Row ?? [:]
    let sample = r["sampleEnd"] as? Int
    if let sample {
      stat("AI CPU",number(r["cpuPercent"],"%"),number(r["cpuCores"]," cores"))
      stat("Memory",amount(r["memoryBytes"]),number(r["seconds"]," s sample"))
      stat("AI " + write.lowercased(),amount(r["written"]),read + " " + amount(r["read"]))
      stat("Host writes",amount(r["diskWrite"]),"Whole machine")
      notes.append("Sample ending \(time(sample)) · \(number(r["tokens"])) overlapping tokens in \(number(r["records"])) records. Overlap alone cannot identify the writer.")
      columns = ["Account and model","Overlapping tokens"]
      for model in (r["tokensByModel"] as? [Row] ?? []).prefix(100) {
        add([masked("Group",model["key"]),number(model["tokens"])],["Activity during the selected process sample."])
      }
      empty = "No model activity was reported in this interval."
    } else {
      archiveCharts(r,disk:disk)
      if disk {
        stat("AI clients",amount(r["direct"]),"Direct " + write.lowercased())
        stat("Child tools",amount(r["children"]),"Linked " + write.lowercased())
        stat("AI " + write.lowercased(),amount(r["written"]),read + " " + amount(r["read"]))
        stat("Host writes",amount(r["diskWrite"]),"Separate disk counter")
      } else {
        stat("Peak AI CPU",number(r["peakCPUPercent"],"%"),"Mean " + number(r["averageCPUPercent"],"%"))
        stat("Peak memory",amount(r["peakMemoryBytes"]),number(r["samples"]) + " samples")
        stat(transfer ? "Incoming" : "AI reads",amount(r["read"]),number(r["readSamples"]) + " intervals")
        stat(transfer ? "Outgoing" : "AI writes",amount(r["written"]),number(r["writtenSamples"]) + " intervals")
      }
      columns = ["Observed counter","Bytes","Reporting intervals"]
      for (key,title) in [("written","AI " + write.lowercased()),("read",transfer ? "Incoming" : "AI reads"),
                          ("direct","Direct clients"),("children","Child tools"),("runtimeWritten","Runtime " + write.lowercased()),
                          ("runtimeRead",transfer ? "Runtime incoming" : "Runtime reads"),
                          ("diskWrite","Whole host writes"),("diskRead","Whole host reads")] {
        add([title,amount(r[key]),number(r[key+"Samples"])],["Measured intervals only. Process and host totals overlap."])
      }
      notes.append("\(number(c["measuredSeconds"]," s")) observed · \(number(c["gapSeconds"]," s")) missing · \(number(c["invalidSamples"])) invalid samples")
      notes.append("CPU · \(number(r["averageCPUCores"]," cores")) mean · \(number(r["cpuObservedSeconds"]," s")) observed · Peak at \(time(r["peakCPUSampleEnd"]))")
    }
    if r["legacyProcessIO"] as? Bool == true { notes.append("Earlier Linux counters can include completed children twice.") }
  }
}
