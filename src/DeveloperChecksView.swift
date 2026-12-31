#if os(macOS) && !SWIFT_PACKAGE
import SwiftUI

/// An unavailable installation can never fall back to this computer.
struct DeveloperCheckTarget:Hashable {
  let machine:DashboardMachine.ID?
  var label:String { machine?.host ?? "This computer" }
  private var scope:[String] { machine.map { ["--machine",$0.installation ?? $0.host] } ?? [] }

  init?(_ store:Store) {
    guard store.page == .diagnostics,store.machines.local || store.machines.active != nil else { return nil }
    machine = store.machines.active?.id
  }
  func arguments(refresh:Bool,tool:String? = nil) -> [String] {
    var args = ["doctor","--json"]
    if refresh {
      args.append("--refresh")
      if let tool { args += ["--tool",tool] }
    }
    return args + scope
  }
  var inspect:[String] { ["doctor","--inspect","--json"] + scope }
  func privacy(inspect:Bool) -> [String] {
    ["doctor","--privacy"] + (inspect ? ["--inspect"]:[]) + ["--json"] + scope
  }
  func updateTool(_ item:UpdateSource) -> [String]? {
    guard item.canStart,!item.app,item.detected,item.state != "historical",
          let installed = item.installed,DeveloperDiagnostics.validInstallation(item.id,installed),
          machine == nil || machine?.installation.map(FleetID.valid) == true else { return nil }
    return ["update","--start",item.id,"--json"] + scope
  }
  func preference(_ item:UpdateSource) -> [String]? {
    guard let version = item.latest,item.canDefer || item.deferredUntil != nil else { return nil }
    let flag = item.deferredUntil == nil ? "--defer":"--restore"
    return ["doctor"] + scope + [flag,item.id,"--version",version,"--apply","--json"]
  }
  func authorized(_ catalog:ObjectMap,through expiry:Int) -> Bool {
    guard let machine,let installation = machine.installation,
          catalog["host"] as? String == machine.host,catalog["machineID"] as? String == installation,
          catalog["enrolled"] as? Bool == true,let tools = catalog["tools"] as? [ObjectMap] else { return false }
    return tools.contains { $0["permission"] as? String == "insights" && $0["access"] as? String == "authorized" &&
      ($0["expiresAt"] as? Int ?? 0) >= expiry }
  }
}

struct UpdateSource:Identifiable,Equatable {
  let id:String,name:String,state:String,status:String,detail:String,guidance:String
  let installed:String?,latest:String?,checkedAt:Int?,failedAt:Int?,deferredUntil:Int?
  let canCheck:Bool,canDefer:Bool,canStart:Bool,detected:Bool
  let startLabel:String,startHint:String
  let guideURL:URL?,guideLabel:String
  var app:Bool { id == "agentmeter" }
  var guideOnRow:Bool {
    !app && detected && !canStart && guideURL != nil && !["ahead","current","historical"].contains(state) &&
      (!canCheck || state == "available" || guideLabel == "Get installer…")
  }

  init?(_ item:ObjectMap) {
    guard let id = item["id"] as? String,id == "agentmeter" || DeveloperDiagnostics.tools.contains(id),
          let name = item["name"] as? String,let state = item["state"] as? String,
          let status = item["status"] as? String else { return nil }
    self.id = id
    self.name = name
    self.state = state
    self.status = status
    detail = item["detail"] as? String ?? ""
    guidance = item["guidance"] as? String ?? ""
    installed = item["installed"] as? String
    latest = item["latest"] as? String
    checkedAt = item["checkedAt"] as? Int
    failedAt = item["failedAt"] as? Int
    deferredUntil = item["deferredUntil"] as? Int
    canCheck = item["canCheck"] as? Bool == true
    canDefer = item["canDefer"] as? Bool == true
    detected = item["detected"] as? Bool == true
    startLabel = item["startLabel"] as? String ?? ""
    startHint = item["startHint"] as? String ?? ""
    canStart = item["canStart"] as? Bool == true && !startLabel.isEmpty
    guideLabel = item["guideLabel"] as? String ?? "Official guide"
    if let value = item["guideURL"] as? String, value == UpdateCenter.guideURL(id),
       let address = URL(string:value),address.scheme == "https",address.host != nil,
       address.user == nil,address.password == nil { guideURL = address }
    else { guideURL = nil }
  }
}

/// A one-use review prepared by the shared engine. Only the selected tool
/// key and review ID return to it. No installer command, path or URL does.
struct ToolUpdateReview {
  let target:DeveloperCheckTarget
  let item:UpdateSource
  let id:String,host:String,installed:String,method:String,title:String,detail:String,confirm:String
  let expiresAt:Int

  init?(_ raw:ObjectMap,target:DeveloperCheckTarget,report:DeveloperCheckReport,item:UpdateSource,at now:Int) {
    guard target.updateTool(item) != nil,!report.shared,!report.historical(at:now),
          report.center?.items.contains(item) == true,
          QuotaPolicy.number(raw["schema"]) as? Int == 1,raw["state"] as? String == "preview",
          let id = raw["id"] as? String,FleetID.valid(id),raw["tool"] as? String == item.id,
          let host = raw["host"] as? String,host == report.host,
          raw["machineID"] as? String == target.machine?.installation,
          target.machine != nil || raw["machineID"] == nil,
          let installed = raw["installed"] as? String,installed == item.installed,
          let method = raw["method"] as? String,
          target.machine == nil ? ToolUpdate.validMethod(method,tool:item.id) : ToolUpdate.canPush(method,tool:item.id),
          let title = raw["title"] as? String,!title.isEmpty,
          let detail = raw["detail"] as? String,!detail.isEmpty,
          let confirm = raw["confirm"] as? String,!confirm.isEmpty,
          let expires = QuotaPolicy.number(raw["expiresAt"]) as? Int,expires > now else { return nil }
    self.target = target
    self.item = item
    self.id = id
    self.host = host
    self.installed = installed
    self.method = method
    self.title = title
    self.detail = detail
    self.confirm = confirm
    expiresAt = expires
  }

  func arguments(on target:DeveloperCheckTarget,report:DeveloperCheckReport,at now:Int) -> [String]? {
    guard target == self.target,now < expiresAt,!report.shared,!report.historical(at:now),
          host == report.host,report.center?.items.contains(item) == true,
          let preview = target.updateTool(item) else { return nil }
    return preview + ["--review",id,"--apply"]
  }

  func matches(_ response:ObjectMap) -> Bool {
    guard QuotaPolicy.number(response["schema"]) as? Int == 1,
          ["started","uncertain"].contains(response["state"] as? String ?? ""),
          response["id"] as? String == id,response["method"] as? String == method,
          response["host"] as? String == host,response["machineID"] as? String == target.machine?.installation,
          target.machine != nil || response["machineID"] == nil,
          response["tool"] as? String == item.id,response["installed"] as? String == installed,
          response["confirm"] as? String == confirm,QuotaPolicy.number(response["expiresAt"]) as? Int == expiresAt
      else { return false }
    return true
  }
}

