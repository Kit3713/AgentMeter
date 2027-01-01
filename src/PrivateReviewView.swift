#if os(macOS) && !SWIFT_PACKAGE
import AppKit
import SwiftUI

/// A private session never travels through the CLI, a Dashboard report,
/// a diagnostics model, a copyable support summary or a user preference.
struct PrivateAlertRequest {
  let operation:String
  var host = ""
  var identity = ""
  var session = ""
  var recipient = Data()
  var bytes = Data()
}

@MainActor struct PrivateAlertClient {
  let request:(PrivateAlertRequest) async throws -> ObjectMap
  let verify:() async throws -> Void
  let enroll:(Bool) async throws -> Data
  let open:(Data,Data) async throws -> Data
  var awaitingOwner:() -> Bool = { false }

  private static let queue = DispatchQueue(label:"AgentMeter.private-review",qos:.userInitiated)
  static var desktop:Self {
    Self(request:{ request in
      let context = EngineContext.active
      return try await withCheckedThrowingContinuation { continuation in
        queue.async {
          continuation.resume(with:Result {
            try EngineContext.$active.withValue(context ?? EngineContext.fixture()) {
              try GuardDesktop.request(request.operation,host:request.host,identity:request.identity,
                session:request.session,recipient:request.recipient,bytes:request.bytes)
            }
          })
        }
      }
    },verify:{ try await PrivateReviewApple.verifyLocal() },
       enroll:{ persistent in
         if persistent { return try await PrivateReviewApple.enroll() }
         return try await PrivateReviewApple.enrollSession()
       },
       open:{ try await PrivateReviewApple.open($0,modulus:$1) },
       awaitingOwner:{ PrivateReviewApple.awaitingOwner })
  }
}

@MainActor final class PrivateAlertModel:ObservableObject {
  struct Peer:Equatable {
    let host:String
    let identity:String
  }
  struct PublicKey {
    let modulus:Data
    let key:String
    let pin:String
    let note:String
    let persistent:Bool
    let controller:String
    let reporter:String
    let preview:String
    static func verificationText(_ value:String) -> String {
      var result = ""
      for (offset,digit) in value.enumerated() {
        if offset > 0,offset % 8 == 0 { result += offset % 32 == 0 ? "\n" : " " }
        result.append(digit)
      }
      return result
    }
  }
  struct Status {
    let id:String
    let pending:Bool
    let observed:Int
    let expiry:Int
    let active:Int?
    let total:Int?
    let sealed:Data?
    let summary:String
    let note:String
    init?(_ raw:ObjectMap,remote:Bool,now:Int) {
      guard let id = raw["session"] as? String,FleetID.valid(id),
            let pending = AIPrivacyDisplay.flag(raw["pending"]),
            let observed = raw["asOf"] as? Int,(now-150...now+10).contains(observed),
            let expiry = raw["expiresAt"] as? Int,expiry > now,
            AIPrivacyDisplay.flag(raw["fresh"]) == true else { return nil }
      self.id = id
      self.pending = pending
      self.observed = observed
      self.expiry = expiry
      summary = raw["summary"] as? String ?? ""
      note = raw["note"] as? String ?? ""
      active = raw["active"] as? Int
      total = raw["total"] as? Int
      if remote,let rawSeal = raw["sealed"] {
        guard let encoded = rawSeal as? String,encoded.utf8.count == 512,
              let value = Data(base64Encoded:encoded),value.count == 384 else { return nil }
        sealed = value
      } else { sealed = nil }
    }
  }
  struct Detail {
    struct Row {
      let title:String,value:String,note:String
      let review:Bool
      let at:Int?
    }
    let title:String,summary:String,note:String
    let rows:[Row]
    let observed:Int,expiry:Int

