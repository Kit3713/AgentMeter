#if os(macOS) && !SWIFT_PACKAGE
import SwiftUI

/// A tiny allowlist also makes it possible to exercise the complete layout
/// lifecycle in memory. Never snapshot an entire UserDefaults domain.
protocol GlanceLayoutPreferences {
  func object(forKey key:String) -> Any?
  func set(_ value:Any?,forKey key:String)
  func removeObject(forKey key:String)
}
extension UserDefaults:GlanceLayoutPreferences {}

/// Only viewer-side appearance and the exact saved pin belong here. Layouts
/// cannot enable a panel, reveal session names, opt into notifications or
/// sharing, configure a monitor URL, or turn off presentation mode.
struct GlanceLayout:Identifiable,Codable {
  static let key = "glanceLayouts.v1"
  static let selectedKey = "glanceLayoutID"
  static let presentationKey = "glancePresentation"
  static let limit = 8
  static let applied = Notification.Name("AgentMeter.glanceLayoutApplied")
  let id:String
  let name:String
  private let values:Snapshot

  // These IDs are stable even if a label changes. Their positions correspond
  // to the legacy one-based slots. Index zero is explicitly the disabled slot.
  static let metrics = ["off","tokens.today","tokens.minute","agents.busy","ai.cpu","ai.memory",
    "ai.writes","ai.reads","cache.hit","tokens.output","tokens.excludingReads","gpu.ai","tokens.hour",
    "gpu.runtime","agents.estimated","api.estimate","agents.jobs","agents.children","agents.recent",
    "ai.processes","quota.codex","quota.claude","quota.agGemini","quota.agClaude","gpu.system",
    "cache.writes","tokens.reasoning","tokens.input","cache.reads","tokens.fiveHours"]
  private static let counts = ["bar":2,"widget":4,"dashboard":4]
  private static let choices:[String:Set<Int>] = [
    "accentIndex":Set(0...4),"panelLayout":Set(0...2),"panelTheme":Set(0...2),"panelOpacity":Set(60...100),
    "menuIcon":Set(0...4),"quotaPalette":Set(0...5),"menuWindow":[0,300,10080],
    "ringCount":Set(1...5),"dockMetric":Set(0...3)
  ]
  private static let switches:Set<String> = ["denseCards","hideTraffic","hideCPU","panelFloat","panelReport",
    "panelAgents","panelUsage","panelMachines","panelSavings","rings","menuPercent","menuCaption",
    "menuCompact","hidePanelForecast","hidePanelQuotaValues"]
  private static var supportedKeys:[String] {
    sources.indices.compactMap { (0...4).contains(sources[$0].kind) ? keys[$0]:nil }
  }

  private struct Snapshot:Codable,Equatable {
    let target:String,preset:String
    let styles:[String:Int]
    let visible:[String:Bool]
    let slots:[String:[String]]
    let hidden:[String:Bool]
    let spot:PanelSpot?

    init(_ prefs:GlanceLayoutPreferences) {
      target = prefs.object(forKey:"glanceTarget") as? String ?? "@local"
      preset = prefs.object(forKey:"glancePreset") as? String ?? "attention"
      var numbers = [String:Int]()
      for (key,options) in choices {
        if let n = prefs.object(forKey:key) as? Int,options.contains(n) { numbers[key] = n }
      }
      styles = numbers
      var flags = [String:Bool]()
      for key in switches {
        if let flag = prefs.object(forKey:key) as? Bool { flags[key] = flag }
      }
      visible = flags
      var selected = [String:[String]]()
      for (surface,count) in counts {
        selected[surface] = (0..<count).map { index in
          let n = prefs.object(forKey:surface+"Slot"+String(index)) as? Int ?? 0
          return metrics.indices.contains(n) ? metrics[n]:"off"
        }
      }
      slots = selected
      hidden = Dictionary(supportedKeys.map {
        ($0,prefs.object(forKey:"hideRing."+$0) as? Bool ?? false)
      },uniquingKeysWith:{ first,_ in first })
      spot = (prefs.object(forKey:PanelSpot.key) as? Data).flatMap { try? JSONDecoder().decode(PanelSpot.self,from:$0) }
    }
    var valid:Bool {
      let pin = MacPin(target,preset:preset)
      guard pin.arguments != nil,pin.preset == preset,hidden.count <= 96,
            Set(visible.keys).isSubset(of:switches),slots.count == counts.count,
            styles.allSatisfy({ choices[$0.key]?.contains($0.value) == true }) else { return false }
      for (surface,count) in counts {
        guard let values = slots[surface],values.count == count,values.allSatisfy(metrics.contains) else { return false }
      }
      if let spot {
        guard !spot.display.isEmpty,spot.display.utf8.count <= 64,abs(spot.right) <= 1_000_000,
              abs(spot.down) <= 1_000_000 else { return false }
      }
      return true
    }
    func restore(_ prefs:GlanceLayoutPreferences) {
      func write<T:Equatable>(_ key:String,_ value:T?) {
        if let value {
          if prefs.object(forKey:key) as? T != value { prefs.set(value,forKey:key) }
        } else if prefs.object(forKey:key) != nil { prefs.removeObject(forKey:key) }
      }
      write("glanceTarget",target)
      write("glancePreset",preset)
      for key in choices.keys { write(key,styles[key]) }
      for key in switches { write(key,visible[key]) }
      for (surface,count) in counts {
        guard let names = slots[surface] else { continue }
        for i in 0..<count { write(surface+"Slot"+String(i),metrics.firstIndex(of:names[i])) }
      }
      for key in supportedKeys {
        if let concealed = hidden[key] { write("hideRing."+key,concealed) }
      }
      write(PanelSpot.key,spot.flatMap { try? JSONEncoder().encode($0) })
    }
  }

