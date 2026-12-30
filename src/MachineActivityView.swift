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

/// Read the engine's evidence labels verbatim. Device power and assigned
/// portions can overlap, so the view never combines or extrapolates them.
struct MachinePowerSummary: View {
  let power:ObjectMap
  var historical = false
  var validUntil:Int?
  @State private var selected:Int?

  private var breakdown:some View {
    let rows = power["rows"] as? [ObjectMap] ?? []
    return Grid(alignment:.leading,horizontalSpacing:15,verticalSpacing:7) {
      ForEach(rows.indices,id:\.self) { i in
        GridRow {
          Text(verbatim:rows[i]["title"] as? String ?? "—").fontWeight(.medium)
          Text(verbatim:rows[i]["value"] as? String ?? "—").monospacedDigit().gridColumnAlignment(.trailing)
          Text(verbatim:rows[i]["note"] as? String ?? "").foregroundStyle(soft)
            .frame(maxWidth:.infinity,alignment:.leading)
        }
      }
    }.font(.callout).fixedSize(horizontal:false,vertical:true)
  }

  private func plot(_ chart:ObjectMap) -> some View {
    let samples = chart["points"] as? [ObjectMap] ?? []
    let points = samples.compactMap { item -> (Int,Double)? in
      guard let at = item["time"] as? Int, at > 0, let n = item["value"] as? NSNumber,
            !isBoolean(n), n.doubleValue.isFinite, n.doubleValue >= 0 else { return nil }
      return (at,n.doubleValue)
    }
    return VStack(alignment:.leading,spacing:4) {
      Plot(chart["title"] as? String ?? "Power",palette[3],points,chart["style"] as? String ?? "W",
           bars:chart["bars"] as? Bool == true,selected:selected,
           select:{ t in selected = t == selected ? nil : t }).frame(height:132)
      if let selected, let value = samples.first(where:{ $0["time"] as? Int == selected })?["text"] as? String {
        Text(dateAt(selected).formatted(date:.abbreviated,time:.standard) + " · " + value)
          .font(.caption.monospacedDigit()).foregroundStyle(soft)
      }
    }
  }

  var body:some View {
    VStack(alignment:.leading,spacing:8) {
      HStack(spacing:16) {
        Text(verbatim:power["title"] as? String ?? "Power").font(.headline)
        Spacer(minLength:4)
        if let watts = power["watts"] as? String, !watts.isEmpty {
          Text(verbatim:watts).foregroundStyle(accent).accessibilityLabel("Power " + watts)
        }
        if let energy = power["energy"] as? String, !energy.isEmpty {
          Text(verbatim:energy).accessibilityLabel("Energy " + energy)
        }
      }.font(.title2.weight(.semibold)).monospacedDigit().minimumScaleFactor(0.8)
      if let source = power["source"] as? String {
        TimelineView(.periodic(from:.now,by:10)) { clock in
          let past = historical || (validUntil ?? Int.max) <= stamp(clock.date)
          Text(verbatim:(past ? "Historical observation · " : "") + source)
            .font(.callout).fixedSize(horizontal:false,vertical:true)
        }
      }
      let scope = ["scope","coverage"].compactMap { power[$0] as? String }.filter { !$0.isEmpty }
      if !scope.isEmpty { Text(verbatim:scope.joined(separator:" · ")).font(.caption).foregroundStyle(soft) }
      if let chart = power["chart"] as? ObjectMap, !(chart["points"] as? [ObjectMap] ?? []).isEmpty {
        ViewThatFits(in:.horizontal) {
          HStack(alignment:.center,spacing:18) {
            breakdown.frame(minWidth:338)
            plot(chart).frame(minWidth:285)
          }
          VStack(alignment:.leading,spacing:8) { breakdown; plot(chart) }
        }
      } else { breakdown }
      ForEach(Array((power["notes"] as? [String] ?? []).enumerated()),id:\.offset) { _,text in
        Text(verbatim:text).font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
      }
    }.frame(maxWidth:.infinity,alignment:.leading).modifier(Panel()).textSelection(.enabled)
  }
}

