import SwiftUI
import AppKit
import UniformTypeIdentifiers

// The same local report is rendered by both desktops. No folder enumeration,
// device polling or estimates are performed by the view.
private typealias StorageRow = [String: Any]

/// An older reporter or a read-only Fleet snapshot cannot opt a folder in.
struct StorageWorkingDirectoryControl {
  let title: String
  let status: String
  let action: [String]?

  init(folder: [String: Any]) {
    guard folder["workingDirectorySupported"] as? Bool == true,
          let enabled = folder["workingDirectoryEnabled"] as? Bool,
          let id = folder["id"] as? String, UUID(uuidString: id) != nil else {
      title = "Working directory unavailable"
      status = title
      action = nil
      return
    }
    title = enabled ? "Stop linking" : "Link working directory"
    status = enabled ? "Working directory linked" : "Working directory matching off"
    action = ["folders", "context", "--id", id, "--working-directory", enabled ? "off" : "on", "--apply"]
  }
}

enum DiskFormat {
  static let faint = Color(red: 0.65, green: 0.70, blue: 0.76)
  static let surface = Color(red: 0.094, green: 0.118, blue: 0.149)
  static let capacity = Color(red: 0.51, green: 0.71, blue: 0.99)
  static let caution = Color(red: 1, green: 0.77, blue: 0.45)

  static func value(_ raw: Any?) -> Double? {
    guard let number = raw as? NSNumber, !isBoolean(number), number.doubleValue.isFinite else { return nil }
    return number.doubleValue
  }
  static func number(_ n: Double, _ places: Int = 1) -> String {
    n.formatted(.number.precision(.fractionLength(0...places)))
  }
  static func bytes(_ raw: Any?) -> String {
    guard var n = value(raw), n >= 0 else { return "—" }
    let units = ["B", "KB", "MB", "GB", "TB", "PB", "EB"]
    var index = 0
    while n >= 1000 && index < units.count - 1 { n /= 1000; index += 1 }
    return number(n, n < 10 ? 2 : 1) + " " + units[index]
  }
  static func change(_ raw: Any?) -> String {
    guard let n = value(raw) else { return "Change unavailable" }
    if n == 0 { return "No net change" }
    return bytes(abs(n)) + (n > 0 ? " added" : " freed")
  }
  // A difference between counters can have either sign. A negative gap
  // does not necessarily mean files were deleted or space was reclaimed.
  static func signedBytes(_ raw: Any?) -> String {
    guard let n = value(raw) else { return "—" }
    return (n > 0 ? "+" : n < 0 ? "−" : "") + bytes(abs(n))
  }
  static func processCoverage(_ summary: [String: Any]) -> String? {
    var parts = [String]()
    if summary["partial"] as? Bool == true { parts.append("Partial coverage") }
    if let count = summary["missingProcessSamples"] as? Int, count > 0 {
      parts.append(count.formatted() + (count == 1 ? " missing process sample" : " missing process samples"))
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }
  static func lostEndpoints(_ summary: [String: Any]) -> String? {
    let partial = summary["endpointCoveragePartial"] as? Bool == true
    guard let count = summary["lostProcessEndpoints"] as? Int, count > 0 else {
      return partial ? "Counts of missing final readings are incomplete." : nil
    }
    let noun = count == 1 ? " observed process" : " observed processes"
    var detail = "Final reading missing for " + count.formatted() + noun
    if let children = summary["lostChildEndpoints"] as? Int, children > 0 {
      detail += ", including " + children.formatted() + (children == 1 ? " child" : " children")
    }
    return detail + (partial ? ". Counts cover only some checks." : ".")
  }
  fileprivate static func category(_ item: StorageRow) -> String {
    let kind = item["category"] as? String ?? "AI tool data"
    let state = item["state"] as? String ?? "unknown"
    let change = change(item["growthBytes"])
    return [kind, change, state].joined(separator: " · ")
  }
  fileprivate static func folderEntry(_ item: StorageRow) -> String {
    if let amount = value(item["allocatedBytes"]) {
      return bytes(amount) + " on disk · " + change(item["allocatedGrowthBytes"])
    }
    if let amount = value(item["observedAllocatedBytes"]) {
      return bytes(amount) + " observed · Partial scan"
    }
    return bytes(item["logicalBytes"]) + " logical · " + change(item["growthBytes"])
  }
  fileprivate static func deviceWrites(_ item: StorageRow) -> String {
    if let measured = value(item["hostBytesWritten"]) { return bytes(measured) }
    return (item["hostBytesWrittenExact"] as? String).map { $0 + " B" } ?? "—"
  }
  fileprivate static func counter(_ item: StorageRow, _ name: String) -> String {
    if value(item[name]) != nil, let n = item[name] as? Int, n >= 0 { return n.formatted() }
    guard let exact = item[name + "Exact"] as? String, (1...48).contains(exact.utf8.count),
          exact.utf8.allSatisfy({ (48...57).contains($0) }) else { return "—" }
    return Int(exact)?.formatted() ?? exact
  }
  fileprivate static func writeBounds(_ item: StorageRow) -> String? {
    let lower = counter(item, "hostBytesWrittenLower")
    let upper = counter(item, "hostBytesWrittenUpper")
    guard lower != "—", upper != "—" else { return nil }
    return lower + " to " + upper + " B"
  }
  static func percent(_ raw: Any?) -> String {
    guard let n = value(raw) else { return "—" }
    if n > 0 && n < 0.1 { return "<" + (0.001).formatted(.percent.precision(.fractionLength(1))) }
    return (n / 100).formatted(.percent.precision(.fractionLength(0...1)))
  }
  static func duration(_ raw: Any?) -> String {
    guard let seconds = value(raw), seconds > 0 else { return "No time measured" }
    if seconds < 60 { return number(seconds) + " s" }
    if seconds < 3600 { return number(seconds / 60) + " min" }
    return number(seconds / 3600) + " h"
  }
  static func date(_ raw: Any?) -> String {
    StorageDates().stamp(raw)
  }
  static func iso(_ date: Date) -> String {
    let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
  }
}

// Fleet reports can use the controller's explicitly requested calendar.
// Default to the display machine's clock unless a validated zone was supplied.
struct StorageDates {
  let zone: TimeZone
  let name: String?
  init(_ snapshot: [String: Any] = [:]) {
    let selections = snapshot["selections"] as? [String: Any]
    let requested = selections?["--timezone"] as? String ?? snapshot["timeZone"] as? String
    if let requested, FleetToolQuery.zones.contains(requested), let chosen = TimeZone(identifier: requested) {
      zone = chosen
      name = requested
    } else {
      zone = .current
      name = nil
    }
  }

