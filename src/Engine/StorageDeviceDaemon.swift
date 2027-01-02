import Foundation
import AgentMeterCore

/// smartd writes local wall time and tab-separated name/value pairs. A
/// timestamp without a unique local interpretation cannot establish freshness.
enum StorageDeviceDaemon {
  static func parse(_ line: String, now: Int, zone: TimeZone = .current) -> StorageDeviceReading? {
    guard line.utf8.count <= 4096 else { return nil }
    let fields = line.split(separator:"\t",omittingEmptySubsequences:false)
    let names = ["critical-warning","temperature","available-spare","available-spare-threshold",
                 "percentage-used","data-units-read","data-units-written","host-reads","host-writes",
                 "controller-busy-time","power-cycles","power-on-hours","unsafe-shutdowns",
                 "media-errors","num-err-log-entries"]
    guard fields.count == names.count+1, fields[0].utf8.count == 20, fields[0].last == ";" else { return nil }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier:"en_US_POSIX")
    formatter.calendar = Calendar(identifier:.gregorian)
    // Parse the literal fields in UTC. Calendar resolves them in the
    // reporter's zone, including aliases that DateFormatter cannot bridge.
    let utc = TimeZone(secondsFromGMT:0)!
    formatter.timeZone = utc
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    formatter.isLenient = false
    let timestamp = String(fields[0].dropLast())
    guard let fieldsDate = formatter.date(from:timestamp), formatter.string(from:fieldsDate) == timestamp else { return nil }
    var calendar = Calendar(identifier:.gregorian)
    calendar.timeZone = utc
    let match = calendar.dateComponents([.year,.month,.day,.hour,.minute,.second],from:fieldsDate)
    calendar.timeZone = zone
    guard let time = calendar.date(from:match),
          calendar.dateComponents([.year,.month,.day,.hour,.minute,.second],from:time) == match else { return nil }
    let start = time.addingTimeInterval(-86_400)
    guard calendar.nextDate(after:start,matching:match,matchingPolicy:.strict,repeatedTimePolicy:.first) == time,
          calendar.nextDate(after:start,matching:match,matchingPolicy:.strict,repeatedTimePolicy:.last) == time
    else { return nil }
    let sampledAt = Int(time.timeIntervalSince1970)
    guard sampledAt <= now else { return nil }
    var counters = [String:StorageCounter]()
    var temperature: Int?
    for (expected,field) in zip(names,fields.dropFirst()) {
      let parts = field.split(separator:";",omittingEmptySubsequences:false)
      guard parts.count == 3, parts[0] == expected, parts[2].isEmpty else { return nil }
      if expected == "temperature" {
        guard let celsius = Int(parts[1]) else { return nil }
        if (-100...250).contains(celsius) { temperature = celsius }
      } else {
        guard let value = StorageCounter(String(parts[1])), let n = UInt64(value.text) else { return nil }
        // smartd's counter conversion saturates on overflow.
        if n < UInt64.max { counters[expected] = value }
      }
    }
    func integer(_ key: String) -> Int? { counters[key].flatMap { Int($0.text) } }
    var row = StorageDeviceReading(source:.smartd,transport:.nvme,sampledAt:sampledAt)
    row.temperatureC = temperature.map(Double.init)
    row.criticalWarning = integer("critical-warning")
    row.availableSparePct = integer("available-spare")
    row.spareThresholdPct = integer("available-spare-threshold")
    row.percentUsed = integer("percentage-used")
    if let units = counters["data-units-read"], units.text != "0" { row.unitsRead = units }
    if let units = counters["data-units-written"], units.text != "0" { row.unitsWritten = units }
    row.hostWriteCommands = counters["host-writes"]
    row.powerCycles = counters["power-cycles"]
    row.powerOnHours = counters["power-on-hours"]
    row.unsafeShutdowns = counters["unsafe-shutdowns"]
    row.mediaErrors = counters["media-errors"]
    return row.valid && row.percentUsed != nil && row.criticalWarning != nil ? row : nil
  }

  #if os(Linux)
  static func load(into snapshot: inout StorageDeviceHistory) {
    let maximum = Int32(AM_STORAGE_DEVICE_LIMIT)*4096
    var data = [UInt8](repeating:0,count:Int(maximum))
    var coverage = AMStorageCoverage()
    let size = am_storage_smartd(&data,maximum,&coverage)
    snapshot.denied += Int(coverage.denied)
    snapshot.unavailable += Int(coverage.unavailable)
    snapshot.truncated = snapshot.truncated || coverage.truncated != 0
    guard size > 0, size <= maximum else { return }
    for fragment in data.prefix(Int(size)).split(separator:10) {
      guard let line = String(bytes:fragment,encoding:.ascii),
            let row = parse(line,now:snapshot.sampledAt), row.fresh(snapshot.sampledAt) else {
        snapshot.unavailable += 1
        continue
      }
      if snapshot.current.count >= Int(AM_STORAGE_DEVICE_LIMIT) { snapshot.truncated = true; break }
      snapshot.current.append(row)
    }
  }
  #endif
}