    init?(_ raw:ObjectMap,peer:Peer?,now:Int,limit:Int) {
      guard let title = raw["title"] as? String,let summary = raw["summary"] as? String,
            let note = raw["note"] as? String,let observed = raw["asOf"] as? Int,
            (now-150...now+10).contains(observed),
            let expiry = raw["expiresAt"] as? Int,expiry > now,limit > now,
            let records = raw["rows"] as? [ObjectMap],records.count <= 32,
            AIPrivacyDisplay.flag(raw["fresh"]) == true,
            raw["host"] as? String == (peer?.host ?? "This computer") else { return nil }
      self.title = title
      self.summary = summary
      self.note = note
      self.observed = observed
      self.expiry = min(expiry,limit,now+45)
      rows = records.compactMap { row in
        guard let title = row["title"] as? String,let value = row["value"] as? String else { return nil }
        return Row(title:title,value:value,note:row["note"] as? String ?? "",
                   review:row["state"] as? String == "review",at:row["at"] as? Int)
      }
      if rows.count != records.count { return nil }
    }
  }

  private struct Follow {
    let id:String
    let began:Int
    let until:Int
    let reporterExpiry:Int
    let deadline:TimeInterval
    var observed:Int
    var next:TimeInterval
    func valid(at now:Int,uptime:TimeInterval) -> Bool {
      now >= began && now < until && uptime < deadline
    }
  }
  private enum Operation { case start,status,recipient,fetch,reveal,follow }
  private let client:PrivateAlertClient
  private let focused:(NSWindow?) -> Bool
  private let current:() -> Bool
  private let reachable:() -> Bool
  private let clock:() -> Int
  private let uptime:() -> TimeInterval
  let peer:Peer?
  private var generation = 0
  private var task:Task<Void,Never>?
  private var deadline:Task<Void,Never>?
  private var nextPoll = 0
  private var localLimit = 0
  weak var window:NSWindow?
  @Published private var operation:Operation?
  @Published private var follow:Follow?
  @Published private var requested:(until:Int,deadline:TimeInterval)?
  var followRequested:Bool { requested != nil }
  @Published private(set) var newNotice = false
  var followUntil:Int? { follow?.until }
  @Published private(set) var status:Status?
  @Published private(set) var detail:Detail?
  @Published private(set) var recipient:PublicKey?
  @Published private(set) var warning = ""
  @Published var presented = false
  var busy:Bool { operation != nil }
  // A sealed packet is available for every manual check, even on a
  // quiet server. Announce only a verified follow-up or a local notice.
  var pending:Bool { peer == nil ? status?.pending == true : newNotice }
  var label:String { peer?.host ?? "This computer" }
  var canFetch:Bool { peer.map { FleetID.valid($0.identity) && reachable() } == true }
  var ready:Bool { presented && current() && focused(window) }

  init(peer:Peer?,client:PrivateAlertClient,current:@escaping () -> Bool,
       reachable:@escaping () -> Bool,focused:@escaping (NSWindow?) -> Bool,
       clock:@escaping () -> Int = { epoch() },
       uptime:@escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
    self.peer = peer
    self.client = client
    self.current = current
    self.reachable = reachable
    self.focused = focused
    self.clock = clock
    self.uptime = uptime
  }

  private func release(_ id:String) {
    guard FleetID.valid(id) else { return }
    let send = client.request
    Task { _ = try? await send(PrivateAlertRequest(operation:"stop",session:id)) }
  }
  private func clear() {
    deadline?.cancel()
    deadline = nil
    detail = nil
  }
  private func invalidate() {
    generation &+= 1
    task?.cancel()
    task = nil
    operation = nil
    clear()
  }
  func stop() {
    invalidate()
    stopFollow()
    newNotice = false
    requested = nil
    if let status { release(status.id) }
    status = nil
    warning = ""
    localLimit = 0
  }
  func leave() {
    stop()
    recipient = nil
    presented = false
  }
  func conceal() {
    clear()
    if peer != nil {
      stop()
    } else if operation == .reveal || operation == .start {
      invalidate()
    }
  }
  /// The system prompt takes focus on some Macs. Keep just the pending
  /// operation while macOS checks the owner. Dismissal, sleep and a change
  /// of target still tear down the whole session.
  private var inSystemPrompt:Bool {
    (operation == .recipient || operation == .reveal) && presented && detail == nil &&
      current() && (peer == nil || canFetch) && client.awaitingOwner()
  }
  func lostFocus() {
    if !inSystemPrompt { conceal() }
  }
  func dismiss() {
    presented = false
    conceal()
  }
  func hideDetails() { clear() }

