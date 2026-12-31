#if os(macOS) && !SWIFT_PACKAGE
import SwiftUI

/// The engine provides the units, labels and evidence for this installation.
/// Only the coordinates used to draw a trend are numeric here.
struct PerformancePoint {
  let time:Int
  let value:Double
  let linked:Double?
  let text:String

  static func readings(_ chart:ObjectMap?) -> [Self] {
    let points = chart?["points"] as? [ObjectMap] ?? []
    var result = [Self]()
    for point in points.suffix(ResourceSeries.limit) {
      guard let time = point["time"] as? Int, (1...4_102_444_800).contains(time),
            time > (result.last?.time ?? 0),
            let value = QuotaPolicy.number(point["value"])?.doubleValue,
            value >= 0, value < Double(Int.max) else { continue }
      let linked = QuotaPolicy.number(point["linked"])?.doubleValue
      result.append(Self(time:time,value:value,linked:linked.flatMap { (0...value).contains($0) ? $0:nil },
                         text:point["text"] as? String ?? "—"))
    }
    return result
  }
}

/// Split paths at missed minutes and at missing attribution. Never extend a
/// lone measurement across an unobserved interval.
struct PerformanceTrace:View {
  let axis:PlotTimeAxis<PerformancePoint>
  let color:Color
  let paired:Bool
  let selection:Int?
  @Environment(\.colorSchemeContrast) private var contrast

  init(samples:[PerformancePoint],color:Color,paired:Bool = false,bars:Bool = false,selection:Int? = nil,
       bucket:PlotBucket? = nil) {
    axis = PlotTimeAxis(samples,bars:bars,bucket:bucket) { $0.time }
    self.color = color
    self.paired = paired
    self.selection = selection
  }
  var peak:Double {
    axis.points.reduce(0) { max($0,$1.value,paired ? $1.linked ?? 0:0) }
  }
  var ceiling:Double {
    let value = peak
    return value > 0 ? value:1
  }
  // Leave room for the entire circle, including the first and last samples,
  // a peak at the top and a measured zero at the bottom.
  var inset:CGFloat { paired ? 5:0 }
  func nearest(at x:CGFloat,width:CGFloat) -> Int? {
    guard width > 2*inset else { return nil }
    return axis.nearest((x-inset)/(width-2*inset),barFill:0.78).map { axis.points[$0].time }
  }

  var body:some View {
    let high = ceiling*(paired ? 1:1.16)
    let strong = contrast == .increased
    let samples = axis.points
    return Canvas { context,size in
      let w = size.width-2*inset, h = size.height-2*inset
      guard w > 0, h > 0,!samples.isEmpty else { return }
      context.translateBy(x:inset,y:inset)
      func x(_ i:Int) -> CGFloat { axis.fraction(i)*w }
      func y(_ value:Double) -> CGFloat { (1-value/high)*h }
      if paired {
        var grid = Path()
        for i in 0...4 {
          let y = CGFloat(i)*h/4
          grid.move(to:CGPoint(x:0,y:y))
          grid.addLine(to:CGPoint(x:w,y:y))
        }
        context.stroke(grid,with:.color(soft.opacity(strong ? 0.40:0.17)),lineWidth:1)
      }
      func draw(_ ink:Color,linked:Bool) {
        let thickness:CGFloat = paired ? (strong ? 2.8:2.1):1.6
        var run = [CGPoint]()
        func flush() {
          guard let a = run.first, let b = run.last else { return }
          defer { run.removeAll(keepingCapacity:true) }
          if a == b {
            let mark = CGRect(x:a.x-2,y:a.y-2,width:4,height:4)
            context.fill(Path(ellipseIn:mark),with:.color(ink))
            return
          }
          var path = Path()
          path.addLines(run)
          context.stroke(path,with:.color(ink),style:StrokeStyle(lineWidth:thickness,lineCap:.round,
            lineJoin:.round,dash:linked ? [5,4]:[]))
          path.addLine(to:CGPoint(x:b.x,y:h))
          path.addLine(to:CGPoint(x:a.x,y:h))
          path.closeSubpath()
          context.fill(path,with:.linearGradient(Gradient(colors:[ink.opacity(linked ? 0.46:0.29),ink.opacity(0.02)]),
                                                startPoint:CGPoint(x:0,y:min(a.y,h*0.65)),endPoint:CGPoint(x:0,y:h)))
        }
        for (i,sample) in samples.enumerated() {
          if i > 0,!axis.connected(i-1,i) { flush() }
          guard let value = linked ? sample.linked:sample.value else { flush(); continue }
          let point = CGPoint(x:x(i),y:y(value))
          if axis.bars {
            let bar = w*axis.width(i)*(linked ? 0.44:0.78)
            let rect = CGRect(x:point.x-bar/2,y:point.y,width:bar,height:h-point.y)
            context.fill(Path(roundedRect:rect,cornerRadius:min(2,bar/4)),with:.color(ink.opacity(linked ? 1:0.78)))
          } else { run.append(point) }
        }
        flush()
      }
      draw(color,linked:false)
      if paired { draw(palette[2],linked:true) }
      if paired,let selection,let i = samples.firstIndex(where:{ $0.time == selection }) {
        let column = x(i)
        var guide = Path()
        guide.move(to:CGPoint(x:column,y:0))
        guide.addLine(to:CGPoint(x:column,y:h))
        context.stroke(guide,with:.color(primaryText.opacity(0.7)),lineWidth:1)
        func marker(_ value:Double,_ ink:Color) {
          let dot = Path(ellipseIn:CGRect(x:column-3.5,y:y(value)-3.5,width:7,height:7))
          context.fill(dot,with:.color(ink))
          context.stroke(dot,with:.color(primaryText),lineWidth:1.2)
        }
        marker(samples[i].value,color)
        if let ai = samples[i].linked { marker(ai,palette[2]) }
      }
    }.accessibilityHidden(true)
  }
}

