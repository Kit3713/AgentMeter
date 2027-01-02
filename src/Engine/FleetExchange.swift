import Foundation

/// No listener. A dedicated SSH key's forced command supplies the actor on the
/// target. A normal shell receiving "manage exchange" has no such command.
struct FleetRequest: Codable, Equatable {
  enum Kind: String, Codable { case preview, apply, status, sync, inspect, notice, privateReview = "private-review" }
  // An absent format requests the original 0.8.0 report shape. A 0.8.0
  // reporter ignores this optional field and returns that shape as usual.
  enum InspectionFormat:Int,Codable { case expanded = 2 }

  var schema = 1
  let kind: Kind, id: String, actor: String, target: String, at: Int
  var change: FleetChange?
  var recover: String?
  var since: Int?
  var until: Int?
  var usage = false
  // Absent on v1 history and usage requests. Older reporters can still
  // return their aggregate-only page when the extension is requested.
  var details: Bool?
  var tool: FleetToolQuery?
  var inspectionFormat:InspectionFormat?
  // 0.8.1 understands only format 2. Its decoder ignores an unfamiliar
  // sibling field and returns its original quota windows unchanged.
  var quotaPace:Bool?
  // Older controllers validate the exact nested days schema. Only send
  // aggregate hour cells for an explicitly selected account explanation.
  var quotaHours:Bool?
  // A controller must understand the distinction between an empty process
  // scan and missing counters before a reporter sends the status.
  var resourceScope:Bool?
  // Only send nested allocation details to controllers that can validate them.
  var retainedStorage:Bool?
  var energyBudget:Bool?
  // Requested only on an explicit per-app privacy check. Older hosts
  // ignore this field and supply their existing developer report.
  var aiPrivacy:Bool?
  // Only a viewer that understands the 0.9.5 closed vocabularies may
  // request them. The independent privacy grant remains mandatory.
  var reviewCategories:Bool?
  // Request updater metadata only for an administrator's direct inventory.
  var toolUpdates:Bool?
  // A request for one fixed, signed version probe. No executable names,
  // paths, arguments or publisher URLs are accepted from a viewer.
  var inspectAgy:Bool?
  // Only for a reviewed remote updater. The reporter compares this copy
  // of the exact prepared operation with its independently stored ticket.
  var toolApproval:FleetToolUpgrade.Approval?
  var toolReview:FleetTicket?
  // These are only public fingerprints. No viewer-selected keys or paths.
  var alertPin:String?
  var alertCheck:String?
  // Opt into optional, encrypted process-sample age and coverage metadata.
  var alertBasis:Bool?
  // "begin" requests a private attention check. Subsequent calls carry
  // only the public ID of that verified report, never its in-memory key.
  var alertFollow:String?
  // Only a new encrypted fetch can request the longer observation history.
  var alertHistory:Bool?
  var wantsDetails: Bool { details == true }

