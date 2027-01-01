#if os(macOS) && !SWIFT_PACKAGE
import SwiftUI
import AppKit

struct AIPrivacyDisplay {
  /// The OS link always launches the same local application. Only the
  /// explanatory route below is chosen by a fixed permission key.
  enum Control:String {
    case files, disk = "full-disk", camera, microphone, screen, accessibility, automation
    case network = "local-network", privacy, applications

    var route:String {
      let section:String
      switch self {
      case .files: section = "Files & Folders"
      case .disk: section = "Full Disk Access"
      case .camera: section = "Camera"
      case .microphone: section = "Microphone"
      case .screen: section = "Screen & System Audio Recording"
      case .accessibility: section = "Accessibility"
      case .automation: section = "Automation"
      case .network: section = "Local Network"
      case .applications: section = "App Management"
      case .privacy: return "Privacy & Security"
      }
      return "Privacy & Security → " + section
    }
  }

  struct Reading {
    let title:String
    let value:String
    let note:String
    let state:String
    let control:Control?
  }

  struct Section:Identifiable {
    let id:String
    let title:String
    let note:String
    let rows:[Reading]
    var reviews:[Int] { rows.indices.filter { rows[$0].state == "review" } }
  }

  struct Review:Identifiable,Equatable {
    let section:String
    let index:Int
    let label:String
    var id:String { section + "/" + String(index) }
  }

  struct Tool:Identifiable {
    let id:String
    let name:String
    let summary:String
    let status:String
    let state:String
    let version:String?
    let active:Bool?
    let sections:[Section]
    var reviews:[Review] {
      sections.flatMap { section in
        section.reviews.map { index in
          Review(section:section.id,index:index,label:section.title + " · " + section.rows[index].title)
        }
      }
    }

    func section(_ id:String?,step:Int = 0) -> Section? {
      guard !sections.isEmpty else { return nil }
      let position = sections.firstIndex { $0.id == id } ?? 0
      return sections[(position + sections.count + step % sections.count) % sections.count]
    }
  }

  let tools:[Tool]
  let coverage:[Reading]
  let coverageSummary:String
  let monitor:Section?
  let monitorSummary:String
  let summary:String
  let note:String
  let historical:Bool

  static func flag(_ value:Any?) -> Bool? {
    guard let n = value as? NSNumber, isBoolean(n) else { return nil }
    return n.boolValue
  }

  init(_ report:ObjectMap,managed:Bool,historical expired:Bool = false) {
    historical = expired || Self.flag(report["historical"]) != false || report["state"] as? String == "historical"
    summary = report["summary"] as? String ?? ""
    note = report["note"] as? String ?? ""
    // Coverage describes the reporter, independent of the selected app.
    // These explanatory rows never offer a local settings action.
    let sensors = report["observerCoverage"] as? ObjectMap
    coverageSummary = sensors?["summary"] as? String ?? ""
    coverage = (sensors?["rows"] as? [ObjectMap] ?? []).compactMap { row in
      guard let title = row["title"] as? String, !title.isEmpty,
            let value = row["value"] as? String, !value.isEmpty else { return nil }
      return Reading(title:title,value:value,note:row["note"] as? String ?? "",state:"info",control:nil)
    }
    // Comparisons are explanatory only, including for a local report. Never
    // translate an observed change into a settings action or support copy.
    let changes = report["monitor"] as? ObjectMap
    monitorSummary = historical ? "Waiting for a current reading":changes?["summary"] as? String ?? ""
    monitor = historical ? nil:changes.map { values in
      let rows = (values["rows"] as? [ObjectMap] ?? []).compactMap { row -> Reading? in
        guard let title = row["title"] as? String,!title.isEmpty,
              let value = row["value"] as? String,!value.isEmpty else { return nil }
        return Reading(title:title,value:value,note:row["note"] as? String ?? "",
                       state:row["state"] as? String ?? "info",control:nil)
      }
      return Section(id:"changes",title:values["title"] as? String ?? "Changes",
                     note:values["note"] as? String ?? "",rows:rows)
    }
    let detailed = Self.flag(report["detailed"]) == true
    let local = detailed && !managed && !historical && report["platform"] as? String == "macOS"
    var identities = Set<String>()
    tools = (report["apps"] as? [ObjectMap] ?? []).compactMap { app in
      guard detailed, Self.flag(app["detected"]) == true,
            let id = app["id"] as? String, !id.isEmpty,
            let name = app["name"] as? String, !name.isEmpty, identities.insert(id).inserted else { return nil }
      var seen = Set<String>()
      let sections = (app["sections"] as? [ObjectMap] ?? []).compactMap { item -> Section? in
        guard let key = item["id"] as? String, ["settings","activity","permissions"].contains(key),
              let title = item["title"] as? String, !title.isEmpty, seen.insert(key).inserted else { return nil }
        let rows = (item["rows"] as? [ObjectMap] ?? []).compactMap { row -> Reading? in
          guard let title = row["title"] as? String, let value = row["value"] as? String else { return nil }
          var control:Control?
          if local, key == "permissions", let action = row["action"] as? String, !action.isEmpty,
             let raw = row["control"] as? String, let choice = Control(rawValue:raw) {
            if #available(macOS 15,*) { control = choice }
            else if choice != .network { control = choice }
          }
          return Reading(title:title,value:value,note:row["note"] as? String ?? "",
                         state:row["state"] as? String ?? "unknown",control:control)
        }
        return Section(id:key,title:title,note:item["note"] as? String ?? "",rows:rows)
      }
      return Tool(id:id,name:name,summary:app["summary"] as? String ?? "",status:app["status"] as? String ?? "",
                  state:app["state"] as? String ?? "unknown",version:app["version"] as? String,
                  active:Self.flag(app["active"]),sections:sections)
    }
  }
}