/// Completed requests are evidence only. There is no second launch path
/// or actionable review token in a history row.
struct ToolUpdateHistoryEntry:Identifiable {
  let id:String,title:String,detail:String,version:String
  let at:Int
  let state:ToolUpdateCommand.Receipt.State
  init?(_ row:ObjectMap) {
    guard row["host"] as? String == "This computer",row["machineID"] == nil,
          let id = row["id"] as? String,let tool = row["tool"] as? String,
          let version = row["installed"] as? String,let method = row["method"] as? String,
          let at = QuotaPolicy.number(row["at"]) as? Int,let code = row["state"] as? String,
          let state = ToolUpdateCommand.Receipt.State(rawValue:code),state != .preview else { return nil }
    let record = ToolUpdateCommand.Receipt(id:id,tool:tool,installed:version,method:method,
                                           revision:"",issued:at,state:state)
    guard record.valid else { return nil }
    let display = ToolUpdateCommand.render(record)
    guard let title = display["title"] as? String,let detail = display["detail"] as? String else { return nil }
    self.id = id
    self.title = title
    self.detail = detail
    self.version = version
    self.at = at
    self.state = state
  }
}

struct UpdateRecord:Identifiable,Equatable {
  enum Operation:String { case resume,discard }
  let id:String,title:String,detail:String,version:String,asset:String,at:Int
  let digest:String?
  let canResume:Bool,canDiscard:Bool

  init?(_ row:ObjectMap) {
    guard let id = row["id"] as? String, UUID(uuidString:id) != nil,
          let title = row["title"] as? String,let version = row["version"] as? String,
          let asset = row["asset"] as? String,ReleaseHTTP.allowed(version:version,asset:asset),
          let at = row["at"] as? Int,at > 0 else { return nil }
    self.id = id
    self.title = title
    detail = row["detail"] as? String ?? ""
    self.version = version
    self.asset = asset
    self.at = at
    digest = row["sha256"] as? String
    let verified = digest.map(ReleaseCatalog.digest) == true
    canResume = verified && row["canResume"] as? Bool == true
    canDiscard = verified && row["canDiscard"] as? Bool == true
  }
  func preview(_ operation:Operation,on target:DeveloperCheckTarget) -> [String]? {
    guard target.machine == nil,let digest,ReleaseCatalog.digest(digest),
          operation == .resume ? canResume:canDiscard else { return nil }
    return ["update","--" + operation.rawValue,id,"--json"]
  }
}

struct DeveloperUpdate:Equatable {
  let title:String,detail:String,version:String,asset:String,digest:String,action:String
  let record:UpdateRecord?
  let operation:UpdateRecord.Operation?
  let resumeID:String?
  init?(_ raw:ObjectMap,target:DeveloperCheckTarget,record:UpdateRecord? = nil,
        operation:UpdateRecord.Operation? = nil) {
    guard target.machine == nil,let version = raw["version"] as? String,FleetID.validVersion(version),
          let asset = raw["asset"] as? String,let digest = raw["sha256"] as? String,ReleaseCatalog.digest(digest),
          let title = raw["title"] as? String,let detail = raw["detail"] as? String,
          let action = raw["action"] as? String,!action.isEmpty else { return nil }
    if let record,let operation {
      guard record.preview(operation,on:target) != nil,raw["state"] as? String == "preview",
            raw["operation"] as? String == operation.rawValue,raw["id"] as? String == record.id,
            record.version == version,record.asset == asset,record.digest == digest else { return nil }
    } else {
      guard record == nil,operation == nil,asset == AppUpdate.asset(version:version,cli:false) else { return nil }
    }
    self.record = record
    self.operation = operation
    resumeID = raw["resumeID"] as? String
    self.title = title
    self.detail = detail
    self.version = version
    self.asset = asset
    self.digest = digest
    self.action = action
  }
  func arguments(on target:DeveloperCheckTarget) -> [String]? {
    guard target.machine == nil else { return nil }
    if let record,let operation {
      return record.preview(operation,on:target).map { $0 + ["--apply"] }
    }
    return ["update","--version",version,"--sha256",digest,"--apply","--json"]
  }
  func matches(_ result:ObjectMap) -> Bool {
    guard result["state"] as? String == (operation == .discard ? "discarded":"verified"),
          result["version"] as? String == version,result["asset"] as? String == asset,
          result["sha256"] as? String == digest else { return false }
    return record == nil || result["id"] as? String == record?.id
  }
}

struct UpdateCenterReport {
  let summary:String,note:String,support:String
  let checkedAt:Int?,available:Int
  let historical:Bool,canCheck:Bool,canInspect:Bool
  let items:[UpdateSource],history:[UpdateRecord]
  let toolHistory:[ToolUpdateHistoryEntry]
  var app:UpdateSource? { items.first { $0.app } }
  var tools:[UpdateSource] { items.filter { !$0.app && $0.detected && $0.deferredUntil == nil } }
  var other:[UpdateSource] { items.filter { !$0.app && !$0.detected && $0.deferredUntil == nil } }
  var deferred:[UpdateSource] { items.filter { $0.deferredUntil != nil } }

  init?(_ raw:Any?,target:DeveloperCheckTarget,shared:Bool) {
    guard let map = raw as? ObjectMap,let rows = map["items"] as? [ObjectMap],
          let summary = map["summary"] as? String else { return nil }
    self.summary = summary
    note = map["note"] as? String ?? ""
    support = map["support"] as? String ?? ""
    checkedAt = map["checkedAt"] as? Int
    available = map["available"] as? Int ?? 0
    historical = map["historical"] as? Bool == true
    canCheck = map["canCheck"] as? Bool == true
    canInspect = map["canInspect"] as? Bool == true
    var seen = Set<String>()
    items = rows.compactMap(UpdateSource.init).filter { (!shared || $0.app) && seen.insert($0.id).inserted }
    let entries = map["history"] as? [ObjectMap] ?? []
    history = target.machine == nil ? entries.prefix(10).compactMap(UpdateRecord.init):[]
    let recent = map["toolHistory"] as? [ObjectMap] ?? []
    toolHistory = target.machine == nil ? recent.prefix(12).compactMap(ToolUpdateHistoryEntry.init):[]
  }
}

