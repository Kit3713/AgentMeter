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
  var quotaHours:Bool?
  var resourceScope:Bool?
  var retainedStorage:Bool?
  var energyBudget:Bool?
  var aiPrivacy:Bool?
  // Older clients accept additional optional envelope fields but validate
  // every key of the embedded report. Keep its power document compatible.
  var powerEvidence:PowerEvidence?
  var devicePowerScopes:[DevicePowerScope?]?
  var labEnergy:[LabEnergyReceipt]?
  // Older doctor readers enforce the original inventory IDs. New
  // installations and the separate action opt-in live beside that payload.
  var additionalTools:[String:String]?
  var toolUpdates:Bool?
  var toolMethods:[String:String]?
  // Optional even for new peers. Only granted updater methods may carry
  // the remaining duplicate guard. The reporter enforces it independently.
  var toolRetryAt:[String:Int]?
  // Optional envelope field. Keep the v1 Doctor payload readable by older
  // clients. There is no sensor configuration, detection or identity here.
  var observerSample:AIObserverCoverage.Sample?
  // Older viewers ignore optional envelope fields but strictly validate
  // every setting in the v1 payload. Only fixed per-client enums can travel.
  var mcpPackages:[String:String]?
  var ruleTargets:[String:String]?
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
    if observerSample != nil && (query.name != .doctor || unavailable != nil) { return false }
    if let toolMethods {
      guard toolUpdates == true, !toolMethods.isEmpty, toolMethods.count <= DeveloperDiagnostics.tools.count,
            toolMethods.allSatisfy({ FleetToolUpgrade.supported(method:$0.value,tool:$0.key,platform:platform) }) else { return false }
    }
    if let toolRetryAt {
      guard let toolMethods, !toolRetryAt.isEmpty, toolRetryAt.count <= toolMethods.count,
            (1...4_102_444_800).contains(sampledAt),
            toolRetryAt.allSatisfy({ toolMethods[$0.key] != nil && $0.value > sampledAt &&
              $0.value <= sampledAt + ToolUpdate.retryInterval }) else { return false }
    }
    if additionalTools != nil || toolUpdates != nil {
      guard query.name == .doctor, unavailable == nil, toolUpdates != false,
            FleetToolUpgrade.supports(version) else { return false }
      if let additionalTools {
        guard !additionalTools.isEmpty, additionalTools.count <= DeveloperDiagnostics.tools.count,
              additionalTools.allSatisfy({ !DeveloperDiagnostics.legacyTools.contains($0.key) &&
                DeveloperDiagnostics.validInstallation($0.key,$0.value) }) else { return false }
      }
    }
    if let devicePowerScopes {
      guard query.name == .devices, unavailable == nil, devicePowerScopes.count <= query.limit,
            devicePowerScopes.contains(where:{ $0 != nil }),
            devicePowerScopes.allSatisfy({ $0?.supported(on:platform) != false }) else { return false }
    }
    if let labEnergy {
      guard query.name == .lab || query.name == .compare, unavailable == nil,
            !labEnergy.isEmpty, labEnergy.count <= query.limit,
            (ReleaseVersion.compare(version,"0.9.3") ?? -1) >= 0,
            labEnergy.allSatisfy({ item in
              item.rowID.map(FleetID.valid) != false && (item.before != nil) == (query.name == .compare) &&
              item.current.valid(completed:100_000) && item.before?.valid(completed:100_000) != false
            }) else { return false }
    }
    if let powerEvidence {
      guard resourceScope == true, unavailable == nil, powerEvidence.matches(query,platform:platform) else { return false }
    }
    if let aiPrivacy { guard aiPrivacy,query.name == .doctor,FleetTools.supportsPrivacy(version),
                             (1...4_102_444_800).contains(sampledAt),expiresAt <= sampledAt+900 else { return false } }
    if let ruleTargets {
      guard aiPrivacy == true, unavailable == nil, !ruleTargets.isEmpty,
            ruleTargets.count <= PrivacyRuleTargets.clients.count,
            ruleTargets.allSatisfy({ PrivacyRuleTargets.clients.contains($0.key) &&
              PrivacyRuleTargets.decode($0.value) != nil }) else { return false }
    }
    if let mcpPackages {
      guard aiPrivacy == true, unavailable == nil, !mcpPackages.isEmpty,
            mcpPackages.count <= MCPPackageReference.clients.count,
            mcpPackages.allSatisfy({ MCPPackageReference.clients.contains($0.key) &&
              MCPPackageReference(rawValue:$0.value) != nil }) else { return false }
    }
    if let quotaPace { guard quotaPace, query.supportsQuotaPace else { return false } }
    if let quotaHours { guard quotaHours, query.supportsQuotaHours, quotaPace == true else { return false } }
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
      (quotaHours == nil || quotaHours == request.quotaHours) &&
      (resourceScope == nil || resourceScope == request.resourceScope) &&
      (retainedStorage == nil || retainedStorage == request.retainedStorage) &&
      (energyBudget == nil || energyBudget == request.energyBudget) &&
      (aiPrivacy == nil || aiPrivacy == request.aiPrivacy) &&
      ((mcpPackages == nil && ruleTargets == nil) || request.reviewCategories == true) &&
      (toolUpdates == nil || toolUpdates == request.toolUpdates) &&
      at == sampledAt && valid(at:now)
  }

  static func mayInspectAgy(_ request:FleetRequest,grant:FleetGrant,now:Int,platform:String) -> Bool {
    platform == "macOS" && request.valid && request.inspectAgy == true &&
      grant.role == .administrator && grant.permits(.insights,now:now) && grant.permits(.toolUpdates,now:now)
  }

  static func export(_ query:FleetToolQuery,request:FleetRequest,grant:FleetGrant,now:Int) throws -> Self {
    guard request.valid, query.valid(at:now), request.kind == .inspect,
          request.tool == query, query.permitted(by:grant,now:now) else { throw FleetOperator.denied }
    let owner = try FleetPrivacy(actor:request.actor,target:request.target)
    let key = try owner.reportKey(grant:grant.revision)
    let include = request.aiPrivacy == true && grant.permits(.aiPrivacy,now:now)
    let updates = request.toolUpdates == true && grant.permits(.toolUpdates,now:now)
    #if os(macOS)
    if mayInspectAgy(request,grant:grant,now:now,platform:platformName) { AppleAgyVersion.recheck() }
    #endif
    var data = Data(), issue:Issue?, power:PowerEvidence?
    var scopes:[DevicePowerScope?]?
    var labEnergy:[LabEnergyReceipt]?
    var additional:[String:String]?
    var methods:[String:String]?
    var retries:[String:Int]?
    var observer:AIObserverCoverage.Sample?
    var packages = [String:String]()
    var targets = [String:String]()
    var expiry = min(grant.expires,now + (query.liveOnly ? 150 : include ? 900 : FleetToolCache.maximumAge))
    do {
      var payload = try FleetToolReports.export(query,now:now,key:key,inspectionFormat:request.inspectionFormat,
                                                quotaPace:request.quotaPace == true,resourceScope:request.resourceScope == true,
                                                retainedStorage:request.retainedStorage == true,
                                                energyBudget:request.energyBudget == true,
                                                observer:{ observer = $0 },
                                                labEnergy:{ labEnergy = $0 },
                                                deviceScopes:{ scopes = $0 })
      if query.name == .doctor {
        if updates, let versions = (payload["doctor"] as? ObjectMap)?["tools"] as? [String:String] {
          methods = FleetToolUpgrade.methods(versions,platform:platformName)
          if let methods {
            let active = ToolUpdate.retries(at:now).filter { methods[$0.key] != nil }
            if !active.isEmpty { retries = active }
          }
        }
        additional = try Self.extractTools(from:&payload)
      }
      if include {
        // Personal configuration files stay on the reporting computer.
        // Limit even an authorized, typed receipt to a short review.
        var snapshot = AIPrivacyEvidence.capture(now:now,details:true,includeUserMCP:request.reviewCategories == true)
        guard snapshot.valid(platform:platformName,now:now) else { throw FleetTools.corrupt }
        for id in MCPPackageReference.clients {
          packages[id] = snapshot.settings[id]?.removeValue(forKey:MCPPackageReference.key)
        }
        for id in PrivacyRuleTargets.clients {
          targets[id] = snapshot.settings[id]?.removeValue(forKey:PrivacyRuleTargets.key)
        }
        if request.reviewCategories != true {
          targets.removeAll()
          packages.removeAll()
        }
        guard snapshot.valid(platform:platformName,now:now) else { throw FleetTools.corrupt }
        payload["aiPrivacy"] = snapshot.json
      }
      if query.explainQuota, request.quotaHours != true, var days = payload["days"] as? ObjectMap {
        days["hours"] = nil
        payload["days"] = days
      }
      if query.planWindows, let cutoff = FleetPlanWindows.earliestDeadline(payload) {
        expiry = min(expiry,cutoff)
      }
      if request.resourceScope == true {
        power = try PowerEvidence.extract(from:&payload,query:query,platform:platformName)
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
                quotaHours:request.quotaHours,
                resourceScope:request.resourceScope,retainedStorage:request.retainedStorage,
                energyBudget:request.energyBudget,aiPrivacy:include ? true:nil,powerEvidence:issue == nil ? power:nil,
                devicePowerScopes:issue == nil ? scopes:nil,labEnergy:issue == nil ? labEnergy:nil,
                additionalTools:issue == nil ? additional:nil,
                toolUpdates:issue == nil && updates ? true:nil,toolMethods:issue == nil ? methods:nil,
                toolRetryAt:issue == nil ? retries:nil,observerSample:issue == nil ? observer:nil,
                mcpPackages:issue == nil && !packages.isEmpty ? packages:nil,
                ruleTargets:issue == nil && !targets.isEmpty ? targets:nil)
  }

  func result(binding:FleetTools.Binding,source:String,now:Int,includePrivacy:Bool = false) throws -> ObjectMap {
    guard valid(at:now), unavailable == nil, actor == binding.actor, target == binding.target,
          !query.liveOnly || source == "live", query.allowed(for:binding.device.role),
          var object = try JSONSerialization.jsonObject(with:data) as? ObjectMap else { throw FleetTools.corrupt }
    if query.explainQuota, quotaHours != true, (object["days"] as? ObjectMap)?["hours"] != nil {
      throw FleetTools.corrupt
    }
    let evidence = object.removeValue(forKey:"aiPrivacy")
    var review:AIPrivacyEvidence?
    if aiPrivacy == true {
      guard expiresAt <= sampledAt+900,
            var verified = AIPrivacyEvidence.checked(evidence,platform:platform,now:sampledAt),
            verified.settings.values.allSatisfy({ $0[MCPPackageReference.key] == nil &&
              $0[PrivacyRuleTargets.key] == nil }) else { throw FleetTools.corrupt }
      if let ruleTargets {
        for (id,value) in ruleTargets {
          guard verified.settings[id] != nil else { throw FleetTools.corrupt }
          verified.settings[id]?[PrivacyRuleTargets.key] = value
        }
        guard verified.valid(platform:platform,now:sampledAt) else { throw FleetTools.corrupt }
      }
      if let mcpPackages {
        for (id,code) in mcpPackages {
          guard verified.settings[id] != nil else { throw FleetTools.corrupt }
          verified.settings[id]?[MCPPackageReference.key] = code
        }
        guard verified.valid(platform:platform,now:sampledAt) else { throw FleetTools.corrupt }
      }
      if includePrivacy { review = verified }
    } else if evidence != nil { throw FleetTools.corrupt }
    var result = try FleetToolReports.checked(query,object,at:sampledAt,quotaPace:quotaPace == true,
                                               resourceScope:resourceScope == true,retainedStorage:retainedStorage == true,
                                               energyBudget:energyBudget == true)
    try PowerEvidence.restore(powerEvidence,in:&result,query:query)
    if query.name == .devices {
      try DevicePowerScope.restore(devicePowerScopes,in:&result,platform:platform,at:sampledAt)
    }
    if query.name == .lab || query.name == .compare {
      try LabEnergyReceipt.restore(labEnergy,in:&result,query:query)
    }
    if query.planWindows, let cutoff = FleetPlanWindows.earliestDeadline(result), expiresAt > cutoff {
      throw FleetTools.corrupt
    }
    if query.name == .doctor {
      guard var info = result["doctor"] as? ObjectMap, info["platform"] as? String == platform,
            info["version"] as? String == version, var tools = info["tools"] as? [String:String],
            tools.keys.allSatisfy(DeveloperDiagnostics.legacyTools.contains) else { throw FleetTools.corrupt }
      if let additionalTools {
        for (key,value) in additionalTools { tools[key] = value }
        info["tools"] = tools
        guard let complete = DeveloperDiagnostics.checked(info,at:sampledAt) else { throw FleetTools.corrupt }
        result["doctor"] = complete
      }
      if let toolMethods {
        guard binding.device.role == .administrator, toolMethods.keys.allSatisfy({
          tools[$0].map(DeveloperDiagnostics.safeVersion) == true
        }) else { throw FleetTools.corrupt }
      }
    }
    let age = max(0,now-sampledAt)
    // Delivery and observation use different clocks. A fresh direct link
    // cannot make a process or session sample outlive its local cutoff.
    let observed:Int?
    switch query.name {
    case .summary,.agents,.brief,.alerts,.claude,.resets,.tokens,.history,.impactLive,.diskLive,.diagnose,.timers,.doctor:
      observed = result["asOf"] as? Int
    case .devices:
      observed = result["sampledAt"] as? Int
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
    let observationLimit = [.quotas,.accounts,.devices].contains(query.name) ? nil : observed.map { $0+91 }
    // Installation metadata is collected at inspection. An older saved
    // resource sample has its own timestamp and may expire sooner.
    let counters = (result["doctor"] as? ObjectMap)?["counters"] as? ObjectMap
    let resourceAt = counters?["observed"] as? Int
    let deadline = min(sampledAt+151,observationLimit ?? expiresAt,resourceAt.map { $0+91 } ?? expiresAt,expiresAt)
    let freshUntil = query.name == .timers ? FleetToolTimers.cutoff(result,until:deadline) : deadline
    let stale = now >= freshUntil || (source == "cached" && !binding.live(now)) ||
      result["stale"] as? Bool == true || (observed ?? now) > now+5
    if query.name == .doctor {
      guard observerSample?.matches(observedAt:resourceAt) != false else { throw FleetTools.corrupt }
      result["observerCoverage"] = AIObserverCoverage(sample:observerSample,observedAt:resourceAt,
        asOf:sampledAt,now:now,historical:stale,review:review).json
    }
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
    if query.name == .timers {
      if !TimerWatch.supportsRemaining(version),
         (result["rows"] as? [ObjectMap])?.contains(where:{
           (($0["watch"] as? ObjectMap)?["metric"] as? String)?.hasPrefix("quota-left-") == true
         }) == true { throw FleetTools.corrupt }
      FleetToolTimers.present(&result,query:query,at:now,stale:stale,version:version,platform:platform)
    }
    var display = FleetToolDisplay(query:query,result:result)
    let explain = !stale && quotaPace == true && query.name == .quotas && FleetTools.supports090(version)
    result["display"] = display.render(stale:stale,platform:platform,at:now,freshUntil:freshUntil,explain:explain)
    if let review { result["aiPrivacy"] = review.json }
    result["fleet"] = metadata
    result["tool"] = query.name.rawValue
    return result
  }
}

extension FleetInspection {
  static func extractTools(from report:inout ObjectMap) throws -> [String:String]? {
    guard var doctor = report["doctor"] as? ObjectMap, let tools = doctor["tools"] as? [String:String],
          tools.count <= DeveloperDiagnostics.tools.count,
          tools.allSatisfy({ DeveloperDiagnostics.validInstallation($0.key,$0.value) }) else { throw FleetTools.corrupt }
    let additional = tools.filter { !DeveloperDiagnostics.legacyTools.contains($0.key) }
    guard !additional.isEmpty else { return nil }
    doctor["tools"] = tools.filter { DeveloperDiagnostics.legacyTools.contains($0.key) }
    report["doctor"] = doctor
    return additional
  }

  /// Lab power is a device observation. Preserve its scope in row order,
  /// without publishing any device IDs or changing the older report schema.
  enum DevicePowerScope:String,Codable {
    case gpu, averageSoC, instantaneousSoC

    var label:String {
      switch self {
      case .gpu: return "GPU and associated circuitry"
      case .averageSoC: return "Average SoC power, includes CPU on APUs"
      case .instantaneousSoC: return "Instantaneous SoC power, includes CPU on APUs"
      }
    }
    var adapter:String { self == .gpu ? "NVML" : "amdgpu sysfs" }
    func supported(on platform:String) -> Bool {
      platform == "Linux" || (self == .gpu && platform == "Windows")
    }
    static func extract(from report:ObjectMap,limit:Int) -> [Self?]? {
      guard let rows = report["devices"] as? [ObjectMap] else { return nil }
      let scopes = rows.prefix(limit).map { row -> Self? in
        guard let source = row["source"] as? String, let label = row["powerScope"] as? String,
              let n = row["powerW"] as? NSNumber, !isBoolean(n), (0...PowerSample.maximum).contains(n.doubleValue)
        else { return nil }
        return [Self.gpu,.averageSoC,.instantaneousSoC].first { $0.adapter == source && $0.label == label }
      }
      return scopes.contains(where:{ $0 != nil }) ? scopes:nil
    }
    static func restore(_ scopes:[Self?]?,in report:inout ObjectMap,platform:String,at stamp:Int) throws {
      guard var rows = report["devices"] as? [ObjectMap],
            scopes == nil || (scopes?.count == rows.count && report["sampledAt"] as? Int == stamp)
      else { throw FleetTools.corrupt }
      for i in rows.indices {
        let scope = scopes?[i]
        let source = rows[i]["source"] as? String
        guard let n = rows[i]["powerW"] as? NSNumber else {
          if scope != nil { throw FleetTools.corrupt }
          continue
        }
        guard !isBoolean(n), (0...PowerSample.maximum).contains(n.doubleValue) else { throw FleetTools.corrupt }
        if let scope {
          guard scope.adapter == source, scope.supported(on:platform) else { throw FleetTools.corrupt }
          rows[i]["powerScope"] = scope.label
        } else if source == "NVML" {
          rows[i]["powerScope"] = "GPU and associated circuitry · averaging unknown"
        } else if source == "amdgpu sysfs" {
          rows[i]["powerScope"] = "AMD SoC, includes CPU on APUs · averaging unknown"
        }
      }
      report["devices"] = rows
    }
  }

  /// Provenance accompanies an existing Insights reading. The numeric
  /// measurement, time interval and grant remain in the original receipt.
  /// This extension cannot independently supply watts or confer access.
  struct PowerEvidence:Codable {
    let systemSensor:PowerSample.SystemSensor?
    let averagingMilliseconds:Int?
    let sensorFraction:Double?
    let sensorSeconds:Double?
    let taskCPUW:Double?
    let taskCPUWh:Double?

    private static let allowed:Set<String> = ["systemSensor","averagingMilliseconds","sensorFraction","sensorSeconds",
                                              "taskCPUW","taskCPUWh"]
    private struct Key:CodingKey {
      let stringValue:String
      init(stringValue:String) { self.stringValue = stringValue }
      var intValue:Int? { nil }
      init?(intValue:Int) { return nil }
    }
    init(from decoder:Decoder) throws {
      let fields = try decoder.container(keyedBy:Key.self)
      guard (1...Self.allowed.count).contains(fields.allKeys.count) else { throw FleetTools.corrupt }
      for key in fields.allKeys {
        guard Self.allowed.contains(key.stringValue), try !fields.decodeNil(forKey:key) else { throw FleetTools.corrupt }
      }
      func field<T:Decodable>(_ key:String) throws -> T? {
        try fields.decodeIfPresent(T.self,forKey:Key(stringValue:key))
      }
      systemSensor = try field("systemSensor")
      averagingMilliseconds = try field("averagingMilliseconds")
      sensorFraction = try field("sensorFraction")
      sensorSeconds = try field("sensorSeconds")
      taskCPUW = try field("taskCPUW")
      taskCPUWh = try field("taskCPUWh")
      if let w = taskCPUW {
        guard w.isFinite,w > 0,taskCPUWh == nil,sensorSeconds == nil else { throw FleetTools.corrupt }
      }
      if let wh = taskCPUWh {
        guard wh.isFinite,wh > 0,taskCPUW == nil,sensorFraction == nil,averagingMilliseconds == nil else { throw FleetTools.corrupt }
      }
      if let ms = averagingMilliseconds {
        guard (1...95_000).contains(ms), systemSensor == .linuxACPI || systemSensor == .windowsPMI else {
          throw FleetTools.corrupt
        }
      }
      if let share = sensorFraction {
        guard (0...1).contains(share), systemSensor == nil, sensorSeconds == nil else { throw FleetTools.corrupt }
      }
      if let seconds = sensorSeconds {
        guard seconds.isFinite, seconds >= 0, averagingMilliseconds == nil else { throw FleetTools.corrupt }
      }
    }

    private static func slot(_ query:FleetToolQuery) -> String? {
      switch query.name {
      case .impactLive: return "power"
      case .impact: return query.selections?["--at"] == nil ? "powerEnergy":"power"
      default: return nil
      }
    }
    func matches(_ query:FleetToolQuery,platform:String) -> Bool {
      guard let key = Self.slot(query),
            (key == "powerEnergy") == (sensorSeconds != nil || taskCPUWh != nil),
            (taskCPUW == nil && taskCPUWh == nil) || platform == "macOS" else { return false }
      return systemSensor?.matches(platform:platform) ??
        (sensorFraction != nil || sensorSeconds != nil || taskCPUW != nil || taskCPUWh != nil)
    }

    /// Called after the reporter's normal allowlist and numeric validation.
    /// A controller without the extension still gets the complete interval.
    static func extract(from report:inout ObjectMap,query:FleetToolQuery,platform:String) throws -> Self? {
      guard let key = slot(query), var measurement = report[key] as? ObjectMap else { return nil }
      let fields = measurement.filter { allowed.contains($0.key) }
      guard !fields.isEmpty else { return nil }
      guard let evidence:Self = PowerWire.decode(fields), evidence.matches(query,platform:platform) else {
        throw FleetTools.corrupt
      }
      for name in fields.keys { measurement.removeValue(forKey:name) }
      report[key] = measurement
      return evidence
    }

    /// Every live and cached read checks the legacy projection first, then
    /// binds the extension to its exact measurement before rendering.
    static func restore(_ evidence:Self?,in report:inout ObjectMap,query:FleetToolQuery) throws {
      guard let key = slot(query), var measurement = report[key] as? ObjectMap else {
        if evidence != nil { throw FleetTools.corrupt }
        return
      }
      guard allowed.isDisjoint(with:measurement.keys) else { throw FleetTools.corrupt }
      guard let evidence else { return }
      let fields = PowerWire.object(evidence)
      guard !fields.isEmpty else { throw FleetTools.corrupt }
      for (name,value) in fields { measurement[name] = value }
      if key == "power" {
        guard let sample = PowerSample.checked(measurement),
              evidence.systemSensor == nil || sample.source == .device,
              evidence.sensorFraction == nil || sample.source == .mixed else { throw FleetTools.corrupt }
        report[key] = sample.json
      } else {
        guard let from = report["from"] as? Int, let until = report["until"] as? Int,
              let energy = PowerEnergy.checked(measurement,from:from,until:until),
              evidence.sensorSeconds.map({ $0 <= energy.seconds+0.000001 }) ?? (evidence.taskCPUWh != nil),
              evidence.systemSensor == nil || (energy.sources == [.device] && abs((evidence.sensorSeconds ?? -1)-energy.seconds) <= 0.000001)
        else { throw FleetTools.corrupt }
        report[key] = energy.json
      }
    }
  }
}
