#if os(macOS) && !SWIFT_PACKAGE
import SwiftUI

/// Only counts and deadlines are shared in the ordinary dashboard.
extension TimerSummary {
  init?(panel raw:Any?) {
    guard let data = raw as? ObjectMap, let stamp = data["asOf"] as? Int,
          let active = data["active"] as? Int, let expired = data["expired"] as? Int else { return nil }
    self.init(asOf:stamp,active:active,expired:expired,nextDeadline:data["nextDeadline"] as? Int,
              earliestExpired:data["earliestExpired"] as? Int)
    guard valid(at:stamp) else { return nil }
  }

  func status(at now:Int,historical:Bool = false,quiet:Bool = false) -> String {
    var fields = ["\(active) active", "\(expired) expired"]
    if let nextDeadline {
      if historical { fields.append("Next at capture · " + dateAt(nextDeadline).formatted(date:.abbreviated,time:.shortened)) }
      else if nextDeadline <= now { fields.append("Deadline reached") }
      else if quiet { fields.append("Next at " + dateAt(nextDeadline).formatted(date:.abbreviated,time:.standard)) }
      else { fields.append("Next in " + duration(nextDeadline-now)) }
    }
    if let earliestExpired {
      fields.append("First expired " + dateAt(earliestExpired).formatted(date:.abbreviated,time:.shortened))
    }
    return fields.joined(separator:" · ")
  }
}

/// Validate at the receipt timestamp, even when a historical display has
/// outlived a deadline. Only this computer can supply a timer's local name.
struct WatchdogList {
  let summary:TimerSummary
  let rows:[WatchdogTimer]

  init(_ values:[WatchdogTimer],at now:Int) {
    summary = TimerSummary(values,now:now)
    rows = values
  }

  init?(_ report:ObjectMap,local:Bool) {
    guard let at = report["asOf"] as? Int,
          let summary = TimerSummary(panel:report["summary"] ?? report), summary.asOf == at,
          let raw = report["rows"] as? [ObjectMap] else { return nil }
    let values = raw.compactMap { entry -> WatchdogTimer? in
      // The controller may update remainingSeconds or suppress an old alert.
      // Check the original timer at capture without deriving a new outcome.
      guard local || entry["name"] == nil, JSONSerialization.isValidJSONObject(entry),
            let data = try? JSONSerialization.data(withJSONObject:entry),data.count <= 4096,
            let timer = try? JSONDecoder().decode(WatchdogTimer.self,from:data),timer.valid(at:at) else { return nil }
      return timer
    }
    guard values.count == raw.count, Set(values.map(\.id)).count == values.count else { return nil }
    self.rows = values
    self.summary = summary
  }
}

private extension TimerWatch.Metric {
  var defaultPlan:Bool { id.hasPrefix("quota-") || id.hasPrefix("pace-") }
}

extension TimerWatch {
  func displayRule(includeTitle:Bool = true) -> String {
    var parts = includeTitle ? [choice?.title ?? metric] : []
    if let provider {
      parts.append(WatchdogDraft.providerLabel(provider) + (choice?.defaultPlan == true ? " default plan":""))
    }
    if let above {
      let threshold = above.formatted(.number.precision(.fractionLength(0...6)))
      parts.append((atLeast ? "≥ " : "> ") + threshold + " " + (choice?.unit ?? ""))
    }
    return parts.joined(separator:" · ")
  }
}

extension WatchdogTimer {
  var label:String { TimerCommand.title(self) }
  var cadence:String {
    if durationSeconds == 0 { return "First matching reading" }
    if mode == "condition" { return "For " + duration(durationSeconds) }
    return duration(durationSeconds)
  }
  var availableActions:[String] {
    switch state {
    case "active": return ["check-in","cancel"]
    case "expired": return ["acknowledge"]
    default: return []
    }
  }
  func atDeadline(_ now:Int) -> Bool { state == "active" && deadline.map { $0 <= now } == true }
}

struct WatchdogReview: Identifiable {
  let id = UUID()
  let verb:String
  let values:[String]
  let title:String, detail:String
  let timer:WatchdogTimer?
  let proposal:FleetChange?
  var operation:String { "timer-" + verb }