struct DeveloperCheckReport {
  struct Health {
    let title:String,state:String,detail:String
    init?(_ raw:Any?) {
      guard let row = raw as? ObjectMap,let title = row["title"] as? String,
            let state = row["state"] as? String else { return nil }
      self.title = title
      self.state = state
      detail = row["detail"] as? String ?? ""
    }
  }
  struct Row:Identifiable {
    let id:String,section:String,title:String,value:String,note:String,state:String
    let next:String?,target:String?
    init?(_ item:ObjectMap,index:Int) {
      guard let title = item["title"] as? String,let value = item["value"] as? String,
            let section = item["section"] as? String else { return nil }
      self.section = section
      self.title = title
      self.value = value
      id = item["id"] as? String ?? section + "-" + String(index)
      state = item["state"] as? String ?? "unknown"
      note = item["note"] as? String ?? ""
      next = item["next"] as? String
      target = item["target"] as? String
    }
  }
  let title:String,summary:String,source:String,host:String
  let rows:[Row],sections:[String],notes:[String]
  let expiresAt:Int?,freshUntil:Int?
  let requirement:String?
  let update:DeveloperUpdate?
  let health:Health?
  let center:UpdateCenterReport?
  let privacy:ObjectMap?
  let requiresPrivacy:Bool
  let captured:Int
  let shared:Bool
  var systemRows:[Row] { rows.filter { ["System","Drivers","Collector"].contains($0.section) } }

  init?(_ raw:ObjectMap,target:DeveloperCheckTarget,at now:Int) {
    if let machine = target.machine {
      guard let host = raw["host"] as? String,MachineReport.validName(host),
            raw["machineID"] as? String == machine.installation,
            machine.installation != nil || host.lowercased() == machine.host.lowercased(),
            let origin = raw["source"] as? String,["live","cached","shared"].contains(origin),
            (origin == "shared") == (raw["expiresAt"] == nil) else { return nil }
    } else {
      guard raw["source"] as? String == "local",raw["machineID"] == nil else { return nil }
    }
    host = target.machine == nil ? target.label : raw["host"] as? String ?? target.label
    let expiry = raw["expiresAt"] as? Int
    guard raw["expiresAt"] == nil || (expiry ?? 0) > now,
          expiry == nil || target.machine?.installation != nil,
          let display = raw["display"] as? ObjectMap,let entries = display["rows"] as? [ObjectMap] else { return nil }
    expiresAt = expiry
    let observed = raw["asOf"] as? Int ?? now
    guard (1...4_102_444_800).contains(observed) else { return nil }
    captured = observed
    let fallback = target.machine == nil ? nil:FleetObservationAge(["sampledAt":observed]).freshUntil
    freshUntil = raw["freshUntil"] as? Int ?? fallback
    shared = raw["source"] as? String == "shared"
    requirement = raw["requirement"] as? String
    title = display["title"] as? String ?? "Diagnostics"
    summary = display["summary"] as? String ?? ""
    let origin = ["cached":"Cached Insights report","live":"Insights inspection","shared":"Shared report"]
    source = [origin[raw["source"] as? String ?? ""],display["source"] as? String].compactMap { $0 }.joined(separator:" · ")
    notes = (display["notes"] as? [String] ?? []).filter { $0 != raw["requirement"] as? String }
    rows = entries.enumerated().compactMap { Row($0.element,index:$0.offset) }
    var seen = Set<String>()
    sections = rows.compactMap { seen.insert($0.section).inserted ? $0.section:nil }
    update = (raw["update"] as? ObjectMap).flatMap { DeveloperUpdate($0,target:target) }
    health = Health(display["health"])
    center = UpdateCenterReport(raw["updateCenter"],target:target,shared:shared)
    privacy = raw["privacy"] as? ObjectMap
    requiresPrivacy = raw["privacyPermissions"] as? [String] == FleetInspection.privacyScopes
  }
  func valid(at now:Int) -> Bool {
    captured <= now+10 && (expiresAt ?? Int.max) > now
  }
  func historical(at now:Int) -> Bool {
    !valid(at:now) || center?.historical == true || health?.state == "historical" || (freshUntil ?? Int.max) <= now
  }
}

struct DiagnosticApproval:Identifiable {
  enum Action {
    case inspect, check(UpdateSource?), package(DeveloperUpdate), start(ToolUpdateReview)
  }
  let id = UUID()
  let action:Action
  let target:DeveloperCheckTarget
  let expires:Int
  init(_ action:Action,target:DeveloperCheckTarget,at now:Int,expiry:Int?) {
    self.action = action
    self.target = target
    expires = min(now+120,expiry ?? Int.max)
  }
}

@MainActor final class DiagnosticsModel:ObservableObject {
  let target:DeveloperCheckTarget
  private weak var store:Store?
  @Published private(set) var report:DeveloperCheckReport?
  @Published private(set) var progress = ""
  @Published private(set) var error = ""
  @Published private(set) var outcome = ""
  @Published private(set) var toolResult:(title:String,detail:String,uncertain:Bool)?
  private var pendingTools = Set<String>()
  @Published private(set) var historical = false
  @Published private(set) var copied = false
  @Published private(set) var privacyVisible = false
  @Published var review:DiagnosticApproval?
  private var operation:Task<Void,Never>?
  private var access:Task<Void,Never>?
  private var nextValidation = 0
  private var nextProjection:Int?
  private var generation = 0
  private var copiedAt = 0
  var busy:Bool { !progress.isEmpty }
  var current:Bool {
    guard let store else { return false }
    return store.dashboardVisible && target == DeveloperCheckTarget(store) && store.fleetTools == nil
  }
  private var changed:EngineFailure { EngineFailure("The report changed. Read it again and review the current selection.") }

  init(store:Store,target:DeveloperCheckTarget) {
    self.store = store
    self.target = target
  }
  func start() {
    guard current else { return }
    store?.diagnosticsController = self
    if report == nil { read() }
  }
  func stop() {
    if store?.diagnosticsController === self { store?.diagnosticsController = nil }
    generation += 1
    operation?.cancel()
    access?.cancel()
    operation = nil
    access = nil
    nextProjection = nil
    report = nil
    review = nil
    progress = ""
    copied = false
    privacyVisible = false
    outcome = ""
    toolResult = nil
    pendingTools.removeAll()
    error = ""
  }

  private func query(_ args:[String]) async throws -> ObjectMap {
    guard current,!Task.isCancelled else { throw CancellationError() }
    let context = EngineContext.active
    let run = store?.machineQuery
    let raw = try await Task.detached(priority:.userInitiated) {
      try EngineContext.$active.withValue(context ?? EngineContext.fixture()) {
        if let run { return try run(args) }
        return try EngineRouter.query(args)
      }
    }.value
    guard current,!Task.isCancelled else { throw CancellationError() }
    return raw
  }
  private func launch(_ message:String,_ body:@escaping @MainActor () async throws -> Void) {
    guard !busy,current else { return }
    generation += 1
    let ticket = generation
    progress = message
    error = ""
    copied = false
    review = nil
    operation = Task { [weak self] in
      guard let self else { return }
      defer {
        if self.generation == ticket {
          self.progress = ""
          self.operation = nil
        }
      }
      do { try await body() }
      catch is CancellationError { return }
      catch {
        guard ticket == self.generation,self.current else { return }
        self.error = (error as? EngineFailure)?.message ?? "The request could not be completed."
      }
    }
  }

