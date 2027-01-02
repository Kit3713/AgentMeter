import Foundation
import AgentMeterCore

struct FleetChange: Codable, Equatable {
  enum Operation: String, Codable, CaseIterable {
    case interval, suspend, resume, activate, load, unload
    case updateTool = "update-tool"
    case writeBudget = "write-budget", healthSchedule = "health-schedule", footprintSchedule = "footprint-schedule"
    case refreshHealth = "health-refresh", footprintScan = "footprint-scan", foldersScan = "folders-scan"
    case diskAudit = "disk-audit", folderScan = "folder-scan", clearHealth = "health-clear"
    case apiBudget = "api-budget", powerRate = "power-rate", hardwareCost = "hardware-cost"
    case kWhBudget = "kwh-budget", electricityBudget = "electricity-budget", localBudget = "local-budget"
    case powerCalibration = "power-calibration"
    case updateIndex = "update-index", backupIndex = "backup-index", pollIncidents = "poll-incidents"
    case indexRetention = "index-retention", restoreIndex = "restore-index"
    case restoreFinance = "restore-finance"
    case folderSchedule = "folder-schedule"
    case incidentAck = "incident-ack", incidentUnack = "incident-unack", incidentClear = "incident-clear"
    case timerSet = "timer-set", timerCheckIn = "timer-check-in", timerCancel = "timer-cancel"
    case timerAcknowledge = "timer-acknowledge"
    var scope: FleetCapability {
      switch self {
      case .interval: return .configuration
      case .suspend, .resume: return .maintenance
      case .activate: return .update
      case .updateTool: return .toolUpdates
      case .load, .unload: return .runtime
      case .writeBudget,.healthSchedule,.footprintSchedule,.refreshHealth,.footprintScan,.foldersScan,.diskAudit:
        return .storageControl
      case .apiBudget,.powerRate,.hardwareCost,.kWhBudget,.electricityBudget,.localBudget,.powerCalibration:
        return .costControl
      case .updateIndex,.backupIndex: return .indexControl
      case .indexRetention,.restoreIndex: return .archiveControl
      case .restoreFinance: return .financeRestore
      case .pollIncidents,.incidentAck,.incidentUnack,.incidentClear: return .incidentControl
      case .folderSchedule,.folderScan: return .storageControl
      case .clearHealth: return .storagePurge
      case .timerSet,.timerCheckIn,.timerCancel,.timerAcknowledge: return .timerControl
      }
    }

    var requiresAll:[String] {
      let grants:[FleetCapability]
      switch scope {
      case .storageControl: grants = [.storage,scope]
      case .storagePurge: grants = [.storage,.storageControl,scope]
      case .archiveControl: grants = [.insights,.indexControl,scope]
      case .financeRestore: grants = [.costs,.costControl,scope]
      case .costControl: grants = [.costs,scope]
      case .incidentControl,.indexControl,.toolUpdates: grants = [.insights,scope]
      case .timerControl: grants = [.timers,scope]
      default: grants = [scope]
      }
      return grants.map(\.rawValue).sorted()
    }

    var requiresForCosts:[String] {
      scope == .incidentControl ? [FleetCapability.costs.rawValue,FleetCapability.costControl.rawValue].sorted() : []
    }
  }
  let operation: Operation
  var value: String?
  var timerWatch:TimerWatch?
  var heartbeat:Bool?

  var valid: Bool {
    if operation != .timerSet && (timerWatch != nil || heartbeat != nil) { return false }
    switch operation {
    case .interval:
      guard let raw = value, let seconds = Int(raw) else { return false }
      return String(seconds) == raw && (60...900).contains(seconds) && seconds % 60 == 0
    case .resume, .suspend: return value == nil
    case .activate: return value.map(FleetID.validVersion) == true
    case .updateTool: return value.map { DeveloperDiagnostics.tools.contains($0) && ToolUpdate.validID($0) } == true
    case .load, .unload: return value.map(FleetRuntime.validModel) == true
    case .writeBudget,.healthSchedule,.footprintSchedule,.refreshHealth,.footprintScan,.foldersScan,.diskAudit:
      return FleetStorageAction.valid(self)
    case .apiBudget,.powerRate,.hardwareCost,.kWhBudget,.electricityBudget,.localBudget,.powerCalibration,
         .updateIndex,.backupIndex,.pollIncidents: return FleetFinanceAction.valid(self)
    case .indexRetention,.restoreIndex: return FleetArchiveAction.valid(self)
    case .restoreFinance: return FleetFinanceRestore.valid(self)
    case .folderSchedule,.folderScan,.clearHealth,.incidentAck,.incidentUnack,.incidentClear:
      return FleetSelectionAction.valid(self)
    case .timerSet,.timerCheckIn,.timerCancel,.timerAcknowledge:
      return FleetTimerAction.valid(self)
    }
  }

