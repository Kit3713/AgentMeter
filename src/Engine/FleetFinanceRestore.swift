import Foundation
#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#elseif os(Windows)
import WinSDK
#endif

/// Only fixed numeric facts leave this host. In particular, individual
/// invoices, plan identifiers, model lists and allocation names stay local.
struct FleetFinanceFacts:Codable,Equatable {
  let bytes:Int
  var plans:Int?, bills:Int?, budgets:Int?, allocations:Int?
  var apiBudgetCents:Int?, warnPct:Double?, usdPerKWh:Double?
  var monthlyKWhBudget:Double?
  var idleWatts:Double?, loadWatts:Double?
  var electricityBudgetCents:Int?, electricityWarnPct:Double?
  var localBudgetCents:Int?, localWarnPct:Double?
  var purchaseCents:Int?, months:Int?, from:String?, allocationPct:Double?
  var revisions:Int?, changes:Int?, lastEffective:Int?

  init(_ data:Data,prices:Bool) throws {
    bytes = data.count
    if prices {
      let history = try FinanceFile.decode(PriceBook.History.self,from:data)
      _ = try PriceBook.Catalog(history:history)
      revisions = history.revisions.count
      lastEffective = history.revisions.last?.effective
      changes = history.revisions.reduce(0) { $0 + ($1.rates?.count ?? 0) + ($1.unpriced?.count ?? 0) + ($1.reset?.count ?? 0) }
    } else {
      let settings = try FinanceFile.decode(FinanceSettings.self,from:data)
      try settings.validate()
      plans = settings.plans?.count ?? 0
      bills = settings.bills?.count ?? 0
      budgets = settings.budgets?.count ?? 0
      allocations = settings.allocations?.count ?? 0
      usdPerKWh = settings.local?.usdPerKWh
      monthlyKWhBudget = settings.local?.monthlyKWhBudget
      idleWatts = settings.local?.idleWatts
      loadWatts = settings.local?.loadWatts
      if let item = settings.budgets?.first(where:{ $0.basis == "electricity" }) {
        electricityBudgetCents = item.limitCents
        electricityWarnPct = item.warnPct ?? 80
      }
      if let item = settings.budgets?.first(where:{ $0.basis == "local" }) {
        localBudgetCents = item.limitCents
        localWarnPct = item.warnPct ?? 80
      }
      if let item = settings.budgets?.first(where:{ $0.basis == "api" && $0.project == nil }) {
        apiBudgetCents = item.limitCents
        warnPct = item.warnPct ?? 80
      }
      if let item = settings.local?.hardware {
        purchaseCents = item.purchaseCents
        months = item.months
        from = item.from
        allocationPct = item.allocationPct ?? 100
      }
    }
  }

  func valid(_ kind:String) -> Bool {
    guard (1...FinanceFile.maxBytes).contains(bytes) else { return false }
    if kind == "price-history" {
      guard let n = revisions, (0...512).contains(n), let changes, (n...n*512).contains(changes),
            (n == 0) == (lastEffective == nil),
            lastEffective.map({ (0...32_503_680_000).contains($0) }) != false else { return false }
      return plans == nil && bills == nil && budgets == nil && allocations == nil && apiBudgetCents == nil &&
        monthlyKWhBudget == nil && idleWatts == nil && loadWatts == nil &&
        electricityBudgetCents == nil && electricityWarnPct == nil &&
        localBudgetCents == nil && localWarnPct == nil &&
        warnPct == nil && usdPerKWh == nil && purchaseCents == nil && months == nil && from == nil && allocationPct == nil
    }
    guard kind == "finance", revisions == nil, changes == nil, lastEffective == nil,
          let plans, (0...256).contains(plans), let bills, (0...8192).contains(bills),
          let budgets, (0...128).contains(budgets), let allocations, (0...8192).contains(allocations),
          (apiBudgetCents == nil) == (warnPct == nil),
          (electricityBudgetCents == nil) == (electricityWarnPct == nil),
          (localBudgetCents == nil) == (localWarnPct == nil),
          (purchaseCents == nil) == (months == nil), (purchaseCents == nil) == (from == nil),
          (purchaseCents == nil) == (allocationPct == nil) else { return false }
    // Use exactly the local validators for money, term, date and percentages.
    var values = FinanceSettings()
    values.budgets = [("api",apiBudgetCents,warnPct),("local",localBudgetCents,localWarnPct),
                      ("electricity",electricityBudgetCents,electricityWarnPct)].compactMap { basis,amount,pct in
      amount.map { .init(basis:basis,limitCents:$0,warnPct:pct) }
    }
    guard (values.budgets?.count ?? 0) <= budgets else { return false }
    values.local = .init(usdPerKWh:usdPerKWh,monthlyKWhBudget:monthlyKWhBudget,idleWatts:idleWatts,loadWatts:loadWatts)
    if let purchaseCents, let months, let from {
      values.local?.hardware = .init(purchaseCents:purchaseCents,months:months,from:from,allocationPct:allocationPct)
    }
    return (try? values.validate()) != nil
  }

