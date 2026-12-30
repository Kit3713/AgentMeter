import Foundation
import AgentMeterCore

extension FleetProjection {
  /// The controller can review the current numerical inputs before making
  /// changes. A separate reviewed operation owns all writes and recovery.
  func financeInputs(_ raw:ObjectMap) throws -> ObjectMap {
    var result = fields(raw,"usdPerKWh")
    if let rate = result["usdPerKWh"] as? NSNumber, !(0...10_000).contains(rate.doubleValue) {
      throw FleetTools.corrupt
    }
    if let hardware = raw["hardwareEstimate"] as? ObjectMap {
      var item = fields(hardware,"purchaseCents months allocationPct")
      guard let cents = item["purchaseCents"] as? Int, (0...100_000_000_000).contains(cents),
            let months = item["months"] as? Int, (1...600).contains(months),
            let stamp = hardware["from"] as? String, stamp.utf8.count == 7, FinanceFile.month(stamp),
            let share = item["allocationPct"] as? NSNumber, (0...100).contains(share.doubleValue),
            raw["hardware"] as? Bool == true else { throw FleetTools.corrupt }
      item["from"] = stamp
      result["hardwareEstimate"] = item
    } else if raw["hardwareEstimate"] is NSNull {
      guard raw["hardware"] as? Bool == false else { throw FleetTools.corrupt }
      result["hardwareEstimate"] = NSNull()
    }
    let keys = energyBudget ? ["apiBudget","localBudget","electricityBudget"] : ["apiBudget"]
    for key in keys {
      if raw[key] is NSNull { result[key] = NSNull(); continue }
      guard let budget = raw[key] as? ObjectMap else { continue }
      let item = fields(budget,"limitCents warnPct")
      guard let cents = item["limitCents"] as? Int, (1...100_000_000_000).contains(cents),
            let pct = item["warnPct"] as? NSNumber, pct.doubleValue > 0, pct.doubleValue <= 100 else {
        throw FleetTools.corrupt
      }
      result[key] = item
    }
    if energyBudget {
      if raw["idleWatts"] is NSNull, raw["loadWatts"] is NSNull {
        result["idleWatts"] = NSNull()
        result["loadWatts"] = NSNull()
      } else if raw["idleWatts"] != nil || raw["loadWatts"] != nil {
        guard let idle = QuotaPolicy.number(raw["idleWatts"]), let load = QuotaPolicy.number(raw["loadWatts"]),
              FinanceSettings.Local.validCalibration(idle.doubleValue,load.doubleValue) else { throw FleetTools.corrupt }
        result["idleWatts"] = idle
        result["loadWatts"] = load
      }
      if raw["monthlyKWhBudget"] is NSNull { result["monthlyKWhBudget"] = NSNull() }
      else if let value = raw["monthlyKWhBudget"] {
        guard let n = QuotaPolicy.number(value), FinanceSettings.Local.validLimit(n.doubleValue) else {
          throw FleetTools.corrupt
        }
        result["monthlyKWhBudget"] = n
      }
    }
    return result
  }

