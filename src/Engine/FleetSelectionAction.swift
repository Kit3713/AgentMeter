import Foundation

/// Resolve row IDs on the reporting machine while its grant is locked. Never
/// send folder paths, incident subjects or drive identifiers to the controller.
enum FleetSelectionAction {
  private static func parts(_ value:String?) -> [String]? {
    guard let value else { return nil }
    let fields = value.split(separator:"/",omittingEmptySubsequences:false).map(String.init)
    guard (1...2).contains(fields.count), FleetID.valid(fields[0]) else { return nil }
    return fields
  }

  static func acknowledgement(_ raw:String?) -> (id:String, seconds:Int)? {
    guard let fields = parts(raw) else { return nil }
    let text = fields.count == 2 ? fields[1] : "3600"
    guard let seconds = Int(text), String(seconds) == text, (60...604_800).contains(seconds) else { return nil }
    return (fields[0],seconds)
  }

  private static func scan(_ raw:String?) -> (id:String, ms:Int)? {
    guard let fields = parts(raw),
          let ms = FleetStorageAction.scanBudget(fields.count == 2 ? fields[1] : nil) else { return nil }
    return (fields[0],ms)
  }

  static func valid(_ change:FleetChange) -> Bool {
    switch change.operation {
    case .folderSchedule:
      guard let fields = parts(change.value), fields.count == 2 else { return false }
      return ["off","6","24"].contains(fields[1])
    case .folderScan: return scan(change.value) != nil
    case .incidentAck: return acknowledgement(change.value) != nil
    case .incidentUnack,.incidentClear: return change.value.map(FleetID.valid) == true
    case .clearHealth: return change.value == nil
    default: return false
    }
  }