  /// The follow handle authorizes pending/not-pending only. It cannot be
  /// used in place of a sealed receipt or a new identity check.
  func stopFollow() {
    if operation == .follow { task?.cancel() }
    if let follow { release(follow.id) }
    follow = nil
  }

  private func pollFollow(_ watch:Follow,at now:Int) {
    guard ready,canFetch,let peer,let recipient else { conceal(); return }
    guard watch.valid(at:now,uptime:uptime()) else { stopFollow(); return }
    guard !busy,uptime() >= watch.next else { return }
    follow?.next = uptime()+30
    begin(.follow) { ticket in
      guard self.canFetch,watch.valid(at:self.clock(),uptime:self.uptime()) else { throw CancellationError() }
      let reply = try await self.client.request(PrivateAlertRequest(operation:"follow",
        host:peer.host,identity:peer.identity,session:watch.id,recipient:recipient.modulus))
      let finished = self.clock()
      guard self.accepts(ticket),self.canFetch,self.follow?.id == watch.id,
            watch.valid(at:finished,uptime:self.uptime()),
            reply["session"] as? String == watch.id,
            reply["expiresAt"] as? Int == watch.reporterExpiry,
            AIPrivacyDisplay.flag(reply["fresh"]) == true,
            let observed = reply["asOf"] as? Int,observed >= watch.observed,
            (finished-150...finished+10).contains(observed),
            let pending = AIPrivacyDisplay.flag(reply["pending"]) else { throw CancellationError() }
      if pending {
        self.stopFollow()
        self.newNotice = true
      } else {
        self.follow?.observed = observed
      }
    }
  }

  func tick(at now:Int) {
    guard current() else { leave(); return }
    if !ready && (detail != nil || operation == .reveal || follow != nil || newNotice) { lostFocus() }
    if let detail,now >= detail.expiry || now < detail.observed-10 || (peer != nil && !canFetch) { clear() }
    if let follow { pollFollow(follow,at:now) }
    if newNotice && !canFetch { newNotice = false }
    guard let status else { return }
    guard now < status.expiry,now >= status.observed-10,
          peer == nil ? now < localLimit : canFetch && (ready || inSystemPrompt) && now-status.observed <= 150 else {
      stop()
      warning = "The private session expired or lost access. Start a new check."
      return
    }
    if peer == nil,!busy,now >= nextPoll {
      refresh(.status,request:PrivateAlertRequest(operation:"status",session:status.id))
    }
  }

  private func begin(_ action:Operation,_ body:@escaping (Int) async throws -> Void) {
    guard !busy,current(),action == .status || ready else { return }
    generation &+= 1
    let ticket = generation
    operation = action
    if action != .status { warning = "" }
    task = Task { [weak self] in
      guard let self else { return }
      defer {
        if self.generation == ticket { self.operation = nil; self.task = nil }
      }
      guard self.accepts(ticket) else { return }
      do { try await body(ticket) }
      catch {
        guard self.generation == ticket,!Task.isCancelled else { return }
        // Never forward platform, transport or payload errors to the view.
        let identityError = PrivateReviewApple.verificationMessage(error)
        if action == .reveal && self.peer == nil {
          self.clear()
          self.warning = identityError ?? "Review unavailable. Verify your identity and try again."
        } else {
          self.stop()
          self.warning = identityError ?? (action == .recipient ? "Recipient unavailable. Check the current administrator connection to an AgentMeter 0.9.5 or newer reporter." :
            self.peer == nil ? "Local observation is unavailable. Check access and try again." :
            "Private report unavailable. Check the connection, dedicated approval, recipient and reporter version.")
        }
      }
    }
  }

