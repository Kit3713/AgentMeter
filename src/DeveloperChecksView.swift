#if os(macOS) && !SWIFT_PACKAGE
import SwiftUI

/// Pin the installation until the sheet is dismissed. An unavailable host
/// cannot fall back to a check or update on this computer.
struct DeveloperCheckTarget:Hashable,Identifiable {
  let machine:DashboardMachine.ID?
  var id:Self { self }
  var label:String { machine?.host ?? "This computer" }

  init?(_ store:Store) {
    guard store.page.area == .diagnostics,store.machines.local || store.machines.active != nil else { return nil }
    machine = store.machines.active?.id
  }
  func arguments(refresh:Bool) -> [String] {
    var args = ["doctor","--json"]
    if refresh { args.append("--refresh") }
    if let machine { args += ["--machine",machine.installation ?? machine.host] }
    return args
  }
  func authorized(_ catalog:ObjectMap,through expiry:Int) -> Bool {
    guard let machine,let installation = machine.installation,
          catalog["host"] as? String == machine.host,catalog["machineID"] as? String == installation,
          catalog["enrolled"] as? Bool == true,let tools = catalog["tools"] as? [ObjectMap] else { return false }
    return tools.contains { $0["permission"] as? String == "insights" && $0["access"] as? String == "authorized" &&
      ($0["expiresAt"] as? Int ?? 0) >= expiry }
  }
}

struct DeveloperUpdate:Equatable {
  let title:String,detail:String,version:String,asset:String,digest:String,action:String
  init?(_ raw:ObjectMap,target:DeveloperCheckTarget) {
    guard target.machine == nil,let version = raw["version"] as? String,FleetID.validVersion(version),
          let asset = raw["asset"] as? String,asset == AppUpdate.asset(version:version,cli:false),
          let digest = raw["sha256"] as? String,ReleaseCatalog.digest(digest),
          let title = raw["title"] as? String,let detail = raw["detail"] as? String,
          let action = raw["action"] as? String,!action.isEmpty else { return nil }
    self.title = title
    self.detail = detail
    self.version = version
    self.asset = asset
    self.digest = digest
    self.action = action
  }
  func arguments(on target:DeveloperCheckTarget) -> [String]? {
    guard target.machine == nil else { return nil }
    return ["update","--version",version,"--sha256",digest,"--apply","--json"]
  }
}

struct DeveloperCheckReport {
  struct Row {
    let section:String,title:String,value:String,note:String,state:String
    init?(_ item:ObjectMap) {
      guard let title = item["title"] as? String,let value = item["value"] as? String,
            let section = item["section"] as? String else { return nil }
      self.section = section
      self.title = title
      self.value = value
      state = item["state"] as? String ?? "unknown"
      note = item["note"] as? String ?? ""
    }
  }
  let title:String,summary:String,source:String
  let rows:[Row],sections:[String],notes:[String]
  let expiresAt:Int?,freshUntil:Int?
  let requirement:String?
  let update:DeveloperUpdate?

  init?(_ raw:ObjectMap,target:DeveloperCheckTarget,at now:Int) {
    if let machine = target.machine {
      // A direct enrollment and a hub can name the same installation differently.
      guard let host = raw["host"] as? String,MachineReport.validName(host),
            raw["machineID"] as? String == machine.installation,
            machine.installation != nil || host.lowercased() == machine.host.lowercased(),
            let origin = raw["source"] as? String,["live","cached","shared"].contains(origin),
            (origin == "shared") == (raw["expiresAt"] == nil) else { return nil }
    } else {
      guard raw["source"] as? String == "local",raw["machineID"] == nil else { return nil }
    }
    let expiry = raw["expiresAt"] as? Int
    guard raw["expiresAt"] == nil || (expiry ?? 0) > now,
          expiry == nil || target.machine?.installation != nil,
          let display = raw["display"] as? ObjectMap,let entries = display["rows"] as? [ObjectMap] else { return nil }
    expiresAt = expiry
    freshUntil = raw["freshUntil"] as? Int
    requirement = raw["requirement"] as? String
    title = display["title"] as? String ?? "Developer checks"
    summary = display["summary"] as? String ?? ""
    let origin = ["cached":"Cached Insights report","live":"Insights inspection","shared":"Shared report"]
    source = [origin[raw["source"] as? String ?? ""],display["source"] as? String].compactMap { $0 }.joined(separator:" · ")
    notes = (display["notes"] as? [String] ?? []).filter { $0 != raw["requirement"] as? String }
    rows = entries.compactMap(Row.init)
    var seen = Set<String>()
    sections = rows.compactMap { seen.insert($0.section).inserted ? $0.section:nil }
    update = (raw["update"] as? ObjectMap).flatMap { DeveloperUpdate($0,target:target) }
  }
}

private struct DeveloperRows:View {
  let report:DeveloperCheckReport