private struct PerformanceMetric:View {
  let primary:ObjectMap
  let secondary:ObjectMap?
  let series:[ObjectMap]
  let basis:String?
  let symbol:String
  let color:Color
  @State private var detail = false

  private func chart(_ metric:ObjectMap) -> ObjectMap? {
    series.first { $0["title"] as? String == metric["title"] as? String && $0["scope"] as? String == metric["scope"] as? String }
  }
  private func label(_ metric:ObjectMap) -> String {
    ["title","value","note"].compactMap { metric[$0] as? String }.joined(separator:" · ")
  }
  private func reading(_ metric:ObjectMap) -> some View {
    let data = chart(metric)
    let points = PerformancePoint.readings(data)
    let title = metric["title"] as? String ?? "—"
    return VStack(alignment:.leading,spacing:5) {
      HStack {
        Text(verbatim:title).font(.headline)
        Spacer()
        Text(verbatim:metric["value"] as? String ?? "—").font(.headline.monospacedDigit())
      }
      Text(verbatim:metric["note"] as? String ?? "").foregroundStyle(.secondary)
      if !points.isEmpty {
        Plot(title,color,points.map { ($0.time,$0.value) },data?["style"] as? String ?? "n",bucket:PlotBucket(data))
          .frame(height:130)
      }
    }
  }
  var body:some View {
    let points = PerformancePoint.readings(chart(primary))
    let info = [label(primary),secondary.map(label)].compactMap { $0 }.joined(separator:"\n")
    Button { detail.toggle() } label: {
      VStack(alignment:.leading,spacing:7) {
        HStack(spacing:5) {
          Image(systemName:symbol).foregroundStyle(color).accessibilityHidden(true)
          Text(verbatim:primary["title"] as? String ?? "—").foregroundStyle(primaryText)
          Spacer(minLength:0)
          Image(systemName:"chevron.right").font(.system(size:9,weight:.medium)).foregroundStyle(soft)
            .accessibilityHidden(true)
        }.font(.system(size:12,weight:.medium))
        HStack(spacing:5) {
          Text(verbatim:primary["value"] as? String ?? "—")
            .font(.system(size:22,weight:.semibold)).tracking(-0.4).monospacedDigit().layoutPriority(1)
          Spacer(minLength:0)
          if points.count > 1 {
            PerformanceTrace(samples:points,color:color,bucket:PlotBucket(chart(primary)))
              .frame(maxWidth:78).frame(height:21)
          }
        }
        if let secondary {
          HStack(spacing:3) {
            Text(verbatim:secondary["title"] as? String ?? "—").foregroundStyle(soft)
            Spacer(minLength:0)
            Text(verbatim:secondary["value"] as? String ?? "—")
              .font(.system(size:14,weight:.semibold)).monospacedDigit().foregroundStyle(color)
          }.font(.system(size:12))
        }
      }
      .lineLimit(1).minimumScaleFactor(0.78)
      .frame(maxWidth:.infinity,alignment:.leading).modifier(Panel()).contentShape(Rectangle())
    }.buttonStyle(.plain)
      .help(info + "\nShow measurement details")
      .accessibilityLabel(info).accessibilityHint("Show measurement details.")
      .popover(isPresented:$detail) {
        VStack(alignment:.leading,spacing:12) {
          reading(primary)
          if let secondary { Divider(); reading(secondary) }
          if let basis, chart(primary) != nil || secondary.flatMap(chart) != nil {
            Text(verbatim:basis).font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
          }
        }.padding(16).frame(width:360).preferredColorScheme(.dark)
      }
  }
}

