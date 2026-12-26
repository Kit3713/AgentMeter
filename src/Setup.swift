import AppKit
import SwiftUI

struct Setup: View {
  @ObservedObject var store: Store
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Data sources").font(.title.bold())
      Text(
        "Grok appears when its sessions folder is detected. Each additional enabled account gets its own card after Save and reopen."
      ).foregroundStyle(.secondary)
      ScrollView {
        VStack(spacing: 10) {
          ConnectionGuide(m:store.data?.meter)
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
                if src.kind<2 { Text(src.key).font(.caption.monospaced()).textSelection(.enabled) }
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
              if i>=5,src.kind==1,let original {
                Button("Connect limits") { store.note=connectClaude(original) }
              }
              if src.kind<2 {
                Button(src.fleetID==nil ? "Link account…" : "Linked · "+String((src.fleetID ?? "").prefix(6))) {
                  link(i)
                }.help("Use the same private link code on each machine sharing this subscription.")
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
          Text("Cloud / other • usage JSONL").tag(5)
        }.frame(width: 285)
        Button("Choose folder…") { pick() }
      }
      Text(
        "Choose Cloud / other for DeepSeek, Qwen, Gemini or compatible API responses saved as JSONL. Use one dedicated folder per account. Only add each feed once."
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
  func link(_ i:Int) {
    let alert=NSAlert()
    alert.messageText="Link "+store.draft[i].label+" across machines"
    alert.informativeText="Copy this code to the same subscription on other machines. Only the code is shared in detailed fleet reports. Leave blank to unlink. Save and reopen to apply."
    let input=NSTextField(frame:NSRect(x:0,y:0,width:260,height:26))
    input.stringValue=store.draft[i].fleetID ?? Source.newLink()
    alert.accessoryView=input
    alert.addButton(withTitle:"Apply")
    alert.addButton(withTitle:"Cancel")
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    let value=input.stringValue.lowercased().trimmingCharacters(in:.whitespaces)
    guard value.isEmpty || (Source.validLink(value) && !store.draft.indices.contains(where:{ $0 != i && store.draft[$0].fleetID==value })) else {
      store.note="Use a unique 16-digit hexadecimal link code."; return
    }
    store.draft[i].fleetID=value.isEmpty ? nil : value
  }
  func pick() {
    let name = store.label.trimmingCharacters(in: .whitespacesAndNewlines)
    guard name.range(of: "^[A-Za-z0-9 ._-]{1,32}$", options: .regularExpression) != nil,
      !store.draft.contains(where: { $0.label.lowercased()==name.lowercased() || $0.key==name.uppercased() }),
      !["claude","gemini"].contains(name.lowercased()),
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
    if (store.sourceKind==1 && url.lastPathComponent != "projects") || (store.sourceKind==0 && url.lastPathComponent != "sessions") {
      store.note="Choose the Claude projects folder or Codex sessions folder for this login."; return
    }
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
    let key = Source.newKey()
    store.draft.append(
      Source(label: name, key: key, kind: store.sourceKind, path: url.path, enabled: true))
    store.label = ""
    store.note = ""
  }
  func save() {
    do {
      try ensureSupport()
      let fd=open(support.appendingPathComponent("sources.lock").path,O_CREAT|O_RDWR|O_NOFOLLOW,0o600)
      guard fd>=0 else { throw CocoaError(.fileWriteUnknown) }
      defer { _=close(fd) }
      guard lockf(fd,F_TLOCK,0)==0 else { store.note="Account settings busy. Try again."; return }
      if fm.fileExists(atPath:Source.file.path) {
        guard (try? Source.file.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink)==false,
          let original=try? JSONDecoder().decode([Source].self,from:Data(contentsOf:Source.file)),original==sources else {
          store.note="Account list changed or unreadable. Reopen AgentMeter first."; return
        }
      }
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

struct ConnectionGuide: View {
  let m: Meter?
  var body: some View {
    VStack(alignment:.leading,spacing:9) {
      Text("Connect subscription limits").font(.headline)
      Text("Sign in once in Terminal with the same accounts you use in the apps. AgentMeter checks limits automatically. Local token logs work separately.")
        .font(.callout).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
      row(1,"Claude Code","claude","claude auth login --claudeai","Choose your subscription, not API billing.")
      row(0,"Codex","codex","codex login","Use your ChatGPT account.")
      row(2,"Antigravity","agy","agy","Sign in, then check /usage for both pools.")
      Text("A checkmark means a fresh quota was received. A plan name in the 5h slot means the weekly limit applies without a five-hour cap. A dash means unknown.")
        .font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
    }.modifier(Panel())
  }
  func row(_ i:Int,_ name:String,_ tool:String,_ command:String,_ hint:String) -> some View {
    let fresh = m?.tightest(i) != nil || (i == 2 && m?.tightest(3) != nil)
    let installed = PlanProbe.executable(tool) != nil
    return HStack(spacing:8) {
      Brand(index:i)
      Text(name).frame(width:94,alignment:.leading)
      if fresh {
        Label("Connected",systemImage:"checkmark.circle.fill").foregroundStyle(accent)
        Spacer()
        if let m, let plan = m.noFiveHourCap(i,at:m.updated) {
          Text(plan + " · Unlimited 5h").foregroundStyle(soft)
        }
      } else {
        Text(installed ? command : "Install " + tool + " CLI").font(.system(.callout,design:.monospaced)).textSelection(.enabled)
        Spacer()
        Text(hint).foregroundStyle(soft).font(.caption)
        if installed {
          Button("Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command,forType:.string)
          }.help("Copy the sign-in command for " + name)
        }
      }
    }.font(.callout)
  }
}