  var description: String {
    switch operation {
    case .interval: return "Seconds between automatic SSH polls. Reports expire independently after 150 seconds."
    case .suspend: return "Suspend automatic SSH polls here. Running jobs and explicit refreshes continue."
    case .resume: return "Resume automatic polling of already configured SSH peers on this machine."
    case .activate: return "Select an approved, staged Linux CLI version for subsequent launches. No process restart."
    case .updateTool: return "Start the selected tool’s supported updater on this machine. It can download and install software. Recheck the installed version afterward. No automatic rollback."
    case .load: return "Load an installed model in the maintenance-controlled LM Studio instance. Clients keep their selections."
    case .unload: return "Release only the named LM Studio instance under an active maintenance interlock."
    case .writeBudget: return "Change the weekly write warning threshold in decimal TB. No workload will be stopped."
    case .healthSchedule: return "Set the hours between local drive checks. Checks can wake a drive. Off returns to manual checks."
    case .footprintSchedule: return "Set the hours between metadata scans of known AI data. Off returns to manual scans."
    case .refreshHealth: return "Request a single drive health check. This can wake a drive. Inspect Drive health afterward."
    case .footprintScan: return "Measure supported AI data using file metadata. Inspect AI tool folders afterward."
    case .foldersScan: return "Measure the registered folders using file metadata within a shared time budget."
    case .folderScan: return "Measure one registered folder using file metadata within the selected time budget."
    case .clearHealth: return "Permanently forget all imported drive readings on this machine. Original reports and native readings stay in place. Re-import the original files to restore them."
    case .diskAudit: return "Run one bounded disk check using existing access. Windows can collect system disk events. Only measured totals and masked tool chains are returned."
    case .apiBudget: return "Update the monthly API-equivalent budget in USD on this host."
    case .kWhBudget: return "Set a monthly local AI energy budget in kWh. It never stops jobs."
    case .electricityBudget: return "Set a monthly electricity budget in USD for local AI on this host."
    case .localBudget: return "Set a monthly operating budget in USD for local AI electricity and allocated hardware."
    case .powerCalibration: return "Set idle and full CPU watts for local AI energy estimates. Exclude discrete GPU load. Use off to clear both."
    case .powerRate: return "Update the electricity price in USD per kWh used for local cost estimates."
    case .hardwareCost: return "Update the purchase cost, lifetime and AI allocation used for local hardware estimates."
    case .updateIndex: return "Run one bounded import from the configured local sources without contacting providers."
    case .backupIndex: return "Make a local backup of the host's archive. No archive files are transferred."
    case .indexRetention: return "Change retention and remove older indexed records on the target after a verified backup. Source files are unchanged."
    case .restoreIndex: return "Replace the target archive with the selected local backup. A verified recovery copy is required."
    case .restoreFinance: return "Replace the selected machine’s cost settings or price history from its own backup. A verified recovery copy is required."
    case .pollIncidents: return "Poll findings once and update their cooldown. Cost findings require both costs and costs-control."
    case .folderSchedule: return "Change the hours between checks of one registered folder. Off returns to manual scans."
    case .incidentAck:
      let seconds = FleetSelectionAction.acknowledgement(value)?.seconds ?? 3600
      return "Mute this current finding for \(seconds) seconds on the reporting machine."
    case .incidentUnack: return "Resume notifications for this acknowledged finding."
    case .incidentClear: return "Dismiss one recovered finding. An active finding cannot be cleared."
    case .timerSet:
      return "Start one timer on the selected computer. Conditions also require insights. Names remain local."
    case .timerCheckIn: return "Restart one active timer with its existing duration and rule. Conditions also require insights."
    case .timerCancel: return "Cancel one active timer on the selected computer. Conditions also require insights."
    case .timerAcknowledge: return "Acknowledge one expired timer on the selected computer. Conditions also require insights."
    }
  }
}

