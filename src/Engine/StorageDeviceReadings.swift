import Foundation
import AgentMeterCore

/// NVMe uses unsigned 128-bit counters. Keep decimal text for values that
/// don't fit a JSON client’s signed integer, including the byte conversion.
struct StorageCounter: Codable, Equatable, Comparable {
  private static let maximum = "340282366920938463463374607431768211455"
  static let bytesPerUnit = 1_000 * 512
  static let roundingBytes = bytesPerUnit - 512
  let text: String

  init?(_ value: String) {
    guard !value.isEmpty, value.utf8.count <= 39, value.utf8.allSatisfy({ (48...57).contains($0) }),
          value == "0" || value.first != "0", value.count < 39 || value <= Self.maximum else { return nil }
    text = value
  }
  init(_ native: AMStorageCount) {
    var low = native.low, high = native.high
    var digits = [UInt8]()
    repeat {
      let division = UInt64(10).dividingFullWidth((high:high % 10, low:low))
      digits.append(UInt8(division.remainder) + 48)
      low = division.quotient
      high /= 10
    } while high != 0 || low != 0
    text = String(decoding:digits.reversed(),as:UTF8.self)
  }
  init(from decoder: Decoder) throws {
    let value = try decoder.singleValueContainer().decode(String.self)
    guard let validated = Self(value) else { throw StorageDevices.invalid }
    self = validated
  }
  func encode(to encoder: Encoder) throws {
    var field = encoder.singleValueContainer()
    try field.encode(text)
  }
  static func < (a: Self, b: Self) -> Bool {
    a.text.count == b.text.count ? a.text < b.text : a.text.count < b.text.count
  }
  func subtract(_ prior: Self) -> Self? {
    guard self >= prior else { return nil }
    var digits = Array(text.utf8.reversed())
    let old = Array(prior.text.utf8.reversed())
    var borrow = 0
    for i in digits.indices {
      let n = Int(digits[i]) - Int(i < old.count ? old[i] : 48) - borrow
      borrow = n < 0 ? 1 : 0
      digits[i] = UInt8(n + 48 + 10 * borrow)
    }
    while digits.count > 1 && digits.last == 48 { digits.removeLast() }
    return Self(String(decoding:digits.reversed(),as:UTF8.self))
  }
  var bytes: String { bytes(adjusting:0) }

  // Keep the rounded conversion and both bounds exact even above UInt128.max.
  private func bytes(adjusting offset:Int) -> String {
    if text == "0" { return String(max(0,offset)) }
    var carry = offset
    var digits = [UInt8]()
    for digit in text.utf8.reversed() {
      let computed = Int(digit-48) * Self.bytesPerUnit + carry
      let remainder = (computed % 10 + 10) % 10
      digits.append(UInt8(remainder) + 48)
      carry = (computed - remainder) / 10
    }
    while carry > 0 {
      digits.append(UInt8(carry % 10) + 48)
      carry /= 10
    }
    return String(decoding:digits.reversed(),as:UTF8.self)
  }

  // A lifetime count rounds up by at most 999 sectors. The difference of
  // two rounded counts can be high or low by that same amount.
  func writeBounds(interval:Bool) -> ObjectMap {
    let lower = bytes(adjusting:-Self.roundingBytes)
    let upper = bytes(adjusting:interval ? Self.roundingBytes : 0)
    return ["hostBytesWrittenLower":Int(lower) as Any? ?? NSNull(), "hostBytesWrittenLowerExact":lower,
            "hostBytesWrittenUpper":Int(upper) as Any? ?? NSNull(), "hostBytesWrittenUpperExact":upper]
  }

  // Verify projected bounds from their scaled decimal count. A JSON number
  // may be unavailable for a valid 128-bit reading.
  init?(dataUnitBytes value:String) {
    guard (1...45).contains(value.utf8.count), value == "0" || value.first != "0" else { return nil }
    var remainder = 0
    var digits = [UInt8]()
    for byte in value.utf8 {
      guard (48...57).contains(byte) else { return nil }
      let n = remainder * 10 + Int(byte - 48)
      let digit = n / Self.bytesPerUnit
      if digit > 0 || !digits.isEmpty { digits.append(UInt8(digit) + 48) }
      remainder = n % Self.bytesPerUnit
    }
    guard remainder == 0 else { return nil }
    self.init(digits.isEmpty ? "0" : String(decoding:digits,as:UTF8.self))
  }
}

