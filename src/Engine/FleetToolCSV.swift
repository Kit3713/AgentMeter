import Foundation

/// Render only validated, permission-filtered reports on the controller.
/// Export choices never become a reporter selector or a saved-view setting.
enum FleetToolCSV {
  static let unsupported = EngineFailure("Choose one output format. Use --csv on inspect or open-view for analytics, analytics costs, storage or storage writers.")

  static func supports(_ name:FleetToolQuery.Name) -> Bool {
    [.analytics,.analyticsCosts,.storage,.writers].contains(name)
  }

  static func response(_ options:FleetControlCommand.Options,query:FleetToolQuery,
                       read:() throws -> ObjectMap) throws -> ObjectMap {
    guard options.csv else { return try read() }
    // Reject unsupported exports before attempting even a live connection.
    guard supports(query.name) else { throw unsupported }
    let report = try read()
    guard report["tool"] as? String == query.name.rawValue,
          let fleet = report["fleet"] as? ObjectMap,
          fleet["permission"] as? String == query.permission.rawValue else { throw FleetTools.corrupt }
    let keys = ["host","machineID","platform","source","sampledAt","ageSeconds","stale","permission","expiresAt"]
    var fields:[(String,Any?)] = keys.map { ("fleet." + $0,fleet[$0]) }
    fields.append(("tool",query.name.rawValue))
    let csv:String
    switch query.name {
    case .analytics,.analyticsCosts:
      guard let metric = query.metric, let group = query.by else { throw FleetTools.corrupt }
      var table = report
      table["source"] = "archive"
      table["timezone"] = (report["timezone"] as? String) ?? query.selections?["--timezone"]
      table["by"] = group
      table["metric"] = metric
      table["unit"] = AnalyticsReport.unit(metric)
      table["compact"] = !query.details
      csv = AnalyticsExport.csv(table,context:.init(fields),includeCosts:query.permission == .costs)
    case .storage,.writers:
      // The remote OS determines the accounting method. A Windows transfer
      // reading must keep its label when exported on a Mac or Linux host.
      guard let kind = report["ioKind"] as? String, ["storage","transfer","unknown"].contains(kind) else {
        throw FleetTools.corrupt
      }
      fields.append(("bucket",report["bucket"]))
      fields.append(("timezone",(report["timeZone"] as? String) ?? query.selections?["--timezone"]))
      let summary = report["summary"] as? ObjectMap
      fields.append(("summary.partial",summary?["partial"]))
      fields.append(("summary.comparison",summary?["comparison"]))
      if query.name == .storage {
        csv = StorageReport.csv(report,context:.init(fields),basis:kind)
      } else {
        fields += [("ioKind",kind),("from",report["from"]),("until",report["until"]),("by",query.by),
                   ("filterBy",query.filterBy),("filter",query.filter),
                   ("breakdownPartial",summary?["breakdownPartial"]),("limited",report["limited"])]
        csv = StorageWriterReport.csv(report,context:.init(fields))
      }
    default: throw unsupported
    }
    // Desktop callers can check the exact cached reading and view revision
    // against their displayed result. The terminal emits only the CSV text.
    var result = report.filter { ["tool","fleet","view","revision"].contains($0.key) }
    result["csv"] = csv
    return result
  }
}
