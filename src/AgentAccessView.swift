#if os(macOS) && !SWIFT_PACKAGE
import AppKit
import SwiftUI

/// The dashboard receives neither the journal nor a reusable verification.
/// Summaries and revisions never fetch recent requests.
struct AccessPolicySnapshot {
  let mode:AgentAccess.Mode
  let recording:Bool
  let asOf:Int
  init?(_ raw:ObjectMap,at now:Int) {
    guard raw["protection"] as? String == "owner",
          let name = raw["mode"] as? String,let mode = AgentAccess.Mode(rawValue:name),
          let recording = raw["recording"] as? NSNumber,isBoolean(recording),
          let asOf = QuotaPolicy.number(raw["asOf"]) as? Int,
          asOf > 0,asOf <= now+5,now-asOf <= 10 else { return nil }
    self.mode = mode
    self.recording = recording.boolValue
    self.asOf = asOf
  }
  func needsOwner(for next:AgentAccess.Mode,record:Bool,clear:Bool) -> Bool {
    func level(_ value:AgentAccess.Mode) -> Int {
      switch value {
      case .allow: return 0
      case .noMCP: return 1
      case .noAutomation: return 2
      }
    }
    return clear || (recording && !record) || level(next) < level(mode)
  }
}

struct AccessReview {
  struct Row:Identifiable {
    struct ID:Hashable {
      let hour:Int,source:String,scope:String,operation:String,allowed:Bool
    }
    let id:ID
    let count:Int
    var label:String { id.allowed ? "Allowed":"Blocked" }
    var amount:String { String(count) + (count == cap ? "+":"") }
    var subject:String { id.source + " · " + id.scope + " · " + id.operation }
    private static let operations = ["plans":"Plans","activity":"Activity","resources":"Resources",
      "power":"Power","diagnostics":"Diagnostics","watchdogs":"Timers","glance":"Glance",
      "storage":"Storage","fleet":"Fleet","privacy":"Privacy","other":"Other"]

    init?(_ raw:ObjectMap,asOf:Int) {
      guard let hour = QuotaPolicy.number(raw["hour"]) as? Int,hour >= 0,hour % 3600 == 0,
            (0..<AgentAccessJournal.hours).contains(asOf / 3600 - hour / 3600),
            let source = raw["source"] as? String,["mcp","cli"].contains(source),
            let scope = ["local":"This computer","machine":"Managed computer","fleet":"Fleet"][raw["scope"] as? String ?? ""],
            let category = Self.operations[raw["operation"] as? String ?? ""],
            let allowed = raw["allowed"] as? NSNumber,isBoolean(allowed),
            let n = QuotaPolicy.number(raw["count"]) as? Int,(1...AccessReview.cap).contains(n) else { return nil }
      id = ID(hour:hour,source:source.uppercased(),scope:scope,operation:category,allowed:allowed.boolValue)
      count = n
    }
  }
  static let cap = Int(AgentAccessJournal.saturation)
  let rows:[Row]
  let asOf:Int

  init?(_ raw:ObjectMap,asOf:Int) {
    guard let available = raw["historyAvailable"] as? NSNumber,isBoolean(available),available.boolValue,
          let events = raw["events"] as? [ObjectMap],
          events.count <= AgentAccessJournal.hours * AgentAccessJournal.size else { return nil }
    var seen = Set<Row.ID>()
    var rows = [Row]()
    for event in events {
      guard let row = Row(event,asOf:asOf),seen.insert(row.id).inserted else { return nil }
      rows.append(row)
    }
    self.rows = rows.sorted { $0.id.hour > $1.id.hour }
    self.asOf = asOf
  }

  func total(allowed:Bool) -> String {
    let matching = rows.filter { $0.id.allowed == allowed }
    let n = matching.reduce(0) { $0 + $1.count }
    return n.formatted() + (matching.contains { $0.count == Self.cap } ? "+":"")
  }
}

enum AccessPanelRequest {
  case summary
  case history
  case change(AccessPolicySnapshot,AgentAccess.Mode,Bool,clear:Bool)
  var requiresOwner:Bool {
    switch self {
    case .summary: return false
    case .history: return true
    case let .change(previous,next,record,clear):
      return previous.needsOwner(for:next,record:record,clear:clear)
    }
  }
}

