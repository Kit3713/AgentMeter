#if os(macOS) && !SWIFT_PACKAGE
import SwiftUI

/// The dashboard model owns the selected host, consent, cache and filters.
/// This view only follows locally defined links within the selected page.
struct MachineUsageView: View {
  let report:ObjectMap
  @ObservedObject var model:FleetToolModel
  let open:(FleetToolAction) -> Void

  init(report:ObjectMap,model:FleetToolModel,open:@escaping (FleetToolAction)->Void) {
    self.report = report
    self.model = model
    self.open = open
  }

  private func choose(_ name:String,_ group:String) {
    guard model.saved == nil, model.busy.isEmpty, let current = model.chosen,
          let next = model.choices.first(where:{ $0.id == name && $0.available }),
          next.area == "Usage", next.area == current.area,
          group.isEmpty || next.groups.contains(group) else { return }
    if name == current.id, !group.isEmpty { model.group(group); return }
    var selection = model.initialSelection(name)
    if !group.isEmpty { selection.group = group }
    model.select(selection,drill:true)
  }

  private var presentation:ObjectMap? {
    guard var display = report["display"] as? ObjectMap,
          var content = display["usage"] as? ObjectMap else { return nil }
    // A period breakdown belongs to both History and Analytics. Resolve
    // its links against this page's catalog, including saved-view limits.
    let allowed = Set(model.choices.filter(\.available).map(\.id))
    let links = content["links"] as? [[String:String]] ?? []
    content["links"] = links.filter { allowed.contains($0["tool"] ?? "") }
    if model.saved == nil, model.chosen?.id == "finance", !model.planWindows,
       model.chosen?.switches.contains("--plan-windows") == true,
       let subscriptions = report["subscriptions"] as? ObjectMap,
       let plans = subscriptions["plans"] as? [ObjectMap], !plans.isEmpty {
      let note = "For current estimates, select Plan Windows in Filters and review a live read. Costs and insights access are required."
      content["notes"] = [note] + (content["notes"] as? [String] ?? [])
    }
    if model.chosen?.id == "quotas", let reason = model.chosen?.unavailable["--explain"] {
      content["notes"] = [reason] + (content["notes"] as? [String] ?? [])
    }
    display["usage"] = content
    return display
  }

  @ViewBuilder private var financeControls:some View {
    if model.saved == nil, let tool = model.chosen?.id, ["finance","finance settings"].contains(tool) {
      let settings = tool == "finance" && model.choices.contains { $0.id == "finance settings" && $0.available }
      let edits = FinanceAmount.allCases.filter { field in
        guard let operation = FleetChange.Operation(rawValue:field.rawValue),
              model.canManage(field.rawValue), tool != "finance settings" || report[field.key] != nil else { return false }
        return FleetToolAction.offers(operation,in:["actions":model.actions])
      }
      let calibration = model.canManage("power-calibration") &&
        (tool != "finance settings" || (report["idleWatts"] != nil && report["loadWatts"] != nil)) &&
        FleetToolAction.offers(.powerCalibration,in:["actions":model.actions])
      if settings || !edits.isEmpty || calibration {
        HStack(spacing:10) {
          if settings { Button("View budget settings") { choose("finance settings","") } }
          if !edits.isEmpty || calibration {
            Menu("Edit budgets and power…") {
              ForEach(edits,id:\.self) { field in
                let entry = field.current(report).map { field.label + " · " + $0 } ?? field.label
                Button(entry) {
                  guard let action = FleetToolAction(shortcut:field.rawValue,host:model.host,target:model.machineID)
                    else { return }
                  open(action)
                }
              }
              if calibration {
                let title = FinanceCalibration.current(report).map { "Power calibration · " + $0 } ?? "Power calibration"
                Button(title) {
                  guard let action = FleetToolAction(shortcut:"power-calibration",host:model.host,target:model.machineID)
                    else { return }
                  open(action)
                }
              }
            }.fixedSize().help("Review one change for this computer. Requires costs and costs-control access.")
          }
          Spacer()
        }.disabled(!model.busy.isEmpty)
      }
    }
  }

