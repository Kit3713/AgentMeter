import Foundation
import AgentMeterCore

enum StorageDevices {
  static let help = """
    agentmeter storage health [--refresh | --import FILE [--import FILE ...] | --clear] [--json]
    Show current filesystem space and the last locally saved health observations.
    --refresh requests passive OS health metadata once, without elevation.
    Repeat --import FILE to replace the imported batch with up to 16 local smartctl JSON reports.
    --clear forgets imported readings. No command runs a disk test or changes device settings.
    """
  static let invalid = EngineFailure("Expected one bounded smartctl JSON report with a valid capture time and supported measurements.",2)
  @TaskLocal static var offline = false
  static var isolated: Bool {
    offline || ProcessInfo.processInfo.environment["AGENTMETER_TEST_HOME"] != nil
  }

  static func systemCapacity() -> (total: Int, available: Int)? {
    guard !isolated else { return nil }
    var volume = AMStorageVolume()
    guard am_storage_volume(nil,&volume) == AM_STORAGE_REPORTED,
          volume.totalBytes > 0, volume.availableBytes >= 0 else { return nil }
    return (Int(volume.totalBytes),Int(volume.availableBytes))
  }

  static func volumes() -> [ObjectMap] {
    return ["system","data"].map { role in
      var volume = AMStorageVolume()
      let path = role == "data" ? support.path : nil
      let status = isolated ? Int32(0) : am_storage_volume(path,&volume)
      let measured = status == AM_STORAGE_REPORTED
      #if os(Windows)
      let source = volume.callerBasis == 1 ? "GetDiskFreeSpaceExW" : "GetDiskSpaceInformationW"
      #else
      let source = "statvfs"
      #endif
      func value(_ n: Int64) -> Any { measured && n >= 0 ? Int(n) as Any : NSNull() }
      return ["role":role,"scope":"filesystem","source":source,
              "state":measured ? "reported" : status == AM_STORAGE_DENIED ? "denied" : "unavailable",
              "callerQuotaBasis":volume.callerBasis == 1,
              "totalBytes":value(volume.totalBytes),"freeBytes":value(volume.freeBytes),
              "availableBytes":value(volume.availableBytes),
              "sameAsSystem":measured && volume.sameAsSystem >= 0 ? (volume.sameAsSystem == 1) as Any : NSNull()]
    }
  }

  static func report(now: Int) -> ObjectMap {
    var devices = [ObjectMap]()
    var result: ObjectMap = ["schema":1,"sampledAt":now,"volumes":volumes()]
    for imported in [false,true] {
      let field = imported ? "import" : "native"
      do {
        guard let log = try StorageDeviceStore.read(imported:imported) else {
          result[field] = ["state":imported ? "missing" : "not-checked"]
          continue
        }
        result[field] = log.status(now,imported:imported)
        for reading in log.current { devices.append(log.snapshot(reading,now:now)) }
      } catch { result[field] = ["state":"unavailable"] }
    }
    result["devices"] = devices
    result["note"] = "Volumes can share free space. Never add overlapping device totals. Host writes cover all workloads and exclude internal flash writes. Wear is a device estimate and can exceed 100%."
    return result
  }

  /// Keep this entry point separate from the collector and the dashboard
  /// renderer. Neither triggers SMART, OS providers or background tasks.
  static func action(_ args: [String], now: Int) throws -> ObjectMap {
    guard args.filter({ $0 == "--json" }).count <= 1 else { throw EngineFailure(help) }
    let values = args.filter { $0 != "--json" }
    if values == ["--help"] || values == ["-h"] { return ["help":help] }
    if values.isEmpty { return report(now:now) }
    if values == ["--refresh"] {
      guard !isolated else { throw EngineFailure("Native storage checks are disabled in an isolated profile.",2) }
      let snapshot = refresh(now:now)
      try StorageDeviceStore.save(snapshot,imported:false)
    } else if values == ["--clear"] {
      try StorageDeviceStore.clearImport()
    } else if values.first == "--import", values.count.isMultiple(of:2),
              values.count <= Int(AM_STORAGE_DEVICE_LIMIT)*2 {
      var paths = [String]()
      for index in stride(from:0,to:values.count,by:2) {
        let path = values[index+1]
        guard values[index] == "--import", !path.hasPrefix("--"), !paths.contains(path)
        else { throw EngineFailure(help) }
        paths.append(path)
      }
      try StorageDeviceStore.save(StorageDeviceImport.batch(paths,now:now),imported:true)
    } else { throw EngineFailure(help) }
    return report(now:now)
  }

