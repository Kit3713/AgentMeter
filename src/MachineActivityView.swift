#if os(macOS) && !SWIFT_PACKAGE
import SwiftUI

/// The shell owns installation selection, report range, access and refresh.
struct MachineActivityView: View {
  let report:ObjectMap
  @ObservedObject var model:FleetToolModel
  let open:(FleetToolAction) -> Void

  private var activeReport:ObjectMap? {
    guard model.saved == nil, model.busy.isEmpty, let current = model.snapshot,
          let evidence = current["fleet"] as? ObjectMap,
          evidence["machineID"] as? String == model.machineID, evidence["host"] as? String == model.host,
          (evidence["expiresAt"] as? Int ?? 0) > epoch(),
          current["tool"] as? String == model.selection.tool,
          report["tool"] as? String == model.selection.tool else { return nil }
    return current
  }

  private func focus(_ token:String) {
    guard FleetID.valid(token), let display = activeReport?["display"] as? ObjectMap,
          let panel = display["activity"] as? ObjectMap, let rows = panel["rows"] as? [ObjectMap],
          rows.contains(where:{ $0["selector"] as? String == token }) else { return }
    var next = model.selection
    switch next.tool {
    case "tree":
      next.filters["--root"] = token
      next.filters["--state"] = nil
      next.filters["--offset"] = nil
    case "agents": next.filters["--session"] = token
    case "impact live","disk live": next.filters["--pid"] = token
    default: return
    }
    if next != model.selection { model.select(next,drill:true) }
  }

  private func inspect(_ time:Int) {
    guard ["impact","disk"].contains(model.selection.tool),
          let rows = activeReport?["series"] as? [ObjectMap],
          rows.contains(where:{ $0["sampleEnd"] as? Int == time }) else { return }
    var next = FleetToolModel.initial(model.selection.tool)
    next.filters["--at"] = String(time)
    model.select(next,drill:true)
  }

  var body:some View {
    if let display = report["display"] as? ObjectMap, let panel = display["activity"] as? ObjectMap {
      MachineActivityContent(report:report,panel:panel,focus:model.saved == nil ? focus : nil,
                             inspect:model.saved == nil ? inspect : nil)
        .id(model.generation)
    } else {
      FleetToolTable(report:report,canManage:model.canManage,canRestore:false,open:open)
    }
  }
}

struct MachineSharedActivityView: View {
  let report:ObjectMap
  var body:some View {
    if let display = report["display"] as? ObjectMap, let panel = display["activity"] as? ObjectMap {
      MachineActivityContent(report:report,panel:panel,focus:nil,inspect:nil)
    } else {
      FleetToolTable(report:report,canManage:false,canRestore:false,open:{ _ in })
    }
  }
}

private struct MachineActivityLine: Identifiable {
  let id:Int
  let cells:[String]
  let depth:Int
  let note:String
  let selector:String?
  subscript(_ index:Int) -> String { cells.indices.contains(index) ? cells[index] : "—" }
}

/// Route Find to the visible field only, including on read-only reports.
final class MachineReportFind: ObservableObject {
  @Published var requested = false
  private(set) var host:DashboardMachine.ID?
  private(set) var page:DashboardPage?
  func attach(_ dashboard:Store) {
    host = dashboard.machines.active?.id
    page = dashboard.page
    dashboard.reportFind = self
  }
  func detach(_ dashboard:Store) {
    if dashboard.reportFind === self { dashboard.reportFind = nil }
  }
}

private struct MachineActivityContent:View {
  let report:ObjectMap
  let panel:ObjectMap
  let focus:((String) -> Void)?
  let inspect:((Int) -> Void)?
  @State private var direct = false
  @State private var search = ""
  @EnvironmentObject private var dashboard:Store
  @StateObject private var find = MachineReportFind()
  @FocusState private var searching:Bool
  @State private var selected:Int?
  @State private var sample:Int?
  private var columns:[String] { panel["columns"] as? [String] ?? [] }
  private var tool:String { panel["tool"] as? String ?? "" }
  private var items:[ObjectMap] { panel["rows"] as? [ObjectMap] ?? [] }
  private var metrics:[ObjectMap] { panel["metrics"] as? [ObjectMap] ?? [] }
  private var tableRows:[MachineActivityLine] {
    let find = search.trimmingCharacters(in:.whitespacesAndNewlines)
    return items.enumerated().compactMap { index,row in
      let branch = direct && row["direct"] != nil
      guard let cells = row[branch ? "direct" : "cells"] as? [String],
            find.isEmpty || cells.contains(where: { $0.localizedCaseInsensitiveContains(find) }) else { return nil }
      return MachineActivityLine(id:index,cells:cells,depth:min(8,max(0,row["depth"] as? Int ?? 0)),
        note:row[branch ? "directNote" : "note"] as? String ?? "",selector:row["selector"] as? String)
    }
  }

  // Only a live report may display recent shared history alongside it.
  // Historical charts always come from the requested interval.
  private var chartPanel:ObjectMap {
    if let own = panel["charts"] as? [ObjectMap], !own.isEmpty { return panel }
    guard ["agents","impact live","disk live"].contains(tool),
          let page = report["machinePage"] as? ObjectMap, let shared = page["activity"] as? ObjectMap,
          shared["tool"] as? String == tool, shared["historical"] as? Bool == false else { return [:] }
    return shared
  }

  private var tiles:some View {
    ForEach(metrics.indices,id:\.self) { index in
      let metric = metrics[index]
      Stat(metric["title"] as? String ?? "—",metric["value"] as? String ?? "—",metric["note"] as? String ?? "")
    }
  }