  private func status(_ state:String) -> (String,Color,String) {
    switch state {
    case "ok": return ("checkmark.circle",accent,"OK")
    case "warning": return ("exclamationmark.triangle",.orange,"Warning")
    case "update": return ("arrow.down.circle",.orange,"Update available")
    case "info": return ("info.circle",soft,"Information")
    default: return ("questionmark.circle",soft,"Unknown")
    }
  }
  private func row(_ entry:DeveloperCheckReport.Row) -> some View {
    let (icon,color,label) = status(entry.state)
    return HStack(alignment:.firstTextBaseline,spacing:10) {
      Image(systemName:icon).foregroundStyle(color).accessibilityLabel(label).help(label).frame(width:18)
      Text(verbatim:entry.title).fontWeight(.medium).frame(width:146,alignment:.leading)
      Text(verbatim:entry.value).monospacedDigit().foregroundStyle(color).frame(width:135,alignment:.leading)
      Text(verbatim:entry.note).font(.callout).foregroundStyle(soft).frame(maxWidth:.infinity,alignment:.leading)
    }.fixedSize(horizontal:false,vertical:true).accessibilityElement(children:.combine)
  }
  var body:some View {
    ScrollViewReader { reader in
      if report.rows.count > 8 {
        HStack(spacing:16) {
          Text("Jump to").foregroundStyle(soft)
          ForEach(report.sections,id:\.self) { name in
            Button(name) { reader.scrollTo(name,anchor:.top) }.buttonStyle(.link)
              .accessibilityLabel("Jump to " + name)
          }
        }.font(.callout)
      }
      ScrollView {
        VStack(alignment:.leading,spacing:12) {
          ForEach(report.sections,id:\.self) { name in
            let rows = report.rows.filter { $0.section == name }
            VStack(alignment:.leading,spacing:9) {
              Text(verbatim:name).font(.headline).accessibilityAddTraits(.isHeader)
              ForEach(rows.indices,id:\.self) { i in
                if i > 0 { Divider() }
                row(rows[i])
              }
            }.frame(maxWidth:.infinity,alignment:.leading).modifier(Panel()).id(name)
          }
          if report.rows.isEmpty {
            Text("No details in this report. Check reporter support and Insights access.").foregroundStyle(soft)
          }
          ForEach(report.notes.indices,id:\.self) { i in
            Text(verbatim:report.notes[i]).font(.caption).foregroundStyle(soft)
          }
        }.textSelection(.enabled).padding(.trailing,6)
      }
    }
  }
}

struct DeveloperChecksSheet:View {
  @ObservedObject var store:Store
  let target:DeveloperCheckTarget
  @Environment(\.dismiss) private var dismiss
  @State private var report:DeveloperCheckReport?
  @State private var message = ""
  @State private var outcome = ""
  @State private var review:Review?
  @State private var busy = false
  @State private var request = UUID()
  @State private var approved:Review?
  private enum Review:Equatable { case refresh, update(DeveloperUpdate) }
  private var current:Bool { target == DeveloperCheckTarget(store) }
  private var updating:Bool {
    if case .update = approved { return busy }
    return false
  }

  private func query(_ args:[String]) async throws -> ObjectMap {
    let context = EngineContext.active
    let run = store.machineQuery
    return try await Task.detached(priority:.userInitiated) {
      try EngineContext.$active.withValue(context ?? EngineContext.fixture()) {
        if let run { return try run(args) }
        return try EngineRouter.query(args)
      }
    }.value
  }
  private func load() async {
    guard current,!busy else { return }
    busy = true
    message = ""
    defer { busy = false; approved = nil }
    do {
      if case .update(let selected) = approved {
        guard report?.update == selected,let args = selected.arguments(on:target) else { return }
        let result = try await query(args)
        guard current,!Task.isCancelled else { return }
        guard result["state"] as? String == "verified",
              result["version"] as? String == selected.version,result["asset"] as? String == selected.asset,
              let detail = result["detail"] as? String else {
          report = nil
          throw EngineFailure("Unable to verify the update result. Check AgentMeter before trying again.")
        }
        outcome = [result["title"] as? String,detail,result["path"] as? String].compactMap { $0 }.joined(separator:"\n")
      } else {
        report = nil
        let raw = try await query(target.arguments(refresh:approved == .refresh))
        guard current,!Task.isCancelled else { return }
        guard let value = DeveloperCheckReport(raw,target:target,at:epoch()) else {
          throw EngineFailure("This report expired or belongs to a different computer. Check access and try again.")
        }
        report = value
      }
    } catch {
      guard current,!Task.isCancelled else { return }
      message = (error as? EngineFailure)?.message ?? "The check could not be completed."
    }
  }