  private func format(_ date: Date, _ components: Date.FormatStyle) -> String {
    var style = components
    style.timeZone = zone
    return date.formatted(style)
  }
  func stamp(_ raw: Any?) -> String {
    guard let n = DiskFormat.value(raw) else { return "—" }
    return format(Date(timeIntervalSince1970: n), .init(date: .abbreviated, time: .shortened))
  }
  func period(_ start: Any?, _ end: Any?) -> String {
    let suffix = name.map { " · " + $0 } ?? ""
    return stamp(start) + " – " + stamp(end) + suffix
  }
  // Older managed snapshots have no schedule. A missing field is not
  // evidence that the reporter is set to manual.
  func scheduleRows(_ rule: [String: Any]) -> [(String, String)] {
    switch rule["state"] as? String {
    case "manual": return [("Schedule", "Manual only")]
    case "unavailable": return [("Schedule", "Unavailable")]
    case "enabled":
      guard let hours = rule["everyHours"] as? Int, [6, 24].contains(hours) else { return [] }
      var rows = [("Schedule", "Every \(hours) hours")]
      if let next = DiskFormat.value(rule["nextAt"]) { rows.append(("Next check due", stamp(next))) }
      if let last = DiskFormat.value(rule["lastAttempt"]) { rows.append(("Last scheduled attempt", stamp(last))) }
      return rows
    default: return []
    }
  }
  func label(_ date: Date, hourly: Bool, shortRange: Bool, detailed: Bool) -> String {
    if detailed { return format(date, .init(date: .abbreviated, time: hourly ? .shortened : .omitted)) }
    if hourly { return format(date, .dateTime.hour()) }
    if shortRange { return format(date, .dateTime.weekday(.abbreviated)) }
    return format(date, .dateTime.month(.abbreviated).day())
  }
}

// Format only the evidence in the report. An interval can have a whole-host
// observation, a counter change on one device, both or neither.
struct StorageDriveDisplay {
  let item: [String: Any]
  var displayDates = StorageDates()
  var historicalReport = false
  func prefix(position:Int, count:Int) -> String {
    if let token = item["driveID"] as? String, FleetID.valid(token) {
      return "Drive " + token.prefix(8).uppercased() + " · "
    }
    return count > 1 ? "Reading \(position+1) · " : ""
  }
  private var change: StorageRow { item["change"] as? StorageRow ?? [:] }
  var historical: Bool {
    change["state"] as? String == "historical" || (historicalReport && change["state"] as? String == "measured")
  }
  var hasInterval: Bool { historical || change["state"] as? String == "measured" }
  var lifetimeBounds: String? { DiskFormat.writeBounds(item) }
  var intervalBounds: String? { hasInterval ? DiskFormat.writeBounds(change) : nil }
  var spareMargin: String? {
    guard let points = DiskFormat.value(item["spareMarginPoints"]) else { return nil }
    let sign = points > 0 ? "+" : points < 0 ? "−" : ""
    return sign + DiskFormat.number(abs(points), 0) + (abs(points) == 1 ? " percentage point" : " percentage points")
  }
  var warnings: [String] {
    (item["criticalWarningReasons"] as? [String] ?? []).filter(Self.warningLabels.contains)
  }
  private static let warningLabels = Set(StorageDeviceReading.warningReasons(255))
  var trend: [String: Any]? {
    guard let trend = item["writeTrend"] as? StorageRow,
          let state = trend["state"] as? String, ["measured", "historical"].contains(state),
          let average = DiskFormat.value(trend["averageHostWriteBytesPerDay"]), average >= 0 else { return nil }
    return trend
  }
  var dailyAverage: String? {
    guard let trend else { return nil }
    let old = historicalReport || trend["state"] as? String == "historical" || item["state"] as? String == "stale"
    let label = old ? "Historical average" : "Drive average"
    return label + " · " + DiskFormat.bytes(trend["averageHostWriteBytesPerDay"]) + "/day"
  }
  var trendSpan: String? {
    guard let trend else { return nil }
    let checks = DiskFormat.counter(trend, "samples") + " checks"
    return checks + " over " + DiskFormat.duration(trend["seconds"])
  }
  func counters(interval: Bool) -> [(String, String)] {
    let source = interval ? change : item
    let fields = [("Host write commands", "hostWriteCommands"), ("Power cycles", "powerCycles"),
                  ("Unsafe shutdowns", "unsafeShutdowns"), ("Power-on hours", "powerOnHours")]
    return fields.compactMap { name, key in
      let value = DiskFormat.counter(source, key)
      return value == "—" ? nil : (name, value)
    }
  }
  var needsAttention: Bool {
    let key = item["state"] as? String == "stale" ? "observedHealth" : "health"
    return ["warning", "failed"].contains(item[key] as? String ?? "")
  }
  static func alerts(_ report:[String:Any]) -> String? {
    guard let values = report["alerts"] as? StorageRow else { return nil }
    let active = values["current"] as? Int ?? 0
    let past = values["historical"] as? Int ?? 0
    guard active > 0 || past > 0 else { return nil }
    return "Alerts across readings · \(active) current · \(past) historical"
  }
  private var observed: StorageRow {
    guard hasInterval else { return [:] }
    return change["observed"] as? StorageRow ?? [:]
  }
  var endurance: String {
    guard let used = DiskFormat.value(item["percentUsed"]) else { return "—" }
    return (item["percentUsedAtLeast"] as? Bool == true ? "≥" : "") + DiskFormat.percent(used)
  }
  static let enduranceNote = "SSD firmware estimates lifetime endurance used, including before AgentMeter. It cannot tell you remaining life, disk fullness or AI’s share of wear."
  static let endurancePrecision = "The estimate moves in whole percentage points. Wear can accumulate before the number changes."
  var hasLifetimeEstimate: Bool { item["protocol"] as? String == "NVMe" && endurance != "—" }
  var enduranceWindow: [String: Any]? {
    guard hasLifetimeEstimate, let window = item["enduranceWindow"] as? StorageRow,
          DiskFormat.value(window["firstPercentUsed"]) != nil, DiskFormat.value(window["lastPercentUsed"]) != nil,
          DiskFormat.value(window["from"]) != nil, DiskFormat.value(window["until"]) != nil else { return nil }
    return window
  }
  var enduranceHistory: String? {
    guard let window = enduranceWindow else { return nil }
    let first = DiskFormat.percent(window["firstPercentUsed"])
    let last = DiskFormat.percent(window["lastPercentUsed"])
    return first + " at earliest check shown · " + last + " at last check"
  }
  var healthLabel: String {
    let health = DiskOverview.health(item)
    return historicalReport && item["state"] as? String == "fresh" ? "At last check · " + health : health
  }
  var status: String {
    let origin = item["origin"] as? String == "imported" ? "Imported · " : ""
    let label = hasLifetimeEstimate ? " of rated endurance used" : " endurance used"
    let wear = endurance == "—" ? "" : " · " + endurance + label
    let old = historicalReport || item["state"] as? String == "stale"
    let stamp = old ? " · " + displayDates.stamp(item["sampledAt"]) : ""
    return origin + healthLabel + wear + stamp
  }
  var interval: String? {
    guard hasInterval else { return nil }
    let written = DiskFormat.deviceWrites(change)
    guard written != "—" else { return nil }
    let label = historical ? "Last interval · " : "Drive writes · "
    let duration = DiskFormat.duration(change["seconds"])
    if let bounds = intervalBounds {
      let low = DiskFormat.bytes(change["hostBytesWrittenLower"])
      let high = DiskFormat.bytes(change["hostBytesWrittenUpper"])
      if low != high { return label + bounds + " in " + duration }
      return label + "≈" + written + " in " + duration
    }
    return label + written + " in " + duration
  }
  var comparisonNote: String? {
    switch change["state"] as? String {
    case "baseline": return "Check this drive again to measure change."
    case "unverified": return "The source could not identify this drive across checks."
    case "counter-reset": return "A lifetime counter decreased. A new baseline is needed."
    case "different-device": return "No earlier reading matches this device."
    case "stale": return "Check again for a current reading."
    default: return nil
    }
  }
  var observationRows: [(String, String)] {
    StorageActivityDisplay(context: observed).rows
  }
  var observationNote: String {
    let context = observed
    guard !context.isEmpty else { return "" }
    let partial = DiskFormat.processCoverage(context).map { $0 + ". " } ?? ""
    let transfer = context["ioKind"] as? String == "transfer" ? "Transfers can include network activity. " : ""
    return partial + transfer + "Whole-machine counters can span several drives. Wear cannot be assigned to AI."
  }
}

/// A device reading and a pair of scans can each carry an independent
/// whole-machine observation. Never substitute the selected period's totals.
struct StorageActivityDisplay {
  let context: [String: Any]
  var rows: [(String, String)] {
    guard !context.isEmpty else { return [] }
    func measure(_ amount: String, _ coverage: String) -> String {
      DiskFormat.bytes(context[amount]) + " · " + DiskFormat.percent(context[coverage]) + " coverage"
    }
    let basis = context["ioKind"] as? String
    let ai = basis == "transfer" ? "AI transfers" : basis == "storage" ? "AI process writes" : "AI process activity"
    return [("Host writes", measure("hostWriteBytes", "coveragePct")),
            (ai, measure("aiWriteBytes", "observerCoveragePct")),
            ("Direct apps", DiskFormat.bytes(context["directWriteBytes"])),
            ("Child processes", DiskFormat.bytes(context["childWriteBytes"]))]
  }
  var source: String {
    var parts = ["Whole-machine archive"]
    if let samples = context["samples"] as? Int {
      parts.append(samples.formatted() + (samples == 1 ? " sample" : " samples"))
    }
    if let seconds = DiskFormat.value(context["measuredSeconds"]), seconds > 0 {
      parts.append(DiskFormat.duration(seconds) + " host")
    }
    if let seconds = DiskFormat.value(context["observerSeconds"]), seconds > 0 {
      parts.append(DiskFormat.duration(seconds) + " apps")
    }
    return parts.joined(separator: " · ")
  }
  var limitations: String? {
    var notes = [String]()
    if let coverage = DiskFormat.processCoverage(context) { notes.append(coverage + ".") }
    if context["ioKind"] as? String == "transfer" { notes.append("Transfers can include network activity.") }
    if context["comparison"] as? String == "inclusive-children" {
      notes.append("Older Linux counters can count child writes twice.")
    }
    if context["directOnly"] as? Bool == true { notes.append("Child tracking was off for some samples.") }
    if (context["legacySamples"] as? Int ?? 0) > 0 { notes.append("Some samples have totals only.") }
    return notes.isEmpty ? nil : notes.joined(separator: " ")
  }
  var route: StorageWriterRoute? {
    // The reporter supplies the exact half-open writer query. Scan times
    // use different boundaries, so do not build a route from the peak itself.
    guard DiskFormat.value(context["from"]) != nil, DiskFormat.value(context["until"]) != nil else { return nil }
    return StorageWriterRoute(context)
  }
}

/// The engine chooses comparable scans and computes signed changes. Their
/// interval need not match the latest two scans shown in the details.
struct StorageBalanceDisplay {
  let item: [String: Any]
  var reported: Bool { item["state"] as? String == "reported" }
  var stale: Bool { item["stale"] as? Bool == true }
  var verified: Bool { item["scopeVerified"] as? Bool == true }
  var rows: [(String, String)] {
    [("Home volume used", DiskFormat.signedBytes(item["homeUsedChangeBytes"])),
     ("Known AI folders", DiskFormat.signedBytes(item["toolChangeBytes"])),
     ("Difference", DiskFormat.signedBytes(item["gapBytes"]))]
  }
  var peak: [String: Any]? {
    guard reported, let peak = item["peak"] as? StorageRow,
          let rise = DiskFormat.value(peak["gapBytes"]), rise > 0,
          let net = DiskFormat.value(item["gapBytes"]), rise > net else { return nil }
    return peak
  }
  var peakActivity: StorageActivityDisplay? {
    // A rise equal to the net change is redundant on the compact card,
    // but the observation for that interval is still useful in Details.
    guard reported, let peak = item["peak"] as? StorageRow,
          let observed = peak["observed"] as? StorageRow,
          observed["samples"] as? Int != 0,
          ["hostWriteBytes","aiWriteBytes","directWriteBytes","childWriteBytes"].contains(where: {
            (DiskFormat.value(observed[$0]) ?? -1) >= 0
          }) else { return nil }
    return StorageActivityDisplay(context: observed)
  }
}

/// Only the engine's fixed metadata labels belong in this breakdown.
struct StorageRetainedDisplay {
  let item: ObjectMap
  let rows: [ObjectMap]
  init?(_ parent: ObjectMap) {
    guard let item = parent["retained"] as? ObjectMap, item["source"] as? String == "file-metadata",
          let scope = StorageRetained.Scope(rawValue: item["scope"] as? String ?? "") else { return nil }
    let rows = (item["rows"] as? [ObjectMap] ?? []).filter {
      guard let group = StorageRetained.Group(rawValue: $0["name"] as? String ?? "") else { return false }
      return scope.permits(group)
    }
    guard !rows.isEmpty else { return nil }
    self.item = item
    self.rows = rows
  }
  var route: StorageWriterRoute? {
    guard item["partial"] as? Bool == false, let raw = item["writers"] as? ObjectMap,
          let route = StorageWriterRoute(raw), route.wholeSamples, route.from > 0,
          route.from - 1 == item["baselineAt"] as? Int, route.until - 1 == item["at"] as? Int else { return nil }
    return route
  }
}

/// A bounded pass may already have useful observations. Keep creation
/// evidence, the scan itself and the previous growth baseline separate.
struct StorageBuildDisplay {
  let item: [String: Any]
  init?(folder: [String: Any]) {
    guard let item = folder["analysis"] as? StorageRow,
          let state = item["state"] as? String, ["reported", "partial", "in-progress"].contains(state) else { return nil }
    self.item = item
  }
  static func label(_ folder: [String: Any], managed: Bool) -> String {
    if !managed { return folder["alias"] as? String ?? "Folder" }
    guard let id = folder["id"] as? String, FleetID.valid(id) else { return "Folder" }
    return "Folder " + id.prefix(8).uppercased()
  }
  var rows: [[String: Any]] {
    // Preserve the engine's order, including its treatment of missing dates.
    (item["rows"] as? [StorageRow] ?? []).filter {
      guard let name = $0["name"] as? String else { return false }
      return StorageBuildEvidence.categories.contains(name)
    }
  }
  var resumable: Bool { item["state"] as? String == "in-progress" && item["resumable"] as? Bool == true }
  var status: String? {
    switch item["state"] as? String {
    case "in-progress": return "Scan in progress · Partial results"
    case "partial": return "Partial results · Some files could not be measured"
    default: return nil
    }
  }
  var basis: String {
    switch item["basis"] as? String {
    case "footprint": return "Largest recent unexplained increase"
    case "previous-scan": return "Since the previous scan"
    case "last-day": return "24 hours before the scan"
    default: return "File creation period"
    }
  }
  var progress: String {
    let entries = DiskFormat.counter(item, "entries") + " entries"
    let passes = DiskFormat.counter(item, "passes")
    return entries + " · " + passes + (passes == "1" ? " pass" : " passes")
  }
  var created: String { DiskFormat.bytes(item["createdBytes"]) }
  var topCategory: String? {
    guard let first = rows.first, let name = first["name"] as? String,
          let amount = DiskFormat.value(first["createdBytes"]), amount > 0 else { return nil }
    return name + " · " + DiskFormat.bytes(amount)
  }
}

private struct DiskBox<Content: View>: View {
  @ViewBuilder let content: Content
  var body: some View {
    VStack(alignment: .leading, spacing: 9) { content }
      .padding(15).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(DiskFormat.surface, in: RoundedRectangle(cornerRadius: 13))
      .overlay(RoundedRectangle(cornerRadius: 13).stroke(.white.opacity(0.085)))
  }
}

// A selection is only a draft. The separate Save action is the sole path
// from these controls to a persistent background schedule.
private struct DiskScheduleEditor: View {
  let schedule: StorageRow
  let health: Bool
  let save: (String) -> Void
  @State private var draft: String?

  private var saved: String {
    DiskFormat.value(schedule["everyHours"]).map { String(Int($0)) } ?? "off"
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      if schedule["state"] as? String == "unavailable" {
        Text("Schedule unavailable. Refresh the report and try again.").foregroundStyle(DiskFormat.caution)
      } else {
        HStack {
          Picker(health ? "Drive checks" : "AI folder scans", selection: Binding(get: { draft ?? saved }, set: { draft = $0 })) {
            Text("Manual only").tag("off")
            Text("Every 6 hours").tag("6")
            Text("Every 24 hours").tag("24")
          }
          Button("Save schedule") { if let draft, draft != saved { save(draft) } }
            .disabled(draft == nil || draft == saved)
        }
        Text(health ? "While AgentMeter runs, scheduled SMART checks read device counters and may wake a sleeping drive."
                    : "While AgentMeter runs, scheduled scans measure known AI folders without reading file contents.")
          .fixedSize(horizontal: false, vertical: true).font(.caption).foregroundStyle(DiskFormat.faint)
        if let next = DiskFormat.value(schedule["nextAt"]) {
          Text("Next scheduled check · " + DiskFormat.date(next)).font(.caption)
        }
      }
    }
  }
}