  private func accepts(_ ticket:Int) -> Bool {
    generation == ticket && !Task.isCancelled && current() && (operation == .status || ready)
  }

  func start(network:Bool = false) {
    guard peer == nil,status == nil else { return }
    refresh(.start,request:PrivateAlertRequest(operation:network ? "start-network" : "start"))
  }
  func fetch(followChanges:Bool = false) {
    guard !busy,ready,let peer,canFetch,let recipient else { return }
    stop()
    // The verification prompt can take time. Never give that time back to
    // the five-minute budget, even if the two computers' clocks differ.
    if followChanges { requested = (clock()+300,uptime()+300) }
    refresh(.fetch,request:PrivateAlertRequest(operation:followChanges ? "fetch-follow":"fetch",host:peer.host,
      identity:peer.identity,recipient:recipient.modulus))
  }
  private func refresh(_ action:Operation,request:PrivateAlertRequest) {
    begin(action) { ticket in
      let raw = try await self.client.request(request)
      let now = self.clock()
      guard self.accepts(ticket),self.peer == nil || self.canFetch,
            let next = Status(raw,remote:self.peer != nil,now:now),
            action != .status || self.status?.id == next.id else {
        if action != .status,let id = raw["session"] as? String { self.release(id) }
        throw CancellationError()
      }
      if action == .start { self.localLimit = now+1800 }
      self.status = next
      self.nextPoll = now+2
    }
  }

  func prepare(persistent:Bool) {
    guard !busy,ready,let peer,canFetch else { return }
    stop()
    recipient = nil
    begin(.recipient) { ticket in
      let key = try await self.client.enroll(persistent)
      guard self.accepts(ticket),key.count == 384 else { throw CancellationError() }
      let raw = try await self.client.request(PrivateAlertRequest(operation:"recipient",host:peer.host,
        identity:peer.identity,recipient:key))
      guard self.accepts(ticket),self.canFetch,let local = try? GuardPublicKey(key),
            let controller = raw["controller"] as? String,raw["reporter"] as? String == peer.identity,
            let preview = try? local.preview(controller:controller,reporter:peer.identity),
            raw["preview"] as? String == preview,
            raw["key"] as? String == local.encoded,raw["pin"] as? String == local.pin else { throw CancellationError() }
      self.recipient = PublicKey(modulus:key,key:local.encoded,pin:local.pin,
        note:raw["note"] as? String ?? "",persistent:persistent,
        controller:controller,reporter:peer.identity,preview:preview)
    }
  }

  func reveal() {
    guard ready,!busy,detail == nil,let status,status.expiry > clock() else { return }
    let requestWindow = requested
    begin(.reveal) { [self] ticket in
      let raw:ObjectMap
      if let peer = self.peer {
        guard self.canFetch,let recipient = self.recipient,let sealed = status.sealed else { throw CancellationError() }
        var clear = try await self.client.open(sealed,recipient.modulus)
        defer { clear.resetBytes(in:clear.indices) }
        guard self.accepts(ticket),self.canFetch,status.expiry > self.clock() else { throw CancellationError() }
        raw = try await self.client.request(PrivateAlertRequest(operation:"open",host:peer.host,
          identity:peer.identity,session:status.id,recipient:recipient.modulus,bytes:clear))
      } else {
        try await self.client.verify()
        guard self.accepts(ticket),status.expiry > self.clock() else { throw CancellationError() }
        raw = try await self.client.request(PrivateAlertRequest(operation:"review",session:status.id))
      }
      let now = self.clock()
      // An open can finish after dismissal, replacement or cancellation.
      // Always close an unused secondary handle independently of the primary.
      var unused = raw["followSession"] as? String
      defer { if let unused,unused != status.id { self.release(unused) } }
      guard self.accepts(ticket),self.status?.id == status.id,self.peer == nil || self.canFetch,
            let report = Detail(raw,peer:self.peer,now:now,limit:self.peer == nil ? min(self.localLimit,status.expiry):status.expiry)
        else { throw CancellationError() }
      if self.peer != nil {
        self.status = nil
        self.release(status.id)
        self.requested = nil
        if let requestWindow {
          if let id = unused,FleetID.valid(id),id != status.id,
             let end = raw["followUntil"] as? Int,end > now,end <= now+300,
             now < requestWindow.until,self.uptime() < requestWindow.deadline {
            self.follow = Follow(id:id,began:now,until:min(end,requestWindow.until),reporterExpiry:end,
                                 deadline:min(requestWindow.deadline,self.uptime()+Double(end-now)),
                                 observed:report.observed,next:self.uptime()+30)
            unused = nil
          } else {
            self.warning = "Follow-up checks are unavailable. This report was opened once."
          }
        }
      }
      self.detail = report
      let lifetime = report.expiry-now
      self.deadline = Task { [weak self] in
        do { try await Task.sleep(for:.seconds(lifetime)) } catch { return }
        self?.clear()
      }
    }
  }
}