  private func chart(_ group:ObjectMap,index:Int) -> some View {
    let points = (group["points"] as? [ObjectMap] ?? []).compactMap { p -> (Int,Double)? in
      guard let t = p["time"] as? Int, let n = p["value"] as? NSNumber, n.doubleValue.isFinite,
            n.doubleValue >= 0, n.doubleValue < Double(Int.max) else { return nil }
      return (t,n.doubleValue)
    }
    return Plot(group["title"] as? String ?? "",index.isMultiple(of:2) ? accent : palette[3],
                points,group["style"] as? String ?? "n",bars:group["bars"] as? Bool == true,
                selected:sample,select:{ value in sample = sample == value ? nil : value })
      .frame(height:142)
  }

  @ViewBuilder private var charts:some View {
    let data = chartPanel
    if let series = data["charts"] as? [ObjectMap], !series.isEmpty {
      if let source = data["chartSource"] as? String { Text(source).font(.caption).foregroundStyle(soft) }
      LazyVGrid(columns:[GridItem(.adaptive(minimum:270),spacing:10)],spacing:10) {
        ForEach(series.indices,id:\.self) { i in chart(series[i],index:i) }
      }
      if let sample {
        let detail = series.map { group -> String in
          let points = group["points"] as? [ObjectMap] ?? []
          let value = points.first { $0["time"] as? Int == sample }?["text"] as? String
          return (group["title"] as? String ?? "") + " " + (value ?? "—")
        }
        HStack {
          Text(([dateAt(sample).formatted(date:.abbreviated,time:.standard)] + detail).joined(separator:" · "))
          Spacer()
          if let inspect, ["impact","disk"].contains(tool) {
            Button("Inspect last sample") { inspect(sample) }
              .help("Check the last saved sample in this bucket and the token records overlapping that sample.")
          }
          Button("Clear") { self.sample = nil }
        }.font(.caption.monospacedDigit()).foregroundStyle(soft)
      }
    }
  }

  private func title(_ row:MachineActivityLine) -> some View {
    Text(row[0]).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
      .padding(.leading,CGFloat(row.depth * 10)).help(row[0])
      .accessibilityLabel(row.depth > 0 ? row[0] + ", level " + String(row.depth+1) : row[0])
  }

  private func measurements(_ rows:[MachineActivityLine]) -> some View {
    Group {
      if #available(macOS 14.4, *) {
        Table(rows,selection:$selected) {
          TableColumn(columns.first ?? "Observation") { (row:MachineActivityLine) in title(row) }.width(min:145,ideal:220)
          TableColumnForEach(columns.indices.dropFirst(),id:\.self) { i in
            TableColumn(columns[i]) { (row:MachineActivityLine) in Text(row[i]) }.width(min:72,ideal:100)
          }
        }
      } else {
        // Earlier Sonoma releases have no variable-column table builder.
        Table(rows,selection:$selected) {
          TableColumn(columns.first ?? "Observation") { (row:MachineActivityLine) in title(row) }.width(min:145,ideal:220)
          TableColumn("Measurements") { (row:MachineActivityLine) in
            Text(columns.indices.dropFirst().map { columns[$0] + " " + row[$0] }.joined(separator:" · "))
              .fixedSize(horizontal:false,vertical:true)
          }
        }
      }
    }.monospacedDigit().frame(height:min(342,CGFloat(max(5,rows.count))*27 + 40))
      .accessibilityLabel(panel["title"] as? String ?? "Machine measurements")
  }

  private func inspector(_ entry:MachineActivityLine) -> some View {
    VStack(alignment:.leading,spacing:6) {
      HStack {
        Text(entry[0]).font(.headline)
        Spacer()
        if let focus, let key = entry.selector {
          Button(tool == "tree" ? "Focus branch" : tool == "agents" ? "Focus session" : "Focus process") {
            focus(key)
          }.controlSize(.small).help("Use this report’s masked reference as a filter on the selected machine.")
        }
      }
      Text(entry.note).font(.callout.monospacedDigit()).foregroundStyle(soft)
        .fixedSize(horizontal:false,vertical:true)
    }.frame(maxWidth:.infinity,alignment:.leading).modifier(Panel()).textSelection(.enabled)
  }

  var body:some View {
    let rows = tableRows
    ScrollView {
      VStack(alignment:.leading,spacing:10) {
        ViewThatFits(in:.horizontal) {
          MetricStrip { tiles }.frame(minWidth:690)
          LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:8) { tiles }
        }
        charts
        HStack {
          Text(panel["title"] as? String ?? "").font(.headline)
          if items.first?["direct"] != nil {
            Picker("Counters",selection:$direct) {
              Text("Branch").tag(false)
              Text("Direct").tag(true)
            }.pickerStyle(.segmented).labelsHidden().frame(width:150)
          }
          Spacer(minLength:4)
          if !items.isEmpty {
            Text("\(rows.count) of \(items.count)").font(.caption).foregroundStyle(soft)
            TextField("Find in report",text:$search).textFieldStyle(.roundedBorder).frame(maxWidth:170)
              .focused($searching)
              .onAppear { find.attach(dashboard) }
              .onDisappear { find.detach(dashboard) }
              .onChange(of:find.requested) { _,requested in
                if requested { searching = true; find.requested = false }
              }
          }
        }
        if rows.isEmpty {
          Text(search.isEmpty ? panel["empty"] as? String ?? "No observations." : "No matches in these rows.")
            .foregroundStyle(soft).padding(.vertical,14)
        } else {
          measurements(rows)
          if let current = rows.first(where: { $0.id == selected }) ?? rows.first { inspector(current) }
        }
        ForEach(Array((panel["notes"] as? [String] ?? []).enumerated()),id:\.offset) { _,note in
          Text(note).font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
        }
      }.frame(maxWidth:.infinity,alignment:.leading).padding(.bottom,12)
    }
  }
}
#endif