/// Resolve shipped brand artwork by product key, independent of the
/// accounts installed on the computer viewing a managed report.
struct AIAppMark:View {
  let id:String
  let size:CGFloat
  private var symbol:String {
    switch id {
    case "cursor","windsurf": return "cursorarrow"
    case "chatgpt": return "bubble.left.and.text.bubble.right"
    default: return AIPrivacyEvidence.models.contains(id) ? "cpu":"terminal"
    }
  }
  var body:some View {
    ZStack {
      RoundedRectangle(cornerRadius:size*0.26,style:.continuous).fill(Color.white.opacity(0.055))
      if let logo = Brand.artwork(id) {
        Image(nsImage:logo).resizable().scaledToFit().padding(size*0.19)
      } else {
        Image(systemName:symbol).font(.system(size:size*0.48,weight:.medium)).foregroundStyle(accent)
      }
    }.frame(width:size,height:size).accessibilityHidden(true)
  }
}

/// Only the explicitly requested report supplies app identities and evidence.
/// Opening a report never opens an app or queries the system consent database.
struct AIPrivacyView:View {
  private typealias Tool = AIPrivacyDisplay.Tool
  private typealias Section = AIPrivacyDisplay.Section
  private let display:AIPrivacyDisplay
  private let watching:Bool
  private let managed:Bool
  private enum Surface:Hashable { case apps,coverage,changes }
  @State private var surface = Surface.apps
  @State private var selected:String?
  @State private var page:String?
  @State private var settingsError = false
  @State private var jump:AIPrivacyDisplay.Review?
  @AccessibilityFocusState private var reviewFocus:Int?

  init(report:ObjectMap,managed:Bool,historical:Bool = false,watching:Bool = false) {
    self.watching = watching
    self.managed = managed
    display = AIPrivacyDisplay(report,managed:managed,historical:historical)
  }

  private func choose(_ key:String?) {
    guard let key, key != selected, display.tools.contains(where:{ $0.id == key }) else { return }
    selected = key
    jump = nil
    reviewFocus = nil
    settingsError = false
  }

