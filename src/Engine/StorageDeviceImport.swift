import Foundation
import AgentMeterCore

/// Only explicitly chosen JSON reports are read. Unknown fields, including
/// device paths, user-supplied command lines and vendor logs, are discarded.
enum StorageDeviceImport {
  static let maximum = 1_048_576
  static var invalid: EngineFailure { StorageDevices.invalid }

  static func read(_ path: String) throws -> Data {
    guard !path.isEmpty, !path.utf8.contains(0), path.utf8.count <= 32_767,
          !path.contains("://"), !path.hasPrefix("//"), !path.hasPrefix("\\\\") else { throw invalid }
    let url = URL(fileURLWithPath:path).standardizedFileURL
    if StorageDevices.isolated {
      let root = home.standardizedFileURL.resolvingSymlinksInPath().pathComponents
      guard url.deletingLastPathComponent().resolvingSymlinksInPath().pathComponents.starts(with:root)
      else { throw invalid }
    }
    var buffer = [UInt8](repeating:0,count:maximum)
    let size = am_storage_read_json(url.path,&buffer,Int32(maximum))
    guard size > 0, size <= maximum else { throw invalid }
    return Data(buffer.prefix(Int(size)))
  }

  private static func integer(_ value: Any?, _ range: ClosedRange<Int>) throws -> Int? {
    guard let value, !(value is NSNull) else { return nil }
    guard let number = value as? NSNumber, !isBoolean(number), let count = value as? Int,
          range.contains(count) else { throw invalid }
    return count
  }

  private static func section(_ name: String, in report: ObjectMap) throws -> ObjectMap {
    guard let raw = report[name] else { return [:] }
    guard let object = raw as? ObjectMap else { throw invalid }
    return object
  }

  static func count(_ name: String, in section: ObjectMap) throws -> StorageCounter? {
    // smartctl emits an exact decimal companion for values that can lose
    // precision when interpreted as JSON numbers by other tools.
    let companion = section[name + "_s"]
    let value = section[name]
    if companion == nil && (value == nil || value is NSNull) { return nil }
    var result: StorageCounter?
    if let companion {
      guard let text = companion as? String, let exact = StorageCounter(text) else { throw invalid }
      result = exact
    }
    if let value {
      guard let number = value as? NSNumber, !isBoolean(number), number.doubleValue.isFinite else { throw invalid }
      if let exact = result {
        guard Double(exact.text) == number.doubleValue else { throw invalid }
        if let raw = value as? UInt64, String(raw) != exact.text { throw invalid }
      } else {
        guard let raw = value as? UInt64, raw <= 9_007_199_254_740_991 else { throw invalid }
        result = StorageCounter(String(raw))
      }
    }
    guard let result else { throw invalid }
    return result
  }

  private static func matching<T: Equatable>(_ left: T?, _ right: T?) throws -> T? {
    if let left, let right, left != right { throw invalid }
    return left ?? right
  }

  private static func identity(_ report: ObjectMap, transport: StorageDeviceReading.Transport) -> [UInt8]? {
    guard let serial = report["serial_number"] as? String else { return nil }
    let id = serial.trimmingCharacters(in:.whitespaces)
    guard (6...128).contains(id.utf8.count), id.utf8.allSatisfy({ (32...126).contains($0) }),
          Set(id.utf8).count >= 3, !["unknown","not available","default","serialnumber","none","not specified"]
            .contains(id.lowercased()) else { return nil }
    let model = report["model_name"] as? String ?? ""
    guard model.utf8.count <= 200, !model.utf8.contains(0) else { return nil }
    return Array("storage-import-v1\u{0}\(transport.rawValue)\u{0}\(model)\u{0}\(id)".utf8)
  }

  private struct Validated {
    var reading: StorageDeviceReading
    let identity: [UInt8]?
    func correlate(key: [UInt8]?) -> StorageDeviceReading {
      var result = reading
      if let key, key.count == 32, let identity,
         let digest = try? FleetPrivacy.mac(key:key,input:identity) { result.localTag = Data(digest) }
      return result
    }
  }

  // Validate the whole batch before creating a key or touching prior history.
  // The temporary identity bytes never become part of a Codable object.
  static func batch(_ paths: [String], now: Int) throws -> StorageDeviceHistory {
    guard (1...Int(AM_STORAGE_DEVICE_LIMIT)).contains(paths.count) else { throw invalid }
    let values = try paths.map { try validate(read($0),now:now) }
    let key = values.contains(where:{ $0.identity != nil }) ? StorageDeviceStore.key() : nil
    let rows = values.map { $0.correlate(key:key) }
    guard let latest = rows.map(\.sampledAt).max() else { throw invalid }
    return StorageDeviceHistory(sampledAt:latest,current:rows)
  }