  /// Recheck the controller's local grant catalog while a scoped receipt
  /// is visible. Only an explicit release check may contact a remote host.
  private func validate(_ expiry:Int) async {
    guard let machine = target.machine else { return }
    while current && !Task.isCancelled {
      let wait = min(15,max(0,expiry-epoch()))
      if wait > 0 { do { try await Task.sleep(for:.seconds(wait)) } catch { return } }
      guard !Task.isCancelled,current,report?.expiresAt == expiry else { return }
      let catalog = epoch() < expiry ? try? await query(["manage","tools",machine.host,"--json"]) : nil
      guard !Task.isCancelled,current,report?.expiresAt == expiry else { return }
      guard epoch() < expiry,let catalog,target.authorized(catalog,through:expiry) else {
        report = nil
        review = nil
        message = "Insights access changed or the report expired. Check permissions and read the report again."
        return
      }
    }
  }

  private func begin(_ choice:Review?) {
    guard current,!busy else { return }
    review = nil
    approved = choice
    request = UUID()
  }
  @ViewBuilder private func confirmation(_ selection:Review) -> some View {
    VStack(alignment:.leading,spacing:10) {
      switch selection {
      case .refresh:
        Text("Check official releases?").font(.headline)
        Text("This Mac will contact GitHub and tool publishers at fixed public addresses. AgentMeter keeps your machine IDs and installed version list private.")
        if let host = target.machine {
          Text("If Insights access permits, request a current software inventory from \(host.host). This check cannot install an update.")
        }
      case .update(let update):
        Text(verbatim:update.title).font(.headline)
        Text(verbatim:update.detail)
        Text("AgentMeter \(update.version) · \(update.asset)").fontWeight(.medium)
        Text("SHA-256 · \(update.digest)").font(.caption.monospaced()).textSelection(.enabled)
      }
      HStack {
        Spacer()
        Button("Cancel") { review = nil }
        if case .update(let update) = selection {
          Button(update.action) { begin(selection) }.buttonStyle(.borderedProminent)
        } else { Button("Check releases") { begin(selection) }.buttonStyle(.borderedProminent) }
      }
    }.fixedSize(horizontal:false,vertical:true).modifier(Panel())
  }
  var body:some View {
    VStack(alignment:.leading,spacing:12) {
      HStack {
        Label(report?.title ?? "Developer checks",systemImage:"stethoscope").font(.title2.bold())
        Text(verbatim:target.label).fontWeight(.medium).foregroundStyle(soft).lineLimit(1).truncationMode(.middle)
        Spacer()
        if busy { ProgressView().controlSize(.small) }
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(updating)
      }
      if current {
        if !outcome.isEmpty {
          Text(verbatim:outcome).textSelection(.enabled).modifier(Panel())
        } else if let review {
          confirmation(review)
        } else {
          HStack {
            Button("Read again",systemImage:"arrow.clockwise") { begin(nil) }
              .help("Read local metadata or the latest cached machine report.")
            Button("Check official releases…") { review = .refresh }
            Spacer()
            if let update = report?.update {
              Button("Review AgentMeter update…") { review = .update(update) }.buttonStyle(.borderedProminent)
            }
          }.disabled(busy)
        }
        if !message.isEmpty { Text(verbatim:message).foregroundStyle(.orange).textSelection(.enabled) }
        if let report {
          VStack(alignment:.leading,spacing:4) {
            Text(verbatim:report.summary).fontWeight(.medium)
            Text(verbatim:report.source).font(.callout).foregroundStyle(soft)
            if let hint = report.requirement {
              Text(verbatim:hint).font(.callout).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
            } else if let cutoff = report.freshUntil {
              TimelineView(.explicit([Date.now,dateAt(cutoff)])) { clock in
                if stamp(clock.date) >= cutoff {
                  Text("Historical report. Request a fresh check to see current readings.").foregroundStyle(.orange)
                }
              }
            }
          }
          DeveloperRows(report:report)
        } else if busy { ProgressView("Reading developer checks…").frame(maxWidth:.infinity,maxHeight:.infinity) }
        else { Spacer() }
      }
    }.padding(18).background(ink)
      .modifier(ViewerAccessibilityModifier(minimum:CGSize(width:655,height:430)))
      .frame(width:780,height:552)
      .interactiveDismissDisabled(updating)
      .onChange(of:current) { _,valid in if !valid { dismiss() } }
      .task(id:request) { await load() }
      .task(id:report?.expiresAt) { if let expiry = report?.expiresAt { await validate(expiry) } }
  }
}

struct DeveloperChecksButton:View {
  @ObservedObject var store:Store
  @State private var target:DeveloperCheckTarget?
  var body:some View {
    Button("Developer checks…",systemImage:"stethoscope") { target = DeveloperCheckTarget(store) }
      .fixedSize().disabled(DeveloperCheckTarget(store) == nil)
      .help("Check AI tools, drivers, system resources and AgentMeter releases.")
      .sheet(item:$target) { target in DeveloperChecksSheet(store:store,target:target) }
      .onChange(of:DeveloperCheckTarget(store)) { _,scope in if target != scope { target = nil } }
  }
}
#endif