@MainActor struct AccessPanelClient {
  let send:(AccessPanelRequest) async throws -> ObjectMap
  let verify:() async throws -> Void
  let prompting:() -> Bool
  let focused:(NSWindow?) -> Bool
  static var desktop:Self {
    Self(send:{ request in
      let directory = AgentAccess.testDirectory
      let work = Task.detached(priority:.userInitiated) {
        try AgentAccess.$testDirectory.withValue(directory) {
          try Task.checkCancellation()
          switch request {
          case .summary: return try AgentAccess.status(summary:true)
          case .history: return try AgentAccess.status()
          case let .change(previous,next,record,clear):
            return try AgentAccess.configure(mode:next.rawValue,recording:record,clear:clear,
              expectedMode:previous.mode.rawValue,expectedRecording:previous.recording)
          }
        }
      }
      return try await withTaskCancellationHandler {
        try await work.value
      } onCancel: { work.cancel() }
    },verify:{ try await PrivateReviewApple.verifyLocal() },
      prompting:{ PrivateReviewApple.awaitingOwner },
      focused:{ window in
        guard let window else { return false }
        return NSApp.isActive && !NSApp.isHidden && NSApp.keyWindow === window &&
          window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
      })
  }
}

/// No log data lives in Store, diagnostic reports, user preferences or exports.
@MainActor final class AccessPanelModel:ObservableObject {
  @Published private(set) var summary:AccessPolicySnapshot?
  @Published private(set) var review:AccessReview?
  @Published private(set) var busy = false
  @Published private(set) var presented = false
  @Published private(set) var message = ""
  private(set) var expiry = 0
  private var verifying = false
  private var awaitingSheet = false
  private var operation:Task<Void,Never>?
  private var deadline:Task<Void,Never>?
  private var revision = 0
  private let client:AccessPanelClient
  private let current:() -> Bool
  private let clock:() -> Int
  weak var parent:NSWindow?
  weak var sheet:NSWindow?

  init(client:AccessPanelClient,current:@escaping () -> Bool,clock:@escaping () -> Int = { epoch() }) {
    self.client = client
    self.current = current
    self.clock = clock
  }
  private var focused:Bool { current() && client.focused(presented ? sheet:parent) }

  func refresh() {
    guard current(),!presented,!busy else { return }
    run(.summary)
  }
  func change(mode:AgentAccess.Mode? = nil,record:Bool? = nil,clear:Bool = false) {
    guard let summary,!presented,!busy,focused else { return }
    let next = mode ?? summary.mode
    let recording = record ?? summary.recording
    guard clear || next != summary.mode || recording != summary.recording else { return }
    run(.change(summary,next,recording,clear:clear))
  }

  /// Only a deliberate button press creates a pending request. The sheet must
  /// be visible and key before macOS can ask its owner for authentication.
  func present() {
    guard summary != nil,!presented,!busy,focused else { return }
    message = ""
    awaitingSheet = true
    presented = true
  }
  func beginReview() {
    guard presented,awaitingSheet,focused else { return }
    awaitingSheet = false
    run(.history)
  }