struct FleetEffect: Codable, Equatable {
  let before: String
  let after: String
  var recovery: FleetChange?
  var runtime: FleetRuntime.Evidence?
  var financeRevision:String?
  var archive:FleetArchiveEvidence?
  var financeRestore:FleetFinanceEvidence?
  var timer:FleetTimerEvidence?

  func valid(for change: FleetChange) -> Bool {
    guard change.valid, before != after, recovery?.valid != false else { return false }
    if change.operation.scope != .costControl && financeRevision != nil { return false }
    guard (change.operation.scope == .archiveControl) == (archive != nil) else { return false }
    guard (change.operation.scope == .financeRestore) == (financeRestore != nil) else { return false }
    guard (change.operation.scope == .timerControl) == (timer != nil) else { return false }
    switch change.operation {
    case .interval:
      return after == change.value && recovery == FleetChange(operation:.interval, value:before) && runtime == nil
    case .suspend:
      return before == "polling" && after == "suspended" && recovery == FleetChange(operation:.resume) && runtime == nil
    case .resume:
      return before == "suspended" && after == "polling" && recovery == FleetChange(operation:.suspend) && runtime == nil
    case .activate:
      return FleetID.validVersion(before) && after == change.value &&
        recovery == FleetChange(operation:.activate,value:before) && runtime == nil
    case .updateTool:
      guard let tool = change.value, recovery == nil, runtime == nil,
            DeveloperDiagnostics.validInstallation(tool,before), DeveloperDiagnostics.safeVersion(before) else { return false }
      return ToolUpdate.canPush(after,tool:tool)
    case .load, .unload:
      return runtime?.valid(for:change) == true && before == (change.operation == .load ? "unloaded" : "loaded")
        && after == (change.operation == .load ? "loaded" : "unloaded")
    case .writeBudget,.healthSchedule,.footprintSchedule,.refreshHealth,.footprintScan,.foldersScan,.diskAudit:
      return FleetStorageAction.validate(self,for:change)
    case .apiBudget,.powerRate,.hardwareCost,.kWhBudget,.electricityBudget,.localBudget,.powerCalibration,
         .updateIndex,.backupIndex,.pollIncidents: return FleetFinanceAction.validate(self,for:change)
    case .indexRetention,.restoreIndex: return FleetArchiveAction.validate(self,for:change)
    case .restoreFinance: return FleetFinanceRestore.validate(self,for:change)
    case .folderSchedule,.folderScan,.clearHealth,.incidentAck,.incidentUnack,.incidentClear:
      return FleetSelectionAction.validate(self,for:change)
    case .timerSet,.timerCheckIn,.timerCancel,.timerAcknowledge:
      return FleetTimerAction.validate(self,for:change)
    }
  }
}

struct FleetTicket: Codable, Equatable {
  enum Phase: String, Codable { case prepared, executing, verified, uncertain }
  let id: String, actor: String, target: String
  let issued: Int, expires: Int
  let grant: String, revision: String, nextRevision: String
  let change: FleetChange
  let effect: FleetEffect
  var phase = Phase.prepared
  var instance: String?
  var measurement: FleetStorageReceipt?
  var archiveReceipt:FleetArchiveReceipt?
  var financeReceipt:FleetFinanceReceipt?
  var timerReceipt:FleetTimerReceipt?
  var toolRetryAt:Int?

  private var retryValid:Bool {
    guard let toolRetryAt else { return true }
    guard change.operation == .updateTool,phase == .verified || phase == .uncertain,
          (1...4_102_444_800).contains(issued),expires > issued,expires <= issued+120 else { return false }
    return toolRetryAt > issued && toolRetryAt <= expires+ToolUpdate.retryInterval
  }

  private var archiveValid:Bool {
    guard phase == .verified, change.operation.scope == .archiveControl else { return archiveReceipt == nil }
    guard let receipt = archiveReceipt, let reviewed = effect.archive else { return false }
    return receipt.valid(for:change,from:issued,until:expires) && receipt.matches(reviewed)
  }

  private var financeValid:Bool {
    guard phase == .verified, change.operation == .restoreFinance else { return financeReceipt == nil }
    guard let receipt = financeReceipt, let reviewed = effect.financeRestore else { return false }
    return receipt.valid(for:change,from:issued,until:expires) && receipt.matches(reviewed)
  }