  var valid: Bool {
    if let alertHistory, !alertHistory || kind != .privateReview || alertCheck != nil || alertFollow != nil {
      return false
    }
    if kind == .notice && actor == target { return false }
    if kind == .privateReview {
      guard let alertPin, GuardPublicKey.validPin(alertPin), actor != target,
            alertBasis != false,alertCheck.map(GuardPublicKey.validPin) != false else { return false }
      if let alertFollow {
        guard alertCheck == nil, alertBasis == true, alertFollow == "begin" ||
          (FleetID.valid(alertFollow) && alertFollow != id) else { return false }
      }
    } else if alertPin != nil || alertCheck != nil || alertBasis != nil || alertFollow != nil { return false }
    if let reviewCategories, !reviewCategories || kind != .inspect || aiPrivacy != true { return false }
    guard schema == 1, (1...4_102_444_800).contains(at),
          [id, actor, target].allSatisfy(FleetID.valid) else { return false }
    if let toolReview {
      guard kind == .apply, toolReview.change.operation == .updateTool, toolReview.valid,
            toolReview.id == id, toolReview.actor == actor, toolReview.target == target,
            toolReview.phase == .prepared, toolReview.issued <= at+10, toolReview.expires > at,
            let toolApproval, toolApproval.until >= toolReview.expires,
            toolApproval.grant == toolReview.grant, toolApproval.installed == toolReview.effect.before,
            toolApproval.method == toolReview.effect.after else { return false }
    }
    if let toolApproval {
      guard actor != target, let item = change ?? toolReview?.change, item.operation == .updateTool,
            (kind == .preview || (kind == .apply && toolReview != nil)),
            let tool = item.value, toolApproval.valid(tool:tool,at:at) else { return false }
    } else if change?.operation == .updateTool || toolReview != nil { return false }
    if kind == .inspect {
      guard let tool, tool.valid(at:at) else { return false }
      if let quotaPace {
        guard quotaPace, inspectionFormat == .expanded, tool.supportsQuotaPace else { return false }
      }
      if tool.explainQuota && quotaPace != true { return false }
      if let quotaHours, !quotaHours || !tool.supportsQuotaHours { return false }
      if let resourceScope {
        guard resourceScope, inspectionFormat == .expanded, tool.supportsResourceScope else { return false }
      }
      if let retainedStorage {
        guard retainedStorage, inspectionFormat == .expanded, tool.supportsRetainedStorage else { return false }
      }
      if let aiPrivacy {
        guard aiPrivacy, inspectionFormat == .expanded, tool.name == .doctor else { return false }
      }
      if let toolUpdates {
        guard toolUpdates, inspectionFormat == .expanded, tool.name == .doctor else { return false }
      }
      if let inspectAgy {
        guard inspectAgy, toolUpdates == true, aiPrivacy == nil else { return false }
      }
      if let energyBudget {
        guard energyBudget, inspectionFormat == .expanded, tool.supportsEnergyBudget else { return false }
      }
      if inspectionFormat == nil && (((tool.name == .impact || tool.name == .disk) && tool.details) || tool.wholeSamples) {
        return false
      }
      return actor != target && change == nil && recover == nil && since == nil && until == nil
        && !usage && details == nil
    }
    guard tool == nil, inspectionFormat == nil, quotaPace == nil, quotaHours == nil, resourceScope == nil,
          retainedStorage == nil, energyBudget == nil, aiPrivacy == nil, toolUpdates == nil, inspectAgy == nil else { return false }
    if kind == .sync {
      guard let since, let until, since >= 0, until > since,
            until <= at, until - since <= 86_400, since % 60 == 0, until % 60 == 0 else { return false }
      return change == nil && recover == nil && since >= at - FleetTimeline.retention - 60 &&
        (details == nil || (wantsDetails && usage))
    }
    guard since == nil, until == nil, !usage, details == nil else { return false }
    if kind == .preview {
      if let recover { return change == nil && FleetID.valid(recover) }
      return change?.valid == true
    }
    return change == nil && recover == nil
  }

  static let prefix = "agentmeter manage exchange "

  /// The public IDs and typed parameters are data, never executable command
  /// fragments. The alphabet excludes shell metacharacters on every target.
  func command() throws -> String {
    guard valid else { throw FleetOperator.denied }
    let bytes = try JSONEncoder().encode(self)
    let token = bytes.base64EncodedString().replacingOccurrences(of:"+",with:"-")
      .replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
    guard token.utf8.count <= 2048 else { throw FleetOperator.denied }
    return Self.prefix + token
  }

  static func read(_ command: String, actor: String) throws -> Self {
    guard command.hasPrefix(prefix), command.utf8.count <= prefix.utf8.count + 2048,
          FleetID.valid(actor) else { throw FleetOperator.denied }
    let token = String(command.dropFirst(prefix.count))
    guard !token.isEmpty, token.utf8.allSatisfy({ byte in
      (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || byte == 45 || byte == 95
    }) else { throw FleetOperator.denied }
    let base64 = token.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
      + String(repeating:"=",count:(4 - token.utf8.count % 4) % 4)
    guard let bytes = Data(base64Encoded:base64), let request = try? JSONDecoder().decode(Self.self,from:bytes),
          request.valid, request.actor == actor, request.actor != request.target else { throw FleetOperator.denied }
    return request
  }
}

struct FleetResponse: Codable {
  let schema: Int, id: String, actor: String, target: String, at: Int
  var ticket: FleetTicket?
  var page: FleetSync.Page?
  var detailDenied: Bool?
  var inspection: FleetInspection?
  var toolDenied: Bool?
  var archiveBusy: Bool?
  var alertEnvelope:GuardEnvelope?
  var notice:GuardNotice.Receipt?

  init(_ request: FleetRequest, now: Int) {
    schema = 1
    id = request.id
    actor = request.actor
    target = request.target
    at = now
  }