  init(set values:[String],detail:String,proposal:FleetChange) {
    verb = "set"
    self.values = values
    title = values.contains("--watch") ? "Create watch rule" : "Set timer"
    self.detail = detail
    timer = nil
    self.proposal = proposal
  }

  static func label(_ verb:String) -> String {
    switch verb {
    case "check-in": return "Check in"
    case "acknowledge": return "Acknowledge"
    default: return "Cancel timer"
    }
  }

  init?(_ verb:String,timer:WatchdogTimer,at now:Int) {
    guard timer.availableActions.contains(verb), !timer.atDeadline(now) else { return nil }
    self.verb = verb
    self.timer = timer
    proposal = nil
    values = [timer.id]
    title = Self.label(verb)
    let effect = verb == "check-in" ? "Restart the original interval." :
      verb == "acknowledge" ? "Clear this expired alert." : "Stop this timer and its monitoring."
    detail = timer.label + " · " + String(timer.id.prefix(8)) + " · " + timer.cadence + "\n" + effect
  }
}

struct WatchdogDraft {
  var name = ""
  var mode = "condition"
  var interval = "15m"
  var metric = "quota-5h"
  var above = "80"
  var provider = "CX"
  var inclusive = true
  var sustained = false
  var choice:TimerWatch.Metric { TimerWatch.choices.first { $0.id == metric } ?? TimerWatch.choices[0] }
  var requiresInterval:Bool { mode != "condition" || choice.requiresDuration || sustained }
  var trimmedName:String { name.trimmingCharacters(in:.whitespacesAndNewlines) }
  func issue(local:Bool) -> String {
    if local,!trimmedName.isEmpty,!WatchdogTimer.validName(trimmedName) {
      return "Use up to 48 letters, numbers, spaces, periods, hyphens or underscores. Start with a letter or number."
    }
    if requiresInterval,TimerCommand.duration(interval.trimmingCharacters(in:.whitespacesAndNewlines)) == nil {
      return "Enter a whole number and unit such as 30s, 15m, 1h or 2d. The maximum is 30 days."
    }
    let value = choice.integer ? "a whole number" : "a number with up to six decimal places"
    return "Enter " + value + " from 0 to " + choice.maximum.formatted() + " " + choice.unit + "."
  }

  static func providerLabel(_ key:String) -> String {
    ["CX":"Codex","CC":"Claude Code","AGG":"Antigravity · Gemini","AGC":"Antigravity · Claude/GPT",
     "GR":"Grok","LOCAL":"Local AI","":"All providers"][key] ?? key
  }

  mutating func preset(_ id:String) {
    guard let option = TimerWatch.choices.first(where:{ $0.id == id }) else { return }
    metric = id
    provider = option.requiresProvider ? (option.providers.first ?? "") : ""
    sustained = option.requiresDuration
    inclusive = true
    switch id {
    case "quota-left-5h","quota-left-7d": above = "15"; inclusive = false
    case "pace-5h": above = "20"
    case "pace-7d": above = "1"
    case "tokens-today": above = "1000000"
    case "tokens-minute": above = "10000"
    case "ai-watts","local-watts": above = "25"
    case "host-writes","ai-writes": above = "10000000"
    case "waiting": above = "1"
    default: above = "80"
    }
  }

  func review(local:Bool) -> WatchdogReview? {
    guard ["countdown","heartbeat","condition"].contains(mode),
          !local || trimmedName.isEmpty || WatchdogTimer.validName(trimmedName) else { return nil }
    var args = [String](), summary = [String]()
    var proposal = FleetChange(operation:.timerSet)
    if local && !trimmedName.isEmpty { summary.append(trimmedName) }
    if requiresInterval {
      let value = interval.trimmingCharacters(in:.whitespacesAndNewlines)
      guard TimerCommand.duration(value) != nil else { return nil }
      proposal.value = value
      args.append(value)
      summary.append(mode == "condition" ? "For " + value : "Duration " + value)
    } else { summary.append("First matching reading") }
    if mode == "heartbeat" { args.append("--heartbeat"); summary.append("Check-in timer"); proposal.heartbeat = true }
    if mode == "condition" {
      let threshold = metric == "inactive" ? nil : FinanceAmount.decimal(above)
      let key = provider.isEmpty ? nil:provider
      guard let watch = TimerCommand.watch(metric:metric,above:threshold,provider:key,
                                            atLeast:threshold != nil && inclusive) else { return nil }
      proposal.timerWatch = watch
      summary.insert(watch.displayRule(),at:0)
      args += ["--watch",metric]
      if let threshold { args += [inclusive ? "--at-least":"--above",threshold] }
      if let key { args += ["--provider",key] }
    }
    if local && !trimmedName.isEmpty { args += ["--name",trimmedName] }
    guard proposal.valid else { return nil }
    return WatchdogReview(set:args,detail:summary.joined(separator:" · "),proposal:proposal)
  }
}

