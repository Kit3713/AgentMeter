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
  var quotaPace:Bool?
  var resourceScope:Bool?
  var retainedStorage:Bool?
  var energyBudget:Bool?
  var aiPrivacy:Bool?
  static let privacyScopes = [FleetCapability.insights.rawValue,FleetCapability.aiPrivacy.rawValue]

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
    if let aiPrivacy { guard aiPrivacy,query.name == .doctor,FleetTools.supportsPrivacy(version),
                             (1...4_102_444_800).contains(sampledAt),expiresAt <= sampledAt+900 else { return false } }
    if let quotaPace { guard quotaPace, query.supportsQuotaPace else { return false } }
    if let resourceScope { guard resourceScope, query.supportsResourceScope else { return false } }
    if let retainedStorage { guard retainedStorage, query.supportsRetainedStorage else { return false } }
    if let energyBudget { guard energyBudget, query.supportsEnergyBudget else { return false } }
    return [actor,target,grant].allSatisfy(FleetID.valid) && actor != target && query.valid(at:sampledAt)
      && permissions == (aiPrivacy == true ? Self.privacyScopes : query.combinedScopes)
      && (!query.explainQuota || (quotaPace == true && FleetTools.supports090(version)))
      && (![.timers,.doctor].contains(query.name) || FleetTools.supports090(version))
      && (1...4_102_444_800).contains(sampledAt) && sampledAt <= now+10 && expiresAt > max(now,sampledAt)
      && expiresAt-sampledAt <= (query.liveOnly ? 150 : FleetToolCache.maximumAge)
      && ["macOS","Windows","Linux"].contains(platform)
      && FleetID.validVersion(version) && data.count <= Self.maximum && (unavailable != nil) == data.isEmpty
  }
  func matches(_ request:FleetRequest,at:Int,now:Int) -> Bool {
    query == request.tool && actor == request.actor && target == request.target &&
      (quotaPace == nil || quotaPace == request.quotaPace) &&
      (resourceScope == nil || resourceScope == request.resourceScope) &&
      (retainedStorage == nil || retainedStorage == request.retainedStorage) &&
      (energyBudget == nil || energyBudget == request.energyBudget) &&
      (aiPrivacy == nil || aiPrivacy == request.aiPrivacy) &&
      at == sampledAt && valid(at:now)
  }

  static func export(_ query:FleetToolQuery,request:FleetRequest,grant:FleetGrant,now:Int) throws -> Self {
    guard request.valid, query.valid(at:now), request.kind == .inspect,
          request.tool == query, query.permitted(by:grant,now:now) else { throw FleetOperator.denied }
    let owner = try FleetPrivacy(actor:request.actor,target:request.target)
    let key = try owner.reportKey(grant:grant.revision)
    let include = request.aiPrivacy == true && grant.permits(.aiPrivacy,now:now)
    var data = Data(), issue:Issue?
    var expiry = min(grant.expires,now + (query.liveOnly ? 150 : include ? 900 : FleetToolCache.maximumAge))
    do {
      var payload = try FleetToolReports.export(query,now:now,key:key,inspectionFormat:request.inspectionFormat,
                                                quotaPace:request.quotaPace == true,resourceScope:request.resourceScope == true,
                                                retainedStorage:request.retainedStorage == true,
                                                energyBudget:request.energyBudget == true)
      if include {
        // Personal configuration files stay on the reporting computer.
        // Limit even an authorized, typed receipt to a short review.
        let snapshot = AIPrivacyEvidence.capture(now:now,details:true)
        guard snapshot.valid(platform:platformName,now:now) else { throw FleetTools.corrupt }
        payload["aiPrivacy"] = snapshot.json
      }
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
                data:data,unavailable:issue,permissions:include ? Self.privacyScopes : query.combinedScopes,quotaPace:request.quotaPace,
                resourceScope:request.resourceScope,retainedStorage:request.retainedStorage,
                energyBudget:request.energyBudget,aiPrivacy:include ? true:nil)
  }

  func result(binding:FleetTools.Binding,source:String,now:Int,includePrivacy:Bool = false) throws -> ObjectMap {
    guard valid(at:now), unavailable == nil, actor == binding.actor, target == binding.target,
          !query.liveOnly || source == "live", query.allowed(for:binding.device.role),
          var object = try JSONSerialization.jsonObject(with:data) as? ObjectMap else { throw FleetTools.corrupt }
    let evidence = object.removeValue(forKey:"aiPrivacy")
    if aiPrivacy == true {
      guard expiresAt <= sampledAt+900,
            AIPrivacyEvidence.checked(evidence,platform:platform,now:sampledAt) != nil else { throw FleetTools.corrupt }
    } else if evidence != nil { throw FleetTools.corrupt }
    var result = try FleetToolReports.checked(query,object,at:sampledAt,quotaPace:quotaPace == true,
                                               resourceScope:resourceScope == true,retainedStorage:retainedStorage == true,
                                               energyBudget:energyBudget == true)
    if query.planWindows, let cutoff = FleetPlanWindows.earliestDeadline(result), expiresAt > cutoff {
      throw FleetTools.corrupt
    }
    if query.name == .doctor {
      guard let info = result["doctor"] as? ObjectMap, info["platform"] as? String == platform,
            info["version"] as? String == version else { throw FleetTools.corrupt }
    }
    let age = max(0,now-sampledAt)
    // Delivery and observation use different clocks. A fresh direct link
    // cannot make a process or session sample outlive its local cutoff.
    let observed:Int?
    switch query.name {
    case .summary,.agents,.brief,.alerts,.claude,.resets,.tokens,.history,.impactLive,.diskLive,.diagnose,.timers,.doctor:
      observed = result["asOf"] as? Int
    case .tree:
      observed = (result["coverage"] as? ObjectMap)?["sampleAt"] as? Int
    case .quotas,.accounts:
      // The envelope can be newer than every per-account observation.
      let windows = query.name == .accounts ? (result["accounts"] as? [ObjectMap] ?? []).flatMap {
        $0["windows"] as? [ObjectMap] ?? []
      } : (result["windows"] as? [ObjectMap] ?? [])
      observed = windows.compactMap {
        QuotaPolicy.number($0["observed"]) as? Int
      }.filter { (1...4_102_444_800).contains($0) && $0 <= sampledAt+5 }.max()
    default: observed = nil
    }
    if let observed, !(1...4_102_444_800).contains(observed) { throw FleetTools.corrupt }
    let observationLimit = [.quotas,.accounts].contains(query.name) ? nil : observed.map { $0+91 }
    // Installation metadata is collected at inspection. An older saved
    // resource sample has its own timestamp and may expire sooner.
    let counters = (result["doctor"] as? ObjectMap)?["counters"] as? ObjectMap
    let resourceAt = counters?["observed"] as? Int
    let deadline = min(sampledAt+151,observationLimit ?? expiresAt,resourceAt.map { $0+91 } ?? expiresAt,expiresAt)
    let freshUntil = query.name == .timers ? FleetToolTimers.cutoff(result,until:deadline) : deadline
    let stale = now >= freshUntil || (source == "cached" && !binding.live(now)) ||
      result["stale"] as? Bool == true || (observed ?? now) > now+5
    var metadata:ObjectMap = ["machineID":target,"host":binding.alias,"source":source,"version":version,
                             "platform":platform,"sampledAt":sampledAt,"ageSeconds":age,"stale":stale,
                             "freshUntil":freshUntil,"expiresAt":expiresAt,"permission":query.permission.rawValue]
    metadata["permissions"] = permissions
    if let resourceAt {
      metadata["resourceObservedAt"] = resourceAt
      metadata["resourceAgeSeconds"] = max(0,now-resourceAt)
    }
    if let observed {
      metadata["observedAt"] = observed
      metadata["observationAgeSeconds"] = max(0,now-observed)
    }
    if query.supportsQuotaPace {
      metadata["quotaRevision"] = FleetQuotaFreshness.revision(binding.report,at:now)
    }
    var changed = Set<String>()
    if !stale, source == "cached", quotaPace == true, [.quotas,.accounts].contains(query.name) {
      changed = FleetQuotaFreshness.superseded(result,at:now,receipt:self,binding:binding)
      if !changed.isEmpty { metadata["quotaSuperseded"] = true }
    }
    if query.name == .quotas, quotaPace == true {
      FleetQuotaPace.present(&result,at:now,stale:stale,freshUntil:freshUntil,changed:changed)
      if query.by == "all" { FleetQuotaPace.plans(&result,at:now) }
      if query.explainQuota {
        FleetQuotaPace.presentDays(&result,query:query,at:now,stale:stale,freshUntil:freshUntil)
      }
    } else if query.name == .accounts, quotaPace == true, var accounts = result["accounts"] as? [ObjectMap] {
      for i in accounts.indices {
        FleetQuotaPace.present(&accounts[i],at:now,stale:stale,freshUntil:freshUntil,changed:changed)
        FleetQuotaPace.plans(&accounts[i],at:now)
      }
      result["accounts"] = accounts
    } else if query.planWindows, quotaPace == true {
      FleetPlanWindows.present(&result,at:now,stale:stale,freshUntil:freshUntil)
    }
    if query.name == .timers { FleetToolTimers.present(&result,query:query,at:now,stale:stale) }
    var display = FleetToolDisplay(query:query,result:result)
    let explain = !stale && quotaPace == true && query.name == .quotas && FleetTools.supports090(version)
    result["display"] = display.render(stale:stale,platform:platform,at:now,freshUntil:freshUntil,explain:explain)
    if includePrivacy { result["aiPrivacy"] = evidence }
    result["fleet"] = metadata
    result["tool"] = query.name.rawValue
    return result
  }
}