  private func load(_ args:[String]) async throws {
    let raw = try await query(args)
    let now = epoch()
    guard let next = DeveloperCheckReport(raw,target:target,at:now),next.valid(at:now) else {
      report = nil
      throw changed
    }
    report = next
    historical = next.historical(at:now)
    if !historical,!next.shared,args.contains("--inspect"),!privacyVisible {
      toolResult = nil
      pendingTools.removeAll()
    }
    // Once a deferral or a publisher receipt ages out, ask the same
    // offline renderer to reconsider it. Never replay a detailed app read.
    var deadlines = [Int]()
    for item in next.center?.items ?? [] {
      if let until = item.deferredUntil { deadlines.append(until) }
      for stamp in [item.checkedAt,item.failedAt].compactMap({ $0 }) where stamp <= now+5 {
        deadlines.append(stamp + ReleaseCatalog.lifetime)
      }
    }
    nextProjection = deadlines.filter { $0 > now }.min()
    nextValidation = now+15
  }
  func read() {
    if current { store?.diagnosticsController = self }
    let args = privacyVisible ? target.privacy(inspect:false):target.arguments(refresh:false)
    launch(target.machine == nil ? "Reading local checks…":"Reading saved checks…") { try await self.load(args) }
  }
  func showPrivacy() {
    guard current,!busy,!privacyVisible else { return }
    privacyVisible = true
    report = nil
    read()
  }
  func closePrivacy() {
    guard privacyVisible else { return }
    stop()
    start()
  }
  var canInspect:Bool {
    if privacyVisible { return report?.privacy?["canInspect"] as? Bool == true }
    return report?.center?.canInspect == true
  }
  var summary:String {
    if privacyVisible { return report?.privacy?["support"] as? String ?? "" }
    return report?.center?.support ?? ""
  }

  func tick(at now:Int) {
    if copied && now-copiedAt >= 5 { copied = false }
    if let review,review.expires <= now { self.review = nil }
    guard let report else { return }
    guard current,report.valid(at:now) else {
      stop()
      error = "Access expired. Check the selected machine and read the report again."
      return
    }
    let stale = report.historical(at:now)
    if stale != historical { historical = stale }
    if !privacyVisible,!busy,review == nil,let nextProjection,nextProjection <= now {
      self.nextProjection = nil
      read()
      return
    }
    guard let machine = target.machine,let expiry = report.expiresAt,now >= nextValidation,access == nil else { return }
    nextValidation = now+15
    access = Task { [weak self] in
      guard let self else { return }
      defer { self.access = nil }
      if report.requiresPrivacy,let identity = machine.installation {
        let cached = try? await self.query(["manage","inspect",machine.host,"doctor","--expected-id",identity,"--source","cached","--json"])
        guard !Task.isCancelled,self.current,self.report?.expiresAt == expiry,self.report?.requiresPrivacy == true,
              self.report?.captured == report.captured else { return }
        guard let meta = cached?["fleet"] as? ObjectMap,meta["machineID"] as? String == identity,
              meta["permissions"] as? [String] == FleetInspection.privacyScopes,
              meta["expiresAt"] as? Int == expiry,meta["observedAt"] as? Int == report.captured else {
          self.stop()
          self.error = "AI privacy access changed. Recheck the selected computer."
          return
        }
        if meta["stale"] as? Bool == true { self.historical = true }
        return
      }
      let catalog = try? await self.query(["manage","tools",machine.host,"--json"])
      guard !Task.isCancelled,self.current,self.report?.expiresAt == expiry else { return }
      guard let catalog,self.target.authorized(catalog,through:expiry) else {
        self.stop()
        self.error = "Insights access changed. Review permissions before reading this report again."
        return
      }
    }
  }
  private func active(at now:Int) -> DeveloperCheckReport? {
    guard current,let report,report.valid(at:now) else { return nil }
    return report
  }
  func canStart(_ item:UpdateSource,at now:Int = epoch()) -> Bool {
    guard let report = active(at:now),!privacyVisible,store?.diagnosticsSection == .updates,
          !historical,!report.shared,!report.historical(at:now),!pendingTools.contains(item.id),
          report.center?.items.contains(item) == true else { return false }
    return target.updateTool(item) != nil
  }
  private func allowed(_ action:DiagnosticApproval.Action,at now:Int) -> Bool {
    guard let report = active(at:now) else { return false }
    switch action {
    case .inspect: return canInspect
    case .check(let item):
      guard !report.historical(at:now) else { return false }
      if let item { return item.canCheck && report.center?.items.contains(item) == true }
      return report.center?.canCheck == true
    case .start(let start):
      return canStart(start.item,at:now) && start.arguments(on:target,report:report,at:now) != nil
    case .package(let update):
      guard target.machine == nil,!report.historical(at:now) else { return false }
      if let record = update.record { return report.center?.history.contains(record) == true }
      guard let app = report.center?.app,app.state == "available",app.latest == update.version,
            app.deferredUntil == nil else { return false }
      return report.update == update
    }
  }
  private func showReview(_ action:DiagnosticApproval.Action,at now:Int) {
    var expiry = report?.expiresAt
    if case .start(let start) = action {
      expiry = min(start.expiresAt,report?.freshUntil ?? Int.max,expiry ?? Int.max)
    }
    review = DiagnosticApproval(action,target:target,at:now,expiry:expiry)
  }
  func request(_ action:DiagnosticApproval.Action,at now:Int = epoch()) {
    guard !busy,allowed(action,at:now) else { return }
    showReview(action,at:now)
  }
  func recheck() {
    if target.machine != nil && canInspect { request(.inspect); return }
    if target.machine == nil {
      store?.refreshVisibleReading?()
      let args = privacyVisible ? target.privacy(inspect:true):target.inspect
      launch("Rechecking this computer…") { try await self.load(args) }
      return
    }
    read()
  }
  func confirm(_ item:DiagnosticApproval,at now:Int = epoch()) {
    guard review?.id == item.id,item.target == target,item.expires > now,!busy,allowed(item.action,at:now) else {
      review = nil
      error = "The review expired. Select the current item again."
      return
    }
    review = nil
    switch item.action {
    case .inspect:
      launch("Checking inventory…") {
        try await self.load(self.privacyVisible ? self.target.privacy(inspect:true):self.target.inspect)
        if !self.privacyVisible,let inline = self.store?.inlineReport,inline.selection.tool == "diagnose",inline.automaticRead(at:epoch()) {
          inline.refreshReport()
        }
      }
    case .check(let source):
      let args = target.arguments(refresh:true,tool:source?.id)
      launch(source.map { "Checking " + $0.name + "…" } ?? "Checking public releases…") { try await self.load(args) }
    case .start(let start):
      launch("Starting the " + start.item.name + " update…") {
        let time = epoch()
        guard self.allowed(.start(start),at:time),let report = self.report,
              let args = start.arguments(on:self.target,report:report,at:time) else { throw self.changed }
        self.pendingTools.insert(start.item.id)
        let context = start.item.name + " · " + start.host
        let response = try? await self.query(args)
        if self.target.machine == nil { try? await self.load(self.target.arguments(refresh:false)) }
        guard !Task.isCancelled,self.current else { return }
        guard let response,start.matches(response),let title = response["title"] as? String,!title.isEmpty,
              let detail = response["detail"] as? String,!detail.isEmpty else {
          if let saved = self.report?.center?.toolHistory.first(where:{ $0.id == start.id }) {
            self.toolResult = (saved.title,saved.detail,saved.state != .started)
            return
          }
          self.toolResult = (context + " · Start unconfirmed",
            "The request may have reached the computer. Check the installed version before trying again.",true)
          return
        }
        self.toolResult = (title,detail,response["state"] as? String == "uncertain")
      }
    case .package(let update):
      guard let args = update.arguments(on:target) else { return }
      launch(update.operation == .discard ? "Removing saved download…" : "Checking the release and verifying the package…") {
        self.outcome = ""
        let result = try await self.query(args)
        guard update.matches(result),let detail = result["detail"] as? String else {
          self.report = nil
          throw self.changed
        }
        self.outcome = [result["title"] as? String,detail,result["path"] as? String].compactMap { $0 }.joined(separator:"\n")
        try await self.load(self.target.arguments(refresh:false))
      }
    }
  }
  func prepareStart(_ item:UpdateSource) {
    guard canStart(item),let args = target.updateTool(item) else { return }
    launch("Preparing the " + item.name + " update…") {
      let raw = try await self.query(args)
      let now = epoch()
      guard self.canStart(item,at:now),let report = self.report,
            let start = ToolUpdateReview(raw,target:self.target,report:report,item:item,at:now) else { throw self.changed }
      self.showReview(.start(start),at:now)
    }
  }
  func prepare(_ operation:UpdateRecord.Operation,record:UpdateRecord) {
    guard let report = active(at:epoch()),report.center?.history.contains(record) == true,
          let args = record.preview(operation,on:target) else { return }
    launch("Reading saved download…") {
      let raw = try await self.query(args)
      guard let selected = DeveloperUpdate(raw,target:self.target,record:record,operation:operation) else { throw self.changed }
      self.review = DiagnosticApproval(.package(selected),target:self.target,at:epoch(),expiry:nil)
    }
  }
  func setAside(_ item:UpdateSource) {
    guard let report = active(at:epoch()),!report.historical(at:epoch()),report.center?.items.contains(item) == true,
          let args = target.preference(item) else { return }
    launch("Saving this version preference…") {
      try await self.load(self.target.arguments(refresh:false))
      guard let current = self.active(at:epoch()),!current.historical(at:epoch()),
            let found = current.center?.items.first(where:{ $0.id == item.id }),
            found.latest == item.latest,found.deferredUntil == item.deferredUntil,
            self.target.preference(found) == args else { throw self.changed }
      try await self.load(args)
    }
  }
  func copySummary() {
    guard active(at:epoch()) != nil,!summary.isEmpty else { return }
    NSPasteboard.general.clearContents()
    copied = NSPasteboard.general.setString(summary,forType:.string)
    copiedAt = epoch()
  }
  func guide(_ item:UpdateSource) {
    guard let url = item.guideURL,active(at:epoch())?.center?.items.contains(item) == true,
          url.absoluteString == UpdateCenter.guideURL(item.id) else { return }
    if !NSWorkspace.shared.open(url) { error = "Could not open the official guide in your browser." }
  }
}