  private func bound(to request:FleetRequest, now:Int) -> Bool {
    (request.kind == .privateReview || alertEnvelope == nil) && (request.kind == .notice || notice == nil) &&
      schema == 1 && id == request.id && actor == request.actor && target == request.target &&
      at >= request.at - 10 && at <= now + 10
  }

  func refusedDetails(_ request:FleetRequest, now:Int) -> Bool {
    request.wantsDetails && detailDenied == true && page == nil && ticket == nil &&
      inspection == nil && toolDenied == nil && archiveBusy == nil && bound(to:request,now:now)
  }

  func refusedTool(_ request:FleetRequest, now:Int) -> Bool {
    request.kind == .inspect && toolDenied == true && inspection == nil && page == nil &&
      ticket == nil && detailDenied == nil && archiveBusy == nil && bound(to:request,now:now)
  }

  func busyArchive(_ request:FleetRequest, now:Int) -> Bool {
    request.kind == .preview && request.change?.operation.scope == .archiveControl &&
      archiveBusy == true && toolDenied == nil && detailDenied == nil && inspection == nil &&
      page == nil && ticket == nil && bound(to:request,now:now)
  }

  func matches(_ request: FleetRequest, now: Int) -> Bool {
    guard detailDenied == nil, toolDenied == nil, archiveBusy == nil, bound(to:request,now:now) else { return false }
    if request.kind == .notice {
      return request.valid && ticket == nil && page == nil && inspection == nil &&
        notice?.valid(for:request,now:max(now,at)) == true
    }
    if request.kind == .privateReview {
      return request.valid && ticket == nil && page == nil && inspection == nil &&
        alertEnvelope?.matches(request,now:max(now,at)) == true
    }
    if request.kind == .inspect {
      return ticket == nil && page == nil && inspection?.matches(request,at:at,now:now) == true
    }
    guard inspection == nil else { return false }
    if request.kind == .sync {
      return ticket == nil && page?.matches(request) == true && (page?.details?.expiresAt ?? Int.max) > max(now,at)
    }
    guard let item = ticket, page == nil, item.valid,
          item.id == id, item.actor == actor, item.target == target else { return false }
    if request.kind == .preview {
      guard item.phase == .prepared, item.issued == at,
            item.expires > now, item.instance == nil else { return false }
      if let approval = request.toolApproval {
        guard item.grant == approval.grant, item.effect.before == approval.installed, item.effect.after == approval.method,
              item.expires <= approval.until else { return false }
      }
      if let change = request.change { return item.change == change }
      return request.recover != nil
    }
    return request.kind != .apply || item.phase == .verified || item.phase == .uncertain
  }
}

enum FleetExchange {
  typealias Transport = (_ channel: String, _ request: FleetRequest) throws -> FleetResponse

  static func send(_ channel: String, _ request: FleetRequest) throws -> FleetResponse {
    try send(channel,request,timeout:nil)
  }

  static func send(_ channel:String, _ request:FleetRequest, timeout:TimeInterval?) throws -> FleetResponse {
    let peer = FleetPeer(host:channel, windows:false, models:false)
    guard peer.valid else { throw FleetOperator.unavailable }
    guard case .success(let bytes) = peer.request(control:request,controlTimeout:timeout),
          let response = try? JSONDecoder().decode(FleetResponse.self,from:bytes) else {
      throw EngineFailure("Check the restricted SSH channel and the target's grant and audit.", 2)
    }
    return response
  }

  static func serve(_ options: FleetControlCommand.Options, now: Int) throws -> [String:Any] {
    try options.check(1)
    let actor = options.positional[0]
    let env = ProcessInfo.processInfo.environment
    guard env["SSH_CONNECTION"] != nil, let command = env["SSH_ORIGINAL_COMMAND"] else {
      throw FleetOperator.denied
    }
    let request = try FleetRequest.read(command, actor:actor)
    let reply = try answer(request,boundActor:actor,now:now)
    guard let data = try JSONSerialization.jsonObject(with:JSONEncoder().encode(reply)) as? [String:Any] else {
      throw FleetOperator.uncertain
    }
    return data
  }

  /// Distinguish a verified withdrawal from a broken connection. Only the
  /// controller's own bound, well-formed detail request can get this reply.
  static func answer(_ request:FleetRequest, boundActor:String, now:Int) throws -> FleetResponse {
    do { return try FleetOperator.receive(request,boundActor:boundActor,now:now,reportWithdrawal:true) }
    catch let error as EngineFailure where request.kind == .preview &&
        request.change?.operation.scope == .archiveControl && error.message == FleetArchiveAction.busy.message {
      var reply = FleetResponse(request,now:now)
      reply.archiveBusy = true
      return reply
    }
  }

