import Foundation

/// Reuse the normal single-use preview, apply and audit path. Availability
/// can only be learned from a current authorized inventory on this controller.
enum FleetToolUpgrade {
  struct Updater {
    let action:(String) throws -> (installed:String,method:String)
    let start:(String,String,String) throws -> Void
    static let local = Self(action:{ try ToolUpdate.action($0) },
                            start:{ try ToolUpdate.start($0,installed:$1,method:$2) })
  }

  struct Approval:Codable,Equatable {
    let grant:String, version:String, installed:String, method:String
    let observed:Int, until:Int

    func valid(tool:String,at now:Int) -> Bool {
      FleetID.valid(grant) && FleetToolUpgrade.supports(version) && ToolUpdate.canPush(method,tool:tool) &&
        DeveloperDiagnostics.validInstallation(tool,installed) && DeveloperDiagnostics.safeVersion(installed) &&
        (1...4_102_444_800).contains(observed) && observed <= now+5 &&
        until > max(now,observed) && until <= observed+91
    }
  }

  static let requirement = "Use a current direct reporter running AgentMeter 0.9.3 or later. Recheck its software with administrator access and the insights and tool-updates grants."
  static func supports(_ release:String?) -> Bool {
    guard let release, FleetID.validVersion(release), let order = ReleaseVersion.compare(release,"0.9.3") else { return false }
    return order >= 0
  }

  static func supported(method:String,tool:String,platform:String) -> Bool {
    ToolUpdate.canPush(method,tool:tool) && (platform == "Windows" ? method == "winget" :
      (platform == "Linux" || platform == "macOS") && method != "winget")
  }

  // Only the reporting owner resolves installation metadata. Return a
  // closed method name for a known version. Review checks the owner again.
  static func methods(_ versions:[String:String],platform:String,
                      resolve:(String,String) -> String? = { ToolUpdate.resolve($0,installed:$1,verify:false)?.method }) -> [String:String]? {
    var found = [String:String]()
    for (id,installed) in versions where DeveloperDiagnostics.validInstallation(id,installed) &&
      DeveloperDiagnostics.safeVersion(installed) && ToolUpdate.validID(id) {
      if let method = resolve(id,installed), supported(method:method,tool:id,platform:platform) { found[id] = method }
    }
    return found.isEmpty ? nil:found
  }

  private static func destination(_ machine:String,now:Int) throws -> FleetExchange.Destination {
    guard FleetID.valid(machine), let policy = try FleetPolicy.load(),
          let alias = policy.devices.first(where:{ $0.value.machineID == machine && !$0.value.revoked })?.key
    else { throw FleetOperator.unavailable }
    let destination = try FleetExchange.Destination(alias,now:now,mutation:true)
    guard destination.target == machine else { throw FleetOperator.changed }
    return destination
  }

  struct Offer {
    let approval:Approval
    let retryAt:Int?
  }

  /// Cached only. A folder copy, linked hub, missing version, partial
  /// collection or ordinary Insights receipt cannot authorize an action.
  private static func inventory(_ destination:FleetExchange.Destination,now:Int) throws -> [String:Offer] {
    let missing = EngineFailure(requirement,2)
    guard destination.role == .administrator, let device = destination.device,
          let release = destination.report?.agentMeterVersion, supports(release),
          let binding = try? FleetTools.Binding(destination.alias,expected:destination.target),
          binding.actor == destination.actor, binding.device == device, binding.live(now),
          binding.report?.partial == false, binding.report?.agentMeterVersion == release,
          let receipt = try? FleetToolCache.read(binding,query:FleetToolQuery(name:.doctor),now:now),
          receipt.toolUpdates == true, receipt.version == release, let methods = receipt.toolMethods,
          let checked = try? receipt.result(binding:binding,source:"cached",now:now),
          let metadata = checked["fleet"] as? ObjectMap, metadata["stale"] as? Bool == false,
          let until = metadata["freshUntil"] as? Int, let observed = metadata["observedAt"] as? Int,
          let doctor = checked["doctor"] as? ObjectMap, doctor["asOf"] as? Int == observed,
          let tools = doctor["tools"] as? [String:String] else { throw missing }
    var result = [String:Offer]()
    for (tool,method) in methods {
      guard let installed = tools[tool] else { throw missing }
      let proof = Approval(grant:receipt.grant,version:release,installed:installed,method:method,observed:observed,until:until)
      if proof.valid(tool:tool,at:now) {
        let retry = receipt.toolRetryAt?[tool].flatMap { $0 > now ? $0:nil }
        result[tool] = Offer(approval:proof,retryAt:retry)
      }
    }
    return result
  }

  static func approval(_ destination:FleetExchange.Destination,change:FleetChange,now:Int) throws -> Approval {
    guard change.operation == .updateTool, change.valid, let tool = change.value,
          let result = try inventory(destination,now:now)[tool] else { throw EngineFailure(requirement,2) }
    try ToolUpdate.requireReady(result.retryAt,now:now)
    return result.approval
  }

  static func offers(machine:String,now:Int) -> [String:Offer] {
    (try? inventory(destination(machine,now:now),now:now)) ?? [:]
  }

  static func available(machine:String,now:Int) -> Bool {
    !availableTools(machine:machine,now:now).isEmpty
  }

  static func availableTools(machine:String,now:Int) -> [String] {
    offers(machine:machine,now:now).filter { $0.value.retryAt == nil }.keys.sorted()
  }

  static func preview(machine:String,tool:String,now:Int,
                      transport:FleetExchange.Transport = FleetExchange.send) throws -> FleetTicket {
    guard ToolUpdate.validID(tool) else { throw FleetTools.invalid }
    let host = try destination(machine,now:now)
    guard let device = host.device else { throw FleetOperator.unavailable }
    let options = try FleetControlCommand.Options(["preview",host.alias,"update-tool",tool,"--expected-id",machine])
    let result = try FleetExchange.execute(options,now:now,transport:transport)
    guard let id = result["request"] as? String else { throw FleetOperator.changed }
    let ticket = try FleetJournal(write:false).plan(id,binding:device.revision)
    guard ticket.target == machine, ticket.actor == host.actor, ticket.phase == .prepared,
          ticket.change == FleetChange(operation:.updateTool,value:tool) else { throw FleetOperator.changed }
    return ticket
  }

  static func apply(machine:String,tool:String,review:String,now:Int,
                    transport:FleetExchange.Transport = FleetExchange.send) throws -> FleetTicket {
    guard FleetID.valid(review), ToolUpdate.validID(tool) else { throw FleetTools.invalid }
    let host = try destination(machine,now:now)
    guard let device = host.device else { throw FleetOperator.unavailable }
    let journal = try FleetJournal(write:false)
    let prior = try journal.plan(review,binding:device.revision)
    guard prior.target == machine, prior.actor == host.actor, prior.phase == .prepared,
          prior.change == FleetChange(operation:.updateTool,value:tool) else { throw FleetOperator.changed }
    let options = try FleetControlCommand.Options(["apply",host.alias,review,"--apply"])
    _ = try FleetExchange.execute(options,now:now,transport:transport,expectedUpgrade:prior)
    let result = try journal.plan(review,binding:device.revision)
    guard prior.matches(result), result.phase == .verified || result.phase == .uncertain else { throw FleetOperator.uncertain }
    return result
  }
}