/// Local measurements and Fleet pages share the same metric groups and units.
struct MachineResourceSummary:View {
  let panel:ObjectMap

  @ViewBuilder private func strip(_ entries:[ObjectMap]) -> some View {
    if !entries.isEmpty {
      let tiles = ForEach(entries.indices,id:\.self) { index in
        let metric = entries[index]
        let title = metric["title"] as? String ?? "—"
        let value = metric["value"] as? String ?? "—"
        let note = metric["note"] as? String ?? ""
        Stat(title,value,note).help([title,value,note].joined(separator:" · "))
      }
      ViewThatFits(in:.horizontal) {
        MetricStrip { tiles }.frame(minWidth:690)
        LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:8) { tiles }
      }
    }
  }

  var body:some View {
    let entries = panel["metrics"] as? [ObjectMap] ?? []
    VStack(alignment:.leading,spacing:8) {
      if let sample = panel["sample"] as? ObjectMap, let label = sample["label"] as? String {
        Text(verbatim:label).font(.caption.monospacedDigit()).foregroundStyle(soft)
          .fixedSize(horizontal:false,vertical:true)
      }
      strip(entries.filter { $0["scope"] as? String == "host" })
      if let note = panel["attribution"] as? String, !note.isEmpty {
        Text(verbatim:note).font(.callout.weight(.medium)).fixedSize(horizontal:false,vertical:true)
      }
      strip(entries.filter { $0["scope"] as? String != "host" })
      if let power = panel["power"] as? ObjectMap, !power.isEmpty {
        MachinePowerSummary(power:power,historical:panel["historical"] as? Bool == true,
                            validUntil:(panel["sample"] as? ObjectMap)?["freshUntil"] as? Int)
      }
      if let services = panel["services"] as? [ObjectMap], !services.isEmpty {
        VStack(alignment:.leading,spacing:7) {
          Text("Runtime services").font(.headline)
          Grid(alignment:.leading,horizontalSpacing:16,verticalSpacing:5) {
            GridRow {
              Text("Service")
              Text("CPU").gridColumnAlignment(.trailing)
              Text("Memory").gridColumnAlignment(.trailing)
              Text("Reads").gridColumnAlignment(.trailing)
              Text("Writes").gridColumnAlignment(.trailing)
            }.foregroundStyle(soft)
            ForEach(services.indices,id:\.self) { i in
              if let values = services[i]["cells"] as? [String], values.count == 5 {
                GridRow {
                  ForEach(values.indices,id:\.self) { j in Text(verbatim:values[j]) }
                }
              }
            }
          }.monospacedDigit()
          if let note = panel["serviceNote"] as? String {
            Text(verbatim:note).font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
          }
        }.frame(maxWidth:.infinity,alignment:.leading).modifier(Panel())
      }
    }.frame(maxWidth:.infinity,alignment:.leading)
  }
}

struct MachineResourcePlots:View {
  let source:ObjectMap
  let selected:Int?
  let select:(Int) -> Void