  var body:some View {
    VStack(alignment:.leading,spacing:10) {
      financeControls
      reportContent
    }
  }

  @ViewBuilder private var reportContent:some View {
    if let display = presentation {
      let meta = report["fleet"] as? ObjectMap ?? [:]
      let reading = FleetObservationAge(meta)
      let expires = meta["expiresAt"] as? Int ?? 0
      let ticket = model.generation
      let explain:((String,Int)->Void)? = model.canExplainQuota ? {
        model.reviewQuotaChange($0,minutes:$1,generation:ticket)
      } : nil
      MachineUsageContent(display:display,choose:model.saved == nil ? choose : nil,
                          allowsPace:{ $0 < expires && !reading.stale(at:$0) },explain:explain)
    } else {
      FleetToolTable(report:report,canManage:model.canManage,
                     canRestore:model.canManage("restore-finance"),open:open)
    }
  }
}

/// An optional chart uses the same row indexes as its accessible table.
/// Missing cells stay empty and valid zero readings have a baseline mark.
enum MachineHourCell {
  static func slot(_ point:CGPoint,size:CGSize) -> Int? {
    guard let hour = ChartGeometry.slot(point.x-40,width:size.width-40,count:24),
          let day = ChartGeometry.slot(point.y-20,width:size.height-20,count:7) else { return nil }
    return day*24+hour
  }
  static func missing(_ slot:Int,days:[String]) -> String? {
    guard (0..<168).contains(slot),days.count == 7 else { return nil }
    return days[slot/24] + String(format:" %02d:00  ·  No reading on this page",slot%24)
  }
}

private struct MachineUsageChart:View {
  @Environment(\.agentMeterQuietUpdates) private var quiet
  @Environment(\.agentMeterReducedMotion) private var reduced
  @Environment(\.colorSchemeContrast) private var contrast
  @AppStorage("quotaPalette") private var style = 0
  let columns:[String]
  let cells:[[String]]
  let series:[String]
  let points:[[Double?]]
  let mode:String
  let providers:[Int?]
  let slots:[Int]
  let days:[String]
  @Binding var selected:Int?
  @State private var emptySlot:Int?
  private var colors:[Color] { [accent,Color(red:0.57,green:0.55,blue:0.86),.orange,soft] }

  private var focused:Int {
    if let selected, cells.indices.contains(selected) { return selected }
    if mode == "heatmap",emptySlot != nil { return -1 }
    return mode == "time" ? cells.count-1 : 0
  }

  private func detail(_ i:Int) -> String {
    if i < 0,let emptySlot { return MachineHourCell.missing(emptySlot,days:days) ?? "" }
    guard cells.indices.contains(i) else { return "" }
    let row = cells[i]
    let values = zip(columns.dropFirst(),row.dropFirst()).prefix(4).map { $0 + " " + $1 }
    return ([row.first ?? ""] + values).joined(separator:"  ·  ")
  }