struct StorageDeviceReading: Codable {
  enum Source: String, Codable {
    case apple = "IOKit NVMe SMART"
    case windows = "Windows NVMe SMART"
    case reliability = "Get-StorageReliabilityCounter"
    case linux = "Linux NVMe hwmon"
    case linuxNVMe = "Linux NVMe SMART"
    case smartd = "Linux smartd NVMe log"
    case imported = "smartctl JSON"
  }
  enum Transport: String, Codable { case nvme = "NVMe", ata = "ATA", scsi = "SCSI", unknown = "unknown" }

  let source: Source
  let transport: Transport
  let sampledAt: Int
  // Only this keyed, per-install correlation value is persisted locally.
  // The public response is always constructed from the allowlist below.
  var localTag: Data?
  var passed: Bool?, temperatureAlarm: Bool?
  var temperatureC: Double?
  var percentUsed: Int?, availableSparePct: Int?, spareThresholdPct: Int?, criticalWarning: Int?
  var unitsWritten: StorageCounter?, unitsRead: StorageCounter?
  var hostWriteCommands: StorageCounter?, powerCycles: StorageCounter?
  var powerOnHours: StorageCounter?, mediaErrors: StorageCounter?, unsafeShutdowns: StorageCounter?
  var readErrorsUncorrected: StorageCounter?, writeErrorsUncorrected: StorageCounter?

  var valid: Bool {
    guard (1...4_102_444_800).contains(sampledAt), localTag.map({ $0.count == 32 }) ?? true,
          temperatureC.map({ (-100...250).contains($0) }) ?? true,
          [availableSparePct,spareThresholdPct].compactMap({$0}).allSatisfy({ (0...100).contains($0) }),
          [percentUsed,criticalWarning].compactMap({$0}).allSatisfy({ (0...255).contains($0) }),
          unitsWritten?.text != "0", unitsRead?.text != "0" else { return false }
    if transport != .nvme && (unitsWritten != nil || unitsRead != nil || hostWriteCommands != nil ||
      powerCycles != nil || criticalWarning != nil ||
      availableSparePct != nil || spareThresholdPct != nil || mediaErrors != nil) { return false }
    if source != .imported && passed != nil { return false }
    if source != .linux && temperatureAlarm != nil { return false }
    if source != .reliability && (readErrorsUncorrected != nil || writeErrorsUncorrected != nil) { return false }
    switch source {
    case .linux:
      guard transport == .nvme, localTag == nil, percentUsed == nil, criticalWarning == nil,
            hostWriteCommands == nil, powerCycles == nil,
            availableSparePct == nil, spareThresholdPct == nil, unitsWritten == nil, unitsRead == nil,
            powerOnHours == nil, unsafeShutdowns == nil, mediaErrors == nil else { return false }
    case .reliability:
      guard transport == .unknown, localTag == nil, unsafeShutdowns == nil else { return false }
    case .imported:
      guard transport != .unknown, transport == .nvme || unsafeShutdowns == nil else { return false }
    case .smartd:
      guard transport == .nvme, localTag == nil else { return false }
    case .apple, .windows, .linuxNVMe:
      guard transport == .nvme else { return false }
    }
    return passed != nil || temperatureC != nil || temperatureAlarm != nil || percentUsed != nil ||
      availableSparePct != nil || spareThresholdPct != nil || criticalWarning != nil ||
      unitsWritten != nil || unitsRead != nil || hostWriteCommands != nil || powerCycles != nil ||
      powerOnHours != nil || mediaErrors != nil ||
      unsafeShutdowns != nil || readErrorsUncorrected != nil || writeErrorsUncorrected != nil
  }