  /// The shell binds machinePage to the selected installation. A shared
  /// history supplements a current report only while its own sample is fresh.
  static func source(_ panel:ObjectMap,report:ObjectMap,now:Int) -> ObjectMap {
    if let own = panel["charts"] as? [ObjectMap], !own.isEmpty { return panel }
    guard let tool = panel["tool"] as? String, ["agents","impact live","disk live"].contains(tool),
          panel["historical"] as? Bool == false,
          let meta = report["fleet"] as? ObjectMap, let id = report["summaryMachineID"] as? String,
          FleetID.valid(id), meta["machineID"] as? String == id, let alias = report["summaryHost"] as? String,
          meta["host"] as? String == alias, (meta["expiresAt"] as? Int ?? 0) > now,
          let page = report["machinePage"] as? ObjectMap, let shared = page["activity"] as? ObjectMap,
          shared["tool"] as? String == tool, shared["historical"] as? Bool == false else { return [:] }
    if tool != "agents" {
      guard let sample = shared["sample"] as? ObjectMap, let at = sample["at"] as? Int,
            at > 0, at <= now + 10, (sample["freshUntil"] as? Int ?? 0) > now,
            let own = panel["sample"] as? ObjectMap, (own["freshUntil"] as? Int ?? 0) > now else { return [:] }
      if tool == "impact live", let recent = shared["power"] as? ObjectMap,
         let energy = recent["energy"] as? String, let coverage = recent["coverage"] as? String,
         let source = recent["source"] as? String,
         (panel["power"] as? ObjectMap)?["energy"] == nil {
        var data = shared
        data["sharedEnergy"] = ["Shared energy " + energy,source,coverage].joined(separator:" · ")
        if var plot = recent["chart"] as? ObjectMap, (panel["power"] as? ObjectMap)?["chart"] == nil {
          plot["title"] = "Shared system power"
          data["charts"] = (shared["charts"] as? [ObjectMap] ?? []) + [plot]
        }
        return data
      }
    }
    return shared
  }

  private func chart(_ group:ObjectMap,index:Int) -> some View {
    let points = (group["points"] as? [ObjectMap] ?? []).compactMap { p -> (Int,Double)? in
      guard let t = p["time"] as? Int, let n = p["value"] as? NSNumber, n.doubleValue.isFinite,
            n.doubleValue >= 0, n.doubleValue < Double(Int.max) else { return nil }
      return (t,n.doubleValue)
    }
    return Plot(group["title"] as? String ?? "",index.isMultiple(of:2) ? accent : palette[3],
                points,group["style"] as? String ?? "n",bars:group["bars"] as? Bool == true,
                selected:selected,select:select)
      .frame(height:142)
  }

  @ViewBuilder var body:some View {
    if let series = source["charts"] as? [ObjectMap], !series.isEmpty {
      if let caption = source["chartSource"] as? String { Text(caption).font(.caption).foregroundStyle(soft) }
      LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:10) {
        ForEach(series.indices,id:\.self) { i in chart(series[i],index:i) }
      }
    }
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

  @ViewBuilder private func charts(now:Int) -> some View {
    let data = MachineResourcePlots.source(panel,report:report,now:now)
    if let energy = data["sharedEnergy"] as? String {
      Text(verbatim:energy).font(.callout.monospacedDigit()).fixedSize(horizontal:false,vertical:true)
    }
    if let series = data["charts"] as? [ObjectMap], !series.isEmpty {
      MachineResourcePlots(source:data,selected:sample,select:{ value in sample = sample == value ? nil : value })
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
        if tool == "agents", let page = report["machinePage"] as? ObjectMap {
          let shared = report["sharedReport"] as? Bool == true
          let raw = page["waiting"] as? ObjectMap
          let wait = DashboardWait(raw)
          TimelineView(.periodic(from:.now,by:5)) { clock in
            VStack(alignment:.leading,spacing:4) {
              if let wait, wait.current(at:stamp(clock.date)) {
                Text("Shared report · " + wait.summary).font(.callout.weight(.medium)).foregroundStyle(.orange)
                if shared {
                  Text("Session details require a managed report with insights access.")
                    .font(.caption).foregroundStyle(soft)
                }
              } else if shared, let raw, let summary = raw["summary"] as? String {
                let expired = (raw["validUntil"] as? Int ?? .max) <= stamp(clock.date)
                Text(expired ? "Wait report expired" : summary).font(.callout).foregroundStyle(soft)
              }
              if shared, let scope = page["waitingScope"] as? String {
                Text(verbatim:scope).font(.caption).foregroundStyle(soft)
              }
            }
          }
        }
        MachineResourceSummary(panel:panel)
        if ["impact live","disk live"].contains(tool), report["sharedReport"] as? Bool != true,
           (panel["charts"] as? [ObjectMap] ?? []).isEmpty {
          TimelineView(.periodic(from:.now,by:5)) { clock in charts(now:stamp(clock.date)) }
        } else {
          charts(now:epoch())
        }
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