  private var plot:some View {
    let maximum = mode == "percent" ? 100 : (points.flatMap { $0.compactMap { $0 } }.max() ?? 0)
    let peak = maximum > 0 ? maximum : 1
    let palette = colors
    let focus = focused
    return GeometryReader { space in
      Canvas { context,size in
        guard size.width > 0, !points.isEmpty, !series.isEmpty else { return }
        let width = size.width / CGFloat(points.count)
        let bar = min(46,width*0.78 / CGFloat(series.count))
        let floor = size.height-2
        for position in [0.0,0.5,1.0] {
          let line = CGRect(x:0,y:floor*position,width:size.width,height:1)
          context.fill(Path(line),with:.color(panelEdge))
        }
        for (slot,row) in points.enumerated() {
          let mid = (CGFloat(slot)+0.5)*width
          if slot == focus {
            let band = CGRect(x:CGFloat(slot)*width,y:0,width:width,height:floor)
            context.fill(Path(band),with:.color(.white.opacity(0.055)))
          }
          for (index,reading) in row.enumerated() {
            let center = mid + (CGFloat(index)+0.5-CGFloat(series.count)/2)*bar
            if mode == "percent" {
              guard let fraction = QuotaPaint.fraction(reading),fraction > 0 else { continue }
              let h = CGFloat(fraction)*floor
              let rect = CGRect(x:center-bar*0.45,y:floor-h,width:bar*0.9,height:h)
              // Old reporters may omit the product. Never infer it from an
              // account label or the order of the controller's local accounts.
              let kind = providers.indices.contains(slot) ? providers[slot] ?? -1:-1
              let colors = QuotaPaint.colors(kind:kind,style:style,contrast:contrast)
              context.fill(Path(roundedRect:rect,cornerRadius:min(h/2,2,bar/4)),
                           with:.linearGradient(Gradient(colors:colors),
                             startPoint:CGPoint(x:center,y:floor),endPoint:CGPoint(x:center,y:rect.minY)))
              continue
            }
            guard let h = ChartGeometry.height(reading,peak:peak,extent:floor) else { continue }
            let rect = CGRect(x:center-bar*0.45,y:floor-h,width:bar*0.9,height:h+1)
            context.fill(Path(roundedRect:rect,cornerRadius:min(2,bar/4)),
                         with:.color(palette[index % palette.count].opacity(slot == focus ? 1:0.80)))
          }
        }
      }
      .contentShape(Rectangle())
      .onTapGesture { point in
        if let i = ChartGeometry.slot(point.x,width:space.size.width,count:points.count),
           cells.indices.contains(i) { selected = i }
      }
      .onContinuousHover { event in
        guard !quiet, !reduced, case .active(let point) = event, space.size.width > 0 else { return }
        if let i = ChartGeometry.slot(point.x,width:space.size.width,count:points.count),
           cells.indices.contains(i),selected != i { selected = i }
      }
    }.frame(height:115)
  }

  private func inspect(_ point:CGPoint,size:CGSize) {
    guard let slot = MachineHourCell.slot(point,size:size),slots.indices.contains(slot) else { return }
    let index = slots[slot]
    if cells.indices.contains(index) {
      emptySlot = nil
      selected = index
    } else {
      // Empty slots are still real clock locations. Do not leave the
      // previous reading selected or accidentally highlight all gaps.
      emptySlot = slot
      selected = nil
    }
  }

  private var calendar:some View {
    let high = points.compactMap { $0.first ?? nil }.max() ?? 0
    let peak = high > 0 ? high : 1
    let chosen = focused
    let tint = accent
    return GeometryReader { frame in
      Canvas { context,size in
        let width = (size.width-40)/24, height = (size.height-20)/7
        guard width > 1, height > 1 else { return }
        for hour in [0,6,12,18,23] {
          let label = Text(verbatim:String(format:"%02d",hour)).font(.caption).foregroundColor(soft)
          context.draw(label,at:CGPoint(x:40+(CGFloat(hour)+0.5)*width,y:9))
        }
        for day in days.indices {
          let label = Text(verbatim:days[day]).font(.caption).foregroundColor(soft)
          context.draw(label,at:CGPoint(x:16,y:20+(CGFloat(day)+0.5)*height))
        }
        for (position,index) in slots.enumerated() {
          let origin = CGPoint(x:40+CGFloat(position%24)*width,y:20+CGFloat(position/24)*height)
          let rect = CGRect(origin:origin,size:CGSize(width:width-2,height:height-2))
          let path = Path(roundedRect:rect,cornerRadius:2)
          if points.indices.contains(index),let value = points[index].first ?? nil,
             let opacity = ChartGeometry.heat(value,peak:peak) {
            context.fill(path,with:.color(tint.opacity(opacity)))
            if value == 0 {
              context.fill(Path(ellipseIn:CGRect(x:rect.midX-2,y:rect.midY-2,width:4,height:4)),with:.color(tint))
            }
          } else { context.fill(path,with:.color(panelEdge)) }
          if chosen >= 0 ? chosen == index : emptySlot == position {
            context.stroke(path,with:.color(.white),lineWidth:1.5)
          }
        }
      }
      .contentShape(Rectangle())
      .onTapGesture { point in inspect(point,size:frame.size) }
      .onContinuousHover { event in
        guard !quiet, !reduced, case .active(let point) = event else { return }
        inspect(point,size:frame.size)
      }
      .onChange(of:slots) { _,_ in emptySlot = nil }
    }.frame(height:174)
  }

