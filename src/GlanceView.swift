#if os(macOS) && !SWIFT_PACKAGE
import AppKit
import SwiftUI

/// Selection belongs to the viewer. Persist an installation ID rather than
/// reusing a nickname if a computer is removed and its name is reassigned.
struct MacPin:Equatable {
  static let presets = [("attention","Attention"),("quota","Plan limits"),("build","Build"),
                        ("local","Local AI"),("fleet","Fleet")]
  // Reset appearance leaves the user's destination and sharing choice intact.
  static let resetKeys = ["menuPercent","menuWindow","menuClick","hidePanelQuotaValues","hidePanelForecast",
                          "quotaPalette","menuCompact","menuCaption","dockMetric","panelReport","panelTheme"]
  let target:String
  let preset:String
  init(_ target:String,preset:String) {
    self.target = target
    self.preset = Self.presets.contains { $0.0 == preset } ? preset : "attention"
  }
  init(_ prefs:UserDefaults) {
    self.init(prefs.string(forKey:"glanceTarget") ?? "@local",
              preset:prefs.string(forKey:"glancePreset") ?? "attention")
  }
  var local:Bool { target == "@local" }
  var fleet:Bool { target == "@fleet" }
  var installation:String? {
    guard target.hasPrefix("id:") else { return nil }
    let id = String(target.dropFirst(3))
    return FleetID.valid(id) ? id:nil
  }
  var label:String { local ? "This computer" : fleet ? "All computers":"Pinned computer" }
  var scope:String { local ? "local" : fleet ? "fleet":"machine" }
  var arguments:[String]? {
    let args = ["--preset",preset,"--json"]
    if local { return args }
    if fleet { return args + ["--fleet"] }
    guard installation != nil else { return nil }
    return args + ["--machine",target]
  }
  func matches(_ row:DashboardMachine) -> Bool {
    guard let id = installation else { return false }
    return row.id.installation == id
  }
  static func selection(_ store:Store) -> String? {
    if store.page.area == .fleet { return "@fleet" }
    if store.machines.local { return "@local" }
    return store.machines.active?.id.installation.map { "id:"+$0 }
  }
}

/// Consume the shared projection as-is. A partial report can include current
/// readings, never fabricated zeroes. The engine owns each observation cutoff.
struct MacGlance {
  struct Metric:Identifiable {
    let id:String,label:String,text:String
    let deadline:Int?
    func display(at now:Int) -> String {
      guard let deadline else { return text }
      return deadline > now ? "in " + duration(deadline-now):"—"
    }
  }
  struct Window {
    let kind:Int?
    let label:String
    let left:Double?
    let minutes:Int
    let reset:Int?
    var forecast:String? = nil
    var period:String { minutes == 300 ? "5h":"7d" }
  }
  let pin:MacPin
  let state:String,host:String,source:String,title:String,detail:String,compact:String
  let sampled:Int?,validUntil:Int?,waiting:Int?,busy:Int?,expired:Int?,activityAt:Int?
  let waitingComplete:Bool
  let metrics:[Metric]
  let quotas:[Window]