struct DiskBars: View {
  let rows: [[String: Any]]
  let hourly: Bool
  let appSeries: String
  let picked: Int?
  let onChoose: (Int?) -> Void
  var inspectionOnly = false
  var displayDates = StorageDates()
  @State private var focus: Int?
  @State private var hover: Int?
  @Environment(\.agentMeterChartValues) private var showValues
  @Environment(\.agentMeterReducedMotion) private var reduced
  @Environment(\.agentMeterQuietUpdates) private var quiet
  @FocusState private var keyboard: Bool

  private var active: Int? { hover ?? focus ?? picked }
  private var actionName: Text { inspectionOnly ? Text("Inspect interval") : Text("Filter writers") }
  private var keyHelp: String {
    let instructions = inspectionOnly ? "Select a bar or use arrow keys to inspect an interval. Dots mark missing readings."
      : "Select a bar or press Return to filter writers. Escape clears the filter. Dots mark missing readings."
    return evidence + "\n" + instructions
  }
  private var processKey: String { inspectionOnly ? "writeBytes" : "aiWriteBytes" }
  private func choose(_ index: Int?) {
    hover = nil
    focus = nil
    onChoose(index == picked ? nil : index)
  }
  private func label(_ index: Int, detailed: Bool = false) -> String {
    guard rows.indices.contains(index), let time = DiskFormat.value(rows[index]["from"]) else { return "—" }
    let date = Date(timeIntervalSince1970: time)
    return displayDates.label(date, hourly: hourly, shortRange: rows.count <= 8, detailed: detailed)
  }
  private func detail(_ index: Int) -> String {
    guard rows.indices.contains(index) else { return "" }
    let row = rows[index]
    let host = "Host " + DiskFormat.bytes(row["hostWriteBytes"])
    let ai = appSeries + " " + DiskFormat.bytes(row[processKey])
    return [label(index, detailed: true), host, ai].joined(separator: " · ")
  }
  private var range: String {
    if let active, rows.indices.contains(active) { return detail(active) }
    guard let start = rows.first?["from"] else { return "No recorded intervals" }
    if showValues { return "Latest · " + detail(rows.count-1) }
    if inspectionOnly { return "Host on left · Selection on right · Select an interval for details" }
    let end = DiskFormat.value(rows.last?["until"]).map { $0 - 1 }
    return displayDates.period(start, end)
  }
  private var evidence: String {
    guard let active, rows.indices.contains(active) else { return range }
    let item = rows[active]
    let direct = "Direct " + DiskFormat.bytes(item["directWriteBytes"])
    let child = "Child " + DiskFormat.bytes(item["childWriteBytes"])
    if inspectionOnly { return range + "\n" + direct + " · " + child }
    let host = "Host coverage " + DiskFormat.percent(item["coveragePct"])
    let app = "App coverage " + DiskFormat.percent(item["observerCoveragePct"])
    return [range, direct + " · " + child, host + " · " + app].joined(separator: "\n")
  }
  private func draw(_ context: inout GraphicsContext, at x: CGFloat, height: CGFloat, width: CGFloat,
                    amount: Double?, peak: Double, color: Color, index: Int) {
    guard let barHeight = ChartGeometry.height(amount,peak:peak,extent:height) else {
      let r = min(2, width / 2)
      context.fill(Path(ellipseIn: CGRect(x: x - r, y: height - 4, width: 2 * r, height: 4)),
                   with: .color(DiskFormat.faint))
      return
    }
    let frame = CGRect(x: x - width / 2, y: height - barHeight, width: width, height: barHeight + 1)
    let opacity = active == nil || active == index ? 0.96 : 0.42
    context.fill(Path(roundedRect: frame, cornerRadius: min(4, width / 3)), with: .color(color.opacity(opacity)))
  }
  var body: some View {
    let data = rows.map { DiskFormat.value($0["hostWriteBytes"]) }
    let app = rows.map { DiskFormat.value($0[processKey]) }
    let peak = (data + app).compactMap { $0 }.max()
    VStack(alignment: .leading, spacing: 5) {
      if let peak, !data.isEmpty {
        GeometryReader { proxy in
          let step = proxy.size.width / CGFloat(data.count)
          let height = max(0, proxy.size.height - 19)
          let hit: (CGFloat) -> Int? = { ChartGeometry.slot($0,width:proxy.size.width,count:data.count) }
          Canvas { context, size in
            for fraction in [0.0, 0.5, 1.0] {
              let y = height * fraction
              var line = Path()
              line.move(to: CGPoint(x: 0, y: y))
              line.addLine(to: CGPoint(x: size.width, y: y))
              context.stroke(line, with: .color(.white.opacity(0.13)), lineWidth: 1)
            }
            let stride = max(1, Int(ceil((hourly || data.count > 8 ? 60 : 32) / max(step, 1))))
            for i in data.indices {
              let center = step * (CGFloat(i) + 0.5)
              let width = min(30, step * 0.34)
              let offset = (width + min(3, step * 0.08)) / 2
              draw(&context, at: center - offset, height: height, width: width, amount: data[i],
                   peak: peak, color: accent, index: i)
              draw(&context, at: center + offset, height: height, width: width, amount: app[i],
                   peak: peak, color: DiskFormat.capacity, index: i)
              if i % stride == 0 {
                let pad = stride == 1 ? step / 2 : 25
                context.draw(Text(label(i)).font(.caption).foregroundColor(DiskFormat.faint),
                             at: CGPoint(x: min(size.width - pad, max(pad, center)), y: height + 12))
              }
            }
          }
          .contentShape(Rectangle())
          .onContinuousHover { phase in
            guard !quiet, !reduced else { return }
            if case let .active(point) = phase { hover = hit(point.x) } else { hover = nil }
          }
          .onTapGesture { point in
            guard let index = hit(point.x) else { return }
            choose(index)
            keyboard = true
          }
        }
        .frame(height: 87)
        .focusable().focused($keyboard)
        .onKeyPress(.leftArrow) { hover = nil; focus = max(0, (focus ?? picked ?? data.count) - 1); return .handled }
        .onKeyPress(.rightArrow) { hover = nil; focus = min(data.count - 1, (focus ?? picked ?? -1) + 1); return .handled }
        .onKeyPress(.return) { choose(active); return .handled }
        .onKeyPress(.escape) { choose(nil); return .handled }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Host writes and " + appSeries + (hourly ? " by hour" : " by day"))
        .accessibilityValue(evidence)
        .accessibilityAction(named: actionName) { choose(active ?? 0) }
        .accessibilityAdjustableAction { direction in
          hover = nil
          let next = direction == .increment ? (focus ?? picked ?? -1) + 1 : (focus ?? picked ?? data.count) - 1
          focus = min(data.count - 1, max(0, next))
        }
        .help(keyHelp)
      } else {
        Text("No write measurements in this period.").frame(maxWidth: .infinity, minHeight: 87)
      }
      Text(range).font(.caption).foregroundStyle(DiskFormat.faint).lineLimit(2).monospacedDigit()
    }
  }
}

private struct DiskOverview {
  var data: StorageRow = [:]
  var totals: StorageRow { data["summary"] as? StorageRow ?? [:] }
  var series: [StorageRow] { data["series"] as? [StorageRow] ?? [] }
  var writers: [StorageRow] {
    if let tools = data["writers"] as? [StorageRow] { return tools }
    return data["rows"] as? [StorageRow] ?? []
  }
  var finding: StorageRow? {
    if let alert = data["writerFinding"] as? StorageRow { return alert }
    return (data["findings"] as? [StorageRow])?.first
  }
  var writerNote: String? {
    let legacy = (totals["legacySamples"] as? Int ?? 0) > 0
    if writers.isEmpty {
      if legacy { return "Earlier readings include totals only. Writer names appear as new samples arrive." }
      if let amount = DiskFormat.value(totals["aiWriteBytes"]), amount > 0 {
        return "AI activity was measured without individual writer names."
      }
      return "No attributed processes in this period."
    }
    if legacy { return "Earlier readings contribute to totals only." }
    if data["writersLimited"] as? Bool == true || data["limited"] as? Bool == true {
      return "Only the largest writer groups are listed."
    }
    return nil
  }
  var volumes: [StorageRow] { (data["devices"] as? StorageRow)?["volumes"] as? [StorageRow] ?? [] }
  var devices: [StorageRow] { (data["devices"] as? StorageRow)?["devices"] as? [StorageRow] ?? [] }
  var folders: [StorageRow] { (data["folders"] as? StorageRow)?["folders"] as? [StorageRow] ?? [] }
  var budget: StorageRow { data["budget"] as? StorageRow ?? [:] }
  var footprint: StorageRow { data["footprint"] as? StorageRow ?? [:] }
  var healthSchedule: StorageRow { (data["devices"] as? StorageRow)?["schedule"] as? StorageRow ?? [:] }
  var footprintSchedule: StorageRow { footprint["schedule"] as? StorageRow ?? [:] }
  var transfer: Bool { data["ioKind"] as? String == "transfer" }
  var storage: Bool { data["ioKind"] as? String == "storage" }
  var comparable: Bool { storage && data["comparable"] as? Bool == true }
  var warning: Bool { budget["warning"] as? Bool == true }
  var alertTitle: String {
    guard warning else { return "Weekly alert" }
    let host = DiskFormat.value(budget["hostPct"])
    let ai = DiskFormat.value(budget["aiPct"])
    if storage, let ai, ai > (host ?? -1) { return "AI alert · " + DiskFormat.percent(ai) }
    return "Host alert · " + DiskFormat.percent(host)
  }
  var comparison: String {
    if transfer { return "Transfers can include network traffic. Disk share is unavailable." }
    let mode = totals["comparison"] as? String
    if mode == "inclusive-children" { return "Older Linux counters can count child writes twice. Write ratios are unavailable." }
    if mode == "different-scopes" { return "The process and host counters cover different activity." }
    if mode == "no-host-writes" { return "No host writes in the matched intervals." }
    guard comparable, let ratio = DiskFormat.value(totals["aiSharePct"]) else {
      return "No comparable host and process samples."
    }
    let evidence = mode == "legacy-window" ? "in older windows" : "matched"
    let timing = DiskFormat.duration(totals["matchedSeconds"]) + " " + evidence
    return ["Process / host ratio", DiskFormat.percent(ratio), timing].joined(separator: " · ")
  }
  var system: StorageRow { volumes.first { $0["role"] as? String == "system" } ?? [:] }
  var nativeState: String? {
    let state = ((data["devices"] as? StorageRow)?["native"] as? StorageRow)?["state"] as? String
    switch state {
    case "denied": return "Device access denied"
    case "unavailable": return "Device counters unavailable"
    case "timeout": return "Device check timed out"
    case "not-checked": return "No device check yet"
    case "partial": return "Some devices could not be checked"
    case "stale": return "Last device check is stale"
    default: return nil
    }
  }
  static func health(_ row: StorageRow) -> String {
    let status = row["health"] as? String ?? "unknown"
    let state = row["state"] as? String ?? "unavailable"
    if state == "denied" { return "Access denied" }
    if state == "unavailable" { return "Unavailable" }
    if state == "stale" {
      switch row["observedHealth"] as? String {
      case "warning": return "Stale · Warning at last check"
      case "failed": return "Stale · Last check failed"
      default: return "Stale · Current health unknown"
      }
    }
    return status == "no-warning" ? "No warning" : status.capitalized
  }
}

struct StorageView: View {
  typealias Query = ([String]) throws -> [String: Any]
  private let query: Query
  private let managedModel: FleetToolModel?
  private let onReviewAction: ((FleetToolAction) -> Void)?
  private let revision: Int?
  private let onInspect: (([String]) -> Void)?
  private let onReviewScan: ((String) -> Void)?
  private let displayDates: StorageDates
  private var readOnly: Bool { onInspect != nil }
  @State private var overview = DiskOverview()
  @State private var writerReport: DiskOverview?
  @State private var intervals: [(Int, DiskOverview)] = []
  @State private var writerSelection: Int?
  @State private var writerRoute: StorageWriterRoute?
  @State private var period = "7d"
  @State private var since = Calendar.current.date(byAdding: .day, value: -6, to: Date()) ?? Date()
  @State private var through = Date()
  @State private var selection = ""
  @State private var busy = ""
  @State private var problem = ""
  @State private var healthOpen = false
  @State private var clearImports = false
  @State private var auditOpen = false
  @State private var footprintOpen = false
  @State private var folderDetails = false
  @State private var requestedSchedule: String?
  @State private var moreWriters = false
  @State private var showNotes = false
  @State private var alertOpen = false
  @State private var budgetInput = ""
  @State private var budgetError = ""
  @State private var forgetID = ""
  @State private var loaded = [String]()

