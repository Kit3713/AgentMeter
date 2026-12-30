import Foundation

/// Managed settings expose the selected numeric inputs, never a settings document.
/// All file operations run through the target's ordinary local commands.
enum FleetFinanceAction {
  typealias Operation = FleetChange.Operation
  private static let unavailable = EngineFailure("The target could not verify its local finance or history data.",2)
  private enum Rejection:Error { case changed, unchanged }

  private static func number(_ n:Double) -> String {
    n.rounded() == n ? String(Int(n)) : String(n)
  }

  // Accept ordinary decimals. The exact round-trip spelling of a very small
  // existing rate is also valid, so recovery never rounds away a local value.
  private static func rate(_ raw:String, upper:Double) -> Double? {
    guard raw.utf8.count <= 32, let value = Double(raw), value.isFinite,
          (0...upper).contains(value) else { return nil }
    if raw == number(value) { return value }
    let locale = Locale(identifier:"en_US_POSIX")
    guard raw.range(of:#"\A(?:0|[1-9][0-9]{0,4})(?:\.[0-9]{1,17})?\z"#,options:.regularExpression) != nil,
          let entered = Decimal(string:raw,locale:locale),
          Decimal(string:number(value),locale:locale) == entered else { return nil }
    return value
  }

  private struct Budget {
    let cents:Int
    let warning:Double?
    var money:String { "\(cents/100)." + (cents%100 < 10 ? "0" : "") + String(cents%100) }
    var value:String { money + (warning.map { "@"+number($0) } ?? "") }

    static func parse(_ raw:String, zero:Bool = false) -> Budget? {
      guard raw.utf8.count <= 48 else { return nil }
      let parts = raw.split(separator:"@",omittingEmptySubsequences:false)
      guard (1...2).contains(parts.count),
            parts[0].range(of:#"\A(?:0|[1-9][0-9]{0,9})(?:\.[0-9]{1,2})?\z"#,options:.regularExpression) != nil
      else { return nil }
      let amount = parts[0].split(separator:".")
      guard let dollars = Int(amount[0]) else { return nil }
      let fraction = amount.count > 1 ? String(amount[1]) : ""
      let cents = dollars*100 + (Int(fraction + String(repeating:"0",count:2-fraction.count)) ?? 0)
      guard ((zero ? 0 : 1)...100_000_000_000).contains(cents) else { return nil }
      if parts.count == 1 { return Budget(cents:cents,warning:nil) }
      // An inverse can recreate a removed custom warning. Accept exactly one
      // canonical representation, with no flags or unvalidated suffixes.
      guard let pct = rate(String(parts[1]),upper:100), pct > 0 else { return nil }
      let result = Budget(cents:cents,warning:pct)
      return result.value == raw ? result : nil
    }
  }

  private static func hardware(_ value:String) -> FinanceSettings.Hardware? {
    guard value.utf8.count <= 80 else { return nil }
    let fields = value.split(separator:"/",omittingEmptySubsequences:false).map(String.init)
    guard (3...4).contains(fields.count), let amount = Budget.parse(fields[0],zero:true), amount.warning == nil,
          let months = Int(fields[1]), String(months) == fields[1], (1...600).contains(months),
          FinanceFile.month(fields[2]), let share = rate(fields.count == 4 ? fields[3] : "100",upper:100)
    else { return nil }
    return .init(purchaseCents:amount.cents,months:months,from:fields[2],allocationPct:share)
  }

  private static func hardwareValue(_ item:FinanceSettings.Hardware) -> String {
    [Budget(cents:item.purchaseCents,warning:nil).money,String(item.months),item.from,
     number(item.allocationPct ?? 100)].joined(separator:"/")
  }

  private static func calibration(_ raw:String) -> String? {
    if raw == "off" { return raw }
    guard raw.utf8.count <= 35 else { return nil }
    let parts = raw.split(separator:"/",omittingEmptySubsequences:false)
    guard parts.count == 2, let idle = FinanceSettings.Local.limit(String(parts[0])),
          let load = FinanceSettings.Local.limit(String(parts[1])),
          FinanceSettings.Local.validCalibration(idle,load) else { return nil }
    return [idle,load].map(FinanceSettings.Local.limitText).joined(separator:"/")
  }

  static func calibrationLabel(_ raw:String) -> String {
    guard let value = calibration(raw), value != "off" else { return "Off" }
    let parts = value.components(separatedBy:"/")
    return parts[0] + " W idle, " + parts[1] + " W full CPU"
  }

  static func hardwareLabel(_ value:String) -> String {
    guard let item = hardware(value) else { return "Off" }
    return "USD " + Budget(cents:item.purchaseCents,warning:nil).money +
      " over \(item.months) months from \(item.from) at \(number(item.allocationPct ?? 100))%"
  }

  private static func importBudget(_ raw:String?) -> Int? {
    guard let raw else { return 1000 }
    guard let n = Int(raw), String(n) == raw, (1...30_000).contains(n) else { return nil }
    return n
  }

  /// The Fleet value is a single duration. Resolve the default and range
  /// with the local parser. Poll options have no wall-clock dependency.
  private static func poll(_ raw:String?) -> (args:[String],seconds:Int)? {
    guard (raw?.utf8.count ?? 0) <= 5 else { return nil }
    let args = ["poll"] + (raw.map { ["--cooldown",$0] } ?? [])
    guard let options = try? IncidentOptions(args,now:1),
          raw == nil || raw == String(options.cooldown) else { return nil }
    return (args,options.cooldown)
  }

  static func valid(_ change:FleetChange) -> Bool {
    switch change.operation {
    case .apiBudget,.electricityBudget,.localBudget:
      guard let raw = change.value else { return false }
      return raw == "off" || Budget.parse(raw) != nil
    case .kWhBudget:
      guard let raw = change.value else { return false }
      return raw == "off" || FinanceSettings.Local.limit(raw) != nil
    case .powerCalibration: return change.value.flatMap(calibration) != nil
    case .powerRate:
      guard let raw = change.value else { return false }
      return raw == "off" || rate(raw,upper:10_000) != nil
    case .hardwareCost:
      guard let raw = change.value else { return false }
      return raw == "off" || hardware(raw) != nil
    case .pollIncidents: return poll(change.value) != nil
    case .updateIndex: return importBudget(change.value) != nil
    case .backupIndex: return change.value == nil
    default: return false
    }
  }

  private static func budgetBasis(_ op:Operation) -> String? {
    switch op {
    case .apiBudget: return "api"
    case .electricityBudget: return "electricity"
    case .localBudget: return "local"
    default: return nil
    }
  }

  private static func value(_ settings:FinanceSettings, for op:Operation) -> String {
    if op == .powerCalibration {
      guard let idle = settings.local?.idleWatts, let load = settings.local?.loadWatts else { return "off" }
      return [idle,load].map(FinanceSettings.Local.limitText).joined(separator:"/")
    }
    if op == .powerRate { return settings.local?.usdPerKWh.map(number) ?? "off" }
    if op == .hardwareCost { return settings.local?.hardware.map(hardwareValue) ?? "off" }
    if op == .kWhBudget { return settings.local?.monthlyKWhBudget.map(FinanceSettings.Local.limitText) ?? "off" }
    guard let basis = budgetBasis(op),
          let entry = settings.budgets?.first(where:{ $0.basis == basis && $0.project == nil }) else { return "off" }
    return Budget(cents:entry.limitCents,warning:entry.warnPct).value
  }

  // Validate the transition locally on both ends without reading controller
  // settings. Numeric-only budget changes preserve a target's custom warning.
  private static func next(_ change:FleetChange, before:String) -> String? {
    guard let raw = change.value else { return nil }
    switch change.operation {
    case .apiBudget,.electricityBudget,.localBudget:
      let previous = Budget.parse(before)
      guard before == "off" || previous?.value == before else { return nil }
      if raw == "off" { return "off" }
      guard let desired = Budget.parse(raw),
            previous == nil || desired.warning == nil || desired.warning == previous?.warning else { return nil }
      return Budget(cents:desired.cents,warning:previous?.warning ?? desired.warning).value
    case .kWhBudget:
      guard before == "off" || FinanceSettings.Local.limit(before).map(FinanceSettings.Local.limitText) == before
      else { return nil }
      return raw == "off" ? raw : FinanceSettings.Local.limit(raw).map(FinanceSettings.Local.limitText)
    case .powerCalibration: return calibration(before) == before ? calibration(raw) : nil
    case .powerRate:
      guard before == "off" || rate(before,upper:10_000).map(number) == before else { return nil }
      return raw == "off" ? raw : rate(raw,upper:10_000).map(number)
    case .hardwareCost:
      guard before == "off" || hardware(before).map(hardwareValue) == before else { return nil }
      return raw == "off" ? raw : hardware(raw).map(hardwareValue)
    default: return nil
    }
  }

  private static func revision(_ data:Data?, op:Operation) throws -> String {
    var input = Array("AgentMeter/Fleet/v1/finance/\(op.rawValue)/".utf8)
    input.append(data == nil ? 0 : 1)
    if let data { input.append(contentsOf:data) }
    let digest = try FleetPrivacy.mac(key:FleetPrivacy.localKey(),input:input)
    let hex = Array("0123456789abcdef".utf8)
    return String(decoding:digest.prefix(16).flatMap { [hex[Int($0>>4)],hex[Int($0&15)]] },as:UTF8.self)
  }

  // The same callback creates a preview and checks a committed edit. Apply
  // reaches it under FinanceStore's local writer lease, before any backup.
  private static func setting(_ change:FleetChange, expected:FleetEffect?, now:Int) throws -> FleetEffect {
    guard change.operation.scope == .costControl, let raw = change.value else { throw FleetOperator.denied }
    let op = change.operation
    let budget = budgetBasis(op) != nil ? Budget.parse(raw) : nil
    let fields:[String:String]
    if op == .hardwareCost {
      if raw == "off" { fields = ["--hardware-usd":"off"] }
      else {
        guard let item = hardware(raw) else { throw FleetOperator.denied }
        fields = ["--hardware-usd":Budget(cents:item.purchaseCents,warning:nil).money,
                  "--months":String(item.months),"--from":item.from,"--share":number(item.allocationPct ?? 100)]
      }
    } else if op == .powerCalibration {
      guard let pair = calibration(raw) else { throw FleetOperator.denied }
      let values = pair.components(separatedBy:"/")
      fields = ["--idle-watts":values[0],"--load-watts":values.last ?? "off"]
    } else if let basis = budgetBasis(op) {
      fields = ["--\(basis)-budget":budget?.money ?? "off"]
    } else if op == .kWhBudget { fields = ["--kwh-budget":raw] }
    else if op == .powerRate { fields = ["--kwh-usd":raw] }
    else { throw FleetOperator.denied }
    let store = FinanceStore()
    // Do not follow a redirected account settings directory for a Fleet edit.
    if (try? fm.destinationOfSymbolicLink(atPath:store.preferences.path)) != nil { throw unavailable }
    if fm.fileExists(atPath:store.directory.path) {
      guard try fm.attributesOfItem(atPath:store.directory.path)[.type] as? FileAttributeType == .typeDirectory
      else { throw unavailable }
    }
    var effect:FleetEffect?
    let result = try store.adjust(fields,apply:expected != nil,revision:nil,now:now,
                                  restoredWarning:budget?.warning) { original,prior,candidate in
      let before = value(prior,for:op), after = value(candidate,for:op)
      guard before != after else { throw Rejection.unchanged }
      guard next(change,before:before) == after else { throw Rejection.changed }
      let revision = try revision(original,op:op)
      let proposed = FleetEffect(before:before,after:after,recovery:FleetChange(operation:op,value:before),
                                 financeRevision:revision)
      guard expected == nil || expected == proposed else { throw Rejection.changed }
      effect = proposed
    }
    guard let effect, expected == nil || result["applied"] as? Bool == true else { throw Rejection.changed }
    // FinanceStore verifies the saved bytes before releasing its lease.
    return effect
  }

  private static func action(_ change:FleetChange) -> FleetEffect? {
    switch change.operation {
    case .updateIndex:
      guard let ms = importBudget(change.value) else { return nil }
      let duration = ms == 1000 ? "1 s" : "\(ms) ms"
      return FleetEffect(before:"Ready",after:"One local import with a \(duration) work budget")
    case .pollIncidents:
      guard let options = poll(change.value) else { return nil }
      let interval = options.seconds == 3600 ? "1 h" : "\(options.seconds) s"
      return FleetEffect(before:"Ready",after:"One local poll with a \(interval) cooldown")
    default: return nil
    }
  }

  private static func backupEffect(_ size:Int) -> FleetEffect {
    FleetEffect(before:"\(size) MiB index (rounded up)",after:"One verified local archive backup")
  }

  /// Account for committed WAL pages. The approved size and the online
  /// backup refer to one SQLite read snapshot, even if a collector is active.
  private static func backup(expected:FleetEffect?) throws -> FleetEffect {
    let db = try IndexDatabase(url:Archive.file)
    return try db.withSnapshot {
      guard try IndexSchema.inspect(db) != nil,
            let pages = try db.scalar("PRAGMA page_count"), (1...4_294_967_294).contains(pages),
            let size = try db.scalar("PRAGMA page_size"), (512...65_536).contains(size) else { throw unavailable }
      let effect = backupEffect(1 + (pages * size - 1) / 1_048_576)
      if let expected {
        guard expected == effect else { throw Rejection.changed }
        _ = try IndexBackup.capture(db,kind:"manual")
      }
      return effect
    }
  }

  static func preview(_ change:FleetChange,now:Int) throws -> FleetEffect {
    guard valid(change), (1...4_102_444_800).contains(now) else { throw FleetOperator.denied }
    do {
      if change.operation == .backupIndex { return try backup(expected:nil) }
      if let effect = action(change) { return effect }
      return try setting(change,expected:nil,now:now)
    } catch Rejection.unchanged { throw EngineFailure("No change is necessary.",2) }
    catch Rejection.changed { throw FleetOperator.changed }
    catch { throw unavailable }
  }

  static func validate(_ effect:FleetEffect,for change:FleetChange) -> Bool {
    guard valid(change), effect.runtime == nil, effect.before != effect.after else { return false }
    if change.operation == .backupIndex {
      guard effect.before.utf8.count <= 48, let value = effect.before.split(separator:" ").first,
            let size = Int(value), (1...268_435_456).contains(size) else { return false }
      return backupEffect(size) == effect
    }
    if let once = action(change) { return effect == once }
    return effect.financeRevision.map(FleetID.valid) == true &&
      effect.recovery == FleetChange(operation:change.operation,value:effect.before) &&
      next(change,before:effect.before) == effect.after
  }

  static func commit(_ ticket:FleetTicket,now:Int,includingCosts:Bool = false) throws {
    guard (1...4_102_444_800).contains(now), ticket.valid, ticket.phase == .executing, ticket.instance == nil,
          ticket.issued <= now+10, now < ticket.expires, validate(ticket.effect,for:ticket.change)
    else { throw FleetOperator.changed }
    do {
      switch ticket.change.operation {
      case .apiBudget,.powerRate,.hardwareCost,.kWhBudget,.electricityBudget,.localBudget,.powerCalibration:
        _ = try setting(ticket.change,expected:ticket.effect,now:now)
      case .updateIndex:
        guard let ms = importBudget(ticket.change.value), ticket.expires-now > (ms+999)/1000 + 1 else {
          throw Rejection.changed
        }
        let result = try IndexCommand.run(["update","--budget-ms",String(ms)],now:now)
        guard result["action"] as? String == "update", result["busy"] as? Bool == false else { throw unavailable }
      case .backupIndex:
        guard ticket.expires-now > 10 else { throw Rejection.changed }
        _ = try backup(expected:ticket.effect)
      case .pollIncidents:
        guard ticket.expires-now > 2, let options = poll(ticket.change.value) else { throw Rejection.changed }
        // A poll consumes local notices. Its findings, amounts and counts
        // stay on the reporter. Inspecting them is a separate scoped read.
        let result = try DiagnosticsCommand.run(options.args,now:now,excludingCosts:!includingCosts)
        guard result["mode"] as? String == "poll", result["fleet"] as? Bool == false else { throw unavailable }
      default: throw FleetOperator.denied
      }
    } catch is Rejection { throw FleetOperator.changed }
    catch { throw unavailable }
  }
}