  var scope: String {
    switch source {
    case .imported: return "imported device"
    case .linux: return "NVMe sensor"
    case .smartd: return "logged NVMe device"
    case .reliability, .windows: return "physical device"
    default: return "NVMe controller"
    }
  }
  var health: String {
    if passed == false { return "failed" }
    if temperatureAlarm == true || (criticalWarning ?? 0) != 0 { return "warning" }
    if passed == true { return "passed" }
    if criticalWarning == 0 { return "no-warning" }
    return "unknown"
  }
  var lifetime: Int { source == .imported ? 86_400 : source == .smartd ? 3_600 : 900 }
  func fresh(_ now: Int) -> Bool { sampledAt <= now && now - sampledAt <= lifetime }

  // NVMe Base 2.3, Figure 210. A temperature warning can be high or low.
  static func warningReasons(_ mask:Int) -> [String] {
    let labels = ["Available spare below threshold", "Temperature outside threshold",
                  "Degraded reliability", "Media is read-only", "Volatile memory backup failed",
                  "Persistent memory is read-only or unreliable", "Controller configuration uncertain",
                  "Unrecognized warning bit"]
    return labels.indices.compactMap { mask & (1 << $0) != 0 ? labels[$0] : nil }
  }

  private static let counters: [(String,WritableKeyPath<Self,StorageCounter?>)] = [
    ("hostBytesWritten",\.unitsWritten), ("hostBytesRead",\.unitsRead),
    ("hostWriteCommands",\.hostWriteCommands), ("powerCycles",\.powerCycles),
    ("powerOnHours",\.powerOnHours), ("mediaErrors",\.mediaErrors), ("unsafeShutdowns",\.unsafeShutdowns),
    ("readErrorsUncorrected",\.readErrorsUncorrected), ("writeErrorsUncorrected",\.writeErrorsUncorrected)
  ]

  private func counts(_ previous: Self? = nil) -> ObjectMap {
    var result = ObjectMap()
    for (key,path) in Self.counters {
      let value = self[keyPath:path]
      var number = value
      if let previous {
        number = previous[keyPath:path].flatMap { value?.subtract($0) }
      }
      let bytes = key == "hostBytesWritten" || key == "hostBytesRead"
      let exact = bytes ? number?.bytes : number?.text
      result[key] = exact.flatMap(Int.init) as Any? ?? NSNull()
      result[key + "Exact"] = exact as Any? ?? NSNull()
      if key == "hostBytesWritten", let number {
        result.merge(number.writeBounds(interval:previous != nil)) { _,new in new }
      }
    }
    return result
  }

  func decreased(from old: Self) -> Bool {
    if let a = old.percentUsed, let b = percentUsed, b < a { return true }
    return Self.counters.contains { _,path in
      guard let a = old[keyPath:path], let b = self[keyPath:path] else { return false }
      return b < a
    }
  }

  /// Replacing a row in the same second drops it from the retained series.
  /// Preserve the older baseline only if every prior continuity check is
  /// still possible using the replacement. Never fill a missing field.
  func supersedes(_ old:Self) -> Bool {
    guard source == old.source, transport == old.transport,
          old.percentUsed == nil || percentUsed != nil, !decreased(from:old) else { return false }
    return Self.counters.allSatisfy { _,path in
      old[keyPath:path] == nil || self[keyPath:path] != nil
    }
  }

  // A partial reading must never conceal a reset farther back in history.
  // This comparison-only copy supplies no reported or interpolated values.
  func continuityCheck(using later:Self) -> Self {
    var check = self
    check.percentUsed = percentUsed ?? later.percentUsed
    for (_,path) in Self.counters where check[keyPath:path] == nil {
      check[keyPath:path] = later[keyPath:path]
    }
    return check
  }

  func change(from previous: Self?, now: Int) -> ObjectMap {
    // A stale sample cannot establish present health. Its last completed
    // interval is still useful between scheduled checks. Keep clock errors
    // and unmatched drives out of the historical comparison too.
    guard sampledAt <= now else { return ["state":"stale"] }
    var delta = pairedChange(from:previous)
    if !fresh(now) {
      guard delta["state"] as? String == "measured" else { return ["state":"stale"] }
      delta["state"] = "historical"
    }
    return delta
  }