  var valid: Bool {
    (change.operation != .updateTool || (actor != target && instance == nil && measurement == nil)) &&
      retryValid && archiveValid && financeValid && [id, actor, target, grant, revision, nextRevision].allSatisfy(FleetID.valid) &&
      (1...4_102_444_800).contains(issued) && expires > issued && expires <= issued + 120 &&
      effect.valid(for:change) && FleetTimerAction.validate(self) && (effect.runtime.map { $0.machineID == target } ?? true) &&
      (instance.map(FleetRuntime.validModel) ?? true) &&
      (measurement.map { phase == .verified && $0.valid(for:change,from:issued,until:expires) } ??
        (phase != .verified || !FleetStorageAction.oneShot(change.operation))) &&
      (phase != .verified || (change.operation.scope == .runtime) == (instance != nil))
  }

  var recovery: FleetChange? {
    if change.operation == .load, let instance { return FleetChange(operation:.unload, value:instance) }
    return effect.recovery
  }

  func permitsRecovery(_ candidate: FleetEffect) -> Bool {
    guard phase == .verified, effect.after == candidate.before, effect.before == candidate.after else { return false }
    if let original = effect.runtime {
      guard let current = candidate.runtime, current.model == original.model,
            current.context == original.context, current.machineID == original.machineID,
            current.lease != original.lease else { return false }
      if change.operation == .load && current.instance != instance { return false }
    }
    return true
  }

  var json: [String:Any] {
    var result: [String:Any] = [
      "request":id, "target":target, "operation":change.operation.rawValue,
      "issued":issued, "expires":expires, "required":change.operation.scope.rawValue,
      "before":effect.before, "after":effect.after, "effect":change.description,
      "phase":phase.rawValue, "applied":phase == .verified,
      "recovery":recovery?.operation.rawValue as Any? ?? NSNull()
    ]
    if let value = change.value { result["value"] = value }
    if change.operation == .updateTool {
      result["requiresAll"] = change.operation.requiresAll
      result["installationVerified"] = false
      result["retryAt"] = toolRetryAt
      if phase == .verified {
        result["launched"] = true
        result["note"] = "Updater started. Recheck the installed version after it finishes."
      }
    }
    if let instance { result["instance"] = instance }
    if let measurement { result["measurement"] = measurement.json }
    if let archive = effect.archive { result["archive"] = archive.json }
    if let receipt = archiveReceipt { result["archiveReceipt"] = receipt.json }
    if let review = effect.financeRestore { result["financeRestore"] = review.json }
    if let receipt = financeReceipt { result["financeReceipt"] = receipt.json }
    if let timer = effect.timer {
      result["timer"] = timer.json
      result["requiresAll"] = timer.permissions.map(\.rawValue).sorted()
    }
    if let timerReceipt { result["timerReceipt"] = timerReceipt.json }
    if let runtime = effect.runtime { result["workload"] = runtime.json }
    if phase == .uncertain || phase == .executing {
      result["warning"] = "Outcome uncertain. Check the target and audit. Do not retry automatically."
    }
    return result
  }

  func matches(_ other: FleetTicket) -> Bool {
    if phase == .verified, other.phase == .verified, timerReceipt != other.timerReceipt { return false }
    if phase == other.phase,toolRetryAt != other.toolRetryAt { return false }
    var preview = other
    preview.phase = phase
    preview.instance = instance
    preview.measurement = measurement
    preview.archiveReceipt = archiveReceipt
    preview.financeReceipt = financeReceipt
    preview.timerReceipt = timerReceipt
    preview.toolRetryAt = toolRetryAt
    return self == preview
  }
}

/// Both endpoints verify the authenticated actor, target, scope and lifetime.
/// Only the managed host decides the preconditions. The controller never
/// transmits a script or a copy of its local policy.
enum FleetOperator {
  static let unavailable = EngineFailure("Target is unavailable, paused, unenrolled or its identity changed.", 2)
  static let denied = EngineFailure("This controller has no current grant for that operation.", 2)
  static let changed = EngineFailure("The preview expired or the target changed. Review a new preview.", 2)
  static let uncertain = EngineFailure("Outcome uncertain. Check request status and audit before taking further action.", 2)

