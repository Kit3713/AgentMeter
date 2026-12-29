import Foundation

/// Export only the selected rows. The heatmap is a second rendering of the
/// same events, so exporting it alongside the rows would count usage twice.
enum AnalyticsExport {
  /// Fixed column names and spreadsheet-safe report context shared by the
  /// controller's analytics and storage exports. Local exports omit it.
  struct Context {
    let headings:[String], values:[String]
    init(_ fields:[(String,Any?)] = []) {
      headings = fields.map { $0.0 }
      values = fields.map { AnalyticsExport.field($0.1) }
    }
  }

  private static func field(_ value: Any?) -> String {
    guard let value, !(value is NSNull) else { return "" }
    if let n = value as? NSNumber { return n.stringValue }
    var text: String
    if let string = value as? String { text = string }
    else if JSONSerialization.isValidJSONObject(value),
            let data = try? JSONSerialization.data(withJSONObject: value, options: .sortedKeys) {
      text = String(decoding: data, as: UTF8.self)
    } else { return "" }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if let first = trimmed.first, "=+-@".contains(first) { text = "'" + text }
    return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
  }

  static func csv(_ report: [String: Any], context:Context = Context(), includeCosts:Bool = true) -> String {
    let metadata = ["source", "from", "until", "timezone", "by", "metric", "unit", "matches", "offset", "truncated"]
    let rows = report["rows"] as? [[String: Any]] ?? []
    var fields = ["value", "state", "known", "records", "total", "input", "cached", "output",
                  "estimatedUSD", "pricedRecords", "firstAt", "lastAt", "spanSeconds",
                  "activeMinutes", "longestGapSeconds", "peakMinute", "peakMinuteAt"]
    if report["compact"] as? Bool == true { fields = ["value", "state", "known", "records", "total"] }
    if !includeCosts { fields.removeAll { $0 == "estimatedUSD" || $0 == "pricedRecords" } }
    if report["source"] as? String == "fleet-history" {
      fields = ["value", "state", "known", "records", "missingHostMinutes", "unknownHostMinutes"]
    }
    if report["source"] as? String == "archive", report["compact"] as? Bool != true { fields.append("cacheKnown") }
    if rows.contains(where: { $0["distributions"] != nil || ($0["previous"] as? [String: Any])?["distributions"] != nil }) {
      fields += ["distributions", "observedOutput"]
    }
    let comparison = report["comparison"] as? [String: Any]
    let agent = report["by"] as? String == "agent"
    let fleet = report["source"] as? String == "fleet-usage"
    let scoped = !context.headings.isEmpty ||
      (fleet && (["account"] + AnalyticsQuery.fleetDetailGroups).contains(report["by"] as? String ?? ""))
    let scope = fleet ? ["scopeRecords", "observedMinutes", "firstMinute", "lastMinute", "partialRecords",
                         "offlineRecords", "unlinkedAccountRecords", "excludedUnlinkedRecords",
                         "detailRecords", "aggregateOnlyRecords", "missingModelRecords", "missingSessionRecords",
                         "unlinkedHelperRecords", "conflictingHelperRecords"] : []
    func counts(_ result: [String: Any]?) -> [String] {
      let coverage = result?["coverage"] as? [String: Any]
      let usage = coverage?["usage"] as? [String: Any]
      return scope.map { field(usage?[$0]) }
    }
    var headings = context.headings + metadata + scope + ["key", "bucketFrom", "bucketUntil"]
    if agent { headings.append("agentKind") }
    if scoped { headings.append("unassigned") }
    headings += fields
    if comparison != nil {
      headings += ["compareFrom", "compareUntil", "previousBucketFrom", "previousBucketUntil", "delta"]
      headings += (scope + fields).map { "previous." + $0 }
    }
    var text = headings.joined(separator: ",") + "\r\n"
    let prefix = context.values + metadata.map { field(report[$0]) } + counts(report)
    let priorScope = counts(comparison)
    for row in rows {
      var values = prefix + ["key", "from", "until"].map { field(row[$0]) }
      if agent { values.append(field(row["agentKind"])) }
      if scoped { values.append(field(row["unassigned"])) }
      values += fields.map { field(row[$0]) }
      if let comparison {
        let previous = row["previous"] as? [String: Any]
        values += [field(comparison["from"]), field(comparison["until"])]
        values += ["previousFrom", "previousUntil", "delta"].map { field(row[$0]) }
        values += priorScope
        values += fields.map { field(previous?[$0]) }
      }
      text += values.joined(separator: ",") + "\r\n"
    }
    return text
  }
}