  private func pairedChange(from previous: Self?) -> ObjectMap {
    guard let tag = localTag else { return ["state":"unverified"] }
    guard let previous else { return ["state":"baseline"] }
    guard tag == previous.localTag, source == previous.source, transport == previous.transport
    else { return ["state":"different-device"] }
    guard previous.sampledAt < sampledAt else { return ["state":"unavailable"] }
    guard !decreased(from:previous) else { return ["state":"counter-reset"] }
    var result = counts(previous)
    if let old = previous.percentUsed, let current = percentUsed, transport != .nvme || current < 255 {
      result["percentUsedPoints"] = current - old
    }
    let measured = result.values.contains { !($0 is NSNull) }
    result["state"] = measured ? "measured" : "unavailable"
    result["previousAt"] = previous.sampledAt
    result["seconds"] = sampledAt - previous.sampledAt
    return result
  }

  func json(now: Int, previous: Self? = nil) -> ObjectMap {
    let current = fresh(now)
    var row = counts()
    row["origin"] = source == .imported ? "imported" : "native"
    row["source"] = source.rawValue
    row["protocol"] = transport.rawValue
    row["scope"] = scope
    row["state"] = current ? "fresh" : "stale"
    row["sampledAt"] = sampledAt
    row["ageSeconds"] = max(0, now - sampledAt)
    row["staleAfterSeconds"] = lifetime
    row["health"] = current ? health : "unknown"
    row["observedHealth"] = health
    row["percentUsed"] = percentUsed as Any? ?? NSNull()
    row["percentUsedAtLeast"] = transport == .nvme && percentUsed == 255
    if unitsWritten != nil || unitsRead != nil {
      row["hostBytesPerDataUnit"] = StorageCounter.bytesPerUnit
      row["hostBytesRounding"] = "up"
    }
    row["temperatureC"] = temperatureC as Any? ?? NSNull()
    row["temperatureAlarm"] = temperatureAlarm as Any? ?? NSNull()
    row["availableSparePct"] = availableSparePct as Any? ?? NSNull()
    row["spareThresholdPct"] = spareThresholdPct as Any? ?? NSNull()
    row["criticalWarning"] = criticalWarning as Any? ?? NSNull()
    if let criticalWarning { row["criticalWarningReasons"] = Self.warningReasons(criticalWarning) }
    if let availableSparePct, let spareThresholdPct {
      row["spareMarginPoints"] = availableSparePct - spareThresholdPct
    }
    row["change"] = change(from:previous,now:now)
    return row
  }

  static func nvme(_ data: AMStorageNVMe, source: Source, now: Int) -> Self {
    var result = Self(source:source,transport:.nvme,sampledAt:now)
    if data.identified == 1 {
      result.localTag = withUnsafeBytes(of:data.localTag) { Data($0) }
    }
    let raw = Int(data.temperatureKelvin)
    if (174...523).contains(raw) { result.temperatureC = Double(raw*100-27_315) / 100 }
    result.criticalWarning = Int(data.criticalWarning)
    result.percentUsed = Int(data.percentUsed)
    if data.availableSpare >= 0 { result.availableSparePct = Int(data.availableSpare) }
    if data.spareThreshold >= 0 { result.spareThresholdPct = Int(data.spareThreshold) }
    let writes = StorageCounter(data.unitsWritten), reads = StorageCounter(data.unitsRead)
    if writes.text != "0" { result.unitsWritten = writes }
    if reads.text != "0" { result.unitsRead = reads }
    result.hostWriteCommands = StorageCounter(data.hostWriteCommands)
    result.powerCycles = StorageCounter(data.powerCycles)
    result.powerOnHours = StorageCounter(data.powerOnHours)
    result.mediaErrors = StorageCounter(data.mediaErrors)
    result.unsafeShutdowns = StorageCounter(data.unsafeShutdowns)
    return result
  }
}
