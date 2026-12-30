#if os(macOS) && !SWIFT_PACKAGE
import SwiftUI

// The shell owns identity, grants, reads and the consent sheet. A shared
// report can only contribute the separately dated public measurements.
enum MachineSystemContent {
  static func display(_ report:ObjectMap) -> ObjectMap? {
    guard var display = report["display"] as? ObjectMap,
          var system = display["system"] as? ObjectMap else { return nil }
    let tool = report["tool"] as? String
    if report["sharedReport"] as? Bool != true,
       tool == "local" || tool == "savings" || tool == "diagnose",
       let page = report["machinePage"] as? ObjectMap, let shared = page["system"] as? ObjectMap {
      let current = system["sections"] as? [ObjectMap] ?? []
      let previous = shared["sections"] as? [ObjectMap] ?? []
      let titles = Set(current.compactMap { $0["title"] as? String })
      let extra = previous.filter { !titles.contains($0["title"] as? String ?? "") }
      let cards = system["cards"] as? [ObjectMap] ?? []
      let captured = shared["cards"] as? [ObjectMap] ?? []
      system["sections"] = current + extra
      system["cards"] = cards + captured
      system["notes"] = (system["notes"] as? [String] ?? []) + (shared["notes"] as? [String] ?? [])
    }
    display["usage"] = system
    return display
  }
}

struct MachineSharedSystemView:View {
  let report:ObjectMap
  var body:some View {
    if let display = MachineSystemContent.display(report) {
      MachineUsageContent(display:display,choose:nil)
    } else {
      FleetToolTable(report:report,canManage:false,canRestore:false,open:{ _ in })
    }
  }
}

struct MachineSystemView:View {
  let report:ObjectMap
  @ObservedObject var model:FleetToolModel
  let open:(FleetToolAction) -> Void

  init(report:ObjectMap,model:FleetToolModel,open:@escaping (FleetToolAction) -> Void) {
    self.report = report
    self.model = model
    self.open = open
  }

  private func choose(_ name:String,_ group:String) {
    guard model.saved == nil, model.busy.isEmpty, let current = model.chosen,
          let target = model.choices.first(where:{ $0.id == name && $0.available }),
          target.area == current.area, target.page == current.page, group.isEmpty else { return }
    var selection = model.initialSelection(name)
    if target.ranged && current.ranged {
      selection.since = model.selection.since
      selection.until = model.selection.until
      for key in ["--state","--runtime","--model","--account"] where target.filters[key] != nil {
        selection.filters[key] = model.selection.filters[key]
      }
    }
    model.select(selection,drill:true)
  }

  @ViewBuilder private func detail(_ display:ObjectMap) -> some View {
    let system = display["system"] as? ObjectMap ?? [:]
    switch report["tool"] as? String {
    case "lab","lab compare":
      MachineLabResults(report:report,builds:system["builds"] as? [ObjectMap] ?? [])
    case "lab devices":
      let devices = report["devices"] as? [ObjectMap] ?? []
      ForEach(devices.indices,id:\.self) { i in LabDeviceRow(d:devices[i]).modifier(Panel()) }
    case "incidents","incidents costs":
      MachineIncidentResults(report:report,model:model,open:open)
    default: EmptyView()
    }
  }

  var body:some View {
    VStack(alignment:.leading,spacing:10) {
      if model.launch.section == .local, let host = model.activeMachine {
        MachineRuntimePower(host:host)
      }
      reportContent
    }
  }

  @ViewBuilder private var reportContent:some View {
    if report["tool"] as? String == "accounts",
       let display = report["display"] as? ObjectMap,
       let usage = display["usage"] as? ObjectMap,
       let sections = usage["sections"] as? [ObjectMap], !sections.isEmpty {
      MachineUsageView(report:report,model:model,open:open)
    } else if let display = MachineSystemContent.display(report) {
      let shown = sensorCards(display)
      MachineUsageContent(display:shown,choose:model.saved == nil ? choose : nil,extra:AnyView(detail(display)))
    } else {
      FleetToolTable(report:report,canManage:model.canManage,canRestore:model.canManage("restore-index"),open:open)
    }
  }

  private func sensorCards(_ display:ObjectMap) -> ObjectMap {
    guard report["tool"] as? String == "lab devices", let devices = report["devices"] as? [ObjectMap],
          !devices.isEmpty, var content = display["usage"] as? ObjectMap else { return display }
    var rendered = display
    content["sections"] = []
    rendered["usage"] = content
    return rendered
  }
}

/// The chart and percentile components accept only measured values. No
/// LabSession, controller model history or local device check is involved.
private struct MachineLabResults:View {
  let report:ObjectMap
  let builds:[ObjectMap]
  @State private var build = 0