  private static func number(_ input:Any?) -> Double? {
    guard let n = input as? NSNumber,!isBoolean(n),n.doubleValue.isFinite else { return nil }
    return n.doubleValue
  }
  private static func count(_ input:Any?) -> Int? {
    guard let n = number(input),let value = Int(exactly:n),value >= 0 else { return nil }
    return value
  }
  private static func line(_ input:Any?,max:Int = 128) -> String? {
    guard let s = input as? String,s.utf8.count <= max,!s.isEmpty,
          !s.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else { return nil }
    return s
  }
  init?(_ raw:ObjectMap,pin:MacPin,now:Int) {
    guard pin.arguments != nil,Self.count(raw["schema"]) == 1,
          raw["scope"] as? String == pin.scope,raw["preset"] as? String == pin.preset,
          let status = raw["state"] as? String,["fresh","partial","stale","unavailable","denied"].contains(status),
          let name = Self.line(raw["host"]),
          pin.installation == nil ? name == pin.target : MachineReport.validName(name),
          let origin = Self.line(raw["source"]) else { return nil }
    self.pin = pin
    host = pin.installation == nil ? pin.label:name
    source = origin
    state = status
    sampled = Self.count(raw["observedAt"])
    validUntil = Self.count(raw["validUntil"])
    let current = ["fresh","partial"].contains(status) && (validUntil ?? 0) > now &&
      (sampled.map { $0 > 0 && $0 <= now + 10 } ?? false)
    let verified = raw["waitingComplete"] as? NSNumber
    waitingComplete = current && verified.map { isBoolean($0) && $0.boolValue } == true
    waiting = current ? Self.count(raw["waiting"]):nil
    busy = current ? Self.count(raw["busy"]):nil
    activityAt = waitingComplete ? Self.count(raw["activityAt"]):nil
    expired = current ? Self.count(raw["expired"]):nil
    title = current ? Self.line(raw["title"]) ?? "Current readings":""
    detail = current ? Self.line(raw["detail"],max:320) ?? "":""
    compact = current ? Self.line(raw["compact"]) ?? "":""
    var seen = Set<String>()
    metrics = current ? (raw["metrics"] as? [ObjectMap] ?? []).prefix(8).compactMap { value -> Metric? in
      guard let id = Self.line(value["id"]),let label = Self.line(value["label"]),
            let text = Self.line(value["text"]),seen.insert(id).inserted else { return nil }
      let deadline = ["timers.next","quota.reset"].contains(id) && value["unit"] as? String == "unix"
        ? Self.count(value["value"]):nil
      return Metric(id:id,label:label,text:text,deadline:deadline)
    } : []
    quotas = current ? (raw["quotas"] as? [ObjectMap] ?? []).prefix(64).compactMap { item -> Window? in
      guard let label = Self.line(item["label"]),let minutes = Self.count(item["minutes"]),
            minutes == 300 || minutes == 10080 else { return nil }
      let kind = Self.count(item["provider"]).flatMap { $0 <= 4 ? $0:nil }
      let reset = Self.count(item["reset"])
      let left = Self.number(item["leftPct"]).flatMap {
        (0...100).contains($0) && (reset ?? 0) > now ? $0:nil
      }
      let end = Self.count(item["forecastUntil"])
      let forecast = left != nil && (end ?? 0) > now && (end ?? 0) <= (reset ?? 0)
        ? Self.line(item["forecast"],max:42) : nil
      return Window(kind:kind,label:label,left:left,minutes:minutes,reset:reset,forecast:forecast)
    } : []
  }
  func current(at now:Int) -> Bool {
    ["fresh","partial"].contains(state) && (validUntil ?? 0) > now &&
      (sampled.map { $0 > 0 && $0 <= now+10 } ?? false)
  }
  func status(at now:Int) -> String {
    if current(at:now) { return state == "fresh" ? "Current":"Partial" }
    if state == "denied" { return "Access unavailable" }
    return state == "unavailable" ? "Unavailable":"Stale"
  }
  func age(at now:Int) -> String {
    guard let sampled,sampled > 0,sampled <= now+10 else { return source }
    return source + " · " + duration(max(0,now-sampled)) + " ago"
  }
  func dock(_ mode:Int,now:Int) -> String? {
    guard current(at:now) else { return nil }
    let n:Int?
    switch mode {
    case 1: n = waitingComplete ? waiting:nil
    case 2: n = expired
    case 3: n = busy
    default: n = nil
    }
    guard let n,n > 0 else { return nil }
    return n > 99 ? "99+":String(n)
  }
}

struct MenuQuota:Equatable {
  let kind:Int
  let label:String
  let left:Double
  let window:String
  var caption:String {
    if left == -2 { return "Old" }
    return ChartGeometry.allowanceLabel(left)
  }
  var explanation:String {
    [label,window,QuotaPaint.precise(left)].filter { !$0.isEmpty }.joined(separator:" · ")
  }

