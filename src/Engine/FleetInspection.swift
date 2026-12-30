import Foundation
import AgentMeterCore

/// The only dynamic payload is a projected local report, encoded as a small
/// JSON document. Both endpoints enforce the same schema before it is used.
struct FleetInspection:Codable {
  let actor:String, target:String, query:FleetToolQuery
  let grant:String, sampledAt:Int, expiresAt:Int, platform:String, version:String
  let data:Data
  var unavailable:Issue?
  var permissions:[String]?

  /// The controller owns all explanatory text. Raw reporter exceptions can
  /// disclose a source name, a folder, a model or an internal service URL.
  enum Issue:String,Codable {
    case activity, stale, resources, native, archive, coverage, account, quota
    case selection, matchedModels, source, prices, settings, tooLarge, unsupported, unavailable

    init(_ error:Error,query:FleetToolQuery) {
      let reason = (error as? EngineFailure)?.message
      switch reason {
      case "No matching dashboard snapshot. Open AgentMeter or use --scan.": self = .activity
      case "Stale snapshot. Open AgentMeter or use --scan.": self = .stale
      case "This collector did not report waiting sessions.",
           "Update the dashboard to enable attention checks.": self = .unsupported
      case "No matching enabled source.", "No matching source. Run agentmeter sources.",
           "Unknown quota profile. Use one enabled account key.",
           "Choose an enabled local source key. See agentmeter sources.": self = .account
      case "No local usage log connected. See Local AI in AgentMeter.": self = .source
      case "One or both model keys have no records in this selection.": self = .matchedModels
      case "No archived measurement covers that second.", "No local usage records yet. Check Local AI in AgentMeter.":
        self = .coverage
      case "Live sampling is unavailable in an isolated profile.", "This host must supply a native sample.": self = .native
      default:
        if query.selections?["--account"] != nil && reason == FleetTools.invalid.message { self = .account; return }
        switch query.name {
        case .quotas,.claude,.resets: self = .quota
        case .impactLive,.diskLive,.diagnose: self = .resources
        case .index,.indexPreview,.indexVerify,.history,.impact,.disk,.tree,.tps,.helpers,.models: self = .archive
        case .query,.queryCosts,.analytics,.analyticsCosts,.lab,.compare:
          self = fm.fileExists(atPath:Archive.file.path) ? .selection : .archive
        case .prices: self = .prices
        case .financeSettings,.financeValidate,.financeBackups,.settings: self = .settings
        default: self = .unavailable
        }
      }
    }
    var error:EngineFailure {
      let note:String
      switch self {
      case .activity: note = "No matching activity snapshot. Check whether the target collector is running for this profile."
      case .stale: note = "The target activity snapshot is stale. Check its clock and collector."
      case .resources: note = "No usable process reading. Check process monitoring and the target collector."
      case .native: note = FleetTools.sampleRequirement
      case .archive: note = "The target could not read the requested history. Check its index status and retained dates."
      case .coverage: note = "No recorded measurement covers this selection. Check the target’s observation times."
      case .account: note = "No enabled account matches this selection. Refresh sources and use a current account ID."
      case .quota: note = "No usable quota reading. Check the target’s source and collection status."
      case .selection: note = "The target could not complete this selection. Check index coverage and narrow the range or filters."
      case .matchedModels: note = "One or both model groups lack observations. Use two current IDs from the same grouping and period."
      case .source: note = "No local AI usage source is configured on the target."
      case .prices: note = "The target could not read its price catalog. Check the local cost settings."
      case .settings: note = "The target could not read or validate its settings."
      case .tooLarge: note = "The report exceeds 256 KiB. Lower the row limit or narrow the period."
      case .unsupported: note = "The target’s collector does not supply this information. Check its version."
      case .unavailable: note = "The target could not prepare this report. Check its local data and collection status."
      }
      return EngineFailure(note,2)
    }
  }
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
      && permissions == query.combinedScopes
      && (1...4_102_444_800).contains(sampledAt) && sampledAt <= now+10 && expiresAt > max(now,sampledAt)
      && expiresAt-sampledAt <= (query.liveOnly ? 150 : FleetToolCache.maximumAge)
      && ["macOS","Windows","Linux"].contains(platform)
      && FleetID.validVersion(version) && data.count <= Self.maximum && (unavailable != nil) == data.isEmpty
  }
  func matches(_ request:FleetRequest,at:Int,now:Int) -> Bool {
    query == request.tool && actor == request.actor && target == request.target &&
      at == sampledAt && valid(at:now)
  }

  static func export(_ query:FleetToolQuery,request:FleetRequest,grant:FleetGrant,now:Int) throws -> Self {
    guard request.valid, query.valid(at:now), request.kind == .inspect,
          request.tool == query, query.permitted(by:grant,now:now) else { throw FleetOperator.denied }
    let owner = try FleetPrivacy(actor:request.actor,target:request.target)
    let key = try owner.reportKey(grant:grant.revision)
    var data = Data(), issue:Issue?
    var expiry = min(grant.expires,now + (query.liveOnly ? 150 : FleetToolCache.maximumAge))
    do {
      let payload = try FleetToolReports.export(query,now:now,key:key,inspectionFormat:request.inspectionFormat)
      if query.planWindows, let cutoff = FleetPlanWindows.earliestDeadline(payload) {
        expiry = min(expiry,cutoff)
      }
      let bytes = try JSONSerialization.data(withJSONObject:payload,options:[.sortedKeys])
      if bytes.count > maximum { issue = .tooLarge }
      else { data = bytes }
    } catch {
      issue = Issue(error,query:query)
    }
    return Self(actor:request.actor,target:request.target,query:query,grant:grant.revision,
                sampledAt:now,expiresAt:expiry,platform:platformName,version:AM_VERSION,
                data:data,unavailable:issue,permissions:query.combinedScopes)
  }

  func result(binding:FleetTools.Binding,source:String,now:Int) throws -> ObjectMap {
    guard valid(at:now), unavailable == nil, actor == binding.actor, target == binding.target,
          !query.liveOnly || source == "live", query.allowed(for:binding.device.role),
          let object = try JSONSerialization.jsonObject(with:data) as? ObjectMap else { throw FleetTools.corrupt }
    var result = try FleetToolReports.checked(query,object,at:sampledAt)
    if query.planWindows, let cutoff = FleetPlanWindows.earliestDeadline(result), expiresAt > cutoff {
      throw FleetTools.corrupt
    }
    let age = max(0,now-sampledAt)
    // Delivery and observation use different clocks. A fresh direct link
    // cannot make a process or session sample outlive its local cutoff.
    let observed:Int?
    switch query.name {
    case .summary,.agents,.brief,.alerts,.claude,.resets,.tokens,.history,.impactLive,.diskLive,.diagnose:
      observed = result["asOf"] as? Int
    case .tree:
      observed = (result["coverage"] as? ObjectMap)?["sampleAt"] as? Int
    default: observed = nil
    }
    if let observed, !(1...4_102_444_800).contains(observed) { throw FleetTools.corrupt }
    let freshUntil = min(sampledAt+151,observed.map { $0+91 } ?? expiresAt,expiresAt)
    let stale = now >= freshUntil || (source == "cached" && !binding.live(now)) ||
      result["stale"] as? Bool == true || (observed ?? now) > now+5
    var metadata:ObjectMap = ["machineID":target,"host":binding.alias,"source":source,"version":version,
                             "platform":platform,"sampledAt":sampledAt,"ageSeconds":age,"stale":stale,
                             "freshUntil":freshUntil,"expiresAt":expiresAt,"permission":query.permission.rawValue]
    metadata["permissions"] = permissions
    if let observed {
      metadata["observedAt"] = observed
      metadata["observationAgeSeconds"] = max(0,now-observed)
    }
    var display = FleetToolDisplay(query:query,result:result)
    result["display"] = display.render(stale:stale,platform:platform)
    result["fleet"] = metadata
    result["tool"] = query.name.rawValue
    return result
  }
}