  var summary:String {
    if let revisions, let changes { return "\(revisions) dated revisions · \(changes) model changes" }
    func money(_ cents:Int) -> String { "\(cents / 100)." + (cents % 100 < 10 ? "0" : "") + "\(cents % 100) USD" }
    var text = "\(plans ?? 0) plans · \(bills ?? 0) bills · \(budgets ?? 0) budgets · \(allocations ?? 0) allocations"
    if let cents = apiBudgetCents, let warnPct { text += " · API budget \(money(cents)) at \(warnPct)%" }
    if let value = monthlyKWhBudget { text += " · Energy budget \(FinanceSettings.Local.limitText(value)) kWh" }
    if let idleWatts, let loadWatts {
      text += " · Power calibration \(FinanceSettings.Local.limitText(idleWatts)) W idle, \(FinanceSettings.Local.limitText(loadWatts)) W CPU load"
    }
    if let cents = electricityBudgetCents, let pct = electricityWarnPct {
      text += " · Electricity budget \(money(cents)) at \(pct)%"
    }
    if let cents = localBudgetCents, let pct = localWarnPct {
      text += " · Operating budget \(money(cents)) at \(pct)%"
    }
    if let usdPerKWh { text += " · \(usdPerKWh) USD/kWh" }
    if let purchaseCents, let months, let from, let allocationPct {
      text += " · Hardware \(money(purchaseCents)), \(months) months from \(from) at \(allocationPct)%"
    }
    return text
  }
  var json:ObjectMap {
    var result:ObjectMap = ["bytes":bytes]
    result["plans"] = plans
    result["bills"] = bills
    result["budgets"] = budgets
    result["allocations"] = allocations
    result["apiBudgetCents"] = apiBudgetCents
    result["monthlyKWhBudget"] = monthlyKWhBudget
    result["idleWatts"] = idleWatts
    result["loadWatts"] = loadWatts
    result["electricityBudgetCents"] = electricityBudgetCents
    result["electricityWarnPct"] = electricityWarnPct
    result["localBudgetCents"] = localBudgetCents
    result["localWarnPct"] = localWarnPct
    result["warnPct"] = warnPct
    result["usdPerKWh"] = usdPerKWh
    result["purchaseCents"] = purchaseCents
    result["months"] = months
    result["from"] = from
    result["allocationPct"] = allocationPct
    result["revisions"] = revisions
    result["changes"] = changes
    result["lastEffective"] = lastEffective
    return result
  }
}

struct FleetFinanceEvidence:Codable,Equatable {
  let kind:String, backupID:String, createdAt:Int
  let before:FleetFinanceFacts, after:FleetFinanceFacts
  let originalRevision:String, proposedRevision:String
  var json:ObjectMap {
    ["kind":kind,"backupID":backupID,"createdAt":createdAt,"before":before.json,"after":after.json,
     "restart":kind == "price-history"]
  }
}

struct FleetFinanceReceipt:Codable,Equatable {
  let completedAt:Int, recoveryID:String, kind:String, after:FleetFinanceFacts, proposedRevision:String
  func valid(for change:FleetChange,from:Int,until:Int) -> Bool {
    FleetFinanceRestore.valid(change) && completedAt >= from && completedAt < until &&
      FleetID.valid(recoveryID) && recoveryID != change.value && FleetID.valid(proposedRevision) && after.valid(kind)
  }
  func matches(_ reviewed:FleetFinanceEvidence) -> Bool {
    kind == reviewed.kind && after == reviewed.after && proposedRevision == reviewed.proposedRevision
  }
  var json:ObjectMap {
    ["completedAt":completedAt,"recoveryID":recoveryID,"kind":kind,"after":after.json,"restart":kind == "price-history"]
  }
}

