import SwiftUI
import ServiceManagement

private struct StripMode: EnvironmentKey { static let defaultValue = false }
private extension EnvironmentValues {
  var inMetricStrip: Bool {
    get { self[StripMode.self] }
    set { self[StripMode.self] = newValue }
  }
}

struct MetricStrip<Content: View>: View {
  @ViewBuilder let content: () -> Content
  var body: some View {
    let shape = RoundedRectangle(cornerRadius:11,style:.continuous)
    HStack(spacing:1,content:content)
      .environment(\.inMetricStrip,true)
      .background(cardOutline)
      .clipShape(shape)
      .overlay(shape.strokeBorder(cardOutline).allowsHitTesting(false))
  }
}

struct Stat: View {
  @Environment(\.inMetricStrip) private var inStrip
  let title: String, value: String, detail: String, color: Color
  private let compactHeight:Bool
  init(_ title: String, _ value: String, _ detail: String, _ color: Color = accent,compactHeight:Bool = false) {
    self.compactHeight = compactHeight
    self.title = title
    self.value = value
    self.detail = detail
    self.color = color
  }
  var body: some View {
    let shape = RoundedRectangle(cornerRadius:inStrip ? 0:11,style:.continuous)
    VStack(alignment:.leading,spacing:compactHeight ? 1:4) {
      Text(title).font(.system(size:12,weight:.semibold)).foregroundStyle(soft)
      Text(value).font(.system(size:compactHeight ? 18:22,weight:.semibold)).monospacedDigit()
        .tracking(-0.4).foregroundStyle(inStrip ? primaryText : color)
      Text(detail).font(.system(size:11)).monospacedDigit().foregroundStyle(soft)
    }.lineLimit(1).minimumScaleFactor(0.75)
      .frame(maxWidth:.infinity,alignment:.leading)
      .padding(.horizontal,14).frame(height:compactHeight ? 60:80)
      .background(panelSurface,in:shape)
      .overlay { if !inStrip { shape.strokeBorder(cardOutline).allowsHitTesting(false) } }
      .accessibilityElement(children:.ignore)
      .accessibilityLabel(Text(verbatim:title))
      .accessibilityValue(Text(verbatim:[value == "—" ? "Unavailable" : value,detail].filter { !$0.isEmpty }.joined(separator:", ")))
      .help([title,value,detail].filter { !$0.isEmpty }.joined(separator:" · "))
  }
}
/// Category charts reserve a separate baseline for measured values.
/// A zero has no height above it. Missing evidence has no value at all.
enum ChartGeometry {
  static func height(_ value:Double?,peak:Double,extent:CGFloat) -> CGFloat? {
    guard let value,value.isFinite,value >= 0,peak.isFinite,peak >= value,extent > 0 else { return nil }
    return value == 0 ? 0 : extent*CGFloat(value/peak)
  }
  static func slot(_ x:CGFloat,width:CGFloat,count:Int) -> Int? {
    guard width.isFinite,width > 0,x >= 0,x <= width,count > 0 else { return nil }
    // Multiply before dividing. 140/200*90 rounds below the exact slot 63.
    return Int(exactly:(x*CGFloat(count)/width).rounded(.down)).map { min(count-1,$0) }
  }
  static func heat(_ value:Double?,peak:Double) -> Double? {
    guard let ratio = height(value,peak:peak,extent:1) else { return nil }
    return 0.18 + 0.82*sqrt(Double(ratio))
  }
  static func rate(_ bytes:Int?,_ seconds:Double?) -> Double? {
    guard let bytes,bytes >= 0,let seconds,seconds.isFinite,seconds > 0 else { return nil }
    let result = Double(bytes)/seconds
    return result.isFinite ? result:nil
  }
  static func rateLabel(_ value:Int?,_ seconds:Double?) -> String {
    rateLabel(rate(value,seconds))
  }
  static func rateLabel(_ rate:Double?) -> String {
    guard let n = rate,n >= 0,n < Double(Int.max) else { return "—" }
    return n < 1000 ? LabFormat.number(n,suffix:" B") : bytes(Int(n))
  }
  // Keep explicit failed polls on the axis. Dropping one could join two
  // valid neighbors and hide a gap shorter than the timing heuristic.
  static func timeline(_ samples:[Load],_ value:(Load) -> Double?) -> [(Int,Double)] {
    var known = false
    let points = samples.map { sample -> (Int,Double) in
      guard let n = value(sample),n.isFinite,n >= 0 else { return (sample.t,-1) }
      known = true
      return (sample.t,n)
    }
    return known ? points : []
  }
  // Period.add anchors each clock interval to the start of that civil
  // day. A non-hour offset or a short last hour must survive inspection.
  static func usageInterval(_ time:Int,step:Int,daily:Bool,using cal:Calendar = .autoupdatingCurrent) -> Range<Int> {
    let day = midnight(time,using:cal), next = midnight(time,1,using:cal)
    if daily { return day..<next }
    let width = max(1,step)
    let start = day + (time-day)/width*width
    return start..<min(next,start+width)
  }
  static func allowanceLabel(_ remaining:Double?) -> String {
    guard let remaining,(0...100).contains(remaining) else { return "—" }
    if remaining > 0,remaining < 1 { return "<1%" }
    if remaining > 99,remaining < 100 { return ">99%" }
    return "\(Int(remaining.rounded()))%"
  }
  // The three segments must partition the very same observed bytes.
  // A missing comparator, even in one contributing poll, invalidates the
  // percentage but leaves all separately measured byte totals available.
  static func writeShares(_ samples:[Load]) -> (direct:Double,child:Double,other:Double)? {
    var direct = 0.0, child = 0.0, other = 0.0
    for sample in samples {
      if sample.written == nil && sample.other == nil && sample.direct == nil && sample.children == nil { continue }
      let d = sample.direct ?? 0, c = sample.children ?? 0
      guard let linked = sample.written,let unlinked = sample.other,
            sample.storageSeconds(\.written) == sample.seconds,
            sample.storageSeconds(\.other) == sample.seconds,
            sample.direct == nil || sample.storageSeconds(\.direct) == sample.seconds,
            sample.children == nil || sample.storageSeconds(\.children) == sample.seconds,
            d >= 0,c >= 0,unlinked >= 0,d <= linked,c == linked-d else { return nil }
      direct += Double(d)
      child += Double(c)
      other += Double(unlinked)
    }
    let total = direct + child + other
    return total > 0 ? (direct/total,child/total,other/total):nil
  }
}

/// The reporter keeps the final observed timestamp within each bucket.
/// Adjacent occupied minutes can be anywhere from 1 to 119 seconds apart.
struct PlotBucket {
  let seconds:Double,origin:Double
  static let minute = PlotBucket(["bucketOrigin":0,"bucketSeconds":60])
  init?(_ chart:ObjectMap?) {
    guard let step = QuotaPolicy.number(chart?["bucketSeconds"]) as? Int,(1...4_102_444_800).contains(step),
          let start = QuotaPolicy.number(chart?["bucketOrigin"]) as? Int,(0...4_102_444_800).contains(start) else { return nil }
    seconds = Double(step)
    origin = Double(start)
  }
  func index(_ time:Double) -> Double { floor((time-origin)/seconds) }
}

/// Drawing, hit testing and keyboard navigation use the same elapsed time.
/// Pad bars by half an interval and keep lone observations in the center.
struct PlotTimeAxis<Point> {
  let points:[Point]
  private let timestamp:(Point) -> Int
  let start:Double, span:Double, step:Double
  let bars: Bool
  let bucket:PlotBucket?
  private var gap:Double { min(100,step*2.5) }

  init(_ points:[Point],bars:Bool,bucket:PlotBucket? = nil,timestamp:@escaping (Point) -> Int) {
    self.points = points
    self.bars = bars
    self.bucket = bucket
    self.timestamp = timestamp
    let first = Double(points.first.map(timestamp) ?? 0)
    let last = Double(points.last.map(timestamp) ?? 0)
    let intervals = zip(points, points.dropFirst()).prefix(64).compactMap { a, b -> Double? in
      let dt = Double(timestamp(b))-Double(timestamp(a))
      return dt > 0 ? dt:nil
    }.sorted()
    step = bucket?.seconds ?? (intervals.isEmpty ? 1 : intervals[(intervals.count - 1) / 2])
    let padding = bars || first == last ? step : 0
    start = first - padding / 2
    span = max(1, last - first + padding)
  }
  private func time(_ i:Int) -> Double { Double(timestamp(points[i])) }
  func fraction(_ i:Int) -> Double { (time(i)-start)/span }
  func connected(_ i:Int,_ j:Int) -> Bool {
    if let bucket { return bucket.index(time(j))-bucket.index(time(i)) <= 1 }
    return time(j)-time(i) <= gap
  }

  /// A short last bucket should stay distinct even when it is much
  /// narrower than the usual sampling interval.
  func width(_ i:Int) -> Double {
    var seconds = step
    if i > 0 { seconds = min(seconds,time(i)-time(i-1)) }
    if i+1 < points.count { seconds = min(seconds,time(i+1)-time(i)) }
    return max(0,seconds)/span
  }

  func nearest(_ x: Double,barFill:Double = 0.82) -> Int? {
    guard !points.isEmpty,x.isFinite else { return nil }
    let t = start + min(1,max(0,x)) * span
    var lo = 0, hi = points.count - 1
    while lo < hi {
      let mid = (lo + hi) / 2
      if time(mid) < t { lo = mid + 1 } else { hi = mid }
    }
    if let bucket {
      let instant = min(time(points.count-1),max(time(0),t))
      if abs(time(lo)-instant) < 1e-6 { return lo }
      if lo > 0,abs(time(lo-1)-instant) < 1e-6 { return lo-1 }
      let cell = bucket.index(instant)
      if lo > 0,!connected(lo-1,lo) {
        // An observation near the edge of its clock bucket can have
        // visible bar pixels on the other side. A hit on that bar still
        // names the original timestamp. Keep the blank gap unselectable.
        if bars {
          if time(lo)-instant <= span*width(lo)*barFill/2 { return lo }
          if instant-time(lo-1) <= span*width(lo-1)*barFill/2 { return lo-1 }
        }
        if bucket.index(time(lo-1)) == cell { return lo-1 }
        return bucket.index(time(lo)) == cell ? lo:nil
      }
      return lo > 0 && t-time(lo-1) <= time(lo)-t ? lo-1:lo
    }
    if lo > 0 && t-time(lo-1) <= time(lo)-t { lo -= 1 }
    // Keep missed intervals empty during hover and click as well as drawing.
    let radius = (bars ? step:gap)/2
    return abs(time(lo)-t) <= radius ? lo:nil
  }
  var labels:[Int] {
    guard points.count > 1 else { return points.isEmpty ? []:[0] }
    var slots = [0,points.count-1]
    if points.count > 5,let middle = nearest(0.5),!slots.contains(middle) { slots.append(middle) }
    return slots
  }
}

/// Endpoints take priority. Draw the middle label only at a real sample
/// near the elapsed midpoint, never halfway across a missing interval.
struct PlotTimeLabels<Point>:View {
  let axis:PlotTimeAxis<Point>
  let inset:CGFloat
  let label:(Point) -> String
  var body:some View {
    let labels = axis.labels.map { (axis.fraction($0),label(axis.points[$0])) }
    return Canvas { context,size in
      let w = size.width - 2*inset
      guard w > 0 else { return }
      var occupied = [CGRect]()
      for (fraction,stamp) in labels {
        let text = context.resolve(Text(verbatim:stamp).font(.caption2.monospacedDigit()).foregroundColor(soft))
        let width = text.measure(in:CGSize(width:1000,height:100)).width
        let x = max(width/2,min(size.width-width/2,inset+w*fraction))
        let bounds = CGRect(x:x-width/2,y:0,width:width,height:size.height)
        if width > size.width || occupied.contains(where:{ $0.intersects(bounds) }) { continue }
        context.draw(text,at:CGPoint(x:x,y:size.height/2))
        occupied.append(bounds.insetBy(dx:-6,dy:0))
      }
    }.frame(height:14).accessibilityHidden(true)
  }
}

// Samples arrive in time order. Keep the original values for precise inspection.
final class PlotSeries {
  let axis:PlotTimeAxis<(Int,Double)>
  let peak:Double,high:Double
  var points:[(Int,Double)] { axis.points }
  var bars:Bool { axis.bars }
  var step:Double { axis.step }
  var span:Double { axis.span }
  init(_ points: [(Int, Double)], bars: Bool, percent: Bool,bucket:PlotBucket? = nil) {
    axis = PlotTimeAxis(points,bars:bars,bucket:bucket) { $0.0 }
    peak = points.lazy.map { $0.1 }.max() ?? 0
    high = percent ? max(100,peak) : (peak > 0 ? peak:1)
  }
  var inset:CGFloat { bars ? 0 : 2.5 }
  func fraction(_ i:Int) -> Double { axis.fraction(i) }
  func fraction(at x:CGFloat,width:CGFloat) -> Double {
    (x-inset)/max(1,width-2*inset)
  }
  func nearest(_ x:Double) -> Int? { axis.nearest(x) }
  func connected(_ i:Int,_ j:Int) -> Bool {
    points[i].1 >= 0 && points[j].1 >= 0 && axis.connected(i,j)
  }
}

