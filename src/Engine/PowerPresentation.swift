import Foundation

/// One presentation for the terminal, both desktop clients and authorized
/// machine views. No source lookups are permitted on the rendering side.
enum PowerPresentation {
  static let pairingNote = "No paired power reading after startup or a timing gap."

  /// A visible gap carries no wattage, zero, chart point or energy estimate.
  /// Both desktop clients use this same panel while the collector re-pairs.
  static func unpaired(at t:Int) -> ObjectMap {
    ["title":"System power","local":"—","source":pairingNote + " · " + time(t)]
  }

  private static func quantity(_ value:Double?,_ unit:String) -> String {
    guard let value, value.isFinite, value >= 0 else { return "—" }
    let display = value > 0 && value < 0.01 ? "<0.01" :
      value.formatted(.number.precision(.fractionLength(0...(value < 10 ? 2 : 1))))
    return display + " " + unit
  }
  static func watts(_ x:Double?) -> String { quantity(x,"W") }
  static func energy(_ x:Double?) -> String {
    guard let x, x >= 1000 else { return quantity(x,"Wh") }
    return quantity(x/1000,"kWh")
  }
  private static func elapsed(_ dt:Double) -> String {
    dt < 60 ? quantity(dt,"s") : duration(Int(dt.rounded()))
  }
  private static func time(_ t:Int) -> String {
    dateAt(t).formatted(date:.abbreviated,time:.shortened)
  }
  private static func source(_ key:PowerSample.Source) -> String {
    switch key {
    case .battery: return "Battery discharge · Whole computer"
    case .calibrated: return "System estimate · Your idle and full-load readings"
    case .device: return "System estimate · Hardware readings and load"
    case .modeled: return "System estimate · Generic hardware model · Low confidence"
    case .mixed: return "System estimate · Mixed sources"
    }
  }
  private static func meter(_ key:PowerSample.SystemSensor) -> String {
    switch key {
    case .appleSMC: return "System sensor · Apple SMC (PSTR)"
    case .linuxACPI: return "ACPI system meter"
    case .windowsPMI: return "Windows system input meter"
    }
  }
  static func basis(_ p:PowerSample) -> String {
    guard let sensor = p.systemSensor else { return source(p.source) }
    let interval = p.averagingMilliseconds.map { " · " + quantity(Double($0)/1000,"s") + " average" } ?? ""
    return meter(sensor) + interval
  }
  static func basis(_ e:PowerEnergy) -> String {
    if let sensor = e.systemSensor { return meter(sensor) }
    if e.sources == [.device], (e.sensorSeconds ?? 0) > 0 { return source(.mixed) }
    return e.sources.count == 1 ? source(e.sources[0]) : source(.mixed)
  }
  static func systemLabel(_ p:PowerSample) -> String {
    if p.systemSensor != nil { return "System sensor" }
    if p.source == .battery { return "Battery draw" }
    return p.source == .mixed ? "Mixed sources" : "System estimate"
  }
  static func hourLabel(_ e:PowerEnergy) -> String {
    if e.systemSensor != nil || e.sources == [.battery] { return "Last hour · sensor" }
    if e.sources.count != 1 || e.sources == [.mixed] || (e.sensorSeconds ?? 0) > 0 { return "Last hour · mixed" }
    return "Last hour · model"
  }
  static func coverageNote(_ e:PowerEnergy) -> String? {
    guard let sensor = e.sensorSeconds, sensor > 0 else { return nil }
    return elapsed(sensor) + " of " + elapsed(e.seconds) + " covered by system sensors. Wh integrates sampled power."
  }
  private static func row(_ title:String,_ value:String,_ note:String) -> ObjectMap {
    ["title":title,"value":value,"note":note]
  }
  private static func chart(_ series:[ObjectMap]) -> ObjectMap? {
    var points = [ObjectMap](), latest = 0
    for entry in series.suffix(ResourceSeries.limit) {
      guard let time = entry["sampleEnd"] as? Int, time > latest, time <= 4_102_444_800,
            let n = QuotaPolicy.number(entry["systemW"]), (0...PowerSample.maximum).contains(n.doubleValue) else { continue }
      var point:ObjectMap = ["time":time,"value":n.doubleValue]
      var label = watts(n.doubleValue) + " system"
      // The compact point rounds three AI terms and the host to mW.
      // Four rounding errors of at most 0.5 mW give the 2 mW bound.
      if let ai = QuotaPolicy.number(entry["aiW"]), (0...PowerSample.maximum).contains(ai.doubleValue),
         ai.doubleValue <= n.doubleValue + 0.002 {
        let amount = min(ai.doubleValue,n.doubleValue)
        point["linked"] = amount
        label += " · " + watts(amount) + " AI estimate"
      }
      point["text"] = label
      points.append(point)
      latest = time
    }
    return points.count > 1 ? ["title":"System power","style":"W","points":points] : nil
  }
  static func local(_ load:Load,now:Int) -> ObjectMap? {
    guard (1...4_102_444_800).contains(load.t), load.t <= now+10 else { return nil }
    if load.seconds == 0 { return unpaired(at:load.t) }
    guard let power = load.power else { return nil }
    return current(power,at:load.t,seconds:load.seconds)
  }
  static func current(_ p:PowerSample,at t:Int,seconds:Double,history:[[Int]] = [],
                      hour:PowerEnergy? = nil) -> ObjectMap? {
    guard p.valid, (1...4_102_444_800).contains(t), (0.1...160).contains(seconds) else { return nil }
    var rows = [
      row("AI share",watts(p.aiW),"Estimated on this machine"),
      row("Local AI",watts(p.localW),p.serviceOnly ? "Service and its children" :
          p.serviceIncluded ? "Includes service samples" : "Direct runtimes"),
      row("Other AI clients",watts(p.clientW),"Direct apps, including cloud clients"),
      row("Child processes",watts(p.childrenW),p.serviceOnly ? "Included in service" :
          p.childrenW == nil ? "No separate reading" : watts(p.localChildW) + " from local AI"),
      row("Other system",watts(p.otherW),"Idle and unassigned work")
    ]
    if let taskCPU = p.taskCPUW {
      rows.append(row("Linked CPU energy rate",watts(taskCPU),"macOS task accounting · Included in AI"))
    }
    if let w = p.serviceW, !p.serviceOnly {
      rows.append(row("Largest service",watts(w),"Estimated separately · May overlap"))
    }
    if let watts = p.packageW { rows.append(row("CPU package",self.watts(watts),"Sensor · Can include graphics")) }
    if let board = p.deviceW {
      rows.append(row(p.deviceType == "AMD" ? "AMD chip" : "NVIDIA board",watts(board),
                      p.deviceType == "AMD" ? "Sensor · May include CPU" : "Sensor · Includes idle draw"))
    }
    var notes = [String]()
    if p.systemSensor == .appleSMC { notes.append("Mac system load. Charger input and battery charging are separate.") }
    if p.source == .device && p.systemSensor == nil {
      notes.append("Component sensors cover part of this computer. The system total is modeled.")
    }
    if p.gpuLinked {
      notes.append(p.taskCPUW == nil ? "Estimated from CPU and GPU time. GPU work can overlap." :
        "macOS CPU energy counters and estimated GPU activity. GPU work can overlap.")
    }
    else if p.gpuActive { notes.append("GPU activity lacks a matching process counter. Its power stays unassigned.") }
    if p.partial { notes.append("Limited attribution. Some work could not be separated or observed.") }
    if p.source == .modeled { notes.append("For a better estimate, enter idle and full CPU watts in Usage → Costs.") }
    var panel:ObjectMap = [
      "title":"System power","watts":watts(p.systemW),"source":basis(p) + " · " + time(t),
      "systemLabel":systemLabel(p),"aiLabel":"AI estimate",
      "scope":"AI shares are estimates. Cloud servers are excluded.",
      "coverage":elapsed(seconds*p.coverage) + " sample","local":watts(p.localTotalW),
      "localNote":p.serviceOnly ? "From the visible runtime service" : "Local runtimes and their linked children",
      "rows":rows,"notes":notes
    ]
    if let ai = p.aiW { panel["aiShare"] = min(1,ai / p.systemW) }
    if let hour, hour.until == t+1, hour.systemWh != nil {
      panel["energy"] = energy(hour.systemWh)
      panel["energyLabel"] = hourLabel(hour)
      if let note = coverageNote(hour) { panel["notes"] = notes + [note] }
      panel["coverage"] = "Last hour · " + elapsed(hour.seconds) + " covered · " + energy(hour.aiWh) + " linked to AI"
    }
    let series = history.compactMap { point -> ObjectMap? in
      guard MachineReport.validPowerPoint(point,at:t) else { return nil }
      var entry:ObjectMap = ["sampleEnd":point[0],"systemW":Double(point[1])/1000]
      if point[2] >= 0 && point[3] >= 0 {
        entry["aiW"] = Double(point[2]+point[3]+max(0,point[4]))/1000
      }
      return entry
    }
    if var plot = chart(series) {
      plot["bucketOrigin"] = 0
      plot["bucketSeconds"] = 60
      panel["chart"] = plot
    }
    return panel
  }