  static func effect(_ change: FleetChange, policy: FleetPolicy, now: Int, actor:String? = nil,
                     runtime: FleetRuntime = .local, reviewedTimer:FleetTimerEvidence? = nil,
                     updater:FleetToolUpgrade.Updater = .local) throws -> FleetEffect {
    guard change.valid else { throw EngineFailure(FleetControlCommand.help) }
    let result: FleetEffect
    switch change.operation {
    case .interval:
      let old = String(policy.pollSeconds)
      result = FleetEffect(before:old, after:change.value!, recovery:.init(operation:.interval,value:old))
    case .suspend, .resume:
      let suspend = change.operation == .suspend
      result = FleetEffect(before:policy.suspended ? "suspended" : "polling", after:suspend ? "suspended" : "polling",
                           recovery:FleetChange(operation:suspend ? .resume : .suspend))
    case .activate:
      result = try FleetUpdate.preview(change, policy: policy)
    case .updateTool:
      guard let tool = change.value else { throw denied }
      let action = try updater.action(tool)
      result = FleetEffect(before:action.installed,after:action.method)
      guard result.valid(for:change) else { throw denied }
    case .load, .unload:
      result = try runtime.preview(change, policy:policy, now:now)
    case .writeBudget,.healthSchedule,.footprintSchedule,.refreshHealth,.footprintScan,.foldersScan,.diskAudit:
      result = try FleetStorageAction.preview(change,now:now)
    case .apiBudget,.powerRate,.hardwareCost,.kWhBudget,.electricityBudget,.localBudget,.powerCalibration,
         .updateIndex,.backupIndex,.pollIncidents:
      result = try FleetFinanceAction.preview(change,now:now)
    case .indexRetention,.restoreIndex:
      result = try FleetArchiveAction.preview(change,policy:policy,actor:actor ?? policy.machineID,now:now)
    case .restoreFinance:
      result = try FleetFinanceRestore.preview(change,policy:policy,actor:actor ?? policy.machineID,now:now)
    case .folderSchedule,.folderScan,.clearHealth,.incidentAck,.incidentUnack,.incidentClear:
      result = try FleetSelectionAction.preview(change,policy:policy,actor:actor ?? policy.machineID,now:now)
    case .timerSet,.timerCheckIn,.timerCancel,.timerAcknowledge:
      result = try FleetTimerAction.preview(change,policy:policy,actor:actor ?? policy.machineID,
                                            now:now,reviewed:reviewedTimer)
    }
    guard result.valid(for:change) else { throw EngineFailure("No change is necessary.", 2) }
    return result
  }