// Hover moves the overlay independently of the chart, even with months of history.
struct PlotSurface: View, Equatable {
  let series: PlotSeries, color: Color
  static func == (a: Self, b: Self) -> Bool { a.series === b.series && a.color == b.color }
  var body: some View {
    Canvas { ctx, size in
      let w = size.width-2*series.inset, h = size.height-2*series.inset
      guard w > 0 && h > 0 else { return }
      ctx.translateBy(x:series.inset,y:series.inset)
      var grid = Path()
      for n in 0...4 {
        let y = CGFloat(n) * h / 4
        grid.move(to: CGPoint(x: 0, y: y))
        grid.addLine(to: CGPoint(x: w, y: y))
      }
      ctx.stroke(grid, with: .color(.white.opacity(0.1)), lineWidth: 1)
      let points = series.points
      func point(_ i: Int) -> CGPoint {
        CGPoint(x: w * series.fraction(i), y: h * (1 - min(1, max(0, points[i].1 / series.high))))
      }
      if series.bars {
        var bars = Path()
        for i in points.indices where points[i].1 < 0 {
          let p = point(i)
          let width = w * series.axis.width(i) * 0.82
          ctx.fill(Path(CGRect(x:p.x-width/2,y:h-3,width:width,height:3)),with:.color(.orange))
        }
        for i in points.indices where points[i].1 > 0 {
          let p = point(i)
          let width = w * series.axis.width(i) * 0.82
          let rect = CGRect(x: p.x - width / 2, y: p.y, width: width, height: h - p.y)
          bars.addRoundedRect(in: rect, cornerSize: CGSize(width: min(3, width / 4), height: min(3, width / 4)))
        }
        ctx.fill(bars, with: .linearGradient(Gradient(colors:[color,color.opacity(0.5)]),
                                            startPoint:CGPoint(x:0,y:0),endPoint:CGPoint(x:0,y:h)))
        return
      }
      // Preserve extrema in each horizontal pixel. Never connect across unsampled periods.
      var line = Path(), area = Path(), dots = Path()
      var i = 0
      while i < points.count {
        guard points[i].1 >= 0 else { i += 1; continue }
        let start = i
        let first = point(i)
        line.move(to: first)
        area.move(to: CGPoint(x: first.x, y: h))
        area.addLine(to: first)
        repeat {
          let column = Int(series.fraction(i) * w)
          let entry = i
          var low = i, high = i
          i += 1
          while i < points.count && Int(series.fraction(i) * w) == column
            && series.connected(i-1,i) {
            if points[i].1 < points[low].1 { low = i }
            if points[i].1 > points[high].1 { high = i }
            i += 1
          }
          // Keep the entry and exit values too. Otherwise a peak crowded
          // into one column can extend into a long gap before its neighbor.
          if entry != start,entry < min(low,high) {
            line.addLine(to:point(entry))
            area.addLine(to:point(entry))
          }
          let a = point(min(low, high))
          line.addLine(to: a)
          area.addLine(to: a)
          if low != high {
            let b = point(max(low, high))
            line.addLine(to: b)
            area.addLine(to: b)
          }
          if i-1 > max(low,high) {
            line.addLine(to:point(i-1))
            area.addLine(to:point(i-1))
          }
        } while i < points.count && series.connected(i-1,i)
        if i == start + 1 {
          dots.addEllipse(in: CGRect(x: first.x - 2, y: first.y - 2, width: 4, height: 4))
        }
        area.addLine(to: CGPoint(x: point(i-1).x, y: h))
        area.closeSubpath()
      }
      ctx.fill(area, with: .linearGradient(
        Gradient(colors: [color.opacity(0.34), color.opacity(0.02)]), startPoint: .zero,
        endPoint: CGPoint(x: 0, y: h)))
      ctx.stroke(line, with: .color(color), lineWidth: 1.7)
      ctx.fill(dots, with: .color(color))
    }
  }
}

/// Separate from PlotSurface so pointer movement never redraws the history.
struct PlotSelection:View {
  let series:PlotSeries
  let pinned:Int?
  let cursor:Int?
  var body:some View {
    Canvas { context,size in
      let w = size.width-2*series.inset, h = size.height-2*series.inset
      guard w > 0,h > 0 else { return }
      context.translateBy(x:series.inset,y:series.inset)
      if let pinned {
        let width = max(3,w*series.axis.width(pinned))
        let x = w*series.fraction(pinned)
        let band = CGRect(x:x-width/2,y:0,width:width,height:h)
        context.fill(Path(band.intersection(CGRect(x:0,y:0,width:w,height:h))),with:.color(accent.opacity(0.28)))
      }
      if let cursor {
        let x = w*series.fraction(cursor)
        var line = Path()
        line.move(to:CGPoint(x:x,y:0))
        line.addLine(to:CGPoint(x:x,y:h))
        context.stroke(line,with:.color(.white.opacity(0.7)),lineWidth:1)
      }
    }.accessibilityHidden(true)
  }
}

struct Plot: View {
  let name: String, color: Color, style: String
  private let compactHeight:Bool
  private let series: PlotSeries
  private let partial: Set<Int>
  private let select: ((Int) -> Void)?
  private let selected: Int?
  @State private var cursorX: Double?
  @Environment(\.agentMeterChartValues) private var showValues
  @Environment(\.agentMeterQuietUpdates) private var quiet
  @Environment(\.agentMeterReducedMotion) private var reduced
  init(
    _ name: String, _ color: Color, _ points: [(Int, Double)], _ style: String, bars: Bool = false,
    selected: Int? = nil, partial: Set<Int> = [], compactHeight:Bool = false, bucket:PlotBucket? = nil,
    select: ((Int) -> Void)? = nil
  ) {
    self.compactHeight = compactHeight
    self.name = name
    self.color = color
    self.style = style
    self.select = select
    self.selected = selected
    self.partial = partial
    series = PlotSeries(points,bars:bars,percent:style == "%",bucket:bucket)
  }
  func label(_ n: Double) -> String {
    if n < 0 || !n.isFinite { return "Unknown" }
    if style == "number" { return LabFormat.number(n) }
    if style == "usd" { return APICost.usd(n / 1e6) }
    if style == "gpu" { return gpuText(n) + " ms/s" }
    if style == "W" { return PowerPresentation.watts(n) }
    if style == "Wh" { return PowerPresentation.energy(n) }
    if style == "%" { return pct(n) }
    if style == "B/s",n < 1000 { return LabFormat.number(n,suffix:" B/s") }
    if style == "B" || style == "B/s" {
      guard n < Double(Int.max) else { return "Unknown" }
      return bytes(Int(n)) + (style == "B/s" ? "/s" : "")
    }
    return n.formatted(.number.precision(.fractionLength(0)))
  }
  func stampLabel(_ t: Int) -> String {
    dateAt(t).formatted(date:.abbreviated,time:series.step < 60 || t%60 != 0 ? .standard:.shortened)
  }
  private func axisLabel(_ t: Int) -> String {
    let date = dateAt(t)
    if series.step >= 80_000 { return date.formatted(.dateTime.month(.abbreviated).day()) }
    if series.span >= 86_400 { return date.formatted(.dateTime.weekday(.abbreviated).hour()) }
    return date.formatted(date:.omitted,time:series.step < 60 ? .standard:.shortened)
  }
  func pointLabel(_ point: (Int, Double)) -> String {
    label(point.1) + (partial.contains(point.0) ? " · partial" : "")
  }
  var peakLabel: String {
    label(series.peak) + (partial.isEmpty ? "" : " · partial reporting")
  }
  // Walk actual samples so gaps in the time axis never trap keyboard or
  // VoiceOver navigation on the same point.
  func nextIndex(from current:Int?, forward:Bool) -> Int? {
    let points = series.points
    guard !points.isEmpty else { return nil }
    let position = current ?? selected.flatMap { time in points.firstIndex { $0.0 == time } }
    if forward { return min(points.count-1,(position ?? -1)+1) }
    return max(0,(position ?? points.count)-1)
  }
  private func move(from index:Int?, forward:Bool) {
    if let i = nextIndex(from:index,forward:forward) { cursorX = series.fraction(i) }
  }
  private func tick(_ value:Double) -> String {
    if style == "%" { return value.formatted(.number.precision(.fractionLength(0...1))) + "%" }
    if style == "n",value < Double(Int.max) { return compact(Int(value.rounded())) }
    if value == 0 { return "0" }
    return label(value)
  }
  var body: some View {
    let points = series.points
    let pinned = selected.flatMap { stamp in points.firstIndex { $0.0 == stamp } }
    let index = cursorX.flatMap { series.nearest($0) } ?? pinned
    let reading = index.map { stampLabel(points[$0].0) + "  ·  " + pointLabel(points[$0]) }
    let latest = showValues ? points.last.map { "Latest " + pointLabel($0) + " · " } ?? "" : ""
    let summary = latest + (name.hasSuffix("· mean") ? "Peak mean  " : "Peak  ") + peakLabel
    let labelHeight:CGFloat = compactHeight ? 17:21
    VStack(alignment: .leading, spacing: compactHeight ? 3:7) {
      HStack {
        Circle().fill(color).frame(width:7,height:7).accessibilityHidden(true)
        Text(name).font(.system(size:13,weight:.semibold))
        Spacer()
        if let reading {
          Text(reading).foregroundStyle(color)
        } else if !points.isEmpty {
          Text(summary).foregroundStyle(soft)
        }
      }.font(.caption).lineLimit(showValues ? 2:1).minimumScaleFactor(showValues ? 0.90:0.72)
      HStack(spacing: 6) {
        if series.peak > 0 || style == "%" {
          VStack(alignment: .trailing, spacing: 0) {
            Text(tick(series.high))
            Spacer()
            if !compactHeight && series.high >= 2 { Text(tick(series.high/2)) }
            Spacer()
            Text(tick(0))
          }.font(.caption2.monospacedDigit()).foregroundStyle(soft)
            .lineLimit(1).minimumScaleFactor(0.75).frame(maxWidth:56,alignment:.trailing)
            .padding(.bottom,labelHeight)
        }
        GeometryReader { proxy in
          PlotSurface(series: series, color: color).equatable()
            .overlay { PlotSelection(series:series,pinned:pinned,cursor:index) }
            .overlay {
              if points.isEmpty { Text("Waiting for samples").font(.caption).foregroundStyle(soft) }
            }.contentShape(Rectangle()).onTapGesture { point in
              if let select,let i = series.nearest(series.fraction(at:point.x,width:proxy.size.width)) {
                select(points[i].0)
              }
            }.onContinuousHover { phase in
              guard !quiet, !reduced else { return }
              switch phase {
              case .active(let p): cursorX = series.fraction(at:p.x,width:proxy.size.width)
              case .ended: cursorX = nil
              }
            }
        }.padding(.bottom,labelHeight).overlay(alignment:.bottom) {
          PlotTimeLabels(axis:series.axis,inset:series.inset) { axisLabel($0.0) }
        }
      }.frame(minHeight:labelHeight+(compactHeight ? 27:55))
    }.modifier(Panel())
      .focusable(!points.isEmpty)
      .onKeyPress(.leftArrow) { move(from:index,forward:false); return .handled }
      .onKeyPress(.rightArrow) { move(from:index,forward:true); return .handled }
      .onKeyPress(.escape) { cursorX = nil; return .handled }
      .onKeyPress(.return) {
        guard let select, let index else { return .ignored }
        select(points[index].0)
        return .handled
      }
      .accessibilityElement(children:.ignore)
      .accessibilityLabel(name)
      .accessibilityValue(reading ?? (points.isEmpty ? "Waiting for samples" : summary))
      .accessibilityAdjustableAction { move(from:index,forward:$0 == .increment) }
      .accessibilityActions {
        if let select, let index { Button("Inspect sample") { select(points[index].0) } }
      }
      .help(select == nil ? "Use the arrow keys to browse samples." :
              "Use the arrow keys to browse samples and Return to inspect one.")
  }
}

private struct AgentEvidence: View {
  let m: Meter
  var routes: [String] {
    (m.launches ?? [:]).flatMap { source, targets in
      targets.map { "\(source) → \($0.key) × \($0.value)" }
    }.sorted()
  }
  var body: some View {
    let estimates = m.estimatedByProvider
    let summary = estimates.keys.sorted().map { "\($0) \(estimates[$0]!)" }.joined(separator:"   ·   ")
    VStack(alignment:.leading,spacing:5) {
      Text(verbatim:"Estimated   \(summary.isEmpty ? "No activity detected" : summary)   ·   \(m.childCount) subagents seen in 2 min")
        .font(.callout.monospacedDigit()).foregroundStyle(accent)
      if !routes.isEmpty { Text(routes.joined(separator:"   ·   ")).font(.caption).foregroundStyle(soft) }
      Text("Uses the larger count per tool from busy or last-minute sessions plus recent subagents, or nested AI commands. Waiting jobs can still appear.")
        .font(.caption).foregroundStyle(soft)
    }
  }
}

struct SessionView: View {
  @ObservedObject var store: Store
  let d: ViewData
  func detail(_ i:Int) -> String {
    let m=d.meter
    switch i {
    case 13:
      return "\(m.busyCount) busy · \(m.jobCount) " + (m.jobCount == 1 ? "job" : "jobs") +
        " · \(m.childCount) " + (m.childCount == 1 ? "subagent" : "subagents")
    case 0: return compact(sum(m.today).uncached) + " excluding reads"
    case 3: return d.impact?.load.coreDetail ?? "Share of CPU capacity"
    case 4: return Glance.reading(18,d) + " linked processes"
    case 1: return "15 complete minutes"
    case 7,27:
      let reading = m.cacheReads()
      if let known = reading.known, let records = reading.records, records > 0 {
        return "\(known.formatted()) / \(records.formatted()) reporting"
      }
      return reading.value == nil ? "No cache reading" : "Coverage unknown"
    case 14: return m.apiCost.coverage
    case 19...22: return "Lowest fresh quota"
    case 24,25: return "Reported records only"
    default: return "Current sample"
    }
  }
  @State private var explain = false

  private func symbol(_ i:Int) -> String {
    switch i {
    case 0,1,9,11,26,27,28: return "chart.bar"
    case 2,13,15,16,17,18: return "point.3.connected.trianglepath.dotted"
    case 3: return "cpu"
    case 4: return "memorychip"
    case 5,6: return "internaldrive"
    case 7,19...22: return "gauge.with.dots.needle.50percent"
    case 14: return "dollarsign.circle"
    case 10,12,23: return "display"
    default: return "chart.xyaxis.line"
    }
  }
  private func summary(_ fields:[Int]) -> some View {
    HStack(spacing:0) {
      ForEach(fields,id:\.self) { i in
        if i != fields.first { Divider().padding(.vertical,15) }
        VStack(alignment:.leading,spacing:4) {
          HStack(spacing:6) {
            Image(systemName:symbol(i)).foregroundStyle(accent)
            Text(Glance.labels[i]).foregroundStyle(soft)
          }.font(.system(size:12,weight:.medium))
          Text(Glance.reading(i,d)).font(.system(size:24,weight:.semibold)).tracking(-0.5)
            .monospacedDigit().foregroundStyle(primaryText)
          Text(detail(i)).font(.system(size:11).monospacedDigit()).foregroundStyle(soft)
        }.lineLimit(1).minimumScaleFactor(0.72).frame(maxWidth:.infinity,alignment:.leading)
          .padding(.horizontal,16)
          .accessibilityElement(children:.combine)
          .help(Glance.labels[i]+" · "+detail(i))
      }
    }.frame(height:86)
      .background(panelSurface,in:RoundedRectangle(cornerRadius:10))
      .overlay(RoundedRectangle(cornerRadius:10).stroke(panelEdge))
  }

