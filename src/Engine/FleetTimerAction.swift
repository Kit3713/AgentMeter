import Foundation

/// The target chooses the opaque timer ID once, during review. Checked times
/// and generations bind later actions to that timer without exporting a name.
struct FleetTimerEvidence:Codable,Equatable {
  let id:String
  let mode:String
  let durationSeconds:Int
  let watch:TimerWatch?
  let beforeState:String
  let beforeGeneration:Int
  let beforeCheckedAt:Int?
  let beforeDeadline:Int?
  let beforeReset:Int?
  let afterState:String

  var permissions:[FleetCapability] {
    watch == nil ? [.timers,.timerControl] : [.timers,.timerControl,.insights]
  }
  func permitted(by grant:FleetGrant,now:Int) -> Bool {
    permissions.allSatisfy { grant.permits($0,now:now) }
  }

  var actionDeadline:Int? { beforeState == "active" ? beforeDeadline ?? beforeReset : nil }

  var json:ObjectMap {
    var result:ObjectMap = ["id":id,"mode":mode,"durationSeconds":durationSeconds,
                             "beforeState":beforeState,"beforeGeneration":beforeGeneration,"afterState":afterState]
    result["watch"] = watch?.json
    result["beforeCheckedAt"] = beforeCheckedAt
    result["beforeDeadline"] = beforeDeadline
    result["beforeReset"] = beforeReset
    return result
  }

  var description:String {
    guard let watch, let choice = watch.choice else {
      return (mode == "heartbeat" ? "Heartbeat" : "Countdown") + " · \(durationSeconds)s"
    }
    var parts = [choice.title]
    if let key = watch.provider { parts.append(key) }
    if let n = watch.above {
      let comparison = watch.atLeast ? "≥" : ">"
      let value = Int(exactly:n).map(String.init) ?? String(n)
      parts.append("\(comparison) \(value) \(choice.unit)")
    }
    parts.append(durationSeconds == 0 ? "First qualifying sample" : "For \(durationSeconds)s")
    return parts.joined(separator:" · ")
  }

  /// These labels are reconstructed on the controller. A reporter cannot
  /// add unverified text or use a timer as a message channel.
  var effect:FleetEffect {
    let prior = beforeState == "new" ? "New timer" : "\(beforeState.capitalized) · \(description)"
    let after:String
    switch afterState {
    case "canceled": after = "Canceled"
    case "acknowledged": after = "Acknowledged"
    default: after = (beforeState == "new" ? "Start" : "Restart") + " · " + description
    }
    return FleetEffect(before:prior,after:after,timer:self)
  }

  func valid(for change:FleetChange) -> Bool {
    guard FleetID.valid(id), (0...WatchdogTimer.maximumDuration).contains(durationSeconds) else { return false }
    if mode == "condition" {
      guard let watch, watch.valid, durationSeconds > 0 || watch.choice?.requiresDuration == false,
            beforeState != "active" || beforeDeadline == nil else { return false }
    } else {
      guard ["countdown","heartbeat"].contains(mode), durationSeconds > 0, watch == nil, beforeReset == nil else { return false }
    }
    if change.operation == .timerSet {
      return beforeState == "new" && beforeGeneration == 0 && beforeCheckedAt == nil &&
        beforeDeadline == nil && beforeReset == nil && afterState == "active" &&
        mode == FleetTimerAction.mode(change) && watch == change.timerWatch &&
        durationSeconds == FleetTimerAction.seconds(change)
    }
    guard change.value == id, (1..<Int(Int32.max)).contains(beforeGeneration),
          let checked = beforeCheckedAt, (1...WatchdogTimer.lastTime).contains(checked) else { return false }
    if let reset = beforeReset, !(1...WatchdogTimer.lastTime).contains(reset) { return false }
    if watch == nil, beforeDeadline != checked+durationSeconds { return false }
    if let deadline = beforeDeadline,
       !(checked+durationSeconds...WatchdogTimer.lastTime+WatchdogTimer.maximumDuration).contains(deadline) { return false }
    switch change.operation {
    case .timerCheckIn: return beforeState == "active" && afterState == "active"
    case .timerCancel: return beforeState == "active" && afterState == "canceled"
    case .timerAcknowledge: return beforeState == "expired" && beforeDeadline != nil && afterState == "acknowledged"
    default: return false
    }
  }
}

