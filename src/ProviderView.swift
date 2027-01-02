import SwiftUI

/// A provider can refill an allowance before its advertised reset, including
/// within the same timestamp. Replacing the anchor dismisses old evidence.
struct QuotaObservationKey:Hashable {
  let provider:Int, minutes:Int, observed:Int, reset:Int
  let used:Double
  let profile:String?, source:String, plan:String?
  let from:Int?, baseline:Double?

  init(_ sample:Sample,pace:QuotaPace?) {
    provider = sample.provider
    minutes = sample.minutes
    observed = sample.time
    reset = sample.reset
    used = sample.used
    profile = sample.profileKey
    source = sample.origin
    plan = sample.weeklyOnlyPlan
    from = pace?.from
    baseline = pace?.startUsedPct
  }

  static func observations(_ meter:Meter?) -> [Self] {
    guard let meter, meter.matchesProfiles else { return [] }
    return meter.limits.compactMap { sample in
      guard QuotaPolicy.valid(sample), meter.matchesQuotaBinding(sample) else { return nil }
      return Self(sample,pace:meter.quotaPace?["\(sample.provider)-\(sample.minutes)"])
    }
  }
}

/// The engine supplies the estimate and its evidence. UI state only selects
/// the wording that is still valid at the time the row is on screen.
struct PlanPatternText {
  let title:String, detail:String, evidence:String, state:String
  var tint:Color { state == "projected" ? .orange : accent }
  var context:String { [detail,evidence].filter { !$0.isEmpty }.joined(separator:" · ") }
  init?(_ raw:ObjectMap?,reading:QuotaPace,at now:Int) {
    guard let raw, let title = raw["title"] as? String, let detail = raw["detail"] as? String,
          let evidence = raw["evidence"] as? String, let state = raw["state"] as? String,
          raw["asOf"] as? Int == reading.asOf, let end = raw["validUntil"] as? Int, now < end else { return nil }
    self.title = title
    self.detail = detail
    self.evidence = evidence
    self.state = state
  }
}

struct PlanPaceText {
  let title:String
  let detail:String
  let state:String
  var reading:QuotaPace? = nil
  var pattern:PlanPatternText? = nil
  var earlierLimit = false
  var recentTitle:String { pattern == nil ? title : "Recent pace · " + title }
  var learningPattern:Bool { pattern == nil && (reading?.pointsPerHour ?? 0) > 0 }

  var tint:Color {
    if earlierLimit { return .orange }
    switch state {
    case "projected","exhausted": return .orange
    case "reset-first": return accent
    default: return soft
    }
  }

  static func current(_ pace:QuotaPace?,at now:Int) -> Self? {
    guard let pace, let text = pace.presentation(at:now) else { return nil }
    let usual = PlanPatternText(pace.patternDisplay(at:now),reading:pace,at:now)
    return Self(title:text.title,detail:text.detail,state:pace.state,reading:pace,pattern:usual)
  }

  static func guidance(_ raw:ObjectMap?,at now:Int) -> Self? {
    guard let raw, let row = QuotaGuidance.current(raw,at:now),
          let title = row["title"] as? String, let detail = row["detail"] as? String,
          let state = row["state"] as? String else { return nil }
    return Self(title:title,detail:detail,state:state,earlierLimit:row["recentWarning"] != nil)
  }

  // Projected reports are independent of the controller's active accounts.
  // Read only verified numbers or an explicit controller-issued plan issue.
  static func reported(_ window:ObjectMap,at now:Int) -> Self? {
    if let reset = window["reset"] as? Int, reset <= now { return nil }
    if let expiry = window["validUntil"] as? Int, now >= expiry { return nil }
    if let raw = window["pace"] as? ObjectMap {
      return current(QuotaPace.checked(raw,window:window,at:now),at:now)
    }
    guard window["paceIssue"] is String, let message = FinancePlanPace.display(window,at:now),
          let title = message["title"] as? String else { return nil }
    return Self(title:title,detail:message["detail"] as? String ?? "",state:"unavailable")
  }
}

/// Forecast rows are presentation data from the shared engine, in percentage
/// points. A day can span several resets, so 100 is not a chart ceiling.
struct PlanForecastPanel {
  struct Row {
    let label:String,value:String,detail:String
    let points:Double?,low:Double?,high:Double?,actual:Double?
    init?(_ raw:ObjectMap,series:String) {
      guard let label = text(raw["label"]),let value = text(raw["value"]),
            let detail = text(raw["detail"]) else { return nil }
      for key in ["points","low","high","actual"] where raw[key] != nil && !(raw[key] is NSNull) {
        guard let n = number(raw[key]),n >= 0 else { return nil }
      }
      let points = number(raw["points"]),low = number(raw["low"]),high = number(raw["high"])
      let actual = number(raw["actual"])
      if low != nil || high != nil {
        guard series == "days",let low,let high,let points,low <= points,points <= high else { return nil }
      }
      guard actual == nil || (series == "checks" && points != nil) else { return nil }
      self.label = label
      self.value = value
      self.detail = detail
      self.points = points
      self.low = low
      self.high = high
      self.actual = actual
    }
  }
  struct Series {
    let rows:[Row]
    let peak:Double
    init?(_ source:ObjectMap,_ key:String,limit:Int) {
      guard let input = source[key] as? [ObjectMap],input.count <= limit else { return nil }
      let rows = input.compactMap { Row($0,series:key) }
      guard rows.count == input.count else { return nil }
      self.rows = rows
      peak = rows.reduce(0) { max($0,$1.points ?? 0,$1.high ?? 0,$1.actual ?? 0) }
    }
    func fraction(_ value:Double?) -> CGFloat? {
      guard let value,value.isFinite,value >= 0,value <= peak else { return nil }
      return peak == 0 ? 0:CGFloat(value / peak)
    }
  }

