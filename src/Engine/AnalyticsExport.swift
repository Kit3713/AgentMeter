import Foundation

/// Export only the selected rows. The heatmap is a second rendering of the
/// same events, so exporting it alongside the rows would count usage twice.
enum AnalyticsExport {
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

  static func csv(_ report: [String: Any]) -> String {
    let metadata = ["source", "from", "until", "timezone", "by", "metric", "unit", "matches", "offset", "truncated"]
    let rows = report["rows"] as? [[String: Any]] ?? []
    var fields = ["value", "state", "known", "records", "total", "input", "cached", "output",
                  "estimatedUSD", "pricedRecords", "firstAt", "lastAt", "spanSeconds",
                  "activeMinutes", "longestGapSeconds", "peakMinute", "peakMinuteAt"]
    if report["compact"] as? Bool == true { fields = ["value", "state", "known", "records", "total"] }
    if report["source"] as? String == "fleet-history" { fields = ["value", "state", "known", "records"] }
    if report["source"] as? String == "archive", report["compact"] as? Bool != true { fields.append("cacheKnown") }
    if rows.contains(where: { $0["distributions"] != nil || ($0["previous"] as? [String: Any])?["distributions"] != nil }) {
      fields += ["distributions", "observedOutput"]
    }
    let comparison = report["comparison"] as? [String: Any]
    let agent = report["by"] as? String == "agent"
    var headings = metadata + ["key", "bucketFrom", "bucketUntil"] + (agent ? ["agentKind"] : []) + fields
    if comparison != nil {
      headings += ["compareFrom", "compareUntil", "previousBucketFrom", "previousBucketUntil", "delta"]
      headings += fields.map { "previous." + $0 }
    }
    var text = headings.joined(separator: ",") + "\r\n"
    let prefix = metadata.map { field(report[$0]) }
    for row in rows {
      var values = prefix + ["key", "from", "until"].map { field(row[$0]) }
      if agent { values.append(field(row["agentKind"])) }
      values += fields.map { field(row[$0]) }
      if let comparison {
        let previous = row["previous"] as? [String: Any]
        values += [field(comparison["from"]), field(comparison["until"])]
        values += ["previousFrom", "previousUntil", "delta"].map { field(row[$0]) }
        values += fields.map { field(previous?[$0]) }
      }
      text += values.joined(separator: ",") + "\r\n"
    }
    return text
  }
}
