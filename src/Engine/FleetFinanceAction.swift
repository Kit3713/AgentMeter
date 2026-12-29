import Foundation

/// Managed settings expose the one selected scalar, never a settings document.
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

    static func parse(_ raw:String) -> Budget? {
      guard raw.utf8.count <= 48 else { return nil }
      let parts = raw.split(separator:"@",omittingEmptySubsequences:false)
      guard (1...2).contains(parts.count),
            parts[0].range(of:#"\A(?:0|[1-9][0-9]{0,9})(?:\.[0-9]{1,2})?\z"#,options:.regularExpression) != nil
      else { return nil }
      let amount = parts[0].split(separator:".")
      guard let dollars = Int(amount[0]) else { return nil }
      let fraction = amount.count > 1 ? String(amount[1]) : ""
      let cents = dollars*100 + (Int(fraction + String(repeating:"0",count:2-fraction.count)) ?? 0)
      guard (1...100_000_000_000).contains(cents) else { return nil }
      if parts.count == 1 { return Budget(cents:cents,warning:nil) }
      // An inverse can recreate a removed custom warning. Accept exactly one
      // canonical representation, with no flags or unvalidated suffixes.
      guard let pct = rate(String(parts[1]),upper:100), pct > 0 else { return nil }
      let result = Budget(cents:cents,warning:pct)
      return result.value == raw ? result : nil
    }
  }

  static func valid(_ change:FleetChange) -> Bool {
    switch change.operation {
    case .apiBudget:
      guard let raw = change.value else { return false }
      return raw == "off" || Budget.parse(raw) != nil
    case .powerRate:
      guard let raw = change.value else { return false }
      return raw == "off" || rate(raw,upper:10_000) != nil
    case .updateIndex,.backupIndex,.pollIncidents: return change.value == nil
    default: return false
    }
  }

  private static func value(_ settings:FinanceSettings, for op:Operation) -> String {
    if op == .powerRate { return settings.local?.usdPerKWh.map(number) ?? "off" }
    guard let entry = settings.budgets?.first(where:{ $0.basis == "api" && $0.project == nil }) else { return "off" }
    return Budget(cents:entry.limitCents,warning:entry.warnPct).value
  }

  // Validate the transition locally on both ends without reading controller
  // settings. Numeric-only budget changes preserve a target's custom warning.
  private static func next(_ change:FleetChange, before:String) -> String? {
    guard let raw = change.value else { return nil }
    switch change.operation {
    case .apiBudget:
      let previous = Budget.parse(before)
      guard before == "off" || previous?.value == before else { return nil }
      if raw == "off" { return "off" }
      guard let desired = Budget.parse(raw),
            previous == nil || desired.warning == nil || desired.warning == previous?.warning else { return nil }
      return Budget(cents:desired.cents,warning:previous?.warning ?? desired.warning).value
    case .powerRate:
      guard before == "off" || rate(before,upper:10_000).map(number) == before else { return nil }
      return raw == "off" ? raw : rate(raw,upper:10_000).map(number)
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
    guard let raw = change.value else { throw FleetOperator.denied }
    let op = change.operation
    let budget = op == .apiBudget ? Budget.parse(raw) : nil
    let fields = op == .apiBudget ? ["--api-budget":budget?.money ?? "off"] : ["--kwh-usd":raw]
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

  private static func action(_ op:Operation) -> FleetEffect? {
    switch op {
    case .updateIndex: return FleetEffect(before:"Ready",after:"One local import with a 1 s work budget")
    case .pollIncidents: return FleetEffect(before:"Ready",after:"One local poll with a 1 h cooldown")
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
      if let effect = action(change.operation) { return effect }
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
    if let once = action(change.operation) { return effect == once }
    return effect.financeRevision.map(FleetID.valid) == true &&
      effect.recovery == FleetChange(operation:change.operation,value:effect.before) &&
      next(change,before:effect.before) == effect.after
  }

  static func commit(_ ticket:FleetTicket,now:Int) throws {
    guard (1...4_102_444_800).contains(now), ticket.valid, ticket.phase == .executing, ticket.instance == nil,
          ticket.issued <= now+10, now < ticket.expires, validate(ticket.effect,for:ticket.change)
    else { throw FleetOperator.changed }
    do {
      switch ticket.change.operation {
      case .apiBudget,.powerRate:
        _ = try setting(ticket.change,expected:ticket.effect,now:now)
      case .updateIndex:
        guard ticket.expires-now > 2 else { throw Rejection.changed }
        let result = try IndexCommand.run(["update","--budget-ms","1000"],now:now)
        guard result["action"] as? String == "update", result["busy"] as? Bool == false else { throw unavailable }
      case .backupIndex:
        guard ticket.expires-now > 10 else { throw Rejection.changed }
        _ = try backup(expected:ticket.effect)
      case .pollIncidents:
        guard ticket.expires-now > 2 else { throw Rejection.changed }
        let result = try DiagnosticsCommand.run(["poll"],now:now)
        guard result["mode"] as? String == "poll", result["fleet"] as? Bool == false else { throw unavailable }
      default: throw FleetOperator.denied
      }
    } catch is Rejection { throw FleetOperator.changed }
    catch { throw unavailable }
  }
}