  private var legend: some View {
    HStack(spacing:8) {
      Text("15m excl. omits cache reads. Change compares the prior 15 minutes. * Partial reporting. — Unknown.")
        .lineLimit(1).minimumScaleFactor(0.82)
      Spacer(minLength:4)
      Button { explain.toggle() } label: {
        Label("How activity is counted",systemImage:"info.circle")
      }.buttonStyle(.plain).foregroundStyle(accent).fixedSize()
        .popover(isPresented:$explain,arrowEdge:.top) {
          VStack(alignment:.leading,spacing:10) {
            Text("Activity estimates").font(.headline)
            AgentEvidence(m:d.meter)
            Divider()
            Text("Busy uses a Codex turn, live Claude status or verified terminal job. Recent sessions have activity in the last two minutes. Subagents count toward their parent totals.")
            Text("The small session chart compares uncached tokens across the last 15 clock minutes. Each row uses its own scale. Today includes cache reads.")
            Text("Cache hit is the recorded share of input read from cache. An asterisk marks partial reporting.")
          }.frame(width:336,alignment:.leading).fixedSize(horizontal:false,vertical:true)
            .font(.callout).padding(16)
        }
    }.font(.caption).foregroundStyle(soft)
  }

  var body: some View {
    let fields = Glance.selection("dashboard")
    let traffic = !store.settings.bool(forKey:"hideTraffic")
    let processor = !store.settings.bool(forKey:"hideCPU")
    GeometryReader { proxy in
      let tight = proxy.size.height < 610
      VStack(alignment:.leading,spacing:tight ? 10:14) {
        if !fields.isEmpty { summary(fields) }
        if traffic || processor {
          HStack(spacing:12) {
            if traffic {
              Plot("Token traffic · 24h",accent,d.hourly.map { ($0.id,Double($0.value)) },"n",bars:true)
                .accessibilityLabel("Hourly tokens, last 24 hours")
            }
            if processor {
              Plot("AI CPU · \(store.chartMinutes)m",palette[0],
                   ChartGeometry.timeline(store.liveTrend(d)) { $0.machineShare },"%")
              .accessibilityLabel("AI share of CPU capacity over \(store.chartMinutes) minutes")
            }
          }.frame(height:tight ? 135:164)
        }
        LiveControls(store:store)
        LiveTable(store:store,d:d)
        legend
      }
    }
  }
}
private struct SampleInspector: View {
  @ObservedObject var store: Store
  let sample: Load
  var body: some View {
    VStack(alignment:.leading,spacing:8) {
      HStack {
        Label("Selected sample",systemImage:"scope").foregroundStyle(accent).bold()
        Text(dateAt(sample.t),format:.dateTime.month().day().hour().minute().second())
        Text("· \(duration(Int(sample.seconds.rounded()))) ending here").foregroundStyle(soft)
        Spacer()
        Button("Clear selection") { store.selectResource(nil) }
      }
      HStack(spacing:16) {
        Text("AI CPU  " + pct(sample.machineShare))
        Text("RAM  " + bytes(sample.memory))
        Text("Read  " + ChartGeometry.rateLabel(sample.storageRate(\.read)) + "/s")
        Text("Write  " + ChartGeometry.rateLabel(sample.storageRate(\.written)) + "/s")
        Text("GPU  " + gpuText(sample.aiGPUMsPerSecond) + " ms/s")
      }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
      if let traffic = store.overlap {
        Text("\(traffic.tokens.formatted()) tokens in \(traffic.records) indexed records · coincident activity only")
          .foregroundStyle(soft)
        ForEach(Array(traffic.ranked.prefix(3)),id:\.self) { key in
          let count = traffic.byModel[key] ?? 0
          HStack {
            Text(key).lineLimit(1).frame(width:235,alignment:.leading).help(key)
            ProgressView(value:Double(count),total:Double(max(1,traffic.tokens))).tint(accent)
            Text(count.formatted()).monospacedDigit().frame(width:116,alignment:.trailing)
          }
        }
      } else { Text(store.overlapNotice).foregroundStyle(soft) }
      Text(store.selectedImpact == nil ? "Only aggregates are available for this sample. Process snapshots stay in memory for up to 60 updates." :
        "The table shows processes captured at this sample. Collection continues in the background.")
        .font(.caption).foregroundStyle(soft)
    }.font(.callout).modifier(Panel())
  }
}

struct SystemView: View {
  @ObservedObject var store: Store
  let d: ViewData, disk: Bool
  @State private var gpuExpanded = false
  func series(_ samples: [Load], _ key: KeyPath<Load, Int?>) -> [(Int, Double)] {
    ChartGeometry.timeline(samples) { $0.storageRate(key) }
  }
  private var archiveGrid:PlotBucket? { store.span == "Live" ? nil:PlotBucket.minute }
  var body: some View {
    ScrollView {
      VStack(alignment:.leading,spacing:12) { sections }
    }
  }
  private func liveSummary(_ load:Load) -> ObjectMap? {
    let captured = store.selectedLoad == nil ? d.impact : store.selectedImpact
    let history = Array(d.trend.suffix(3600))
    var summary:ObjectMap?
    if let captured, captured.load.t == load.t {
      summary = FleetActivityPresentation.local(captured,platform:"macOS",disk:disk,at:epoch(),history:history)
    } else {
      summary = FleetActivityPresentation.local(load,platform:"macOS",disk:disk,at:epoch(),history:history)
    }
    // The per-minute previews respect the chart range and CPU preference.
    // Energy retains its own labeled hour of evidence.
    if !disk, let charts = summary?["charts"] as? [ObjectMap] {
      let cutoff = d.meter.updated - store.chartMinutes*60
      let cpu = store.settings.bool(forKey:"cpuChart")
      let shown = charts.compactMap { item -> ObjectMap? in
        if !cpu, item["scope"] as? String == "ai", item["style"] as? String == "%" { return nil }
        var chart = item
        chart["points"] = (item["points"] as? [ObjectMap] ?? []).filter { ($0["time"] as? Int ?? 0) >= cutoff }
        return chart
      }
      summary?["charts"] = shown
    }
    return summary
  }
  // Keep the local sample resolution and the existing sample inspector.
  // The process filters below never change the whole-machine history.
  @ViewBuilder private func hostCharts(_ samples:[Load],selection:Int?,pick:@escaping (Int)->Void) -> some View {
    let cpu = ChartGeometry.timeline(samples) { $0.systemCPU }
    let memory = ChartGeometry.timeline(samples) { $0.availableMemory.map(Double.init) }
    let reads = series(samples,\.diskRead)
    let writes = series(samples,\.diskWrite)
    let linked = !disk && samples.contains { $0.machineShare != nil || $0.memory != nil }
    let aiCPU = linked && store.settings.bool(forKey:"cpuChart")
    if !disk && (linked || !cpu.isEmpty || !memory.isEmpty || !reads.isEmpty || !writes.isEmpty) {
      PerformanceHistoryHeading(source:store.span == "Live" ? "Local observations":"Saved observations")
    }
    LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:10) {
      if !cpu.isEmpty {
        Plot("System CPU",disk ? accent:palette[0],cpu,"%",selected:selection,bucket:archiveGrid,select:pick).frame(height:136)
      }
      if aiCPU {
        Plot(store.span == "Live" ? "AI CPU · capacity" : "AI CPU · mean",palette[0],
             ChartGeometry.timeline(samples) { $0.machineShare },"%",selected:selection,bucket:archiveGrid,select:pick)
          .frame(height:136)
      }
      if !memory.isEmpty {
        Plot("Available memory (est.)",palette[3],memory,"B",selected:selection,bucket:archiveGrid,select:pick).frame(height:136)
      }
      if linked {
        Plot("AI memory",palette[3],ChartGeometry.timeline(samples) { $0.memory.map(Double.init) },
             "B",selected:selection,bucket:archiveGrid,select:pick).frame(height:136)
      }
      if !reads.isEmpty {
        Plot("Host disk reads",disk ? palette[0]:palette[2],reads,"B/s",selected:selection,bucket:archiveGrid,select:pick).frame(height:136)
      }
      if !writes.isEmpty {
        Plot("Host disk writes",palette[1],writes,"B/s",selected:selection,bucket:archiveGrid,select:pick).frame(height:136)
      }
    }
  }
  @ViewBuilder private var sections:some View {
    let live = store.span == "Live"
    let samples = live ? store.liveTrend(d) : store.period.loads
    let l = store.selectedLoad ?? d.impact?.load
    let summary = live ? l.flatMap(liveSummary) : nil
    let noAI = (summary?["sample"] as? ObjectMap)?["noAIDetected"] as? Bool == true
    let selection = store.selectedLoad?.t
    let pick: (Int) -> Void = { t in
      store.selectResource(t == selection ? nil : samples.first { $0.t == t })
    }
    let dt = samples.reduce(0) { $0 + $1.seconds }
    let writes = measuredSum(samples.map { $0.written })
    let ram = samples.compactMap { $0.peakMemoryBytes ?? $0.memory }.max()
    let clients = measuredSum(samples.map { $0.direct })
    let tools = measuredSum(samples.map { $0.children })
    let other = measuredSum(samples.map { $0.other })
    if live && l == nil {
      Text("Resource monitoring is off. Enable it in Settings.").foregroundStyle(soft)
    } else {
      if let summary { MachineResourceSummary(panel:summary) }
      if !live, !disk, let window = store.period.window,
         let power = PowerPresentation.history(samples,from:window.lowerBound,until:window.upperBound) {
        MachinePowerSummary(power:power,historical:true)
      }
      if disk {
        if !samples.isEmpty { hostCharts(samples,selection:selection,pick:pick) }
        if summary == nil {
          MetricStrip {
            Stat("AI clients", bytes(clients), "Direct writes")
            Stat("Child tools", bytes(tools), "Linked by parent PID", palette[3])
            Stat("Other sampled", bytes(other), "Other user processes", palette[1])
            Stat(
              "Device disk0", bytes(measuredSum(samples.map { $0.diskWrite })),
              "Separate disk counter", palette[0])
          }
        }
        if samples.contains(where:{ $0.read != nil || $0.written != nil }) {
          HStack {
            Plot("AI reads", palette[0], series(samples, \.read), "B/s",selected:selection,bucket:archiveGrid,select:pick)
            Plot("AI writes", accent, series(samples, \.written), "B/s",selected:selection,bucket:archiveGrid,select:pick)
          }.frame(height:141)
        }
        VStack(alignment: .leading, spacing: 7) {
          let shares = ChartGeometry.writeShares(samples)
          HStack {
            Text("Share of sampled writes").bold()
            Spacer()
            let share = shares.map { pct(100 * ($0.direct + $0.child)) + " linked to AI" } ?? "Share unavailable"
            let summary: String = "Observed \(duration(Int(dt)))   ·   \(share)"
            Text(summary).foregroundStyle(soft)
          }
          if let shares {
            GeometryReader { geo in
              HStack(spacing: 0) {
                Rectangle().fill(accent).frame(width: geo.size.width * shares.direct)
                Rectangle().fill(palette[3]).frame(width: geo.size.width * shares.child)
                Rectangle().fill(palette[1]).frame(width: geo.size.width * shares.other)
              }.clipShape(Capsule())
            }.frame(height: 7)
          } else {
            Text("A share needs paired AI and other process readings with a positive total.")
              .font(.caption).foregroundStyle(soft)
          }
          if live {
            Text("Direct " + bytes(clients) + " · Child tools " + bytes(tools) + " · Other processes " + bytes(other)
                 + " · Device disk0 " + bytes(measuredSum(samples.map { $0.diskWrite })))
              .font(.caption.monospacedDigit()).foregroundStyle(soft)
          }
          Text(
            "Process writes cover all volumes. System writes, caching and short jobs affect the separate disk total. Drive health is in Overview."
          ).font(.caption).foregroundStyle(soft)
        }.font(.callout)
      } else {
        if summary == nil { MetricStrip {
          Stat(
            live ? "AI CPU · Mac" : "Peak AI CPU",
            pct(live ? l?.machineShare : samples.compactMap { $0.peakCPUPercent ?? $0.machineShare }.max()),
            live ? (l?.coreDetail ?? "Sampling") : "Mean " + pct(Load.averageCPU(samples)))
          Stat(
            live ? "AI memory" : "Peak memory", bytes(live ? l?.memory : ram),
            live ? "Installed RAM " + bytes(l?.physical) : "Process footprints", palette[3])
          Stat(
            live ? "AI reads / sec" : "AI reads",
            live ? ChartGeometry.rateLabel(l?.storageRate(\.read)) : bytes(measuredSum(samples.map { $0.read })),
            live ? "System swap " + bytes(l?.swap) : "Observed " + duration(Int(dt)), palette[0])
          Stat(
            live ? "AI writes / sec" : "AI writes",
            live ? ChartGeometry.rateLabel(l?.storageRate(\.written)) : bytes(writes),
            live ? "Thermal · " + (l?.thermal ?? "—") : "Observed intervals", palette[1])
        } }
        if !samples.isEmpty { hostCharts(samples,selection:selection,pick:pick) }
        if live, let l {
          if !noAI { CPUContext(load: l) }
          GPUContext(store:store,load:l,samples:samples,expanded:$gpuExpanded)
        }
      }
      if let sample = store.selectedLoad {
        SampleInspector(store:store,sample:sample)
      } else if disk && !samples.isEmpty {
        Label("Click a point to inspect CPU, memory, I/O and model activity together.",systemImage:"cursorarrow.click")
          .font(.caption).foregroundStyle(soft)
      }
      if live, let impact = selection == nil ? d.impact : store.selectedImpact, !impact.rows.isEmpty {
        ProcessTable(store: store, impact: impact).frame(minHeight:360)
      } else if !live {
        HStack {
          Plot(
            disk ? "Direct writes" : "AI reads", disk ? accent:palette[2], series(samples, disk ? \.direct : \.read),
            "B/s",selected:selection,bucket:archiveGrid,select:pick)
          Plot(
            disk ? "Child writes" : "AI writes", disk ? palette[3]:palette[1],
            series(samples, disk ? \.children : \.written), "B/s",selected:selection,bucket:archiveGrid,select:pick)
        }
        Text(
          "Minute summaries begin when monitoring starts. Only sampled intervals are shown. Select Live to inspect current processes."
        ).font(.callout).foregroundStyle(soft)
      }
    }
  }
}
struct CPUContext: View {
  let load: Load
  var body: some View {
    let direct = load.share(load.directCPU)
    let children = load.share(load.childCPU)
    let system = load.systemCPU
    let residual = system.flatMap { busy in
      load.machineShare.flatMap { used in used <= busy && load.sampleSkew != true ? busy - used : nil }
    }
    VStack(spacing:6) {
      HStack(spacing:14) {
        Text("CPU · whole Mac").bold()
        Label("Clients " + pct(direct), systemImage:"circle.fill").foregroundStyle(accent)
        Label("Child tools " + pct(children), systemImage:"circle.fill").foregroundStyle(palette[3])
        Label("Other ≈ " + pct(residual), systemImage:"circle.fill").foregroundStyle(palette[0])
        Spacer()
        Text("System busy " + pct(system)).foregroundStyle(soft)
      }.lineLimit(1).minimumScaleFactor(0.76).font(.caption).monospacedDigit()
      if residual != nil {
        GeometryReader { g in
          HStack(spacing:0) {
            ForEach(Array([direct, children, residual].enumerated()),id: \.offset) { i, value in
              Rectangle().fill([accent,palette[3],palette[0]][i])
                .frame(width:g.size.width * min(1,max(0,(value ?? 0)/100)))
            }
          }.frame(width:g.size.width,alignment:.leading).background(Color.white.opacity(0.10)).clipShape(Capsule())
        }.frame(height:7)
      }
    }.help("Named clients and their descendants as shares of total CPU time. Other is system busy minus measured AI work and includes unclassified activity. Gray is idle.")
  }
}
private struct GPUContext: View {
  @ObservedObject var store: Store
  let load: Load
  let samples: [Load]
  @Binding var expanded: Bool
  var body: some View {
    let pick: (Int) -> Void = { t in
      store.selectResource(t == store.selectedLoad?.t ? nil : samples.first { $0.t == t })
    }
    let device = ChartGeometry.timeline(samples) { $0.systemGPUPercent }
    let linked = ChartGeometry.timeline(samples) { $0.aiGPUMsPerSecond }
    if load.systemGPUPercent != nil || load.aiGPUMsPerSecond != nil {
      VStack(alignment:.leading,spacing:6) {
        HStack {
          Button { expanded.toggle() } label: {
            Label("GPU",systemImage:expanded ? "chevron.down":"chevron.right").bold()
          }.buttonStyle(.plain).help(expanded ? "Hide GPU charts" : "Show GPU charts")
          Text("Sampled GPU  " + pct(load.systemGPUPercent)).foregroundStyle(palette[0])
          Text("Linked apps & tools  " + gpuText(load.aiGPUMsPerSecond) + " ms/s").foregroundStyle(palette[3])
          Spacer()
          Button("Show GPU processes") {
            store.sorting = "GPU"
            store.grouped = false
            store.processScope = "All"
            store.provider = "All clients"
            store.processSearch = ""
          }.controlSize(.small)
        }.monospacedDigit()
        if expanded && (!device.isEmpty || !linked.isEmpty) {
          HStack {
            if !device.isEmpty { Plot("Sampled GPU · Busy",palette[0],device,"%",selected:store.selectedLoad?.t,select:pick) }
            if !linked.isEmpty { Plot("Linked processes · GPU time",palette[3],linked,"gpu",selected:store.selectedLoad?.t,select:pick) }
          }.frame(height:141)
          Text("The chart covers one accelerator. Linked time includes rendering and can overlap. See Local AI for named workers.")
            .font(.caption).foregroundStyle(soft)
        }
      }
    }
  }
}