  let title:String,detail:String,trend:String,accuracy:String,method:String
  let days:Series,hours:Series,checks:Series
  let asOf:Int
  let historical:Bool

  private static func text(_ raw:Any?) -> String? {
    guard let value = raw as? String,!value.isEmpty,value.utf8.count <= 1024,
          !value.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else { return nil }
    return value
  }
  private static func number(_ raw:Any?) -> Double? { QuotaPolicy.number(raw)?.doubleValue }

  init?(_ raw:ObjectMap?,asOf:Int,historical:Bool) {
    guard let raw, Self.number(raw["schema"]) == 1,
          let title = Self.text(raw["title"]),let detail = Self.text(raw["detail"]),
          let trend = Self.text(raw["trend"]),let accuracy = Self.text(raw["accuracy"]),
          let method = Self.text(raw["method"]),
          let days = Series(raw,"days",limit:7),let hours = Series(raw,"hours",limit:24),
          let checks = Series(raw,"checks",limit:14),let metrics = raw["metrics"] as? ObjectMap,
          let count = QuotaPolicy.number(metrics["checkCount"]) as? Int,count >= checks.rows.count,
          let seen = QuotaPolicy.number(metrics["observedDays"]) as? Int,seen >= count else { return nil }
    self.title = title
    self.detail = detail
    self.trend = trend
    self.accuracy = accuracy
    self.method = method
    self.days = days
    self.hours = hours
    self.checks = checks
    self.asOf = asOf
    self.historical = historical
  }
}

/// Text and keyboard selection are the primary evidence. Color only reinforces
/// it. Missing hours get no track, while a measured zero gets an empty one.
private struct PlanForecastPlot:View {
  let series:PlanForecastPanel.Series
  var replay = false
  @State private var selection:Int?
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.agentMeterChartValues) private var showDetails

  private var estimate:Color {
    if contrast == .increased { return .primary }
    return scheme == .dark ? Color(red:0.41,green:0.76,blue:1):Color(red:0.10,green:0.37,blue:0.73)
  }
  private var observed:Color {
    if contrast == .increased { return .primary }
    return scheme == .dark ? Color(red:0.32,green:0.84,blue:0.73):Color(red:0.06,green:0.45,blue:0.37)
  }

  private func plot(_ row:PlanForecastPanel.Row) -> some View {
    let mark = estimate, real = observed
    return Canvas { canvas,size in
      guard let expected = series.fraction(row.points),size.width > 0 else { return }
      func bar(_ fraction:CGFloat,y:CGFloat,height:CGFloat,tint:Color) {
        let track = CGRect(x:0,y:y,width:size.width,height:height)
        canvas.fill(Path(roundedRect:track,cornerRadius:height/2),with:.color(.primary.opacity(0.105)))
        guard fraction > 0 else { return }
        let fill = CGRect(x:0,y:y,width:size.width*fraction,height:height)
        canvas.fill(Path(roundedRect:fill,cornerRadius:min(height,fill.width)/2),with:.color(tint))
      }
      if let actual = series.fraction(row.actual) {
        bar(expected,y:1,height:6,tint:mark)
        bar(actual,y:10,height:4,tint:real)
      } else if let low = series.fraction(row.low),let high = series.fraction(row.high) {
        bar(expected,y:1,height:6,tint:mark)
        let left = size.width*low,right = size.width*high
        var whisker = Path()
        whisker.move(to:CGPoint(x:left,y:12))
        whisker.addLine(to:CGPoint(x:right,y:12))
        for x in [left,right] {
          whisker.move(to:CGPoint(x:x,y:9))
          whisker.addLine(to:CGPoint(x:x,y:15))
        }
        canvas.stroke(whisker,with:.color(.primary.opacity(0.78)),lineWidth:1)
      } else {
        bar(expected,y:5,height:6,tint:mark)
      }
    }.frame(minWidth:65,maxWidth:.infinity).frame(height:16).accessibilityHidden(true)
  }

  private func row(_ index:Int) -> some View {
    let row = series.rows[index],selected = selection == index
    let label = Text(verbatim:row.label).font(.callout.weight(.medium))
    let value = Text(verbatim:row.value).font(.callout.monospacedDigit().weight(.medium))
    return Button {
      selection = selected ? nil:index
    } label: {
      VStack(alignment:.leading,spacing:5) {
        ViewThatFits(in:.horizontal) {
          HStack(spacing:8) {
            label.fixedSize().frame(minWidth:106,alignment:.leading)
            plot(row)
            value.fixedSize().frame(minWidth:82,alignment:.trailing)
          }
          VStack(alignment:.leading,spacing:2) {
            HStack { label; Spacer(minLength:2); value }
            if row.points != nil { plot(row) }
          }
        }
        if selected || showDetails || replay {
          Text(verbatim:row.detail).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal:false,vertical:true)
        }
      }.frame(maxWidth:.infinity,alignment:.leading)
        .padding(.horizontal,7).padding(.vertical,6)
        .background(selected ? estimate.opacity(0.16):.clear,in:RoundedRectangle(cornerRadius:7))
        .contentShape(Rectangle())
    }.buttonStyle(.plain)
      .accessibilityElement(children:.ignore)
      .accessibilityLabel(Text(verbatim:row.label))
      .accessibilityValue(Text(verbatim:row.value + ". " + row.detail))
      .accessibilityHint(replay || showDetails ? "Highlight this row":"Show or hide evidence for this row")
      .accessibilityAddTraits(selected ? .isSelected:[])
      .help(row.detail)
  }

  var body:some View {
    VStack(alignment:.leading,spacing:0) {
      if replay {
        Label("Forecast above, observed use below",systemImage:"chart.bar.xaxis")
          .font(.caption).foregroundStyle(.secondary).padding(.bottom,4)
      } else if series.rows.contains(where:{ $0.low != nil }) {
        Label("Bars show estimates. Lines show typical misses.",systemImage:"chart.bar.xaxis")
          .font(.caption).foregroundStyle(.secondary).padding(.bottom,4)
      }
      ForEach(series.rows.indices,id:\.self) { index in row(index) }
    }
  }
}

