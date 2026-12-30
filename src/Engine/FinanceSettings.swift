import Foundation
#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#endif

/// Only small, user-owned JSON files. A typo in a fee, budget or effective date
/// must not silently remove it from a report.
enum FinanceFile {
  static let maxBytes = 1_048_576

  static func data(_ url: URL) throws -> Data? {
    guard fm.fileExists(atPath: url.path) else { return nil }
    // URL resource values can outlive an atomic replacement. Request current
    // attributes on every preview, compare-and-set and post-write verification.
    let info = try fm.attributesOfItem(atPath: url.path)
    guard info[.type] as? FileAttributeType == .typeRegular,
          let size = (info[.size] as? NSNumber)?.intValue, size <= maxBytes else { throw CocoaError(.fileReadCorruptFile) }
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
    guard data.count == size, data.count <= maxBytes else { throw CocoaError(.fileReadCorruptFile) }
    return data
  }

  /// A pre-existing ~/.agentmeter may allow directory listings. Stage writes
  /// privately on the destination volume before publishing a replacement.
  static func write(_ data: Data, to destination: URL, backup: Bool = false) throws {
    #if os(macOS) || os(Linux)
    let staging = destination.deletingLastPathComponent().appendingPathComponent(".finance-" + UUID().uuidString)
    try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: staging) }
    let file = staging.appendingPathComponent("settings")
    try data.write(to: file, options: .withoutOverwriting)
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    if backup { try fm.moveItem(at: file, to: destination) }
    else if rename(file.path, destination.path) != 0 { throw CocoaError(.fileWriteUnknown) }
    #else
    if backup { try data.write(to:destination,options:.withoutOverwriting) }
    else { try StateFile.replace(data,to:destination) }
    #endif
  }

  /// Codable skips unknown keys. Check the supplied shape against the schema's
  /// re-encoded shape as well, including array elements and nested options.
  static func decode<T: Codable>(_ type: T.Type, from data: Data) throws -> T {
    func matches(_ input: Any, _ schema: Any) -> Bool {
      if let object = input as? [String: Any] {
        guard let canonical = schema as? [String: Any] else { return false }
        return object.allSatisfy { key, value in
          guard let field = canonical[key] else { return false }
          return matches(value, field)
        }
      }
      if let rows = input as? [Any] {
        guard let canonical = schema as? [Any], rows.count == canonical.count else { return false }
        return zip(rows, canonical).allSatisfy { matches($0.0, $0.1) }
      }
      return true
    }
    guard data.count <= maxBytes else { throw CocoaError(.fileReadCorruptFile) }
    let result = try JSONDecoder().decode(type, from: data)
    guard try matches(JSONSerialization.jsonObject(with: data),
                      JSONSerialization.jsonObject(with: JSONEncoder().encode(result))) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return result
  }

  static func month(_ value: String) -> Bool {
    value.range(of: #"\A(?:19[7-9][0-9]|2[0-9]{3})-(?:0[1-9]|1[0-2])\z"#,
                options: .regularExpression) != nil
  }
  static func label(_ value: String) -> Bool {
    value.caseInsensitiveCompare("unassigned") != .orderedSame &&
      value.range(of: #"\A[A-Za-z0-9][A-Za-z0-9 ._-]{0,63}\z"#, options: .regularExpression) != nil
  }
}

struct FinanceAllocation: Codable {
  let project: String?
  let task: String?

  static func load() throws -> [String: FinanceAllocation] {
    try FinanceSettings.load().allocations ?? [:]
  }

  /// Explicit aliases only. Titles and file paths are never a project identifier.
  static func resolve(_ fact: Fact, in allocations: [String: FinanceAllocation]) -> FinanceAllocation {
    let session = allocations[fact.session]
    let helper = fact.helper == nil ? nil : allocations[fact.helperKey]
    return FinanceAllocation(project: helper?.project ?? session?.project, task: helper?.task ?? session?.task)
  }
}

struct FinanceSettings: Codable {
  static var file: URL { home.appendingPathComponent(".agentmeter/finance.json") }
  var schema: Int = 1
  var allocations: [String: FinanceAllocation]?
  var plans: [Plan]?
  var bills: [Bill]?
  var local: Local?
  var budgets: [Budget]?

  struct Plan: Codable {
    let id: String
    let accounts: [String]
    let monthlyCents: Int
    var from: String?
    var until: String?
    func applies(_ month: String) -> Bool {
      (from ?? "") <= month && month < (until ?? "9999-12")
    }
  }
  struct Bill: Codable {
    let id: String
    let month: String
    let cents: Int
  }
  struct Local: Codable {
    var usdPerKWh: Double?
    var kWhByMonth: [String: Double]?
    var hardware: Hardware?
    var alternatives: [String]?
    var monthlyKWhBudget: Double?
    var idleWatts:Double?
    var loadWatts:Double?

    var empty:Bool {
      usdPerKWh == nil && kWhByMonth == nil && hardware == nil && alternatives == nil &&
        monthlyKWhBudget == nil && idleWatts == nil && loadWatts == nil
    }

    static func validLimit(_ kWh:Double) -> Bool {
      (0.000001...1_000_000_000).contains(kWh) && (kWh*1e6).rounded()/1e6 == kWh
    }

    static func validCalibration(_ idle:Double,_ load:Double) -> Bool {
      idle >= 0.1 && idle < load && load <= 100_000 && validLimit(idle) && validLimit(load)
    }