struct ProcessTable: View {
  @ObservedObject var store: Store
  let impact: Impact
  func rank(_ row: ImpactRow) -> Double {
    switch store.sorting {
    case "GPU": return row.gpuMsPerSecond ?? -1
    case "Memory": return Double(row.memory ?? -1)
    case "Reads": return Double(row.read ?? -1)
    case "Writes": return Double(row.written ?? -1)
    default: return row.cpu ?? -1
    }
  }
  func line(
    _ label: String, _ name: String, _ pid: String, _ cpu: String, _ mem: String, _ read: String,
    _ write: String, _ cores: String
  ) -> some View {
    HStack(spacing: 8) {
      Text(label).frame(width: 92, alignment: .leading)
      Text(name).frame(maxWidth: .infinity, alignment: .leading)
      Text(pid).frame(width: 63, alignment: .trailing)
      Text(cpu).frame(width: 68, alignment: .trailing)
      if store.sorting == "GPU" || store.settings.bool(forKey:"showCores") { Text(cores).frame(width:store.sorting == "GPU" ? 79 : 53,alignment:.trailing) }
      Text(mem).frame(width: 90, alignment: .trailing)
      Text(read).frame(width: 88, alignment: .trailing)
      Text(write).frame(width: 88, alignment: .trailing)
    }.lineLimit(1).monospacedDigit().padding(.horizontal, 6)
  }
  func selectionSummary(_ subset: ClientLoad) -> String {
    let cpu = pct(impact.load.share(subset.cpu))
    let ram = bytes(subset.memory)
    return "Shown  \(cpu) CPU  ·  \(ram) RAM  ·  \(subset.measuredCPU)/\(subset.count) sampled"
  }
  func ancestry(_ row: ImpactRow) -> String {
    var seen = Set<Int>()
    var path = [String]()
    var node = row
    while seen.insert(node.id).inserted {
      path.append("\(node.name) (\(node.id))")
      guard node.parent > 0 && !seen.contains(node.parent) else { break }
      guard let parent = impact.rows.first(where: { $0.id == node.parent }) else {
        path.append("Parent PID \(node.parent)")
        break
      }
      guard (parent.born ?? 0) <= (node.born ?? UInt64.max) else { break }
      node = parent
    }
    return path.reversed().joined(separator: " → ")
  }
  func description(_ row: ImpactRow) -> String {
    let source = row.child ? "Linked through PID \(row.root)" : "Matched client name"
    let cores = impact.load.coreLabel(row.cpu)
    let interval = duration(Int(impact.load.seconds.rounded()))
    let io = "\(bytes(row.read)) read, \(bytes(row.written)) written in \(interval)"
    return "\(ancestry(row))\n\(cores) cores  ·  \(source)  ·  \(io)\nGPU · \(row.gpuScope) · \(gpuText(row.gpuMsPerSecond)) ms/s"
  }
  var filteredRows: [ImpactRow] {
    let search = store.processSearch.trimmingCharacters(in:.whitespaces)
    return impact.rows.filter { row in
      if !store.grouped && store.provider != "All clients" && row.provider != store.provider { return false }
      if store.processScope == "Direct" && row.child { return false }
      if store.processScope == "Tools" && !row.child { return false }
      return search.isEmpty || row.name.localizedCaseInsensitiveContains(search)
        || row.provider.localizedCaseInsensitiveContains(search) || String(row.id) == search
    }.sorted { rank($0) == rank($1) ? $0.id < $1.id : rank($0) > rank($1) }
  }
  var body: some View {
    let l = impact.load
    let ranked = filteredRows
    let tree = store.treeMode && !store.grouped ? ProcessTree(ranked) : nil
    let rows = tree?.rows ?? ranked
    let subset = ClientLoad("Selection", rows)
    let selectedImpact = Impact(load:l, rows:rows, notes:[])
    let names = Set(impact.rows.map { $0.provider }).union([store.provider]).subtracting([
      "All clients"
    ]).sorted()
    VStack(alignment: .leading, spacing: 7) {
      HStack {
        Picker("Display",selection:Binding<Int>(
          get:{ store.grouped ? 0 : store.treeMode ? 2 : 1 },
          set:{ store.grouped = $0 == 0; store.treeMode = $0 == 2; store.details = nil }
        )) {
          Text("Apps").tag(0)
          Text("Processes").tag(1)
          Text("Tree").tag(2)
        }.labelsHidden().pickerStyle(.segmented).frame(width: 212)
        Text(String(rows.count)).foregroundStyle(soft)
        Spacer()
        if store.grouped {
          Text("Linked processes").foregroundStyle(soft)
        } else {
          Picker("Client", selection: $store.provider) {
            Text("All clients").tag("All clients")
            ForEach(names, id: \.self) { Text($0) }
          }.labelsHidden().frame(width: 145)
        }
        Picker("Sort", selection: $store.sorting) {
          ForEach(["CPU", "Memory", "Reads", "Writes", "GPU"], id: \.self) { Text($0) }
        }.pickerStyle(.segmented).labelsHidden().frame(width: 325)
      }
      HStack(spacing:10) {
        TextField("Name or PID",text:$store.processSearch).textFieldStyle(.roundedBorder).frame(maxWidth:175)
        Picker("Link", selection:$store.processScope) {
          ForEach(["All","Direct","Tools"],id: \.self) { Text($0) }
        }.pickerStyle(.segmented).labelsHidden().frame(width:166)
        Spacer()
        Text(selectionSummary(subset))
          .foregroundStyle(soft).lineLimit(1).minimumScaleFactor(0.76).font(.caption.monospacedDigit())
        if rows.count != impact.rows.count || !store.processSearch.isEmpty || store.processScope != "All" || store.provider != "All clients" {
          Button("Clear") { store.processSearch = ""; store.processScope = "All"; store.provider = "All clients" }
        }
      }.controlSize(.small)
      ScrollView {
        LazyVStack(spacing:2,pinnedViews:[.sectionHeaders]) {
          Section {
            if rows.isEmpty {
              Text(impact.rows.isEmpty
                ? "No AI processes detected. Add executable names in Settings."
                : "No processes match your filters. Choose Clear to see all processes.")
                .foregroundStyle(soft).padding()
            }
            if store.grouped {
              let clients = selectedImpact.clients(store.sorting)
              ForEach(clients) { c in
                Button {
                  store.provider = c.id
                  store.grouped = false
                } label: {
                  line(
                    c.id, "\(c.count-c.tools) direct   ·   \(c.tools) " + (c.tools == 1 ? "child" : "children"), String(c.count),
                    pct(l.share(c.cpu)), bytes(c.memory), ChartGeometry.rateLabel(c.read,l.seconds),
                    ChartGeometry.rateLabel(c.written,l.seconds), store.sorting == "GPU" ? gpuText(c.gpuMsPerSecond) : l.coreLabel(c.cpu)
                  )
                  .font(.callout).padding(.vertical, 9)
                  .background(alignment: .leading) {
                    GeometryReader { g in
                      Rectangle().fill(accent.opacity(0.13)).frame(
                        width: g.size.width * max(0, c.rank(store.sorting))
                          / max(1, clients.first?.rank(store.sorting) ?? 1))
                    }
                  }.contentShape(Rectangle())
                }.buttonStyle(.plain).help("Inspect " + c.id + " processes")
              }
            } else {
              ForEach(rows) { r in
                let selected = store.details == r.id && store.detailBirth == r.born
                let depth = tree?.depth[r.id] ?? 0
                let prefix = tree == nil ? (r.child ? "↳  " : "") : String(repeating:"   ",count:min(6,depth)) + (depth > 0 ? "↳ " : "")
                Button {
                  store.detailBirth = r.born
                  store.details = selected ? nil : r.id
                } label: {
                  line(
                    r.provider, prefix + r.name, String(r.id), pct(l.share(r.cpu)),
                    bytes(r.memory), ChartGeometry.rateLabel(r.read,l.seconds),
                    ChartGeometry.rateLabel(r.written,l.seconds), store.sorting == "GPU" ? gpuText(r.gpuMsPerSecond) : l.coreLabel(r.cpu)
                  )
                  .font(.callout).padding(.vertical, 6)
                  .background(alignment: .leading) {
                    GeometryReader { g in
                      Rectangle().fill(accent.opacity(0.095)).frame(
                        width: g.size.width * max(0, rank(r)) / max(1, ranked.first.map(rank) ?? 1))
                    }
                  }
                  .background(selected ? Color.white.opacity(0.075) : .clear).contentShape(
                    Rectangle())
                }.buttonStyle(.plain)
                if selected {
                  if let tree {
                    let branch = ClientLoad("Branch",tree.branch(r.id))
                    Text("Visible branch · \(branch.count) processes · \(pct(l.share(branch.cpu))) CPU · \(bytes(branch.memory)) RAM · \(ChartGeometry.rateLabel(branch.written,l.seconds))/s writes")
                      .font(.callout.monospacedDigit()).foregroundStyle(.white)
                  }
                  Text(description(r)).font(.caption).foregroundStyle(accent)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 5).textSelection(.enabled)
                }
              }
            }
          } header: {
            VStack(spacing:6) {
              line(
                "Client", store.grouped ? "Breakdown" : "Process", store.grouped ? "Count" : "PID", "CPU · Mac",
                "Memory", "Read/s", "Write/s", store.sorting == "GPU" ? "GPU ms/s" : "Cores"
              ).font(.caption)
                .foregroundStyle(soft)
              Divider()
            }.background(panelSurface)
          }
        }
      }
      Text(
        "100% = all \(l.cores) cores. ↳ Child tools can include manual commands. Charts cover all linked processes. Last sample · \(String(format: "%.1f",l.seconds)) s."
      ).font(.caption).foregroundStyle(soft)
    }.modifier(Panel())
  }
}
private struct UsageDetailRow: View {
  let label: String
  let usage: Report.Values?
  let total: Int
  let mode: String
  func field(_ title: String, _ value: String?, _ width: CGFloat, _ hint: String) -> some View {
    Text(usage == nil ? title : (value ?? "—"))
      .lineLimit(1).minimumScaleFactor(0.72).frame(width:width,alignment:.trailing).help(hint)
  }
  var body: some View {
    let v = usage ?? Report.Values()
    let c = v.counts
    HStack(spacing:5) {
      Text(label).lineLimit(1).truncationMode(.middle).frame(maxWidth:.infinity,alignment:.leading).help(label)
      field("Records",v.requests.formatted(),78,"Indexed usage events, which may combine several requests")
      if mode == "Cost" {
        let price = v.cost
        field("Priced",String(price.priced),64,"Records with a known model rate")
        field("Input",price.priced > 0 ? APICost.usd(price.input) : nil,80,"Fresh input excluding separately priced writes")
        field("Reads",price.priced > 0 ? APICost.usd(price.cached) : nil,76,"Cached input")
        field("Writes",price.priced > 0 ? APICost.usd(price.writes) : nil,76,"Separate cache creation charges")
        field("Output",price.priced > 0 ? APICost.usd(price.output) : nil,80,"Includes reported reasoning")
        field("API est.",price.label,94,"Standard USD rates · \(price.assumed) records assume cache duration or peak schedule")
      } else if mode == "Efficiency" {
        field("Share",pct(v.share(of:total)),64,"Share of all tokens in the selected scope")
        field("Cache hit",v.cacheLabel,76,"Recorded reads divided by all input. \(v.cacheKnown) of \(v.requests) records reported cache use.")
        field("Uncached",c.uncached.formatted(),112,"Input excluding cache reads, plus output")
        field("Avg / rec",v.averageUncached?.formatted(),90,"Mean uncached tokens per record, rounded")
        field("Peak / rec",v.value("peak-uncached")?.formatted(),96,"Largest uncached token count in a single record")
      } else if mode == "Pace" {
        field("Active min",v.activeMinutes.formatted(),78,"Clock minutes with one or more usage records")
        field("Avg / min",v.value("tokens-per-active-minute")?.formatted(),100,"Tokens per active minute")
        field("Peak / min",v.peakMinute.formatted(),100,"Most tokens in a clock minute, including cache reads")
        field("Max rec/min",v.peakRecordsMinute.formatted(),90,"Most usage records in a clock minute")
        field("Longest gap",v.longestGap.map(duration),100,"Longest interval between consecutive usage records")
      } else if mode == "Mix" {
        field("Avg input",v.value("average-input")?.formatted(),90,"Input including reads per record")
        field("Avg output",v.value("average-output")?.formatted(),90,"Output per record")
        field("Output",pct(v.outputShare),70,"Output as a share of total traffic")
        field("Thinking",pct(v.thinkingShare),83,"Share of output on records reporting thinking")
        field("Writes",pct(v.writeShare),70,"Share of fresh input on records reporting cache writes")
        field(">100k input",v.longInput.formatted(),95,"Input volume on records with over 100k input")
      } else if mode == "Peaks" {
        field("Max input",v.peakInput.formatted(),105,"Largest input including cached tokens")
        field("Max output",v.peakOutput.formatted(),90,"Largest reported output")
        field("With reads",CacheReading(v.cacheReads,known:v.cacheKnown,records:v.requests).label,88,
              "Records with a positive cache read count. " + CacheReading(v).coverageLabel)
        field(">100k in",v.longPrompts.formatted(),78,"Records over 100,000 input tokens")
        field("Peak time",v.peakAt.map { dateAt($0).formatted(date:.numeric,time:.shortened) },150,"Time of largest uncached record")
      } else {
        field("Cache reports",v.cacheKnown.formatted(),89,"Records with a cache read count, including zero")
        field("Written¹",c.write?.formatted(),108,"Reported cache creation tokens within input")
        field("Reporting",v.writesKnown.formatted(),87,"Records with a cache creation count, including zero")
        field("Thinking¹",c.reasoning?.formatted(),100,"Reported reasoning tokens within output")
        field("Reporting",v.thinkingKnown.formatted(),87,"Records with a reasoning count, including zero")
        field("Total",c.total.formatted(),112,"Input including cache reads, plus output")
      }
    }.font(.system(size:12).monospacedDigit()).foregroundStyle(usage == nil ? soft : Color.primary)
      .padding(.vertical,4)
  }
}