struct PerformanceMetrics:View {
  let panel:ObjectMap
  var sharedHistory:ObjectMap?
  @ViewBuilder private func tiles(_ host:[ObjectMap],_ ai:[ObjectMap]) -> some View {
    let data = sharedHistory ?? panel
    let series = data["charts"] as? [ObjectMap] ?? []
    let symbols = ["cpu","memorychip","arrow.down.to.line","arrow.up.to.line"]
    let tones = [palette[0],palette[3],palette[2],palette[1]]
    ForEach(0..<max(host.count,ai.count),id:\.self) { i in
      let both = host.indices.contains(i) && ai.indices.contains(i)
      PerformanceMetric(primary:host.indices.contains(i) ? host[i]:ai[i],secondary:both ? ai[i]:nil,
                        series:series,basis:data["chartSource"] as? String,
                        symbol:symbols[i%symbols.count],color:tones[i%tones.count])
    }
  }
  var body:some View {
    let entries = panel["metrics"] as? [ObjectMap] ?? []
    let host = entries.filter { $0["scope"] as? String == "host" }
    let ai = entries.filter { $0["scope"] as? String != "host" }
    VStack(alignment:.leading,spacing:9) {
      if let sample = panel["sample"] as? ObjectMap, let label = sample["label"] as? String {
        TimelineView(.periodic(from:.now,by:10)) { clock in
          let past = panel["historical"] as? Bool == true || (sample["freshUntil"] as? Int ?? .max) <= stamp(clock.date)
          Label((past ? "Historical observation · ":"") + label,systemImage:past ? "clock.arrow.circlepath":"waveform.path.ecg")
            .font(.caption.monospacedDigit()).foregroundStyle(past ? palette[1]:soft)
            .fixedSize(horizontal:false,vertical:true)
        }
      }
      ViewThatFits(in:.horizontal) {
        HStack(spacing:9) { tiles(host,ai) }.frame(minWidth:596)
        LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:9) { tiles(host,ai) }
      }
      if let note = panel["attribution"] as? String, !note.isEmpty {
        HStack(spacing:12) {
          Label(note,systemImage:"point.3.connected.trianglepath.dotted")
            .font(.callout.weight(.medium)).fixedSize(horizontal:false,vertical:true)
          if sharedHistory != nil {
            Spacer(minLength:0)
            Label("Shared trends",systemImage:"chart.xyaxis.line").font(.caption).foregroundStyle(soft)
              .help(sharedHistory?["chartSource"] as? String ?? "")
          }
        }
      }
    }
  }
}

struct PerformanceHistoryHeading:View {
  let source:String
  var body:some View {
    HStack(spacing:12) {
      Label("Resource history",systemImage:"chart.xyaxis.line").font(.headline).fixedSize()
        .accessibilityAddTraits(.isHeader)
      Text(verbatim:source).font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
      Spacer(minLength:0)
      Label("Select a point to inspect",systemImage:"cursorarrow.click").font(.caption).foregroundStyle(soft)
        .help("Click a point or use the arrow keys and Return to inspect a sample.")
        .accessibilityLabel("Use the arrow keys and Return to inspect a sample.")
    }.padding(.top,5)
  }
}

/// Read the two power series at the same timestamp. Hover is transient.
/// Clicking or pressing Return holds the reading through subsequent updates.
private struct PerformancePowerTrend:View {
  let chart:ObjectMap
  let shared:Bool
  let aiLabel:String
  let onSelection:((Int?) -> Void)?
  @Binding var pin:Int?
  @State private var cursor:Int?
  @Environment(\.agentMeterChartValues) private var showValues
  @Environment(\.agentMeterQuietUpdates) private var quiet
  @Environment(\.agentMeterReducedMotion) private var reduced