  var body:some View {
    let rows = report["rows"] as? [ObjectMap] ?? []
    if builds.indices.contains(build), let index = builds[build]["index"] as? Int, rows.indices.contains(index) {
      let row = rows[index]
      VStack(alignment:.leading,spacing:10) {
        Picker("Build",selection:$build) {
          ForEach(builds.indices,id:\.self) { i in Text(verbatim:builds[i]["label"] as? String ?? "—").tag(i) }
        }.accessibilityLabel("Inspected build")
        Text(verbatim:builds[build]["subtitle"] as? String ?? "").font(.callout).foregroundStyle(soft)
          .fixedSize(horizontal:false,vertical:true)
        if report["tool"] as? String == "lab compare" {
          LabComparison(row:checkedBands(row),guide:LabStatistics.guide,
                        before:report["before"] as? String ?? "—",after:report["after"] as? String ?? "—")
        } else {
          LabRequests(row:row,reply:timeline,guide:LabStatistics.guide).id(index)
        }
      }
    }
  }

  private var timeline:ObjectMap {
    guard let from = report["from"] as? Int, let until = report["until"] as? Int,
          let step = report["binSeconds"] as? Int, (1...4_102_444_800).contains(from),
          until > from, until <= 4_102_444_801, (1...7_776_000).contains(step) else { return [:] }
    return ["from":from,"until":until,"binSeconds":step]
  }
  private func checkedBands(_ row:ObjectMap) -> ObjectMap {
    var copy = row
    for key in ["inputBand","outputBand","cachedBand"] {
      if let base = row[key] as? Int, !(0...Int.max/2).contains(base) { copy[key] = nil }
    }
    return copy
  }
}

private struct MachineIncidentResults:View {
  let report:ObjectMap
  @ObservedObject var model:FleetToolModel
  let open:(FleetToolAction) -> Void
  @State private var selected = 0
  @State private var replayDate = Date().addingTimeInterval(-3600)

  private func filter(_ key:String,_ value:String?) {
    guard model.saved == nil, model.busy.isEmpty, model.chosen?.id == report["tool"] as? String else { return }
    var selection = model.selection
    selection.filters[key] = value
    model.select(selection,drill:true)
  }
  private var controls:some View {
    ViewThatFits(in:.horizontal) {
      HStack { severity; Spacer(); replay }
      VStack(alignment:.leading) { severity; replay }
    }.disabled(model.saved != nil)
  }
  private var severity:some View {
    Picker("Severity",selection:Binding(get:{ model.selection.filters["--severity"] ?? "" },
                                        set:{ filter("--severity",$0.isEmpty ? nil : $0) })) {
      Text("All severities").tag("")
      Text("Warnings").tag("warning")
      Text("For review").tag("review")
    }.labelsHidden().frame(maxWidth:145)
  }
  private var replay:some View {
    HStack {
      DatePicker("Ending",selection:$replayDate,in:dateAt(1)...Date())
      Button("Replay") { filter("--at",String(stamp(replayDate))) }
      if model.selection.filters["--at"] != nil { Button("Latest") { filter("--at",nil) } }
    }
    .onAppear { if let time = model.selection.filters["--at"].flatMap(Int.init) { replayDate = dateAt(time) } }
  }
  private func bar(_ title:String,_ item:ObjectMap,_ key:String,_ color:Color) -> some View {
    HStack {
      Text(title).foregroundStyle(soft).frame(width:76,alignment:.leading)
      if let fraction = DiskFormat.value(item[key+"Fraction"]) {
        ProgressView(value:fraction).tint(color).accessibilityHidden(true)
      } else { Spacer() }
      Text(verbatim:item[key] as? String ?? "—").monospacedDigit().frame(minWidth:112,alignment:.trailing)
    }.accessibilityElement(children:.combine)
  }
  @ViewBuilder private func action(_ row:ObjectMap) -> some View {
    if report["replay"] as? Bool != true, let fleet = report["fleet"] as? ObjectMap,
       !FleetObservationAge(fleet).stale(at:epoch()), let intent = FleetToolAction(item:row,report:report) {
      Button(intent.title) {
        guard !FleetObservationAge(fleet).stale(at:epoch()), model.canManage(intent.operation),
              intent.expires > epoch(), intent.host == model.host, intent.machineID == model.machineID else { return }
        open(intent)
      }.disabled(!model.canManage(intent.operation))
        .help("Review this incident’s notification change in Fleet Management.")
    }
  }
  var body:some View {
    let display = report["display"] as? ObjectMap ?? [:]
    let findings = (display["system"] as? ObjectMap)?["findings"] as? [ObjectMap] ?? []
    let details = Array((display["rows"] as? [ObjectMap] ?? []).dropFirst())
    VStack(alignment:.leading,spacing:12) {
      controls
      if findings.indices.contains(selected) {
        let finding = findings[selected]
        Picker("Finding",selection:$selected) {
          ForEach(findings.indices,id:\.self) { i in
            let title = findings[i]["title"] as? String ?? "—"
            let state = findings[i]["state"] as? String ?? "—"
            Text(verbatim:"\(i+1). " + title + " · " + state).tag(i)
          }
        }
        VStack(alignment:.leading,spacing:9) {
          HStack {
            Text(verbatim:finding["title"] as? String ?? "Finding").font(.headline)
            Spacer()
            if details.indices.contains(selected) { action(details[selected]) }
          }
          bar("Observed",finding,"observed",accent)
          bar("Baseline",finding,"baseline",palette[3])
          if details.indices.contains(selected), let note = details[selected]["note"] as? String {
            Text(verbatim:note).font(.callout).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
          }
        }.modifier(Panel())
      }
    }
  }
}
#endif