struct FleetTimerReceipt:Codable,Equatable {
  let id:String
  let state:String
  let generation:Int
  let changedAt:Int
  let deadline:Int?

  var json:ObjectMap {
    var data:ObjectMap = ["id":id,"state":state,"generation":generation,"changedAt":changedAt]
    data["deadline"] = deadline
    return data
  }

  func matches(_ review:FleetTimerEvidence,issued:Int,expires:Int) -> Bool {
    guard id == review.id, state == review.afterState, generation == review.beforeGeneration+1,
          changedAt >= issued, changedAt < expires else { return false }
    if state == "active" {
      return review.watch == nil ? deadline == changedAt + review.durationSeconds : deadline == nil
    }
    return deadline == review.beforeDeadline
  }
}

enum FleetTimerAction {
  static let fields:Set<String> = ["--expected-id","--heartbeat","--watch","--provider","--above","--at-least","--window"]

  static func proposed(_ duration:String?,_ options:[String:String]) throws -> FleetChange {
    let invalid = EngineFailure(FleetControlCommand.help)
    guard Set(options.keys).isSubset(of:fields) else { throw invalid }
    var change = FleetChange(operation:.timerSet,value:duration)
    if let metric = options["--watch"] {
      guard options["--heartbeat"] == nil, options["--above"] == nil || options["--at-least"] == nil,
            let watch = TimerCommand.watch(metric:metric,above:options["--above"] ?? options["--at-least"],
                                           provider:options["--provider"],window:options["--window"],
                                           atLeast:options["--at-least"] != nil) else { throw invalid }
      change.timerWatch = watch
    } else {
      guard Set(options.keys).isSubset(of:["--expected-id","--heartbeat"]) else { throw invalid }
      if options["--heartbeat"] != nil { change.heartbeat = true }
    }
    guard change.valid else { throw invalid }
    return change
  }

  static func mode(_ change:FleetChange) -> String {
    change.timerWatch == nil ? (change.heartbeat == true ? "heartbeat" : "countdown") : "condition"
  }

  static func seconds(_ change:FleetChange) -> Int? {
    if let value = change.value { return TimerCommand.duration(value) }
    return change.timerWatch?.choice?.requiresDuration == false ? 0 : nil
  }

  static func valid(_ change:FleetChange) -> Bool {
    switch change.operation {
    case .timerSet:
      guard change.heartbeat != false, change.timerWatch?.valid != false,
            change.timerWatch == nil || change.heartbeat == nil, let duration = seconds(change) else { return false }
      return (0...WatchdogTimer.maximumDuration).contains(duration) &&
        (duration > 0 || change.timerWatch?.choice?.requiresDuration == false)
    case .timerCheckIn,.timerCancel,.timerAcknowledge: return change.value.map(FleetID.valid) == true
    default: return false
    }
  }

  static func validate(_ value:FleetEffect,for change:FleetChange) -> Bool {
    guard let timer = value.timer, timer.valid(for:change) else { return false }
    return value == timer.effect
  }

  static func validate(_ ticket:FleetTicket) -> Bool {
    guard let timer = ticket.effect.timer else { return ticket.timerReceipt == nil }
    guard ticket.change.operation.scope == .timerControl, ticket.instance == nil,
          (timer.beforeCheckedAt ?? ticket.issued) <= ticket.issued,
          ticket.expires <= (timer.actionDeadline ?? Int.max) else { return false }
    if timer.beforeState == "expired", (timer.beforeDeadline ?? Int.max) > ticket.issued { return false }
    if ticket.phase == .verified {
      return ticket.timerReceipt?.matches(timer,issued:ticket.issued,expires:ticket.expires) == true
    }
    return ticket.timerReceipt == nil
  }