  static func receive(_ request: FleetRequest, boundActor: String, now: Int,
                      runtime: FleetRuntime = .local,
                      updater:FleetToolUpgrade.Updater = .local,
                      reportWithdrawal: Bool = false,
                      uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) throws -> FleetResponse {
    guard request.valid, boundActor == request.actor,
          request.at >= now - 30, request.at <= now + 10 else { throw denied }
    let began = uptime()
    // Time spent probing a runtime or verifying packages counts against
    // the grant, lease and ticket. Round the partial second conservatively.
    func current() -> Int {
      let elapsed = uptime() - began
      guard elapsed >= 0, elapsed <= 3600 else { return now + 3600 }
      return now + Int(elapsed.rounded(.up))
    }
    // Waiting for the live watch must not keep an administrator from
    // withdrawing authorization. Take the policy lease only for setup
    // and final verification, before releasing any encrypted packet.
    if request.kind == .privateReview {
      return try GuardMailbox.answer(request,now:now,current:current)
    }
    if request.kind == .notice {
      return try GuardNotice.answer(request,now:now,current:current)
    }
    // The lease survives the full local precondition/apply/readback sequence.
    // It is never held by a controller while waiting on an SSH connection.
    return try IndexLease.withLock(FleetPolicy.file) {
      guard let policy = try FleetPolicy.load(), policy.machineID == request.target else { throw unavailable }
      let journal = try FleetJournal()
      if reportWithdrawal, let tool = request.tool,
         !tool.permitted(by:policy.grants[boundActor],now:now) {
        try journal.audit(request.aiPrivacy == true ? "ai-privacy" : tool.permission.rawValue,"rejected",actor:boundActor,target:policy.machineID,
                          request:request.id,now:now)
        var reply = FleetResponse(request,now:now)
        reply.toolDenied = true
        return reply
      }
      if reportWithdrawal, request.wantsDetails,
         policy.grants[boundActor]?.permits(.details,now:now) != true {
        try journal.audit("details","rejected",actor:boundActor,target:policy.machineID,
                          request:request.id,now:now)
        var reply = FleetResponse(request,now:now)
        reply.detailDenied = true
        return reply
      }
      do {
        guard let grant = policy.grants[boundActor], grant.expires > now else { throw denied }
        var response = FleetResponse(request, now:now)
        switch request.kind {
        case .privateReview,.notice: throw denied // Only the isolated mailboxes above may respond.
        case .inspect:
          guard let tool = request.tool, tool.permitted(by:grant,now:now) else { throw denied }
          response.inspection = try FleetInspection.export(tool,request:request,grant:grant,now:now)
          guard grant.expires > current(), try FleetPolicy.load() == policy else { throw denied }
          let outcome = response.inspection?.unavailable != nil ? "unavailable" : "exported"
          if request.aiPrivacy == true && response.inspection?.aiPrivacy != true {
            try journal.audit("ai-privacy","rejected",actor:boundActor,target:policy.machineID,request:request.id,now:now)
          }
          let operation = response.inspection?.aiPrivacy == true ? "ai-privacy" : tool.permission.rawValue
          try journal.audit(operation,outcome,actor:boundActor,target:policy.machineID,
                            request:request.id,now:now)
        case .sync:
          guard grant.permits(.history, now:now), !request.usage || grant.permits(.usage, now:now),
                !request.wantsDetails || grant.permits(.details, now:now) else { throw denied }
          response.page = try FleetSync.export(request, now:now, grant:grant)
          guard grant.expires > current() else { throw denied }
          try journal.audit(request.wantsDetails ? "details" : "sync", "exported", actor:boundActor, target:policy.machineID,
                            request:request.id, now:now)
        case .preview:
          let change: FleetChange
          var original: FleetTicket?
          if let prior = request.recover {
            let old = try journal.plan(prior, binding:policy.machineID)
            guard old.actor == boundActor, old.target == policy.machineID, old.phase == .verified,
                  let inverse = old.recovery, policy.revision == old.nextRevision else { throw changed }
            original = old
            change = inverse
          } else if let proposed = request.change { change = proposed }
          else { throw denied }
          guard grant.permits(change.operation.scope, now:now) else { throw denied }
          if change.operation == .updateTool {
            guard let approval = request.toolApproval, approval.grant == grant.revision, approval.until > current(),
                  approval.version == AM_VERSION, grant.permits(.insights,now:now) else { throw denied }
          }
          let expected = try effect(change, policy:policy, now:now, actor:boundActor,runtime:runtime,updater:updater)
          if let approval = request.toolApproval,
             approval.installed != expected.before || approval.method != expected.after { throw changed }
          guard original?.permitsRecovery(expected) != false else { throw changed }
          let expires = min(now + 120, grant.expires, (expected.runtime?.expires ?? (now + 155)) - 35,
                            expected.timer?.actionDeadline ?? Int.max,request.toolApproval?.until ?? Int.max)
          guard expires > current() else { throw changed }
          let ticket = FleetTicket(id:request.id, actor:boundActor, target:policy.machineID,
                                   issued:now, expires:expires,
                                   grant:grant.revision, revision:policy.revision, nextRevision:FleetID.make(),
                                   change:change, effect:expected)
          try journal.store(ticket, binding:policy.machineID, replacing:nil, now:now)
          response.ticket = ticket
        case .apply, .status:
          var ticket = try journal.plan(request.id, binding:policy.machineID)
          guard ticket.actor == boundActor, ticket.target == policy.machineID,
                grant.permits(ticket.change.operation.scope, now:now), grant.revision == ticket.grant else { throw denied }
          if let timer = ticket.effect.timer, !timer.permitted(by:grant,now:now) { throw denied }
          if request.kind == .apply {
            if ticket.change.operation == .updateTool || request.toolReview != nil {
              guard ticket.change.operation == .updateTool, request.toolReview == ticket,
                    let approval = request.toolApproval, approval.until > current(), approval.version == AM_VERSION,
                    grant.permits(.insights,now:now) else { throw changed }
            }
            guard ticket.phase == .prepared, ticket.issued <= now + 10, ticket.expires > now,
                  policy.revision == ticket.revision,
                  try effect(ticket.change, policy:policy, now:now, actor:boundActor,runtime:runtime,
                             reviewedTimer:ticket.effect.timer,updater:updater) == ticket.effect,
                  current() < ticket.expires, try FleetPolicy.load() == policy else { throw changed }
            ticket.phase = .executing
            try journal.store(ticket, binding:policy.machineID, replacing:.prepared, now:current())
            do {
              let active = current()
              guard active < ticket.expires else { throw changed }
              try commit(&ticket, policy:policy, current:current, runtime:runtime,updater:updater)
              ticket.phase = .verified
            } catch {
              ticket.measurement = nil
              ticket.archiveReceipt = nil
              ticket.financeReceipt = nil
              ticket.timerReceipt = nil
              ticket.phase = .uncertain
            }
            if ticket.change.operation == .updateTool,let tool = ticket.change.value,
               let deadline = ToolUpdate.retries(at:current())[tool],
               deadline > ticket.issued,deadline <= ticket.expires + ToolUpdate.retryInterval {
              ticket.toolRetryAt = deadline
            }
            do { try journal.store(ticket, binding:policy.machineID, replacing:.executing, now:current()) }
            catch { throw uncertain }
          }
          response.ticket = ticket
        }
        return response
      } catch {
        try? journal.audit(request.wantsDetails ? "details" : request.kind.rawValue, "rejected", actor:boundActor,
                           target:policy.machineID, request:request.id, now:now)
        throw error
      }
    }
  }