  static func marks(_ rows:[MacGlance.Window],window:Int) -> [MenuQuota] {
    var result = [MenuQuota]()
    var positions = [String:Int]()
    for row in rows {
      guard let kind = row.kind, window == 0 || window == row.minutes else { continue }
      let key = String(kind) + "/" + row.label
      let candidate = MenuQuota(kind:kind,label:row.label,left:row.left ?? -1,window:row.period)
      if let index = positions[key] {
        if candidate.left >= 0 && (result[index].left < 0 || result[index].left > candidate.left) { result[index] = candidate }
      } else {
        positions[key] = result.count
        result.append(candidate)
      }
    }
    return result
  }
  static func selected(_ report:MacGlance?,meter:Meter?,pin:MacPin,prefs:UserDefaults,now:Int) -> [MenuQuota] {
    let preferred = prefs.integer(forKey:"menuWindow")
    let window = [300,10080].contains(preferred) ? preferred : 0
    var results:[MenuQuota] = []
    if pin.local,let meter,meter.matchesProfiles {
      let visible = Set(meter.visible)
      let live = report.flatMap { $0.pin == pin && $0.current(at:now) ? $0:nil }
      let projected = marks(live?.quotas ?? [],window:window)
      var counts = [Int:Int]()
      for i in sources.indices where sources[i].enabled && (0...4).contains(sources[i].kind) {
        let kind = sources[i].kind
        counts[kind,default:0] += 1
        guard !prefs.bool(forKey:"hideRing." + keys[i]) else { continue }
        let label = GlanceWindow.label(kind:kind,ordinal:counts[kind] ?? 1)
        // Include a just-delivered status receipt even when the collector's
        // local meter predates it. Never treat a hidden plan as a new account.
        if let current = projected.first(where:{ $0.kind == kind && $0.label == label }) {
          results.append(current)
          continue
        }
        guard visible.contains(i) else { continue }
        let samples = meter.limits.filter {
          $0.provider == i && (window == 0 || window == $0.minutes) && meter.matchesQuotaBinding($0)
        }
        let valid = samples.filter { $0.valid(now) }.min { $0.leftPct < $1.leftPct }
        let amount = valid?.leftPct ?? (samples.isEmpty ? -1.0:-2.0)
        results.append(MenuQuota(kind:kind,label:label,left:amount,window:valid?.window ?? ""))
      }
    } else if !pin.local,let report,report.pin == pin,report.current(at:now) {
      results = marks(report.quotas,window:window)
    }
    if prefs.bool(forKey:"menuCompact") {
      return results.filter { $0.left >= 0 }.min { $0.left < $1.left }.map { [$0] } ?? Array(results.prefix(1))
    }
    let n = prefs.integer(forKey:"ringCount")
    return Array(results.prefix((1...5).contains(n) ? n:5))
  }

  static func strip(_ items:[MenuQuota],style:Int,percent:Bool,rings:Bool) -> NSImage? {
    guard !items.isEmpty else { return nil }
    let step:CGFloat = (rings ? 40:24) + (percent ? 36:0)
    let image = NSImage(size:NSSize(width:step*CGFloat(items.count),height:20),flipped:false) { _ in
      let dark = NSAppearance.currentDrawing().bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
      for (index,item) in items.enumerated() {
        let x = CGFloat(index)*step
        if rings {
          let center = NSPoint(x:x+8,y:10)
          let track = NSBezierPath(ovalIn:NSRect(x:x+2,y:4,width:12,height:12))
          NSColor.labelColor.withAlphaComponent(0.24).setStroke()
          track.lineWidth = 2.5
          track.stroke()
          if item.left > 0 {
            let arc = NSBezierPath()
            arc.appendArc(withCenter:center,radius:6,startAngle:90,endAngle:90-CGFloat(item.left)*3.6,clockwise:true)
            NSColor(palette[item.kind]).setStroke()
            arc.lineWidth = 2.5
            arc.stroke()
          }
        }
        let size:CGFloat = rings ? 16:20
        if let logo = QuotaPaint.logo(kind:item.kind,left:rings && item.left >= 0 ? 100:item.left,
                                      size:Int(size),style:style,dark:dark) {
          logo.draw(in:NSRect(x:x + (rings ? 19:2),y:(20-size)/2,width:size,height:size))
        }
        if percent {
          let attrs:[NSAttributedString.Key:Any] = [.font:NSFont.monospacedDigitSystemFont(ofSize:11,weight:.semibold),
                                                    .foregroundColor:NSColor.labelColor]
          let text = item.caption as NSString
          let bounds = text.size(withAttributes:attrs)
          text.draw(at:NSPoint(x:x+step-37,y:floor((20-bounds.height)/2)),withAttributes:attrs)
        }
      }
      return true
    }
    image.cacheMode = .never
    image.accessibilityDescription = items.map(\.explanation).joined(separator:", ")
    return image
  }
}