  struct Destination {
    let alias: String
    let actor: String
    let target: String
    let role: FleetRole
    let suspended: Bool
    let device: FleetDevice?
    let report: MachineReport?

    init(_ name: String, now: Int, mutation: Bool) throws {
      guard let policy = try FleetPolicy.load() else { throw FleetOperator.unavailable }
      self.actor = policy.machineID
      self.suspended = policy.suspended
      self.alias = name.lowercased()
      if alias == "@local" {
        guard let grant = policy.grants[actor], grant.expires > now else { throw FleetOperator.denied }
        self.target = actor
        self.role = grant.role
        self.device = nil
        self.report = nil
        return
      }
      let key = name.lowercased()
      guard let device = policy.devices[key], !device.revoked,
            let peer = FleetHub.list().first(where: { $0.id == key && $0.hub != true }),
            !FleetHub.paused(peer),
            let row = MachineReport.read(FleetHub.file(peer)), row.fresh(now),
            row.machineID == device.machineID, row.id == peer.id, policy.accepts(row),
            (row.platform == "Windows") == peer.windows, (!mutation || !row.partial) else {
        throw FleetOperator.unavailable
      }
      self.target = device.machineID
      self.role = device.role
      self.device = device
      self.report = row
    }

    func checkBinding(now: Int, mutation: Bool, automatic: Bool = false) throws {
      let current = try Self(alias, now:now, mutation:mutation)
      guard !automatic || !current.suspended, current.actor == actor, current.target == target, current.device == device else {
        throw FleetOperator.changed
      }
    }
  }