struct PlanForecastView:View {
  let model:PlanForecastPanel
  var body:some View {
    VStack(alignment:.leading,spacing:10) {
      VStack(alignment:.leading,spacing:5) {
        Label(model.title,systemImage:model.historical ? "clock.arrow.circlepath":"calendar")
          .font(.headline).accessibilityAddTraits(.isHeader)
        Text(verbatim:model.detail)
        Text(verbatim:(model.historical ? "Historical report":"Report") + " · " +
          dateAt(model.asOf).formatted(date:.abbreviated,time:.shortened) + " here")
          .font(.caption).foregroundStyle(.secondary)
      }
      if !model.days.rows.isEmpty {
        PlanForecastPlot(series:model.days)
        Text("Select a date for its evidence. Dates and hours follow the reporting computer.")
          .font(.caption).foregroundStyle(.secondary)
      }
      Text(verbatim:model.trend).font(.callout)
      if !model.hours.rows.isEmpty {
        Divider()
        DisclosureGroup("Usual hours") {
          VStack(alignment:.leading,spacing:8) {
            Text("Average points per observed hour on the reporting computer. Gaps are unobserved.")
              .font(.caption).foregroundStyle(.secondary)
            PlanForecastPlot(series:model.hours)
          }.padding(.top,6)
        }
      }
      Divider()
      if model.checks.rows.isEmpty {
        Text(verbatim:model.accuracy).foregroundStyle(.secondary)
      } else {
        DisclosureGroup("Forecast check") {
          VStack(alignment:.leading,spacing:8) {
            Text(verbatim:model.accuracy)
            Text("Each replay uses only data available before that date. The latest checks appear first.")
              .font(.caption).foregroundStyle(.secondary)
            PlanForecastPlot(series:model.checks,replay:true)
          }.padding(.top,6)
        }
      }
      Divider()
      DisclosureGroup("How it works") {
        Text(verbatim:model.method).font(.callout).foregroundStyle(.secondary)
          .frame(maxWidth:.infinity,alignment:.leading).padding(.top,6)
      }
    }.frame(maxWidth:.infinity,alignment:.leading)
      .font(.callout).fixedSize(horizontal:false,vertical:true)
  }
}