private struct ModelComparison: View {
  let name: String
  let usage: Report.Values
  let models: [String:Report.Values]
  let baseline: Binding<String>

  private func number(_ value:Double?,_ key:String,delta:Bool = false) -> String {
    guard let value else { return "—" }
    let precision = key == "usdPerPricedRecord" ? 7 : key == "records" ? 0 : 2
    return (delta && value > 0 ? "+" : "") + value.formatted(.number.precision(.fractionLength(0...precision)))
  }
  private func reading(_ v:Double?,_ n:Int,_ key:String,_ peak:Double,_ color:Color,records:Int) -> some View {
    VStack(alignment:.trailing,spacing:3) {
      HStack(spacing:5) {
        let partial = key == "cachePct" && n < records && v != nil
        Text(number(v,key) + (partial ? "*" : "")).bold()
        if v != nil && key != "records" {
          Text(key == "cachePct" ? "\(n.formatted()) / \(records.formatted())" : "n \(n.formatted())")
            .font(.caption2).foregroundStyle(soft)
        }
      }
      GeometryReader { g in
        Capsule().fill(.white.opacity(0.08))
        Capsule().fill(color).frame(width:peak > 0 ? g.size.width * (v ?? 0) / peak : 0)
      }.frame(height:3)
    }.frame(minWidth:120,maxWidth:.infinity,alignment:.trailing)
  }
  var body: some View {
    let choices=models.keys.filter { $0 != name }.sorted()
    let selected=choices.contains(baseline.wrappedValue) ? baseline.wrappedValue : ""
    if !choices.isEmpty {
      Picker("Compare with",selection:Binding(get:{selected},set:{baseline.wrappedValue=$0})) {
        Text("Choose another model").tag("")
        ForEach(choices,id:\.self) { Text($0).tag($0) }
      }.accessibilityLabel("Compare \(name) with another model")
      if let other=models[selected] {
        Grid(horizontalSpacing:16,verticalSpacing:9) {
          GridRow {
            Text("Same interval").foregroundStyle(soft).gridColumnAlignment(.leading)
            Text(name).foregroundStyle(accent).help(name)
            Text(selected).foregroundStyle(palette[3]).help(selected)
            Text("Difference").gridColumnAlignment(.trailing)
          }.bold().lineLimit(1).truncationMode(.middle)
          ForEach(usage.comparison(with:other),id:\.key) { r in
            let peak=max(r.left ?? 0,r.right ?? 0)
            let incomplete = r.key == "cachePct" && (usage.cachePartial || other.cachePartial)
            GridRow {
              Text(r.label)
              reading(r.left,r.leftSamples,r.key,peak,accent,records:usage.requests)
              reading(r.right,r.rightSamples,r.key,peak,palette[3],records:other.requests)
              Text(number(incomplete ? nil : r.delta,r.key,delta:true)).frame(minWidth:88,alignment:.trailing)
            }.accessibilityElement(children:.combine)
          }
        }.font(.callout.monospacedDigit()).textSelection(.enabled)
        Text("First minus second · % differences in points · n = reporting records. * Partial cache coverage. Costs are API estimates. Workloads may differ.")
          .font(.caption).foregroundStyle(soft)
      }
    }
  }
}

private struct ModelInspector: View {
  let usage: Report.Values
  @AppStorage("modelDistribution") private var dimension = 0
  @AppStorage("modelVolume") private var volume = false
  private func tile(_ title:String,_ value:String,_ note:String) -> some View {
    VStack(alignment:.leading,spacing:3) {
      Text(title).foregroundStyle(soft).font(.caption)
      Text(value).font(.system(.headline,design:.rounded)).monospacedDigit()
      Text(note).foregroundStyle(soft).font(.caption2)
    }.lineLimit(1).minimumScaleFactor(0.75).frame(maxWidth:.infinity,alignment:.leading)
  }
  private func column(_ v:ModelDistribution,_ i:Int,_ peak:Int) -> some View {
    let weighted = volume && v.dimension<3
    let n = weighted ? v.volume[i] : v.bins[i]
    let sum = weighted ? v.volume.reduce(0,+) : v.samples
    let fraction = sum == 0 ? "—" : pct(100 * Double(n) / Double(sum))
    let color = i == v.p95 ? palette[1] : accent
    return VStack(spacing:5) {
      Text(v.dimension == 0 ? compact(n) : n.formatted()).lineLimit(1).minimumScaleFactor(0.7).bold().foregroundStyle(n == 0 ? soft : .white)
      ZStack(alignment:.bottom) {
        RoundedRectangle(cornerRadius:4).fill(.white.opacity(0.05)).frame(height:52)
        RoundedRectangle(cornerRadius:4).fill(color.gradient)
          .frame(height:52*Double(n)/Double(peak))
      }
      Text(v.dimension == 0 ? (i == v.bounds.count ? ">1M" : "≤" + compact(v.bounds[i])) : v.label(i)).lineLimit(1).minimumScaleFactor(0.65)
    }.frame(maxWidth:.infinity).contentShape(Rectangle())
      .help(v.label(i) + " · " + n.formatted() + " · " + fraction + (weighted ? " of tokens" : " of reporting records") + " · " + v.bins[i].formatted() + " records")
      .accessibilityElement(children:.combine)
  }
  private func chart(_ v:ModelDistribution) -> some View {
    let peak = max(1,(volume && v.dimension<3 ? v.volume : v.bins).max() ?? 0)
    return VStack(alignment:.leading,spacing:8) {
      HStack {
        if v.dimension<3 {
          Picker("Measure",selection:$volume) {
            Text("Records").tag(false)
            Text("Tokens").tag(true)
          }.labelsHidden().pickerStyle(.segmented).frame(width:172)
        } else { Text(v.unit == "ms" ? "Records by latency" : "Records by speed").bold() }
        Spacer()
        Text(v.samples.formatted() + " / " + usage.requests.formatted() + " reporting · " + v.unit)
          .foregroundStyle(soft)
      }
      HStack(alignment:.bottom,spacing:8) {
        ForEach(v.bins.indices,id:\.self) { i in
          column(v,i,peak)
        }
      }
      HStack {
        Text("Record median  " + v.label(v.p50)).foregroundStyle(accent)
        Text("P90  " + v.label(v.p90))
        Text("P95  " + v.label(v.p95)).foregroundStyle(palette[1])
        Text("P99  " + v.label(v.p99))
        Spacer()
        Text("Min  " + v.minimum.formatted() + "    Max  " + v.maximum.formatted())
      }.help("Percentiles show the range containing the ranked record. Min and max are exact.")
    }.font(.caption.monospacedDigit())
  }
  var body: some View {
    let c = usage.cost
    VStack(alignment:.leading,spacing:12) {
      HStack(spacing:12) {
        tile("API equivalent",c.label,c.coverage)
        tile("Per priced record", c.priced == 0 ? "—" : String(format:"$%.5f",c.total/Double(c.priced)), "Excludes plan fees")
        tile("Reasoning", usage.counts.reasoning?.formatted() ?? "—", pct(usage.thinkingShare) + " of covered output")
        tile("Inputs >100k",usage.longPrompts.formatted(),usage.longInput.formatted() + " tokens incl. reads")
      }
      if let rate=usage.lastOutputTPS, let peak=usage.peakOutputTPS, let mean=usage.averageOutputTPS {
        HStack(spacing:12) {
          tile("Observed output",String(format:"%.2f tok/s",rate),"Last full minute")
          tile("Peak output rate",String(format:"%.2f tok/s",peak),"One clock minute")
          tile("Average output",String(format:"%.2f tok/s",mean),"Includes quiet minutes")
          tile("Decode speed",usage.value("decode-tps").map { $0.formatted() + " tok/s" } ?? "—",
               String(usage.known("decode-tps")) + " timed samples")
        }.help("Observed output sums all logged responses including parallel work. Decode speed uses reported evaluation time.")
      }
      if c.priced > 0 {
        HStack(spacing:12) {
          Text("Input " + APICost.usd(c.input))
          Text("Reads " + APICost.usd(c.cached))
          Text("Writes " + APICost.usd(c.writes))
          Text("Output " + APICost.usd(c.output))
          Spacer()
          Text(c.assumed.formatted() + " assumed")
        }.font(.caption.monospacedDigit()).foregroundStyle(soft)
      }
      Picker("Distribution",selection:$dimension) {
        ForEach(ModelDistribution.titles.indices,id:\.self) { d in
          Text(ModelDistribution.titles[d]).tag(d)
        }
      }.pickerStyle(.menu).fixedSize()
      if let v = usage.distribution(dimension) {
        chart(v)
      } else {
        Text("No " + ModelDistribution.titles[dimension].lowercased() + " samples in this selection.")
          .font(.callout).foregroundStyle(soft)
      }
    }.padding(12).background(ink.opacity(0.58),in:RoundedRectangle(cornerRadius:9))
  }
}

private struct TokenMix: View {
  let baseline: Binding<String>
  var peers: [String:Report.Values]?
  let key: String
  let usage: Report.Values
  let total: Int
  var body: some View {
    let c = usage.counts
    let amounts = [c.fresh,c.cached,c.output]
    let labels = [c.fresh.formatted(),CacheReading(usage).label,c.output.formatted()]
    let names = ["Input excl. reads","Cache reads","Output"]
    let colors = [accent,palette[3],palette[1]]
    VStack(alignment:.leading,spacing:9) {
      HStack {
        Text(key).font(.headline).textSelection(.enabled)
        Spacer()
        Text(pct(usage.share(of:total)) + " of selected traffic").foregroundStyle(soft)
      }
      GeometryReader { g in
        HStack(spacing:0) {
          ForEach(0..<3,id:\.self) { i in
            Rectangle().fill(colors[i].gradient)
              .frame(width:g.size.width * Double(amounts[i]) / Double(max(1,c.total)))
              .help(names[i] + " · " + labels[i])
          }
        }.clipShape(Capsule())
      }.frame(height:10)
      HStack(spacing:16) {
        ForEach(0..<3,id:\.self) { i in
          HStack(spacing:5) {
            Circle().fill(colors[i]).frame(width:8,height:8)
            Text(names[i]).foregroundStyle(soft)
            Text(labels[i]).bold()
          }
        }
      }.font(.callout.monospacedDigit()).textSelection(.enabled)
      Text("\(usage.requests.formatted()) records   ·   \(usage.cacheLabel) cached input   ·   \(usage.peakUncached.formatted()) peak uncached   ·   \(usage.averageUncached?.formatted() ?? "—") avg. uncached")
        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        .help(CacheReading(usage).coverageLabel)
      if let peers {
        ModelComparison(name:key,usage:usage,models:peers,baseline:baseline)
        ModelInspector(usage:usage)
      }
      if !usage.samples.isEmpty {
        LazyVGrid(columns:[GridItem(.adaptive(minimum:160),alignment:.leading)], alignment:.leading) {
          ForEach(Report.extras.filter { usage.known($0) > 0 },id:\.self) { k in
            let label: String = usageLabels[k] ?? k
            let reading: String = usage.value(k)?.formatted() ?? "—"
            VStack(alignment:.leading) {
              Text(label).foregroundStyle(soft)
              Text(verbatim:"\(reading) · \(usage.known(k)) samples")
            }.font(.caption.monospacedDigit())
          }
        }
      }
      if let at = usage.peakMinuteAt {
        let timestamp = dateAt(at).formatted(date:.abbreviated,time:.shortened)
        let peak = usage.peakMinute.formatted()
        let minutes = usage.activeMinutes.formatted()
        Text(verbatim:"Busiest minute  \(timestamp)  ·  \(peak) tokens  ·  \(minutes) active minutes in range")
          .font(.caption.monospacedDigit()).foregroundStyle(accent)
      }
      if let first = usage.firstEvent, let last = usage.lastEvent {
        HStack {
          Text("First  " + dateAt(first).formatted(date:.abbreviated,time:.standard))
          Spacer()
          Text("Last  " + dateAt(last).formatted(date:.abbreviated,time:.standard))
          Spacer()
          Text("Peak output  " + usage.peakOutput.formatted())
        }.font(.caption.monospacedDigit()).foregroundStyle(soft)
      }
    }.padding(12).background(.white.opacity(0.048),in:RoundedRectangle(cornerRadius:10))
  }
}