  enum Failure:LocalizedError {
    case invalidName,duplicate,limit,unavailable
    var errorDescription:String? {
      switch self {
      case .invalidName: return "Choose a name between 1 and 32 characters."
      case .duplicate: return "That layout name is already in use."
      case .limit: return "Keep up to eight layouts. Update or delete one to make room."
      case .unavailable: return "Check the pinned computer and layout settings before saving."
      }
    }
  }
  static func concealed(_ prefs:GlanceLayoutPreferences) -> Bool {
    prefs.object(forKey:presentationKey) as? Bool == true
  }
  private static func clean(_ raw:String) -> String? {
    let name = raw.trimmingCharacters(in:.whitespacesAndNewlines)
    guard !name.isEmpty,name.count <= 32,name.utf8.count <= 128,
          name.rangeOfCharacter(from:.controlCharacters) == nil,
          name.rangeOfCharacter(from:.newlines) == nil else { return nil }
    return name
  }

  private static func read(_ prefs:GlanceLayoutPreferences) throws -> [Self] {
    guard let stored = prefs.object(forKey:key) else { return [] }
    guard let data = stored as? Data,data.count <= 65_536,
          let rows = try? JSONDecoder().decode([Self].self,from:data),rows.count <= limit,
          Set(rows.map(\.id)).count == rows.count,
          Set(rows.map { $0.name.lowercased() }).count == rows.count,
          rows.allSatisfy({ UUID(uuidString:$0.id) != nil && clean($0.name) == $0.name && $0.values.valid })
    else { throw Failure.unavailable }
    return rows
  }

  static func all(_ prefs:GlanceLayoutPreferences) -> [Self] {
    guard !concealed(prefs) else { return [] }
    return (try? read(prefs)) ?? []
  }
  static func activeID(_ prefs:GlanceLayoutPreferences) -> String? {
    guard let id = prefs.object(forKey:selectedKey) as? String else { return nil }
    return all(prefs).contains { $0.id == id } ? id:nil
  }
  func modified(in prefs:GlanceLayoutPreferences) -> Bool { values != Snapshot(prefs) }

  @discardableResult static func save(_ name:String,in prefs:GlanceLayoutPreferences,replacing id:String? = nil) throws -> String {
    guard !concealed(prefs) else { throw Failure.unavailable }
    guard let name = clean(name) else { throw Failure.invalidName }
    var saved = try read(prefs)
    if saved.contains(where:{ $0.id != id && $0.name.lowercased() == name.lowercased() }) { throw Failure.duplicate }
    let value = Self(id:id ?? UUID().uuidString,name:name,values:Snapshot(prefs))
    guard value.values.valid else { throw Failure.unavailable }
    if let id {
      guard let i = saved.firstIndex(where:{ $0.id == id }) else { throw Failure.unavailable }
      saved[i] = value
    } else {
      guard saved.count < limit else { throw Failure.limit }
      saved.append(value)
    }
    let data = try JSONEncoder().encode(saved)
    guard data.count <= 65_536 else { throw Failure.unavailable }
    prefs.set(data,forKey:key)
    prefs.set(value.id,forKey:selectedKey)
    return value.id
  }
  @discardableResult static func apply(_ id:String,in prefs:GlanceLayoutPreferences) -> Bool {
    guard let row = all(prefs).first(where:{ $0.id == id }) else { return false }
    row.values.restore(prefs)
    prefs.set(id,forKey:selectedKey)
    if let domain = prefs as? UserDefaults { NotificationCenter.default.post(name:applied,object:domain) }
    return true
  }
  static func delete(_ id:String,in prefs:GlanceLayoutPreferences) throws {
    guard !concealed(prefs) else { throw Failure.unavailable }
    var rows = try read(prefs)
    guard let i = rows.firstIndex(where:{ $0.id == id }) else { throw Failure.unavailable }
    rows.remove(at:i)
    let data = try JSONEncoder().encode(rows)
    prefs.set(data,forKey:key)
    if prefs.object(forKey:selectedKey) as? String == id { prefs.removeObject(forKey:selectedKey) }
  }
}

