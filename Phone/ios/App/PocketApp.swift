import SwiftUI

@main struct PocketApp: App {
  var body: some Scene { WindowGroup { RootView().preferredColorScheme(.dark).tint(.mint) } }
}

struct RootView: View {
  @StateObject private var monitor = Monitor()
  @Environment(\.scenePhase) private var phase
  @State private var settings = false
  var body: some View {
    Group {
      if monitor.address.isEmpty && !monitor.demo { ConnectView(monitor: monitor) }
      else { MonitorView(monitor: monitor, settings: $settings) }
    }
    .background(Color.page.ignoresSafeArea())
    .task(id: phase == .active ? monitor.address : "") {
      guard phase == .active, !monitor.address.isEmpty else { return }
      while !Task.isCancelled {
        await monitor.refresh()
        try? await Task.sleep(for: .seconds(10))
      }
    }
    .sheet(isPresented: $settings) { SettingsView(monitor: monitor) }
  }
}

struct ConnectView: View {
  @ObservedObject var monitor: Monitor
  @State private var typed = ""
  @State private var problem: String?
  @State private var busy = false
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Image(systemName: "gauge.with.dots.needle.67percent").font(.system(size: 54)).foregroundStyle(Color.mint).accessibilityHidden(true)
        Text("AI Pocket Monitor").font(.largeTitle.bold())
        Text("Paste the private HTTPS address from your aggregator, including the phone path. Connect to your LAN or VPN first.").foregroundStyle(Color.soft)
        TextField("monitor.example.ts.net", text: $typed)
          .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).submitLabel(.go)
          .padding(14).background(Color.card, in: RoundedRectangle(cornerRadius: 12)).onSubmit(connect).accessibilityIdentifier("address")
        if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Color.amber) }
        Button(action: connect) {
          Group { if busy { ProgressView() } else { Text("Connect").bold() } }.frame(maxWidth: .infinity, minHeight: 32)
        }.buttonStyle(.borderedProminent).foregroundStyle(Color.page).disabled(busy || typed.isEmpty)
        Button("Explore a sample fleet") { monitor.preview() }
          .frame(maxWidth: .infinity, minHeight: 44).disabled(busy)
      }.padding(24).frame(maxWidth: 520).frame(maxWidth: .infinity)
    }
  }
  private func connect() {
    guard !busy else { return }
    busy = true
    Task { problem = await monitor.connect(typed); busy = false }
  }
}

struct SettingsView: View {
  @ObservedObject var monitor: Monitor
  @AppStorage("titles", store: Store.defaults) private var titles = true
  @Environment(\.dismiss) private var dismiss
  @State private var asking = false
  var body: some View {
    NavigationStack {
      Form {
        Section("Monitor address") { Text(URL(string:monitor.address)?.host ?? "Private address").font(.callout) }
        Section { Toggle("Show agent titles", isOn: $titles) }
        Section {
          Button("Change address or erase saved data", role: .destructive) { asking = true }
        } footer: { Text("This app only reads. It talks to your own monitor and to nothing else.") }
      }
      .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
      .confirmationDialog("Erase the address and the saved readings from this phone?", isPresented: $asking, titleVisibility: .visible) {
        Button("Erase", role: .destructive) { monitor.erase(); dismiss() }
      }
    }
  }
}