struct HistoryView: View {
  @ObservedObject var store: Store
  var pinned = false
  var compactHeight = false
  private var families: [String] {
    Array(Set(sources.indices.filter { sources[$0].enabled }.map { Report.family($0) })).sorted()
  }
  var metricKey: String? {
    store.value == "Cache reads" ? "cached" : usageLabels.first(where: { $0.value == store.value })?.key
  }
  var cacheMetric: Bool { ["cached","cache-reads","cache-rate"].contains(metricKey ?? "") }
  func score(_ v: Report.Values) -> Int {
    if let key = metricKey { return v.value(key) ?? -1 }
    switch store.value {
    case "Uncached": return v.counts.uncached
    case "Input": return v.counts.fresh
    case "Output": return v.counts.output
    case "Records": return v.requests
    case "Peak / record": return v.peakUncached
    case "Peak / min": return v.peakMinute
    case "Avg output": return v.value("average-output") ?? 0
    case "Long input": return v.longInput
    case "Active minutes": return v.activeMinutes
    default: return v.counts.total
    }
  }
  func grouped(_ p: Period) -> [String: Report.Values] {
    switch store.group {
    case "Models": return p.models
    case "Sessions": return p.sessions
    case "Days": return Dictionary(p.days.map { (dayKey($0.key), $0.value) }, uniquingKeysWith: { a,_ in a })
    case "Accounts": return p.accounts
    default: return p.families
    }
  }
  @ViewBuilder func row(_ name: String, _ v: Report.Values?, _ total: Int) -> some View {
    if store.historyDetail == "Rank" {
      let metric = metricKey
      let known = metric.map { v?.known($0) ?? 0 } ?? (v?.requests ?? 0)
      let n = v.map(score) ?? -1
      let suffix = (store.value.hasSuffix("%") ? "%" : "") + (cacheMetric && v?.cachePartial == true ? "*" : "")
      let amount = store.value == "API cost" ? (v?.cost.label ?? "—") : n < 0 ? "—" : n.formatted() + suffix
      HStack {
        Text(name).lineLimit(1).truncationMode(.middle).help(name)
        Spacer()
        Text(v == nil ? store.value : amount).frame(width:150,alignment:.trailing).foregroundStyle(accent)
        Text(v == nil ? "Reporting / records" : String(known) + " / " + String(v?.requests ?? 0))
          .frame(width:140,alignment:.trailing)
        Text(v == nil ? "All tokens" : (v?.counts.total.formatted() ?? "—")).frame(width:130,alignment:.trailing)
        Text(v == nil ? "Share" : pct(v?.share(of:total))).frame(width:68,alignment:.trailing)
      }.font(.system(size:12).monospacedDigit()).padding(.vertical,4)
    } else if store.historyDetail == "Tokens" {
      UsageRow(label:name,c:v?.counts,color:v == nil ? soft : .white,coverage:v)
    } else {
      UsageDetailRow(label:name,usage:v,total:total,mode:store.historyDetail)
    }
  }
  func plot(_ p: Period,using cal:Calendar = .autoupdatingCurrent) -> [(Int, Double)] {
    let hourly = !p.dailyChart
    let values = hourly ? p.hours : p.days
    guard let a = values.keys.min(), let b = values.keys.max() else { return [] }
    var result = [(Int, Double)]()
    let unknown = metricKey != nil || store.value == "Avg output"
    var t = a, dayEnd = midnight(a,1,using:cal)
    while t <= b && result.count < 10000 {
      result.append((t, Double(values[t].map(score) ?? (unknown ? -1 : 0))))
      guard dayEnd > t else { break }
      t = hourly ? min(t+max(1,p.step),dayEnd) : dayEnd
      if t == dayEnd && t <= b { dayEnd = midnight(t,1,using:cal) }
    }
    return result
  }
  func partialSlots(_ p: Period) -> Set<Int> {
    let cost = metricKey == "api-microusd"
    guard cacheMetric || cost else { return [] }
    return Set((p.dailyChart ? p.days : p.hours).compactMap { time,usage in
      let partial = cost ? usage.cost.priced > 0 && usage.cost.priced < usage.requests : usage.cachePartial
      return partial ? time:nil
    })
  }
  var body: some View {
    let series = store.usageScope == store.period.scope && store.modelFilter == store.period.model ? store.period : Period()
    let p = store.timeFilter == nil ? series : store.narrowed
    let total = p.overall.counts
    let values = grouped(p)
    let sorted = values.keys.sorted {
      if store.group == "Days" { return $0 > $1 }
      let lhs = score(values[$0]!), rhs = score(values[$1]!)
      return lhs == rhs ? $0 < $1 : lhs > rhs
    }
    let peak = Double(max(1, values.values.map(score).max() ?? 0))
    MetricStrip {
      Stat("Total tokens", compact(total.total), p.overall.requests == 1 ? "1 record" : p.overall.requests.formatted() + " records",compactHeight:compactHeight)
      Stat("Excluding reads", compact(total.uncached), "Input + output", palette[0],compactHeight:compactHeight)
      Stat(
        "Cache reads", CacheReading(p.overall).compactLabel,
        p.overall.cacheLabel + " of input",
        palette[3],compactHeight:compactHeight).help(CacheReading(p.overall).coverageLabel)
      Stat("Output", compact(total.output), p.sessions.count == 1 ? "1 session" : p.sessions.count.formatted() + " sessions", palette[1],compactHeight:compactHeight)
    }
    HStack {
      if !pinned {
        Picker("Scope",selection:$store.usageScope) {
          Text("All providers").tag("*")
          Section("Providers") {
            ForEach(families,id:\.self) { family in Text(family).tag("p/" + family) }
          }
          Section("Accounts") {
            ForEach(sources.indices.filter { sources[$0].enabled },id:\.self) { i in
              Text(providers[i] + " · " + keys[i]).tag("a/" + keys[i])
            }
          }
        }.frame(maxWidth:200).onChange(of:store.usageScope) { _,_ in
          store.modelFilter = "*"; store.timeFilter = nil; store.reload()
        }
      }
      Picker("Model",selection:$store.modelFilter) {
        Text("All models").tag("*")
        ForEach(series.modelNames.union([store.modelFilter]).filter { $0 != "*" }.sorted(), id: \.self) { Text($0).tag($0) }
      }.labelsHidden().frame(maxWidth:182).onChange(of:store.modelFilter) { _,_ in
        store.timeFilter = nil; store.reload()
      }
      Picker("Chart & rank",selection:$store.value) {
        ForEach(["Total","Uncached","Input","Cache reads","Output","Records","Peak / record","Peak / min","Avg output","Long input","Active minutes"] + usageLabels.values.sorted(),id:\.self) { Text($0) }
      }.frame(width:220).onChange(of:store.value) { _,_ in store.historyDetail = "Rank" }
      Spacer()
      if store.span == "Today" || store.span == "Last 5 hours"
        || (store.span == "Custom" && stamp(store.to) - stamp(store.from) < 86400)
      {
        Picker("Interval", selection: $store.interval) {
          ForEach(["Auto", "1m", "5m", "15m", "1h"], id: \.self) { Text($0) }
        }.frame(width: 142).onChange(of: store.interval) { _, _ in store.timeFilter = nil; store.reload() }
      } else if p.overall.requests > 0 {
        Text(dayKey(p.first) + " – " + dayKey(p.last)).font(.caption).foregroundStyle(soft)
      }
    }
    Plot(
      store.value + " · " + (series.dailyChart ? "daily" : duration(series.step)) + " · click to inspect", accent,
      plot(series), store.value == "API cost" ? "usd" : store.value.hasSuffix("%") ? "%" : "n", bars:true, selected:store.timeFilter.map { range in
        ChartGeometry.usageInterval(range.lowerBound,step:series.step,daily:series.dailyChart).lowerBound
      }, partial:partialSlots(series),compactHeight:compactHeight
    ) { t in
      let interval = ChartGeometry.usageInterval(t,step:series.step,daily:series.dailyChart)
      store.inspect(store.timeFilter?.lowerBound == max(t,series.window?.lowerBound ?? t) ? nil : interval)
    }.frame(height:compactHeight ? 94:134)
    if let range = store.timeFilter {
      HStack {
        Text("Inspecting " + dateAt(range.lowerBound).formatted(date:.abbreviated,time:.shortened) + " – " + dateAt(range.upperBound).formatted(date:.abbreviated,time:.shortened))
        Text(p.notice).foregroundStyle(.orange)
        Spacer()
        Button("Full range") { store.inspect(nil) }
      }.font(.callout).foregroundStyle(accent)
    }
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        if pinned {
          Text(store.group == "Days" ? "Daily breakdown" : store.group).font(.headline)
          Text(String(values.count)).foregroundStyle(soft)
        } else {
          Picker("Breakdown", selection: $store.group) {
            ForEach(["Providers", "Accounts", "Models", "Sessions", "Days"], id: \.self) { Text($0) }
          }.pickerStyle(.segmented).labelsHidden().frame(width: 415)
        }
      Spacer()
      Button("API est. " + p.overall.cost.label) { store.historyDetail = "Cost" }
        .buttonStyle(.plain).foregroundStyle(accent).help(p.overall.cost.coverage + " · Standard USD rates, excludes subscriptions. Show cost breakdown.")
      Picker("Details",selection:$store.historyDetail) {
        ForEach(["Rank","Tokens","Cost","Efficiency","Coverage","Peaks","Pace","Mix"],id:\.self) { Text($0) }
      }.labelsHidden().frame(width:142)
      }
      ScrollView {
        LazyVStack(spacing:3,pinnedViews:[.sectionHeaders,.sectionFooters]) {
          Section {
            if values.isEmpty {
              Text(store.loading ? "Reading index…" : "No recorded activity in this range.")
                .foregroundStyle(soft).padding()
            }
            ForEach(sorted, id: \.self) { key in
              if let c = values[key] {
                let id = store.usageScope + "/" + store.group + "/" + key
                let open = store.expandedUsage == id
                let title = store.group == "Sessions" ? store.data?.names[key] : nil
                let display = title.map { $0 + " · " + key } ?? key
                Button {
                  store.expandedUsage = open ? nil : id
                } label: {
                  row((open ? "▾  " : "▸  ") + display,c,total.total).padding(.vertical,3)
                    .background(alignment: .leading) {
                      GeometryReader { g in
                        RoundedRectangle(cornerRadius:5).fill(accent.opacity(open ? 0.22 : 0.10))
                          .frame(width:g.size.width * Double(max(0,score(c))) / peak)
                      }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help(open ? "Collapse " + key : "Inspect token mix for " + key)
                if open { TokenMix(baseline:$store.comparisonModel,peers:store.group == "Models" ? values : nil,key:display,usage:c,total:total.total) }
              }
            }
          } header: {
            VStack(spacing:4) {
              row(store.group,nil,total.total)
              Divider()
            }.background(panelSurface)
          } footer: {
            VStack(spacing:4) {
              Divider()
              row("Total",p.overall,total.total).bold().textSelection(.enabled)
            }.background(panelSurface)
          }
        }
      }
      if let key = metricKey {
        let reading = key == "api-microusd" ? p.overall.cost.label : (p.overall.value(key)?.formatted() ?? "—")
        let coverage = "\(p.overall.known(key)) of \(p.overall.requests)"
        Text(verbatim:"Chart & rank · \(store.value)    \(reading)    ·    \(coverage) records report it. Orange bars indicate unknown values.")
          .font(.caption).foregroundStyle(accent)
      }
      Text(store.historyDetail == "Cost"
        ? "Estimated USD at standard API rates. * Partial. — No priced records. Excludes plan fees, tools and discounts. Unspecified cache writes use short retention."
        : store.historyDetail == "Rank"
        ? "Rank uses the chart metric. Share uses all selected tokens. * Partial reporting. — Unknown. Timings use matched records only."
        : store.historyDetail == "Pace"
        ? "A minute counts once if any records arrived. Peak includes cache reads. Gaps measure silence between records, not idle time."
        : store.historyDetail == "Mix"
        ? "Thinking and writes use reporting records only. See Coverage for counts. >100k input sums all input in those records."
        : store.historyDetail == "Efficiency"
        ? "Share uses total traffic. Cache hit uses input. * Partial reporting. — Unknown. Average and peak exclude cache reads."
        : store.historyDetail == "Peaks"
        ? "Max input includes cache reads. Peak time is the largest uncached record. * Partial reporting. — Unknown."
        : store.historyDetail == "Coverage"
        ? "Reporting counts records with that field, including explicit zeros. ¹ Subsets count only reported tokens. — means unknown."
        : "¹ Subset of input or output. * Partial reporting. — Unknown. See Coverage for reporting counts. Totals use indexed activity.")
        .font(.caption).foregroundStyle(soft)
    }.modifier(Panel())
  }
}
extension Counts {
  static func + (a: Counts, b: Counts) -> Counts {
    var result = a
    result += b
    return result
  }
}
private struct ResetOutlook:View {
  let meter:Meter
  let now:Int

  private func window(_ sample:Sample) -> some View {
    let index = sample.provider
    let row = ProviderAllowance(meter,provider:index,minutes:sample.minutes,at:now)
    return VStack(alignment:.leading,spacing:4) {
      HStack(alignment:.firstTextBaseline,spacing:10) {
        Text(verbatim:providers[index] + " · " + row.label).foregroundStyle(palette[index])
        Text(verbatim:row.balance)
        if let remaining = row.remaining {
          QuotaBar(kind:sources[index].kind,left:remaining).frame(maxWidth:115)
        }
        Spacer(minLength:0)
        if let pace = row.pace {
          Text(verbatim:pace.pattern?.title ?? pace.title).fontWeight(.semibold)
            .foregroundStyle(pace.pattern?.tint ?? pace.tint)
        }
        if let reset = row.reset { Text(verbatim:reset).foregroundStyle(soft) }
      }
      if let pace = row.pace,let usual = pace.pattern {
        Text(verbatim:usual.context + " · " + pace.recentTitle).font(.caption).foregroundStyle(soft)
      }
      HStack(alignment:.firstTextBaseline) {
        Text(verbatim:[row.source,row.pace?.detail ?? (row.remaining == nil ? row.hint : "Pace unavailable")]
          .filter { !$0.isEmpty }.joined(separator:" · "))
        Spacer(minLength:0)
        if row.reset != nil {
          Text(dateAt(sample.reset).formatted(date:.abbreviated,time:.shortened))
        }
      }.font(.caption).foregroundStyle(soft)
    }.fixedSize(horizontal:false,vertical:true).accessibilityElement(children:.combine).help(row.hint)
  }