enum FleetFinanceRestore {
  private static let unavailable = EngineFailure("Check the selected backup and the target's current cost settings. Both must be valid local files.",2)
  static func valid(_ change:FleetChange) -> Bool {
    change.operation == .restoreFinance && change.value.map(FleetID.valid) == true
  }

  private static func effect(_ change:FleetChange,_ facts:FleetFinanceEvidence) -> FleetEffect? {
    guard valid(change), facts.backupID == change.value, (1...4_102_444_800).contains(facts.createdAt),
          facts.before.valid(facts.kind), facts.after.valid(facts.kind),
          FleetID.valid(facts.originalRevision), FleetID.valid(facts.proposedRevision) else { return nil }
    let date = ISO8601DateFormatter().string(from:Date(timeIntervalSince1970:Double(facts.createdAt)))
    let kind = facts.kind == "finance" ? "Cost settings" : "Price history"
    let note = facts.before == facts.after ? " · Same visible totals, different file contents" : ""
    return FleetEffect(before:"\(kind) · \(facts.before.summary)",after:"Restore \(date) · \(facts.after.summary)\(note)",
                       financeRestore:facts)
  }
  static func validate(_ candidate:FleetEffect,for change:FleetChange) -> Bool {
    guard let reviewed = candidate.financeRestore else { return false }
    return effect(change,reviewed) == candidate
  }