  // The host calendar defines the elapsed month and the prior complete days.
  // Only typed numeric evidence and known states may cross the cost grant.
  private func energyPlan(_ input:ObjectMap,finance:ObjectMap,source:String?) throws -> ObjectMap {
    var result = fields(input,"periodEnd elapsedPct usedKWh minimumKWh limitKWh rateDays rateSeconds rateKWhPerDay projectedKWh observedAt rateFrom rateUntil warnPct usedPct minimumPct sampledKWh sampledPct allowanceToDateKWh remainingKWh dailyAllowanceKWh exhaustsAt")
    let coverage = ["configured-month":"entered","recorded-requests":"recorded","partial-requests":"partial",
                    "modeled-runtime":"estimated","partial-runtime":"partial","unknown":"unknown"]
    guard let source, input["source"] as? String == source,
          input["coverage"] as? String == coverage[source],
          let state = allowed(input["state"],["off","unknown","reached","projected","near","partial","below"]),
          let rate = allowed(input["rateState"],["closed-month","meter-only","modeled","partial","unknown","insufficient-history","estimate","idle"]),
          let from = QuotaPolicy.number(finance["from"]) as? Int,
          let until = QuotaPolicy.number(finance["until"]) as? Int,
          let end = result["periodEnd"] as? Int, from >= 0, from < until, until <= end,
          end-from <= 32*86400, let days = result["rateDays"] as? Int, (0...14).contains(days),
          let seconds = result["rateSeconds"] as? Int, (0...15*86400).contains(seconds),
          let elapsed = (result["elapsedPct"] as? NSNumber)?.doubleValue, (0...100).contains(elapsed),
          result.values.allSatisfy({ (($0 as? NSNumber)?.doubleValue ?? 0) >= 0 }) else { throw FleetTools.corrupt }
    let used = (result["usedKWh"] as? NSNumber)?.doubleValue
    let local = finance["local"] as? ObjectMap
    let complete = ["configured-month","recorded-requests","modeled-runtime"].contains(source)
    guard (used != nil) == complete, used == QuotaPolicy.number(local?["kWh"])?.doubleValue,
          (source == "partial-requests") == (result["minimumKWh"] is NSNumber),
          (source == "recorded-requests" || source == "partial-requests") == (result["observedAt"] != nil),
          (rate == "closed-month") == (until == end) else { throw FleetTools.corrupt }
    if let limit = result["limitKWh"] as? NSNumber {
      guard FinanceSettings.Local.validLimit(limit.doubleValue), state != "off",
            (result["remainingKWh"] is NSNumber) == complete, (result["usedPct"] is NSNumber) == complete,
            (result["dailyAllowanceKWh"] is NSNumber) == (complete && until < end),
            (result["sampledKWh"] is NSNumber) == (source == "partial-runtime"),
            (result["sampledPct"] is NSNumber) == (source == "partial-runtime") else { throw FleetTools.corrupt }
    } else if state != "off" || result["remainingKWh"] != nil || result["sampledKWh"] != nil {
      throw FleetTools.corrupt
    }
    if days > 0 {
      guard source == "recorded-requests", let first = result["rateFrom"] as? Int,
            let last = result["rateUntil"] as? Int, from <= first, first < last,
            last <= until, last-first == seconds else { throw FleetTools.corrupt }
    } else if seconds != 0 || result["rateFrom"] != nil || result["rateUntil"] != nil { throw FleetTools.corrupt }
    let estimated = rate == "estimate" || rate == "idle"
    guard !estimated || (days >= 3 && until < end && source == "recorded-requests"),
          (state == "projected") == (result["exhaustsAt"] != nil),
          estimated == (result["rateKWhPerDay"] is NSNumber),
          estimated == (result["projectedKWh"] is NSNumber) else { throw FleetTools.corrupt }
    if let at = result["observedAt"] {
      guard let t = at as? Int, (from..<until).contains(t) else { throw FleetTools.corrupt }
    }
    if let at = result["exhaustsAt"] {
      guard state == "projected", estimated, let t = at as? Int, t > until, t <= end else { throw FleetTools.corrupt }
    }
    result["coverage"] = coverage[source]
    result["source"] = source
    result["state"] = state
    result["rateState"] = rate
    return result
  }