struct WatchdogFields:View {
  @Binding var draft:WatchdogDraft
  let local:Bool
  var metrics:[ObjectMap]? = nil

  private var choices:[TimerWatch.Metric] {
    guard let metrics else { return TimerWatch.choices }
    let names = Set(metrics.compactMap { $0["metric"] as? String })
    return TimerWatch.choices.filter { names.contains($0.id) }
  }
  private var metric:Binding<String> {
    Binding(get:{ draft.metric },set:{ draft.preset($0) })
  }
  private var interval:some View {
    HStack(spacing:8) {
      Text(draft.mode == "condition" ? "Hold for":"Duration")
      TextField("15m",text:$draft.interval).textFieldStyle(.roundedBorder).frame(width:76)
        .accessibilityLabel(draft.mode == "condition" ? "Hold for" : "Duration")
        .accessibilityHint("Use a number followed by s for seconds, m for minutes, h for hours or d for days.")
      ForEach(["5m","15m","1h","1d"],id:\.self) { preset in
        Button(preset) { draft.interval = preset }.controlSize(.small)
      }
    }.help("Use a whole number followed by s, m, h or d, from one second to 30 days.")
  }
  @ViewBuilder private var condition:some View {
    Picker("Watch",selection:metric) {
      ForEach(choices,id:\.id) { item in Text(verbatim:item.title).tag(item.id) }
    }
    if !draft.choice.providers.isEmpty {
      Picker(draft.choice.defaultPlan ? "Default plan":"Provider",selection:$draft.provider) {
        if !draft.choice.requiresProvider { Text("All providers").tag("") }
        ForEach(draft.choice.providers,id:\.self) { key in
          Text(verbatim:WatchdogDraft.providerLabel(key)).tag(key)
        }
      }
    }
    if draft.metric != "inactive" {
      HStack {
        Picker("Comparison",selection:$draft.inclusive) {
          Text("At least").tag(true)
          Text("Above").tag(false)
        }.labelsHidden().frame(width:112)
        TextField("Threshold",text:$draft.above).textFieldStyle(.roundedBorder)
          .accessibilityLabel(draft.choice.title + " threshold, " + draft.choice.unit)
        Text(verbatim:draft.choice.unit).font(.callout).foregroundStyle(soft).fixedSize()
      }
      Picker("Alert",selection:$draft.sustained) {
        Text("First match").tag(false)
        Text("Sustained").tag(true)
      }.pickerStyle(.segmented)
    }
  }

  var body:some View {
    VStack(alignment:.leading,spacing:11) {
      Picker("Timer type",selection:$draft.mode) {
        Text("Watch a metric").tag("condition")
        Text("Countdown").tag("countdown")
        Text("Check-in").tag("heartbeat")
      }.labelsHidden().pickerStyle(.segmented)
      if local {
        TextField("Optional local name",text:$draft.name).textFieldStyle(.roundedBorder)
          .help("Up to 48 letters, digits, spaces, periods, hyphens and underscores. This name stays on this computer.")
      }
      if draft.mode == "condition" { condition }
      if draft.requiresInterval { interval }
      if let review = draft.review(local:local) {
        Text(verbatim:review.detail).fontWeight(.medium).foregroundStyle(accent)
      } else {
        Text(verbatim:draft.issue(local:local))
          .font(.callout).foregroundStyle(.orange)
      }
      Text(explanation).font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
    }
  }