  private static func commit(_ ticket: inout FleetTicket, policy: FleetPolicy, current: () -> Int,
                             runtime: FleetRuntime,updater:FleetToolUpgrade.Updater) throws {
    var next = policy
    next.revision = ticket.nextRevision
    switch ticket.change.operation {
    case .interval:
      guard let value = ticket.change.value, let n = Int(value) else { throw changed }
      next.pollSeconds = n
    case .suspend: next.suspended = true
    case .resume: next.suspended = false
    case .activate:
      try FleetUpdate.activate(ticket, policy:policy, current:current)
    case .updateTool:
      guard ticket.valid, let tool = ticket.change.value, let grant = policy.grants[ticket.actor],
            grant.revision == ticket.grant, try FleetPolicy.load() == policy else { throw changed }
      let at = current()
      guard at < ticket.expires, grant.permits(.toolUpdates,now:at) else { throw changed }
      try updater.start(tool,ticket.effect.before,ticket.effect.after)
    case .load, .unload:
      ticket.instance = try runtime.apply(ticket, current:current)
    case .writeBudget,.healthSchedule,.footprintSchedule,.refreshHealth,.footprintScan,.foldersScan,.diskAudit:
      ticket.measurement = try FleetStorageAction.commit(ticket,now:current())
      guard current() < ticket.expires else { throw changed }
    case .apiBudget,.powerRate,.hardwareCost,.kWhBudget,.electricityBudget,.localBudget,.powerCalibration,
         .updateIndex,.backupIndex,.pollIncidents:
      let at = current()
      let grant = policy.grants[ticket.actor]
      let costs = grant?.permits(.costs,now:at) == true && grant?.permits(.costControl,now:at) == true
      try FleetFinanceAction.commit(ticket,now:at,includingCosts:costs)
      guard current() < ticket.expires else { throw changed }
    case .folderSchedule,.folderScan,.clearHealth,.incidentAck,.incidentUnack,.incidentClear:
      ticket.measurement = try FleetSelectionAction.commit(ticket,policy:policy,now:current())
      guard current() < ticket.expires else { throw changed }
    case .indexRetention,.restoreIndex:
      ticket.archiveReceipt = try FleetArchiveAction.commit(ticket,policy:policy,current:current)
      guard current() < ticket.expires else { throw changed }
    case .restoreFinance:
      ticket.financeReceipt = try FleetFinanceRestore.commit(ticket,policy:policy,current:current)
      guard current() < ticket.expires else { throw changed }
    case .timerSet,.timerCheckIn,.timerCancel,.timerAcknowledge:
      ticket.timerReceipt = try FleetTimerAction.commit(ticket,policy:policy,current:current)
      guard current() < ticket.expires else { throw changed }
    }
    if ticket.change.operation.scope == .configuration || ticket.change.operation.scope == .maintenance {
      guard current() < ticket.expires else { throw changed }
    }
    try next.save()
  }
}