  var body:some View {
    VStack(alignment:.leading,spacing:11) {
      Text("Current pace and reset times").font(.headline)
      ForEach(meter.limits.indices,id:\.self) { i in
        window(meter.limits[i])
      }
      if meter.limits.isEmpty {
        Text("No provider has reported a quota yet.").foregroundStyle(soft)
      }
    }.monospacedDigit().frame(maxWidth:.infinity,alignment:.leading).modifier(Panel())
  }
}

struct QuotasView: View {

  @ObservedObject var store: Store
  let d: ViewData
  var body: some View {
    let m = d.meter
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        MetricStrip {
          Stat("Tokens today",compact(m.totalToday),compact(sum(m.today).uncached) + " excl. reads",palette[0])
          Stat("Previous hour",compact(m.projectedHour),"60 complete minutes")
          Stat("Tokens / min", compact(m.perMinute), "Last 15 full minutes", palette[0])
          Stat("API estimate today",m.apiCost.label,m.apiCost.coverage,palette[3])
            .help("Equivalent at published token rates in USD. * Partial coverage. Subscription fees excluded.")
        }
        TimelineView(.periodic(from:.now,by:1)) { clock in
          let now = stamp(clock.date)
          VStack(alignment:.leading,spacing:14) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum:210),alignment:.top)],spacing:10) {
              ForEach(m.visible, id: \.self) { i in
                Button { store.openSource(i) } label: { RingCard(i:i,m:m,now:now).contentShape(Rectangle()) }
                  .buttonStyle(.plain).help(m.providerPreview(i))
              }
            }
            ResetOutlook(meter:m,now:now)
          }
        }
        UsageComparison(store:store,meter:m)
        HStack {
          Plot("All sources · hourly",accent,d.hourly.map { ($0.id,Double($0.value)) },"n",bars:true)
          Plot("All sources · daily",palette[0],d.daily.map { ($0.id,Double($0.value)) },"n",bars:true)
        }.frame(height:148)
        VStack(alignment:.leading,spacing:10) {
          HStack {
            Text("Subscription connections").font(.headline)
            Spacer()
            Button("5h breakdown") {
              store.compare("Accounts",fiveHours:true)
            }
            Button("Refresh limits") { store.refreshPlans?() }
            Button("Add or manage sources…",action:store.manageSources)
          }
          if sources[1].enabled {
            let cc = m.today[1]
            HStack {
              Brand(index:1)
              Text("Claude Code · primary log today").bold()
              Spacer()
              Text(cc.total.formatted() + " tokens").monospacedDigit().textSelection(.enabled)
            }
            HStack {
              Text("Input " + cc.fresh.formatted())
              Spacer()
              Text("Cache reads " + m.cacheReads(1).label).help(m.cacheReads(1).coverageLabel)
              Spacer()
              Text("Output " + cc.output.formatted())
            }.font(.callout.monospacedDigit()).foregroundStyle(soft).textSelection(.enabled)
            HStack {
              Label(ClaudeFeed.status(m,now:m.updated),systemImage:"info.circle")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
              Spacer()
              if m.tightest(1) == nil {
                Button("Setup guide…") { store.show(6) }
              }
            }
            if !store.message.isEmpty { Text(store.message).foregroundStyle(accent).font(.callout) }
          }
          HStack {
            Link("Open Claude usage",destination:URL(string:"https://claude.ai/settings/usage")!)
            Link("Open Codex usage",destination:URL(string:"https://chatgpt.com/codex/settings/usage")!)
          }
          Text("Each meter shows the lowest remaining percentage among fresh windows. 5h token totals cover the last 300 completed minutes, including cache reads. Plan limits follow provider reset times.")
            .font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
          ForEach(["Claude","Codex","Antigravity"],id: \.self) { key in
            if let t = m.checks?[key] {
              HStack {
                Text(key)
                Spacer()
                Text("Checked " + duration(m.updated-t) + " ago").monospacedDigit()
              }.font(.caption).foregroundStyle(soft)
            }
          }
          if m.problems.contains("Codex quota check failed") {
            Text("Codex limit check failed. Showing any fresh session reports.").foregroundStyle(.orange)
          }
          if m.problems.contains("AG quota unavailable") {
            Text("Antigravity refresh failed. Check agy usage in Terminal.").foregroundStyle(.orange)
          }
          Text("Select a provider to explore its models, sessions, daily trends and live agents.")
            .font(.caption).foregroundStyle(soft)
        }.modifier(Panel())
      }
    }
  }
}
private struct HelperStatus: View {
  var body: some View {
    let bundle = Bundle.main
    let version = bundle.object(forInfoDictionaryKey:"AgentMeterReleaseVersion") as? String
      ?? bundle.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "—"
    let expected = bundle.bundleURL.appendingPathComponent("Contents/Helpers/agentmeter")
    let link = home.appendingPathComponent(".local/bin/agentmeter")
    let target = link.resolvingSymlinksInPath()
    let matches = target == expected.resolvingSymlinksInPath() && fm.isExecutableFile(atPath:target.path)
    return VStack(alignment:.leading,spacing:6) {
      Label("AgentMeter \(version) · " + (matches ? "CLI link matches this app" : "Check the CLI link"),
            systemImage:matches ? "checkmark.circle" : "exclamationmark.triangle")
        .foregroundStyle(matches ? accent : Color.orange).bold()
      if !matches {
        Text("The default helper link is missing or points elsewhere. Check your shell with agentmeter --version. Existing links are preserved.")
        Text("Bundled helper  " + expected.path).font(.caption.monospaced()).textSelection(.enabled)
      }
    }.frame(maxWidth:.infinity,alignment:.leading).modifier(Panel())
  }
}

extension ViewData {
  var resourceFindings: [ResourceFinding] {
    EngineDiagnostics(meter, partial: indexing > 0).evaluate(impact, now: meter.updated)
  }
}

struct DiagnosticsView: View {
  @ObservedObject var store:Store
  let d:ViewData

  private var collection:some View {
    let load = d.impact?.load
    let cores = load.flatMap { reading in reading.monitorCPU.map { reading.coreLabel($0) + " logical cores" } }
    let writes = load.flatMap { reading in
      (0.1...95).contains(reading.seconds) ? reading.monitorWrites.map { Double($0) / reading.seconds } : nil
    }
    return VStack(alignment:.leading,spacing:12) {
      Text("AgentMeter’s own impact").font(.headline)
      MetricStrip {
        Stat("CPU · Mac",pct(load.flatMap { $0.share($0.monitorCPU) }),cores ?? "Share of total capacity")
        Stat("Memory",bytes(load?.monitorMemory),"Physical footprint",palette[3])
        Stat("Writes",IncidentDisplay.measurement(writes,"bytes/s"),"Last sampling interval",palette[0])
      }
      if let impact = d.impact {
        let measured = impact.rows.filter { $0.cpu != nil }.count
        Text("Measured CPU for \(measured) of \(impact.rows.count) linked processes and writes for \(impact.load.sampled) of \(impact.load.visible) visible processes. New processes need two readings.")
          .font(.callout).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
      }
      HelperStatus()
      HStack {
        Text("Usage sources").font(.headline)
        Spacer()
        Button("Manage sources…") { store.manageSources() }
      }
      ForEach(sources.indices,id:\.self) { i in
        HStack {
          Brand(index:i)
          Text(verbatim:providers[i])
          Spacer()
          Text(!sources[i].enabled ? "Disabled" : !available.contains(i) ? "Folder missing" :
                 d.meter.week[i].total == 0 ? "No records in seven days" : "Receiving data")
            .foregroundStyle(soft)
          Text(compact(d.meter.week[i].total) + " / 7d").monospacedDigit().frame(width:120,alignment:.trailing)
        }.accessibilityElement(children:.combine)
      }
      Text("Attribution follows executable names and live parent relationships. A session can run remotely or share a process with other sessions. Activity alone cannot identify its exact CPU or disk cost.")
        .font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
    }
  }

  var body:some View {
    let time = d.meter.updated
    let source = time > 0 ? "This computer · " + dateAt(time).formatted(date:.abbreviated,time:.standard) : "Waiting for a local sample"
    DiagnosticOverview(store:store,observations:d.resourceFindings.map(DiagnosticNotice.init),
      source:source,historical:time > 0 && ExecutionSnapshot.state(time,now:epoch()) != "fresh",
      tools:{ EmptyView() },details:{ collection })
  }
}
final class PriceEditor: ObservableObject {
  @Published var saved = PriceBook.overrides
  @Published private(set) var selected = "claude-opus-5-6"
  @Published var values = [String]()
  @Published var note = ""
  var names:[String] { Set(PriceBook.defaults.keys).union(saved.keys).sorted() }
  var modelID:String { selected.lowercased().trimmingCharacters(in:.whitespacesAndNewlines) }
  init() { select(selected) }
  func changeID(_ value:String) {
    let prior = modelID
    selected = value
    if prior != modelID { loadPrice() }
  }
  func select(_ value:String) {
    selected = value
    loadPrice()
  }
  private func loadPrice() {
    let key = modelID
    values = (saved[key] ?? PriceBook.builtIn(key,at:epoch()) ?? PriceBook.newRate).map { String($0) }
    note = ""
  }
  func update(remove:Bool) {
    let key = modelID
    let numbers = values.compactMap { Double($0) }
    do {
      saved = try PriceBook.save(key, values: remove ? nil : numbers, expected: saved)
      select(key)
      note = "Saved. Reopen AgentMeter to recalculate all ranges. Dated revisions take precedence."
    } catch let error as EngineFailure { note = error.message }
    catch { note = "Could not update ~/.agentmeter/prices.json. Check file format and permissions." }
  }
}
private struct PricingSettings:View {
  @ObservedObject var editor: PriceEditor
  var body:some View {
    VStack(alignment:.leading,spacing:10) {
      HStack {
        Text("API prices").font(.headline)
        Spacer()
        Text("USD per million text tokens · 23 Dec 2026").foregroundStyle(soft)
      }
      HStack {
        Menu("Choose model") {
          ForEach(editor.names,id:\.self) { name in
            Button(name + (editor.saved[name] == nil ? "" : " · custom")) { editor.select(name) }
          }
        }.frame(width:175)
        TextField("Model ID",text:Binding(get:{ editor.selected },set:editor.changeID))
        Button("New model") { editor.select("") }
      }
      LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:4),spacing:10) {
        ForEach(PriceBook.fields.indices,id:\.self) { i in
          VStack(alignment:.leading) {
            Text(PriceBook.fields[i]).font(.caption).foregroundStyle(soft)
            TextField(PriceBook.fields[i],text:$editor.values[i]).textFieldStyle(.roundedBorder)
          }
        }
      }
      Text("Use 0 for writes billed as ordinary input. Tier above is the input threshold in tokens. Use 0 for a flat rate or −1 for the DeepSeek schedule. These rates apply wherever a dated price revision is absent.")
        .font(.caption).foregroundStyle(soft)
      HStack {
        Button("Save price") { editor.update(remove:false) }
        Button("Restore default") { editor.update(remove:true) }.disabled(editor.saved[editor.modelID] == nil)
        Text(editor.note).font(.caption).foregroundStyle(accent)
      }
    }.modifier(Panel())
  }
}