  private var explanation:String {
    let extra = local ? "" : " Changes require timers and timer-control. Watch rules also require insights."
    switch draft.mode {
    case "heartbeat": return "Check in before the deadline to restart the same interval." + extra
    case "countdown": return "An alert appears when time runs out. A check-in restarts the countdown." + extra
    default:
      let trigger = draft.requiresInterval
        ? "The rule needs continuous observations for the whole interval."
        : "The first matching reading triggers an alert."
      let scope = draft.choice.defaultPlan ? " Named profiles are excluded." : ""
      if draft.metric.hasPrefix("quota-left-") {
        let mode = draft.requiresInterval ? trigger : "A matching balance can alert immediately."
        return mode + " Arm below your threshold to catch a refill. Only fresh readings count." + scope + extra
      }
      return trigger + " Missing observations cannot satisfy a rule." + scope + extra
    }
  }
}

struct WatchdogRows:View {
  @Environment(\.agentMeterQuietUpdates) private var quiet
  let list:WatchdogList
  let historical:Bool
  let now:Int
  let canChange:(String)->Bool
  let select:(WatchdogReview)->Void
  @State private var showFinished = false

  private func state(_ timer:WatchdogTimer) -> String {
    if historical { return timer.state.capitalized + " at capture" }
    if timer.atDeadline(now) { return "Deadline reached · refresh" }
    if !quiet,timer.state == "active", let end = timer.deadline { return duration(end-now) + " left" }
    return timer.state.capitalized
  }
  private func detail(_ timer:WatchdogTimer) -> String {
    var fields = [String(timer.id.prefix(8)),timer.cadence]
    if let watch = timer.watch { fields.insert(watch.displayRule(includeTitle:timer.name != nil),at:0) }
    if let at = timer.finishedAt ?? timer.deadline {
      let caption = timer.finishedAt != nil ? "Finished" : timer.mode == "condition" ? "Triggered":"Deadline"
      fields.append(caption + " " + dateAt(at).formatted(date:.abbreviated,time:.standard))
    }
    return fields.joined(separator:" · ")
  }
  private func action(_ review:WatchdogReview,_ timer:WatchdogTimer) -> some View {
    let label = [review.title,timer.label,String(timer.id.prefix(8))].joined(separator:" · ")
    return Button(review.title + "…") { select(review) }
      .controlSize(.small).accessibilityLabel(Text(verbatim:label))
  }
  @ViewBuilder private func row(_ timer:WatchdogTimer) -> some View {
    VStack(alignment:.leading,spacing:5) {
      HStack {
        Text(verbatim:timer.label).font(.headline).lineLimit(2)
        Text(verbatim:state(timer)).monospacedDigit()
          .foregroundStyle(historical ? soft : timer.state == "expired" || timer.atDeadline(now) ? .orange : accent)
        Spacer(minLength:4)
        if !historical {
          ForEach(timer.availableActions,id:\.self) { verb in
            if canChange("timer-" + verb),let review = WatchdogReview(verb,timer:timer,at:now) {
              action(review,timer)
            }
          }
        }
      }
      Text(verbatim:detail(timer)).font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
        .textSelection(.enabled).help(timer.id)
      if let observed = timer.observation {
        let unit = timer.watch?.choice?.unit ?? ""
        let value = observed.value.map { $0.formatted() + " " + unit }
        let through = observed.through.map { dateAt($0).formatted(date:.abbreviated,time:.shortened) }
        let facts:[String?] = [observed.state.capitalized,value,observed.source,through]
        Text(verbatim:facts.compactMap { $0 }.joined(separator:" · ")).font(.caption).foregroundStyle(soft)
      }
    }.padding(.vertical,5)
  }

  var body:some View {
    let pending = list.rows.filter { $0.state == "active" || $0.state == "expired" }
    let complete = list.rows.filter { $0.state == "canceled" || $0.state == "acknowledged" }
    LazyVStack(alignment:.leading,spacing:9) {
      if pending.isEmpty { Text("No active timers or alerts in this view.").foregroundStyle(soft) }
      ForEach(pending,id:\.id) { timer in row(timer); Divider() }
      if !complete.isEmpty {
        DisclosureGroup("Finished · \(complete.count)",isExpanded:$showFinished) {
          ForEach(complete,id:\.id) { timer in row(timer) }
        }
      }
    }
  }
}