/// The owning workspace stays mounted while the private sheet is dismissed.
/// Nothing from the private panel enters app-wide navigation or restoration.
@MainActor struct PrivateAlertButton:View {
  @ObservedObject var store:Store
  @StateObject private var model:PrivateAlertModel

  init(store:Store,checks:DiagnosticsModel) {
    self.store = store
    let peer = checks.target.machine.map { PrivateAlertModel.Peer(host:$0.host,identity:$0.installation ?? "") }
    _model = StateObject(wrappedValue:PrivateAlertModel(peer:peer,client:.desktop,
      current:{ [weak checks] in checks?.current == true },
      reachable:{ [weak store] in
        guard let machine = store?.machines.active else { return false }
        return machine.managed && machine.route && machine.role == "administrator" && machine.fresh(at:epoch()) &&
          machine.id.installation == peer?.identity && machine.host == peer?.host
      },focused:{ window in
        guard let window,window === NSApp.keyWindow else { return false }
        return NSApp.isActive && !NSApp.isHidden && window.isVisible && !window.isMiniaturized &&
          window.occlusionState.contains(.visible)
      }))
  }

  private var title:String {
    if model.pending { return "Private alerts · Review" }
    if model.peer != nil { return model.followUntil == nil ? "Private alerts" : "Private alerts · On" }
    return model.status == nil ? "Private alerts" : "Private alerts · On"
  }
  var body:some View {
    Button { model.presented = true } label: {
      Label(title,systemImage:model.pending ? "exclamationmark.shield":"lock.shield")
        .foregroundStyle(model.pending ? Color.orange:accent)
        .frame(minHeight:28).padding(.horizontal,6).contentShape(Rectangle())
    }
    .accessibilityIdentifier("security.privateAlerts")
    .help("Review private configuration notices for the selected computer.")
    .sheet(isPresented:$model.presented,onDismiss:model.dismiss) {
      PrivateAlertSheet(model:model)
    }
    .onReceive(Timer.publish(every:1,on:.main,in:.common).autoconnect()) { date in
      if model.status != nil || model.detail != nil || model.busy || model.followUntil != nil || model.newNotice {
        model.tick(at:stamp(date))
      }
    }
    .onChange(of:model.pending) { _,pending in
      if pending,NSApp.isActive,let window = NSApp.keyWindow {
        NSAccessibility.post(element:window,notification:.announcementRequested,userInfo:[
          .announcement:"A private notice is ready for review.",
          .priority:NSAccessibilityPriorityLevel.medium.rawValue
        ])
      }
    }
    .onReceive(NotificationCenter.default.publisher(for:NSApplication.willResignActiveNotification)) { _ in model.lostFocus() }
    .onReceive(NotificationCenter.default.publisher(for:NSApplication.didHideNotification)) { _ in model.leave() }
    .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.sessionDidResignActiveNotification)) { _ in model.leave() }
    .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.screensDidSleepNotification)) { _ in model.leave() }
    .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.willSleepNotification)) { _ in model.leave() }
    .onChange(of:store.dashboardVisible) { _,visible in if !visible { model.leave() } }
    .onDisappear { model.leave() }
  }
}