struct PlanDayTable {
  struct Row {
    let label:String, value:String, detail:String
    init?(_ raw:ObjectMap) {
      guard let label = raw["label"] as? String, let value = raw["value"] as? String else { return nil }
      self.label = label
      self.value = value
      detail = raw["detail"] as? String ?? ""
    }
  }
  let title:String, detail:String
  let weekdays:[Row], dates:[Row]
  let forecast:PlanForecastPanel?
  init?(_ raw:ObjectMap?,minutes:Int,reading:QuotaPace?,at now:Int) {
    guard let raw, let title = raw["title"] as? String,
          raw["minutes"] as? Int == minutes, let at = raw["asOf"] as? Int, at > 0 else { return nil }
    if raw["historical"] as? Bool == true {
      guard at <= now, raw["validUntil"] == nil, raw["reset"] == nil else { return nil }
    } else {
      guard let reading, reading.minutes == minutes, at == reading.asOf, raw["reset"] as? Int == reading.reset,
            let until = raw["validUntil"] as? Int, now < until, until <= reading.validUntil else { return nil }
    }
    self.title = title
    detail = raw["detail"] as? String ?? ""
    weekdays = (raw["weekdays"] as? [ObjectMap] ?? []).compactMap(Row.init)
    dates = (raw["dates"] as? [ObjectMap] ?? []).compactMap(Row.init)
    forecast = PlanForecastPanel(raw["forecast"] as? ObjectMap,asOf:at,historical:raw["historical"] as? Bool == true)
  }
}

struct QuotaChangeText {
  let title:String
  let detail:String
  let rows:[String]
  let history:PlanDayTable?

  init?(_ raw:ObjectMap?,for reading:QuotaPace,at now:Int,days:ObjectMap? = nil) {
    guard let raw, let end = raw["validUntil"] as? Int, now < end,
          raw["asOf"] as? Int == reading.asOf, reading.presentation(at:now) != nil,
          let title = raw["title"] as? String, let detail = raw["detail"] as? String else { return nil }
    self.title = title
    self.detail = detail
    rows = raw["rows"] as? [String] ?? []
    history = PlanDayTable(days ?? raw["days"] as? ObjectMap,minutes:reading.minutes,reading:reading,at:now)
  }
}

struct QuotaChangeEvidence:View {
  let value:QuotaChangeText?
  let history:PlanDayTable?
  enum Page:Hashable { case change,weekdays,dates,forecast }
  @State private var section:Page
  init(value:QuotaChangeText? = nil,history:PlanDayTable? = nil,initial:Page? = nil) {
    self.value = value
    self.history = history ?? value?.history
    _section = State(initialValue:initial ?? (value == nil ? .weekdays:.change))
  }
  private var selected:Page {
    if section == .forecast && history?.forecast == nil { return .weekdays }
    if section == .change && value == nil { return .weekdays }
    return section
  }
  private var tabs:some View {
    Picker("Usage evidence",selection:Binding(get:{ selected },set:{ section = $0 })) {
      if value != nil { Text("Explain change").tag(Page.change) }
      Text("Weekdays").tag(Page.weekdays)
      Text("Dates").tag(Page.dates)
      if history?.forecast != nil { Text("Forecast").tag(Page.forecast) }
    }.labelsHidden().accessibilityLabel("Usage evidence")
  }
  var body:some View {
    VStack(alignment:.leading,spacing:7) {
      if history != nil {
        ViewThatFits(in:.horizontal) {
          tabs.pickerStyle(.segmented)
          tabs.pickerStyle(.menu)
        }
      }
      if selected == .forecast,let model = history?.forecast {
        PlanForecastView(model:model)
      } else if selected != .change, let day = history {
        Text(verbatim:day.title).font(.headline)
        Text(verbatim:day.detail).foregroundStyle(soft)
        let rows = selected == .weekdays ? day.weekdays:day.dates
        ForEach(rows.indices,id:\.self) { i in
          Divider()
          VStack(alignment:.leading,spacing:3) {
            HStack {
              Text(verbatim:rows[i].label).fontWeight(.medium)
              Spacer()
              Text(verbatim:rows[i].value).monospacedDigit()
            }
            Text(verbatim:rows[i].detail).font(.caption).foregroundStyle(soft)
          }.accessibilityElement(children:.combine)
        }
      } else if let value {
        Text(verbatim:value.title).font(.headline)
        Text(verbatim:value.detail).foregroundStyle(soft)
        ForEach(value.rows.indices,id:\.self) { i in
          Text(verbatim:value.rows[i]).monospacedDigit()
        }
      }
    }.font(.callout).fixedSize(horizontal:false,vertical:true)
      .textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
  }
}

/// Opening this popover is the only operation that visits usage history.
/// Keep the captured reading separate from the collector's next update.
private struct LocalAllowanceHistory:View {
  let provider:Int
  let minutes:Int
  let reading:QuotaPace?
  let now:Int
  @State private var response:ObjectMap?
  @State private var finished = false

  var body:some View {
    ScrollView {
      if let reading, let value = QuotaChangeText(response,for:reading,at:now) {
        QuotaChangeEvidence(value:value)
      } else if let day = PlanDayTable(response,minutes:minutes,reading:nil,at:now) {
        QuotaChangeEvidence(history:day)
      } else if finished {
        Text("No matching usage is available for this reading.").foregroundStyle(soft)
      } else {
        ProgressView("Checking recorded usage…").controlSize(.small)
      }
    }.frame(height:375).task {
      let context = EngineContext.active
      let value = await Task.detached(priority:.userInitiated) { [reading,provider,minutes] in
        EngineContext.$active.withValue(context) {
          if let reading { return QuotaExplanation.display(for:provider,pace:reading,at:epoch()) }
          return QuotaDays.history(for:provider,minutes:minutes,at:epoch())
        }
      }.value
      guard !Task.isCancelled else { return }
      response = value
      finished = true
    }
  }
}