enum MacGlanceAction { case dashboard,waiting,timers,limits,settings,panel }

/// One bounded serial read for all exterior surfaces. No inspector commands,
/// model requests, provider refreshes, setup or changes to Fleet permissions.
@MainActor final class MacGlanceFeed:ObservableObject {
  private static let worker = DispatchQueue(label:"AgentMeter.exterior",qos:.utility)
  @Published private(set) var pin:MacPin
  @Published private(set) var reading:MacGlance?
  @Published private(set) var choices:[DashboardMachine] = []
  @Published private(set) var busy = false
  private let prefs:UserDefaults
  private var timer:Timer?
  private var expiry:Task<Void,Never>?
  private var listBusy = false
  private var generation = 0
  private var lastRead = 0
  private var enabled = false
  private var presenting = false
  private var concealed = false
  private var sharing = false
  private var publishing = false
  private var notices = MacNoticeGate()
  var changed:() -> Void = {}

  init(_ prefs:UserDefaults) {
    self.prefs = prefs
    pin = MacPin(prefs)
  }
  func start() {
    guard !enabled else { return }
    AppleWidgetBridge.clear()
    enabled = true
    let timer = Timer(timeInterval:15,repeats:true) { [weak self] _ in
      Task { @MainActor in self?.refresh() }
    }
    timer.tolerance = 1
    RunLoop.main.add(timer,forMode:.common)
    self.timer = timer
    preferences()
    refresh(force:true)
  }
  func stop() {
    guard enabled else { return }
    enabled = false
    generation &+= 1
    timer?.invalidate()
    timer = nil
    expiry?.cancel()
    reading = nil
    NSApp.dockTile.badgeLabel = nil
    clearPublished()
  }
  func preferences() {
    guard enabled else { return }
    let next = MacPin(prefs)
    let hide = GlanceLayout.concealed(prefs)
    let visibilityChanged = hide != concealed
    let share = !hide && prefs.bool(forKey:"shareAppleWidgets") && AppleWidgetBridge.available
    let switched = next != pin
    let toggle = sharing != share
    if switched || toggle || visibilityChanged {
      generation &+= 1
      expiry?.cancel()
      concealed = hide
      if hide { choices = [] }
      pin = next
      reading = nil
      lastRead = 0
      if switched || visibilityChanged {
        if switched { notices = MacNoticeGate() } else { notices.pause() }
        WatchdogNotices.resetPin()
      }
      clearPublished()
      sharing = share
      changed()
    }
    if !prefs.bool(forKey:"notifyQuiet") { notices.resetActivity() }
    if !prefs.bool(forKey:"notifyWaiting") && !prefs.bool(forKey:"notifyPinnedTimers") && !prefs.bool(forKey:"notifyQuiet") {
      notices.pause()
    }
    badge()
    if !hide && (switched || toggle || visibilityChanged) { refresh(force:true) }
  }

  private func clearPublished() {
    if sharing || publishing { AppleWidgetBridge.clear() }
    publishing = false
  }
  private func badge() {
    let label = GlanceLayout.concealed(prefs) ? nil:reading?.dock(prefs.integer(forKey:"dockMetric"),now:epoch())
    if NSApp.dockTile.badgeLabel != label { NSApp.dockTile.badgeLabel = label }
  }
  func present() {
    presenting = true
    loadTargets()
    refresh(force:true)
  }
  func dismiss() { presenting = false }

