import Foundation

/// Configuration lives beside the legacy prices file. Local and explicitly
/// approved Fleet edits share the backup, writer lock and readback checks.
struct FinanceStore {
  let directory: URL

  init(directory: URL = home.appendingPathComponent(".agentmeter")) { self.directory = directory }
  var preferences: URL { directory.appendingPathComponent("finance.json") }
  var history: URL { directory.appendingPathComponent("price-history.json") }
  var archive: URL { directory.appendingPathComponent("finance-backups") }

  private func isDirectory(_ url: URL) -> Bool {
    (try? fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeDirectory
  }

  private func validName(_ name: String) -> Bool {
    name.range(of: #"\A(finance|price-history)-[0-9]+-[0-9A-F-]{36}\.json\z"#, options: .regularExpression) != nil
  }

  func backups() throws -> [String] {
    guard isDirectory(directory), isDirectory(archive) else { return [] }
    return try fm.contentsOfDirectory(atPath: archive.path).filter(validName).sorted(by: >)
  }

  private func details(_ data: Data, prices: Bool) throws -> ObjectMap {
    if prices {
      let history = try FinanceFile.decode(PriceBook.History.self, from: data)
      let catalog = try PriceBook.Catalog(history: history)
      let changes = history.revisions.reduce(0) { $0 + ($1.rates?.count ?? 0) + ($1.unpriced?.count ?? 0) + ($1.reset?.count ?? 0) }
      let description = "\(catalog.versions.count) dated revisions · \(changes) model changes"
      return ["revisions": catalog.versions.count, "lastEffective": history.revisions.last?.effective as Any? ?? NSNull(),
              "summary": description]
    }
    let settings = try FinanceFile.decode(FinanceSettings.self, from: data)
    try settings.validate()
    var summary = ["\(settings.plans?.count ?? 0) plans", "\(settings.bills?.count ?? 0) bills",
                   "\(settings.budgets?.count ?? 0) budgets", "\(settings.allocations?.count ?? 0) allocations"]
    if let budget = settings.budgets?.first(where: { $0.basis == "api" && $0.project == nil }) {
      summary.append("API limit " + (Double(budget.limitCents) / 100).formatted() + " USD")
    }
    if let rate = settings.local?.usdPerKWh { summary.append(rate.formatted() + " USD/kWh") }
    if let item = settings.local?.hardware {
      summary.append("Hardware " + (Double(item.purchaseCents) / 100).formatted() + " USD over " +
                     String(item.months) + " months from " + item.from + " at " + (item.allocationPct ?? 100).formatted() + "%")
    }
    return ["summary":summary.joined(separator:" · "),
            "allocations": settings.allocations?.count ?? 0, "plans": settings.plans?.count ?? 0,
            "bills": settings.bills?.count ?? 0, "budgets": settings.budgets?.count ?? 0,
            "electricity": settings.local?.usdPerKWh != nil, "hardware": settings.local?.hardware != nil]
  }

  func inspect(numericInputs:Bool = false) throws -> ObjectMap {
    let current = try FinanceSettings.load(url: preferences)
    let catalog = try PriceBook.Catalog.load(prices: directory.appendingPathComponent("prices.json"), history: history)
    var result = try details(JSONEncoder().encode(current), prices: false)
    result["schema"] = 1
    result["versions"] = catalog.versions
    result["settings"] = "~/.agentmeter/finance.json"
    result["history"] = "~/.agentmeter/price-history.json"
    result["valid"] = true
    // Use the same validated document as the summary. Never parse a localized
    // label or reopen the file between observing a flag and its numeric value.
    if numericInputs {
      result["usdPerKWh"] = current.local?.usdPerKWh as Any? ?? NSNull()
      if let hardware = current.local?.hardware {
        result["hardwareEstimate"] = ["purchaseCents":hardware.purchaseCents,"months":hardware.months,
          "from":hardware.from,"allocationPct":hardware.allocationPct ?? 100] as ObjectMap
      } else { result["hardwareEstimate"] = NSNull() }
      if let limit = current.budgets?.first(where: { $0.basis == "api" && $0.project == nil }) {
        result["apiBudget"] = ["limitCents":limit.limitCents,"warnPct":limit.warnPct ?? 80] as ObjectMap
      } else { result["apiBudget"] = NSNull() }
    }
    return result
  }

  enum RestorePhase { case review, backedUp(String), verified(String) }
  typealias RestoreReview = (RestorePhase,Data?,Data) throws -> Void

  func restore(_ name: String, apply: Bool, revision: String?, now: Int,
               review:RestoreReview = { _,_,_ in }) throws -> ObjectMap {
    guard validName(name), isDirectory(directory), isDirectory(archive) else {
      throw EngineFailure("Choose a backup from finance backups.")
    }
    let source = archive.appendingPathComponent(name)
    // Read the selected file inside the same transaction as the destination.
    return try change(prices:name.hasPrefix("price-history-"),apply:apply,revision:revision,now:now,
                      restoreReview:review) { _,_ in
      guard let data = try FinanceFile.data(source) else { throw EngineFailure("Select a readable local .json file up to 1 MiB.") }
      return data
    }
  }

  func configure(source: URL, prices: Bool, apply: Bool, revision: String?, now: Int) throws -> ObjectMap {
    guard source.isFileURL, !source.path.utf8.contains(0), source.pathExtension.lowercased() == "json",
          let candidate = try FinanceFile.data(source) else {
      throw EngineFailure("Select a readable local .json file up to 1 MiB.")
    }
    return try change(prices: prices, apply: apply, revision: revision, now: now) { _,_ in candidate }
  }

  /// Simple edits preserve plan periods, entered bills, custom warning levels
  /// and all unrelated settings. Callers can preview before applying.
  func adjust(_ fields: [String: String], apply: Bool, revision: String?, now: Int,
              restoredWarning:Double? = nil,
              review:((Data?,FinanceSettings,FinanceSettings) throws -> Void)? = nil) throws -> ObjectMap {
    func cents(_ value: String) throws -> Int {
      guard value.range(of: #"\A[0-9]{1,10}(?:\.[0-9]{1,2})?\z"#, options: .regularExpression) != nil,
            let amount = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")) else {
        throw EngineFailure("Use a nonnegative USD amount with at most two decimal places.")
      }
      return NSDecimalNumber(decimal: amount * 100).intValue
    }
    guard !fields.isEmpty, fields["--hardware-usd"] != nil || ["--months","--from","--share"].allSatisfy({ fields[$0] == nil })
    else { throw EngineFailure(FinanceCommand.help) }
    return try change(prices: false, apply: apply, revision: revision, now: now) { original,exists in
      var settings = try FinanceFile.decode(FinanceSettings.self, from: original)
      let before = settings
      if let budget = fields["--api-budget"] {
        var limits = settings.budgets ?? []
        let index = limits.firstIndex { $0.basis == "api" && $0.project == nil }
        let prior = index.map { limits.remove(at: $0) }
        if budget != "off" {
          limits.insert(.init(basis:"api",limitCents:try cents(budget),warnPct:prior?.warnPct ?? restoredWarning),
                        at:index ?? limits.count)
        }
        settings.budgets = limits
      }
      if let rate = fields["--kwh-usd"] {
        if rate == "off" {
          settings.local?.usdPerKWh = nil
          if let local = settings.local, local.kWhByMonth == nil, local.hardware == nil,
             local.alternatives == nil { settings.local = nil }
        } else {
          guard let value = Double(rate), value.isFinite else { throw EngineFailure("Expected USD per kWh.") }
          if settings.local == nil { settings.local = FinanceSettings.Local() }
          settings.local?.usdPerKWh = value
        }
      }
      if fields["--hardware-usd"] == "off" {
        guard ["--months","--from","--share"].allSatisfy({ fields[$0] == nil }) else {
          throw EngineFailure(FinanceCommand.help)
        }
        settings.local?.hardware = nil
        if let local = settings.local, local.kWhByMonth == nil, local.usdPerKWh == nil,
           local.alternatives == nil { settings.local = nil }
      } else if let price = fields["--hardware-usd"] {
        guard let start = fields["--from"], let life = Int(fields["--months"] ?? ""),
              let share = Double(fields["--share"] ?? "100"), share.isFinite else {
          throw EngineFailure("Set hardware life in months, start month, and optional allocation percentage.")
        }
        if settings.local == nil { settings.local = FinanceSettings.Local() }
        settings.local?.hardware = .init(purchaseCents: try cents(price), months: life, from: start, allocationPct: share)
      }
      try settings.validate()
      if let review {
        try before.validate()
        // On apply this runs under the same lease as the backup and write.
        try review(exists ? original : nil,before,settings)
      }
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
      let data = try encoder.encode(settings)
      if data.count <= FinanceFile.maxBytes { return data }
      // Preserve a valid dense allocation map when only indentation makes
      // the normal formatted result exceed the existing file size limit.
      encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
      return try encoder.encode(settings)
    }
  }

  private func change(prices: Bool, apply: Bool, revision: String?, now: Int,
                      restoreReview:RestoreReview = { _,_,_ in },
                      candidateFor: (Data,Bool) throws -> Data) throws -> ObjectMap {
    let destination = prices ? history : preferences
    let missing = Data((prices ? #"{"schema":1,"revisions":[]}"# : #"{"schema":1}"#).utf8)
    func transact() throws -> ObjectMap {
      let current = try FinanceFile.data(destination)
      let original = current ?? missing
      let previous = (try? details(original, prices: prices)) ?? ["summary": "Invalid existing configuration"]
      let candidate = try candidateFor(original,current != nil)
      let proposed = try details(candidate, prices: prices)
      try restoreReview(.review,current,candidate)
      // A stale-preview detector only. Authorization always requires --apply.
      let tag = [original, candidate].map { String(UInt(bitPattern: LogReader.fingerprint($0)), radix: 16) }
        .joined(separator: "-")
      guard revision == nil || revision == tag else {
        throw EngineFailure("The settings or source file changed. Preview the change again.", 2)
      }
      var result: ObjectMap = [
        "target": destination.lastPathComponent, "revision": tag, "applied": false,
        "previous": previous, "proposed": proposed, "changed": candidate != current, "restart": prices
      ]
      guard apply, current != candidate else { return result }
      try fm.createDirectory(at: archive, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      guard isDirectory(archive) else { throw EngineFailure("The finance backup directory is unavailable.", 2) }
      let name = destination.deletingPathExtension().lastPathComponent + "-" + String(now) + "-" + UUID().uuidString + ".json"
      let backup = archive.appendingPathComponent(name)
      try FinanceFile.write(original, to: backup, backup: true)
      guard try FinanceFile.data(backup) == original, try FinanceFile.data(destination) == current else {
        throw EngineFailure("Unable to verify the backup or settings changed. Preview again.", 2)
      }
      try restoreReview(.backedUp(name),current,candidate)
      try FinanceFile.write(candidate, to: destination)
      guard try FinanceFile.data(destination) == candidate else {
        throw EngineFailure("Unable to verify saved settings. Check finance backups.", 2)
      }
      try restoreReview(.verified(name),current,candidate)
      result["applied"] = true
      result["backup"] = name
      return result
    }
    guard apply else { return try transact() }
    try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard isDirectory(directory) else { throw EngineFailure("A local settings directory is required.", 2) }
    return try IndexLease.withLock(destination, transact)
  }
}