  /// Preserve the local report's distinct quantities. A budget can be at
  /// its limit even when energy coverage establishes only a lower bound.
  func finance(_ raw:ObjectMap) throws -> ObjectMap {
    var result = ObjectMap()
    if let forecast = raw["forecast"] as? ObjectMap {
      var entry = fields(forecast,"days sampleSeconds projectedUSD from until through")
      entry["state"] = allowed(forecast["state"],["estimate","closed-month","incomplete-history",
                                                 "incomplete-pricing","insufficient-history"])
      result["forecast"] = entry
    }
    if let local = raw["local"] as? ObjectMap {
      var energy = fields(local,"records tokens energyRecords energyObservations recordedWh kWh usdPerKWh electricityUSD amortizationUSD operatingUSD minimumOperatingUSD incompleteHistory")
      var sources:Set<String> = ["configured-month","recorded-requests","partial-requests","unknown"]
      if energyBudget { sources.formUnion(["modeled-runtime","partial-runtime"]) }
      energy["energySource"] = allowed(local["energySource"],sources)
      if energyBudget, let plan = local["energyBudget"] as? ObjectMap {
        energy["energyBudget"] = try energyPlan(plan,finance:raw,source:energy["energySource"] as? String)
        if local["modeledWh"] != nil {
          let sample = fields(local,"modeledWh modeledSeconds modeledAt modeledCoveragePct modeledElectricityUSD")
          guard let source = local["modeledSource"] as? String, PowerSample.Source(rawValue:source) != nil,
                let partial = local["modeledPartial"] as? NSNumber, isBoolean(partial),
                let from = raw["from"] as? Int, let until = raw["until"] as? Int,
                let at = sample["modeledAt"] as? Int, (from..<until).contains(at),
                let wh = (sample["modeledWh"] as? NSNumber)?.doubleValue, wh >= 0,
                let seconds = (sample["modeledSeconds"] as? NSNumber)?.doubleValue,
                seconds > 0, seconds <= Double(until-from)+0.001,
                wh <= PowerSample.maximum*seconds/3600+0.000001,
                let pct = (sample["modeledCoveragePct"] as? NSNumber)?.doubleValue,
                abs(pct-min(100,100*seconds/Double(until-from))) < 0.000001,
                partial.boolValue || Double(until-from)-seconds <= 0.001 else { throw FleetTools.corrupt }
          energy.merge(sample) { _,new in new }
          energy["modeledSource"] = source
          energy["modeledPartial"] = partial
        }
        if let origin = energy["energySource"] as? String, ["modeled-runtime","partial-runtime"].contains(origin) {
          guard energy["modeledPartial"] as? Bool == (origin == "partial-runtime"),
                (energy["kWh"] is NSNumber) == (origin == "modeled-runtime") else { throw FleetTools.corrupt }
        }
      }
      if query.details, let options = local["alternatives"] as? [ObjectMap] {
        energy["alternatives"] = try options.prefix(query.limit).map { source -> ObjectMap in
          var item = fields(source,Self.costs+" differenceUSD")
          item["basis"] = allowed(source["basis"],["effective-catalog","built-in-list"])
          item["model"] = try secret(source["model"],section:"model")
          return item
        }
        if options.count > query.limit { result["truncated"] = true }
      }
      result["local"] = energy
    }
    if query.planWindows {
      guard let subscriptions = raw["subscriptions"] as? ObjectMap, subscriptions["plans"] is [ObjectMap],
            let month = raw["month"] as? String, FinanceFile.month(month),
            query.month.map({ $0 == month }) != false else { throw FleetTools.corrupt }
    }
    if let subscriptions = raw["subscriptions"] as? ObjectMap {
      var fees = fields(subscriptions,"monthlyUSD")
      if query.details || query.planWindows, let plans = subscriptions["plans"] as? [ObjectMap] {
        var seen = Set<String>()
        fees["plans"] = try plans.prefix(query.limit).map { source -> ObjectMap in
          var item = fields(source,"accounts availableAccounts monthlyUSD records tokens pricedRecords estimatedUSD usdPerRecord usdPerMillionTokens")
          item["id"] = try secret(source["id"],section:"plan")
          if query.planWindows {
            guard let id = item["id"] as? String, seen.insert(id).inserted,
                  let at = QuotaPolicy.number(raw["asOf"]) as? Int,
                  let until = QuotaPolicy.number(raw["until"]) as? Int,
                  (1...4_102_444_800).contains(at), until > 0, until <= at+1 else { throw FleetTools.corrupt }
            item["windows"] = try FleetPlanWindows.project(source["windows"],at:at,historical:until <= at,
              includePace:quotaPace,accounts:item["accounts"] as? Int)
          }
          return item
        }
        if plans.count > query.limit { result["truncated"] = true }
      }
      result["subscriptions"] = fees
    }
    if let all = raw["budgets"] as? [ObjectMap] {
      let budgets = energyBudget ? all : all.filter { $0["basis"] as? String != "electricity" }
      let projected = try budgets.prefix(query.limit).map { source -> ObjectMap in
        var item = fields(source,"limitUSD warnPct usedUSD usedPct unpricedRecords projectedUSD minimumUSD minimumPct")
        item["state"] = allowed(source["state"],["unknown","reached","projected","near","partial","below"])
        item["basis"] = allowed(source["basis"],["api","subscriptions","billing","local","electricity"])
        if energyBudget, let basis = item["basis"] as? String, ["electricity","local"].contains(basis) {
          let more = fields(source,"remainingUSD allowanceToDateUSD dailyAllowanceUSD exhaustsAt")
          guard more.values.allSatisfy({ (($0 as? NSNumber)?.doubleValue ?? 0) >= 0 }) else { throw FleetTools.corrupt }
          if let value = more["exhaustsAt"] {
            guard let when = value as? Int, let start = raw["until"] as? Int,
                  let plan = (result["local"] as? ObjectMap)?["energyBudget"] as? ObjectMap,
                  let end = plan["periodEnd"] as? Int, when > start, when <= end,
                  item["state"] as? String == "projected" else { throw FleetTools.corrupt }
          }
          item.merge(more) { _,new in new }
        }
        item["project"] = try secret(source["project"],section:"project")
        return item
      }
      result["budgets"] = projected
      if budgets.count > query.limit { result["truncated"] = true }
    }
    return result
  }
}