  static func parse(_ data: Data, now: Int, key: [UInt8]? = nil) throws -> StorageDeviceReading {
    try validate(data,now:now).correlate(key:key)
  }

  private static func validate(_ data: Data, now: Int) throws -> Validated {
    guard !data.isEmpty, data.count <= maximum,
          let body = try? JSONSerialization.jsonObject(with:data) as? ObjectMap,
          let format = body["json_format_version"] as? [Any], format.count == 2,
          try integer(format[0],1...1) != nil, try integer(format[1],0...99) != nil,
          let smart = body["smartctl"] as? ObjectMap, let version = smart["version"] as? [Any],
          version.count == 2, try integer(version[0],7...99) != nil, try integer(version[1],0...999) != nil,
          let exit = try integer(smart["exit_status"],0...255), exit & 3 == 0,
          let time = body["local_time"] as? ObjectMap, let timestamp = try integer(time["time_t"],1...4_102_444_800),
          timestamp <= now, let device = body["device"] as? ObjectMap,
          let raw = device["protocol"] as? String, let transport = StorageDeviceReading.Transport(rawValue:raw),
          transport != .unknown else { throw invalid }
    var sample = StorageDeviceReading(source:.imported,transport:transport,sampledAt:timestamp)
    let health = try section("smart_status",in:body)
    if let passed = health["passed"] {
      guard let flag = passed as? NSNumber, isBoolean(flag) else { throw invalid }
      sample.passed = flag.boolValue
    }
    let log = try section("nvme_smart_health_information_log",in:body)
    guard log.isEmpty || transport == .nvme else { throw invalid }
    let temperature = try section("temperature",in:body)
    let hours = try section("power_on_time",in:body)
    let wear = try section("endurance_used",in:body)
    let celsius = try matching(integer(log["temperature"],-100...250),integer(temperature["current"],-100...250))
    sample.temperatureC = celsius.map(Double.init)
    sample.powerOnHours = try matching(count("power_on_hours",in:log),count("hours",in:hours))
    sample.hostWriteCommands = try count("host_writes",in:log)
    if transport == .nvme {
      sample.powerCycles = try matching(count("power_cycles",in:log),count("power_cycle_count",in:body))
    }
    sample.percentUsed = try matching(integer(log["percentage_used"],0...255),integer(wear["current_percent"],0...255))
    sample.criticalWarning = try integer(log["critical_warning"],0...255)
    sample.availableSparePct = try integer(log["available_spare"],0...100)
    sample.spareThresholdPct = try integer(log["available_spare_threshold"],0...100)
    sample.mediaErrors = try count("media_errors",in:log)
    sample.unsafeShutdowns = try count("unsafe_shutdowns",in:log)
    if let written = try count("data_units_written",in:log), written.text != "0" { sample.unitsWritten = written }
    if let read = try count("data_units_read",in:log), read.text != "0" { sample.unitsRead = read }
    // smartctl exit bit 3 signals a failed health check. A failed optional
    // command or a current prefail threshold also precludes a clean pass.
    if exit & 8 != 0 { sample.passed = false }
    if sample.passed == true && exit & (4 | 16) != 0 { sample.passed = nil }
    guard sample.valid else { throw invalid }
    return Validated(reading:sample,identity:identity(body,transport:transport))
  }

  static func reliability(_ data: Data, now: Int) throws -> [StorageDeviceReading] {
    guard data.count <= 16_384, let rows = try? JSONSerialization.jsonObject(with:data) as? [ObjectMap],
          rows.count <= Int(AM_STORAGE_DEVICE_LIMIT) else { throw invalid }
    return try rows.compactMap { fields in
      var sample = StorageDeviceReading(source:.reliability,transport:.unknown,sampledAt:now)
      sample.percentUsed = try integer(fields["Wear"],0...255)
      sample.temperatureC = try integer(fields["Temperature"],0...250).map(Double.init)
      sample.powerOnHours = try count("PowerOnHours",in:fields)
      sample.readErrorsUncorrected = try count("ReadErrorsUncorrected",in:fields)
      sample.writeErrorsUncorrected = try count("WriteErrorsUncorrected",in:fields)
      return sample.valid ? sample : nil
    }
  }
}