private struct ExplainAllowance:View {
  let provider:Int
  let meter:Meter
  @Environment(\.agentMeterTextScale) private var textScale
  @State private var open = false
  @State private var minutes = 300

  var body:some View {
    Button("History & changes…") {
      minutes = meter.planGuidance(provider,at:epoch())?["minutes"] as? Int ?? 300
      open = true
    }.fixedSize()
      .accessibilityLabel("History and changes for " + providers[provider])
      .help("Review a change, inspect usage by date or weekday, or explore the daily forecast.")
      .popover(isPresented:$open) {
        let factor = CGFloat(textScale)/100
        TimelineView(.periodic(from:.now,by:1)) { clock in
          let now = stamp(clock.date)
          let reading = meter.pace(provider,minutes,at:now)
          let key = meter.limit(provider,minutes).map { QuotaObservationKey($0,pace:reading) }
          VStack(alignment:.leading,spacing:10) {
            HStack {
              Text(verbatim:providers[provider]).fontWeight(.semibold).lineLimit(1)
              Spacer()
              Picker("Allowance",selection:$minutes) {
                Text("5h").tag(300)
                Text("7d").tag(10080)
              }.pickerStyle(.segmented).labelsHidden().frame(width:115)
              Button("Done") { open = false }.keyboardShortcut(.cancelAction)
            }
            LocalAllowanceHistory(provider:provider,minutes:minutes,reading:reading,now:now)
              .id(key).id(minutes)
          }.padding(16)
            .modifier(ViewerAccessibilityModifier(minimum:CGSize(width:435,height:447)))
            .frame(width:500*factor,height:447*factor)
        }
      }
  }
}

/// Plan and machine reports use the controller's labels and observation
/// deadlines. Never match a remote row to a provider on this computer.
struct ReportedPlanPace {
  let label:String
  let source:String
  let reset:String?
  let pace:PlanPaceText

  init?(_ window:ObjectMap,localPlan:Bool,at now:Int) {
    guard let value = PlanPaceText.reported(window,at:now),
          let minutes = window["minutes"] as? Int, QuotaPolicy.windows.contains(minutes) else { return nil }
    let span = minutes == 300 ? "5h":"7d"
    label = localPlan ? span : window["label"] as? String ?? span
    let age = (window["observed"] as? Int).map { duration(now-$0) + " ago" }
    source = [window["source"] as? String,age].compactMap { $0 }.joined(separator:" · ")
    reset = (window["reset"] as? Int).map { "Resets in " + duration($0-now) }
    pace = value
  }
}

struct ReportedPlanPaces:View {
  let windows:[ObjectMap]
  let guidance:ObjectMap?

  var body:some View {
    TimelineView(.periodic(from:.now,by:1)) { clock in
      let now = stamp(clock.date)
      let rows = windows.compactMap { ReportedPlanPace($0,localPlan:true,at:now) }
      VStack(alignment:.leading,spacing:7) {
        if rows.isEmpty {
          Text("Pace unavailable · waiting for a current reading").font(.caption).foregroundStyle(soft)
        } else {
          if let summary = PlanPaceText.guidance(guidance,at:now) {
            Text(verbatim:"Plan estimate · " + summary.title).font(.callout.weight(.semibold)).foregroundStyle(summary.tint)
            Text(verbatim:summary.detail).font(.caption).foregroundStyle(soft)
          } else {
            Text("At current pace").font(.caption.weight(.semibold)).foregroundStyle(soft)
          }
          ForEach(rows.indices,id:\.self) { i in
            let row = rows[i]
            VStack(alignment:.leading,spacing:2) {
              HStack(alignment:.firstTextBaseline,spacing:9) {
                Text(verbatim:row.label).fontWeight(.medium)
                Text(verbatim:row.pace.pattern?.title ?? row.pace.title)
                  .fontWeight(.semibold).foregroundStyle(row.pace.pattern?.tint ?? row.pace.tint)
                Spacer(minLength:0)
                if let reset = row.reset { Text(verbatim:reset).foregroundStyle(soft) }
              }.font(.callout)
              if let usual = row.pace.pattern {
                Text(verbatim:usual.context).font(.caption).foregroundStyle(soft)
                Text(verbatim:row.pace.recentTitle).font(.callout).foregroundStyle(row.pace.tint)
              }
              Text(verbatim:[row.pace.detail,row.source].filter { !$0.isEmpty }.joined(separator:" · "))
                .font(.caption).foregroundStyle(soft)
            }.fixedSize(horizontal:false,vertical:true).accessibilityElement(children:.combine)
          }
        }
      }.monospacedDigit().frame(maxWidth:.infinity,alignment:.leading)
    }
  }
}