struct SettingsView: View {
  @ObservedObject var store: Store
  func flag(_ key: String) -> Binding<Bool> {
    Binding(
      get: { store.settings.bool(forKey: key) },
      set: {
        store.objectWillChange.send()
        store.settings.set($0, forKey: key)
      })
  }
  func integer(_ key: String) -> Binding<Int> {
    Binding(
      get: { store.settings.integer(forKey: key) },
      set: {
        store.objectWillChange.send()
        store.settings.set($0, forKey: key)
      })
  }
  func step(_ title: String, _ key: String, _ unit: String, _ range: ClosedRange<Int>, _ n: Int)
    -> some View
  {
    HStack {
      Text(title)
      Spacer()
      Text(String(store.settings.integer(forKey: key)) + unit).monospacedDigit().foregroundStyle(
        accent)
      Stepper(title, value: integer(key), in: range, step: n).labelsHidden()
    }
  }
  func slots(_ area: String, _ count: Int) -> some View {
    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())]) {
      ForEach(0..<count,id: \.self) { i in
        Picker("Slot " + String(i+1), selection: integer(area + "Slot" + String(i))) {
          Text("Off").tag(0)
          ForEach(Glance.labels.indices,id: \.self) { j in Text(Glance.labels[j]).tag(j+1) }
        }
      }
    }
  }
  private var appearance: some View {
    VStack(alignment:.leading, spacing:12) {
      HStack {
        Label("Appearance", systemImage:"paintpalette").font(.headline)
        Spacer()
        Button("Reset appearance") {
          Glance.reset(store.settings)
          store.objectWillChange.send()
        }
      }
      GlanceLayoutControls(store:store)
      Divider()
      Picker("Accent",selection:integer("accentIndex")) {
        ForEach(Glance.names.indices,id:\.self) { i in Text(Glance.names[i]).tag(i) }
      }.pickerStyle(.segmented)
      Toggle("Compact cards",isOn:flag("denseCards"))
      Text("Agents overview").bold()
      slots("dashboard",4)
      HStack {
        Toggle("Hide token traffic",isOn:flag("hideTraffic"))
        Toggle("Hide CPU chart",isOn:flag("hideCPU"))
      }
      Text("Desktop panel").bold()
      Toggle("Use the pinned preset on this computer",isOn:flag("panelReport"))
      Text("Remote and Fleet pins always use the pinned preset. Custom tiles and sections apply only to the detailed local panel.")
        .font(.caption).foregroundStyle(soft)
      Picker("Panel appearance",selection:integer("panelTheme")) {
        Text("System").tag(0)
        Text("Light").tag(1)
        Text("Dark").tag(2)
      }.pickerStyle(.segmented)
      Picker("Layout",selection:integer("panelLayout")) {
        Text("Grid").tag(0)
        Text("List").tag(1)
        Text("Compact").tag(2)
      }.pickerStyle(.segmented)
      step("Panel opacity","panelOpacity","%",60...100,2)
      slots("widget",4)
      if let d=store.data {
        HStack {
          Spacer()
          VStack(alignment:.leading) {
            Label("Live preview", systemImage:"rectangle.on.rectangle").foregroundStyle(accent)
            MetricTiles(d:d)
          }.padding(10).frame(width:320).background(ink.opacity(Double(store.settings.integer(forKey:"panelOpacity"))/100),in:RoundedRectangle(cornerRadius:12))
          Spacer()
        }
      }
    }.toggleStyle(.switch).controlSize(.small).modifier(Panel())
  }
  private var menuBarControls:some View {
    VStack(alignment:.leading,spacing:12) {
      if let feed = store.exterior { MacGlanceSettings(feed:feed) }
      Picker("Menu icon",selection:integer("menuIcon")) {
        Text("Quota logos").tag(4)
        Text("Rings").tag(0)
        Text("AgentMeter dial").tag(1)
        Text("Pulse").tag(2)
        Text("Text only").tag(3)
      }.pickerStyle(.segmented)
      Picker("Quota colors",selection:integer("quotaPalette")) {
        ForEach(QuotaPaint.palettes.indices,id:\.self) { i in Text(QuotaPaint.palettes[i]).tag(i) }
      }
      QuotaPalettePreview()
      if store.settings.integer(forKey:"menuIcon")==0 {
        Toggle("Show provider rings",isOn:flag("rings"))
      }
      if store.settings.integer(forKey:"menuIcon")==4 ||
        (store.settings.integer(forKey:"menuIcon")==0 && store.settings.bool(forKey:"rings")) {
        Picker("Plan window",selection:integer("menuWindow")) {
          Text("Lowest remaining").tag(0)
          Text("5 hours").tag(300)
          Text("7 days").tag(10080)
        }.pickerStyle(.segmented)
        HStack {
          Toggle("Menu bar percentage",isOn:flag("menuPercent"))
          Toggle("Only the tightest plan",isOn:flag("menuCompact"))
        }
        if !store.settings.bool(forKey:"menuCompact") {
          Picker("Maximum providers",selection:integer("ringCount")) {
            ForEach(1...5,id:\.self) { Text(String($0)).tag($0) }
          }.pickerStyle(.segmented).frame(maxWidth:340)
        }
        Text("Local providers").font(.callout.bold())
        LazyVGrid(columns:[GridItem(.adaptive(minimum:165),alignment:.leading)]) {
          ForEach(sources.indices.filter { sources[$0].enabled && (0...4).contains(sources[$0].kind) },id:\.self) { i in
            let hidden = flag("hideRing." + keys[i])
            Toggle(providers[i],isOn:Binding(get:{ !hidden.wrappedValue },set:{ hidden.wrappedValue = !$0 }))
          }
        }.toggleStyle(.checkbox)
      }
      Toggle("Hide numeric balances beside quota bars",isOn:flag("hidePanelQuotaValues"))
        .help("Applies to the desktop panel and quick view. Screen readers still announce the balance.")
      Toggle("Hide plan forecasts",isOn:flag("hidePanelForecast"))
        .help("The panel uses the latest supported pace and reset. Long-term patterns require enough comparable readings.")
      Toggle("Show preset summary in the menu bar",isOn:flag("menuCaption"))
      Picker("Click menu icon",selection:integer("menuClick")) {
        Text("Quick view").tag(0)
        Text("Toggle dashboard").tag(1)
      }.pickerStyle(.segmented)
      Picker("Dock badge",selection:integer("dockMetric")) {
        Text("Off").tag(0)
        Text("Waiting").tag(1)
        Text("Expired timers").tag(2)
        Text("Busy").tag(3)
      }.pickerStyle(.segmented)
      if !store.settings.bool(forKey:"menuCaption") {
        Text("Extra local menu readings").bold()
        slots("bar",2)
      }
      Toggle("Float panel above windows",isOn:flag("panelFloat"))
      Text("Right-click the menu icon for shortcuts. Dock counts use current readings only. Missing readings and zero counts leave the badge clear.")
        .font(.caption).foregroundStyle(soft)
      MacNotificationSettings()
    }.toggleStyle(.switch).controlSize(.small).modifier(Panel())
  }
  func connect() {
    let alert = NSAlert()
    alert.messageText = "Add optional Claude Code status line?"
    alert.informativeText =
      "Add the AgentMeter status line to your personal Claude Code settings. Creates settings if missing or backs up an existing file first. Existing status lines are preserved."
    alert.addButton(withTitle: "Connect")
    alert.addButton(withTitle: "Cancel")
    if alert.runModal() == .alertFirstButtonReturn { store.message = connectClaude() }
  }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 17) {
        ViewerAccessibilitySettings().modifier(Panel())
        PricingSettings(editor:store.prices)
        Text("Dashboard").font(.headline)
        VStack(alignment:.leading,spacing:12) {
          HStack {
            Text("Open on")
            Spacer()
            Picker("Start page", selection:integer("startPage")) {
              ForEach(DashboardPage.launchPages) { page in Text(page.menuTitle).tag(page.rawValue) }
            }.labelsHidden().frame(width:214)
          }
          HStack {
            Text("Live chart window")
            Spacer()
            Picker("Minutes", selection:integer("chartMinutes")) {
              ForEach([5,15,30,60],id: \.self) { Text("\($0) min").tag($0) }
            }.pickerStyle(.segmented).labelsHidden().frame(width:264)
          }
          Toggle("Show equivalent CPU cores beside whole-Mac percentages",isOn:flag("showCores"))
          Toggle("Include an AI CPU chart alongside system CPU in Performance",isOn:flag("cpuChart"))
          Toggle("Show a small panel on the desktop",isOn:flag("desktopPanel"))
          Text("Drag to move, double-click to open the pinned view and right-click for options. Session titles are hidden by default.")
            .font(.caption).foregroundStyle(soft)
          if store.settings.bool(forKey:"desktopPanel") {
            Toggle("Include session titles on the detailed local panel",isOn:flag("panelNames"))
            // Save on Return only, so a half-typed address is never contacted.
            TextField("Speed monitor address (optional), such as http://127.0.0.1:8099",text:$store.speedAddress)
              .textFieldStyle(.roundedBorder)
              .onSubmit {
                store.objectWillChange.send()
                store.settings.set(store.speedAddress,forKey:SpeedReport.preference)
              }
            Text("Shows live tokens per second from an [AI speed monitor](https://github.com/abc3-Mac/ai-speed-monitor) you run. Press Return to save. Leave blank to make no requests.")
              .font(.caption).foregroundStyle(soft)
          }
        }.toggleStyle(.switch).controlSize(.small).modifier(Panel())
        appearance
        Text("Menu bar & widgets").font(.headline)
        menuBarControls
        Text("Monitoring").font(.headline)
        VStack(alignment: .leading, spacing: 14) {
          HStack {
            Text("Refresh interval")
            Spacer()
            Picker("Refresh", selection: integer("interval")) {
              ForEach([3, 6, 15, 30], id: \.self) { Text("\($0)s").tag($0) }
            }.pickerStyle(.segmented).labelsHidden().frame(width: 230)
          }
          Toggle("Use a slower refresh when hidden · at least 15 seconds",isOn:flag("eco"))
          Toggle("Start AgentMeter at login",isOn:Binding(
            get: { store.loginEnabled },
            set: { enabled in
              let service = SMAppService.mainApp
              do {
                if enabled { try service.register() } else { try service.unregister() }
                store.loginMessage = service.status == .requiresApproval
                  ? "Approve AgentMeter in System Settings → General → Login Items." : ""
              } catch { store.loginMessage = error.localizedDescription }
              store.loginEnabled = service.status == .enabled || service.status == .requiresApproval
            }
          )).onAppear {
            let status = SMAppService.mainApp.status
            store.loginEnabled = status == .enabled || status == .requiresApproval
            if status == .requiresApproval { store.loginMessage = "Approve AgentMeter in System Settings → General → Login Items." }
          }
          if !store.loginMessage.isEmpty { Text(store.loginMessage).foregroundStyle(.orange) }
          Text("Closing the window keeps collecting. Quit stops sampling. On launch, usage logs catch up, but missed CPU and I/O cannot be reconstructed.")
            .font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
          Toggle("Start with the dashboard closed after setup",isOn:flag("quietLaunch"))
          Toggle("Reduce disk writes · save agent reports about once a minute", isOn:flag("lowWrite"))
          Toggle("Measure AI processes and system load", isOn: flag("monitor"))
          Toggle("Include tools launched by AI clients", isOn: flag("children"))
          TextField(
            "Additional executable names, separated by commas",
            text: Binding(
              get: { store.settings.string(forKey: "extra") ?? "" },
              set: {
                store.objectWillChange.send()
                store.settings.set($0, forKey: "extra")
              })
          ).textFieldStyle(.roundedBorder)
          Text(
            "Exact names only. Avoid generic names like node, python or Terminal. Changes apply on the next sample."
          ).font(.caption).foregroundStyle(soft)

          Picker("Automatic quota checks",selection:integer("planSeconds")) {
            Text("Every minute").tag(60)
            Text("Every 3 minutes").tag(180)
            Text("Every 5 minutes").tag(300)
          }.frame(maxWidth:340)
          Toggle("Check Claude Code with /usage",isOn:flag("checkClaude"))
          Toggle("Check Codex account limits",isOn:flag("checkCodex"))
          Text("Checks contact enabled providers using their local CLIs. Active sessions also update from local reports.").font(.caption).foregroundStyle(soft)
          Toggle("Refresh Antigravity quotas with agy usage", isOn: flag("poll"))
        }.toggleStyle(.switch).controlSize(.small).modifier(Panel())
        Text("Diagnostic thresholds").font(.headline)
        VStack(spacing: 10) {
          step("AI CPU capacity", "cpu", "%", 5...100, 5)
          step("AI memory share", "ram", "%", 5...100, 5)
          step("AI write rate", "writes", " MB/s", 5...1000, 5)
        }.modifier(Panel())
        PhoneSettings(phone:store.inventory.phone)
        ConnectionGuide(m:store.data?.meter)
        Text("Data sources").font(.headline)
        HStack {
          Button("Manage sources and accounts…",action:store.manageSources)
          Button("Optional Claude status line…") { connect() }
          Spacer()
        }
        if !store.message.isEmpty { Text(store.message).foregroundStyle(accent) }
        Text(
          "Usage and minute summaries stay on this Mac. AgentMeter saves counts and process metadata without prompts, command arguments or file contents. It never stops your agents."
        ).font(.callout).foregroundStyle(soft)
      }.padding(.bottom, 12)
    }
  }
}

private let usageLabels = [
  "reported-tps":"Mean reported tok/s","decode-tps":"Decode tok/s","prefill-tps":"Prefill tok/s",
  "audio-input":"Audio input","audio-output":"Audio output","tool-prompt":"Tool prompt tokens",
  "accepted-prediction":"Prediction accepted","rejected-prediction":"Prediction rejected","tool-calls":"Tool calls",
  "completed":"Normal stops","limited":"Limit stops","tool-stop":"Tool stops","blocked":"Safety stops",
  "failed":"Failed records","other-stop":"Other stops",
  "api-microusd":"API cost",
  "write":"Cache writes","thinking":"Thinking","cache-rate":"Cache hit %","output-share":"Output %",
  "thinking-share":"Thinking %","write-share":"Writes %","peak-input":"Max input","peak-output":"Max output",
  "long-prompts":"Long prompts","average-input":"Avg input","average-uncached":"Avg uncached",
  "tokens-per-active-minute":"Avg / active min","peak-records-minute":"Peak records / min",
  "cache-reads":"Records with reads","longest-gap":"Longest gap (s)",
  "cache-5m":"5m cache writes","cache-1h":"1h cache writes","searches":"Web searches","fetches":"Web fetches",
  "turn-ms":"Mean turn (ms)","ttft-ms":"Mean first token (ms)","load-ms":"Mean load (ms)",
  "queue-ms":"Mean queue (ms)","eval-ms":"Mean decode (ms)","prefill-ms":"Mean prefill (ms)","total-ms":"Mean total (ms)"
]

struct AgentDetail: View {
  let a: Agent, live: Activity, now: Int
  @AppStorage("agentDetailMetric") private var metric = "Uncached"
  static func trend(_ live: Activity, metric: String, now: Int) -> (points:[(Int,Double)], partial:Set<Int>) {
    var partial = Set<Int>()
    let points = ((now/60-30)...(now/60)).map { minute in
      let c = live.minutes[minute] ?? Counts()
      let n: Int
      switch metric {
      case "Cache reads":
        let reading = c.cacheReading
        n = reading.value ?? -1
        if reading.partial { partial.insert(minute*60) }
      case "Output": n = c.output
      case "Total": n = c.total
      default: n = c.uncached
      }
      return (minute*60,Double(n))
    }
    return (points,partial)
  }
  var body: some View {
    HStack {
      Text(a.signal ?? "Usage recorded · no live turn signal").foregroundStyle(accent)
      if let t = a.busySince, a.running { Text("Busy for " + duration(now-t)) }
      if let pid = a.processID { Text("PID \(pid)") }
      if let size = a.contextCapacity { Text("Context capacity " + size.formatted()) }
      Spacer()
      Picker("Trend",selection:$metric) {
        ForEach(["Uncached","Cache reads","Output","Total"],id:\.self) { Text($0) }
      }.labelsHidden().frame(width:125)
    }
    if a.review?.cacheBeforePct != nil {
      Text("Fresh input rose by at least 10K tokens as the cache share fell ≥40 points across two 15-minute windows. A change in workload can cause this.")
        .font(.caption).foregroundStyle(soft)
    }
    let chart = Self.trend(live,metric:metric,now:now)
    Plot(metric + " · 30 min · partial edges",accent,chart.points,"n",bars:true,partial:chart.partial).frame(height:118)
    if metric == "Cache reads" {
      Text("Orange marks minutes without a cache reading. * Partial reporting. — Unknown.")
        .font(.caption).foregroundStyle(soft)
    }
    if !live.byModel.isEmpty {
      UsageRow(label:"Model · 15m",c:nil,color:soft)
      ForEach(live.byModel.keys.sorted(),id:\.self) { name in
        UsageRow(label:name,c:live.byModel[name],color:palette[a.provider])
      }
    }
  }
}
