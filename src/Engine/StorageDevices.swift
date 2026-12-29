import Foundation
import AgentMeterCore

enum StorageDevices {
  static let help = """
    agentmeter storage health [--refresh | --import FILE [--import FILE ...] | --clear] [--json]
    agentmeter storage health schedule --every-hours 6|24|off [--apply] [--json]
    Show current filesystem space and the last locally saved health observations.
    Endurance used is a lifetime estimate. Changes start at the earliest retained
    comparable reading of this device.
    Matched NVMe checks show host write bounds. A daily average needs at least
    three checks spanning 24 hours or more and at least 51.2 MB of counted writes.
    --refresh requests passive OS health metadata once, without elevation.
    Optional checks can wake a drive. A schedule requires --apply and a running collector.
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
    var currentAlerts = 0, historicalAlerts = 0
    var result: ObjectMap = ["schema":1,"sampledAt":now,"volumes":volumes()]
    for imported in [false,true] {
      let field = imported ? "import" : "native"
      do {
        guard let log = try StorageDeviceStore.read(imported:imported) else {
          result[field] = ["state":imported ? "missing" : "not-checked"]
          continue
        }
        result[field] = log.status(now,imported:imported)
        for reading in log.current {
          devices.append(log.snapshot(reading,now:now))
          if reading.health == "warning" || reading.health == "failed" {
            if reading.fresh(now) { currentAlerts += 1 }
            else { historicalAlerts += 1 }
          }
        }
      } catch { result[field] = ["state":"unavailable"] }
    }
    result["devices"] = devices
    // Counts describe readings, since a native check and an import may
    // refer to the same device. Never hide an alert past the preview rows.
    result["alerts"] = ["current":currentAlerts,"historical":historicalAlerts]
    let latest = (result["native"] as? ObjectMap)?["sampledAt"] as? Int
    result["schedule"] = StorageSchedule.status(.health,latest:latest)
    result["note"] = "Volumes can share free space. Never add overlapping device totals. Host writes cover all workloads and exclude internal flash writes. Endurance used is a lifetime estimate and can exceed 100%. It can include use before AgentMeter was installed."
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

  static func refresh(now: Int, transientKey: [UInt8]? = nil) -> StorageDeviceHistory {
    #if os(macOS)
    let source: StorageDeviceReading.Source = .apple
    #elseif os(Windows)
    let source: StorageDeviceReading.Source = .windows
    #else
    let source: StorageDeviceReading.Source = .linuxNVMe
    #endif
    let key = transientKey ?? StorageDeviceStore.key() ?? []
    let maximum = Int32(AM_STORAGE_DEVICE_LIMIT)
    var raw = Array(repeating:AMStorageNVMe(),count:Int(maximum))
    var coverage = AMStorageCoverage()
    #if os(Windows)
    var timedOut:Int32 = 0
    let n = am_storage_windows_nvme(&raw,maximum,&coverage,key,key.count,&timedOut)
    #else
    let n = am_storage_nvme_tagged(&raw,maximum,&coverage,key,key.count)
    #endif
    let readings = raw.prefix(Int(n)).map { StorageDeviceReading.nvme($0,source:source,now:now) }
    var snapshot = StorageDeviceHistory(sampledAt:now,current:readings,denied:Int(coverage.denied),
      unavailable:Int(coverage.unavailable),truncated:coverage.truncated != 0)
    #if os(Windows)
    snapshot.timedOut = timedOut != 0
    // Never merge anonymous reliability rows with a partial SMART inventory.
    // A timed-out driver should not be queried again by another provider.
    if readings.isEmpty && !snapshot.timedOut && !snapshot.truncated {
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

extension StorageDevices {
  /// Same units and missing-value policy as the JSON result, without printing
  /// an entire counter history on an interactive terminal.
  static func text(_ report: ObjectMap) -> String {
    func bytes(_ row: ObjectMap, _ key: String) -> String {
      if let value = row[key] as? Int {
        for (label,scale) in [("TB",1e12),("GB",1e9),("MB",1e6),("kB",1e3)] where Double(value) >= scale {
          return String(format:"%.3f ",Double(value)/scale) + label
        }
        return "\(value) B"
      }
      return (row[key+"Exact"] as? String).map { $0 + " B" } ?? "unknown"
    }
    func state(_ key: String) -> String {
      ((report[key] as? ObjectMap)?["state"] as? String ?? "unknown").replacingOccurrences(of:"-",with:" ")
    }
    var lines = [String]()
    for volume in report["volumes"] as? [ObjectMap] ?? [] {
      let label = volume["role"] as? String == "data" ? "AgentMeter data" : "System"
      let basis = volume["callerQuotaBasis"] as? Bool == true ? " · caller quota basis" : ""
      if volume["state"] as? String == "reported" {
        lines.append("\(label) · \(bytes(volume,"availableBytes")) available of \(bytes(volume,"totalBytes"))\(basis)")
      } else { lines.append(label + " · " + (volume["state"] as? String ?? "unavailable")) }
    }
    lines.append("Native \(state("native")) · Imported \(state("import"))")
    let date = ISO8601DateFormatter()
    for row in report["devices"] as? [ObjectMap] ?? [] {
      guard let source = row["source"] as? String, let scope = row["scope"] as? String,
            let at = row["sampledAt"] as? Int else { continue }
      let instant = date.string(from:Date(timeIntervalSince1970:Double(at)))
      var health = row["health"] as? String ?? "unknown"
      if row["state"] as? String == "stale" {
        health = "stale · current health unknown"
        if let prior = row["observedHealth"] as? String, prior == "warning" || prior == "failed" {
          health += " · last observed " + prior
        }
      }
      let drive = (row["driveID"] as? String).map { "Drive " + $0.prefix(8).uppercased() + " · " } ?? ""
      lines.append("\(drive)\(source) · \(scope) · \(health) · \(instant)")
      let limit = row["percentUsedAtLeast"] as? Bool == true ? "≥" : ""
      let used = (row["percentUsed"] as? Int).map { "\(limit)\($0)%" } ?? "unknown"
      let lifetime = row["percentUsed"] is Int ? " (lifetime estimate)" : ""
      let rounding = row["hostBytesRounding"] as? String == "up" && row["hostBytesWrittenExact"] is String
        ? " (rounded up)" : ""
      lines.append("  Endurance used \(used)\(lifetime) · Lifetime host writes \(bytes(row,"hostBytesWritten"))\(rounding)")
      if let window = row["enduranceWindow"] as? ObjectMap, let start = window["from"] as? Int,
         let first = window["firstPercentUsed"] as? Int, let last = window["lastPercentUsed"] as? Int,
         let points = window["changePoints"] as? Int, let checks = window["samples"] as? Int {
        let baseline = date.string(from:Date(timeIntervalSince1970:Double(start)))
        let change = points == 0 ? "0 percentage points reported" :
          "+\(points) percentage " + (points == 1 ? "point" : "points")
        lines.append("  Earliest comparable reading \(first)% at \(baseline) → \(last)% at \(instant) · \(change) over \(checks) checks")
      } else if row["protocol"] as? String == "NVMe", row["percentUsed"] is Int {
        lines.append("  Endurance change unknown. Two comparable readings below 255% are needed.")
      }
      var detail = [String]()
      if let c = row["temperatureC"] as? Double { detail.append(String(format:"%.2f °C",c)) }
      if let spare = row["availableSparePct"] as? Int { detail.append("\(spare)% spare") }
      if let margin = row["spareMarginPoints"] as? Int {
        let unit = abs(margin) == 1 ? "point" : "points"
        detail.append("Spare margin \(margin > 0 ? "+" : "")\(margin) percentage \(unit)")
      }
      if let commands = row["hostWriteCommandsExact"] as? String { detail.append("Write commands " + commands) }
      if let cycles = row["powerCyclesExact"] as? String { detail.append("Power cycles " + cycles) }
      if let errors = row["mediaErrorsExact"] as? String { detail.append("Media errors " + errors) }
      if let mask = row["criticalWarning"] as? Int, mask != 0 { detail.append("Warning mask \(mask)") }
      if !detail.isEmpty { lines.append("  " + detail.joined(separator:" · ")) }
      if let warnings = row["criticalWarningReasons"] as? [String], !warnings.isEmpty {
        lines.append("  Warnings at capture · " + warnings.joined(separator:" · "))
      }
      if let trend = row["writeTrend"] as? ObjectMap, let seconds = trend["seconds"] as? Int,
         let count = trend["samples"] as? Int {
        let label = trend["state"] as? String == "historical" ? "Historical" : "Observed"
        let days = String(format:"%.2f",Double(seconds) / 86_400)
        lines.append("  \(label) average · \(bytes(trend,"averageHostWriteBytesPerDay")) host writes/day over \(days) days · \(count) checks")
      } else if row["driveID"] is String, row["hostBytesWrittenExact"] is String,
                row["state"] as? String == "fresh" {
        lines.append("  Daily average needs 3 matching checks spanning at least 24 hours and 51.2 MB of counted writes within 30 days.")
      }
      if let delta = row["change"] as? ObjectMap, let state = delta["state"] as? String {
        if state == "measured" || state == "historical", let seconds = delta["seconds"] as? Int {
          if state == "historical" { lines.append("  Historical interval ending \(instant)") }
          var parts = [String]()
          if let exact = delta["hostBytesWrittenExact"] as? String {
            parts.append(exact == "0" ? "No change in rounded host write counter" :
                         bytes(delta,"hostBytesWritten") + " host writes (rounded)")
          }
          if let commands = delta["hostWriteCommandsExact"] as? String { parts.append("+\(commands) write commands") }
          if let cycles = delta["powerCyclesExact"] as? String { parts.append("+\(cycles) power cycles") }
          if let losses = delta["unsafeShutdownsExact"] as? String { parts.append("+\(losses) unsafe shutdowns") }
          if let wear = delta["percentUsedPoints"] as? Int, wear > 0 {
            parts.append("Endurance used +\(wear) percentage " + (wear == 1 ? "point" : "points"))
          }
          if let errors = delta["mediaErrorsExact"] as? String { parts.append("+\(errors) media errors") }
          if !parts.isEmpty { lines.append("  Over \(seconds)s · " + parts.joined(separator:" · ")) }
          if let low = delta["hostBytesWrittenLowerExact"] as? String,
             let high = delta["hostBytesWrittenUpperExact"] as? String {
            lines.append("  Host write range from counter rounding · \(low) to \(high) B")
          }
          if let observed = delta["observed"] as? ObjectMap {
            let label = observed["ioKind"] as? String == "transfer" ? "AI transfers" : "AI process writes"
            lines.append("  Whole machine during this interval · \(bytes(observed,"hostWriteBytes")) host · \(bytes(observed,"aiWriteBytes")) \(label)")
            lines.append(String(format:"  Coverage · %.1f%% host · %.1f%% processes",
              observed["coveragePct"] as? Double ?? 0,observed["observerCoveragePct"] as? Double ?? 0))
          }
        } else if state != "stale" {
          lines.append("  Change · " + state.replacingOccurrences(of:"-",with:" "))
        }
      }
    }
    if state("native") == "not checked" { lines.append("Use storage health --refresh to request one local check.") }
    if let note = report["note"] as? String { lines.append(note) }
    return lines.joined(separator:"\n")
  }
}