  private func run(_ request:AccessPanelRequest) {
    revision &+= 1
    let ticket = revision
    busy = true
    message = ""
    operation = Task { [weak self] in
      guard let self else { return }
      defer {
        if self.revision == ticket {
          self.busy = false
          self.verifying = false
          self.operation = nil
        }
      }
      @MainActor func valid() -> Bool { !Task.isCancelled && self.revision == ticket && self.current() }
      guard valid() else { return }
      if request.requiresOwner {
        guard self.focused else { self.dismiss(); return }
        self.verifying = true
        do { try await self.client.verify() }
        catch {
          if valid() {
            self.message = "macOS did not confirm your identity. Nothing was changed or shown."
            self.presented = false
          }
          return
        }
        guard valid() else { return }
        self.verifying = false
        guard self.focused else { self.dismiss(); return }
      }
      do {
        let response = try await self.client.send(request)
        guard valid() else { return }
        let now = self.clock()
        guard let policy = AccessPolicySnapshot(response,at:now) else { throw AgentAccess.unavailable }
        self.summary = policy
        switch request {
        case .history:
          guard self.presented,self.focused else { self.dismiss(); return }
          guard let review = AccessReview(response,asOf:policy.asOf) else {
            self.message = "Could not read the recent request counts."
            self.presented = false
            return
          }
          self.expiry = now+45
          self.review = review
          self.deadline = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(45)) } catch { return }
            if self?.revision == ticket { self?.dismiss() }
          }
        case .summary: break
        case .change(_,_,_,let clear):
          self.message = clear ? "Saved request counts cleared.":"Access settings updated."
        }
      } catch {
        guard valid() else { return }
        if case .history = request {
          self.message = "Recent request counts are unavailable."
        } else {
          self.summary = nil
          self.message = "The access settings could not be confirmed. Refresh before making changes."
        }
        self.presented = false
      }
    }
  }

  func tick() {
    if !current() { leave(); return }
    if let review, clock() >= expiry || clock() < review.asOf - 5 || !focused { dismiss() }
  }
  func lostFocus() {
    if verifying && client.prompting() && current() && review == nil { return }
    if presented || verifying { dismiss() }
  }
  func dismiss() {
    revision &+= 1
    operation?.cancel()
    operation = nil
    deadline?.cancel()
    deadline = nil
    review = nil
    expiry = 0
    verifying = false
    busy = false
    awaitingSheet = false
    presented = false
  }
  func leave() {
    dismiss()
    message = ""
    summary = nil
  }
}

private struct AccessWindowAnchor:NSViewRepresentable {
  let model:AccessPanelModel
  var review = false
  final class Anchor:NSView {
    weak var model:AccessPanelModel?
    var review = false
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if review {
        model?.sheet = window
        window?.sharingType = .none
      } else {
        model?.parent = window
      }
    }
  }
  func makeNSView(context:Context) -> Anchor {
    let view = Anchor()
    view.model = model
    view.review = review
    return view
  }
  func updateNSView(_ view:Anchor,context:Context) {}
}

@MainActor struct AgentAccessSettings:View {
  @ObservedObject var store:Store
  @StateObject private var model:AccessPanelModel
  @State private var expanded = false
  @State private var confirmClear = false

  init(store:Store) {
    self.store = store
    _model = StateObject(wrappedValue:AccessPanelModel(client:.desktop,current:{ [weak store] in
      guard let store else { return false }
      return store.machines.local && store.page == .security && !store.setup && store.dashboardVisible
    }))
  }
  private func explanation(_ mode:AgentAccess.Mode) -> String {
    switch mode {
    case .allow: return "The terminal (CLI) and connected assistants (MCP) can request AgentMeter data."
    case .noMCP: return "Blocks MCP tools, including timer changes. Agents with shell access can still use the CLI."
    case .noAutomation: return "Blocks MCP tools and CLI data requests, including those from terminal widgets and people."
    }
  }

  private func controls(_ snapshot:AccessPolicySnapshot) -> some View {
    VStack(alignment:.leading,spacing:7) {
      Picker("Data access",selection:Binding(get:{ snapshot.mode },set:{ model.change(mode:$0) })) {
        Text("Allow both").tag(AgentAccess.Mode.allow)
        Text("Block MCP").tag(AgentAccess.Mode.noMCP)
        Text("Block MCP and CLI").tag(AgentAccess.Mode.noAutomation)
      }.pickerStyle(.segmented).accessibilityIdentifier("security.access.mode")
      Text(verbatim:explanation(snapshot.mode)).font(.callout)
      HStack(spacing:12) {
        Toggle("Record hourly counts",isOn:Binding(get:{ snapshot.recording },set:{ model.change(record:$0) }))
          .toggleStyle(.switch).controlSize(.small).tint(accent)
          .accessibilityIdentifier("security.access.record")
        Spacer(minLength:0)
        Button("Recent requests…",systemImage:"lock") { model.present() }
          .accessibilityIdentifier("security.access.review")
        Button("Clear…") { confirmClear = true }
          .accessibilityLabel("Clear saved request counts").accessibilityIdentifier("security.access.clear")
      }
      if confirmClear {
        HStack {
          Text("Delete all saved hourly counts? Recording settings stay unchanged.")
          Spacer(minLength:0)
          Button("Cancel") { confirmClear = false }
          Button("Delete counts",role:.destructive) {
            confirmClear = false
            model.change(clear:true)
          }
        }.font(.callout)
      }
      Text("Optional counts omit commands, names and prompts. Stopping recording keeps saved counts. Other software running under your Mac account may read these files.")
        .font(.caption).foregroundStyle(soft)
      Text("macOS checks your identity to view or delete counts, stop recording or relax restrictions. The dashboard, native widgets, collectors, incoming status updates and authorized Fleet service keep working.")
        .font(.caption).foregroundStyle(soft)
    }.disabled(model.busy)
  }