  func refresh(force:Bool = false) {
    let now = epoch()
    let quiet = prefs.bool(forKey:ViewerAccessibility.quiet)
    let period = quiet && !presenting ? 30:15
    guard enabled,!busy,!concealed,!GlanceLayout.concealed(prefs),
          force || now < lastRead || now - lastRead >= period else { return }
    lastRead = now
    guard let args = pin.arguments else {
      reading = nil
      clearPublished()
      badge()
      changed()
      return
    }
    let ticket = generation, context = EngineContext.active
    busy = true
    Self.worker.async { [weak self] in
      let raw = try? EngineContext.$active.withValue(context ?? EngineContext.fixture()) {
        try GlanceCommand.query(args,now:epoch())
      }
      DispatchQueue.main.async {
        guard let self else { return }
        self.busy = false
        guard self.enabled else { return }
        guard self.generation == ticket else { self.refresh(force:true); return }
        self.accept(raw)
      }
    }
  }
  private func accept(_ raw:ObjectMap?) {
    guard !concealed,!GlanceLayout.concealed(prefs),MacPin(prefs) == pin else { preferences(); return }
    let now = epoch()
    expiry?.cancel()
    reading = raw.flatMap { MacGlance($0,pin:pin,now:now) }
    let valid = reading?.current(at:now) == true
    if valid,let limit = reading?.validUntil {
      let ticket = generation
      expiry = Task { [weak self] in
        do { try await Task.sleep(for:.seconds(max(1,limit-now))) } catch { return }
        guard let self,ticket == self.generation,!Task.isCancelled else { return }
        self.reading = nil
        self.badge()
        self.clearPublished()
        self.changed()
        self.refresh(force:epoch() - self.lastRead >= 5)
      }
    }
    if sharing,valid,let raw {
      AppleWidgetBridge.publish(raw,palette:QuotaPaint.style(prefs.integer(forKey:"quotaPalette")),
                                showPercent:prefs.bool(forKey:"menuPercent"))
      publishing = true
    } else if publishing { clearPublished() }
    let quiet = prefs.bool(forKey:"notifyQuiet")
    if prefs.bool(forKey:"notifyWaiting") || prefs.bool(forKey:"notifyPinnedTimers") || quiet {
      let routine = prefs.integer(forKey:"noticeResumeAt") <= now &&
        !(NSApp.isActive && prefs.bool(forKey:"noticeBackgroundOnly")) && !concealed
      let changes = notices.observe(valid ? reading:nil,now:now,notifyWaiting:prefs.bool(forKey:"notifyWaiting"),
        repeatWait:prefs.bool(forKey:"repeatWaiting"),allowRoutine:routine)
      if !quiet { notices.resetActivity() }
      if changes.waiting { WatchdogNotices.notifyPinned(waiting:true) }
      if quiet && notices.wentQuiet { WatchdogNotices.notifyQuiet() }
      if changes.expired && !pin.local { WatchdogNotices.notifyPinned(waiting:false) }
    }
    badge()
    changed()
  }

  func loadTargets() {
    guard enabled,!listBusy,!concealed,!GlanceLayout.concealed(prefs) else { return }
    listBusy = true
    let ticket = generation
    let context = EngineContext.active
    Self.worker.async { [weak self] in
      let raw = try? EngineContext.$active.withValue(context ?? EngineContext.fixture()) {
        try EngineRouter.query(["manage","list","--dashboard","--json"])
      }
      DispatchQueue.main.async {
        guard let self else { return }
        self.listBusy = false
        guard self.enabled,!self.concealed,!GlanceLayout.concealed(self.prefs) else { return }
        guard self.generation == ticket else { self.loadTargets(); return }
        var inventory = DashboardMachines()
        inventory.replace(raw,now:epoch())
        let grouped = Dictionary(grouping:inventory.rows,by:\.id.installation)
        self.choices = inventory.rows.filter {
          $0.id.installation != nil && grouped[$0.id.installation]?.count == 1
        }
        if self.pin.installation != nil && !self.choices.contains(where:self.pin.matches) {
          self.generation &+= 1
          self.reading = nil
          self.notices.pause()
          self.expiry?.cancel()
          self.clearPublished()
          self.badge()
          self.changed()
        }
      }
    }
  }
}