/// Only quota measurements selected by the local Finance report cross the
/// boundary. No plan tier, provider, account key or source name is needed.
enum FleetPlanWindows {
  private static let lifetimes = Set((0...3).map { Int(am_quota_lifetime(Int32($0))) })

  static func project(_ input:Any?,at now:Int,historical:Bool,includePace:Bool = false,
                      accounts:Int? = nil) throws -> [ObjectMap] {
    guard let windows = input as? [ObjectMap], windows.count == QuotaPolicy.windows.count else {
      throw FleetTools.corrupt
    }
    let result = try zip(QuotaPolicy.windows,windows).map { minutes,window -> ObjectMap in
      guard QuotaPolicy.number(window["minutes"]) as? Int == minutes,
            let state = window["state"] as? String, (state == "historical") == historical else {
        throw FleetTools.corrupt
      }
      var item:ObjectMap = ["minutes":minutes,"state":state,"usedPct":NSNull()]
      let observed = QuotaPolicy.number(window["observed"]) as? Int
      let reset = QuotaPolicy.number(window["reset"]) as? Int
      let expiry = QuotaPolicy.number(window["validUntil"]) as? Int
      if state == "fresh" {
        guard let value = QuotaPolicy.number(window["usedPct"]), (0...100).contains(value.doubleValue) else {
          throw FleetTools.corrupt
        }
        item["usedPct"] = value
      } else if !(window["usedPct"] is NSNull) { throw FleetTools.corrupt }
      if ["unknown","historical"].contains(state) {
        guard observed == nil, reset == nil, expiry == nil else { throw FleetTools.corrupt }
        return item
      }
      guard let observed, (1...4_102_444_800).contains(observed) else { throw FleetTools.corrupt }
      item["observed"] = observed
      switch state {
      case "conflict":
        guard observed <= now+5, reset == nil, expiry == nil else { throw FleetTools.corrupt }
      case "uncapped":
        guard minutes == 300, reset == nil, let expiry, expiry > now else { throw FleetTools.corrupt }
        item["validUntil"] = expiry
      case "fresh","stale","reset passed","clock mismatch":
        guard let reset, reset > observed, reset <= 4_102_444_800 else { throw FleetTools.corrupt }
        item["reset"] = reset
        if state == "fresh" {
          guard let expiry, observed <= now+5, expiry > now,
                lifetimes.contains(where:{ min(reset,observed+$0) == expiry }) else { throw FleetTools.corrupt }
          item["validUntil"] = expiry
        } else {
          let expected = reset <= now ? "reset passed" : observed > now+5 ? "clock mismatch" : "stale"
          guard expiry == nil, state == expected else { throw FleetTools.corrupt }
        }
      default: throw FleetTools.corrupt
      }
      // Older controllers validate the exact set of fields they know.
      // Only a negotiated live read holding both grants can add an estimate.
      if includePace {
        if let issue = window["paceIssue"] as? String {
          guard window["pace"] == nil,
                (issue == "multiple-accounts" && state == "fresh" && (accounts ?? 0) > 1) ||
                (issue == "conflict" && state == "conflict") else { throw FleetTools.corrupt }
          item["paceIssue"] = issue
        } else {
          item["pace"] = try FleetQuotaPace.project(window["pace"],window:item,at:now)
        }
      }
      return item
    }
    // No five-hour cap is meaningful only with matching fresh weekly evidence.
    if result[0]["state"] as? String == "uncapped" {
      guard result[1]["state"] as? String == "fresh",
            result[0]["observed"] as? Int == result[1]["observed"] as? Int,
            result[0]["validUntil"] as? Int == result[1]["validUntil"] as? Int else { throw FleetTools.corrupt }
    }
    return result
  }