  init(query: @escaping Query = { try EngineRouter.query($0) }) {
    self.query = query
    self.managedModel = nil
    self.onReviewAction = nil
    self.revision = nil
    self.onInspect = nil
    self.onReviewScan = nil
    self.displayDates = StorageDates()
  }

  // Fleet supplies one immutable, already-authorized report. No local profile
  // is read and only explicit drill-downs are routed back to its owner.
  init(snapshot: [String: Any], managedModel: FleetToolModel? = nil, onReviewAction: ((FleetToolAction) -> Void)? = nil,
       onReviewScan: ((String) -> Void)? = nil, onInspect: @escaping ([String]) -> Void) {
    self.query = { _ in throw EngineFailure("This report is read-only.") }
    self.managedModel = managedModel
    self.onReviewAction = onReviewAction
    self.revision = managedModel?.generation
    self.onInspect = onInspect
    self.onReviewScan = onReviewScan
    self.displayDates = StorageDates(snapshot)
    let initial = DiskOverview(data: snapshot)
    _overview = State(initialValue: initial)
    _selection = State(initialValue: initial.folders.first?["id"] as? String ?? "")
    if let range = managedModel?.selection {
      _period = State(initialValue: range.until == nil ? range.since : "custom")
      if let first = Int(range.since), let last = range.until.flatMap(Int.init), first > 0, last > first {
        _since = State(initialValue: dateAt(first))
        _through = State(initialValue: dateAt(last - 1))
      }
    }
  }