struct ProviderAllowance {
  let label:String
  let balance:String
  let source:String
  let uncappedPlan:String?
  let reset:String?
  let remaining:Double?
  let pace:PlanPaceText?
  let hint:String

  init(_ meter:Meter, provider:Int, minutes:Int, at now:Int) {
    label = minutes == 300 ? "5h" : "7d"
    uncappedPlan = minutes == 300 ? meter.noFiveHourCap(provider,at:now) : nil
    if let plan = uncappedPlan {
      balance = "Unlimited"
      source = plan
      hint = "No five-hour cap. The weekly allowance still applies."
      reset = nil
      remaining = nil
      pace = nil
      return
    }
    let previous = meter.limit(provider,minutes).flatMap { meter.matchesQuotaBinding($0) ? $0:nil }
    guard let sample = previous, sample.valid(now) else {
      balance = previous?.state(now).capitalized ?? "Not reported"
      source = previous.map { $0.origin + ($0.time > 0 && $0.time <= now ? " · " + duration(now-$0.time) + " ago":"") } ?? ""
      hint = previous == nil ? "No allowance reading for this window." : "Waiting for a new provider reading."
      reset = nil
      remaining = nil
      pace = nil
      return
    }
    remaining = sample.leftPct
    balance = sample.leftPct.formatted(.number.precision(.fractionLength(0...4))) + "% left"
    source = sample.origin + " · " + duration(now-sample.time) + " ago"
    reset = "Resets in " + duration(sample.reset-now)
    pace = PlanPaceText.current(meter.pace(provider,minutes,at:now),at:now)
    hint = [sample.summary,source,"Resets " + dateAt(sample.reset).formatted(date:.abbreviated,time:.shortened),
            pace?.pattern?.title ?? "",pace?.pattern?.context ?? "",pace?.recentTitle ?? "Pace unavailable",
            pace?.detail ?? ""].filter { !$0.isEmpty }.joined(separator:" · ")
  }
}

private struct ProviderAllowances:View {
  let meter:Meter
  let provider:Int

  private func window(_ minutes:Int,_ now:Int) -> some View {
    let row = ProviderAllowance(meter,provider:provider,minutes:minutes,at:now)
    return VStack(alignment:.leading,spacing:3) {
      HStack(alignment:.firstTextBaseline,spacing:7) {
        Text(row.label).font(.callout.weight(.bold)).foregroundStyle(palette[provider])
        Text(verbatim:row.balance).font(.headline)
        Spacer(minLength:3)
        if let reset = row.reset { Text(verbatim:reset).font(.callout).foregroundStyle(soft) }
      }
      if let pace = row.pace {
        if let usual = pace.pattern {
          Text(verbatim:usual.title).font(.callout.weight(.semibold)).foregroundStyle(usual.tint)
          Text(verbatim:usual.context).font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
        }
        HStack(alignment:.firstTextBaseline) {
          Text(verbatim:pace.recentTitle).font(.callout.weight(.semibold)).foregroundStyle(pace.tint)
          Spacer(minLength:0)
          Text(verbatim:row.source).font(.caption2).foregroundStyle(soft).lineLimit(1).minimumScaleFactor(0.8)
        }
        Text(verbatim:pace.detail).font(.caption).foregroundStyle(soft)
          .fixedSize(horizontal:false,vertical:true)
        if pace.learningPattern {
          Text("Usual pattern needs more history").font(.caption2).foregroundStyle(soft)
        }
      } else {
        let hint = row.remaining == nil ? row.hint : "Pace unavailable"
        Text(verbatim:[row.source,hint].filter { !$0.isEmpty }.joined(separator:" · "))
          .font(.callout).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
      }
    }.monospacedDigit().frame(maxWidth:.infinity,alignment:.topLeading)
      .accessibilityElement(children:.contain).accessibilityHint(row.hint)
      .help(row.hint).accessibilityIdentifier("providerAllowance\(minutes)")
  }

  var body:some View {
    TimelineView(.periodic(from:.now,by:1)) { clock in
      let now = stamp(clock.date)
      ViewThatFits(in:.horizontal) {
        HStack(alignment:.top,spacing:14) {
          window(300,now).frame(minWidth:292)
          Divider()
          window(10080,now).frame(minWidth:292)
        }.fixedSize(horizontal:false,vertical:true)
        VStack(alignment:.leading,spacing:9) {
          window(300,now)
          Divider()
          window(10080,now)
        }
      }
    }.padding(.horizontal,12).padding(.vertical,7)
      .background(panelSurface,in:RoundedRectangle(cornerRadius:10))
      .overlay(RoundedRectangle(cornerRadius:10).stroke(panelEdge))
  }
}

// Each page owns view preferences only. The one collector publishes data to the dashboard.
struct ProviderView: View {
  @ObservedObject var page: Store
  let i: Int
  let d: ViewData
  var compactHeight = false
  let back: () -> Void

