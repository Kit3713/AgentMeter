import SwiftUI

enum WorkspaceTool: Int, CaseIterable {
  case analytics, execution, incidents, lab, finance, management

  var title: String {
    switch self {
    case .analytics: return "Analytics"
    case .execution: return "Execution tree"
    case .incidents: return "Incidents"
    case .lab: return "Model lab"
    case .finance: return "Costs"
    case .management: return "Management"
    }
  }
  var symbol: String {
    switch self {
    case .analytics: return "chart.bar.xaxis"
    case .execution: return "point.3.connected.trianglepath.dotted"
    case .incidents: return "exclamationmark.triangle"
    case .lab: return "waveform.path.ecg"
    case .finance: return "dollarsign.circle"
    case .management: return "slider.horizontal.3"
    }
  }
}

/// Only the selected tool is mounted. Hidden panes never poll an archive.
struct OperationsView: View {
  @Binding var selection: WorkspaceTool
  let collector: Collector?
  let lab: LabSession
  private var picker: some View {
    Picker("Workspace section",selection:$selection) {
      ForEach(WorkspaceTool.allCases,id:\.self) { tool in
        Text(tool.title).tag(tool)
      }
    }.labelsHidden()
  }
  var body: some View {
    VStack(alignment:.leading,spacing:12) {
      ViewThatFits(in:.horizontal) {
        picker.pickerStyle(.segmented).fixedSize(horizontal:true, vertical:false)
        picker.pickerStyle(.menu).frame(maxWidth:245)
      }
      Group {
        switch selection {
        case .analytics: AnalyticsView(collector:collector)
        case .execution: ExecutionView()
        case .incidents: IncidentsView()
        case .lab: LabView(session:lab)
        case .finance: FinanceView()
        case .management: FleetControlView()
        }
      }
      .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
    }
  }
}