  var body:some View {
    VStack(alignment:.leading,spacing:7) {
      HStack(spacing:14) {
        ForEach(series.indices,id:\.self) { i in
          HStack(spacing:5) {
            Circle().fill(colors[i % colors.count]).frame(width:8,height:8)
            Text(verbatim:series[i]).lineLimit(2)
          }
        }
      }.font(.caption.weight(.medium))
      if mode == "heatmap", slots.count == 168, days.count == 7 {
        calendar
      } else {
        plot
        HStack {
          Text(verbatim:cells.first?.first ?? "")
          Spacer()
          if cells.count > 1 { Text(verbatim:cells.last?.first ?? "") }
        }.font(.caption).foregroundStyle(soft)
      }
      Text(verbatim:detail(focused)).font(.callout.monospacedDigit()).foregroundStyle(primaryText)
        .fixedSize(horizontal:false,vertical:true)
    }.accessibilityElement(children:.combine)
  }
}

/// Keep measured values at capture available independently of each estimate.
/// Empty forecast slots preserve the table's alignment across accounts.
struct MachinePaceRows {
  let headings:[String]
  let rows:[[String]]
  let details:[String]
  let readings:[QuotaPace?]

  init(columns:[String],cells:[[String]],windows:[ObjectMap],current:Bool,at now:Int) {
    var headings = columns
    let column = min(2,columns.count)
    headings.insert("At current pace",at:column)
    self.headings = headings
    var rows = cells, details = [String](), readings = [QuotaPace?]()
    for i in rows.indices {
      let window = windows.indices.contains(i) ? windows[i] : [:]
      let row = current ? ReportedPlanPace(window,localPlan:false,at:now) : nil
      readings.append(row?.pace.reading)
      let unavailable = window["pace"] == nil && window["paceIssue"] == nil ? "—" : "Reading expired"
      let title = row?.pace.title ?? unavailable
      rows[i].insert(title,at:min(column,rows[i].count))
      if let row {
        details.append([row.label,row.pace.detail,row.source,row.reset ?? ""]
          .filter { !$0.isEmpty }.joined(separator:" · "))
      } else {
        details.append(window.isEmpty ? "No current estimate for this reading." : "A newer reading is needed.")
      }
    }
    self.rows = rows
    self.details = details
    self.readings = readings
  }
}