  /// Bind both reviewed byte sequences and physical identities. The bounded
  /// prefix allows a full-size 1 MiB file and never reveals the identifiers.
  private static func revision(_ bytes:Data,key:[UInt8],domain:String) throws -> String {
    let prefix = try FleetPrivacy.mac(key:key,input:Array(("finance-restore/v1/"+domain).utf8))
    return try FleetPrivacy.mac(key:key,input:prefix+Array(bytes)).prefix(16).map { String(format:"%02x",$0) }.joined()
  }
  private static func identity(_ url:URL,directory:Bool = false) throws -> String {
    #if os(Windows)
    let handle = url.path.withCString(encodedAs:UTF16.self) {
      CreateFileW($0,0,DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),nil,
                  DWORD(OPEN_EXISTING),DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT),nil)
    }
    guard let handle, handle != INVALID_HANDLE_VALUE else { throw unavailable }
    defer { CloseHandle(handle) }
    var info = BY_HANDLE_FILE_INFORMATION()
    guard GetFileInformationByHandle(handle,&info),
          info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_OFFLINE | FILE_ATTRIBUTE_DEVICE) == 0,
          (info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0) == directory,
          directory || info.nNumberOfLinks == 1, info.nFileIndexHigh != 0 || info.nFileIndexLow != 0 else { throw unavailable }
    return "\(info.dwVolumeSerialNumber):\(info.nFileIndexHigh):\(info.nFileIndexLow)"
    #else
    var info = stat()
    guard lstat(url.path,&info) == 0, info.st_uid == geteuid(),
          info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
          directory || info.st_nlink == 1 else { throw unavailable }
    return "\(info.st_dev):\(info.st_ino)"
    #endif
  }

  static func preview(_ change:FleetChange,policy:FleetPolicy,actor:String,now:Int) throws -> FleetEffect {
    try restore(change,policy:policy,actor:actor,ticket:nil,current:{ now }).0
  }
  static func commit(_ ticket:FleetTicket,policy:FleetPolicy,current:() -> Int) throws -> FleetFinanceReceipt {
    guard ticket.valid, ticket.phase == .executing, ticket.instance == nil,
          ticket.target == policy.machineID, ticket.revision == policy.revision,
          ticket.grant == policy.grants[ticket.actor]?.revision,
          ticket.issued <= current()+10, current() < ticket.expires else { throw FleetOperator.changed }
    guard let receipt = try restore(ticket.change,policy:policy,actor:ticket.actor,ticket:ticket,current:current).1
    else { throw FleetOperator.changed }
    return receipt
  }

  private static func restore(_ change:FleetChange,policy:FleetPolicy,actor:String,ticket:FleetTicket?,
                              current:() -> Int) throws -> (FleetEffect,FleetFinanceReceipt?) {
    let now = current()
    guard valid(change), let id = change.value, (1...4_102_444_800).contains(now),
          let grant = policy.grants[actor], grant.role == .administrator, grant.permits(.financeRestore,now:now),
          grant.permits(.costs,now:now), grant.permits(.costControl,now:now) else { throw FleetOperator.denied }
    do {
      let key = actor == policy.machineID
        ? try FleetPrivacy.mac(key:FleetPrivacy.localKey(),input:Array(("local/finance/"+grant.revision).utf8))
        : try FleetPrivacy(actor:actor,target:policy.machineID).reportKey(grant:grant.revision)
      let store = FinanceStore()
      func location() throws -> String {
        try [home,store.directory,store.archive].map { try identity($0,directory:true) }.joined(separator:"/")
      }
      let folder = try location()
      guard let entry = try FleetFinanceBackups.selected(id,key:key) else { throw FleetOperator.changed }
      let source = store.archive.appendingPathComponent(entry.name)
      let prices = entry.kind == "price-history"
      let destination = prices ? store.history : store.preferences
      let sourceID = try identity(source), destinationID = try identity(destination)
      let lock = destination.appendingPathExtension("lock")
      if fm.fileExists(atPath:lock.path) || (try? fm.destinationOfSymbolicLink(atPath:lock.path)) != nil {
        _ = try identity(lock)
      }
      let deadline = min(ticket?.expires ?? grant.expires,grant.expires)
      var reviewed:FleetEffect?, receipt:FleetFinanceReceipt?, savedID:String?
      // On apply the store calls all three stages while holding the same
      // lease as the ordinary price and settings editors.
      let result = try store.restore(entry.name,apply:ticket != nil,revision:nil,now:now) { phase,prior,proposed in
        guard let prior, !prior.isEmpty, prior != proposed, entry.bytes == proposed.count,
              current() < deadline, try location() == folder,
              try identity(source) == sourceID,
              try FleetFinanceBackups.created(entry.name,key:key)?.id == id,
              try FinanceFile.data(source) == proposed else { throw FleetOperator.changed }
        let targetID = try identity(destination)
        switch phase {
        case .review:
          guard targetID == destinationID, try FinanceFile.data(destination) == prior else { throw FleetOperator.changed }
          let before = try FleetFinanceFacts(prior,prices:prices)
          let after = try FleetFinanceFacts(proposed,prices:prices)
          let evidence = FleetFinanceEvidence(kind:entry.kind,backupID:id,createdAt:entry.createdAt,
              before:before,after:after,
              originalRevision:try revision(prior,key:key,domain:"before/\(entry.kind)/\(folder)/\(targetID)"),
              proposedRevision:try revision(proposed,key:key,domain:"after/\(id)/\(sourceID)"))
          guard let expected = effect(change,evidence), ticket == nil || ticket?.effect == expected,
                current() < deadline else { throw FleetOperator.changed }
          reviewed = expected
        case .backedUp(let name), .verified(let name):
          guard let ticket, let facts = reviewed?.financeRestore,
                let backup = try FleetFinanceBackups.created(name,key:key),
                backup.id != id, backup.kind == entry.kind, backup.createdAt == now else { throw unavailable }
          let recovery = store.archive.appendingPathComponent(name)
          _ = try identity(recovery)
          guard try FinanceFile.data(recovery) == prior else { throw unavailable }
          if case .backedUp = phase {
            guard targetID == destinationID, try FinanceFile.data(destination) == prior,
                  current() < deadline else { throw FleetOperator.changed }
            savedID = backup.id
          } else {
            guard savedID == backup.id, try FinanceFile.data(destination) == proposed else { throw unavailable }
            let value = FleetFinanceReceipt(completedAt:current(),recoveryID:backup.id,kind:entry.kind,
                                            after:facts.after,proposedRevision:facts.proposedRevision)
            guard value.valid(for:change,from:ticket.issued,until:deadline),value.matches(facts) else {
              throw FleetOperator.changed
            }
            receipt = value
          }
        }
      }
      guard let reviewed, result["applied"] as? Bool == (ticket != nil) else { throw FleetOperator.changed }
      return (reviewed,receipt)
    } catch let error as EngineFailure where error.message == FleetOperator.changed.message { throw error }
    catch { throw unavailable }
  }
}