  private static func perform(_ change:FleetChange,policy:FleetPolicy,actor:String,now:Int,
                              reviewed:FleetTimerEvidence?,apply:Bool,
                              confirm:() throws -> Void = {}) throws -> (FleetTimerEvidence,WatchdogTimer) {
    guard change.valid, let grant = policy.grants[actor], grant.permits(.timerControl,now:now),
          grant.permits(.timers,now:now), reviewed?.permitted(by:grant,now:now) != false,
          change.timerWatch == nil || grant.permits(.insights,now:now) else { throw FleetOperator.denied }
    let setting = change.operation == .timerSet
    let action:String, id:String
    switch change.operation {
    case .timerSet: action = "set"
    case .timerCheckIn: action = "check-in"
    case .timerCancel: action = "cancel"
    case .timerAcknowledge: action = "acknowledge"
    default: throw FleetOperator.denied
    }
    if setting { id = reviewed?.id ?? FleetID.make() }
    else if let value = change.value { id = value }
    else { throw FleetOperator.denied }
    var evidence:FleetTimerEvidence?
    let result = try TimerStore.change(action,id:id,durationSeconds:setting ? seconds(change) : nil,
                                       mode:mode(change),watch:change.timerWatch,
                                       expectedGeneration:setting ? nil : reviewed?.beforeGeneration,
                                       expectedDeadline:reviewed?.beforeDeadline,
                                       expectedState:setting ? nil : reviewed?.beforeState,
                                       expectedReset:reviewed?.beforeReset,allowConditions:grant.permits(.insights,now:now),
                                       now:now,apply:apply) { old,next in
      // Recheck inside the timer store's transaction. A local check-in,
      // expiration or rule reset during review must leave the timer alone.
      guard next.valid(at:now), next.id == id, next.generation == (old?.generation ?? 0)+1,
            old?.valid(at:now) != false, setting == (old == nil),
            old == nil || (old?.id == id && old?.watch == next.watch && old?.mode == next.mode &&
                           old?.durationSeconds == next.durationSeconds) else { throw FleetOperator.changed }
      let timer = FleetTimerEvidence(id:id,mode:next.mode,durationSeconds:next.durationSeconds,watch:next.watch,
                                    beforeState:old?.state ?? "new",beforeGeneration:old?.generation ?? 0,
                                    beforeCheckedAt:old?.checkedAt,beforeDeadline:old?.deadline,
                                    beforeReset:old?.observation?.reset,afterState:next.state)
      guard timer.permitted(by:grant,now:now) else { throw FleetOperator.denied }
      guard timer.valid(for:change), reviewed == nil || timer == reviewed else { throw FleetOperator.changed }
      try confirm()
      evidence = timer
    }
    guard let evidence else { throw FleetOperator.changed }
    return (evidence,result.after)
  }

  static func preview(_ change:FleetChange,policy:FleetPolicy,actor:String,now:Int,
                      reviewed:FleetTimerEvidence?) throws -> FleetEffect {
    try perform(change,policy:policy,actor:actor,now:now,reviewed:reviewed,apply:false).0.effect
  }

  static func commit(_ ticket:FleetTicket,policy:FleetPolicy,current:() -> Int) throws -> FleetTimerReceipt {
    let now = current()
    guard let reviewed = ticket.effect.timer, now < ticket.expires, ticket.phase == .executing,
          reviewed.valid(for:ticket.change), ticket.target == policy.machineID,
          policy.grants[ticket.actor]?.revision == ticket.grant else { throw FleetOperator.changed }
    let (_,row) = try perform(ticket.change,policy:policy,actor:ticket.actor,now:now,reviewed:reviewed,apply:true) {
      guard current() < ticket.expires, try FleetPolicy.load() == policy else { throw FleetOperator.changed }
    }
    let receipt = FleetTimerReceipt(id:row.id,state:row.state,generation:row.generation,
                                    changedAt:row.finishedAt ?? row.checkedAt,deadline:row.deadline)
    guard receipt.matches(reviewed,issued:ticket.issued,expires:ticket.expires) else { throw FleetOperator.changed }
    return receipt
  }
}