  static func execute(_ options: FleetControlCommand.Options, now: Int,
                      transport: Transport = send, runtime: FleetRuntime = .local,
                      expectedUpgrade:FleetTicket? = nil) throws -> [String:Any] {
    guard let name = options.positional.first else { throw EngineFailure(FleetControlCommand.help) }
    let action = options.action
    if expectedUpgrade != nil && action != "apply" { throw FleetOperator.changed }
    let destination = try Destination(name, now:now, mutation:action != "status")
    let actor = destination.actor, target = destination.target
    let journal = try FleetJournal()
    let binding = destination.device?.revision ?? target
    let request: FleetRequest
    var prior: FleetTicket?
    switch action {
    case "preview":
      let count = options.positional.count
      let invalid = EngineFailure(FleetControlCommand.help)
      guard (2...6).contains(count), let op = FleetChange.Operation(rawValue:options.positional[1]) else { throw invalid }
      try options.check(count,op == .timerSet ? FleetTimerAction.fields : ["--expected-id"])
      if let expected = options.values["--expected-id"], expected != target { throw FleetOperator.changed }
      let fields = options.positional.dropFirst(2)
      let value:String?
      switch op {
      case .folderSchedule,.folderScan,.incidentAck,.hardwareCost,.powerCalibration:
        guard fields.allSatisfy({ !$0.isEmpty && !$0.contains("/") }) else { throw invalid }
        value = fields.joined(separator:"/")
      default:
        guard fields.count <= 1 else { throw invalid }
        value = fields.first
      }
      let change = op == .timerSet ? try FleetTimerAction.proposed(value,options.values) : FleetChange(operation:op,value:value)
      guard change.valid else { throw EngineFailure(FleetControlCommand.help) }
      guard destination.role.maximum.contains(op.scope) else { throw FleetOperator.denied }
      if change.timerWatch?.watchesRemaining == true, destination.device != nil,
         !TimerWatch.supportsRemaining(destination.report?.agentMeterVersion) {
        throw EngineFailure(TimerWatch.remainingRequirement,2)
      }
      if op.scope == .timerControl, let host = destination.report, !FleetTools.supports090(host.agentMeterVersion) {
        throw EngineFailure("Timers require AgentMeter 0.9.0 or later on the selected machine.",2)
      }
      if let watch = change.timerWatch, let host = destination.report, !watch.supported(on:host.platform) {
        throw EngineFailure("Windows reports process transfers that can include network traffic. Choose host-writes for disk activity.",2)
      }
      let approval = op == .updateTool ? try FleetToolUpgrade.approval(destination,change:change,now:now) : nil
      request = FleetRequest(kind:.preview, id:FleetID.make(), actor:actor, target:target, at:now,
                             change:change,toolApproval:approval)
    case "recover", "apply", "status":
      try options.check(2, change:action == "apply")
      let id = options.positional[1]
      guard FleetID.valid(id), action != "apply" || options.apply else { throw EngineFailure(FleetControlCommand.help) }
      let stored = try journal.plan(id, binding:binding)
      if let expectedUpgrade, expectedUpgrade != stored { throw FleetOperator.changed }
      guard stored.actor == actor, stored.target == target, destination.role.maximum.contains(stored.change.operation.scope)
        else { throw FleetOperator.denied }
      if action == "recover" {
        guard stored.phase == .verified, let inverse = stored.recovery, inverse.valid else { throw FleetOperator.changed }
        prior = stored
        request = FleetRequest(kind:.preview,id:FleetID.make(),actor:actor,target:target,at:now,recover:id)
      } else {
        if action == "apply" {
          guard stored.phase == .prepared, stored.expires > now, stored.issued <= now + 10 else {
            throw FleetOperator.changed
          }
          if stored.change.timerWatch?.watchesRemaining == true, destination.device != nil,
             !TimerWatch.supportsRemaining(destination.report?.agentMeterVersion) {
            throw EngineFailure(TimerWatch.remainingRequirement,2)
          }
        }
        prior = stored
        let upgrade = action == "apply" && stored.change.operation == .updateTool
        let approval = upgrade ? try FleetToolUpgrade.approval(destination,change:stored.change,now:now) : nil
        request = FleetRequest(kind:action == "apply" ? .apply : .status,id:id,actor:actor,target:target,at:now,
                               toolApproval:approval,toolReview:upgrade ? stored:nil)
        guard request.valid else { throw FleetOperator.changed }
      }
    default: throw EngineFailure(FleetControlCommand.help)
    }
    if let device = destination.device {
      let start = ProcessInfo.processInfo.systemUptime
      if request.kind == .apply, var sending = prior {
        try destination.checkBinding(now:now, mutation:true)
        sending.phase = .executing
        try journal.store(sending,binding:binding,replacing:.prepared,now:now)
      }
      do {
        let reply = try transport(device.channel, request)
        let finished = now + Int(ProcessInfo.processInfo.systemUptime - start)
        if reply.busyArchive(request,now:finished) {
          try destination.checkBinding(now:finished,mutation:true)
          throw FleetArchiveAction.busy
        }
        guard reply.matches(request,now:finished), let ticket = reply.ticket,
              destination.role.maximum.contains(ticket.change.operation.scope) else { throw FleetOperator.changed }
        try destination.checkBinding(now:finished, mutation:action != "status")
        if request.kind == .preview {
          guard action != "recover" || (ticket.change == prior?.recovery && prior?.permitsRecovery(ticket.effect) == true)
            else { throw FleetOperator.changed }
          try journal.store(ticket,binding:binding,replacing:nil,now:finished)
        } else if let prior {
          guard prior.matches(ticket) else { throw FleetOperator.changed }
          if request.kind == .apply {
            try journal.store(ticket,binding:binding,replacing:.executing,now:finished)
          } else if prior.phase == .uncertain || prior.phase == .executing {
            if ticket.phase == .verified {
              try journal.store(ticket,binding:binding,replacing:prior.phase,now:finished)
            } else {
              // A delayed request may arrive after a status response. Never
              // resurrect a local single-use ticket from a remote preview.
              var value = prior.json
              value["host"] = destination.alias
              value["targetPhase"] = ticket.phase.rawValue
              return value
            }
          } else if prior.phase == .verified && ticket != prior {
            throw FleetOperator.changed
          }
        }
        return ticket.json.merging(["host":destination.alias]) { old, _ in old }
      } catch {
        if request.kind == .apply, var lost = prior {
          lost.phase = .uncertain
          try? journal.store(lost,binding:binding,replacing:.executing,now:now)
          throw FleetOperator.uncertain
        }
        try? journal.audit(request.kind.rawValue, "unavailable", actor:actor,target:target,request:request.id,now:now)
        throw error
      }
    }
    let reply = try FleetOperator.receive(request,boundActor:actor,now:now,runtime:runtime)
    guard let ticket = reply.ticket else { throw FleetOperator.uncertain }
    return ticket.json.merging(["host":"@local"]) { old, _ in old }
  }
}