private struct MachineUsageSection:View {
  let section:ObjectMap
  let allowsPace:(Int)->Bool
  let explain:((String,Int)->Void)?
  let allowanceDays:ObjectMap?
  @State private var selected:Int?
  private var cells:[[String]] { section["rows"] as? [[String]] ?? [] }
  private var columns:[String] { section["columns"] as? [String] ?? [] }
  private var points:[[Double?]] {
    let rows = section["bars"] as? [[Any]] ?? []
    return rows.map { row in row.map { QuotaPolicy.number($0)?.doubleValue } }
  }
  private func widths(_ rows:[[String]],columns:[String]) -> [CGFloat] {
    columns.indices.map { index in
      let widest = rows.prefix(100).compactMap { $0.indices.contains(index) ? $0[index].count : nil }.max() ?? 0
      let characters = max(columns[index].count,widest)
      return min(index == 0 ? 300 : 260,max(index == 0 ? 130 : 80,CGFloat(characters)*7.8+16))
    }
  }
  private func table(_ rows:[[String]],headings:[String],focus:Int? = nil) -> some View {
    let widths = widths(rows,columns:headings)
    return ScrollView(.horizontal) {
      VStack(alignment:.leading,spacing:0) {
        line(headings,widths:widths,heading:true).background(panelEdge)
        ScrollView(.vertical) {
          LazyVStack(alignment:.leading,spacing:0) {
            ForEach(rows.indices,id:\.self) { i in
              let active = (focus ?? selected) == i
              Button { selected = i } label: {
                line(rows[i],widths:widths,heading:false)
                  .background(active ? accent.opacity(0.12) : .clear)
                  .contentShape(Rectangle())
              }.buttonStyle(.plain)
                .accessibilityLabel(ViewerAccessibility.row("",columns:headings,values:rows[i]))
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityHint("Select this row for details")
              Divider()
            }
          }
        }.frame(height:min(CGFloat(rows.count)*34+5,300))
      }.fixedSize(horizontal:true,vertical:false)
    }
  }
  @ViewBuilder private func allowance(_ window:ObjectMap,profile:String,reading:QuotaPace?,at now:Int) -> some View {
    let summary = PlanPaceText.guidance(window["planGuidance"] as? ObjectMap,at:now)
    HStack(alignment:.firstTextBaseline) {
      if let summary {
        Text(verbatim:"Plan estimate · " + summary.title).fontWeight(.semibold).foregroundStyle(summary.tint)
      }
      if let explain, let minutes = window["minutes"] as? Int, QuotaPolicy.windows.contains(minutes),
         let account = window["account"] as? String, FleetID.valid(account) {
        Spacer(minLength:0)
        Button("History & changes…") { explain(account,minutes) }
          .accessibilityLabel("History and changes for " + profile + (minutes == 300 ? ", five hours" : ", seven days"))
          .help("Review recorded usage and the daily forecast for this account on the selected computer.")
      }
    }
    if let summary {
      Text(verbatim:summary.detail).font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
    }
    if let pace = PlanPaceText.current(reading,at:now) {
      if let usual = pace.pattern {
        Text(verbatim:usual.title + " · " + usual.context).font(.callout.weight(.medium))
          .foregroundStyle(usual.tint).fixedSize(horizontal:false,vertical:true)
      } else if pace.learningPattern {
        Text("Usual pattern needs more history").font(.caption).foregroundStyle(soft)
      }
    }
  }
  private func line(_ fields:[String],widths:[CGFloat],heading:Bool) -> some View {
    HStack(spacing:12) {
      ForEach(widths.indices,id:\.self) { i in
        let text = fields.indices.contains(i) ? fields[i] : "—"
        Text(verbatim:text).lineLimit(2).truncationMode(.middle).help(text)
          .font(heading ? .caption.weight(.semibold):.callout.monospacedDigit())
          .foregroundStyle(heading ? soft : i == 1 ? accent : primaryText)
          .frame(width:widths[i],alignment:i == 0 ? .leading:.trailing)
      }
    }.padding(.horizontal,8).frame(minHeight:32)
  }
  var body:some View {
    let rows = cells
    let values = points
    let series = section["series"] as? [String] ?? []
    VStack(alignment:.leading,spacing:10) {
      if !series.isEmpty, !rows.isEmpty, values.count == rows.count {
        MachineUsageChart(columns:columns,cells:rows,series:series,points:values,
                          mode:section["mode"] as? String ?? "",
                          providers:QuotaPaint.providers(section["providers"],count:rows.count),
                          slots:section["slots"] as? [Int] ?? [],
                          days:section["days"] as? [String] ?? [],selected:$selected)
      }
      if rows.isEmpty {
        Text("No readings for this selection.").foregroundStyle(soft)
      } else if let windows = section["paceRows"] as? [ObjectMap], windows.count == rows.count {
        TimelineView(.periodic(from:.now,by:1)) { clock in
          let now = stamp(clock.date)
          let data = MachinePaceRows(columns:columns,cells:rows,windows:windows,current:allowsPace(now),at:now)
          let focus = selected.flatMap { rows.indices.contains($0) ? $0 : nil } ?? 0
          let window = windows[focus]
          VStack(alignment:.leading,spacing:8) {
            if allowsPace(now) { allowance(window,profile:rows[focus].first ?? "selected account",reading:data.readings[focus],at:now) }
            table(data.rows,headings:data.headings,focus:focus)
            Text(verbatim:data.details[focus]).font(.callout.monospacedDigit()).foregroundStyle(soft)
              .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
            if let reading = data.readings[focus],
               let value = QuotaChangeText(window["explanationDisplay"] as? ObjectMap,for:reading,at:now,days:allowanceDays) {
              Divider()
              QuotaChangeEvidence(value:value)
            } else if let minutes = window["minutes"] as? Int,
                      let days = PlanDayTable(allowanceDays,minutes:minutes,reading:data.readings[focus],at:now) {
              Divider()
              QuotaChangeEvidence(history:days)
            }
          }
        }
      } else {
        table(rows,headings:columns)
        if let minutes = allowanceDays?["minutes"] as? Int,
           let days = PlanDayTable(allowanceDays,minutes:minutes,reading:nil,at:epoch()) {
          QuotaChangeEvidence(history:days)
        }
      }
    }
  }
}