struct DiagnosticActions:View {
  @ObservedObject var checks:DiagnosticsModel
  var body:some View {
    HStack(spacing:10) {
      if checks.busy { ProgressView().controlSize(.small).accessibilityLabel(checks.progress) }
      Button("Recheck",systemImage:"arrow.clockwise") { checks.recheck() }
        .keyboardShortcut("r",modifiers:.command)
        .help("Check system and tool readings again without contacting publishers.")
      Button(checks.copied ? "Copied" : "Copy summary",systemImage:checks.copied ? "checkmark":"doc.on.doc") {
        checks.copySummary()
      }.disabled(checks.summary.isEmpty)
        .help("Copy the redacted diagnostics summary to this Mac.")
    }.fixedSize().disabled(checks.busy)
  }
}

/// Keep the confirmation sheet sized to its actual instructions at every
/// viewer text size, including package names and the full checksum.
private struct DiagnosticReviewLayout:Layout {
  let scale:CGFloat
  func sizeThatFits(proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) -> CGSize {
    let size = subviews.first?.sizeThatFits(.unspecified) ?? .zero
    return CGSize(width:ceil(size.width*scale),height:ceil(size.height*scale))
  }
  func placeSubviews(in bounds:CGRect,proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) {
    subviews.first?.place(at:bounds.origin,anchor:.topLeading,proposal:.unspecified)
  }
}

struct DiagnosticReviewView:View {
  @ObservedObject var checks:DiagnosticsModel
  let review:DiagnosticApproval
  @AppStorage(ViewerAccessibility.text) private var textScale = 100
  @AppStorage(ViewerAccessibility.contrast) private var contrast = false
  @Environment(\.colorSchemeContrast) private var systemContrast