  private func appList(_ current:Tool) -> some View {
    VStack(alignment:.leading,spacing:8) {
      HStack {
        Text("Detected apps").font(.headline).accessibilityAddTraits(.isHeader)
        Spacer()
        Text(display.tools.count.formatted()).monospacedDigit().foregroundStyle(soft)
      }.padding(.horizontal,9).padding(.top,7)
      List(display.tools,selection:Binding<String?>(get:{ current.id },set:choose)) { tool in
        HStack(spacing:10) {
          AIAppMark(id:tool.id,size:30)
          VStack(alignment:.leading,spacing:3) {
            Text(verbatim:tool.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            if !tool.status.isEmpty {
              Text(verbatim:tool.status).font(.caption)
                .foregroundStyle(current.id == tool.id ? Color.primary:soft).lineLimit(2)
            }
          }
          Spacer(minLength:0)
          if tool.state == "review" {
            Image(systemName:"exclamationmark.circle").foregroundStyle(.orange).accessibilityLabel("Review")
          }
        }.padding(.vertical,5).frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
          .contentShape(Rectangle()).tag(tool.id)
          .accessibilityElement(children:.combine).listRowSeparator(.hidden)
      }.listStyle(.inset).scrollContentBackground(.hidden)
        .accessibilityLabel("Detected AI apps").accessibilityIdentifier("privacy.apps")
    }.padding(6).background(panelSurface,in:RoundedRectangle(cornerRadius:11,style:.continuous))
      .overlay(RoundedRectangle(cornerRadius:11,style:.continuous).strokeBorder(cardOutline).allowsHitTesting(false))
  }

  private func appPicker(_ current:Tool) -> some View {
    Picker("AI app",selection:Binding(get:{ current.id },set:{ choose($0) })) {
      ForEach(display.tools) { tool in Text(verbatim:tool.name).tag(tool.id) }
    }.frame(maxWidth:340,alignment:.leading).accessibilityIdentifier("privacy.appPicker")
  }

  private func openSettings() {
    // Keep the target fixed, including on systems that no longer support
    // privacy deep links. The category remains readable if launch fails.
    let url = URL(fileURLWithPath:"/System/Applications/System Settings.app",isDirectory:true)
    NSWorkspace.shared.openApplication(at:url,configuration:.init()) { app,error in
      let failed = app == nil || error != nil
      DispatchQueue.main.async { settingsError = failed }
    }
  }

  private func evidence(_ row:AIPrivacyDisplay.Reading,showIndicator:Bool = true) -> some View {
    let review = row.state == "review"
    let indicator:String
    switch row.state {
    case "review": indicator = "exclamationmark.triangle"
    case "ask": indicator = "hand.raised"
    case "limited": indicator = "slider.horizontal.3"
    case "info": indicator = "info.circle"
    default: indicator = "questionmark.circle"
    }
    let title = Text(verbatim:row.title).fontWeight(.semibold)
    let value = Text(verbatim:row.value).monospacedDigit().fontWeight(.medium)
      .foregroundStyle(review ? .orange:primaryText)
    return HStack(alignment:.firstTextBaseline,spacing:10) {
      if showIndicator {
        Image(systemName:indicator).foregroundStyle(review ? .orange : soft).frame(width:16)
          .accessibilityHidden(true)
      }
      VStack(alignment:.leading,spacing:5) {
        ViewThatFits(in:.horizontal) {
          HStack(alignment:.firstTextBaseline,spacing:14) {
            title.fixedSize()
            Spacer(minLength:0)
            value.fixedSize()
          }
          VStack(alignment:.leading,spacing:4) { title; value }
        }
        if !row.note.isEmpty { Text(verbatim:row.note).font(.callout).foregroundStyle(soft) }
        if let control = row.control {
          Text(verbatim:control.route).font(.caption.weight(.medium)).foregroundStyle(accent)
        }
      }.frame(maxWidth:.infinity,alignment:.leading).fixedSize(horizontal:false,vertical:true)
    }.padding(.vertical,6).textSelection(.enabled)
      .accessibilityElement(children:.ignore)
      .accessibilityLabel(Text(verbatim:row.title))
      .accessibilityValue(Text(verbatim:[review ? "Review" : "",row.value,row.note,row.control?.route ?? ""]
        .filter { !$0.isEmpty }.joined(separator:", ")))
  }

  private func bodyRows(_ section:Section) -> some View {
    VStack(alignment:.leading,spacing:8) {
      if !section.note.isEmpty {
        Text(verbatim:section.note).font(.callout).foregroundStyle(soft)
          .fixedSize(horizontal:false,vertical:true)
      }
      if section.rows.contains(where:{ $0.control != nil }) {
        Button("Open System Settings…",systemImage:"arrow.up.right.square",action:openSettings)
          .help("Open this Mac’s settings. Review the Privacy & Security categories below.")
          .accessibilityIdentifier("privacy.openSettings")
        if settingsError {
          Text("Open System Settings from the Apple menu, then choose Privacy & Security.")
            .foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
        }
      }
      if section.rows.isEmpty && section.note.isEmpty {
        Text("No readings for this section.").foregroundStyle(soft)
      }
      ForEach(section.rows.indices,id:\.self) { i in
        if i > 0 { Divider() }
        evidence(section.rows[i]).accessibilityFocused($reviewFocus,equals:i).id(i)
      }
    }.frame(maxWidth:.infinity,alignment:.leading)
  }

  private func sections(_ tool:Tool,current:Section) -> some View {
    let choice = Binding<String>(get:{ current.id },set:{
      page = $0
      jump = nil
      reviewFocus = nil
      settingsError = false
    })
    func move(_ step:Int) {
      if let next = tool.section(current.id,step:step) { choice.wrappedValue = next.id }
    }
    return Picker("Evidence",selection:choice) {
      ForEach(tool.sections) { part in Text(verbatim:part.title).tag(part.id) }
    }.pickerStyle(.segmented).labelsHidden().accessibilityIdentifier("privacy.section")
      .onKeyPress(keys:[.leftArrow,.rightArrow]) { key in
        guard tool.sections.count > 1, key.modifiers.isDisjoint(with:[.command,.option,.control,.shift])
        else { return .ignored }
        move(key.key == .rightArrow ? 1:-1)
        return .handled
      }
      .accessibilityAdjustableAction { move($0 == .increment ? 1:-1) }
  }

  private func show(_ item:AIPrivacyDisplay.Review) {
    settingsError = false
    reviewFocus = nil
    page = item.section
    jump = item
  }

  private func reviewHeading(_ title:String,symbol:String) -> some View {
    Label(title,systemImage:symbol).font(.callout.weight(.medium))
      .padding(.horizontal,10).frame(minHeight:44)
      .background(Color.primary.opacity(0.07),in:RoundedRectangle(cornerRadius:8))
      .contentShape(Rectangle())
  }

  @ViewBuilder private func reviewLinks(_ tool:Tool) -> some View {
    let reviews = tool.reviews
    if !display.historical, let first = reviews.first {
      if reviews.count == 1 {
        Button { show(first) } label: { reviewHeading("Show review",symbol:"scope") }
          .buttonStyle(DiagnosticHeadingStyle())
          .help("Go to " + first.label)
          .accessibilityHint("Jump to " + first.label)
          .accessibilityIdentifier("privacy.review")
      } else {
        Menu {
          ForEach(reviews) { item in
            Button(item.label) { show(item) }
          }
        } label: {
          reviewHeading("\(reviews.count) to review",symbol:"chevron.down")
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
          .accessibilityIdentifier("privacy.reviews")
      }
    }
  }

  private func details(_ tool:Tool) -> some View {
    let current = tool.section(page)
    return VStack(alignment:.leading,spacing:12) {
      HStack(spacing:12) {
        AIAppMark(id:tool.id,size:40)
        VStack(alignment:.leading,spacing:3) {
          HStack(alignment:.firstTextBaseline,spacing:8) {
            Text(verbatim:tool.name).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if let version = tool.version { Text(verbatim:version).font(.callout).foregroundStyle(soft) }
          }
          let context = [tool.status,tool.summary].filter { !$0.isEmpty }
          if !context.isEmpty {
            Text(verbatim:context.joined(separator:" · ")).font(.callout)
              .foregroundStyle(tool.state == "review" ? .orange:soft)
          }
        }.fixedSize(horizontal:false,vertical:true)
        Spacer(minLength:0)
        if tool.active == true {
          Label("Active at capture",systemImage:"waveform.path.ecg")
            .font(.callout.weight(.medium)).foregroundStyle(accent).fixedSize()
        }
      }
      ScrollViewReader { scroll in
        if let current {
          HStack(spacing:8) {
            sections(tool,current:current)
            Spacer(minLength:0)
            reviewLinks(tool)
          }
        }
        ScrollView {
          VStack(alignment:.leading,spacing:10) {
            if let current { bodyRows(current) }
            else { Text("No detailed readings for this app.").foregroundStyle(soft) }
            if !display.note.isEmpty && display.note != current?.note {
              Divider()
              Text(verbatim:display.note).font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
            }
          }.padding(.trailing,5).frame(maxWidth:.infinity,alignment:.leading)
        }.id(tool.id + "/" + (current?.id ?? ""))
          .task(id:jump) {
            guard let item = jump, item.section == current?.id else { return }
            // A target on another tab needs the replacement scroll view.
            await Task.yield()
            guard !Task.isCancelled, jump == item else { return }
            jump = nil
            guard !display.historical, tool.reviews.contains(item) else { return }
            scroll.scrollTo(item.index,anchor:.top)
            reviewFocus = item.index
          }
      }
    }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).modifier(Panel())
  }

  @ViewBuilder private var applications:some View {
    if let tool = display.tools.first(where:{ $0.id == selected }) ?? display.tools.first {
      GeometryReader { space in
        if space.size.width >= 760 && space.size.height >= 365 {
          HStack(alignment:.top,spacing:14) {
            appList(tool).frame(width:min(258,max(210,space.size.width*0.245)))
            details(tool)
          }
        } else {
          VStack(alignment:.leading,spacing:12) {
            appPicker(tool)
            details(tool)
          }
        }
      }
    } else {
      ContentUnavailableView("No app details available",systemImage:"app.dashed",
        description:Text(verbatim:[display.summary,display.note].filter { !$0.isEmpty }.joined(separator:" ")))
    }
  }

  private var pages:some View {
    Picker("Security & Privacy section",selection:$surface) {
      Text("Apps").tag(Surface.apps)
      Text("Changes").tag(Surface.changes)
      Text("Coverage").tag(Surface.coverage)
    }.pickerStyle(.segmented).labelsHidden().fixedSize().accessibilityIdentifier("security.sections")
  }

  private var watchExplanation:String {
    if !watching { return "Turn on Watch changes to compare snapshots while this page is open. Leaving the page or switching computers clears the comparison." }
    return managed
      ? "Comparing saved reports every 30 seconds. Use Recheck to request a new observation."
      : "Comparing local snapshots every 30 seconds. Activity between snapshots can be missed."
  }

  private var status:some View {
    let comparing = watching && surface != .coverage
    let summary = comparing ? display.monitorSummary : display.summary
    return Text(verbatim:summary).font(.callout.weight(.medium))
      .foregroundStyle(comparing ? accent:soft).fixedSize(horizontal:false,vertical:true)
  }

  private func reportPanel(_ title:String,_ note:String,_ rows:[AIPrivacyDisplay.Reading],coverage:Bool) -> some View {
    ScrollView {
      VStack(alignment:.leading,spacing:9) {
        Text(verbatim:title).font(.headline).accessibilityAddTraits(.isHeader)
        if !coverage {
          Label(watchExplanation,systemImage:watching ? "clock.arrow.circlepath":"clock")
            .foregroundStyle(soft).font(.callout)
        }
        if !note.isEmpty { Text(verbatim:note).font(.callout).foregroundStyle(soft) }
        ForEach(rows.indices,id:\.self) { index in
          Divider()
          evidence(rows[index],showIndicator:!coverage)
        }
      }.frame(maxWidth:.infinity,alignment:.leading).padding(.trailing,5)
    }.frame(maxWidth:.infinity,maxHeight:.infinity).modifier(Panel())
  }

  var body:some View {
    VStack(alignment:.leading,spacing:12) {
      ViewThatFits(in:.horizontal) {
        HStack(spacing:14) { pages; Spacer(minLength:0); status.fixedSize() }
        VStack(alignment:.leading,spacing:8) { pages; status }
      }
      switch surface {
      case .apps: applications
      case .coverage:
        let note = display.coverage.isEmpty ? "This report contains no monitoring coverage evidence." :
          display.coverageSummary + " Sensor ages are relative to the report time."
        reportPanel("Monitoring coverage",note,display.coverage,coverage:true)
          .accessibilityIdentifier("privacy.monitoringCoverage")
      case .changes:
        let monitor = watching ? display.monitor:nil
        let note = monitor?.note ?? (watching ? "No comparison is available from this report." : "")
        reportPanel(monitor?.title ?? "Snapshot changes",note,monitor?.rows ?? [],coverage:false)
          .accessibilityIdentifier("security.changes")
      }
    }
    .onChange(of:display.tools.map(\.id),initial:true) { _,ids in
      if !ids.contains(where:{ $0 == selected }) { choose(ids.first) }
    }
  }
}
#endif