struct GlanceLayoutMenu:View {
  @ObservedObject var feed:MacGlanceFeed
  @AppStorage(GlanceLayout.key) private var data = Data()
  @AppStorage(GlanceLayout.selectedKey) private var active = ""
  @AppStorage(GlanceLayout.presentationKey) private var concealed = false
  var body:some View {
    if !concealed,!data.isEmpty {
      let rows = GlanceLayout.all(UserDefaults.standard)
      if !rows.isEmpty {
        Menu {
          ForEach(rows) { row in
            Button {
              if GlanceLayout.apply(row.id,in:UserDefaults.standard) { feed.preferences() }
            } label: {
              if row.id == active { Label(row.name,systemImage:"checkmark") }
              else { Text(verbatim:row.name) }
            }
          }
        } label: {
          Label("Switch saved layout",systemImage:"rectangle.3.group")
        }.accessibilityIdentifier("glance.layout.switch").help("Switch saved layout")
      }
    }
  }
}

struct GlanceLayoutControls:View {
  @ObservedObject var store:Store
  @AppStorage(GlanceLayout.key) private var data = Data()
  @AppStorage(GlanceLayout.selectedKey) private var active = ""
  @AppStorage(GlanceLayout.presentationKey) private var concealed = false
  @State private var name = ""
  @State private var message = ""
  @State private var action:Action?
  @FocusState private var naming:Bool
  private enum Action:Equatable { case create,update(String),delete(String) }

  private func begin(_ mode:Action?,name:String = "") {
    self.name = name
    action = mode
    message = ""
    naming = mode != nil
  }
  private func change() {
    do {
      switch action {
      case .create: try GlanceLayout.save(name,in:store.settings)
      case let .update(id): try GlanceLayout.save(name,in:store.settings,replacing:id)
      case let .delete(id): try GlanceLayout.delete(id,in:store.settings)
      case nil: return
      }
      begin(nil)
    } catch { message = error.localizedDescription }
  }

  @ViewBuilder private func editor(_ mode:Action) -> some View {
    if case .delete = mode {
      HStack {
        Text(verbatim:"Delete “" + name + "”? Current settings stay in place.").fixedSize(horizontal:false,vertical:true)
        Spacer()
        Button("Cancel") { begin(nil) }
        Button("Delete",role:.destructive,action:change)
      }
    } else {
      HStack {
        TextField("Layout name",text:$name).focused($naming).onSubmit(change)
          .textFieldStyle(.roundedBorder).accessibilityLabel("Layout name")
        Button("Cancel") { begin(nil) }
        Button("Save",action:change).buttonStyle(.borderedProminent)
      }
      if mode != .create {
        Text("Saving replaces this layout with your current choices.").font(.caption).foregroundStyle(soft)
      }
    }
    if !message.isEmpty { Text(verbatim:message).font(.caption).foregroundStyle(.orange) }
  }

  var body:some View {
    VStack(alignment:.leading,spacing:9) {
      Toggle(isOn:$concealed) {
        Label("Presentation mode",systemImage:"eye.slash")
      }.accessibilityIdentifier("glance.presentation")
        .onChange(of:concealed) { _,_ in begin(nil); store.exterior?.preferences() }
      Text("Hide readings in the menu bar, quick view, desktop panel and Dock. The dashboard stays visible. Security alerts keep their own settings.")
        .font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
      if !concealed {
        let rows = data.isEmpty ? []:GlanceLayout.all(store.settings)
        let selected = rows.first { $0.id == active }
        HStack {
          Label("Saved layouts",systemImage:"rectangle.3.group").font(.headline)
          Text("\(rows.count) / \(GlanceLayout.limit)").font(.caption).foregroundStyle(soft)
          Spacer()
          if action == nil {
            Button("Save as…") { begin(.create) }.disabled(rows.count >= GlanceLayout.limit)
          }
        }
        if let action {
          editor(action)
        } else if !rows.isEmpty {
          HStack {
            Menu {
              ForEach(rows) { row in
                Button(row.name) { GlanceLayout.apply(row.id,in:store.settings) }
              }
            } label: {
              Text(verbatim:selected?.name ?? "Choose a layout").lineLimit(1).truncationMode(.tail)
            }.accessibilityLabel("Switch saved layout")
            if let selected {
              Button("Update layout…") { begin(.update(selected.id),name:selected.name) }
              Button("Delete…") { begin(.delete(selected.id),name:selected.name) }
            }
          }
          if let selected,selected.modified(in:store.settings) {
            HStack {
              Text("Unsaved appearance changes").font(.caption).foregroundStyle(soft)
              Button("Revert") { GlanceLayout.apply(selected.id,in:store.settings) }
            }
          }
        }
        Text("Switch between pins, presets, menu options, dashboard tiles, panel styles and saved display positions. Layouts stay on this Mac. Privacy, sharing and notification choices stay separate.")
          .font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
      }
    }.onReceive(NotificationCenter.default.publisher(for:GlanceLayout.applied)) { _ in
      begin(nil)
      store.objectWillChange.send()
      store.exterior?.preferences()
    }
  }
}
#endif