  private var action:String {
    switch review.action {
    case .inspect: return checks.privacyVisible ? "Review access":"Read inventory"
    case .check(let source): return source == nil ? "Check all":"Check release"
    case .package(let update): return update.action
    case .start(let start): return start.confirm
    }
  }
  @ViewBuilder private var explanation:some View {
    switch review.action {
    case .inspect:
      Text("Recheck \(review.target.label)?").font(.title2.bold())
      if checks.privacyVisible {
        Text("Check saved AI settings, current connections and recorded requests from the past 24 hours.")
        Text("Request the selected computer’s report using Insights and AI privacy access. Connection contents and addresses are excluded. This read cannot change permissions.")
      } else {
        Text("Request the current AI tool inventory, drivers and system readings using Insights access. This check does not contact software publishers.")
      }
    case .check(let source):
      Text(source.map { "Check the latest release of " + $0.name + "?" } ?? "Check public releases?")
        .font(.title2.bold())
      Text(source == nil
        ? "This Mac will check public versions on GitHub, npm, PyPI, Homebrew, Microsoft, Cursor and LM Studio."
        : "This Mac will check " + ReleaseCatalog.source(source?.id ?? "agentmeter") + " for this application.")
      Text("AgentMeter keeps your machine IDs and installed version list private. Checking versions does not install software.")
      if review.target.machine != nil && checks.report?.center?.canInspect == true {
        Text("Request the current software inventory from \(review.target.label) using Insights access.")
      }
    case .start(let start):
      Text(verbatim:start.title).font(.title2.bold())
      VStack(alignment:.leading,spacing:6) {
        Label(start.host,systemImage:"desktopcomputer").fontWeight(.semibold)
        Text(verbatim:start.item.name + " · Installed " + start.installed).monospacedDigit()
        Text(verbatim:start.detail).fixedSize(horizontal:false,vertical:true)
      }.frame(maxWidth:.infinity,alignment:.leading).modifier(Panel())
    case .package(let update):
      Text(verbatim:update.title).font(.title2.bold())
      Text(verbatim:update.detail)
      VStack(alignment:.leading,spacing:5) {
        Text("AgentMeter \(update.version) · \(update.asset)").fontWeight(.medium)
        Text("SHA-256").font(.caption.weight(.medium)).foregroundStyle(soft)
        Text(verbatim:update.digest).font(.caption.monospaced()).textSelection(.enabled)
      }.frame(maxWidth:.infinity,alignment:.leading).modifier(Panel())
    }
  }
  private var prompt:some View {
    VStack(alignment:.leading,spacing:14) {
      explanation
      HStack {
        Spacer()
        Button("Cancel") { checks.review = nil }.keyboardShortcut(.cancelAction)
        Button(action) { checks.confirm(review) }.buttonStyle(.borderedProminent)
          .disabled(checks.busy || !checks.current)
      }
    }.padding(22).frame(width:526).fixedSize(horizontal:false,vertical:true).background(ink)
  }
  var body:some View {
    let scale = CGFloat(ViewerAccessibility.percent(textScale))/100
    DiagnosticReviewLayout(scale:scale) {
      prompt.scaleEffect(scale,anchor:.topLeading)
    }.contrast(contrast || systemContrast == .increased ? 1.18:1)
  }
}

private extension UpdateSource {
  var versions:String? {
    guard let installed else { return nil }
    if let latest,["available","unsupported"].contains(state) { return installed + " → " + latest }
    return installed
  }
  var color:Color {
    switch state {
    case "available": return accent
    case "failed","unsupported": return .orange
    default: return soft
    }
  }
  var statusSymbol:String {
    switch state {
    case "available": return "arrow.down.circle.fill"
    case "failed","unsupported": return "exclamationmark.triangle"
    case "current","ahead": return "checkmark.circle"
    case "historical": return "clock"
    default: return "questionmark.circle"
    }
  }
  var timeLabel:String {
    if let failedAt { return "Last attempt " + dateAt(failedAt).formatted(date:.abbreviated,time:.shortened) }
    if let checkedAt { return "Checked " + dateAt(checkedAt).formatted(date:.abbreviated,time:.shortened) }
    return ""
  }
}

private struct UpdateGuideButton:View {
  @ObservedObject var checks:DiagnosticsModel
  let item:UpdateSource
  var body:some View {
    if let address = item.guideURL {
      Button(item.guideLabel,systemImage:"arrow.up.right.square") { checks.guide(item) }
        .buttonStyle(.bordered).disabled(checks.busy)
        .help("Open " + address.absoluteString + " on this Mac.")
        .accessibilityLabel(Text(verbatim:item.guideLabel + " for " + item.name))
        .accessibilityHint("Opens the official site on this Mac.")
    }
  }
}

private struct UpdateOptions:View {
  @ObservedObject var checks:DiagnosticsModel
  let item:UpdateSource

  @ViewBuilder private var buttons:some View {
    if item.canCheck && !checks.historical {
      Button("Check " + item.name + "…") { checks.request(.check(item)) }
        .help("Check only this release source.")
    }
    if !item.guideOnRow { UpdateGuideButton(checks:checks,item:item) }
    if !checks.historical,item.latest != nil,item.canDefer || item.deferredUntil != nil {
      Button(item.deferredUntil == nil ? "Set aside for 24 hours":"Restore update") { checks.setAside(item) }
        .help("Change how this version is shown on this Mac for " + checks.target.label + ".")
    }
  }

  var body:some View {
    VStack(alignment:.leading,spacing:8) {
      if let date = item.deferredUntil,!item.app {
        Text("Set aside until " + dateAt(date).formatted(date:.abbreviated,time:.shortened)).fontWeight(.medium)
      }
      if !item.detail.isEmpty { Text(verbatim:item.detail) }
      if item.failedAt != nil && item.state != "failed" {
        Label("The most recent release check failed.",systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
      }
      if let latest = item.latest,["unknown","failed","ahead"].contains(item.state) {
        Text("Last recorded public version · " + latest).monospacedDigit()
      }
      if !item.guidance.isEmpty && item.guidance != item.detail {
        Text(verbatim:item.guidance).foregroundStyle(soft)
      }
      if !item.startHint.isEmpty,item.startHint != item.guidance,item.startHint != item.detail {
        Text(verbatim:item.startHint).foregroundStyle(soft)
      }
      if !item.timeLabel.isEmpty { Text(verbatim:item.timeLabel).font(.caption).foregroundStyle(soft) }
      ViewThatFits(in:.horizontal) {
        HStack(spacing:9) { buttons }.fixedSize()
        VStack(alignment:.leading,spacing:7) { buttons }
      }.controlSize(.small).disabled(checks.busy)
    }.font(.callout).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
      .frame(maxWidth:.infinity,alignment:.leading)
  }
}

private struct UpdateTool:View {
  @ObservedObject var checks:DiagnosticsModel
  let item:UpdateSource
  @Binding var expanded:String?
  private var selected:Bool { expanded == item.id }
  private var label:String {
    [item.name,item.versions,item.status].compactMap { $0 }.joined(separator:", ")
  }

