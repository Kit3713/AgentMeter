import Foundation

/// Resolve a selected row at the reporter, inside the current permission
/// lease. Only the grant-scoped identifier goes into the reviewed ticket.
/// No file paths, alias, incident details or subject IDs go to the controller.
enum FleetSelectionAction {
  typealias Op = FleetChange.Operation
  private static func folder(_ raw:String?) -> (String,String)? {
    guard let raw else { return nil }
    let parts = raw.split(separator:"/",omittingEmptySubsequences:false).map(String.init)
    guard parts.count == 2, FleetID.valid(parts[0]), ["off","6","24"].contains(parts[1]) else { return nil }
    return (parts[0],parts[1])
  }
  static func valid(_ change:FleetChange) -> Bool {
    switch change.operation {
    case .folderSchedule: return folder(change.value) != nil
    case .incidentAck,.incidentUnack,.incidentClear: return change.value.map(FleetID.valid) == true
    default: return false
    }
  }
  private static func resolve(_ change:FleetChange,policy:FleetPolicy,actor:String,now:Int) throws -> (String,String) {
    guard valid(change), actor != policy.machineID,
          let grant = policy.grants[actor], grant.permits(change.operation.scope,now:now) else {
      throw FleetOperator.denied
    }
    let selected = folder(change.value)
    let token = selected?.0 ?? change.value
    let key = try FleetPrivacy(actor:actor,target:policy.machineID).reportKey(grant:grant.revision)
    let projector = FleetProjection(query:FleetToolQuery(name:selected == nil ? .incidents : .folders),key:key)
    let rows:[ObjectMap]
    let section:String
    if selected != nil {
      rows = try StorageFolders.action(["list"],now:now)["folders"] as? [ObjectMap] ?? []
      section = "storage-folder"
    } else {
      rows = try DiagnosticsCommand.run(["list","--limit","200"],now:now)["rows"] as? [ObjectMap] ?? []
      section = "incident"
    }
    var found:(String,String)?
    for row in rows {
      guard let raw = row["id"] as? String, try projector.secret(raw,section:section) == token else { continue }
      guard found == nil else { throw FleetOperator.changed }
      if selected != nil {
        found = (raw,(row["everyHours"] as? Int).map(String.init) ?? "off")
      } else {
        guard let state = row["state"] as? String, let rule = row["rule"] as? String,
              rule != IncidentObservation.Rule.cost.rawValue else { throw FleetOperator.denied }
        found = (raw,state)
      }
    }
    guard let found else { throw FleetOperator.changed }
    return found
  }
  private static func effect(_ change:FleetChange,_ before:String) -> FleetEffect? {
    switch change.operation {
    case .folderSchedule:
      guard let (id,hours) = folder(change.value), ["6","24","off"].contains(before) else { return nil }
      return FleetEffect(before:before,after:hours,recovery:FleetChange(operation:.folderSchedule,value:id+"/"+before))
    case .incidentAck:
      guard ["open","cooldown"].contains(before) else { return nil }
      return FleetEffect(before:before,after:"acknowledged",
                         recovery:before == "open" ? FleetChange(operation:.incidentUnack,value:change.value) : nil)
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
  static func commit(_ ticket:FleetTicket,policy:FleetPolicy,now:Int) throws {
    guard ticket.valid, ticket.phase == .executing, ticket.expires-now > 2 else { throw FleetOperator.changed }
    let change = ticket.change
    let (id,before) = try resolve(change,policy:policy,actor:ticket.actor,now:now)
    guard effect(change,before) == ticket.effect else { throw FleetOperator.changed }
    if let (_,hours) = folder(change.value) {
      _ = try StorageFolders.action(["schedule","--id",id,"--every-hours",hours,"--apply"],
                                    now:now,expected:before)
      guard try resolve(change,policy:policy,actor:ticket.actor,now:now).1 == hours else { throw FleetOperator.changed }
    } else {
      let action = change.operation == .incidentAck ? "ack" : change.operation == .incidentUnack ? "unack" : "clear"
      let response = try DiagnosticsCommand.run([action,id],now:now,expectedState:before)
      let matches = response["rows"] as? [ObjectMap] ?? []
      guard matches.count == 1, matches[0]["id"] as? String == id,
            matches[0]["state"] as? String == (action == "clear" ? "recovered" : ticket.effect.after) else {
        throw FleetOperator.changed
      }
    }
  }
}