  private var scoped: ViewData {
    var subset = d
    subset.agents = d.agents.filter { $0.provider == i }
    return subset
  }
  private var live: Bool { page.group == "Live agents" }
  var body: some View {
    let busy = d.meter.recent.filter { $0.provider == i && $0.running }.count
    HStack(spacing:10) {
      Button(action:back) { Image(systemName:"chevron.left") }.help("Back to previous page")
      Brand(index:i)
      Text(providers[i]).font(.title2.bold()).lineLimit(1)
      Spacer()
      if page.loading { ProgressView().controlSize(.small) }
      if QuotaPolicy.supported(i) { ExplainAllowance(provider:i,meter:d.meter) }
      if !live { PeriodPicker(store:page) }
      Text(dateAt(d.meter.updated).formatted(date:.omitted,time:.standard))
        .font(.caption.monospacedDigit()).foregroundStyle(soft).help("Latest collector update")
    }
    HStack(spacing:12) {
      Picker("View", selection:$page.group) {
        Text("Models").tag("Models")
        Text("Sessions").tag("Sessions")
        Text("Daily").tag("Days")
        Text("Live agents · \(busy)").tag("Live agents")
      }.pickerStyle(.segmented).labelsHidden().frame(width:365)
      Spacer()
      if QuotaPolicy.supported(i) {
        TimelineView(.periodic(from:.now,by:1)) { clock in
          let now = stamp(clock.date)
          if let summary = PlanPaceText.guidance(d.meter.planGuidance(i,at:now),at:now) {
            VStack(alignment:.trailing,spacing:3) {
              Text(verbatim:"Plan estimate · " + summary.title).font(.callout.weight(.semibold))
                .foregroundStyle(summary.tint)
              Text(verbatim:summary.detail).font(.caption).foregroundStyle(soft)
                .lineLimit(summary.earlierLimit ? 4 : 2).multilineTextAlignment(.trailing)
            }.monospacedDigit().help(summary.detail).accessibilityElement(children:.combine)
          } else {
            Text("Plan allowance at current pace").foregroundStyle(soft).font(.callout)
          }
        }
      }
    }.lineLimit(1).minimumScaleFactor(0.8)
    if QuotaPolicy.supported(i) { ProviderAllowances(meter:d.meter,provider:i) }
    if live {
      LiveControls(store:page)
      LiveTable(store:page,d:scoped)
    } else {
      PeriodDates(store:page)
      if d.indexing > 0 {
        Text("Indexing · totals may change as records arrive.").font(.caption).foregroundStyle(soft)
      }
      VStack(alignment:.leading,spacing:compactHeight ? 4:14) {
        HistoryView(store:page,pinned:true,compactHeight:compactHeight)
      }
    }
  }
}

struct PeriodPicker: View {
  @ObservedObject var store: Store
  var body: some View {
    Picker("Period", selection: $store.span) {
      if store.tab != 0 { Text("Live · \(store.chartMinutes) min").tag("Live") }
      ForEach(["Today", "Last 5 hours", "7 days", "Month", "30 days", "All time", "Custom"],id:\.self) {
        Text($0)
      }
    }.labelsHidden().frame(width:138).onChange(of:store.span) { _,_ in
      store.timeFilter = nil
      store.reload()
    }
  }
}

struct PeriodDates: View {
  @ObservedObject var store: Store
  var body: some View {
    if store.span == "Custom" {
      HStack {
        DatePicker("From", selection:$store.from, in: ...Date(), displayedComponents:.date)
        DatePicker("Through", selection:$store.to, in: ...Date(), displayedComponents:.date)
        if midnight(stamp(store.to)) < midnight(stamp(store.from)) {
          Text("End precedes start").foregroundStyle(.orange)
        }
        Spacer()
      }.onChange(of:store.from) { _,_ in store.timeFilter = nil; store.reload() }
        .onChange(of:store.to) { _,_ in store.timeFilter = nil; store.reload() }
    }
    if !store.period.notice.isEmpty && store.span != "Live" {
      Text(store.period.notice).foregroundStyle(.orange)
    }
  }
}

// The same period controls, chart, row expansion and telemetry table serve both scopes.
struct QuotaWorkspace: View {
  @ObservedObject var store: Store
  let d: ViewData
  var body: some View {
    HStack {
      Picker("Breakdown",selection:Binding(get:{store.comparison?.group ?? "Overview"},
                                         set:{store.compare($0)})) {
        ForEach(["Overview","Providers","Accounts","Models","Sessions","Days"],id:\.self) { Text($0) }
      }.pickerStyle(.segmented).labelsHidden().frame(maxWidth:505)
      Spacer()
      if let page = store.comparison { PeriodPicker(store:page) }
    }
    if let page = store.comparison {
      PeriodDates(store:page)
      HistoryView(store:page,pinned:true)
    } else {
      QuotasView(store:store,d:d)
    }
  }
}