  private func legend(_ title:String,color:Color,dashed:Bool) -> some View {
    HStack(spacing:5) {
      Path { path in
        path.move(to:CGPoint(x:0,y:3))
        path.addLine(to:CGPoint(x:18,y:3))
      }.stroke(color,style:StrokeStyle(lineWidth:2.5,dash:dashed ? [4,3]:[]))
        .frame(width:18,height:6)
      Text(title)
    }
  }
  private func move(_ points:[PerformancePoint],forward:Bool) {
    guard !points.isEmpty else { return }
    let i = points.firstIndex { $0.time == (cursor ?? pin) } ?? (forward ? -1:points.count)
    cursor = points[min(points.count-1,max(0,i+(forward ? 1:-1)))].time
  }
  private func hold(_ time:Int?) {
    pin = time == pin ? nil:time
    cursor = nil
    onSelection?(pin)
  }

  var body:some View {
    let points = PerformancePoint.readings(chart)
    let hasLinked = points.contains { $0.linked != nil }
    let active = points.first { $0.time == (cursor ?? pin) }
    let trace = PerformanceTrace(samples:points,color:palette[0],paired:true,
                                 bars:chart["bars"] as? Bool == true,selection:active?.time,bucket:PlotBucket(chart))
    let reference = active ?? (showValues ? points.last:nil)
    let summary = "Peak " + PowerPresentation.watts(trace.peak)
    let status = active == nil ? "Latest" : active?.time == pin ? "Pinned" : "Selected"
    let stampLabel = reference.map { status + " · " + dateAt($0.time).formatted(date:.abbreviated,time:.standard) }
    let reading = stampLabel.flatMap { label in reference.map { label + " · " + $0.text } }
    let labelHeight:CGFloat = reference == nil ? 21:0
    VStack(alignment:.leading,spacing:7) {
      HStack(spacing:14) {
        legend(shared ? "Shared system":"System",color:palette[0],dashed:false)
        if hasLinked { legend(aiLabel,color:palette[2],dashed:true) }
        Spacer(minLength:0)
        Text(summary).foregroundStyle(soft)
      }.font(.callout.weight(.medium)).lineLimit(1).minimumScaleFactor(0.83)
      HStack(spacing:9) {
        VStack(alignment:.trailing,spacing:0) {
          Text(PowerPresentation.watts(trace.ceiling))
          Spacer()
          Text(PowerPresentation.watts(trace.ceiling/2))
          Spacer()
          Text("0")
        }.font(.caption.monospacedDigit()).foregroundStyle(soft).padding(.bottom,labelHeight)
        GeometryReader { geometry in
          let width = geometry.size.width
          trace.contentShape(Rectangle())
            .onTapGesture { point in hold(trace.nearest(at:point.x,width:width)) }
            .onContinuousHover { phase in
              guard !quiet, !reduced, pin == nil else { return }
              switch phase {
              case .active(let p): cursor = trace.nearest(at:p.x,width:width)
              case .ended: cursor = nil
              }
            }
        }.padding(.bottom,labelHeight).overlay(alignment:.bottom) {
          if reference == nil {
            PlotTimeLabels(axis:trace.axis,inset:trace.inset) { sample in
              dateAt(sample.time).formatted(date:trace.axis.span >= 86_400 ? .abbreviated:.omitted,
                                            time:trace.axis.step < 60 ? .standard:.shortened)
            }
          }
        }
      }.frame(minHeight:92+labelHeight,idealHeight:106+labelHeight,maxHeight:145+labelHeight)
      if let reading,let reference,let stampLabel {
        HStack(alignment:.firstTextBaseline,spacing:4) {
          if pin == reference.time { Image(systemName:"pin.fill") }
          ViewThatFits(in:.horizontal) {
            Text(verbatim:reading).fixedSize()
            VStack(alignment:.leading,spacing:3) {
              Text(verbatim:stampLabel).foregroundStyle(soft)
              Text(verbatim:reference.text)
            }
          }
        }.font(.caption.monospacedDigit()).fixedSize(horizontal:false,vertical:true)
      }
    }
    .focusable(!points.isEmpty)
    .onChange(of:pin.map { selected in points.contains { $0.time == selected } } ?? true,initial:true) { _,present in
      if !present { hold(nil) }
    }
    .onKeyPress(.leftArrow) { move(points,forward:false); return .handled }
    .onKeyPress(.rightArrow) { move(points,forward:true); return .handled }
    .onKeyPress(.return) { hold(active?.time ?? points.last?.time); return .handled }
    .onKeyPress(.escape) { hold(nil); return .handled }
    .accessibilityElement(children:.ignore)
    .accessibilityLabel(Text(verbatim:(shared ? "Shared system power":"System power") + (hasLinked ? ", " + aiLabel : "")))
    .accessibilityValue(reading ?? summary)
    .accessibilityAdjustableAction { move(points,forward:$0 == .increment) }
    .accessibilityAction(named:pin == nil ? "Hold reading":"Release reading") {
      hold(active?.time ?? points.last?.time)
    }
    .help("Use the arrow keys to browse readings. Click or press Return to hold one. Escape clears it.")
  }
}