  @ViewBuilder private var content:some View {
    if !store.machines.local {
      TimelineView(.periodic(from:.now,by:15)) { clock in
        let machine = store.machines.active
        let note = AgentAccess.remoteRequirement(version:machine?.version,
          fresh:machine?.fresh(at:stamp(clock.date)) == true)
        Text(verbatim:note + " Reviewing counts requires an identity check on that desktop.")
          .font(.callout).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
      }
    } else {
      VStack(alignment:.leading,spacing:7) {
        if let policy = model.summary { controls(policy) }
        HStack {
          if model.busy { ProgressView().controlSize(.small).accessibilityLabel("Checking access settings") }
          if !model.message.isEmpty {
            Text(verbatim:model.message).font(.callout).foregroundStyle(model.summary == nil ? .orange:soft)
          }
          Spacer(minLength:0)
          if let policy = model.summary {
            Text("Checked " + dateAt(policy.asOf).formatted(date:.abbreviated,time:.shortened))
              .font(.caption).foregroundStyle(soft)
          }
          Button("Refresh",systemImage:"arrow.clockwise") { model.refresh() }.disabled(model.busy)
            .accessibilityLabel("Refresh AgentMeter access settings")
        }
      }
    }
  }

  var body:some View {
    DisclosureGroup(isExpanded:$expanded) {
      content.frame(maxWidth:.infinity,alignment:.leading).padding(.top,8)
    } label: {
      HStack {
        Label("Access to AgentMeter data",systemImage:"lock.shield").fontWeight(.semibold)
        Spacer(minLength:4)
        Text(verbatim:store.machines.title).font(.caption).foregroundStyle(soft).lineLimit(1)
      }.contentShape(Rectangle())
    }
    .accessibilityIdentifier("security.access.settings")
    .padding(10).background(panelSurface,in:RoundedRectangle(cornerRadius:10))
    .background(AccessWindowAnchor(model:model))
    .onChange(of:expanded) { _,shown in
      confirmClear = false
      if shown { model.refresh() } else { model.leave() }
    }
    .onChange(of:store.machines.selected) { _,_ in
      expanded = false
      confirmClear = false
      model.leave()
    }
    .onChange(of:store.page) { _,page in if page != .security { model.leave() } }
    .onChange(of:store.dashboardVisible) { _,visible in
      if !visible { model.leave(); confirmClear = false }
      else if expanded { model.refresh() }
    }
    .onReceive(NotificationCenter.default.publisher(for:NSApplication.willResignActiveNotification)) { _ in model.lostFocus() }
    .onReceive(NotificationCenter.default.publisher(for:NSWindow.didResignKeyNotification)) { note in
      guard let window = note.object as? NSWindow else { return }
      if window === (model.presented ? model.sheet:model.parent) { model.lostFocus() }
    }
    .onReceive(NotificationCenter.default.publisher(for:NSApplication.didHideNotification)) { _ in model.dismiss() }
    .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.sessionDidResignActiveNotification)) { _ in model.dismiss() }
    .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.screensDidSleepNotification)) { _ in model.dismiss() }
    .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.willSleepNotification)) { _ in model.dismiss() }
    .onDisappear { model.leave() }
    .sheet(isPresented:Binding(get:{ model.presented && store.machines.local },set:{ if !$0 { model.dismiss() } })) {
      AccessActivitySheet(model:model)
    }
  }
}