struct UsageComparison: View {
  @ObservedObject var store: Store
  let meter: Meter
  struct Values {
    let ids: [Int]
    let amounts: [Int?]
    let partial: Set<Int>
    let cacheHints: [Int:String]
    let total: Int?
    var totalLabel: String { total.map { $0.formatted() + (partial.isEmpty ? "" : "*") } ?? "—" }

    init(_ meter: Meter, window: String, metric: String, visible: [Int]) {
      let rows = window == "7 days" ? meter.week : window == "5h" ? meter.fiveHourTokens ?? [] : meter.today
      var incomplete = Set<Int>()
      var hints = [Int:String]()
      let values: [Int?] = rows.enumerated().map { i,row in
        switch metric {
        case "Excl. reads": return row.uncached
        case "Input": return row.fresh
        case "Cache reads":
          let reading = window == "Today" ? meter.cacheReads(i) : row.cacheReading
          hints[i] = window + " · " + reading.coverageLabel
          if reading.partial || (reading.value == nil && row.total > 0) { incomplete.insert(i) }
          return reading.value
        case "Output": return row.output
        default: return row.total
        }
      }
      amounts = values
      cacheHints = hints
      ids = visible.filter { values.indices.contains($0) }.sorted {
        let a = values[$0] ?? -1, b = values[$1] ?? -1
        return a == b ? $0 < $1 : a > b
      }
      partial = incomplete.intersection(ids)
      let reported = ids.compactMap { values[$0] }
      total = reported.isEmpty && metric == "Cache reads" ? nil : reported.reduce(0,+)
    }
    func share(_ i:Int) -> Double? {
      guard let n = amounts[i], let total, total > 0 else { return nil }
      return Double(n) / Double(total)
    }
    func difference(_ i:Int, from base:Int) -> String {
      guard let current = amounts[i], let reference = amounts[base],
            !partial.contains(i), !partial.contains(base) else { return "—" }
      if i == base { return "Reference" }
      let delta = current - reference
      return (delta > 0 ? "+" : "") + delta.formatted()
    }
  }
  var body: some View {
    let values = Values(meter,window:store.compareWindow,metric:store.compareMetric,visible:meter.visible)
    let ids = values.ids
    let base = ids.contains(store.compareBase) ? store.compareBase : (ids.first ?? -1)
    VStack(alignment:.leading,spacing:9) {
      HStack(spacing:10) {
        Text("Usage share").font(.headline)
        Text(values.totalLabel).monospacedDigit().foregroundStyle(accent).textSelection(.enabled)
        Spacer()
        Picker("Metric",selection:$store.compareMetric) {
          ForEach(["Total","Excl. reads","Input","Cache reads","Output"],id:\.self) { Text($0) }
        }.labelsHidden().frame(width:130)
        Picker("Window",selection:$store.compareWindow) {
          ForEach(["5h","Today","7 days"],id:\.self) { Text($0) }
        }.labelsHidden().pickerStyle(.segmented).frame(width:182)
      }
      if base >= 0 {
        HStack {
          Text(values.partial.isEmpty ? "Share of selected tokens" : "Share of recorded reads only").foregroundStyle(soft)
          Spacer()
          Picker("Difference vs",selection:Binding(get:{base},set:{store.compareBase = $0})) {
            ForEach(ids,id:\.self) { i in Text(providers[i]).tag(i) }
          }.frame(width:245)
        }.font(.caption).controlSize(.small)
        ForEach(ids,id:\.self) { i in
          let share = values.share(i)
          let amount = values.amounts[i].map { $0.formatted() + (values.partial.contains(i) ? "*" : "") }
          Button { store.openSource(i) } label: {
            HStack(spacing:10) {
              HStack(spacing:5) { Brand(index:i); Text(providers[i]).lineLimit(1) }
                .frame(width:150,alignment:.leading)
              GeometryReader { g in
                Capsule().fill(.white.opacity(0.07))
                Capsule().fill(palette[i]).frame(width:g.size.width*(share ?? 0))
              }.frame(height:8)
              Text(pct(share.map { 100*$0 })).frame(width:64,alignment:.trailing)
              Text(amount ?? "—").frame(width:130,alignment:.trailing)
              Text(values.difference(i,from:base))
                .foregroundStyle(i == base ? soft : palette[i]).frame(width:136,alignment:.trailing)
            }.monospacedDigit().contentShape(Rectangle())
          }.buttonStyle(.plain).help(values.cacheHints[i] ?? meter.providerPreview(i))
        }
      } else {
        Text("No readings for this window.").foregroundStyle(soft)
      }
      if store.compareMetric == "Cache reads" {
        Text("* Partial reporting. — Unknown. Differences require complete cache counts for both providers.")
          .font(.caption).foregroundStyle(soft)
      }
      Text(store.compareWindow == "5h" ? "Last 300 complete minutes. Provider reset windows can differ." :
        "Usage is token volume across accounts. Each subscription has its own limits.")
        .font(.caption).foregroundStyle(soft)
    }.modifier(Panel())
  }
}