  // The local collector is never an alternative to a failed Fleet read.
  private var currentMachine: FleetToolModel? {
    guard let model = managedModel, model.generation == revision, model.selection.tool == "storage",
          let meta = overview.data["fleet"] as? StorageRow, meta["host"] as? String == model.host,
          meta["machineID"] as? String == model.machineID, meta["permission"] as? String == "storage",
          (meta["expiresAt"] as? Int ?? 0) > epoch() else { return nil }
    return model
  }
  private func selectPeriod(_ value: String) {
    guard readOnly else { refresh(); return }
    guard let model = currentMachine, model.saved == nil, let choice = model.chosen else { return }
    if value != "custom" { model.range(value); return }
    var next = model.selection
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = displayDates.zone
    guard let after = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: through)) else { return }
    next.since = String(stamp(calendar.startOfDay(for: since)))
    next.until = String(min(epoch(), stamp(after)))
    if !next.hourlyAllowed { next.filters.removeValue(forKey: "--bucket") }
    guard next.arguments(for: choice) != nil else {
      problem = "Choose a past date range of up to 90 days for a managed machine."
      return
    }
    problem = ""
    model.select(next)
  }
  private func managedIntent(_ operation: String) -> FleetToolAction? {
    guard let verb = FleetChange.Operation(rawValue: operation), verb.scope == .storageControl,
          onReviewAction != nil, let model = currentMachine, model.canManage(operation),
          let meta = model.evidence, !FleetObservationAge(meta).stale(at: epoch()),
          FleetToolAction.offers(verb, in: ["actions":model.actions]) else { return nil }
    return FleetToolAction(shortcut: operation, host: model.host, target: model.machineID)
  }
  @ViewBuilder private func reviewButton(_ title: String, _ operation: String) -> some View {
    if managedIntent(operation) != nil {
      Button(title) {
        guard let action = managedIntent(operation) else { return }
        alertOpen = false
        healthOpen = false
        footprintOpen = false
        onReviewAction?(action)
      }.help("Review the change for this machine in Fleet Management.")
    }
  }

  private func openWriters(_ route: StorageWriterRoute) {
    if let onInspect { onInspect(route.remoteArguments) }
    else { writerRoute = route }
  }

  private var args: [String] {
    var fields = ["storage", "--labels", "--json", "--since"]
    if period != "custom" { return fields + [period] }
    fields.append(DiskFormat.iso(since))
    if !Calendar.current.isDateInToday(through), let after = Calendar.current.date(byAdding: .day, value: 1, to: through) {
      fields += ["--until", DiskFormat.iso(after)]
    }
    return fields
  }
  private var folder: StorageRow {
    overview.folders.first { $0["id"] as? String == selection } ?? [:]
  }
  private func driveDisplay(_ item: StorageRow) -> StorageDriveDisplay {
    let capture = overview.data["fleet"] as? StorageRow
    let historical = readOnly && (capture.map { FleetObservationAge($0).stale(at: epoch()) } ?? true)
    return StorageDriveDisplay(item: item, displayDates: displayDates, historicalReport: historical)
  }
  private var schedule: String {
    guard let hours = folder["everyHours"] as? Int, [6, 24].contains(hours) else { return "off" }
    return String(hours)
  }
  private func filterWriters(_ index: Int?) {
    guard let index else {
      writerReport = nil
      writerSelection = nil
      moreWriters = false
      return
    }
    if let onInspect {
      guard overview.series.indices.contains(index),
            let range = StorageWriterRoute(overview.series[index]) else { return }
      onInspect(["storage", "--since", String(range.from), "--until", String(range.until), "--json"])
    } else if let cached = intervals.first(where: { $0.0 == index }) {
      writerReport = cached.1
      writerSelection = index
      moreWriters = false
      problem = ""
    } else {
      refresh(operation: "Reading writers for this interval…", writer: index)
    }
  }
  private func refresh(_ action: [String] = [], operation: String = "Reading storage history…", writer: Int? = nil) {
    guard !readOnly, busy.isEmpty else { return }
    let request: [String]
    if let writer {
      guard overview.series.indices.contains(writer),
            let interval = StorageWriterRoute(overview.series[writer]) else { return }
      request = interval.arguments
    } else { request = args }
    guard period != "custom" || DiskFormat.iso(since) <= DiskFormat.iso(through) else {
      problem = "Choose an end date on or after the start date."
      return
    }
    if period == "custom", let limit = Calendar.current.date(byAdding: .day, value: 366, to: Calendar.current.startOfDay(for: since)),
       Calendar.current.startOfDay(for: through) >= limit {
      problem = "Choose a range of 366 days or less."
      return
    }
    let previous = selection
    let context = EngineContext.active
    let read = query
    if writer == nil {
      filterWriters(nil)
      intervals.removeAll()
      if loaded != request { overview = DiskOverview() }
    }
    busy = operation
    problem = ""
    DispatchQueue.global(qos: .userInitiated).async {
      let result = Result { () throws -> (DiskOverview, String, String) in
        let profile = try context ?? EngineContext.fixture()
        return try EngineContext.$active.withValue(profile) {
          var chosen = previous
          var failure = ""
          if !action.isEmpty {
            do {
              let update = try read(["storage"] + action + ["--json"])
              if action.starts(with: ["folders", "add"]) {
                guard update["added"] as? Bool == true, let id = update["id"] as? String, !id.isEmpty else {
                  throw EngineFailure("Could not confirm the new folder.")
                }
                chosen = id
                _ = try read(["storage", "folders", "scan", "--id", id, "--labels", "--json"])
              }
            } catch { failure = (error as? EngineFailure)?.message ?? "Could not complete this request." }
          }
          let report = DiskOverview(data: try read(request))
          return (report, chosen, failure)
        }
      }
      DispatchQueue.main.async {
        busy = ""
        switch result {
        case .success(let (report, chosen, warning)):
          if let writer {
            guard overview.series.indices.contains(writer), let range = StorageWriterRoute(overview.series[writer]),
                  StorageWriterDocument(report.data, route: range) != nil else {
              problem = "No writer report for that interval."
              return
            }
            if intervals.count == 4 { intervals.removeFirst() }
            intervals.append((writer, report))
            writerReport = report
            writerSelection = writer
            moreWriters = false
            return
          }
          overview = report
          loaded = request
          selection = report.folders.contains { $0["id"] as? String == chosen }
            ? chosen : (report.folders.first?["id"] as? String ?? "")
          problem = warning
        case .failure(let error):
          problem = (error as? EngineFailure)?.message ?? "Could not read the storage report."
        }
      }
    }
  }

  private func statistic(_ label: String, _ value: String, color: Color = .primary) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(label).font(.callout).foregroundStyle(DiskFormat.faint)
      Text(value).font(.system(size: 27, weight: .semibold, design: .rounded)).monospacedDigit()
        .foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.7)
    }
  }
  private func reading(_ name: String, _ value: String, color: Color = .primary) -> some View {
    HStack(alignment: .firstTextBaseline) {
      Text(name).foregroundStyle(DiskFormat.faint)
      Spacer(minLength: 8)
      Text(value).foregroundStyle(color).monospacedDigit().multilineTextAlignment(.trailing)
    }.font(.callout).fixedSize(horizontal: false, vertical: true)
      .accessibilityElement(children: .combine)
  }
  private func note(_ text: String, warning: Bool = false) -> some View {
    Text(text).font(.caption).foregroundStyle(warning ? DiskFormat.caution : DiskFormat.faint)
      .fixedSize(horizontal: false, vertical: true)
  }
  private func gauge(_ value: Double?, _ color: Color) -> some View {
    GeometryReader { proxy in
      ZStack(alignment: .leading) {
        Capsule().fill(Color.white.opacity(0.11))
        if let value { Capsule().fill(color).frame(width: proxy.size.width * CGFloat(min(1, max(0, value)))) }
      }
    }.frame(height: 6).accessibilityHidden(true)
  }
  private func tools(compact: Bool) -> some View {
    let choice = Picker("Period", selection: $period) {
      if period == "1h" || period == "6h" { Text(period).tag(period) }
      Text("24 h").tag("24h")
      Text("7 days").tag("7d")
      Text("30 days").tag("30d")
      Text("90 days").tag("90d")
      Text("Custom").tag("custom")
    }.labelsHidden().disabled(managedModel?.saved != nil)
    return HStack(spacing: 10) {
      if compact {
        choice.pickerStyle(.menu).frame(width: 108)
      } else {
        choice.pickerStyle(.segmented).fixedSize()
      }
      Spacer(minLength: 0)
      Button {
        budgetInput = DiskFormat.value(overview.budget["weeklyBytes"]).map { DiskFormat.number($0 / 1e12, 3) } ?? ""
        budgetError = ""
        alertOpen = true
      } label: {
        Label(overview.alertTitle,
              systemImage: overview.warning ? "bell.badge.fill" : "bell")
          .foregroundStyle(overview.warning ? DiskFormat.caution : .primary)
      }.popover(isPresented: $alertOpen) { budgetEditor }
      Button {
        if readOnly { currentMachine?.refreshReport() }
        else { refresh() }
      } label: { Label("Refresh", systemImage: "arrow.clockwise") }
        .help("Read saved history. This does not rescan folders or check devices.")
    }.onChange(of: period) { _, value in if value != "custom" { selectPeriod(value) } }
  }
  private var budgetEditor: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Weekly write alert").font(.headline)
      Text("The alert appears at 80% of the limit over the last seven days, independent of the selected period.")
        .foregroundStyle(DiskFormat.faint).fixedSize(horizontal: false, vertical: true)
      reading("Measured host writes", DiskFormat.bytes(overview.budget["hostBytes"]))
      reading("Host coverage", DiskFormat.duration(overview.budget["measuredSeconds"]))
      if overview.storage {
        reading("Measured AI writes", DiskFormat.bytes(overview.budget["aiBytes"]))
        reading("App coverage", DiskFormat.duration(overview.budget["observerSeconds"]))
      }
      if overview.budget["partial"] as? Bool == true {
        Text("Partial coverage. Missing time is excluded.").font(.caption).foregroundStyle(DiskFormat.caution)
      }
      if readOnly {
        reading("Weekly limit", overview.budget["weeklyBytes"] is NSNull ? "Off" : DiskFormat.bytes(overview.budget["weeklyBytes"]))
        if managedIntent("write-budget") != nil {
          reviewButton("Review weekly alert…", "write-budget")
        } else {
          note("Changing the limit requires a fresh report, an operator role and storage-control access.")
        }
      } else {
        budgetControls
      }
    }.frame(width: 310).padding(18)
  }
  @ViewBuilder private var budgetControls: some View {
      HStack {
        TextField("Limit", text: $budgetInput).textFieldStyle(.roundedBorder)
        Text("TB per week")
      }
      if !budgetError.isEmpty { Text(budgetError).foregroundStyle(DiskFormat.caution) }
      HStack {
        Button("Turn off") { applyBudget("off") }.disabled(DiskFormat.value(overview.budget["weeklyBytes"]) == nil)
        Spacer()
        Button("Cancel") { alertOpen = false }.keyboardShortcut(.cancelAction)
        Button("Save") {
          guard let amount = try? Double(budgetInput, format: .number, lenient: false),
                (0.001...100000).contains(amount), abs((amount * 1000).rounded() - amount * 1000) < 0.0000001 else {
            budgetError = "Use 0.001 to 100,000 TB with up to three decimal places."
            return
          }
          applyBudget(String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), amount))
        }.keyboardShortcut(.defaultAction)
      }
  }
  private func applyBudget(_ value: String) {
    alertOpen = false
    refresh(["budget", "--weekly-tb", value, "--apply"], operation: "Saving weekly alert…")
  }
  private func calendar(compact: Bool) -> some View {
    let layout = compact ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
    return layout {
      HStack {
        DatePicker("From", selection: $since, in: ...Date(), displayedComponents: .date)
        DatePicker("Through", selection: $through, in: ...Date(), displayedComponents: .date)
      }
      Button("Apply dates") { selectPeriod("custom") }
    }.environment(\.timeZone, displayDates.zone).disabled(managedModel?.saved != nil)
  }
  private var writes: some View {
    let app = overview.transfer ? "AI transfers" : overview.storage ? "AI writes" : "AI activity"
    return DiskBox {
      HStack(alignment: .top) {
        statistic("Measured host writes", DiskFormat.bytes(overview.totals["hostWriteBytes"]), color: accent)
        Spacer()
        VStack(alignment: .trailing, spacing: 3) {
          Text(DiskFormat.percent(overview.totals["coveragePct"]) + " coverage")
          Text(DiskFormat.duration(overview.totals["measuredSeconds"])).foregroundStyle(DiskFormat.faint)
        }.font(.callout).monospacedDigit()
      }
      HStack(spacing: 10) {
        Text("■ Host").foregroundStyle(accent)
        Text("■ " + app).foregroundStyle(DiskFormat.capacity)
        Spacer(minLength: 0)
        Text("App coverage " + DiskFormat.percent(overview.totals["observerCoveragePct"])).foregroundStyle(DiskFormat.faint)
      }.font(.caption)
      DiskBars(rows: overview.series, hourly: overview.data["bucket"] as? String == "hour",
               appSeries: app, picked: writerSelection, onChoose: filterWriters, displayDates: displayDates).id(loaded)
      if let last = DiskFormat.value(overview.totals["lastSample"]) {
        note("Last recorded sample · " + displayDates.stamp(last))
      }
    }
  }
  private func balanceFigure(_ name: String, _ amount: String, accent: Bool = false) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(name).font(.caption).foregroundStyle(DiskFormat.faint)
      Text(amount).font(.callout.weight(.semibold)).monospacedDigit()
        .foregroundStyle(accent ? DiskFormat.capacity : .primary)
    }.lineLimit(1).minimumScaleFactor(0.78).frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .combine)
  }
  @ViewBuilder private func spaceBalance(_ balance: StorageBalanceDisplay, reviewBuilds: (() -> Void)? = nil) -> some View {
    let item = balance.item
    HStack {
      Text("Where space changed").font(.headline)
      if balance.reported, let reviewBuilds {
        Spacer()
        Button("Build folders", action: reviewBuilds)
          .buttonStyle(.link).help("Investigate the difference using saved build folder measurements.")
      }
    }
    if balance.reported {
      let dates = displayDates.period(item["from"], item["until"])
      let count = (item["samples"] as? Int).map { $0.formatted() + " scans · " } ?? ""
      let rows = balance.rows
      if reviewBuilds != nil {
        HStack(spacing: 6) {
          balanceFigure("Home used", rows[0].1)
          balanceFigure("AI folders", rows[1].1)
          balanceFigure("Difference", rows[2].1, accent: true)
            .help("Change in home volume usage minus the change in known AI folder allocation.")
          if let peak = balance.peak {
            balanceFigure("Peak gap", DiskFormat.signedBytes(peak["gapBytes"]), accent: true)
              .help("Largest unexplained increase · " + displayDates.period(peak["from"], peak["until"]))
          }
        }
      } else {
        ForEach(rows.indices, id: \.self) { i in
          reading(rows[i].0, rows[i].1, color: i == rows.indices.last ? DiskFormat.capacity : .primary)
        }
      }
      note((balance.stale ? "Stale · " : "") + count + dates, warning: balance.stale)
      if reviewBuilds == nil {
        if let peak = balance.peak {
          reading("Largest unexplained increase", DiskFormat.signedBytes(peak["gapBytes"]), color: DiskFormat.capacity)
          note(displayDates.period(peak["from"], peak["until"]))
          reading("Home used during rise", DiskFormat.signedBytes(peak["homeUsedChangeBytes"]))
          reading("AI folders during rise", DiskFormat.signedBytes(peak["toolChangeBytes"]))
        }
        note("The difference is the change in home volume usage minus the change in known AI folders. The largest unexplained increase is the biggest positive difference while home usage grew. Shared blocks and other apps can affect it.")
      }
      if !balance.verified || (balance.peak != nil && balance.peak?["scopeVerified"] as? Bool != true) {
        note("Older scans could not confirm the same home volume.", warning: true)
      }
    } else {
      note("Compare home usage and AI folders with two complete scans in this period.")
    }
  }
  private func capacity(reviewBuilds: @escaping () -> Void) -> some View {
    let footprint = overview.footprint
    let partial = footprint["state"] as? String == "partial" ||
      (footprint["partial"] as? Bool == true && DiskFormat.value(footprint["allocatedBytes"]) != nil)
    let share = partial ? nil : DiskFormat.value(footprint["sharePct"])
    let fallback = footprint["state"] as? String == "not-scanned" ? "Known AI folders" : "Share unknown"
    let stale = footprint["stale"] as? Bool == true ? "Stale · " : ""
    let volume = overview.system
    return DiskBox {
      HStack(alignment: .top) {
        statistic("AI tool folders", DiskFormat.bytes(footprint["allocatedBytes"]))
        Spacer(minLength: 2)
        VStack(alignment: .trailing, spacing: 3) {
          Button("Details") { footprintOpen = true }
            .buttonStyle(.link).popover(isPresented: $footprintOpen) { footprintDetails }
          Text(partial ? "Partial scan" : share.map { DiskFormat.percent($0) + " of used space" } ?? fallback)
            .foregroundStyle(partial ? DiskFormat.caution : DiskFormat.faint).font(.caption)
            .help("Space allocated to known AI tool folders on the home volume at the last scan.")
        }
      }
      if let share { gauge(share / 100, DiskFormat.capacity) }
      if let item = footprint["balance"] as? StorageRow {
        VStack(alignment: .leading, spacing: 5) {
          spaceBalance(StorageBalanceDisplay(item: item), reviewBuilds: reviewBuilds)
        }
        Divider()
      } else if let growth = DiskFormat.value(footprint["growthBytes"]) {
        reading("AI folders since last full scan", DiskFormat.change(growth))
        if !partial, let homeChange = DiskFormat.value(footprint["homeUsedChangeBytes"]) {
          reading("Home volume over same scans", DiskFormat.change(homeChange))
            .help("Total space in use on the home volume includes other activity. The chart can cover a different period.")
        }
        if !partial, let row = footprint["largestIncrease"] as? StorageRow,
           let name = row["label"] as? String, let size = DiskFormat.value(row["growthBytes"]), size > 0 {
          reading("Largest increase · " + name, DiskFormat.change(size))
            .help("Change in space allocated since the previous complete scan. Other folders may have shrunk.")
        }
      } else if let top = (footprint["rows"] as? [StorageRow])?.first,
                let name = top["label"] as? String, let size = DiskFormat.value(top["allocatedBytes"]) {
        reading("Largest measured · " + name, DiskFormat.bytes(size))
      } else if footprint["state"] as? String == "not-scanned" {
        Text(readOnly ? "No AI folder scan in this snapshot." : "Measure known AI folders on your home volume. Shared projects are tracked separately.")
          .font(.caption).foregroundStyle(DiskFormat.faint)
      }
      reading("System available", DiskFormat.bytes(volume["availableBytes"]) + " of " + DiskFormat.bytes(volume["totalBytes"]))
      reading("System change in period", DiskFormat.change(overview.totals["spaceChangeBytes"]))
        .help("Change in used space inferred from available space at the first and last readings in this period.")
      HStack {
        if !readOnly {
          Button("Measure AI data") { refresh(["footprint", "scan"], operation: "Measuring local AI data…") }
            .help("Read sizes of supported AI data folders on this computer. No files are changed.")
        } else {
          reviewButton("Measure AI data…", "footprint-scan")
        }
        Spacer()
        Text(DiskFormat.value(footprint["at"]) != nil ? stale + displayDates.stamp(footprint["at"]) :
               footprint["state"] as? String == "unavailable" ? "Unavailable" : "No scan yet")
          .font(.caption).foregroundStyle(DiskFormat.faint)
      }
      if let hours = DiskFormat.value(overview.footprintSchedule["everyHours"]) {
        Text("Scans every \(Int(hours)) h").font(.caption).foregroundStyle(DiskFormat.faint)
      }
    }
  }
  @ViewBuilder private func recentScans(_ report: StorageRow) -> some View {
    let history = report["history"] as? [StorageRow] ?? []
    if history.count > 1 {
      Text("Recent space on disk").font(.headline)
      ForEach(history.indices.suffix(7).reversed(), id: \.self) { index in
        let item = history[index]
        let state = item["partial"] as? Bool == true ? "Incomplete" : DiskFormat.bytes(item["allocatedBytes"])
        reading(displayDates.stamp(item["at"]), state)
      }
    }
  }
  private func savedSchedule(_ rule: StorageRow) -> some View {
    let rows = displayDates.scheduleRows(rule)
    return ForEach(rows.indices, id: \.self) { index in reading(rows[index].0, rows[index].1) }
  }
  @ViewBuilder private func peakActivity(_ activity: StorageActivityDisplay) -> some View {
    Divider()
    HStack {
      Text("Activity during the peak gap").font(.headline)
      Spacer()
      if let route = activity.route,
         !readOnly || FleetToolSelection.drill(route.remoteArguments, snapshot: overview.data) != nil {
        Button("Explore writers") {
          footprintOpen = false
          openWriters(route)
        }.buttonStyle(.link)
          .help("Inspect process chains over this exact interval on the selected computer.")
      }
    }
    if let interval = activity.route {
      note(displayDates.period(interval.from, interval.until))
    }
    note(activity.source)
    let rows = activity.rows
    ForEach(rows.indices, id: \.self) { i in reading(rows[i].0, rows[i].1) }
    if let limits = activity.limitations { note(limits, warning: true) }
    note("These counters can span multiple drives. They cannot establish how much space the files retained or which process caused the increase.")
  }
  @ViewBuilder private func retainedWriters(_ details: [StorageRetainedDisplay]) -> some View {
    if let route = details.compactMap(\.route).first,
       !readOnly || FleetToolSelection.drill(route.remoteArguments, snapshot: overview.data) != nil {
      Button("Writers between scans") {
        footprintOpen = false
        openWriters(route)
      }.buttonStyle(.link)
        .help("Compare whole-machine activity over the same dates. Folder growth cannot identify its writer.")
    }
  }
  private func retainedStorage(_ detail: StorageRetainedDisplay) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      let partial = detail.item["partial"] as? Bool == true
      let source = partial ? "Partial metadata scan" : "File metadata"
      note(source + " · " + displayDates.stamp(detail.item["at"]), warning: partial)
      if let baseline = detail.item["baselineAt"] as? Int {
        note("Change since " + displayDates.stamp(baseline))
      }
      ForEach(detail.rows.indices, id: \.self) { index in
        let row = detail.rows[index]
        let amount = DiskFormat.bytes(row["allocatedBytes"])
        let change = row["growthBytes"] == nil ? "" : " · " + DiskFormat.signedBytes(row["growthBytes"])
        reading(row["name"] as? String ?? "Other", amount + change)
        let logical = DiskFormat.bytes(row["logicalBytes"]) + " logical"
        let delta = row["logicalGrowthBytes"] == nil ? "" : " · " + DiskFormat.signedBytes(row["logicalGrowthBytes"])
        note(DiskFormat.counter(row, "files") + " files · " + logical + delta)
      }
    }.padding(.leading, 10)
  }
  private var footprintDetails: some View {
    let snapshot = overview.footprint
    let rows = snapshot["rows"] as? [StorageRow] ?? []
    return ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        Text("AI tool folders on the home volume").font(.headline)
        if readOnly {
          savedSchedule(overview.footprintSchedule)
          reviewButton("Review scan schedule…", "footprint-schedule")
        } else {
          DiskScheduleEditor(schedule: overview.footprintSchedule, health: false) { value in
            footprintOpen = false
            refresh(["footprint", "schedule", "--every-hours", value, "--apply"], operation: "Updating AI folder scans…")
          }
        }
        Divider()
        if let item = snapshot["balance"] as? StorageRow {
          let balance = StorageBalanceDisplay(item: item)
          spaceBalance(balance)
          if let activity = balance.peakActivity { peakActivity(activity) }
          Divider()
          Text("Latest scan").font(.headline)
        }
        reading("Measured allocation", DiskFormat.bytes(snapshot["allocatedBytes"]))
        reading("Total used at scan", DiskFormat.bytes(snapshot["usedBytes"]))
        reading("Logical size", DiskFormat.bytes(snapshot["logicalBytes"]))
        reading("AI folders since last complete scan", DiskFormat.change(snapshot["growthBytes"]))
        if let used = DiskFormat.value(snapshot["homeUsedChangeBytes"]) {
          reading("Home volume over same scans", DiskFormat.change(used))
        }
        if let row = snapshot["largestIncrease"] as? StorageRow, let name = row["label"] as? String {
          reading("Largest increase · " + name, DiskFormat.change(row["growthBytes"]))
        }
        if let previous = DiskFormat.value(snapshot["baselineAt"]) { reading("Previous scan", displayDates.stamp(previous)) }
        reading("Last scan", displayDates.stamp(snapshot["at"]))
        retainedWriters(rows.compactMap(StorageRetainedDisplay.init))
        recentScans(snapshot)
        Divider()
        ForEach(rows.indices, id: \.self) { i in
          let row = rows[i]
          VStack(alignment: .leading, spacing: 3) {
            reading(row["label"] as? String ?? "AI data", DiskFormat.bytes(row["allocatedBytes"]))
            Text(DiskFormat.category(row))
              .font(.caption).foregroundStyle(DiskFormat.faint)
            if let detail = StorageRetainedDisplay(row) { retainedStorage(detail) }
          }
        }
        Text(snapshot["note"] as? String ?? "Each subtotal is included once. Shared blocks and other workloads can affect the numbers.")
          .foregroundStyle(DiskFormat.faint).fixedSize(horizontal: false, vertical: true)
      }.padding()
    }.frame(width: 420, height: 405)
  }
  private var device: some View {
    DiskBox {
      HStack {
        Text("Drive health").font(.headline)
        Spacer()
        if !readOnly {
          Button("Check now") { refresh(["health", "--refresh"], operation: "Reading device health…") }
            .help("Read device counters once without elevation or a disk test. This may wake a sleeping drive.")
        } else {
          reviewButton("Check now…", "health-refresh")
        }
        Button("Details") { healthOpen.toggle() }.buttonStyle(.link).popover(isPresented: $healthOpen) { healthDetails }
      }
      if overview.devices.isEmpty {
        Text(overview.nativeState ?? "No device reading").font(.callout)
      }
      ForEach(0..<min(2,overview.devices.count), id: \.self) { i in
        let display = driveDisplay(overview.devices[i])
        Text(display.prefix(position:i,count:overview.devices.count) + display.status)
          .font(.callout).foregroundStyle(display.needsAttention ? DiskFormat.caution : DiskFormat.faint)
        if !display.warnings.isEmpty {
          note(display.warnings.joined(separator: " · "), warning: true)
        }
        if let history = display.enduranceHistory, let window = display.enduranceWindow {
          VStack(alignment: .leading, spacing: 2) {
            Text(history).font(.callout.weight(.medium)).monospacedDigit()
            note(displayDates.period(window["from"], window["until"]))
            if DiskFormat.value(window["changePoints"]) == 0 { note(StorageDriveDisplay.endurancePrecision) }
          }
        }
        if let daily = display.dailyAverage, let span = display.trendSpan {
          VStack(alignment: .leading, spacing: 2) {
            Text(daily).font(.callout.weight(.semibold)).monospacedDigit()
            note(span + " · Ended " + displayDates.stamp(display.trend?["until"]))
          }
        }
        if overview.devices.count == 1, let interval = display.interval {
          Text(interval).font(.callout).monospacedDigit()
        }
      }
      if overview.devices.count > 2 {
        if let disk = overview.data["devices"] as? StorageRow, let alerts = StorageDriveDisplay.alerts(disk) {
          Text(alerts).font(.callout).foregroundStyle(DiskFormat.caution)
        }
        Text("See all \(overview.devices.count) readings in Details.").font(.caption)
      }
      if let hours = DiskFormat.value(overview.healthSchedule["everyHours"]) {
        Text("Checks every \(Int(hours)) h").font(.caption).foregroundStyle(DiskFormat.faint)
      }
      if overview.devices.prefix(2).contains(where: { StorageDriveDisplay(item: $0).hasLifetimeEstimate }) {
        note(StorageDriveDisplay.enduranceNote)
      } else {
        note("Wear is a drive-wide estimate. Per-app wear is unavailable.")
      }
    }
    .alert("Forget imported readings?", isPresented: $clearImports) {
      Button("Cancel", role: .cancel) {}
      Button("Forget imports", role: .destructive) {
        refresh(["health", "--clear"], operation: "Removing imported readings…")
      }
    } message: { Text("This removes AgentMeter’s imported readings and their history. Original files and local device checks stay in place.") }
  }
  @ViewBuilder private func deviceCounters(_ display: StorageDriveDisplay, interval: Bool) -> some View {
    let rows = display.counters(interval: interval)
    ForEach(rows.indices, id: \.self) { i in reading(rows[i].0, rows[i].1) }
  }
  @ViewBuilder private func deviceTrend(_ display: StorageDriveDisplay) -> some View {
    if let trend = display.trend, let daily = display.dailyAverage, let span = display.trendSpan {
      Divider()
      Text(daily).font(.headline).monospacedDigit()
      reading(span, DiskFormat.deviceWrites(trend) + " total")
      note(displayDates.period(trend["from"], trend["until"]))
    }
  }
  @ViewBuilder private func healthReading(_ i: Int) -> some View {
    let item = overview.devices[i]
    let display = driveDisplay(item)
    let title = display.prefix(position:i,count:overview.devices.count) + (item["scope"] as? String ?? "Device")
    Divider()
    Text(title + " · " + display.healthLabel).font(.headline)
    if let source = item["source"] as? String { reading("Source", source) }
    reading("Last reading", displayDates.stamp(item["sampledAt"]))
    ForEach(display.warnings, id: \.self) { warning in
      Label(warning, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(DiskFormat.caution)
    }
    reading(display.hasLifetimeEstimate ? "Lifetime endurance used" : "Endurance used", display.endurance)
    if display.hasLifetimeEstimate {
      note(StorageDriveDisplay.enduranceNote)
      if let window = display.enduranceWindow, let history = display.enduranceHistory {
        Text(history).font(.callout.weight(.medium)).monospacedDigit()
        note(DiskFormat.counter(window, "samples") + " checks · " + displayDates.period(window["from"], window["until"]))
        if let points = DiskFormat.value(window["changePoints"]) {
          reading("Recorded change", DiskFormat.number(points) + (points == 1 ? " percentage point" : " percentage points"))
        }
      }
      note(StorageDriveDisplay.endurancePrecision)
    }
    reading("Available spare", DiskFormat.percent(item["availableSparePct"]))
    if let margin = display.spareMargin {
      reading("Spare threshold", DiskFormat.percent(item["spareThresholdPct"]))
      reading("Margin to threshold", margin, color: (DiskFormat.value(item["spareMarginPoints"]) ?? 0) < 0 ? DiskFormat.caution : .primary)
    }
    reading("Media errors", DiskFormat.counter(item, "mediaErrors"))
    if let temperature = DiskFormat.value(item["temperatureC"]) {
      reading("Temperature", DiskFormat.number(temperature) + " °C")
    }
    deviceTrend(display)
    Divider()
    reading("Lifetime host writes", DiskFormat.deviceWrites(item))
    if let bounds = display.lifetimeBounds {
      reading("Rounding range", bounds)
    }
    deviceCounters(display, interval: false)
    if let delta = item["change"] as? StorageRow, display.hasInterval {
      Divider()
      Text("Change between checks").font(.headline)
      if display.historical {
        Text("Historical interval · current health unknown").font(.callout).foregroundStyle(DiskFormat.caution)
        reading("From " + displayDates.stamp(delta["previousAt"]), "to " + displayDates.stamp(item["sampledAt"]))
      } else {
        reading("Since " + displayDates.stamp(delta["previousAt"]), DiskFormat.duration(delta["seconds"]))
      }
      if DiskFormat.deviceWrites(delta) != "—" {
        reading(display.intervalBounds == nil ? "Drive writes" : "Rounded counter change", DiskFormat.deviceWrites(delta))
      }
      if let bounds = display.intervalBounds {
        reading("Possible drive writes", bounds)
        note("NVMe rounds the write counter. Small writes can leave it unchanged.")
      }
      deviceCounters(display, interval: true)
      if let points = DiskFormat.value(delta["percentUsedPoints"]) {
        reading("Endurance change", DiskFormat.number(points) + (points == 1 ? " percentage point" : " percentage points"))
      }
      let rows = display.observationRows
      if !rows.isEmpty {
        Text("Whole machine during this interval").font(.headline)
        ForEach(rows.indices, id: \.self) { index in reading(rows[index].0, rows[index].1) }
        Text(display.observationNote).font(.caption).foregroundStyle(DiskFormat.faint)
          .fixedSize(horizontal: false, vertical: true)
      }
    } else if let note = display.comparisonNote {
      Text(note).font(.caption).foregroundStyle(DiskFormat.faint)
    }
  }
  private var healthDetails: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        Text("Device readings").font(.headline)
        if readOnly {
          savedSchedule(overview.healthSchedule)
          reviewButton("Review drive checks…", "health-schedule")
        } else {
          DiskScheduleEditor(schedule: overview.healthSchedule, health: true) { value in
            healthOpen = false
            refresh(["health", "schedule", "--every-hours", value, "--apply"], operation: "Updating drive checks…")
          }
        }
        Divider()
        if let state = overview.nativeState { Text(state).foregroundStyle(DiskFormat.faint) }
        ForEach(overview.volumes.indices, id: \.self) { i in
          let item = overview.volumes[i]
          reading((item["role"] as? String ?? "Volume").capitalized + " available",
                  DiskFormat.bytes(item["availableBytes"]))
        }
        ForEach(overview.devices.indices, id: \.self) { i in healthReading(i) }
        Text((overview.data["devices"] as? StorageRow)?["note"] as? String ??
          "Device counters are reported separately. Application activity cannot determine SSD wear.")
          .foregroundStyle(DiskFormat.faint).fixedSize(horizontal: false, vertical: true)
        if !readOnly {
          HStack {
            Button("Import smartctl JSON…") { importHealth() }
            if overview.devices.contains(where: { $0["origin"] as? String == "imported" }) {
              Button("Forget imports…") { healthOpen = false; clearImports = true }
            }
          }
        }
      }.padding()
    }.frame(width: 420, height: 405).textSelection(.enabled)
  }
  private func importHealth() {
    healthOpen = false
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.json]
    panel.allowsMultipleSelection = true
    panel.message = "Choose up to 16 local smartctl reports. The new set replaces the previous imported readings."
    panel.prompt = "Replace imported readings"
    guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
    guard panel.urls.count <= 16 else { problem = "Select up to 16 smartctl JSON files."; return }
    let files = panel.urls.flatMap { ["--import", $0.path] }
    refresh(["health"] + files, operation: "Importing device readings…")
  }
  private var attribution: some View {
    let transfer = overview.transfer
    let summary = overview.totals
    return DiskBox {
      HStack {
        Text(transfer ? "AI app transfers" : overview.storage ? "AI app writes" : "AI app activity").font(.headline)
        Spacer()
        Text(DiskFormat.bytes(summary["aiWriteBytes"])).font(.headline).monospacedDigit()
      }
      reading("Direct apps", DiskFormat.bytes(summary["directWriteBytes"]))
      reading("Child processes", DiskFormat.bytes(summary["childWriteBytes"]))
      if let pct = DiskFormat.value(summary["indirectPct"]) {
        let share = DiskFormat.percent(pct)
        Text(transfer ? "\(share) of AI transfers came from child processes." : "\(share) of AI process writes came from child processes.")
          .font(.callout.weight(.semibold)).foregroundStyle(DiskFormat.capacity)
          .fixedSize(horizontal: false, vertical: true)
      }
      if summary["directOnly"] as? Bool == true {
        Text("Child tracking was off for some readings.").font(.caption).foregroundStyle(DiskFormat.caution)
      }
      if let coverage = DiskFormat.processCoverage(summary) {
        note(coverage, warning: true)
      }
      if (summary["lostProcessEndpoints"] as? Int ?? 0) > 0, let lost = DiskFormat.lostEndpoints(summary) {
        note(lost, warning: true)
      }
      Divider()
      reading("AgentMeter", DiskFormat.bytes(summary["monitorWriteBytes"]))
      Text(overview.comparison).foregroundStyle(DiskFormat.faint).font(.caption)
      if !readOnly {
        Button("Check disk writes…") { auditOpen = true }
          .buttonStyle(.link)
          .sheet(isPresented: $auditOpen) { StorageAuditView(query: query) }
      } else {
        reviewButton("Check disk writes…", "disk-audit")
      }
    }
  }
  @ViewBuilder private var writerFinding: some View {
    let source = writerReport ?? overview
    if let finding = source.finding,
       let title = finding["title"] as? String, !title.isEmpty,
       let route = StorageWriterRoute(source.data, finding: finding) {
      Button { openWriters(route) } label: {
        HStack(spacing: 12) {
          Image(systemName: "arrow.triangle.branch").font(.title2).foregroundStyle(accent)
          VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline)
            if let detail = finding["detail"] as? String {
              Text(detail).font(.callout).foregroundStyle(DiskFormat.faint).fixedSize(horizontal: false, vertical: true)
            }
          }
          Spacer()
          if let bytes = DiskFormat.value(finding["writeBytes"]) {
            Text(DiskFormat.bytes(bytes)).font(.headline).monospacedDigit()
          }
          Image(systemName: "chevron.right").foregroundStyle(accent)
        }.padding(12).background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
          .contentShape(Rectangle())
      }.buttonStyle(.plain).help("Inspect the contributing process chains")
    }
  }
  private var writers: some View {
    let source = writerReport ?? overview
    let entries = source.writers
    let maximum = entries.compactMap { DiskFormat.value($0["writeBytes"]) }.max()
    return DiskBox {
      HStack {
        Text(overview.transfer ? "Top transfers" : overview.storage ? "Top writers" : "Top processes").font(.headline)
        Spacer()
        if entries.count > 3 {
          Button(moreWriters ? "Show fewer" : "Show \(entries.count)") { moreWriters.toggle() }.buttonStyle(.link)
        }
        if let route = StorageWriterRoute(source.data) {
          Button("Explore…") { openWriters(route) }.help("Inspect writer chains, tools, runs and project activity")
        }
      }
      if let writerReport {
        HStack {
          Text(displayDates.stamp(writerReport.data["from"]) + " – " +
               displayDates.stamp(DiskFormat.value(writerReport.data["until"]).map { $0 - 1 }))
            .font(.caption).foregroundStyle(DiskFormat.faint)
          Spacer()
          Button("All dates") { filterWriters(nil) }.buttonStyle(.link)
        }
      }
      if let note = source.writerNote {
        Text(note).foregroundStyle(DiskFormat.faint).font(.callout).fixedSize(horizontal: false, vertical: true)
      }
      ForEach(0..<min(entries.count, moreWriters ? entries.count : 3), id: \.self) { i in
        let entry = entries[i]
        let amount = DiskFormat.value(entry["writeBytes"])
        let name = entry["name"] as? String ?? "Unknown"
        let child = entry["role"] as? String == "child"
        let provider = entry["provider"] as? String ?? "Unknown"
        HStack(spacing: 8) {
          let fullName = entry["title"] as? String ?? (child ? name + " · " + provider : name)
          Text(fullName).lineLimit(2).truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
          Text(child ? "Child" : "Direct")
            .foregroundStyle(DiskFormat.faint).font(.caption)
          gauge(amount.flatMap { n in maximum.flatMap { $0 > 0 ? n / $0 : nil } }, DiskFormat.capacity)
            .frame(width: 62)
          Text(DiskFormat.bytes(amount)).monospacedDigit().frame(minWidth: 72, alignment: .trailing)
        }.help(entry["title"] as? String ?? (provider + " · " + name))
      }
      if let n = DiskFormat.value(source.totals["peakWriteBps"]) {
        let rate = DiskFormat.bytes(n) + "/s"
        Text("Peak \(rate) · \(displayDates.stamp(source.totals["peakAt"]))")
          .font(.caption).foregroundStyle(DiskFormat.faint)
      }
    }
  }
  private func addFolder() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.prompt = "Add and scan"
    panel.message = "Measure sizes in this development folder and save local snapshots. Scans are manual by default."
    guard panel.runModal() == .OK, let url = panel.url else { return }
    refresh(["folders", "add", "--path", url.path, "--apply"], operation: "Adding and scanning folder…")
  }
  @ViewBuilder private func scanButton(_ evidence: StorageBuildDisplay?) -> some View {
    let resume = evidence?.resumable == true
    if let onReviewScan, FleetID.valid(selection) {
      Button(resume ? "Continue scan…" : "Scan…") { onReviewScan(selection) }
        .help("Review a scan of this registered folder in Fleet Management.")
    } else if !readOnly {
      Button(resume ? "Continue scan" : "Scan now") {
        let extra = resume ? ["--budget-ms","30000"] : []
        refresh(["folders", "scan", "--id", selection, "--labels"] + extra,
                operation: resume ? "Continuing the folder scan…" : "Measuring folder sizes…")
      }
    }
  }
  @ViewBuilder private func buildSummary(_ evidence: StorageBuildDisplay) -> some View {
    if let status = evidence.status {
      note(status + " · " + evidence.progress, warning: true)
      if evidence.resumable {
        note("Continue for up to 30 seconds at a time. Progress is saved between passes.")
      }
    }
    reading("Space on new files", evidence.created, color: DiskFormat.capacity)
    note(displayDates.period(evidence.item["from"], evidence.item["until"]))
    if let top = evidence.topCategory { reading("Largest category", top) }
  }
  private var folders: some View {
    let evidence = StorageBuildDisplay(folder: folder)
    return DiskBox {
      HStack {
        Text("Build folders").font(.headline)
        Spacer()
        if !selection.isEmpty { scanButton(evidence) }
        if !readOnly { Button("Add folder…") { addFolder() } }
      }
      if selection.isEmpty {
        Text(readOnly ? "No build folders in this snapshot." : "Choose a build folder to track growth. Scans are manual by default.")
          .foregroundStyle(DiskFormat.faint).font(.callout)
      } else {
        HStack {
          Picker("Folder", selection: $selection) {
            ForEach(overview.folders.indices, id: \.self) { i in
              let row = overview.folders[i]
              Text(StorageBuildDisplay.label(row, managed: readOnly)).tag(row["id"] as? String ?? "")
            }
          }.labelsHidden().frame(maxWidth: 180)
            .onChange(of: selection) { _, _ in requestedSchedule = nil }
          Spacer(minLength: 0)
          Button(folderDetails ? "Hide details" : "Details") {
            requestedSchedule = nil
            folderDetails.toggle()
          }.buttonStyle(.link).help("Inspect the retained files by category and compare saved scans.")
        }
        HStack {
          switch folder["state"] as? String {
          case "unavailable": Text("Unavailable")
          case "unscanned": Text("Not scanned")
          case "outsideRange": Text("No scan in this period.")
          case "partial":
            Text(folder["stale"] as? Bool == true ? "Stale · Partial scan" : "Partial scan")
              .foregroundStyle(DiskFormat.caution)
          default:
            if folder["state"] as? String == "stale" { Text("Stale").foregroundStyle(DiskFormat.caution) }
            Text(DiskFormat.bytes(folder["allocatedBytes"]) + " on disk").monospacedDigit()
            Text(DiskFormat.change(folder["allocatedGrowthBytes"])).foregroundStyle(DiskFormat.faint)
          }
        }.font(.caption)
        if let evidence { buildSummary(evidence) }
        if readOnly && onReviewScan == nil && evidence?.resumable == true {
          note("To continue, an operator needs a fresh report and storage-control access.")
        }
        if let observed = DiskFormat.value(evidence?.item["sampledAt"]) {
          note("Scanned " + displayDates.stamp(observed))
        }
        if schedule != "off" { Text("Every " + schedule + " h").font(.caption).foregroundStyle(DiskFormat.faint) }
      }
    }
  }
  private var scheduleEditor: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Picker("Folder scans", selection: Binding(get: { requestedSchedule ?? schedule }, set: { requestedSchedule = $0 })) {
          Text("Manual only").tag("off")
          Text("Every 6 hours").tag("6")
          Text("Every 24 hours").tag("24")
        }.fixedSize()
        Button("Save schedule") {
          guard let pending = requestedSchedule, pending != schedule, !selection.isEmpty else { return }
          requestedSchedule = nil
          refresh(["folders", "schedule", "--id", selection, "--every-hours", pending, "--apply"],
                  operation: "Updating scan schedule…")
        }.disabled(requestedSchedule == nil || requestedSchedule == schedule)
      }
      Text("Scheduled scans need the desktop collector or a watcher running fleet watch --history.")
        .font(.caption).foregroundStyle(DiskFormat.faint).fixedSize(horizontal: false, vertical: true)
    }
  }
  private var workingDirectoryEditor: some View {
    let control = StorageWorkingDirectoryControl(folder: folder)
    return VStack(alignment: .leading, spacing: 5) {
      if let action = control.action {
        HStack {
          Text(control.status)
          Spacer()
          Button(control.title) {
            refresh(action, operation: "Updating working directory matching…")
          }.accessibilityIdentifier("storageWorkFolder")
        }
        Text("Match the working directory of AI tools to this folder during sampling. Files can be written elsewhere.")
          .font(.caption).foregroundStyle(DiskFormat.faint)
      } else {
        Text(control.title).font(.caption).foregroundStyle(DiskFormat.faint)
      }
    }
  }
  @ViewBuilder private func retainedCategories(_ evidence: StorageBuildDisplay) -> some View {
    let rows = evidence.rows
    if !rows.isEmpty {
      Divider()
      reading("Category", "Space on new files")
      ForEach(rows.indices, id: \.self) { i in
        let row = rows[i]
        DisclosureGroup {
          VStack(alignment: .leading, spacing: 6) {
            reading("All files", DiskFormat.counter(row, "files"))
            reading("Current allocation", DiskFormat.bytes(row["allocatedBytes"]))
            reading("Private allocation", DiskFormat.bytes(row["privateBytes"]))
            if let created = DiskFormat.value(row["createdPrivateBytes"]) {
              reading("Private space on new files", DiskFormat.bytes(created))
            }
            reading("New files unchanged since end", DiskFormat.bytes(row["unchangedBytes"]))
            reading("Older files modified in period", DiskFormat.bytes(row["changedBytes"]))
            if let baseline = DiskFormat.value(evidence.item["baselineAt"]) {
              reading("Net change since " + displayDates.stamp(baseline), DiskFormat.signedBytes(row["growthBytes"]))
            }
          }.padding(.vertical, 5)
        } label: {
          HStack {
            Text(row["name"] as? String ?? "Other")
            Spacer()
            Text(DiskFormat.bytes(row["createdBytes"])).foregroundStyle(DiskFormat.capacity).monospacedDigit()
          }.font(.callout.weight(.semibold))
        }
      }
    }
  }
  @ViewBuilder private func retainedFiles(_ evidence: StorageBuildDisplay) -> some View {
    let item = evidence.item
    Text("Files still on disk").font(.headline)
    if let status = evidence.status { note(status, warning: true) }
    note(evidence.basis + " · " + displayDates.period(item["from"], item["until"]))
    reading("Space on files created in this period", evidence.created, color: DiskFormat.capacity)
    if let created = DiskFormat.value(item["createdPrivateBytes"]) {
      reading("Of that, private space", DiskFormat.bytes(created))
    }
    reading("Of those, unchanged since the period ended", DiskFormat.bytes(item["unchangedBytes"]))
    reading("Older files modified in this period", DiskFormat.bytes(item["changedBytes"]))
    note("These figures show the space the files still occupied at scan time. They cannot establish net growth, bytes written or which app created a file.")
    retainedCategories(evidence)
    Divider()
    Text("Scan coverage").font(.headline)
    reading("Started", displayDates.stamp(item["startedAt"]))
    reading("Last checked", displayDates.stamp(item["sampledAt"]))
    reading("Observed allocation", DiskFormat.bytes(item["allocatedBytes"]))
    note(evidence.progress)
    reading("Allocation with a creation date", DiskFormat.percent(item["coveragePct"]))
    reading("Unknown creation date", DiskFormat.bytes(item["unknownCreatedBytes"]))
    if let unknown = DiskFormat.value(item["unknownModifiedBytes"]), unknown > 0 {
      reading("Unknown modification date", DiskFormat.bytes(unknown))
    }
    if let unknown = item["unknownAllocationFiles"] as? Int, unknown > 0 {
      reading("Files with unknown allocation", unknown.formatted())
    }
    reading("Private allocation", DiskFormat.bytes(item["privateBytes"]))
    reading("Allocation with private size recorded", DiskFormat.percent(item["privateCoveragePct"]))
    note("Private allocation counts space unique to a file where APFS reports it. Dates and private sizes can be unavailable.")
    Divider()
  }
  private var breakdown: some View {
    // The older category list has its own fixed labels in FleetProjection.
    // Only the local view can include names of individual entries.
    let groups = folder["categories"] as? [StorageRow] ?? []
    let largest = folder["largest"] as? [StorageRow] ?? []
    return VStack(alignment: .leading, spacing: 9) {
      Text(StorageBuildDisplay.label(folder, managed: readOnly)).font(.headline)
      if let detail = StorageRetainedDisplay(folder) {
        Text("Included in this folder").font(.subheadline.weight(.semibold))
        retainedStorage(detail)
        retainedWriters([detail])
        note("Shared blocks and other workloads can affect these sizes. A Git object can serve several checkouts.")
        Divider()
      }
      if let evidence = StorageBuildDisplay(folder: folder) { retainedFiles(evidence) }
      if !readOnly {
        scheduleEditor
        workingDirectoryEditor
      } else {
        if let supported = folder["workingDirectorySupported"] as? Bool {
          let enabled = folder["workingDirectoryEnabled"] as? Bool == true
          reading("Working directory", supported ? (enabled ? "Linked on host" : "Link on host") : "Unavailable on host")
        }
        if folder["scheduled"] as? Bool == false {
          reading("Folder scans", "Manual only")
        } else if schedule != "off" {
          reading("Folder scans", "Every " + schedule + " h")
        }
        if let onReviewAction, let model = currentMachine, let revision,
           model.folderScheduleReview(selection, generation: revision) != nil {
          Button("Review folder schedule…") {
            guard let item = model.folderScheduleReview(selection, generation: revision) else { return }
            onReviewAction(item)
          }.help("Review the schedule for this registered folder in Fleet Management.")
        }
      }
      if let next = DiskFormat.value(folder["nextScan"]) {
        reading("Next scheduled scan", displayDates.stamp(next))
      }
      Divider()
      reading("Last scan", displayDates.stamp(folder["lastScan"]))
      reading("On disk", DiskFormat.bytes(folder["allocatedBytes"]))
      reading("On-disk change since prior scan", DiskFormat.change(folder["allocatedGrowthBytes"]))
      reading("Logical size", DiskFormat.bytes(folder["logicalBytes"]))
      reading("Logical change", DiskFormat.change(folder["growthBytes"]))
      reading("On-disk change across period", DiskFormat.change(folder["windowAllocatedGrowthBytes"]))
      if folder["partial"] as? Bool == true {
        if let bytes = DiskFormat.value(folder["observedAllocatedBytes"]) {
          reading("Observed on disk", DiskFormat.bytes(bytes))
        }
        if let bytes = DiskFormat.value(folder["observedLogicalBytes"]) {
          reading("Observed logical size", DiskFormat.bytes(bytes))
        }
      }
      if !readOnly {
        ForEach(folder["issues"] as? [String] ?? [], id: \.self) { Text($0).foregroundStyle(DiskFormat.caution) }
      }
      reading("Files", DiskFormat.value(folder["files"]).map { DiskFormat.number($0, 0) } ?? "—")
      recentScans(folder)
      ForEach([groups, largest].indices, id: \.self) { section in
        let rows = section == 0 ? groups : largest
        if !rows.isEmpty { Text(section == 0 ? "Categories" : "Largest entries").font(.headline) }
        ForEach(rows.indices, id: \.self) { i in
          let item = rows[i]
          let title = readOnly && section == 1 ? "Subfolder \(i+1)" : (item["name"] as? String ?? "Other")
          reading(title, DiskFormat.folderEntry(item))
        }
      }
      Text("Folder size is measured between scans, independently of application write activity.")
        .font(.caption).foregroundStyle(DiskFormat.faint)
      if !readOnly { Button("Stop tracking…") { forgetID = selection } }
    }.alert("Stop tracking this folder?", isPresented: Binding(get: { !forgetID.isEmpty }, set: { if !$0 { forgetID = "" } })) {
      Button("Cancel", role: .cancel) {}
      Button("Stop tracking") {
        refresh(["folders", "remove", "--id", selection, "--apply"], operation: "Updating tracked folders…")
      }
    } message: { Text("Only AgentMeter’s saved measurements will be removed. Your files stay in place.") }
  }

  @ViewBuilder private func pair<A: View, B: View>(_ wide: Bool, @ViewBuilder left: () -> A, @ViewBuilder right: () -> B) -> some View {
    if wide {
      HStack(alignment: .top, spacing: 12) { left(); right() }.fixedSize(horizontal: false, vertical: true)
    } else {
      VStack(spacing: 12) { left(); right() }
    }
  }
  private func report(_ proxy: GeometryProxy) -> some View {
    ScrollViewReader { scroll in
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          if !readOnly || managedModel != nil {
            tools(compact: proxy.size.width < 660)
            if period == "custom" { calendar(compact: proxy.size.width < 500) }
          }
          if !busy.isEmpty {
            HStack { ProgressView().controlSize(.small); Text(busy) }.foregroundStyle(DiskFormat.faint)
          }
          if !problem.isEmpty { Text(problem).foregroundStyle(DiskFormat.caution).textSelection(.enabled) }
          if !loaded.isEmpty && loaded != args { Text("Apply the dates to update these readings.").foregroundStyle(DiskFormat.caution) }
          writerFinding
          pair(proxy.size.width >= 660) { writes } right: {
            capacity {
              folderDetails = !selection.isEmpty
              scroll.scrollTo("storageBuildFolders", anchor: .top)
            }
          }
          pair(proxy.size.width >= 660) { attribution } right: { writers }
          pair(proxy.size.width >= 660) { device } right: { folders.id("storageBuildFolders") }
          if folderDetails && !selection.isEmpty { DiskBox { breakdown }.id(selection) }
          DisclosureGroup("Measurement details", isExpanded: $showNotes) {
            VStack(alignment: .leading, spacing: 7) {
              reading("Host reads", DiskFormat.bytes(overview.totals["hostReadBytes"]))
              reading("AI app reads", DiskFormat.bytes(overview.totals["aiReadBytes"]))
              reading("App coverage", DiskFormat.duration(overview.totals["observerSeconds"]))
              if overview.totals["missingProcessSamples"] != nil {
                reading("Missing process samples", DiskFormat.counter(overview.totals, "missingProcessSamples"))
              }
              if overview.totals["lostProcessEndpoints"] != nil || overview.totals["endpointCoveragePartial"] != nil {
                reading("Missing final readings", DiskFormat.counter(overview.totals, "lostProcessEndpoints"))
                reading("Of those, child processes", DiskFormat.counter(overview.totals, "lostChildEndpoints"))
                if overview.totals["endpointCoveragePartial"] as? Bool == true {
                  note("Counts of missing final readings are incomplete.", warning: true)
                }
                note("Final readings can be missed when a process exits or its ID is reused. Processes that ran entirely between checks are absent from these counts.")
              }
              if overview.storage {
                reading("Matched host writes", DiskFormat.bytes(overview.totals["matchedHostWriteBytes"]))
                reading("Matched AI writes", DiskFormat.bytes(overview.totals["matchedAIWriteBytes"]))
                reading("Unattributed difference", DiskFormat.bytes(overview.totals["otherWriteBytes"]))
                let platform = (overview.data["fleet"] as? StorageRow)?["platform"] as? String
                if platform == "Linux" {
                  note("Linux charges writes when memory pages change. Some may never reach a drive.")
                } else if platform == "macOS" || !readOnly {
                  note("macOS process counters can differ from what reaches a drive.")
                }
              }
              ForEach(["diskSource", "ioSource"], id: \.self) { key in
                if let text = overview.data[key] as? String { Text(text) }
              }
              ForEach(overview.data["notes"] as? [String] ?? [], id: \.self) { Text($0) }
              Text("App counters do not measure physical SSD wear. Missing readings appear as a dash.")
            }.font(.callout).foregroundStyle(DiskFormat.faint).padding(.top, 6)
          }
        }.padding(.trailing, 5).padding(.bottom, 8).disabled(!busy.isEmpty)
      }
    }
  }
  var body: some View {
    GeometryReader { proxy in report(proxy) }
      .onAppear { if !readOnly { refresh() } }
      .onDisappear {
        if readOnly { healthOpen = false; footprintOpen = false; folderDetails = false; writerRoute = nil }
      }
      .sheet(item: $writerRoute) { route in
        StorageWriterView(route: route, cached: writerReport?.data, query: query)
      }
  }
}
