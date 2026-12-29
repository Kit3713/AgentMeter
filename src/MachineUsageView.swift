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
    display["usage"] = content
    return display
  }

  var body:some View {
    if let display = presentation {
      MachineUsageContent(display:display,choose:model.saved == nil ? choose : nil)
    } else {
      FleetToolTable(report:report,canManage:model.canManage,
                     canRestore:model.canManage("restore-finance"),open:open)
    }
  }
}

/// An optional chart uses the same row indexes as its accessible table.
/// Missing cells stay empty and valid zero readings have a baseline mark.
private struct MachineUsageChart:View {
  let columns:[String]
  let cells:[[String]]
  let series:[String]
  let points:[[Double?]]
  let mode:String
  let slots:[Int]
  let days:[String]
  @Binding var selected:Int?
  private var colors:[Color] { [accent,Color(red:0.57,green:0.55,blue:0.86),.orange,soft] }

  private var focused:Int {
    if let selected, cells.indices.contains(selected) { return selected }
    return mode == "time" ? cells.count-1 : 0
  }

  private func detail(_ i:Int) -> String {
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
            guard let reading, reading >= 0, reading.isFinite else { continue }
            let h = max(1.5,floor*min(1,reading/peak))
            let x = mid + (CGFloat(index)-CGFloat(series.count)/2)*bar
            let rect = CGRect(x:x,y:floor-h,width:max(0.5,bar*0.9),height:h)
            context.fill(Path(roundedRect:rect,cornerRadius:min(2,bar/4)),
                         with:.color(palette[index % palette.count].opacity(slot == focus ? 1:0.80)))
          }
        }
      }
      .contentShape(Rectangle())
      .onContinuousHover { event in
        guard case .active(let point) = event, space.size.width > 0 else { return }
        let i = Int(point.x / space.size.width * CGFloat(points.count))
        if cells.indices.contains(i), selected != i { selected = i }
      }
    }.frame(height:115)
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
          if points.indices.contains(index), let value = points[index].first ?? nil {
            context.fill(path,with:.color(tint.opacity(0.18+0.82*min(1,value/peak))))
          } else { context.fill(path,with:.color(panelEdge)) }
          if chosen == index { context.stroke(path,with:.color(.white),lineWidth:1.5) }
        }
      }
      .contentShape(Rectangle())
      .onContinuousHover { event in
        guard case .active(let point) = event, frame.size.width > 40,
              point.x >= 40, point.y >= 20 else { return }
        let col = Int((point.x-40)*24/(frame.size.width-40))
        let row = Int((point.y-20)*7/(frame.size.height-20))
        guard (0...23).contains(col), (0...6).contains(row) else { return }
        let index = slots[row*24+col]
        if cells.indices.contains(index), selected != index { selected = index }
      }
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

private struct MachineUsageSection:View {
  let section:ObjectMap
  @State private var selected:Int?
  private var cells:[[String]] { section["rows"] as? [[String]] ?? [] }
  private var columns:[String] { section["columns"] as? [String] ?? [] }
  private var points:[[Double?]] {
    let rows = section["bars"] as? [[Any]] ?? []
    return rows.map { row in row.map { ($0 as? NSNumber)?.doubleValue } }
  }
  private func widths(_ rows:[[String]]) -> [CGFloat] {
    columns.indices.map { index in
      let widest = rows.prefix(100).compactMap { $0.indices.contains(index) ? $0[index].count : nil }.max() ?? 0
      let characters = max(columns[index].count,widest)
      return min(index == 0 ? 300 : 260,max(index == 0 ? 130 : 80,CGFloat(characters)*7.8+16))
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
    let widths = widths(rows)
    let values = points
    let series = section["series"] as? [String] ?? []
    VStack(alignment:.leading,spacing:10) {
      if !series.isEmpty, !rows.isEmpty, values.count == rows.count {
        MachineUsageChart(columns:columns,cells:rows,series:series,points:values,
                          mode:section["mode"] as? String ?? "",slots:section["slots"] as? [Int] ?? [],
                          days:section["days"] as? [String] ?? [],selected:$selected)
      }
      if rows.isEmpty {
        Text("No readings for this selection.").foregroundStyle(soft)
      } else {
        ScrollView(.horizontal) {
          VStack(alignment:.leading,spacing:0) {
            line(columns,widths:widths,heading:true).background(panelEdge)
            ScrollView(.vertical) {
              LazyVStack(alignment:.leading,spacing:0) {
                ForEach(rows.indices,id:\.self) { i in
                  line(rows[i],widths:widths,heading:false)
                    .background(selected == i ? accent.opacity(0.12) : .clear)
                    .contentShape(Rectangle())
                    .onTapGesture { selected = i }
                    .accessibilityElement(children:.combine)
                  Divider()
                }
              }
            }.frame(height:min(CGFloat(rows.count)*34+5,300))
          }.fixedSize(horizontal:true,vertical:false)
        }
      }
    }
  }
}

struct MachineUsageContent:View {
  let display:ObjectMap
  let choose:((String,String)->Void)?
  var extra:AnyView? = nil
  @State private var active = 0

  private var content:ObjectMap { display["usage"] as? ObjectMap ?? [:] }
  private var sections:[ObjectMap] { content["sections"] as? [ObjectMap] ?? [] }
  private var selected:Int { sections.indices.contains(active) ? active : 0 }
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
            MachineUsageSection(section:sections[selected]).id(selected)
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