private struct PrivateAlertWindow:NSViewRepresentable {
  let model:PrivateAlertModel
  final class Anchor:NSView {
    weak var model:PrivateAlertModel?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      model?.window = window
      // Best effort only. The OS and privileged screen recorders are outside
      // this presentation's trust boundary.
      window?.sharingType = .none
    }
  }
  func makeNSView(context:Context) -> Anchor {
    let view = Anchor()
    view.model = model
    return view
  }
  func updateNSView(_ nsView:Anchor,context:Context) {}
}

@MainActor private struct PrivateAlertSheet:View {
  @ObservedObject var model:PrivateAlertModel
  @State private var copied = false
  @State private var copiedPreview = false
  @State private var checkNetwork = false
  @State private var requestFollow = false
  @AppStorage(ViewerAccessibility.text) private var textScale = 100
  private var scope:String {
    model.peer == nil ? "Local · This computer":"Fleet · " + model.label
  }
  private var guide:some View {
    Link("Setup and limits",destination:URL(string:"https://github.com/Kit3713/AgentMeter/blob/feature/swift-parity/docs/private-alerts.md")!)
      .foregroundStyle(accent)
  }
  private var local:some View {
    VStack(alignment:.leading,spacing:12) {
      Text("Watch configuration changes").font(.title3.bold())
      Text("Watch metadata for AI settings, startup items, hosts, network and trust settings and AgentMeter policy for up to 30 minutes while this page is visible.")
      Text("File notices contain no file contents or writer identities. Missing targets and replacements can leave gaps.")
        .foregroundStyle(soft)
      Text("Notices stay in memory. Stop, leave this page or hide the dashboard to clear them.").font(.callout)
      Toggle("Include AI connection checks",isOn:$checkNetwork).disabled(model.busy)
      Text("Every 30 seconds, check for AI-linked listeners and child connections beyond loopback. Samples can miss brief activity. No addresses, ports or traffic contents are retained.")
        .font(.callout).foregroundStyle(soft)
      Text("Sensitive file access notices require a supported Linux or Windows reporter. This Mac can review them in Fleet Connect.")
        .font(.callout).foregroundStyle(soft)
      Button("Start private watch") { model.start(network:checkNetwork); checkNetwork = false }
        .buttonStyle(.borderedProminent)
        .disabled(model.busy).accessibilityIdentifier("security.privateStart")
    }
  }