  static func history(_ loads:[Load],from:Int,until:Int) -> ObjectMap? {
    var total = PowerEnergy(from:from,until:until)
    guard from >= 0, until > from, until <= 4_102_444_801 else { return nil }
    var series = ResourceSeries(from..<until)
    for sample in loads { total.add(sample); series.append(sample) }
    guard total.samples > 0 else { return nil }
    return history(total,series:series.rows)
  }
  static func history(_ e:PowerEnergy,series:[ObjectMap]) -> ObjectMap {
    var rows = [
      row("AI share",energy(e.aiWh),"Estimated on this machine"),
      row("Local AI",energy(e.localDirectWh),e.serviceIncluded ? "Includes service samples" : "Direct runtimes"),
      row("Other AI clients",energy(e.clientWh),"Direct apps, including cloud clients"),
      row("Child processes",energy(e.childrenWh),e.childrenWh == nil ? "No separate reading" :
          energy(e.localChildWh) + " from local AI"),
      row("Other system",energy(e.otherWh),"Idle and unassigned work")
    ]
    if let cpu = e.taskCPUWh { rows.append(row("Linked CPU energy",energy(cpu),"macOS task accounting · Included in AI")) }
    let evidence = basis(e)
    var notes = e.partial ? ["Partial coverage. Gaps are excluded and may hide additional work."] : []
    if let note = coverageNote(e) { notes.append(note) }
    var panel:ObjectMap = [
      "title":"System energy","watts":watts(e.meanW) + " avg","energy":energy(e.systemWh),
      "systemLabel":"System energy","aiLabel":"AI estimate",
      "local":energy(e.localWh),"localNote":"Local AI including linked children",
      "source":evidence + " · " + time(e.from == 0 ? e.firstAt ?? 0 : e.from) + " – " + time(e.until),
      "scope":"Observed intervals only. AI shares are estimates.",
      "coverage":elapsed(e.seconds) + " of " + elapsed(e.elapsed) + " covered · " + elapsed(e.localSeconds) + " with attribution",
      "rows":rows,"notes":notes
    ]
    if let ai = e.aiWh, let system = e.systemWh, system > 0 {
      panel["aiShare"] = min(1,ai / system)
    }
    if var plot = chart(series) {
      if e.elapsed > 3600 { plot["bars"] = true }
      ResourceSeries.annotateChart(&plot,from:e.from,until:e.until)
      panel["chart"] = plot
    }
    return panel
  }
}
