import Foundation

/// The receipt is a bounded result of one explicitly approved check. It is
/// never a general-purpose JSON payload. Even the reporter can't put custom
/// strings or file paths into a ticket that the controller would accept.
struct FleetStorageReceipt:Codable,Equatable {
  struct Writer:Codable,Equatable {
    let chain:[String]
    let bytes:Int
    var valid:Bool {
      (1...16).contains(chain.count) && bytes > 0 && chain.allSatisfy { name in
        guard StorageWork.Identity.safe(name) else { return false }
        if StorageTool.known(name) && StorageTool.base(name) == name { return true }
        guard name.hasPrefix("Tool "), let n = Int(name.dropFirst(5)), (1...2048).contains(n) else { return false }
        return name == "Tool \(n)"
      }
    }
  }
  let at:Int
  let state:String
  var platform:String?
  var hostBytes:Int?
  var controllerBytes:Int?
  var processBytes:Int?
  var directBytes:Int?
  var childBytes:Int?
  var groupBytes:Int?
  var elapsedMs:Int?
  var writers:[Writer]?

  func valid(for change:FleetChange,from:Int,until:Int) -> Bool {
    guard at >= from-10, at < until,
          ["fresh","reported","partial","unavailable","stale","denied","timeout","error","no-targets",
           "busy","cancelled","not-checked","missing"].contains(state) else { return false }
    let fields = [hostBytes,controllerBytes,processBytes,directBytes,childBytes,groupBytes]
    guard fields.allSatisfy({ ($0 ?? 0) >= 0 }) else { return false }
    if change.operation != .diskAudit {
      return FleetStorageAction.oneShot(change.operation) && platform == nil && writers == nil && elapsedMs == nil &&
        fields.allSatisfy { $0 == nil }
    }
    guard let platform, ["macOS","Windows","Linux"].contains(platform),
          elapsedMs.map({ (1...35_000).contains($0) }) ?? true,
          platform == "macOS" || controllerBytes == nil,
          platform == "Linux" || groupBytes == nil else { return false }
    if !["reported","partial"].contains(state) {
      return fields.allSatisfy { $0 == nil } && writers == nil && elapsedMs == nil
    }
    if platform == "Linux" {
      return processBytes == nil && directBytes == nil && childBytes == nil && writers == nil &&
        (groupBytes ?? 0) <= (hostBytes ?? 0)
    }
    guard measuredSum([directBytes,childBytes]) == processBytes, (writers?.count ?? 0) <= 12,
          platform != "Windows" || (processBytes ?? 0) <= (hostBytes ?? 0) else { return false }
    var d = directBytes ?? 0, c = childBytes ?? 0
    for row in writers ?? [] {
      guard row.valid else { return false }
      if row.chain.count > 1 { guard row.bytes <= c else { return false }; c -= row.bytes }
      else { guard row.bytes <= d else { return false }; d -= row.bytes }
    }
    return true
  }

  var json:ObjectMap {
    var data:ObjectMap = ["sampledAt":at,"state":state]
    if let platform {
      data["platform"] = platform
      data["elapsedMs"] = elapsedMs as Any? ?? NSNull()
      data["observedWriteBytes"] = hostBytes as Any? ?? NSNull()
      data["controllerWriteBytes"] = controllerBytes as Any? ?? NSNull()
      data["aiWriteBytes"] = processBytes as Any? ?? NSNull()
      data["directWriteBytes"] = directBytes as Any? ?? NSNull()
      data["childWriteBytes"] = childBytes as Any? ?? NSNull()
      data["groupWriteBytes"] = groupBytes as Any? ?? NSNull()
      data["writers"] = (writers ?? []).map { ["chain":$0.chain,"writeBytes":$0.bytes] as ObjectMap }
    }
    return data
  }

  static func audit(_ data:ObjectMap, now:Int) -> Self {
    let state = data["state"] as? String ?? "unavailable"
    var result = Self(at:now,state:state,platform:FleetInspection.platformName)
    guard ["reported","partial"].contains(state) else { return result }
    result.hostBytes = data["observedWriteBytes"] as? Int
    result.controllerBytes = data["controllerWriteBytes"] as? Int
    result.processBytes = data["aiWriteBytes"] as? Int
    result.directBytes = data["directWriteBytes"] as? Int
    result.childBytes = data["childWriteBytes"] as? Int
    result.groupBytes = data["groupWriteBytes"] as? Int
    result.elapsedMs = data["elapsedMs"] as? Int
    if let raw = data["writers"] as? [ObjectMap] {
      var aliases = StorageWriterLabels(false)
      result.writers = raw.prefix(12).compactMap { item in
        guard let bytes = item["writeBytes"] as? Int, bytes > 0,
              let path = item["chain"] as? [String], (1...16).contains(path.count) else { return nil }
        return Writer(chain:path.map { aliases.tool($0) },bytes:bytes)
      }
    }
    return result
  }
}