  @ViewBuilder private var setup:some View {
    Text("Use this Mac as the recipient").font(.title3.bold())
    Text("Use an AgentMeter 0.9.5 or newer reporter with administrator enrollment, Insights and AI privacy access. Private alerts need separate approval on the reporter. You will verify your identity on this Mac.")
    HStack {
      if PrivateReviewApple.persistentSupported {
        Button("Use Keychain recipient") { copied = false; copiedPreview = false; model.prepare(persistent:true) }
      }
      Button("Use session recipient") { copied = false; copiedPreview = false; model.prepare(persistent:false) }
    }.disabled(model.busy || !model.canFetch)
    Text(verbatim:PrivateReviewApple.sessionNotice).font(.callout).foregroundStyle(soft)
    if let key = model.recipient {
      VStack(alignment:.leading,spacing:9) {
        Label(key.persistent ? "Keychain recipient":"Session recipient",systemImage:"key")
          .font(.headline)
        Text("1. Preview on \(model.label)").font(.callout.bold())
        Text("The preview command includes both installation IDs and the public key. Run it on the reporter to see a one-hour proposal. It grants no access.")
          .font(.callout).foregroundStyle(soft)
        Button(copiedPreview ? "Copied preview command":"Copy preview command") {
          guard model.canFetch,model.ready else { return }
          let board = NSPasteboard.general
          board.clearContents()
          copied = false
          copiedPreview = board.setString(key.preview,forType:.string)
        }.disabled(model.busy || !model.canFetch).accessibilityIdentifier("security.copyPrivatePreview")
        DisclosureGroup("Public key") {
          Text(verbatim:key.key).font(.caption.monospaced()).fixedSize(horizontal:false,vertical:true)
          Button(copied ? "Copied public key":"Copy public key") {
            guard model.canFetch,model.ready else { return }
            let board = NSPasteboard.general
            board.clearContents()
            copiedPreview = false
            copied = board.setString(key.key,forType:.string)
          }.disabled(model.busy || !model.canFetch).accessibilityIdentifier("security.copyPublicKey")
        }
        Text("2. Compare and approve").font(.callout.bold())
        Text(verbatim:key.note)
        Text("Ignore spaces and line breaks when comparing.").font(.caption).foregroundStyle(soft)
        Text("Controller").font(.caption.bold())
        Text(verbatim:PrivateAlertModel.PublicKey.verificationText(key.controller))
          .font(.callout.monospaced()).fixedSize(horizontal:false,vertical:true)
        Text("Reporter").font(.caption.bold())
        Text(verbatim:PrivateAlertModel.PublicKey.verificationText(key.reporter))
          .font(.callout.monospaced()).fixedSize(horizontal:false,vertical:true)
        Text("Fingerprint").font(.caption.bold())
        Text(verbatim:PrivateAlertModel.PublicKey.verificationText(key.pin))
          .font(.callout.monospaced()).fixedSize(horizontal:false,vertical:true)
        Text("Have the reporter administrator approve this public key for private alerts. Start its single collector with the option below, replacing PIN with this fingerprint. Extra checks require explicit approval and launch options on the reporter.")
        Text(verbatim:"--private-alerts PIN").font(.callout.monospaced())
      }.modifier(Panel())
      Toggle("Check for new notices for up to 5 minutes",isOn:$requestFollow)
        .disabled(model.busy || !model.canFetch).accessibilityIdentifier("security.requestFollow")
      Text("After verification, check every 30 seconds while this sheet is active. The first new notice stops checks. Details always need a new identity check.")
        .font(.callout).foregroundStyle(soft)
      Button("Check private alerts") {
        model.fetch(followChanges:requestFollow)
        requestFollow = false
      }.disabled(model.busy || !model.canFetch).accessibilityIdentifier("security.privateFetch")
    }
    if !model.canFetch {
      Text("Connect a current, managed Fleet reporter as an administrator. A shared or historical report cannot open private details.").foregroundStyle(.orange)
    }
    guide
  }

  @ViewBuilder private func status(_ value:PrivateAlertModel.Status) -> some View {
    let notice = model.peer == nil && value.pending
    Label(model.peer != nil ? "Sealed report ready" : notice ? "Review available" : "Private watch",
          systemImage:notice ? "exclamationmark.shield":"lock.shield")
      .font(.headline).foregroundStyle(notice ? Color.orange:accent)
    Text(verbatim:value.summary)
    Text(verbatim:value.note).font(.callout).foregroundStyle(soft)
    TimelineView(.periodic(from:.now,by:1)) { clock in
      let age = duration(max(0,stamp(clock.date)-value.observed))
      let expiry = duration(max(0,value.expiry-stamp(clock.date)))
      Text("Checked \(age) ago · Expires in \(expiry)").font(.callout.monospacedDigit())
    }
    if model.peer == nil || value.sealed != nil {
      Button("Verify and review") { model.reveal() }
        .disabled(model.busy).accessibilityIdentifier("security.privateReveal")
      Text("A fresh Mac identity check is required. Details hide after 45 seconds or when this window loses focus.")
        .font(.callout).foregroundStyle(soft)
    }
    if model.peer != nil {
      if model.followRequested {
        Text("After verification, check for new notices for up to 5 minutes without revealing details.")
          .font(.callout).foregroundStyle(soft)
      }
      Button("Check again") { model.fetch() }.disabled(model.busy || !model.canFetch)
    }
  }