  var body:some View {
    VStack(alignment:.leading,spacing:0) {
      HStack(spacing:10) {
        DiagnosticDisclosureHeader(expanded:selected,toggle:{ expanded = selected ? nil:item.id }) {
          HStack(spacing:12) {
            AIAppMark(id:item.id,size:28)
            Text(verbatim:item.name).fontWeight(.medium)
            if let version = item.versions { Text(verbatim:version).monospacedDigit().foregroundStyle(soft) }
            Spacer(minLength:8)
            Label(item.status,systemImage:item.statusSymbol).font(.callout.weight(.medium)).foregroundStyle(item.color)
          }
        }.accessibilityLabel(Text(verbatim:label))
          .accessibilityHint(selected ? "Hide update guidance and actions.":"Show update guidance and actions.")
          .accessibilityIdentifier("diagnostics.details." + item.id)
        if checks.canStart(item) {
          Button(item.startLabel) { checks.prepareStart(item) }
            .buttonStyle(.bordered).fixedSize().controlSize(.large).disabled(checks.busy)
            .help(item.startHint)
            .accessibilityLabel(Text(verbatim:item.startLabel + " " + item.name + " on " + checks.target.label))
            .accessibilityIdentifier("diagnostics.start." + item.id)
        } else if item.guideOnRow {
          UpdateGuideButton(checks:checks,item:item).controlSize(.large).fixedSize()
        }
      }
      if selected {
        UpdateOptions(checks:checks,item:item).padding(.vertical,12).padding(.leading,47).padding(.trailing,8)
      }
    }
  }
}

private struct UpdateHistory:View {
  @ObservedObject var checks:DiagnosticsModel
  let records:[UpdateRecord]
  @State private var expanded = false
  var body:some View {
    DisclosureGroup("Download history",isExpanded:$expanded) {
      VStack(alignment:.leading,spacing:10) {
        ForEach(records) { item in
          Divider()
          HStack(alignment:.firstTextBaseline,spacing:12) {
            VStack(alignment:.leading,spacing:5) {
              Text(verbatim:item.title).fontWeight(.semibold)
              Text(verbatim:item.asset + " · " + dateAt(item.at).formatted(date:.abbreviated,time:.shortened))
                .font(.caption).foregroundStyle(soft).textSelection(.enabled)
              if !item.detail.isEmpty { Text(verbatim:item.detail).font(.callout).fixedSize(horizontal:false,vertical:true) }
            }
            Spacer()
            if item.canResume {
              Button("Resume…") { checks.prepare(.resume,record:item) }
                .accessibilityLabel("Resume AgentMeter \(item.version)")
            }
            if item.canDiscard {
              Button("Discard…") { checks.prepare(.discard,record:item) }
                .accessibilityLabel("Discard AgentMeter \(item.version)")
            }
          }.disabled(checks.busy)
        }
      }.padding(.top,6)
    }
  }
}

struct UpdateCenterView:View {
  @ObservedObject var store:Store
  @ObservedObject var checks:DiagnosticsModel
  @State private var expanded:String?
  @State private var other = false
  @State private var deferred = false
  @State private var appDetails = false
  @State private var showToolHistory = false

  private func history(_ records:[ToolUpdateHistoryEntry]) -> some View {
    DisclosureGroup("Tool update history",isExpanded:$showToolHistory) {
      VStack(alignment:.leading,spacing:10) {
        ForEach(records) { record in
          Divider()
          Text(verbatim:record.title).fontWeight(.semibold)
          Text(verbatim:dateAt(record.at).formatted(date:.abbreviated,time:.shortened) + " · Before request " + record.version)
            .font(.caption).foregroundStyle(soft)
          Text(verbatim:record.detail).font(.callout).fixedSize(horizontal:false,vertical:true)
        }
      }.textSelection(.enabled)
    }
  }

  @ViewBuilder private func app(_ source:UpdateSource,report:DeveloperCheckReport) -> some View {
    VStack(alignment:.leading,spacing:12) {
      HStack(spacing:14) {
        Image(nsImage:NSApplication.shared.applicationIconImage).resizable().scaledToFit()
          .frame(width:54,height:54).accessibilityHidden(true)
        VStack(alignment:.leading,spacing:4) {
          HStack(alignment:.firstTextBaseline,spacing:9) {
            Text("AgentMeter").font(.title2.weight(.semibold))
            if let installed = source.versions { Text(verbatim:installed).monospacedDigit().foregroundStyle(soft) }
          }
          if let date = source.deferredUntil {
            Label("Set aside until " + dateAt(date).formatted(date:.abbreviated,time:.shortened),systemImage:"clock")
              .font(.callout.weight(.medium)).foregroundStyle(soft)
          } else {
            Label(source.status,systemImage:source.statusSymbol)
              .font(.callout.weight(.medium)).foregroundStyle(source.color)
          }
        }
        Spacer(minLength:4)
        if let update = report.update,source.state == "available",source.latest == update.version,
           source.deferredUntil == nil,!checks.historical {
          if let saved = report.center?.history.first(where:{
            $0.canResume && $0.id == update.resumeID && $0.digest == update.digest &&
              $0.asset == update.asset && $0.version == update.version
          }) {
            Button("Resume update…") { checks.prepare(.resume,record:saved) }
              .buttonStyle(.borderedProminent).disabled(checks.busy)
          } else {
            Button("Review update…") { checks.request(.package(update)) }.buttonStyle(.borderedProminent)
              .disabled(checks.busy).help("Review the AgentMeter version, package and checksum before downloading.")
          }
        }
      }
      DisclosureGroup("Details & options",isExpanded:$appDetails) {
        UpdateOptions(checks:checks,item:source).padding(.top,8)
      }
    }.padding(4).modifier(Panel())
  }

  @ViewBuilder private func list(_ items:[UpdateSource]) -> some View {
    ForEach(items) { source in
      if items.first?.id != source.id { Divider().padding(.leading,47) }
      UpdateTool(checks:checks,item:source,expanded:$expanded)
    }
  }