  static func earliestDeadline(_ report:ObjectMap) -> Int? {
    let subscriptions = report["subscriptions"] as? ObjectMap
    let plans = subscriptions?["plans"] as? [ObjectMap] ?? []
    let windows = plans.flatMap { $0["windows"] as? [ObjectMap] ?? [] }
    return windows.flatMap { row in
      [row["validUntil"] as? Int,(row["pace"] as? ObjectMap)?["validUntil"] as? Int].compactMap { $0 }
    }.min()
  }

  static func present(_ report:inout ObjectMap,at now:Int,stale:Bool,freshUntil:Int) {
    guard var fees = report["subscriptions"] as? ObjectMap,
          var plans = fees["plans"] as? [ObjectMap] else { return }
    for index in plans.indices {
      plans[index]["planGuidance"] = nil
      FleetQuotaPace.present(&plans[index],at:now,stale:stale,freshUntil:freshUntil)
      guard !stale, now < freshUntil, var windows = plans[index]["windows"] as? [ObjectMap] else { continue }
      for i in windows.indices where windows[i]["paceIssue"] != nil {
        windows[i]["paceValidUntil"] = min(freshUntil,windows[i]["validUntil"] as? Int ?? freshUntil)
        windows[i]["paceDisplay"] = FinancePlanPace.display(windows[i],at:now)
      }
      plans[index]["windows"] = windows
      plans[index]["planGuidance"] = FinancePlanPace.guidance(windows,at:now)
    }
    fees["plans"] = plans
    report["subscriptions"] = fees
  }
}

/// Browse metadata only. The identifier describes a directory entry, with no
/// assertion about the file contents and no authority to apply a restore.
enum FleetFinanceBackups {
  private struct Candidate {
    let name:String, kind:String, createdAt:Int
    init?(_ name:String) {
      let kind = name.hasPrefix("price-history-") ? "price-history" : "finance"
      guard name.hasPrefix(kind+"-"), name.hasSuffix(".json") else { return nil }
      let fields = name.dropFirst(kind.count+1).dropLast(5).split(separator:"-",maxSplits:1)
      guard fields.count == 2, let stamp = Int(fields[0]), (1...4_102_444_800).contains(stamp),
            String(stamp) == fields[0], UUID(uuidString:String(fields[1])) != nil else { return nil }
      self.name = name
      self.kind = kind
      createdAt = stamp
    }
  }

  struct Entry {
    let id:String, kind:String, createdAt:Int, bytes:Int, name:String
    var row:ObjectMap { ["id":id,"kind":kind,"createdAt":createdAt,"bytes":bytes] }
  }