  static func refresh(now: Int) -> StorageDeviceHistory {
    #if os(macOS)
    let source: StorageDeviceReading.Source = .apple
    #elseif os(Windows)
    let source: StorageDeviceReading.Source = .windows
    #else
    let source: StorageDeviceReading.Source = .linuxNVMe
    #endif
    let key = StorageDeviceStore.key() ?? []
    let maximum = Int32(AM_STORAGE_DEVICE_LIMIT)
    var raw = Array(repeating:AMStorageNVMe(),count:Int(maximum))
    var coverage = AMStorageCoverage()
    let n = am_storage_nvme_tagged(&raw,maximum,&coverage,key,key.count)
    let readings = raw.prefix(Int(n)).map { StorageDeviceReading.nvme($0,source:source,now:now) }
    var snapshot = StorageDeviceHistory(sampledAt:now,current:readings,denied:Int(coverage.denied),
      unavailable:Int(coverage.unavailable),truncated:coverage.truncated != 0)
    #if os(Windows)
    if readings.isEmpty {
      var buffer = [UInt8](repeating:0,count:16_384)
      let count = am_storage_reliability(&buffer,16_384)
      if count > 0 {
        if let fallback = try? StorageDeviceImport.reliability(Data(buffer.prefix(Int(count))),now:now) {
          snapshot.current = fallback
        } else { snapshot.unavailable += 1 }
      } else if count == -2 { snapshot.timedOut = true }
      else if count == -1 { snapshot.denied += 1 }
      else { snapshot.unavailable += 1 }
    }
    #elseif os(Linux)
    if readings.isEmpty {
      StorageDeviceDaemon.load(into:&snapshot)
      if snapshot.current.isEmpty {
        sensors(root:URL(fileURLWithPath:"/sys/class/hwmon",isDirectory:true),into:&snapshot)
      }
    }
    #endif
    return snapshot
  }

  static func sensors(root: URL, into snapshot: inout StorageDeviceHistory) {
    func text(_ url: URL) -> String? {
      do {
        let stream = try FileHandle(forReadingFrom:url)
        defer { try? stream.close() }
        guard let data = try stream.read(upToCount:65), data.count <= 64 else { return nil }
        return String(data:data,encoding:.ascii)?.trimmingCharacters(in:.whitespacesAndNewlines)
      } catch {
        if (error as? CocoaError)?.code == .fileReadNoPermission { snapshot.denied += 1 }
        return nil
      }
    }
    let folders = (try? fm.contentsOfDirectory(atPath:root.path)) ?? []
    for item in folders.sorted().prefix(128) {
      guard item.range(of:#"\Ahwmon[0-9]{1,6}\z"#,options:.regularExpression) != nil else { continue }
      let path = root.appendingPathComponent(item)
      guard text(path.appendingPathComponent("name")) == "nvme",
            text(path.appendingPathComponent("temp1_label")) == "Composite" else { continue }
      if snapshot.current.count >= Int(AM_STORAGE_DEVICE_LIMIT) { snapshot.truncated = true; break }
      var reading = StorageDeviceReading(source:.linux,transport:.nvme,sampledAt:snapshot.sampledAt)
      if let raw = text(path.appendingPathComponent("temp1_input")).flatMap(Int.init),
         (-100_000...250_000).contains(raw) { reading.temperatureC = Double(raw)/1000 }
      if let state = text(path.appendingPathComponent("temp1_alarm")), ["0","1"].contains(state) {
        reading.temperatureAlarm = state == "1"
      }
      if reading.valid { snapshot.current.append(reading) }
    }
    if folders.count > 128 { snapshot.truncated = true }
  }
}