  private func center(_ value:UpdateCenterReport,report:DeveloperCheckReport) -> some View {
    ScrollView {
      VStack(alignment:.leading,spacing:14) {
        HStack(spacing:12) {
          VStack(alignment:.leading,spacing:4) {
            Text(verbatim:checks.historical ? "Last known versions" : value.summary)
              .font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if checks.busy {
              Text(verbatim:checks.progress).font(.callout).foregroundStyle(soft)
            } else if checks.historical {
              Text("Historical inventory · " + report.source).font(.callout).foregroundStyle(.orange)
            } else if let checkedAt = value.checkedAt {
              Text("Last release check " + dateAt(checkedAt).formatted(date:.abbreviated,time:.shortened))
                .font(.callout).foregroundStyle(soft)
            } else { Text(verbatim:report.source).font(.callout).foregroundStyle(soft) }
          }
          Spacer(minLength:4)
          if checks.busy { ProgressView().controlSize(.small) }
          if checks.historical || !value.canCheck {
            Button("Recheck inventory",systemImage:"arrow.clockwise") { checks.recheck() }.disabled(checks.busy)
          } else {
            Button("Check all…",systemImage:"arrow.clockwise") { checks.request(.check(nil)) }
              .buttonStyle(.borderedProminent).disabled(checks.busy)
              .help("Review a check of the public release sources.")
          }
        }.padding(.vertical,3)
        if !checks.outcome.isEmpty {
          Text(verbatim:checks.outcome).textSelection(.enabled).fixedSize(horizontal:false,vertical:true).modifier(Panel())
        }
        if let result = checks.toolResult {
          HStack(spacing:12) {
            VStack(alignment:.leading,spacing:4) {
              Label(result.title,systemImage:result.uncertain ? "questionmark.circle":"arrow.up.circle")
                .foregroundStyle(result.uncertain ? Color.orange:accent).fontWeight(.semibold)
              Text(verbatim:result.detail).font(.callout).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
            }
            Spacer()
            Button("Recheck version",systemImage:"arrow.clockwise") { checks.recheck() }.disabled(checks.busy)
          }.modifier(Panel())
        }
        if let note = value.note.isEmpty ? report.requirement:value.note {
          Text(verbatim:note).font(.callout).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
        }
        if let source = value.app { app(source,report:report) }
        if !value.tools.isEmpty {
          VStack(alignment:.leading,spacing:5) {
            Text("Detected tools").font(.headline).accessibilityAddTraits(.isHeader).padding(.bottom,3)
            list(value.tools)
          }.modifier(Panel())
        }
        let postponed = value.deferred.filter { !$0.app }
        if !postponed.isEmpty || !value.other.isEmpty || !value.history.isEmpty || !value.toolHistory.isEmpty {
          VStack(alignment:.leading,spacing:2) {
            if !postponed.isEmpty {
              DisclosureGroup("Set aside · \(postponed.count)",isExpanded:$deferred) { list(postponed) }
            }
            if !value.other.isEmpty {
              DisclosureGroup("Unverified tools · \(value.other.count)",isExpanded:$other) {
                Text("These tools have no verified installation in this report.").font(.callout).foregroundStyle(soft)
                  .frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,6)
                list(value.other)
              }
            }
            if !value.history.isEmpty { UpdateHistory(checks:checks,records:value.history) }
            if !value.toolHistory.isEmpty { history(value.toolHistory) }
          }.modifier(Panel())
        }
      }.frame(maxWidth:.infinity,alignment:.leading).padding(.trailing,4)
    }
  }
  var body:some View {
    if let report = checks.report,let value = report.center { center(value,report:report) }
    else if checks.busy { ProgressView(checks.progress).frame(maxWidth:.infinity,maxHeight:.infinity) }
    else {
      ContentUnavailableView("Update Center unavailable",systemImage:"arrow.down.circle",
        description:Text("Read the inventory again or check access to the selected computer."))
    }
  }
}

private struct DiagnosticReadingView:View {
  @ObservedObject var store:Store
  let row:DeveloperCheckReport.Row
  @Binding var expanded:String?
  private var selected:Bool { row.id == expanded }
  private var tone:Color {
    switch row.state {
    case "ok": return accent
    case "warning","update": return .orange
    default: return soft
    }
  }
  private var symbol:String {
    switch row.state {
    case "ok": return "checkmark.circle"
    case "warning": return "exclamationmark.triangle"
    case "update": return "arrow.down.circle"
    case "info": return "info.circle"
    default: return "questionmark.circle"
    }
  }
  var body:some View {
    VStack(alignment:.leading,spacing:6) {
      DiagnosticDisclosureHeader(expanded:selected,toggle:{ expanded = selected ? nil:row.id }) {
        HStack(alignment:.firstTextBaseline,spacing:10) {
          Image(systemName:symbol).foregroundStyle(tone).frame(width:18)
          Text(verbatim:row.title).fontWeight(.medium)
          Spacer(minLength:8)
          Text(verbatim:row.value).monospacedDigit().multilineTextAlignment(.trailing).foregroundStyle(tone)
        }
      }.accessibilityLabel(Text(verbatim:[row.title,row.value,row.state].joined(separator:", ")))
      if selected {
        let issue = DiagnosticNotice(row)
        VStack(alignment:.leading,spacing:6) {
          if !row.note.isEmpty { Text(verbatim:row.note).foregroundStyle(soft).textSelection(.enabled) }
          if let next = row.next,!next.isEmpty,next != row.note { Text(verbatim:next).textSelection(.enabled) }
          if let label = issue.actionTitle,issue.target != "system" {
            Button(label) { issue.inspect(on:store) }.controlSize(.small)
          }
        }.font(.callout).fixedSize(horizontal:false,vertical:true).padding(.leading,36).padding(.bottom,8)
      }
    }
  }
}

struct DiagnosticSystemView:View {
  @ObservedObject var store:Store
  @ObservedObject var checks:DiagnosticsModel
  @State private var expanded:String?
  @State private var more = false

  private func group(_ title:String,rows:[DeveloperCheckReport.Row]) -> some View {
    VStack(alignment:.leading,spacing:5) {
      Label(title,systemImage:title == "Drivers" ? "cpu" : title == "Collector" ? "waveform.path.ecg":"desktopcomputer")
        .font(.headline).padding(.bottom,4).accessibilityAddTraits(.isHeader)
      ForEach(rows) { row in
        if rows.first?.id != row.id { Divider().padding(.leading,28) }
        DiagnosticReadingView(store:store,row:row,expanded:$expanded)
      }
    }.modifier(Panel())
  }
  var body:some View {
    VStack(alignment:.leading,spacing:10) {
      HStack(spacing:12) {
        VStack(alignment:.leading,spacing:4) {
          Text(verbatim:checks.historical ? "Historical readings" : checks.report?.health?.title ?? "System & drivers")
            .font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
          if let source = checks.report?.source {
            Text(verbatim:source).foregroundStyle(soft).font(.callout).fixedSize(horizontal:false,vertical:true)
          }
        }
        Spacer()
        DiagnosticActions(checks:checks)
      }
      if let report = checks.report {
        ScrollView {
          VStack(alignment:.leading,spacing:12) {
            if let requirement = report.requirement {
              Text(verbatim:requirement).font(.callout).foregroundStyle(soft)
            }
            ForEach(["System","Drivers","Collector"],id:\.self) { section in
              let rows = report.systemRows.filter { $0.section == section }
              if !rows.isEmpty { group(section,rows:rows) }
            }
            if report.systemRows.isEmpty {
              Text("No system measurements in this report.").foregroundStyle(soft)
            }
            if !report.notes.isEmpty {
              DisclosureGroup("About these checks",isExpanded:$more) {
                VStack(alignment:.leading,spacing:8) {
                  ForEach(report.notes.indices,id:\.self) { i in Text(verbatim:report.notes[i]) }
                }.font(.callout).foregroundStyle(soft).frame(maxWidth:.infinity,alignment:.leading).padding(.top,8)
              }
            }
          }.frame(maxWidth:.infinity,alignment:.leading).padding(.trailing,4)
        }
      } else { Spacer() }
    }
  }
}
#endif