/// This model exists only while the local sheet is visible. It never makes a
/// Fleet request. Edits include the observed generation and prior deadline.
final class LocalWatchdogs:ObservableObject {
  @Published private(set) var list:WatchdogList?
  @Published private(set) var busy = false
  @Published private(set) var message = ""
  private var lastRead = 0
  private let queue = DispatchQueue(label:"AgentMeter.WatchdogPanel",qos:.userInitiated)

  static func apply(_ action:WatchdogReview,at now:Int) throws {
    if let timer = action.timer {
      _ = try TimerStore.change(action.verb,id:timer.id,expectedGeneration:timer.generation,
        expectedDeadline:timer.deadline,expectedState:timer.state,expectedReset:timer.observation?.reset,now:now,apply:true)
    } else {
      _ = try TimerCommand.run(["set"] + action.values,now:now)
    }
  }

  func refresh(_ action:WatchdogReview? = nil) {
    guard !busy else { return }
    busy = true
    message = ""
    lastRead = epoch()
    let context = EngineContext.active
    queue.async { [weak self] in
      let result = Result {
        try EngineContext.$active.withValue(context ?? EngineContext.fixture()) {
          let now = epoch()
          if let action { try LocalWatchdogs.apply(action,at:now) }
          return WatchdogList(try TimerStore.rows(now:now),at:now)
        }
      }
      DispatchQueue.main.async {
        guard let self else { return }
        self.busy = false
        switch result {
        case .success(let value): self.list = value
        case .failure(let error):
          self.list = nil
          self.message = (error as? EngineFailure)?.message ?? "The timer changed. Refresh and review again."
        }
      }
    }
  }

  func tick(at now:Int) {
    let deadline = list?.summary.nextDeadline
    if now-lastRead >= 15 || deadline.map({ lastRead < $0 && $0 <= now }) == true { refresh() }
  }
}

struct LocalWatchdogPanel:View {
  @Environment(\.agentMeterQuietUpdates) private var quiet
  @StateObject private var model = LocalWatchdogs()
  @State private var draft = WatchdogDraft()
  @State private var pending:WatchdogReview?
  @State var editing = false

  var body:some View {
    VStack(alignment:.leading,spacing:12) {
      HStack {
        WatchdogNotificationToggle()
        Spacer()
        if model.busy { ProgressView().controlSize(.small) }
        if !editing {
          Button("Refresh",systemImage:"arrow.clockwise") { model.refresh() }.disabled(model.busy)
          Button("New timer or rule…",systemImage:"plus") {
            draft = WatchdogDraft()
            editing = true
          }.buttonStyle(.borderedProminent)
        }
      }
      if !model.message.isEmpty { Text(verbatim:model.message).foregroundStyle(.orange) }
      if editing {
        ScrollView {
          WatchdogFields(draft:$draft,local:true).modifier(Panel()).padding(.trailing,6)
        }
        HStack {
          Spacer()
          Button("Cancel") { editing = false }
          Button("Review…") { pending = draft.review(local:true) }
            .buttonStyle(.borderedProminent).disabled(draft.review(local:true) == nil || model.busy)
        }
      } else if let list = model.list {
        TimelineView(.periodic(from:.now,by:1)) { clock in
          let now = stamp(clock.date)
          VStack(alignment:.leading,spacing:10) {
            Text(verbatim:list.summary.status(at:now,quiet:quiet)).monospacedDigit()
              .foregroundStyle(list.summary.expired > 0 ? .orange : soft)
            ScrollView {
              WatchdogRows(list:list,historical:false,now:now,canChange:{ _ in !model.busy },select:{ pending = $0 })
            }
          }
        }
      } else { Spacer() }
    }
    .onAppear { model.refresh() }
    .onReceive(Timer.publish(every:1,on:.main,in:.common).autoconnect()) { date in
      if pending == nil { model.tick(at:stamp(date)) }
    }
    .alert(item:$pending) { item in
      Alert(title:Text(item.title + " on this Mac?"),message:Text(verbatim:item.detail),
        primaryButton:.default(Text(item.title)) { editing = false; model.refresh(item) },
        secondaryButton:.cancel(Text("Back")))
    }
  }
}