/// System and assigned power can overlap with device sensors. Only the
/// engine's explicit fraction is eligible for a proportional comparison.
struct MachinePowerSummary:View {
  let power:ObjectMap
  var historical = false
  var validUntil:Int?
  var sharedPower:ObjectMap?
  var onSharedSelection:((Int?) -> Void)?
  @State var pinnedTime:Int? = nil

  private var rows:[ObjectMap] { power["rows"] as? [ObjectMap] ?? [] }
  private var fraction:Double? {
    guard let value = QuotaPolicy.number(power["aiShare"])?.doubleValue, (0...1).contains(value) else { return nil }
    return value
  }

  struct Figure {
    let label:String,value:String,color:Color
    var note:String = ""
  }

  private func label(_ key:String,in panel:ObjectMap?) -> String? {
    guard let text = panel?[key] as? String,!text.isEmpty else { return nil }
    return text
  }

  /// The selected reading and the accompanying history may come from
  /// different sources. Each label travels with its own value.
  var figures:[Figure] {
    guard power["watts"] != nil || power["energy"] != nil else { return [] }
    let watts = power["watts"] as? String ?? "—"
    let energy = power["energy"] as? String
    let period = power["title"] as? String == "System energy"
    var result = [Figure(label:label("systemLabel",in:power) ?? "System",value:period ? energy ?? "—":watts,color:palette[0])]
    if let ai = rows.first(where:{ $0["title"] as? String == "AI share" }) {
      let suffix = fraction.map { ratio -> String in
        if ratio > 0 && ratio < 0.001 { return " · <0.1%" }
        if ratio > 0.999 && ratio < 1 { return " · >99.9%" }
        return " · " + ratio.formatted(.percent.precision(.fractionLength(0...1)))
      } ?? ""
      result.append(Figure(label:(label("aiLabel",in:power) ?? "AI share") + suffix,
                           value:ai["value"] as? String ?? "—",color:palette[2],note:ai["note"] as? String ?? ""))
    }
    if period {
      if energy != nil { result.append(Figure(label:"Power",value:watts,color:primaryText)) }
    } else if let energy {
      result.append(Figure(label:label("energyLabel",in:power) ?? "Last hour",value:energy,color:primaryText))
    } else if let shared = sharedPower?["energy"] as? String {
      let title = label("energyLabel",in:sharedPower).map { "Shared · " + $0 } ?? "Shared energy"
      result.append(Figure(label:title,value:shared,color:primaryText))
    }
    return result
  }

  private func figure(_ item:Figure,inline:Bool) -> some View {
    let name = Text(verbatim:item.label).font(.caption.weight(.medium)).foregroundStyle(soft)
    let value = Text(verbatim:item.value).font(.system(size:inline ? 17:21,weight:.semibold)).monospacedDigit()
      .tracking(-0.4).foregroundStyle(item.color)
    return Group {
      if inline {
        HStack(alignment:.firstTextBaseline,spacing:8) {
          name.fixedSize(horizontal:false,vertical:true)
          Spacer(minLength:0)
          value.fixedSize()
        }
      } else {
        VStack(alignment:.leading,spacing:3) { name; value }.fixedSize()
      }
    }
    .accessibilityElement(children:.ignore)
    .accessibilityLabel(Text(verbatim:item.label))
    .accessibilityValue(Text(verbatim:item.value == "—" ? "Unavailable":item.value))
    .help(item.note)
  }