  /// Only an entry observed by FinanceStore.backups() can reach a filesystem
  /// lookup. A controller ID is never interpreted as a local name or path.
  private static func inspect(_ record:Candidate,store:FinanceStore,key:[UInt8]) throws -> Entry? {
    let path = store.archive.appendingPathComponent(record.name)
    guard key.count == 32, let meta = try? fm.attributesOfItem(atPath:path.path),
          meta[.type] as? FileAttributeType == .typeRegular,
          ((meta[.referenceCount] as? NSNumber)?.intValue ?? 1) == 1,
          let size = meta[.size] as? NSNumber, (1...FinanceFile.maxBytes).contains(size.intValue),
          let stamp = meta[.modificationDate] as? Date else { return nil }
    let inode = (meta[.systemFileNumber] as? NSNumber)?.stringValue ?? "-"
    let input = "finance-backup/v1/\(record.name)/\(inode)/\(size.stringValue)/\(stamp.timeIntervalSince1970.bitPattern)"
    let token = try FleetPrivacy.mac(key:key,input:Array(input.utf8)).prefix(16).map { String(format:"%02x",$0) }.joined()
    return Entry(id:token,kind:record.kind,createdAt:record.createdAt,bytes:size.intValue,name:record.name)
  }

  static func selected(_ id:String,key:[UInt8]) throws -> Entry? {
    guard FleetID.valid(id), key.count == 32 else { return nil }
    let store = FinanceStore()
    var match:Entry?
    for name in try store.backups() {
      guard let record = Candidate(name), let row = try inspect(record,store:store,key:key),
            row.id == id else { continue }
      guard match == nil else { return nil }
      match = row
    }
    return match
  }

  static func created(_ name:String,key:[UInt8]) throws -> Entry? {
    let store = FinanceStore()
    guard key.count == 32, let record = Candidate(name), try store.backups().contains(name) else { return nil }
    return try inspect(record,store:store,key:key)
  }

  /// Enumerate names once using FinanceStore's local directory policy. Stat
  /// at most the selected page. No caller-provided filename is accepted.
  static func entries(key:[UInt8],offset:Int = 0,limit:Int = 100) throws -> (items:[Entry],total:Int,partial:Bool) {
    guard key.count == 32, (0...1_000_000).contains(offset), (1...100).contains(limit) else { throw FleetTools.invalid }
    let store = FinanceStore()
    let candidates = try store.backups().compactMap(Candidate.init).sorted {
      $0.createdAt == $1.createdAt ? $0.name < $1.name : $0.createdAt > $1.createdAt
    }
    let page = candidates.dropFirst(offset).prefix(limit)
    let items = try page.compactMap { try inspect($0,store:store,key:key) }
    return (items,candidates.count,items.count != page.count)
  }

  static func report(_ query:FleetToolQuery,key:[UInt8]) throws -> ObjectMap {
    let offset = query.selections?["--offset"].flatMap(Int.init) ?? 0
    let result = try entries(key:key,offset:offset,limit:query.limit)
    return ["backups":result.items.map(\.row),"backupCount":result.total,"matches":result.total,
            "offset":offset,"partial":result.partial,"backupsTruncated":offset > 0 || result.total > query.limit]
  }

  static func checked(_ raw:ObjectMap,query:FleetToolQuery) throws -> ObjectMap {
    let offset = query.selections?["--offset"].flatMap(Int.init) ?? 0
    guard let total = raw["backupCount"] as? Int, total >= 0,
          raw["offset"] as? Int == offset, raw["matches"] as? Int == total,
          let partial = raw["partial"] as? Bool,
          let records = raw["backups"] as? [ObjectMap], records.count <= query.limit else { throw FleetTools.corrupt }
    let expected = min(query.limit,max(0,total-offset))
    guard records.count <= expected, partial == (records.count < expected) else { throw FleetTools.corrupt }
    var seen = Set<String>(), last = 4_102_444_800
    let entries = try records.map { row -> ObjectMap in
      guard let id = row["id"] as? String, FleetID.valid(id), seen.insert(id).inserted,
            let kind = row["kind"] as? String, ["finance","price-history"].contains(kind),
            let created = row["createdAt"] as? Int, (1...last).contains(created),
            let size = row["bytes"] as? Int, (1...FinanceFile.maxBytes).contains(size) else { throw FleetTools.corrupt }
      last = created
      return ["id":id,"kind":kind,"createdAt":created,"bytes":size]
    }
    return ["backups":entries,"backupCount":total,"matches":total,"offset":offset,
            "partial":partial,"backupsTruncated":offset > 0 || total > query.limit]
  }
}