extension Store {
  var localTimerSummary:TimerSummary? { data?.timers ?? machines.localTimers }
  func timerAlerts(at now:Int,fleet:Bool) -> Int {
    let local = ExecutionSnapshot.state(localTimerSummary?.asOf,now:now) == "fresh" ? localTimerSummary?.expired ?? 0 : 0
    if fleet {
      return machines.rows.reduce(local) { $0 + ($1.fresh(at:now) ? $1.timers?.expired ?? 0 : 0) }
    }
    if machines.local { return local }
    guard let host = machines.active, host.fresh(at:now) else { return 0 }
    return host.timers?.expired ?? 0
  }

  func showTimers(on id:DashboardMachine.ID) {
    guard let target = machines.rows.first(where:{ $0.id == id }),target.managed else { return }
    if page.area == .fleet {
      lastMachinePage = .agents
      chooseMachine(id)
    }
    guard machines.active?.id == id else { return }
    if page != .agents { navigate(.agents) }
    machines.waitingTarget = nil
    machines.timerTarget = id
    if let inlineReport, inlineReport.activeMachine?.id == id { inlineReport.showTimers() }
  }
}

struct WatchdogSheet:View {
  @Environment(\.agentMeterQuietUpdates) private var quiet
  @ObservedObject var store:Store
  let scope:DashboardReportScope
  @Environment(\.dismiss) private var dismiss
  @State private var local = false

  private func row(_ host:DashboardMachine?,now:Int) -> some View {
    let summary = host == nil ? store.localTimerSummary : host?.timers
    let current = host?.fresh(at:now) ?? (ExecutionSnapshot.state(summary?.asOf,now:now) == "fresh")
    return HStack {
      VStack(alignment:.leading,spacing:4) {
        Text(host?.host ?? "This computer").fontWeight(.semibold)
        if let summary {
          Text(verbatim:(current ? "" : "At capture · ") + summary.status(at:now,historical:!current,quiet:quiet))
            .foregroundStyle(current && summary.expired > 0 ? .orange:soft)
        } else { Text("No timer summary in this report.").foregroundStyle(soft) }
        if let host { Text(host.origin + " · " + host.age(at:now)).font(.caption).foregroundStyle(soft) }
      }
      Spacer()
      if let host {
        if host.managed {
          Button("View timers…") { dismiss(); store.showTimers(on:host.id) }
        } else { Text("Read only").foregroundStyle(soft) }
      } else { Button("Open timers…") { local = true } }
    }.frame(maxWidth:.infinity,alignment:.leading).modifier(Panel())
  }

  var body:some View {
    VStack(alignment:.leading,spacing:16) {
      HStack {
        if local { Button("All computers",systemImage:"chevron.left") { local = false } }
        Label("Timers",systemImage:"timer").font(.title2.bold())
        Text(local ? "This computer" : scope.label).foregroundStyle(soft)
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      if scope.matches(store) {
        if local || scope == .local { LocalWatchdogPanel() }
        else {
          Text("Shared reports include counts and deadlines only. Viewing individual timers requires a timers grant.")
            .font(.callout).foregroundStyle(soft)
          TimelineView(.periodic(from:.now,by:5)) { clock in
            let now = stamp(clock.date)
            ScrollView {
              LazyVStack(alignment:.leading,spacing:9) {
                if case .fleet = scope {
                  row(nil,now:now)
                  ForEach(store.machines.rows) { host in row(host,now:now) }
                } else if let host = store.machines.active { row(host,now:now) }
              }
            }
          }
        }
      }
    }.padding(20)
      .modifier(ViewerAccessibilityModifier(minimum:CGSize(width:600,height:410)))
      .frame(width:712,height:536).background(ink)
  }
}

struct WatchdogButton:View {
  @Environment(\.agentMeterQuietUpdates) private var quiet
  @ObservedObject var store:Store
  @State private var target:DashboardReportScope?
  private var summary:TimerSummary? {
    if store.page.area == .fleet { return nil }
    if store.machines.local { return store.localTimerSummary }
    return store.machines.active?.timers
  }
  private func open() {
    if store.page.area != .fleet, let host = store.machines.active, host.managed {
      store.showTimers(on:host.id)
    } else { target = DashboardReportScope(store) }
  }
  private func label(_ summary:TimerSummary?,now:Int) -> some View {
    let current = store.machines.local ? ExecutionSnapshot.state(summary?.asOf,now:now) == "fresh" :
      store.machines.active?.fresh(at:now) == true
    let alerts = store.timerAlerts(at:now,fleet:store.page.area == .fleet)
    var text = "Timers"
    if alerts > 0 { text += " · \(alerts) expired" }
    else if current,let summary,summary.active > 0 {
      text += " · \(summary.active)"
      if let at = summary.nextDeadline {
        let next = quiet ? dateAt(at).formatted(date:.omitted,time:.standard) : duration(at-now)
        text += at <= now ? " · Due" : " · " + next
      }
    }
    return Label(text,systemImage:"timer").monospacedDigit()
      .foregroundStyle(alerts > 0 ? .orange : primaryText)
      .help(summary?.status(at:now,historical:!current,quiet:quiet) ?? "Review timers and custom alerts.")
  }