  private var totals:some View {
    let values = figures
    return VStack(alignment:.leading,spacing:9) {
      ViewThatFits(in:.horizontal) {
        HStack(alignment:.firstTextBaseline,spacing:10) {
          ForEach(values.indices,id:\.self) { i in
            if i > 0 { Spacer(minLength:0) }
            figure(values[i],inline:false)
          }
        }
        VStack(alignment:.leading,spacing:4) {
          ForEach(values.indices,id:\.self) { i in figure(values[i],inline:true) }
        }
      }.frame(maxWidth:.infinity,alignment:.leading)
      if let fraction {
        GeometryReader { geo in
          ZStack(alignment:.leading) {
            Rectangle().fill(palette[0].opacity(0.45))
            Rectangle().fill(palette[2]).frame(width:geo.size.width*fraction)
          }.clipShape(Capsule())
        }.frame(height:6).accessibilityHidden(true)
      }
    }
  }
  private var breakdown:some View {
    let items = rows.filter { $0["title"] as? String != "AI share" }
    return Grid(alignment:.leading,horizontalSpacing:12,verticalSpacing:6) {
      ForEach(items.indices,id:\.self) { index in
        let row = items[index]
        GridRow {
          Text(verbatim:row["title"] as? String ?? "—").fontWeight(.medium)
          Text(verbatim:row["value"] as? String ?? "—").monospacedDigit().gridColumnAlignment(.trailing)
          Text(verbatim:row["note"] as? String ?? "").foregroundStyle(soft)
            .frame(maxWidth:.infinity,alignment:.leading)
        }.accessibilityElement(children:.combine)
      }
    }.font(.callout).fixedSize(horizontal:false,vertical:true)
  }

  private var source:some View {
    TimelineView(.periodic(from:.now,by:10)) { clock in
      let past = historical || (validUntil ?? Int.max) <= stamp(clock.date)
      let source = power["source"] as? String ?? ""
      let label = past ? "Historical observation · " : pinnedTime == nil ? "" : "Latest reading · "
      Text(verbatim:label + source)
        .font(.callout).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
    }
  }
  private var title:some View {
    HStack(spacing:7) {
      Image(systemName:"bolt.fill").foregroundStyle(palette[1]).accessibilityHidden(true)
      Text(verbatim:power["title"] as? String ?? "System power").font(.headline)
        .accessibilityAddTraits(.isHeader)
    }.fixedSize()
  }
  @ViewBuilder private var readings:some View {
    let own = power["chart"] as? ObjectMap
    if let chart = own ?? sharedPower?["chart"] as? ObjectMap, !PerformancePoint.readings(chart).isEmpty {
      let ai = label("aiLabel",in:own == nil ? sharedPower:power) ?? "Linked to AI"
      let plot = PerformancePowerTrend(chart:chart,shared:own == nil,aiLabel:ai,
                                       onSelection:own == nil ? onSharedSelection:nil,pin:$pinnedTime)
      ViewThatFits(in:.horizontal) {
        HStack(alignment:.center,spacing:20) {
          VStack(alignment:.leading,spacing:13) { totals; breakdown }
            .frame(minWidth:346,maxWidth:427)
          plot.frame(minWidth:302)
        }
        VStack(alignment:.leading,spacing:12) { totals; plot; breakdown }
      }
    } else {
      ViewThatFits(in:.horizontal) {
        HStack(spacing:20) {
          totals.frame(minWidth:204,maxWidth:296)
          breakdown.frame(minWidth:307)
        }
        VStack(alignment:.leading,spacing:12) { totals; breakdown }
      }
    }
  }
  var body:some View {
    let coverage = ["scope","coverage"].compactMap { power[$0] as? String }.filter { !$0.isEmpty }
    VStack(alignment:.leading,spacing:11) {
      ViewThatFits(in:.horizontal) {
        HStack(spacing:12) { title; Spacer(minLength:0); source }
        VStack(alignment:.leading,spacing:5) { title; source }
      }
      if power["watts"] != nil || power["energy"] != nil { readings }
      VStack(alignment:.leading,spacing:4) {
        if !coverage.isEmpty { Text(verbatim:coverage.joined(separator:" · ")) }
        if let sharedPower, let basis = sharedPower["source"] as? String,
           let span = sharedPower["coverage"] as? String {
          Text(verbatim:"Shared history · " + basis + " · " + span)
        }
        ForEach(Array((power["notes"] as? [String] ?? []).enumerated()),id:\.offset) { _,note in
          Text(verbatim:note)
        }
      }.font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
    }
    .frame(maxWidth:.infinity,alignment:.leading).modifier(Panel()).textSelection(.enabled)
  }
}
#endif
