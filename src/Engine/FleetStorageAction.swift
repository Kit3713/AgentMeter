import Foundation

/// The receipt is a bounded result of one explicitly approved check. It is
/// never a general-purpose JSON payload. Even the reporter can't put custom
/// strings or file paths into a ticket that the controller would accept.
struct FleetStorageReceipt:Codable,Equatable {
  struct Writer:Codable,Equatable {
    let chain:[String]
    let bytes:Int
    var count:Int?
    var valid:Bool {
      (1...16).contains(chain.count) && bytes > 0 && (count ?? 1) > 0 && chain.allSatisfy { name in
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
  var counters:[String:Int]?
  var groupIssue:StorageLinuxAudit.GroupIssue?

  private static func auditFields(_ platform:String) -> [String] {
    switch platform {
    case "Windows":
      return ["hostBracketBytes","unassignedWriteBytes","completedWrites","unmatchedWrites",
              "eventsLost","buffersLost","invalidEvents"]
    case "macOS": return ["controllerSeconds","sampledProcesses","unpairedProcesses","samples"]
    case "Linux": return ["hostBracketBytes","groupsMeasured","groupsExcluded","disksMeasured","processesUnavailable"]
    default: return []
    }
  }

  private func consistent(_ platform:String) -> Bool {
    guard let counters else { return true } // Earlier receipts lacked audit diagnostics.
    guard Set(counters.keys).isSubset(of:Self.auditFields(platform)), counters.values.allSatisfy({ $0 >= 0 }) else {
      return false
    }
    switch platform {
    case "Windows":
      if let unassigned = counters["unassignedWriteBytes"] {
        guard let hostBytes, unassigned <= hostBytes, hostBytes-unassigned == (processBytes ?? 0) else { return false }
      }
      if processBytes != nil {
        guard ["eventsLost","buffersLost","invalidEvents"].allSatisfy({ (counters[$0] ?? 0) == 0 }),
              (counters["completedWrites"] ?? 1) > 0,
              (counters["hostBracketBytes"] ?? Int.max) >= (hostBytes ?? 0) else { return false }
      }
      if let total = counters["completedWrites"] {
        // The reducer counts only positive-byte completions. Unmatched
        // requests cannot also support a reported writer's event count.
        let unmatched = counters["unmatchedWrites"] ?? 0
        guard unmatched <= total, total <= (hostBytes ?? 0),
              unmatched <= (hostBytes ?? 0) - (processBytes ?? 0),
              unmatched == 0 || processBytes != 0 else { return false }
        var remaining = total - unmatched
        for row in writers ?? [] {
          guard let count = row.count else { continue }
          guard count > 0, count <= row.bytes, count <= remaining else { return false }
          remaining -= count
        }
      }
    case "Linux":
      if let bracket = counters["hostBracketBytes"], hostBytes != bracket { return false }
      if groupBytes != nil, counters["groupsMeasured"] == 0 { return false }
    case "macOS":
      if let seconds = counters["controllerSeconds"], !(1...35).contains(seconds) { return false }
    default: return false
    }
    return true
  }

  func valid(for change:FleetChange,from:Int,until:Int) -> Bool {
    guard at >= from-10, at < until,
          ["fresh","reported","partial","unavailable","stale","denied","timeout","error","no-targets",
           "busy","cancelled","not-checked","missing"].contains(state) else { return false }
    let fields = [hostBytes,controllerBytes,processBytes,directBytes,childBytes,groupBytes]
    guard fields.allSatisfy({ ($0 ?? 0) >= 0 }) else { return false }
    if groupIssue != nil {
      guard change.operation == .diskAudit, platform == "Linux",
            state == "unavailable" || (state == "partial" && (counters?["groupsExcluded"] ?? 0) > 0) else { return false }
    }
    if change.operation != .diskAudit {
      return FleetStorageAction.oneShot(change.operation) && platform == nil && writers == nil && counters == nil && elapsedMs == nil &&
        fields.allSatisfy { $0 == nil }
    }
    guard let platform, ["macOS","Windows","Linux"].contains(platform),
          elapsedMs.map({ (1...35_000).contains($0) }) ?? true,
          platform == "macOS" || controllerBytes == nil,
          platform == "Linux" || groupBytes == nil, consistent(platform) else { return false }
    if !["reported","partial"].contains(state) {
      return fields.allSatisfy { $0 == nil } && writers == nil && elapsedMs == nil && counters == nil
    }
    if platform == "Linux" {
      return processBytes == nil && directBytes == nil && childBytes == nil && writers == nil &&
        (groupBytes ?? 0) <= (hostBytes ?? 0)
    }
    guard measuredSum([directBytes,childBytes]) == processBytes,
          processBytes != nil || (directBytes == nil && childBytes == nil), (writers?.count ?? 0) <= 12,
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
      if let groupIssue {
        data["groupIssue"] = groupIssue.rawValue
        data["notes"] = [groupIssue.explanation]
      }
      data["partial"] = state != "reported"
      for name in Self.auditFields(platform) { data[name] = counters?[name] as Any? ?? NSNull() }
      data["source"] = platform == "Linux" ? "Linux cgroup v2 io.stat" :
        platform == "Windows" ? "Windows ETW DiskIo" : "macOS process and NVMe counters"
      data["confidence"] = platform == "Linux" ? "group-only" :
        platform == "Windows" ? "audit-only" : "counter-comparison"
      data["elapsedMs"] = elapsedMs as Any? ?? NSNull()
      data["observedWriteBytes"] = hostBytes as Any? ?? NSNull()
      data["controllerWriteBytes"] = controllerBytes as Any? ?? NSNull()
      data["aiWriteBytes"] = processBytes as Any? ?? NSNull()
      data["directWriteBytes"] = directBytes as Any? ?? NSNull()
      data["childWriteBytes"] = childBytes as Any? ?? NSNull()
      data["groupWriteBytes"] = groupBytes as Any? ?? NSNull()
      data["writers"] = (writers ?? []).map { writer -> ObjectMap in
        var row:ObjectMap = ["chain":writer.chain,"writeBytes":writer.bytes,
                             "role":writer.chain.count > 1 ? "child" : "direct"]
        if let count = writer.count { row[platform == "Windows" ? "completedWrites" : "samples"] = count }
        return row
      }
      // Include linked bytes outside the allowlisted top rows, separately
      // from disk requests that could not be attributed to any agent.
      let listed = measuredSum((writers ?? []).map(\.bytes)) ?? 0
      let other = diffCounter(processBytes,listed)
      data["otherWriterBytes"] = other as Any? ?? NSNull()
      data["writersTruncated"] = (other ?? 0) > 0
    }
    return data
  }

  static func audit(_ data:ObjectMap, now:Int, platform:String = FleetInspection.platformName) -> Self {
    let state = data["state"] as? String ?? "unavailable"
    var result = Self(at:now,state:state,platform:platform)
    if platform == "Linux", let code = data["groupIssue"] as? String {
      result.groupIssue = StorageLinuxAudit.GroupIssue(rawValue:code)
    }
    guard ["reported","partial"].contains(state) else { return result }
    result.hostBytes = data["observedWriteBytes"] as? Int
    result.controllerBytes = data["controllerWriteBytes"] as? Int
    result.processBytes = data["aiWriteBytes"] as? Int
    result.directBytes = data["directWriteBytes"] as? Int
    result.childBytes = data["childWriteBytes"] as? Int
    result.groupBytes = data["groupWriteBytes"] as? Int
    result.elapsedMs = data["elapsedMs"] as? Int
    var counters = [String:Int]()
    for name in auditFields(platform) {
      if let value = data[name] as? Int { counters[name] = value }
    }
    result.counters = counters.isEmpty ? nil : counters
    if platform != "Linux", let raw = data["writers"] as? [ObjectMap] {
      var aliases = StorageWriterLabels(false)
      result.writers = raw.prefix(12).compactMap { item in
        guard let bytes = item["writeBytes"] as? Int, bytes > 0,
              let path = item["chain"] as? [String], (1...16).contains(path.count) else { return nil }
        return Writer(chain:path.map { aliases.tool($0) },bytes:bytes,
                      count:item[platform == "Windows" ? "completedWrites" : "samples"] as? Int)
      }
    }
    return result
  }
}

enum FleetStorageAction {
  typealias Op = FleetChange.Operation
  static func oneShot(_ op:Op) -> Bool {
    [.refreshHealth,.footprintScan,.foldersScan,.folderScan,.diskAudit].contains(op)
  }

  static func scanBudget(_ raw:String?) -> Int? {
    guard let raw else { return 5000 }
    guard let ms = Int(raw), String(ms) == raw, (1...30_000).contains(ms) else { return nil }
    return ms
  }
  private static func budget(_ raw:String) -> String? {
    do { return try StorageBudget.setting(StorageBudget.bytes(raw)) } catch { return nil }
  }
  static func valid(_ change:FleetChange) -> Bool {
    switch change.operation {
    case .writeBudget: return change.value.flatMap(budget) != nil
    case .healthSchedule,.footprintSchedule: return ["off","6","24"].contains(change.value ?? "")
    case .foldersScan: return scanBudget(change.value) != nil
    case .refreshHealth,.footprintScan: return change.value == nil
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
    case .foldersScan: return "Measure registered folders within \(value ?? "5000") ms"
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
      guard let ms = scanBudget(change.value), ticket.expires-now > (ms + 999)/1000 + 3 else {
        throw FleetOperator.changed
      }
      let result = try StorageFolders.action(["scan","--all","--budget-ms",String(ms)],now:now,expected:before)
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