struct MacGlancePicker:View {
  @ObservedObject var feed:MacGlanceFeed
  @AppStorage("glanceTarget") private var target = "@local"
  @AppStorage("glancePreset") private var preset = "attention"
  var body:some View {
    HStack(spacing:8) {
      Picker("Pinned computer",selection:$target) {
        Text("This computer").tag("@local")
        Text("All computers").tag("@fleet")
        if target != "@local" && target != "@fleet" && !feed.choices.contains(where:feed.pin.matches) {
          Text("Pinned computer unavailable").tag(target)
        }
        ForEach(feed.choices) { host in
          if let identity = host.id.installation {
            Text(verbatim:host.host + (host.fresh(at:epoch()) ? "":" · Offline")).tag("id:" + identity)
          }
        }
      }.frame(maxWidth:.infinity).accessibilityIdentifier("glance.target")
      Picker("Preset",selection:$preset) {
        ForEach(MacPin.presets,id:\.0) { key,title in Text(verbatim:title).tag(key) }
      }.frame(maxWidth:.infinity).accessibilityIdentifier("glance.preset")
    }.labelsHidden().onAppear { feed.loadTargets() }
      .onChange(of:target) { _,_ in feed.preferences() }
      .onChange(of:preset) { _,_ in feed.preferences() }
  }
}

/// No collector or private state lives in this view. The desktop panel and
/// menu flyout render the same cache, including a stable unavailable state.
struct MacGlanceReadout:View {
  @AppStorage("hidePanelQuotaValues") private var hideBalances = false
  @AppStorage("hidePanelForecast") private var hideForecast = false
  let report:MacGlance?
  let pin:MacPin
  let now:Int
  var compact = false
  var busy = false

  private var reportForPin:MacGlance? { report?.pin == pin ? report:nil }
  private var fresh:Bool { reportForPin?.current(at:now) == true }

  private func metric(_ row:MacGlance.Metric) -> some View {
    VStack(alignment:.leading,spacing:3) {
      Text(verbatim:row.label).font(.caption).foregroundStyle(.secondary)
      Text(verbatim:row.display(at:now)).font(.system(size:compact ? 13:16,weight:.semibold,design:.rounded))
        .monospacedDigit().lineLimit(2).minimumScaleFactor(0.8)
    }.frame(maxWidth:.infinity,alignment:.leading)
      .padding(.horizontal,10).padding(.vertical,8)
      .background(Color.primary.opacity(0.055),in:RoundedRectangle(cornerRadius:9))
      .accessibilityElement(children:.combine)
  }
  private func quota(_ row:MacGlance.Window) -> some View {
    let left = row.left
    let low = left.map { $0 <= 15 } ?? false
    return HStack(spacing:10) {
      if let kind = row.kind {
        QuotaLogo(kind:kind,left:left ?? -1,size:compact ? 21:25)
      } else {
        Image(systemName:"gauge.with.dots.needle.33percent").frame(width:24).accessibilityHidden(true)
      }
      VStack(alignment:.leading,spacing:5) {
        HStack(spacing:5) {
          Text(verbatim:row.label).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
          Text(verbatim:row.period).foregroundStyle(.secondary)
          Spacer(minLength:2)
          if let reset = row.reset,reset > now {
            Text("↻ " + duration(reset-now)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
              .accessibilityLabel("Resets in " + duration(reset-now))
          }
          if low { Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("Low balance") }
          if !hideBalances || left == nil {
            Text(ChartGeometry.allowanceLabel(left)).monospacedDigit().fontWeight(.semibold).fixedSize()
              .accessibilityLabel(QuotaPaint.precise(left ?? -1))
          }
        }
        if let left { QuotaBar(kind:row.kind ?? -1,left:left) }
        if let forecast = row.forecast,!hideForecast {
          Text(verbatim:forecast).font(.caption.weight(.medium)).foregroundStyle(.secondary)
        }
      }
    }.accessibilityElement(children:.combine)
      .accessibilityValue(hideBalances ? QuotaPaint.precise(left ?? -1) : "")
      .padding(.vertical,2)
  }
  private var missing:String {
    if busy && reportForPin == nil { return "Reading saved data…" }
    switch reportForPin?.state {
    case "denied": return "Review Fleet access on the selected computer."
    case "stale","fresh","partial": return "The saved report has expired. Check the collector on the selected computer."
    default: return "No current report. Open AgentMeter to check collection and access."
    }
  }

  var body:some View {
    VStack(alignment:.leading,spacing:compact ? 8:12) {
      HStack(spacing:6) {
        Image(systemName:pin.fleet ? "network":"desktopcomputer").foregroundStyle(.secondary)
        Text(verbatim:reportForPin?.host ?? pin.label).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
        Spacer(minLength:4)
        Circle().fill(fresh ? Color.mint:Color.secondary).frame(width:7,height:7).accessibilityHidden(true)
        Text(verbatim:reportForPin?.status(at:now) ?? "Unavailable").font(.caption).foregroundStyle(.secondary)
      }
      if let report = reportForPin,fresh {
        VStack(alignment:.leading,spacing:3) {
          Text(verbatim:report.title).font(.system(size:compact ? 16:21,weight:.semibold,design:.rounded))
            .fixedSize(horizontal:false,vertical:true)
          if !report.detail.isEmpty {
            Text(verbatim:report.detail).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
          }
        }
        if !report.metrics.isEmpty {
          LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:7) {
            ForEach(Array(report.metrics.prefix(compact ? 4:8))) { metric($0) }
          }
        }
        if !report.quotas.isEmpty {
          Divider()
          Text("Plan allowance left").font(.callout.weight(.semibold))
          ForEach(Array(report.quotas.prefix(compact ? 5:16).enumerated()),id:\.offset) { _,window in
            quota(window)
          }
          if report.quotas.count > (compact ? 5:16) {
            Text("More windows in Usage").font(.caption).foregroundStyle(.secondary)
          }
        }
      } else {
        Text(verbatim:missing).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
      }
      if let report = reportForPin {
        Text(verbatim:report.age(at:now)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
      }
    }.font(.system(size:compact ? 11:13)).frame(maxWidth:.infinity,alignment:.leading)
  }
}

struct MacGlancePopover:View {
  @ObservedObject var feed:MacGlanceFeed
  @AppStorage("desktopPanel") private var shown = false
  @AppStorage(GlanceLayout.presentationKey) private var concealed = false
  let action:(MacGlanceAction) -> Void