  @ViewBuilder private var followUp:some View {
    if let end = model.followUntil {
      HStack {
        TimelineView(.periodic(from:.now,by:1)) { clock in
          let time = duration(max(0,end-stamp(clock.date)))
          Label("Checking every 30 seconds · \(time) left",systemImage:"clock")
            .foregroundStyle(accent).monospacedDigit()
        }
        Spacer()
        Button("Stop checks") { model.stopFollow() }.accessibilityIdentifier("security.stopFollow")
      }
    } else if model.newNotice {
      Label("New private activity. Check the reporter and verify again to review.",systemImage:"lock.shield")
        .foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
        .accessibilityIdentifier("security.newNotice")
    }
    if !model.warning.isEmpty { Text(verbatim:model.warning).foregroundStyle(.orange) }
  }

  @ViewBuilder private func details(_ report:PrivateAlertModel.Detail) -> some View {
    Text(verbatim:report.title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
    Text(dateAt(report.observed),format:.dateTime.year().month().day().hour().minute().second().timeZone())
      .font(.callout).foregroundStyle(soft)
    Text(verbatim:report.summary)
    Text(verbatim:report.note).font(.callout).foregroundStyle(soft)
    ForEach(report.rows.indices,id:\.self) { index in
      let row = report.rows[index]
      VStack(alignment:.leading,spacing:5) {
        Text(verbatim:row.title).font(.headline)
        Text(verbatim:row.value).foregroundStyle(row.review ? Color.orange:primaryText)
        if !row.note.isEmpty { Text(verbatim:row.note).foregroundStyle(soft) }
        if let time = row.at {
          Text(dateAt(time),format:.dateTime.year().month().day().hour().minute().second().timeZone()).font(.callout)
        }
      }.frame(maxWidth:.infinity,alignment:.leading).modifier(Panel()).accessibilityElement(children:.combine)
    }
  }
  private var panel:some View {
    VStack(alignment:.leading,spacing:14) {
      HStack {
        Label("Private alerts",systemImage:"lock.shield").font(.title2.bold()).accessibilityAddTraits(.isHeader)
        Spacer()
        if model.busy { ProgressView().controlSize(.small).accessibilityLabel("Checking private alerts") }
      }
      Text(verbatim:scope).font(.callout.bold()).foregroundStyle(soft)
      followUp
      Divider()
      ScrollView {
        VStack(alignment:.leading,spacing:12) {
          if let detail = model.detail {
            details(detail)
          } else if model.followUntil != nil || model.newNotice {
            Text("Only the presence of new notices can be checked. A new report will require fresh verification.")
            Button("Check again") { model.fetch() }.disabled(model.busy || !model.canFetch)
          } else {
            if let status = model.status { self.status(status) }
            else if model.peer == nil { local }
            else { setup }
          }
        }.frame(maxWidth:.infinity,alignment:.leading).padding(.trailing,8)
      }
      Divider()
      HStack {
        if let detail = model.detail {
          let expiry = detail.expiry
          TimelineView(.periodic(from:.now,by:1)) { clock in
            Text("Hides in \(max(0,expiry-stamp(clock.date))) s").monospacedDigit()
          }
        } else if model.status != nil {
          Button(model.peer == nil ? "Stop and clear":"Discard report") { model.stop() }
        }
        Spacer()
        if model.detail != nil {
          Button("Hide details") { model.hideDetails() }
        }
        Button("Done") { model.dismiss() }.keyboardShortcut(.cancelAction)
      }
    }.padding(20).textSelection(.disabled).privacySensitive().background(ink)
      .background(PrivateAlertWindow(model:model))
      .transaction { $0.disablesAnimations = true }
      .onReceive(NotificationCenter.default.publisher(for:NSWindow.didResignKeyNotification)) { event in
        if let sheet = model.window,event.object as? NSWindow === sheet { model.lostFocus() }
      }
      .onDisappear { model.dismiss() }
  }

  var body:some View {
    let scale = CGFloat(ViewerAccessibility.percent(textScale))/100
    panel.modifier(ViewerAccessibilityModifier(minimum:CGSize(width:540,height:350)))
      .frame(width:560*scale,height:min(475*scale,520))
  }
}
#endif