enum FleetStorageAction {
  typealias Op = FleetChange.Operation
  static func oneShot(_ op:Op) -> Bool {
    [.refreshHealth,.footprintScan,.foldersScan,.diskAudit].contains(op)
  }
  private static func budget(_ raw:String) -> String? {
    do { return try StorageBudget.setting(StorageBudget.bytes(raw)) } catch { return nil }
  }
  static func valid(_ change:FleetChange) -> Bool {
    switch change.operation {
    case .writeBudget: return change.value.flatMap(budget) != nil
    case .healthSchedule,.footprintSchedule: return ["off","6","24"].contains(change.value ?? "")
    case .foldersScan,.refreshHealth,.footprintScan: return change.value == nil
    case .diskAudit:
      guard let value = change.value, let seconds = Int(value), String(seconds) == value else { return false }
      return (1...30).contains(seconds)
    default: return false
    }
  }
  private static func summary(_ op:Op,_ value:String?) -> String {
    switch op {
    case .diskAudit: return "\(value ?? "") s foreground sample"
    case .footprintScan: return "Measure known tool data"
    case .foldersScan: return "Measure registered folders"
    case .refreshHealth: return "Read device metadata"
    default: return value ?? "off"
    }
  }
  static func preview(_ change:FleetChange,now:Int) throws -> FleetEffect {
    guard valid(change) else { throw FleetOperator.denied }
    let op = change.operation
    if oneShot(op) {
      let prior = op == .foldersScan ? try StorageFolders.batchIdentity() : "Ready"
      return FleetEffect(before:prior,after:summary(op,change.value))
    }
    let old:String
    switch op {
    case .writeBudget: old = StorageBudget.setting(try StorageBudget.read().weeklyBytes)
    case .healthSchedule: old = try StorageSchedule.setting(.health)
    case .footprintSchedule: old = try StorageSchedule.setting(.footprint)
    default: throw FleetOperator.denied
    }
    let next = op == .writeBudget ? change.value.flatMap(budget) : change.value
    guard let next else { throw FleetOperator.denied }
    return FleetEffect(before:old,after:next,recovery:FleetChange(operation:op,value:old))
  }
  static func validate(_ effect:FleetEffect,for change:FleetChange) -> Bool {
    guard effect.runtime == nil && valid(change) else { return false }
    if oneShot(change.operation) {
      guard effect.recovery == nil, effect.after == summary(change.operation,change.value) else { return false }
      return change.operation == .foldersScan ?
        effect.before.range(of:#"\A[1-8] folders · [0-9a-f]{1,16}\z"#,options:.regularExpression) != nil :
        effect.before == "Ready"
    }
    let next = change.operation == .writeBudget ? change.value.flatMap(budget) : change.value
    return effect.recovery == FleetChange(operation:change.operation,value:effect.before) && effect.after == next
  }

  static func commit(_ ticket:FleetTicket,now:Int) throws -> FleetStorageReceipt? {
    let change = ticket.change
    let before = ticket.effect.before, next = ticket.effect.after
    guard validate(ticket.effect,for:change), now < ticket.expires else { throw FleetOperator.changed }
    switch change.operation {
    case .writeBudget:
      _ = try StorageBudget.command(["--weekly-tb",next,"--apply"],expected:before)
      guard try StorageBudget.setting(StorageBudget.read().weeklyBytes) == next else { throw FleetOperator.changed }
    case .healthSchedule,.footprintSchedule:
      let topic:StorageSchedule.Topic = change.operation == .healthSchedule ? .health : .footprint
      _ = try StorageSchedule.command(topic,["--every-hours",next,"--apply"],now:now,expected:before)
      guard try StorageSchedule.setting(topic) == next else { throw FleetOperator.changed }
    case .refreshHealth:
      guard ticket.expires-now > 8 else { throw FleetOperator.changed }
      let result = try StorageDevices.action(["--refresh"],now:now)
      let state = (result["native"] as? ObjectMap)?["state"] as? String ?? "unavailable"
      return FleetStorageReceipt(at:now,state:state)
    case .footprintScan:
      guard ticket.expires-now > 12 else { throw FleetOperator.changed }
      let result = try StorageFootprint.action(["scan"],now:now)
      return FleetStorageReceipt(at:now,state:result["state"] as? String ?? "unavailable")
    case .foldersScan:
      guard ticket.expires-now > 8 else { throw FleetOperator.changed }
      let result = try StorageFolders.action(["scan","--all"],now:now,expected:before)
      return FleetStorageReceipt(at:now,state:result["partial"] as? Bool == false ? "reported" : "partial")
    case .diskAudit:
      guard let raw = change.value, let seconds = Int(raw), ticket.expires-now > seconds+5 else {
        throw FleetOperator.changed
      }
      let data = try StorageCommand.run(["audit","--seconds",raw,"--start","--labels","--json"],now:now)
      // Use the same public executable allowlist as Fleet reports. This
      // transient, non-nil marker only selects public names, never keying data.
      return StorageDisclosure.$fleetKey.withValue([]) { FleetStorageReceipt.audit(data,now:now) }
    default: throw FleetOperator.denied
    }
    return nil
  }
}