    static func limit(_ raw:String) -> Double? {
      guard raw.utf8.count <= 17,
            raw.range(of:#"\A(?:0|[1-9][0-9]{0,9})(?:\.[0-9]{1,6})?\z"#,options:.regularExpression) != nil,
            let kWh = Double(raw), validLimit(kWh) else { return nil }
      return kWh
    }

    // Use a decimal spelling even for small amounts, so approved recovery
    // values pass the same parser as local edits.
    static func limitText(_ kWh:Double) -> String {
      var text = String(format:"%.6f",locale:Locale(identifier:"en_US_POSIX"),kWh)
      while text.last == "0" { text.removeLast() }
      if text.last == "." { text.removeLast() }
      return text
    }
  }
  struct Hardware: Codable {
    let purchaseCents: Int
    let months: Int
    let from: String
    var allocationPct: Double?
  }
  struct Budget: Codable {
    let basis: String
    let limitCents: Int
    var warnPct: Double?
    var project: String?
  }

  static func load(url: URL = file) throws -> FinanceSettings {
    do {
      guard let data = try FinanceFile.data(url) else { return FinanceSettings() }
      let settings = try FinanceFile.decode(FinanceSettings.self, from: data)
      try settings.validate()
      return settings
    } catch let failure as EngineFailure { throw failure }
    catch { throw EngineFailure("Check the schema and keys in ~/.agentmeter/finance.json.", 2) }
  }

  func validate() throws {
    let validCents = 0...100_000_000_000
    guard schema == 1, (allocations?.count ?? 0) <= 8192, (plans?.count ?? 0) <= 256,
          (bills?.count ?? 0) <= 8192, (budgets?.count ?? 0) <= 128 else {
      throw EngineFailure("Use finance schema 1 within the documented size limits.", 2)
    }
    for (key, value) in allocations ?? [:] {
      guard key.range(of: #"\A[A-Za-z0-9]{1,20}-[A-Za-z0-9_.-]{1,64}(/[A-Za-z0-9_.-]{1,64})?\z"#,
                      options: .regularExpression) != nil,
            value.project != nil || value.task != nil,
            value.project.map(FinanceFile.label) ?? true, value.task.map(FinanceFile.label) ?? true else {
        throw EngineFailure("Use a session or session/helper key and a short project or task alias.", 2)
      }
    }
    // Reject shared-account overlap across plans rather than charging a guessed share twice.
    var intervals = [String: [(String, String)]]()
    for plan in plans ?? [] {
      let start = plan.from ?? "1970-01", end = plan.until ?? "9999-12"
      guard FinanceFile.label(plan.id), (1...32).contains(plan.accounts.count),
            validCents.contains(plan.monthlyCents), FinanceFile.month(start),
            plan.until.map(FinanceFile.month) ?? true, start < end,
            plan.accounts.allSatisfy({ $0.range(of: #"\A[A-Za-z0-9]{1,20}\z"#, options: .regularExpression) != nil })
      else { throw EngineFailure("Check plan IDs, account keys, date intervals and monthly cents.", 2) }
      for key in ["plan:" + plan.id.lowercased()] + plan.accounts {
        guard !intervals[key, default: []].contains(where: { $0.0 < end && start < $0.1 }) else {
          throw EngineFailure("Overlapping plans must have distinct IDs and distinct accounts.", 2)
        }
        intervals[key, default: []].append((start, end))
      }
    }
    var ids = Set<String>()
    for bill in bills ?? [] {
      guard FinanceFile.label(bill.id), ids.insert(bill.id.lowercased()).inserted,
            FinanceFile.month(bill.month), (-validCents.upperBound...validCents.upperBound).contains(bill.cents)
      else { throw EngineFailure("Use unique billing IDs, calendar months and signed integer cents.", 2) }
    }
    if let local {
      if local.idleWatts != nil || local.loadWatts != nil {
        guard let idle = local.idleWatts, let load = local.loadWatts, Local.validCalibration(idle,load) else {
          throw EngineFailure("Enter idle and full CPU watts together, from 0.1 to 100,000 W. Load must exceed idle.",2)
        }
      }
      if let kWh = local.monthlyKWhBudget, !Local.validLimit(kWh) {
        throw EngineFailure("Use a monthly energy budget of 0.000001 to 1,000,000,000 kWh with at most six decimals.",2)
      }
      let meter = local.kWhByMonth ?? [:]
      let alternatives = local.alternatives ?? []
      guard (0...10_000).contains(local.usdPerKWh ?? 0), meter.count <= 1200,
            meter.allSatisfy({ FinanceFile.month($0.key) && (0...1e10).contains($0.value) }),
            alternatives.count <= 12, Set(alternatives).count == alternatives.count,
            alternatives.allSatisfy({ PriceBook.validModel($0) }) else {
        throw EngineFailure("Check electricity, metered kWh by month and alternative model IDs.", 2)
      }
      if let hardware = local.hardware {
        guard FinanceFile.month(hardware.from), (1...600).contains(hardware.months),
              validCents.contains(hardware.purchaseCents), (0...100).contains(hardware.allocationPct ?? 100)
        else { throw EngineFailure("Set hardware purchase cents, allocation, start month and lifetime.", 2) }
      }
    }
    var limits = Set<String>()
    for item in budgets ?? [] {
      guard ["api", "billing", "subscriptions", "local", "electricity"].contains(item.basis), item.limitCents > 0,
            validCents.contains(item.limitCents), (0...100).contains(item.warnPct ?? 80),
            (item.warnPct ?? 80) > 0, item.project.map({ item.basis == "api" && FinanceFile.label($0) }) ?? true,
            limits.insert(item.basis + "/" + (item.project ?? "")).inserted else {
        throw EngineFailure("Set one positive budget per basis or API project, with a warning in (0, 100].", 2)
      }
    }
  }
}