  var body:some View {
    Group {
      if concealed {
        VStack(spacing:12) {
          Label("Presentation mode",systemImage:"eye.slash").font(.headline)
          Text("Readings are hidden. Your dashboard and security alerts are unchanged.")
            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            .fixedSize(horizontal:false,vertical:true)
          Button("Show readings") { concealed = false }
            .buttonStyle(.borderedProminent).accessibilityIdentifier("glance.presentation.stop")
        }.padding(20)
      } else { visible }
    }.frame(width:360)
      .onChange(of:concealed) { _,_ in feed.preferences() }
      .transaction { $0.disablesAnimations = true }
  }

  private var visible:some View {
    VStack(alignment:.leading,spacing:12) {
      HStack {
        Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:24,height:24).accessibilityHidden(true)
        Text("AgentMeter").font(.headline)
        Spacer()
        GlanceLayoutMenu(feed:feed)
        Button { concealed = true } label: {
          Label("Presentation mode",systemImage:"eye.slash")
        }.help("Hide readings for a presentation").accessibilityIdentifier("glance.presentation.start")
        Button { feed.refresh(force:true); feed.loadTargets() } label: {
          Label("Refresh saved readings",systemImage:"arrow.clockwise")
        }.disabled(feed.busy).keyboardShortcut("r",modifiers:.command)
        Button { action(.panel) } label: {
          Label(shown ? "Hide desktop panel":"Show desktop panel",systemImage:shown ? "pin.fill":"pin")
        }
        Button { action(.settings) } label: {
          Label("Customize",systemImage:"slider.horizontal.3")
        }
      }.labelStyle(.iconOnly).controlSize(.large).buttonStyle(.borderless)
      MacGlancePicker(feed:feed)
      TimelineView(.periodic(from:.now,by:5)) { clock in
        let now = stamp(clock.date)
        let report = feed.reading
        VStack(alignment:.leading,spacing:10) {
          ScrollView {
            MacGlanceReadout(report:report,pin:feed.pin,now:now,busy:feed.busy)
              .padding(.trailing,4)
          }.frame(minHeight:130,maxHeight:390)
          Divider()
          HStack(spacing:10) {
            if let report,report.pin == feed.pin,report.current(at:now),report.waitingComplete,
               let count = report.waiting,count > 0 {
              Button("\(count) waiting") { action(.waiting) }
            }
            Button("Timers") { action(.timers) }
            if !feed.pin.fleet { Button("Quotas") { action(.limits) } }
            Spacer(minLength:2)
            Button("Open") { action(.dashboard) }.buttonStyle(.borderedProminent)
          }
        }
      }
    }.padding(16).frame(width:360)
  }
}

