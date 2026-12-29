import Foundation
import AgentMeterCore

/// The only dynamic payload is a projected local report, encoded as a small
/// JSON document. Both endpoints enforce the same schema before it is used.
struct FleetInspection:Codable {
  let actor:String, target:String, query:FleetToolQuery
  let grant:String, sampledAt:Int, expiresAt:Int, platform:String, version:String
  let data:Data
  static let maximum = 262_144
  #if os(macOS)
  static let platformName = "macOS"
  #elseif os(Windows)
  static let platformName = "Windows"
  #else
  static let platformName = "Linux"
  #endif

  func valid(at now:Int) -> Bool {
    [actor,target,grant].allSatisfy(FleetID.valid) && actor != target && query.valid(at:sampledAt)
      && (1...4_102_444_800).contains(sampledAt) && sampledAt <= now+10 && expiresAt > max(now,sampledAt)
      && expiresAt-sampledAt <= FleetToolCache.maximumAge && ["macOS","Windows","Linux"].contains(platform)
      && FleetID.validVersion(version) && data.count <= Self.maximum
  }
  func matches(_ request:FleetRequest,at:Int,now:Int) -> Bool {
    query == request.tool && actor == request.actor && target == request.target &&
      at == sampledAt && valid(at:now)
  }

  static func export(_ query:FleetToolQuery,request:FleetRequest,grant:FleetGrant,now:Int) throws -> Self {
    guard query.valid(at:request.at), query.valid(at:now), request.kind == .inspect,
          request.tool == query, grant.permits(query.permission,now:now) else { throw FleetOperator.denied }
    let owner = try FleetPrivacy(actor:request.actor,target:request.target)
    let key = try owner.reportKey(grant:grant.revision)
    let payload = try FleetToolReports.export(query,now:now,key:key)
    let data = try JSONSerialization.data(withJSONObject:payload,options:[.sortedKeys])
    guard data.count <= maximum else { throw FleetTools.corrupt }
    return Self(actor:request.actor,target:request.target,query:query,grant:grant.revision,
                sampledAt:now,expiresAt:min(grant.expires,now+FleetToolCache.maximumAge),
                platform:platformName,version:AM_VERSION,data:data)
  }

  func result(binding:FleetTools.Binding,source:String,now:Int) throws -> ObjectMap {
    guard valid(at:now), actor == binding.actor, target == binding.target,
          let object = try JSONSerialization.jsonObject(with:data) as? ObjectMap else { throw FleetTools.corrupt }
    var result = try FleetToolReports.checked(query,object,at:sampledAt)
    let age = max(0,now-sampledAt)
    let stale = age > 150 || (source == "cached" && !binding.live(now)) ||
      result["stale"] as? Bool == true
    var display = FleetToolDisplay(query:query,result:result)
    result["display"] = display.render(stale:stale,platform:platform)
    result["fleet"] = ["machineID":target,"host":binding.alias,"source":source,"version":version,
                       "platform":platform,"sampledAt":sampledAt,"ageSeconds":age,"stale":stale,
                       "expiresAt":expiresAt,"permission":query.permission.rawValue] as ObjectMap
    result["tool"] = query.name.rawValue
    return result
  }
}
