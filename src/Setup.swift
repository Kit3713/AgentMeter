import AppKit
import SwiftUI

struct Setup: View {
  @ObservedObject var store: Store
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Data sources").font(.title.bold())
      Text(
        "Choose local usage folders. No API keys required. If a folder is missing, use that service once and reopen AgentMeter."
      ).foregroundStyle(.secondary)
      ScrollView {
        VStack(spacing: 10) {
          ForEach(store.draft.indices, id: \.self) { i in
            let src = store.draft[i]
            let original = sources.firstIndex { $0.key == src.key && $0.path == src.path }
            let found = src.folders.contains { fm.isReadableFile(atPath: $0.path) }
            HStack {
              Toggle("", isOn: $store.draft[i].enabled).labelsHidden().toggleStyle(.switch)
                .accessibilityLabel("Track " + src.label)
              if let original { Brand(index: original) }
              VStack(alignment: .leading) {
                Text(src.label).bold()
                Text(src.path).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                  .truncationMode(.middle)
              }
              Spacer()
              if !found {
                Text("Folder missing").foregroundStyle(.secondary)
              } else if let i = original, let data = store.data, i < data.meter.week.count,
                data.meter.week[i].total > 0
              {
                Text(compact(data.meter.week[i].total) + " in 7d").foregroundStyle(.mint)
              } else {
                Text("Folder found").foregroundStyle(.secondary)
              }
              if i >= 5 { Button("Remove") { store.draft.remove(at: i) } }
            }.modifier(Panel())
          }
        }
      }
      HStack {
        Text("Automatic checks via signed-in CLIs").font(.headline)
        Spacer()
        Toggle("Claude Code", isOn:$store.setupClaude)
        Toggle("Codex", isOn:$store.setupCodex)
        Toggle("Antigravity",isOn:$store.setupPoll)
      }
      Text("Another account or service").font(.headline)
      HStack {
        TextField("Account label", text: $store.label).textFieldStyle(.roundedBorder)
        Picker("Format", selection: $store.sourceKind) {
          Text("Codex • sessions").tag(0)
          Text("Claude Code • projects").tag(1)
          Text("Antigravity • conversations").tag(2)
          Text("Grok • sessions").tag(4)
          Text("Local AI • usage JSONL").tag(6)
          Text("Other • AgentMeter JSONL").tag(5)
        }.frame(width: 285)
        Button("Choose folder…") { pick() }
      }
      Text(
        "Use a separate folder per account. Local AI accepts JSONL usage summaries. Avoid adding the same traffic twice."
      ).font(.callout).foregroundStyle(.secondary)
      if !store.note.isEmpty { Text(store.note).foregroundStyle(.orange) }
      HStack {
        Text("Enabled CLIs may contact their provider for limits. Token tracking works independently.").font(
          .caption
        ).foregroundStyle(.secondary)
        Spacer()
        if store.data != nil {
          Button("Cancel") { store.draft = sources; store.setup = false }
        } else {
          Button("Quit") { NSApp.terminate(nil) }
        }
        Button(store.draft == sources ? "Done" : "Save and reopen") { save() }
          .buttonStyle(.borderedProminent)
      }
    }.padding(24).frame(minWidth: 886, minHeight: 700).background(
      Color(red: 0.063, green: 0.076, blue: 0.105)
    ).preferredColorScheme(.dark)
  }
  func pick() {
    let name = store.label.trimmingCharacters(in: .whitespacesAndNewlines)
    guard name.range(of: "^[A-Za-z0-9 ._-]{1,32}$", options: .regularExpression) != nil,
      !store.draft.contains(where: { $0.label.lowercased() == name.lowercased() }),
      store.draft.count < 32
    else {
      store.note =
        "Use a unique account label of 1–32 letters, digits, spaces, dots, _ or -. Up to 32 sources."
      return
    }
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.showsHiddenFiles = true
    panel.message = "Select only this account’s usage log folder."
    guard panel.runModal() == .OK, let url = panel.url?.resolvingSymlinksInPath() else { return }
    let path = url.path + "/"
    guard url.pathComponents.count >= 4,
      !store.draft.contains(where: { item in
        let p = item.url.resolvingSymlinksInPath().path + "/"
        return p.hasPrefix(path) || path.hasPrefix(p)
      })
    else {
      store.note = "Use a dedicated folder that does not overlap another source."
      return
    }
    let key =
      "P"
      + String((6...100).first { n in !store.draft.contains { $0.key == "P" + String(n) } } ?? 100)
    store.draft.append(
      Source(label: name, key: key, kind: store.sourceKind, path: url.path, enabled: true))
    store.label = ""
    store.note = ""
  }
  func save() {
    do {
      try ensureSupport()
      try JSONEncoder().encode(store.draft).write(to: Source.file, options: .atomic)
      store.settings.set(store.setupClaude, forKey:"checkClaude")
      store.settings.set(store.setupCodex, forKey:"checkCodex")
      store.settings.set(store.setupPoll, forKey:"poll")
      if store.draft == sources {
        if store.data == nil { store.begin?() }
        store.setup = false
        return
      }
      let config = NSWorkspace.OpenConfiguration()
      config.createsNewApplicationInstance = true
      NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) {
        app, _ in
        DispatchQueue.main.async {
          if app != nil {
            NSApp.terminate(nil)
          } else {
            store.note = "Settings saved. Quit and reopen AgentMeter to apply them."
          }
        }
      }
    } catch { store.note = error.localizedDescription }
  }
}