struct QuotaPalettePreview:View {
  @State private var left = 62.0
  @AppStorage("menuPercent") private var percent = false
  private let labels = ["Codex","Claude","Antigravity","AG + Claude","Grok"]
  var body:some View {
    VStack(alignment:.leading,spacing:9) {
      HStack(spacing:20) {
        ForEach(labels.indices,id:\.self) { kind in
          VStack(spacing:6) {
            HStack(spacing:4) {
              QuotaLogo(kind:kind,left:left,size:26)
              if percent { Text(ChartGeometry.allowanceLabel(left)).font(.callout.monospacedDigit()) }
            }
            QuotaBar(kind:kind,left:left)
            Text(verbatim:labels[kind]).font(.caption).foregroundStyle(soft)
          }.accessibilityElement(children:.ignore)
            .accessibilityLabel(Text(verbatim:labels[kind])).accessibilityValue(QuotaPaint.precise(left))
        }
      }
      HStack {
        Text("Preview balance").font(.callout)
        Slider(value:$left,in:0...100,step:1).accessibilityLabel("Example percentage remaining")
        Text(ChartGeometry.allowanceLabel(left)).frame(width:46,alignment:.trailing).monospacedDigit()
      }
      Text("Color shows the remaining allowance. The depleted sector grows clockwise from the top. A question mark means unknown and a slash means stale.")
        .font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
    }.padding(12).background(Color.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:10))
  }
}

@MainActor struct MacGlanceSettings:View {
  @ObservedObject var feed:MacGlanceFeed
  @AppStorage(GlanceLayout.presentationKey) private var concealed = false
  @AppStorage("shareAppleWidgets") private var share = false
  @State private var working = false
  @State private var message = ""
  @State private var running = false

  private func toggleActivity() {
    guard !working else { return }
    working = true
    message = ""
    Task {
      defer { working = false; running = AppleWidgetBridge.activityRunning }
      do {
        if AppleWidgetBridge.activityRunning { await AppleWidgetBridge.endActivity() }
        else { try await AppleWidgetBridge.startActivity(minutes:15) }
      } catch {
        message = "Check widget access and refresh the current pinned reading before starting."
      }
    }
  }
  var body:some View {
    if concealed {
      Label("Pinned readings hidden in presentation mode",systemImage:"eye.slash").foregroundStyle(soft)
    } else { controls }
  }
  private var controls:some View {
    VStack(alignment:.leading,spacing:9) {
      Label("Pinned view",systemImage:"pin").font(.headline)
      MacGlancePicker(feed:feed)
      Text("One saved report supplies the menu, floating panel and Dock. Choose View → Pin to follow a computer without changing the dashboard. Reading a pin does not contact that computer.")
        .font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
      if AppleWidgetBridge.available {
        Toggle("Share pinned readings with Apple widgets",isOn:$share)
          .onChange(of:share) { _,_ in feed.preferences() }
        Text("Shares the selected computer name and current summary with Apple widgets. Agent titles, prompts and private alerts stay out.")
          .font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
        if share && AppleWidgetBridge.activitySupported {
          Button(running ? "Stop Live Activity":"Start 15-minute Live Activity") { toggleActivity() }
            .disabled(working)
            .onAppear { running = AppleWidgetBridge.activityRunning }
            .onReceive(Timer.publish(every:5,on:.main,in:.common).autoconnect()) { _ in
              running = AppleWidgetBridge.activityRunning
            }
          if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.orange) }
        }
      } else {
        Text("Apple widgets need a widget-enabled build. The menu and desktop panel work independently.")
          .font(.caption).foregroundStyle(soft)
      }
      Link("Apple widget setup",destination:URL(string:"https://github.com/Kit3713/AgentMeter/blob/main/docs/apple-widgets.md")!)
      Divider()
    }
  }
}
#endif
