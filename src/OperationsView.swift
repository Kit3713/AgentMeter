import SwiftUI

/// Page numbers are stored in existing preferences and used by inspection
/// links. Navigation order is independent of those identifiers.
enum DashboardPage: Int, CaseIterable, Identifiable {
  case history = 0, performance = 1, agents = 2, quotas = 3, diagnostics = 4
  case liveIO = 5, settings = 6, local = 7, machines = 8, analytics = 9
  case storage = 10, execution = 11, costs = 12, lab = 13, management = 14, incidents = 15
  case security = 16

  var id: Int { rawValue }
  var title: String {
    switch self {
    case .agents: return "Agents"
    case .execution: return "Execution tree"
    case .history: return "History"
    case .analytics: return "Analytics"
    case .quotas: return "Quotas"
    case .costs: return "Costs"
    case .performance: return "Performance"
    case .storage, .local, .diagnostics: return "Overview"
    case .liveIO: return "Live I/O"
    case .lab: return "Model lab"
    case .machines: return "Machines"
    case .management: return "Management"
    case .incidents: return "Incidents"
    case .security: return DashboardArea.security.title
    case .settings: return "Settings"
    }
  }
  var area: DashboardArea {
    switch self {
    case .agents, .execution: return .activity
    case .history, .analytics, .quotas, .costs: return .usage
    case .performance: return .performance
    case .storage, .liveIO: return .storage
    case .local, .lab: return .local
    case .machines, .management: return .fleet
    case .diagnostics, .incidents: return .diagnostics
    case .security: return .security
    case .settings: return .settings
    }
  }
  var menuTitle: String { area.pages.count == 1 ? title : area.title + " · " + title }
  static var launchPages: [Self] { DashboardArea.primary.flatMap(\.pages) }
  static func launch(_ value: Int) -> Self {
    guard let page = Self(rawValue:value), page != .settings else { return .agents }
    return page
  }
  func adjacent(_ direction:Int) -> DashboardPage {
    let all = area.pages
    guard let index = all.firstIndex(of:self) else { return self }
    return all[(index + all.count + direction % all.count) % all.count]
  }
}

enum DashboardArea: String, CaseIterable, Identifiable {
  case activity = "Activity", usage = "Usage", performance = "Performance", storage = "Storage"
  case local = "Local AI", fleet = "Fleet", diagnostics = "Diagnostics"
  case security = "Security & Privacy", settings = "Settings"
  static let primary = Self.allCases.filter { $0 != .settings }
  var id: String { rawValue }
  var title: String { rawValue }
  var pages: [DashboardPage] {
    switch self {
    case .activity: return [.agents,.execution]
    case .usage: return [.history,.analytics,.quotas,.costs]
    case .performance: return [.performance]
    case .storage: return [.storage,.liveIO]
    case .local: return [.local,.lab]
    case .fleet: return [.machines,.management]
    case .diagnostics: return [.diagnostics,.incidents]
    case .security: return [.security]
    case .settings: return [.settings]
    }
  }
  var symbol: String {
    switch self {
    case .activity: return "waveform.path.ecg"
    case .usage: return "chart.bar"
    case .performance: return "cpu"
    case .storage: return "internaldrive"
    case .local: return "desktopcomputer"
    case .fleet: return "network"
    case .diagnostics: return "stethoscope"
    case .security: return "lock.shield"
    case .settings: return "gearshape"
    }
  }
}

extension Store {
  var page: DashboardPage { DashboardPage(rawValue:tab) ?? .agents }
  func navigate(_ page: DashboardPage) { show(page.rawValue) }
  func cycleSection(_ direction: Int) {
    guard inspector == nil, page.area.pages.count > 1 else { return }
    if page.area == .diagnostics {
      openDiagnostics(diagnosticsSection.adjacent(direction))
      return
    }
    navigate(page.adjacent(direction))
  }
}

/// Only the visible section is mounted. Leaving an archive-backed section
/// cancels its view tasks and never creates another collector.
struct OperationsView: View {
  @ObservedObject var store: Store
  let data: ViewData
  @ViewBuilder var body: some View {
    switch store.page {
    case .agents: SessionView(store:store,d:data)
    case .execution: ExecutionView()
    case .history: HistoryView(store:store)
    case .analytics: AnalyticsView(collector:store.retentionCollector)
    case .quotas: QuotaWorkspace(store:store,d:data)
    case .costs: FinanceView(meter:data.meter)
    case .performance: SystemView(store:store,d:store.frozen ?? data,disk:false)
    case .storage: StorageView()
    case .liveIO: SystemView(store:store,d:store.frozen ?? data,disk:true)
    case .local: LocalView(store:store,d:data)
    case .lab: LabView(session:store.labSession)
    case .machines, .management: DashboardFleetView(store:store)
    case .diagnostics,.security:
      if let target = DeveloperCheckTarget(store) { DiagnosticsWorkspace(store:store,target:target).id(target) }
    case .incidents: IncidentsView()
    case .settings: SettingsView(store:store)
    }
  }
}