  /// Bind deletion to the exact reviewed import, including older readings.
  /// A re-import in the same second can have different contents. The grant
  /// keeps its opaque fingerprint private to this controller and approval.
  private static func importIdentity(_ history:StorageDeviceHistory, key:[UInt8]) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let bytes = try encoder.encode(history)
    let digest = try FleetPrivacy.mac(key:key,input:Array("AgentMeter/imports/v1/".utf8) + bytes)
    let tag = digest.prefix(16).map { String(format:"%02x",$0) }.joined()
    return "\(history.current.count + history.earlier.count) imported readings · \(tag)"
  }

  private static func includeCosts(_ grant:FleetGrant,now:Int) -> Bool {
    grant.permits(.costs,now:now) && grant.permits(.costControl,now:now)
  }

  private static func resolve(_ change:FleetChange,policy:FleetPolicy,actor:String,now:Int) throws -> (String,String) {
    guard valid(change), let grant = policy.grants[actor],
          grant.permits(change.operation.scope,now:now) else { throw FleetOperator.denied }
    if change.operation == .clearHealth {
      guard let history = try StorageDeviceStore.read(imported:true) else { throw FleetOperator.changed }
      return ("",try importIdentity(history,key:importKey(policy,actor:actor,grant:grant)))
    }
    guard actor != policy.machineID, let token = parts(change.value)?.first else { throw FleetOperator.denied }
    let folder = change.operation == .folderSchedule || change.operation == .folderScan
    let key = try FleetPrivacy(actor:actor,target:policy.machineID).reportKey(grant:grant.revision)
    let projector = FleetProjection(query:FleetToolQuery(name:folder ? .folders : .incidents),key:key)
    let rows:[ObjectMap]
    let section:String
    if folder {
      rows = try StorageFolders.action(["list"],now:now)["folders"] as? [ObjectMap] ?? []
      section = "storage-folder"
    } else {
      rows = try DiagnosticsCommand.run(["list","--limit","200"],now:now,
        excludingCosts:!includeCosts(grant,now:now))["rows"] as? [ObjectMap] ?? []
      section = "incident"
    }
    var found:(String,String)?
    for row in rows {
      guard let raw = row["id"] as? String, try projector.secret(raw,section:section) == token else { continue }
      guard found == nil else { throw FleetOperator.changed }
      if folder {
        found = (raw,change.operation == .folderScan ? "One registered folder" :
                    (row["everyHours"] as? Int).map(String.init) ?? "off")
      } else {
        guard let state = row["state"] as? String, let rule = row["rule"] as? String,
              rule != IncidentObservation.Rule.cost.rawValue || includeCosts(grant,now:now) else {
          throw FleetOperator.denied
        }
        found = (raw,state)
      }
    }
    guard let found else { throw FleetOperator.changed }
    return found
  }

  private static func importKey(_ policy:FleetPolicy,actor:String,grant:FleetGrant) throws -> [UInt8] {
    if actor == policy.machineID {
      return try FleetPrivacy.mac(key:FleetPrivacy.localKey(),input:Array(("local/imports/"+grant.revision).utf8))
    }
    return try FleetPrivacy(actor:actor,target:policy.machineID).reportKey(grant:grant.revision)
  }

  private static func effect(_ change:FleetChange,_ before:String) -> FleetEffect? {
    switch change.operation {
    case .clearHealth:
      guard before.range(of:#"\A(?:[1-9]|[1-9][0-9]|1[0-3][0-9]|14[0-4]) imported readings · [0-9a-f]{32}\z"#,
                         options:.regularExpression) != nil else { return nil }
      return FleetEffect(before:before,after:"No imported drive history")
    case .folderScan:
      guard let selection = scan(change.value), before == "One registered folder" else { return nil }
      return FleetEffect(before:before,after:"Measure this folder within \(selection.ms) ms")
    case .folderSchedule:
      guard let fields = parts(change.value), fields.count == 2, ["6","24","off"].contains(before) else { return nil }
      return FleetEffect(before:before,after:fields[1],
                         recovery:FleetChange(operation:.folderSchedule,value:fields[0]+"/"+before))
    case .incidentAck:
      guard ["open","cooldown"].contains(before), let id = acknowledgement(change.value)?.id else { return nil }
      return FleetEffect(before:before,after:"acknowledged",
                         recovery:before == "open" ? FleetChange(operation:.incidentUnack,value:id) : nil)
    case .incidentUnack:
      guard before == "acknowledged" else { return nil }
      return FleetEffect(before:before,after:"open")
    case .incidentClear:
      guard before == "recovered" else { return nil }
      return FleetEffect(before:before,after:"dismissed")
    default: return nil
    }
  }

  static func validate(_ item:FleetEffect,for change:FleetChange) -> Bool {
    valid(change) && item == effect(change,item.before)
  }

  static func preview(_ change:FleetChange,policy:FleetPolicy,actor:String,now:Int) throws -> FleetEffect {
    let (_,old) = try resolve(change,policy:policy,actor:actor,now:now)
    guard let item = effect(change,old) else { throw FleetOperator.changed }
    return item
  }

  static func commit(_ ticket:FleetTicket,policy:FleetPolicy,now:Int) throws -> FleetStorageReceipt? {
    guard ticket.valid, ticket.phase == .executing, ticket.expires-now > 2,
          let grant = policy.grants[ticket.actor], grant.revision == ticket.grant else { throw FleetOperator.changed }
    let change = ticket.change
    let (id,before) = try resolve(change,policy:policy,actor:ticket.actor,now:now)
    guard effect(change,before) == ticket.effect else { throw FleetOperator.changed }
    switch change.operation {
    case .clearHealth:
      let key = try importKey(policy,actor:ticket.actor,grant:grant)
      try StorageDeviceStore.clearImport { try importIdentity($0,key:key) == before }
      guard try StorageDeviceStore.read(imported:true) == nil else { throw FleetOperator.changed }
    case .folderScan:
      guard let selection = scan(change.value), ticket.expires-now > (selection.ms + 999)/1000 + 3 else {
        throw FleetOperator.changed
      }
      let result = try StorageFolders.action(["scan","--id",id,"--budget-ms",String(selection.ms)],now:now)
      return FleetStorageReceipt(at:now,state:result["partial"] as? Bool == false ? "reported" : "partial")
    case .folderSchedule:
      let hours = ticket.effect.after
      _ = try StorageFolders.action(["schedule","--id",id,"--every-hours",hours,"--apply"],now:now,expected:before)
      guard try resolve(change,policy:policy,actor:ticket.actor,now:now).1 == hours else { throw FleetOperator.changed }
    case .incidentAck,.incidentUnack,.incidentClear:
      let action = change.operation == .incidentAck ? "ack" : change.operation == .incidentUnack ? "unack" : "clear"
      var args = [action,id]
      if action == "ack", let seconds = acknowledgement(change.value)?.seconds { args += ["--for",String(seconds)] }
      let response = try DiagnosticsCommand.run(args,now:now,expectedState:before,excludingCosts:!includeCosts(grant,now:now))
      let matches = response["rows"] as? [ObjectMap] ?? []
      guard matches.count == 1, matches[0]["id"] as? String == id,
            matches[0]["state"] as? String == (action == "clear" ? "recovered" : ticket.effect.after) else {
        throw FleetOperator.changed
      }
    default: throw FleetOperator.denied
    }
    return nil
  }
}