@MainActor private struct AccessActivitySheet:View {
  @ObservedObject var model:AccessPanelModel
  @AppStorage(ViewerAccessibility.text) private var textScale = 100
  @State private var blockedOnly = false
  @State private var source = "All"

  private static let hour:DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier:"en_US_POSIX")
    f.timeZone = TimeZone(secondsFromGMT:0)
    f.dateFormat = "MMM d, HH:mm 'UTC'"
    return f
  }()

  private func entry(_ row:AccessReview.Row) -> some View {
    VStack(alignment:.leading,spacing:3) {
      HStack(spacing:8) {
        Label(row.label,systemImage:row.id.allowed ? "checkmark.circle":"hand.raised")
          .foregroundStyle(row.id.allowed ? accent:.orange).fontWeight(.semibold)
        Text(verbatim:row.subject)
        Spacer(minLength:4)
        Text(verbatim:row.amount).font(.headline.monospacedDigit())
      }
      Text(verbatim:Self.hour.string(from:dateAt(row.id.hour))).font(.caption).foregroundStyle(soft)
    }.padding(.vertical,5).accessibilityElement(children:.combine)
  }

  private func detail(_ report:AccessReview) -> some View {
    let rows = report.rows.filter { (!blockedOnly || !$0.id.allowed) && (source == "All" || $0.id.source == source) }
    return VStack(alignment:.leading,spacing:9) {
      Text(verbatim:report.total(allowed:true) + " allowed · " + report.total(allowed:false) + " blocked")
        .font(.headline.monospacedDigit())
      Text(verbatim:"24 hourly slots through " + Self.hour.string(from:dateAt(report.asOf)) +
        ". Counts reflect recorded decisions, including people using the CLI. They do not identify callers or confirm success. A + means at least that many.")
        .font(.callout).foregroundStyle(soft)
      HStack {
        Picker("Source",selection:$source) {
          ForEach(["All","CLI","MCP"],id:\.self) { Text($0).tag($0) }
        }.pickerStyle(.segmented).frame(width:250)
        Spacer()
        Toggle("Blocked only",isOn:$blockedOnly)
      }
      Divider()
      ScrollView {
        LazyVStack(alignment:.leading,spacing:4) {
          if rows.isEmpty { Text("No matching counts recorded.").foregroundStyle(soft) }
          ForEach(rows) { row in
            entry(row)
            Divider()
          }
        }.padding(.trailing,8)
      }
      Text("Older hourly slots are replaced on reuse. Clear saved counts to delete them now.")
        .font(.caption).foregroundStyle(soft)
    }
  }

  private var panel:some View {
    VStack(alignment:.leading,spacing:12) {
      Label("Recent requests · This computer",systemImage:"lock.shield")
        .font(.title2.bold()).accessibilityAddTraits(.isHeader)
      if let report = model.review {
        detail(report)
      } else {
        Spacer()
        ProgressView("Verifying access…").frame(maxWidth:.infinity)
        Spacer()
      }
      HStack {
        if model.review != nil {
          TimelineView(.periodic(from:.now,by:1)) { clock in
            Text("Hides in \(max(0,model.expiry-stamp(clock.date))) s").monospacedDigit()
          }
        }
        Spacer()
        Button("Done") { model.dismiss() }.keyboardShortcut(.cancelAction)
      }
    }.padding(20).background(ink).textSelection(.disabled).privacySensitive()
      .transaction { $0.disablesAnimations = true }
      .background(AccessWindowAnchor(model:model,review:true))
  }
  var body:some View {
    let scale = CGFloat(ViewerAccessibility.percent(textScale))/100
    panel.modifier(ViewerAccessibilityModifier(minimum:CGSize(width:540,height:390)))
      .frame(width:590*scale,height:min(480*scale,560))
      .task {
        // The parent sheet transfers key-window status asynchronously.
        for _ in 0..<20 {
          guard model.presented,!Task.isCancelled else { return }
          model.beginReview()
          if model.busy || model.review != nil { return }
          do { try await Task.sleep(for:.milliseconds(50)) } catch { return }
        }
        model.dismiss()
      }
      .onReceive(Timer.publish(every:1,on:.main,in:.common).autoconnect()) { _ in model.tick() }
      .onDisappear { if model.presented { model.dismiss() } }
  }
}
#endif