struct MachineUsageContent:View {
  let display:ObjectMap
  let choose:((String,String)->Void)?
  var extra:AnyView? = nil
  var allowsPace:(Int)->Bool = { _ in false }
  var explain:((String,Int)->Void)? = nil
  @State private var active:Int?

  private var content:ObjectMap { display["usage"] as? ObjectMap ?? [:] }
  private var sections:[ObjectMap] { content["sections"] as? [ObjectMap] ?? [] }
  private var selected:Int {
    if let active, sections.indices.contains(active) { return active }
    return sections.firstIndex { ($0["paceRows"] as? [ObjectMap])?.isEmpty == false } ?? 0
  }
  private var notes:[String] {
    let scope = (display["notes"] as? [String] ?? []).filter { !$0.hasPrefix("--") && !$0.hasPrefix("agentmeter ") }
    return scope + (content["notes"] as? [String] ?? [])
  }

  private var header:some View {
    HStack(spacing:10) {
      Text(verbatim:display["title"] as? String ?? "Report")
        .font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
      Spacer()
      if let choose {
        let links = content["links"] as? [[String:String]] ?? []
        if !links.isEmpty {
          Menu("Explore") {
            ForEach(links.indices,id:\.self) { i in
              Button(links[i]["title"] ?? "") { choose(links[i]["tool"] ?? "",links[i]["group"] ?? "") }
            }
          }.fixedSize()
        }
      }
    }.help(display["subtitle"] as? String ?? "")
  }

  @ViewBuilder private var sectionPicker:some View {
    let names = sections.map { $0["title"] as? String ?? "Details" }
    if names.count > 1 {
      Picker("Breakdown",selection:Binding(get:{ selected },set:{ active = $0 })) {
        ForEach(names.indices,id:\.self) { index in Text(verbatim:names[index]).tag(index) }
      }.frame(maxWidth:480)
    } else if let title = names.first {
      Text(verbatim:title).font(.headline)
    }
  }

  var body:some View {
    let cards = content["cards"] as? [ObjectMap] ?? []
    ScrollView {
      VStack(alignment:.leading,spacing:12) {
        header
        if !cards.isEmpty {
          LazyVGrid(columns:[GridItem(.adaptive(minimum:165),spacing:8)],spacing:8) {
            ForEach(cards.indices,id:\.self) { i in
              let item = cards[i]
              let label = item["label"] as? String ?? ""
              let value = item["value"] as? String ?? "—"
              let detail = item["detail"] as? String ?? ""
              Stat(label,value,detail).help([label,value,detail].joined(separator:" · "))
            }
          }
        }
        if !sections.isEmpty {
          VStack(alignment:.leading,spacing:10) {
            sectionPicker
            MachineUsageSection(section:sections[selected],allowsPace:allowsPace,
              explain:explain,allowanceDays:content["days"] as? ObjectMap).id(selected)
          }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
            .background(panelSurface,in:RoundedRectangle(cornerRadius:10))
        }
        ForEach(Array(notes.enumerated()),id:\.offset) { _,message in
          Text(verbatim:message).font(.callout).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
        }
        if let extra { extra }
      }.frame(maxWidth:.infinity,alignment:.leading).padding(.trailing,8)
    }.textSelection(.enabled)
  }
}
#endif