  var body:some View {
    Button(action:open) {
      if let summary, summary.nextDeadline != nil {
        TimelineView(.periodic(from:.now,by:1)) { clock in label(summary,now:stamp(clock.date)) }
      } else { label(summary,now:epoch()) }
    }.fixedSize().disabled(DashboardReportScope(store) == nil)
      .sheet(item:$target) { selection in WatchdogSheet(store:store,scope:selection) }
      .onChange(of:DashboardReportScope(store)) { _,scope in if target != scope { target = nil } }
  }
}

struct ManagedWatchdogs:View {
  @Environment(\.agentMeterQuietUpdates) private var quiet
  @ObservedObject var model:FleetToolModel
  let report:ObjectMap
  let open:(FleetToolAction)->Void

  private func allowed(_ operation:String) -> Bool {
    guard let op = FleetChange.Operation(rawValue:operation), op.scope == .timerControl,
          model.canManage(operation), model.saved == nil else { return false }
    return FleetToolAction.offers(op,in:["actions":model.actions])
  }

  private func change(_ review:WatchdogReview,ticket:Int) {
    guard model.generation == ticket, allowed(review.operation),
          let current = model.snapshot,let action = FleetToolAction(timer:review,report:current) else { return }
    open(action)
  }

  private func conditions(_ include:Bool) {
    var next = model.selection
    next.filters["--details"] = include ? "":nil
    next.filters["--offset"] = nil
    next.filters["--timer"] = nil
    model.select(next,drill:true)
  }

  var body:some View {
    let ticket = model.generation
    if let meta = report["fleet"] as? ObjectMap, let list = WatchdogList(report,local:false) {
      let age = FleetObservationAge(meta)
      let details = report["includesConditions"] as? Bool == true
      TimelineView(.periodic(from:.now,by:1)) { clock in
        let now = stamp(clock.date)
        let stale = age.stale(at:now) || now >= FleetToolTimers.cutoff(report,until:age.freshUntil)
        VStack(alignment:.leading,spacing:10) {
          HStack {
            Text(stale ? "Timers at capture" : "Timers").font(.title3.bold())
            Spacer()
            if model.saved == nil && model.chosen?.switches.contains("--details") == true {
              Button(details ? "Hide watch rules" : "Include watch rules") { conditions(!details) }
                .help("Viewing watch rules requires timers and insights access.")
            }
            if !stale && allowed("timer-set") {
              Button("New timer or rule…",systemImage:"plus") {
                guard let action = FleetToolAction(shortcut:"timer-set",host:model.host,target:model.machineID)
                  else { return }
                open(action)
              }
            }
          }
          Text(verbatim:list.summary.status(at:now,historical:stale,quiet:quiet)).monospacedDigit()
          Text(verbatim:report["scopeNote"] as? String ?? "").font(.callout).foregroundStyle(soft)
            .fixedSize(horizontal:false,vertical:true)
          if stale {
            Text("Historical report. Review a live read to check deadlines and alerts.").foregroundStyle(.orange)
          }
          ScrollView {
            WatchdogRows(list:list,historical:stale,now:now,canChange:allowed,select:{ change($0,ticket:ticket) })
          }
          if let total = report["matches"] as? Int,total > list.rows.count {
            Text("Showing \(list.rows.count) of \(total). Adjust Rows or Offset in Filters to see more.")
              .font(.caption).foregroundStyle(soft)
          }
        }
      }
    } else {
      Text("Unable to verify the selected timer report. Refresh access and try again.").foregroundStyle(.orange)
    }
  }
}
#endif
