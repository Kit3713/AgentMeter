import Foundation

/// Controller-side presentation for one selected machine. The source is either
/// an already checked scoped report or the bounded public dashboard snapshot.
/// The same cells, chart values and navigation choices go to both clients.
struct MachineUsagePanel {
  fileprivate typealias Row = ObjectMap
  private var cards = [Row]()
  private var sections = [Row]()
  private var links = [[String:String]]()
  private var notes = [String]()
  private var stale = false

  private static let missing = "—"
  private static func numeric(_ raw:Any?) -> NSNumber? {
    guard let n = raw as? NSNumber, !isBoolean(n), n.doubleValue.isFinite else { return nil }
    return n
  }
  private static func value(_ raw:Any?,_ suffix:String = "") -> String {
    guard let n = numeric(raw) else { return missing }
    if let integer = Int(exactly:n) { return integer.formatted() + suffix }
    let x = n.doubleValue
    return (x != 0 && abs(x) < 0.001 ? String(format:"%.6g",x) :
            x.formatted(.number.precision(.fractionLength(0...3)))) + suffix
  }
  private static func price(_ raw:Any?) -> String {
    guard let n = numeric(raw) else { return missing }
    let x = n.doubleValue
    if x != 0 && abs(x) < 0.000001 { return x < 0 ? "−<$0.000001" : "<$0.000001" }
    return x.formatted(.currency(code:"USD").precision(.fractionLength(2...6)))
  }
  private static func time(_ raw:Any?) -> String {
    guard let n = numeric(raw), let tick = Int(exactly:n), (1...4_102_444_800).contains(tick) else { return missing }
    return Date(timeIntervalSince1970:Double(tick)).formatted(date:.abbreviated,time:.shortened)
  }
  private static func cache(_ row:Row) -> String {
    let tokens = numeric(row["cached"]).flatMap { Int(exactly:$0) } ?? -1
    let known = numeric(row["cacheKnown"]).flatMap { Int(exactly:$0) }
    let records = numeric(row["records"]).flatMap { Int(exactly:$0) }
    return CacheReading(tokens,known:known,records:records).label
  }
  private static func masked(_ key:Any?,_ kind:String) -> String {
    guard let id = key as? String, FleetID.valid(id) else { return kind }
    return kind + " " + id.prefix(8)
  }
  private static func family(_ raw:Any?) -> String? {
    guard let name = raw as? String, FleetProjection.providers.contains(name) else { return nil }
    return name
  }
  private static func label(_ item:Row,by:String) -> String {
    if item["unassigned"] as? Bool == true { return "Unassigned" }
    if by == "all" { return "All" }
    if by == "provider", let provider = family(item["key"]) { return provider }
    if ["minute","5m","15m","hour","day","weekday","heatmap"].contains(by),
       let stamp = item["key"] as? String, !FleetID.valid(stamp) { return stamp }
    return masked(item["key"],AnalyticsWorkspace.title(by))
  }

  private mutating func card(_ label:String,_ value:String,_ detail:String = "") {
    cards.append(["label":label,"value":value,"detail":detail])
  }
  private mutating func table(_ title:String,_ columns:[String],_ rows:[[String]],
                              series:[String] = [],bars:[[Any?]] = [],mode:String = "groups") {
    guard !rows.isEmpty else { return }
    var section:Row = ["title":title,"columns":columns,"rows":rows]
    if !series.isEmpty, bars.count == rows.count, bars.allSatisfy({ $0.count == series.count }) {
      let points = bars.map { row in row.map { raw -> Any in
        guard let number = Self.numeric(raw), number.doubleValue >= 0 else { return NSNull() }
        return number
      } }
      if points.joined().contains(where:{ $0 is NSNumber }) {
        section["series"] = series
        section["bars"] = points
        section["mode"] = mode
      }
    }
    sections.append(section)
  }
  private mutating func link(_ title:String,_ tool:String,_ group:String = "") {
    links.append(["title":title,"tool":tool,"group":group])
  }
  private var document:Row? {
    guard !cards.isEmpty || !sections.isEmpty else { return nil }
    return ["cards":cards,"sections":sections,"notes":notes,"links":links]
  }

  // The checked analytics labels encode the reporter's calendar position.
  // Slot numbers index the original rows, leaving missing hours unfilled.
  private mutating func calendar(_ names:[String]) {
    guard let index = sections.indices.last, sections[index]["bars"] != nil else { return }
    let days = ["Mon","Tue","Wed","Thu","Fri","Sat","Sun"]
    var slots = [Int](repeating:-1,count:7*24)
    for (row,label) in names.enumerated() {
      let parts = label.split(separator:" ")
      guard parts.count == 2, let day = days.firstIndex(of:String(parts[0])),
            parts[1].count == 5, parts[1].hasSuffix(":00"),
            let hour = Int(parts[1].prefix(2)), (0...23).contains(hour),
            slots[day*24+hour] == -1 else { return }
      slots[day*24+hour] = row
    }
    sections[index]["mode"] = "heatmap"
    sections[index]["days"] = days
    sections[index]["slots"] = slots
    notes.append("Color shows the selected period. Blank hours have no reading on this page. The table includes earlier values where available.")
  }

  static func managed(query:FleetToolQuery, report:ObjectMap, stale:Bool,at now:Int = epoch(),explain:Bool = false) -> ObjectMap? {
    guard query.name.titles.area == "Usage" || query.name == .accounts else { return nil }
    var panel = Self(stale:stale)
    let rows = report["rows"] as? [Row] ?? []
    let total = report["overall"] as? Row ?? [:]
    let by = query.by ?? "provider"
    switch query.name {
    case .history:
      panel.history(report,by:by,rows:rows)
      panel.link("Token mix","tokens")
      panel.link("Custom period and breakdown","query","provider")
      panel.link("API costs by period","query costs","provider")
    case .tokens:
      let today = report["today"] as? Row ?? [:], week = report["week"] as? Row ?? [:]
      panel.card("Today",value(today["total"]),"Recorded tokens")
      panel.card("Seven days",value(week["total"]),"Recorded tokens")
      if report["projectedHour"] != nil { panel.card("Previous hour",value(report["projectedHour"]),"60 complete minutes") }
      panel.mix("Token mix",["Today","Seven days"],[today,week])
      panel.mix("Accounts today",rows.map { masked($0["key"],"Account") },rows)
      panel.link("Hourly history","history","1h")
      panel.link("Daily history","history","1d")
      panel.link("Custom period and breakdown","query","provider")
    case .accounts:
      let accounts = report["accounts"] as? [Row] ?? []
      let names = accounts.map { masked($0["account"],family(($0["provider"] as? String)?.capitalized) ?? "Account") }
      var windows = [Row](), labels = [String](), models = [Row](), modelNames = [String]()
      for (name,account) in zip(names,accounts) {
        for row in account["windows"] as? [Row] ?? [] {
          var window = row
          window["provider"] = account["provider"]
          windows.append(window)
          labels.append(name)
        }
        for model in account["models"] as? [Row] ?? [] {
          models.append(model)
          modelNames.append(name + " · " + masked(model["key"],"Model"))
        }
      }
      panel.quotas(windows,labels:labels,now:now)
      // Preserve the normal account report on old or stale snapshots.
      guard panel.sections.first?["paceRows"] != nil else { return nil }
      panel.mix("Accounts today",names,accounts)
      panel.mix("Usage by model",modelNames,models)
    case .quotas,.resets,.claude:
      let claude = query.name == .claude
      if let usage = report["todayAllClaudeAccounts"] as? Row {
        panel.card("Claude today",value(usage["total"]),"All enabled accounts")
        panel.mix("Token mix",["All Claude accounts"],[usage])
      }
      let windows = report[claude ? "primaryQuota":"windows"] as? [Row] ?? []
      panel.quotas(windows,labels:windows.map { item in
        if claude { return "Claude primary" }
        return masked(item["account"],family(item["provider"]) ?? "Account")
      },now:now,explain:query.name == .quotas && explain,claudeOnly:claude)
      if query.name != .quotas { panel.link("All windows","quotas","all") }
      if query.name != .resets { panel.link("Upcoming resets","resets") }
      if !claude { panel.link("Claude usage","claude") }
    case .analytics,.analyticsCosts,.query,.queryCosts,.models,.tps:
      panel.analytics(query,report,rows:rows,total:total)
    case .finance:
      panel.finance(report,rows:rows,total:total,by:by,now:now)
      panel.link("Price catalog","prices")
      panel.link("Cost settings","finance settings")
    case .prices:
      panel.prices(report,rows:rows)
      panel.link("Monthly costs","finance","provider")
    // Preserve the existing validated controls for backups, settings and validation.
    default: return nil
    }
    var document = panel.document
    if query.explainQuota, query.selections?["--account"] != nil {
      document?["days"] = report["days"]
    }
    return document
  }

  /// Ordinary reports describe a single capture since reporter midnight.
  /// Never synthesize chart history, account links or a monthly bill from it.
  static func shared(page:String,report:ObjectMap,at now:Int = epoch()) -> ObjectMap? {
    guard let stamp = report["timestamp"] as? Int, (1...4_102_444_800).contains(stamp) else { return nil }
    var panel = Self(stale:report["fresh"] as? Bool != true)
    let readings = report["readings"] as? [String:[Row]] ?? [:]
    func observed(_ group:String) -> ([String],[Row]) {
      var labels = [String](), rows = [Row]()
      for record in (readings[group] ?? []).prefix(96) {
        guard var fields = record["values"] as? Row else { continue }
        let provider = family(record["tool"]) ?? "Provider"
        if group == "quotas" { labels.append(FleetQuotaPace.sharedLabel(provider,row:record)) }
        else { labels.append(group == "models" ? provider + " · Model " + String(labels.count+1) : provider) }
        if let known = record["cacheKnown"] { fields["cacheKnown"] = known }
        if let count = record["records"] { fields["records"] = count }
        if group == "quotas" {
          fields["provider"] = provider
          fields["source"] = "Shared report"
          fields["pace"] = record["pace"]
          fields["paceValidUntil"] = report["freshUntil"]
          fields["planGuidance"] = record["planGuidance"]
        }
        rows.append(fields)
      }
      return (labels,rows)
    }
    if page == "Quotas" {
      guard !panel.stale else { return nil }
      let (labels,windows) = observed("quotas")
      guard !windows.isEmpty else { return nil }
      panel.quotas(windows,labels:labels,now:now)
      return panel.document
    }
    guard ["History","Analytics","Costs"].contains(page) else { return nil }
    var (labels,rows) = observed("usage")
    if rows.isEmpty {
      rows = Array((report["tools"] as? [Row] ?? []).prefix(96))
      if rows.isEmpty { rows = Array((report["tokens"] as? [Row] ?? []).prefix(96)) }
      labels = rows.map { family($0["id"] ?? $0["provider"]) ?? "Provider" }
    }
    guard !rows.isEmpty else { return nil }
    if let since = report["tokensSince"] as? Int, (1...stamp).contains(since) {
      panel.notes.append("Since reporter midnight · " + time(since) + " to " + time(stamp) + " in controller time.")
    } else {
      panel.notes.append("Captured " + time(stamp) + " in controller time. The reporter did not supply the start time.")
    }
    if report["tokensPartial"] as? Bool == true || report["truncated"] as? Bool == true {
      panel.notes.append("Partial collection. Some sources or records are missing.")
    }
    if page == "Costs" {
      guard rows.contains(where:{ numeric($0["estimatedUSD"]) != nil || $0["pricedRecords"] != nil || $0["priced"] != nil }) else { return nil }
      if let estimate = numeric(report["estimatedUSD"]) {
        panel.card("API equivalent",price(estimate),"Priced records only")
      }
      panel.table("API estimates since midnight",["Provider","API equivalent","Priced","Records"],
        zip(labels,rows).map { label,row in
          [label,price(row["estimatedUSD"]),value(row["pricedRecords"] ?? row["priced"]),value(row["records"])]
        },series:["API equivalent · USD"],bars:rows.map { [$0["estimatedUSD"]] })
      panel.notes.append("Monthly budgets, subscriptions and entered bills require the selected machine’s Costs report.")
    } else {
      if let total = numeric(report["totalTokens"]) {
        panel.card("Reported tokens",value(total),"Since reporter midnight")
      }
      panel.mix("Usage since midnight",labels,rows)
      let (models,details) = observed("models")
      if page == "Analytics" { panel.mix("Reported models",models,details) }
      panel.notes.append("Use a scoped report for earlier intervals and comparisons. Missing readings stay unknown.")
    }
    return panel.document
  }
}

private extension MachineUsagePanel {
  mutating func history(_ report:Row,by:String,rows:[Row]) {
    let series = rows.sorted { ($0["start"] as? Int ?? 0) < ($1["start"] as? Int ?? 0) }
    let accounts = report["keys"] as? [String] ?? []
    let labels = accounts.map { Self.masked($0,"Account") }
    if let latest = series.last {
      card("Latest interval",Self.value(latest["total"]),"Tokens · " + by)
      card("Interval start",Self.time(latest["start"]),"Controller time")
    }
    let data = series.map { row -> [String] in
      let counts = row["counts"] as? [Int] ?? []
      let detail = labels.indices.map { counts.indices.contains($0) ? counts[$0].formatted() : Self.missing }
      return [Self.time(row["start"]),Self.value(row["total"])] + detail
    }
    table("Token history · " + by,["Interval start","All tokens"] + labels,data,
          series:["Tokens"],bars:series.map { [$0["total"]] },mode:"time")
    if report["sampleSource"] as? String == "archive" {
      notes.append("Each bar is a reported interval. Gaps without records are omitted.")
    }
  }

  mutating func mix(_ title:String,_ labels:[String],_ rows:[Row]) {
    guard labels.count == rows.count, !rows.isEmpty else { return }
    let hasTotals = rows.contains { $0["total"] != nil }
    let fields = [("input","Fresh input"),("cached","Cache reads"),("output","Output"),
                  ("write","Cache writes¹"),("thinking","Reasoning¹"),("records","Records")]
    let selected = fields.filter { key,_ in rows.contains { $0[key] != nil } }
    guard !selected.isEmpty else { return }
    let columns = ["Source"] + (hasTotals ? ["All tokens"] : []) + selected.map { $0.1 }
    let cells = zip(labels,rows).map { label,row -> [String] in
      var values = [label]
      if hasTotals { values.append(Self.value(row["total"])) }
      for (key,_) in selected {
        values.append(key == "cached" ? Self.cache(row) : Self.value(row[key]))
      }
      return values
    }
    let points:[[Any?]] = rows.map { row in
      [row["input"],Self.cache(row) == Self.missing ? nil : row["cached"],row["output"]]
    }
    table(title,columns,cells,series:["Fresh input","Cache reads","Output"],bars:points)
    let hint = "* Partial cache coverage. ¹ Cache writes and reasoning are subsets of input and output."
    if !notes.contains(hint) { notes.append(hint) }
  }

  /// Never infer a product from a displayed account name or the viewer’s
  /// profile order. Old anonymized windows can legitimately omit the kind.
  static func markKind(_ row:Row) -> Int? {
    switch (row["provider"] as? String)?.lowercased() {
    case "codex": return 0
    case "claude","claude code": return 1
    case "antigravity":
      guard let index = numeric(row["sourceIndex"]).flatMap({ Int(exactly:$0) }),
            index == 2 || index == 3 else { return nil }
      return index
    case "grok": return 4
    default: return nil
    }
  }

  mutating func quotas(_ windows:[Row],labels:[String],now:Int,explain:Bool = false,claudeOnly:Bool = false) {
    guard windows.count == labels.count else { return }
    var cells = [[String]](), points = [[Any?]]()
    var estimates = [Row]()
    let includesTokens = windows.contains { $0["last300CompleteMinutesTokens"] != nil }
    for (label,row) in zip(labels,windows) {
      let minutes = Self.numeric(row["minutes"])?.intValue
      let span = minutes == 300 ? "5h" : minutes == 10080 ? "7d" : Self.missing
      let state = row["state"] as? String
      let uncapped = state == "no 5h cap" || state == "uncapped" || Self.numeric(row["uncapped"]) == 1
      let permitted = !uncapped && (state == nil || state == "fresh" || state == "reported")
      func percent(_ key:String) -> NSNumber? {
        guard permitted, let n = Self.numeric(row[key]), (0...100).contains(n.doubleValue) else { return nil }
        return n
      }
      let left = percent("remainingPct"), used = percent("usedPct")
      let recorded = state == "fresh" ? "Fresh at capture" : state ?? (left == nil ? "Unknown" : "Recorded")
      let status = row["superseded"] as? Bool == true ? "Newer reading available" :
        uncapped ? "No 5h cap" : stale && left != nil ? "At capture" : recorded
      var fields = [label + " · " + span,Self.value(left,"%"),Self.value(used,"%"),status,
                    Self.time(row["observed"]),Self.time(row["reset"])]
      if includesTokens { fields.append(Self.value(row["last300CompleteMinutesTokens"])) }
      cells.append(fields)
      points.append([left])
      var estimate = !stale && permitted && left != nil && used != nil
        ? FleetQuotaPace.displayRow(row,label:fields[0],at:now) : nil
      if estimate == nil, explain, !stale, row["superseded"] as? Bool != true,
         let account = row["account"] as? String, FleetID.valid(account),
         let minutes, QuotaPolicy.windows.contains(minutes) {
        var reference:Row = ["account":account,"minutes":minutes,"label":fields[0]]
        reference["observed"] = Self.numeric(row["observed"])
        estimate = reference
      }
      estimates.append(estimate ?? [:])
    }
    let title = stale ? "Allowance at capture" : "Recorded allowance"
    let columns = ["Account · Window","Remaining","Used","State","Observed","Resets"] +
      (includesTokens ? ["Tokens · last 300 min"] : [])
    table(title,columns,cells,series:["Remaining at capture · %"],bars:points,mode:"percent")
    if !cells.isEmpty, let index = sections.indices.last {
      sections[index]["providers"] = windows.map { row -> Any in
        if claudeOnly { return 1 }
        guard let kind = Self.markKind(row) else { return NSNull() }
        return kind
      }
      if estimates.contains(where:{ !$0.isEmpty }) { sections[index]["paceRows"] = estimates }
    }
    if includesTokens { notes.append("Tokens during the last 300 complete minutes are independent of plan limits.") }
  }

  mutating func analytics(_ query:FleetToolQuery,_ report:Row,rows:[Row],total:Row) {
    if let values = report["metrics"] as? [String:Row] {
      let comparison = Report.Values().comparison(with:Report.Values()).compactMap { metric -> [String]? in
        guard let item = values[metric.key] else { return nil }
        return [metric.label,Self.value(item["left"]),Self.value(item["right"]),Self.value(item["delta"]),
                Self.value(item["leftSamples"]),Self.value(item["rightSamples"])]
      }
      table("Model comparison",["Measurement","Left","Right","Difference","Left samples","Right samples"],comparison)
      notes.append("Difference is left minus right. Percentage differences are in points.")
      return
    }
    let group = query.by ?? "account-model"
    let names = rows.map { Self.label($0,by:group) }
    if query.name == .tps {
      card("Observed output",Self.value(report["observedTPS"]," tok/s"),"Last complete minute")
      let cells = zip(names,rows).map { name,row in
        [name,Self.value(row["observedTPS"]),Self.value(row["decodeTPS"]),Self.value(row["decodeSamples"]),
         Self.value(row["prefillTPS"]),Self.value(row["prefillSamples"]),Self.value(row["meanReportedTPS"])]
      }
      table("Throughput",["Model","Output / s","Decode / s","Decode samples","Prefill / s","Prefill samples","Reported / s"],
            cells,series:["Observed output · tokens/s"],bars:rows.map { [$0["observedTPS"]] })
      link("Model profiles","models")
      return
    }
    let metric = query.metric ?? "total"
    let unit = AnalyticsReport.unit(metric)
    let measurement = AnalyticsWorkspace.title(metric)
    func amount(_ raw:Any?,delta:Bool = false) -> String {
      guard let n = Self.numeric(raw) else { return Self.missing }
      if unit == "microUSD" { return Self.price(n.doubleValue/1_000_000) }
      return Self.value(n,unit == "%" ? (delta ? " pp":"%") : "")
    }
    func prior(_ row:Row) -> Any? { (row["previous"] as? Row)?["value"] ?? row["previous"] }
    func coverage(_ row:Row) -> String { Self.value(row["known"]) + " / " + Self.value(row["records"]) }
    let compare = total["previous"] != nil || rows.contains { $0["previous"] != nil }
    let units = unit == "microUSD" ? "API equivalent · USD" : unit
    card(measurement,amount(total["value"]),units)
    if compare {
      card("Earlier",amount(prior(total)),"Comparison period")
      card("Change",amount(total["delta"],delta:true),"Selected minus earlier")
    } else { card("Recorded output",Self.value(total["output"]),"Tokens") }
    card("Coverage",coverage(total),"Reporting / records")
    let cells = zip(names,rows).map { name,row -> [String] in
      var result = [name,amount(row["value"])]
      if compare { result += [amount(prior(row)),amount(row["delta"],delta:true)] }
      result += [coverage(row),Self.value(row["total"]),row["state"] as? String ?? Self.missing]
      return result
    }
    let columns = [AnalyticsWorkspace.title(group),measurement] + (compare ? ["Earlier","Change"] : []) +
                  ["Reporting / records","Tokens","State"]
    let heatmap = group == "heatmap"
    let showEarlier = compare && !heatmap
    table(measurement + " · " + units,columns,cells,series:showEarlier ? ["Selected","Earlier"] : [measurement],
          bars:rows.map { row -> [Any?] in showEarlier ? [row["value"],prior(row)] : [row["value"]] })
    if heatmap { calendar(names) }
    mix("Token mix",names,rows)
    profiles(query,labels:names,rows:rows)
    let timing = ["ttft-ms","turn-ms","decode-tps","prefill-tps","queue-ms","total-ms"]
    let keys = timing.filter { key in rows.contains { $0[key] != nil } }
    if !keys.isEmpty {
      let columns = [AnalyticsWorkspace.title(group)] + keys.map { AnalyticsWorkspace.title($0) + " · " + AnalyticsReport.unit($0) }
      table("Timing and speed",columns,zip(names,rows).map { name,row in [name] + keys.map { Self.value(row[$0]) } })
    }
    var distributions = [[String]]()
    for (label,row) in zip(["Overall"] + names,[total] + rows) {
      guard let data = row["distributions"] as? [String:Row] else { continue }
      for key in data.keys.sorted() {
        guard let item = data[key], let bounds = item["upperInclusive"] as? [Int], let last = bounds.last else { continue }
        func bin(_ field:String) -> String {
          guard let index = item[field] as? Int, (0...bounds.count).contains(index) else { return Self.missing }
          return index == bounds.count ? "> " + last.formatted() : "≤ " + bounds[index].formatted()
        }
        let labelUnit = AnalyticsWorkspace.title(key) + " · " + (item["unit"] as? String ?? "")
        distributions.append([label,labelUnit,bin("p50Bin"),bin("p90Bin"),bin("p95Bin"),bin("p99Bin"),Self.value(item["samples"])])
      }
    }
    table("Percentile bands",["Group","Measurement","P50","P90","P95","P99","Samples"],distributions)
    if query.name != .models { link("Model profiles","models") }
    link("Throughput","tps")
    if query.name == .analytics || query.name == .analyticsCosts {
      if !heatmap { link("Weekday and hour",query.name.rawValue,"heatmap") }
      if group != "day" { link("Daily comparison",query.name.rawValue,"day") }
      if group != "provider" { link("By provider",query.name.rawValue,"provider") }
    }
    if query.name == .analytics { link("Usage breakdown","query","provider") }
    if query.name == .query || query.name == .models { link("Compare periods","analytics","provider") }
    if query.name == .query || query.name == .queryCosts {
      link("Daily history","history","1d")
      link("Token mix","tokens")
    }
  }

  /// Render only dimensions included by this tool's permission and detail
  /// level. Preserve the reporter's percentages, sample counts and peaks.
  mutating func profiles(_ query:FleetToolQuery,labels:[String],rows:[Row]) {
    let group = AnalyticsWorkspace.title(query.by ?? "account-model")
    func formatted(_ key:String,_ value:Any?) -> String {
      if key.hasSuffix("USD") { return Self.price(value) }
      if key.hasSuffix("At") { return Self.time(value) }
      return Self.value(value,key.hasSuffix("Pct") ? "%" : "")
    }
    func details(_ title:String,_ items:[(String,String)]) -> Row? {
      let found = items.filter { key,_ in rows.contains { Self.numeric($0[key]) != nil } }
      guard !found.isEmpty else { return nil }
      let columns = [group] + found.map { $0.1 }
      let entries = zip(labels,rows).map { name,row in
        [name] + found.map { formatted($0.0,row[$0.0]) }
      }
      return ["title":title,"columns":columns,"rows":entries]
    }
    let panels:[(String,[(String,String)])] = [
      ("Efficiency",[("sharePct","Token share"),("cachePct","Cache hit"),("uncached","Excl. reads"),
                     ("avgUncached","Average / record"),("peakUncached","Peak / record")]),
      ("Reporting coverage",[("records","Records"),("cacheKnown","Cache reads"),("writeKnown","Cache writes"),
                             ("thinkingKnown","Reasoning"),("ttft-msKnown","First token"),
                             ("decode-tpsKnown","Decode speed"),("prefill-tpsKnown","Prefill speed")]),
      ("Pace",[("activeMinutes","Active minutes"),("tokensPerActiveMinute","Tokens / active min"),
               ("peakMinute","Peak / min"),("peakMinuteAt","Peak time"),("peakRecordsMinute","Peak records / min"),
               ("longestGapSeconds","Longest gap · s")]),
      ("Peaks",[("peakInput","Max input"),("peakOutput","Max output"),("cachedRecords","With reads"),
                ("longPrompts",">100k input"),("peakUncachedAt","Peak time")]),
      ("Record mix",[("avgInput","Avg input"),("avgOutput","Avg output"),("outputSharePct","Output share"),
                     ("thinkingSharePct","Reasoning share"),("writeSharePct","Cache write share"),
                     ("longInput","Input over 100k")]),
      ("Outcomes",[("completed","Completed"),("limited","Limited"),("tool-stop","Tool stop"),
                   ("blocked","Blocked"),("failed","Failed"),("other-stop","Other stops"),("tool-calls","Tool calls")])
    ]
    for (title,items) in panels {
      if let section = details(title,items) { sections.append(section) }
    }
    if query.permission == .costs,
       let costs = details("API components",[("pricedRecords","Priced"),("inputUSD","Input"),("cachedUSD","Reads"),
                                              ("writeUSD","Writes"),("outputUSD","Output"),("estimatedUSD","API equivalent")]) {
      sections.append(costs)
    }
  }
}

private extension MachineUsagePanel {
  mutating func finance(_ report:Row,rows:[Row],total:Row,by:String,now:Int) {
    let ledger = report["observed"] as? Row ?? [:]
    let subscriptions = report["subscriptions"] as? Row ?? [:]
    let local = report["local"] as? Row ?? [:]
    let forecast = report["forecast"] as? Row ?? [:]
    card("API equivalent",Self.price(total["estimatedUSD"]),Self.value(total["pricedRecords"]) + " priced · " +
         Self.value(total["unpricedRecords"]) + " unpriced")
    card("Entered bills",Self.price(ledger["billedUSD"]),Self.value(ledger["entries"]," entries"))
    card("Monthly fees",Self.price(subscriptions["monthlyUSD"]),"Configured subscriptions")
    let modeled = local["energySource"] as? String == "modeled-runtime"
    card("Local operating cost",Self.price(local["operatingUSD"]),modeled ? "Includes estimated energy" :
         "Lower bound " + Self.price(local["minimumOperatingUSD"]))
    let names = rows.map { Self.label($0,by:by) }
    let groups = zip(names,rows).map { label,row in
      [label,Self.price(row["estimatedUSD"]),Self.value(row["pricedRecords"]),Self.value(row["unpricedRecords"]),
       Self.value(row["records"]),Self.value(row["total"])]
    }
    table("API equivalent · " + (report["month"] as? String ?? "selected month"),
          [AnalyticsWorkspace.title(by),"Estimate","Priced","Unpriced","Records","Tokens"],groups,
          series:["Estimated USD"],bars:rows.map { [$0["estimatedUSD"]] })
    let amounts = [("inputUSD","Fresh input"),("cachedUSD","Cache reads"),("writeUSD","Cache writes"),
                   ("outputUSD","Output"),("cacheEffectUSD","Cache effect")]
    let components = amounts.compactMap { key,title -> [String]? in
      guard total[key] != nil else { return nil }
      return [title,Self.price(total[key])]
    }
    table("API components",["Component","Estimate"],components)
    let budgets = report["budgets"] as? [Row] ?? []
    let usage = budgets.map { budget -> [String] in
      let basis = budget["basis"] as? String ?? ""
      var title = basis == "api" ? "API" : basis.capitalized
      if budget["project"] is String { title += " · " + Self.masked(budget["project"],"Project") }
      let lower = Self.numeric(budget["usedUSD"]) == nil && Self.numeric(budget["minimumUSD"]) != nil
      let amount = lower ? "≥ " + Self.price(budget["minimumUSD"]) : Self.price(budget["usedUSD"])
      let percent = lower && Self.numeric(budget["minimumPct"]) != nil ?
        "≥ " + Self.value(budget["minimumPct"],"%") : Self.value(budget["usedPct"],"%")
      return [title,amount,Self.price(budget["limitUSD"]),percent,Self.value(budget["warnPct"],"%"),
              Self.price(budget["projectedUSD"]),budget["state"] as? String ?? Self.missing]
    }
    table("Budgets",["Scope","Used","Limit","Share","Warning","Projected","State"],usage)
    let localEnergy = FinanceDisplay().energyRows(local,budgets:budgets)
    if !localEnergy.isEmpty {
      let energy = localEnergy.map { row in
        ["title","value","note","detail"].map { row[$0] as? String ?? Self.missing }
      }
      table("Local AI energy",["Measurement","Value","Budget and forecast","Evidence"],energy)
      notes.append("Operating cost includes electricity and allocated hardware. Budgets never stop jobs.")
    }
    var estimates = [[String]]()
    if !forecast.isEmpty {
      let state = (forecast["state"] as? String ?? Self.missing).replacingOccurrences(of:"-",with:" ")
      estimates.append(["API forecast",Self.price(forecast["projectedUSD"]),state + " · " + Self.value(forecast["days"]," days")])
    }
    if !local.isEmpty {
      let source = local["energySource"] as? String ?? Self.missing
      estimates.append(["Electricity",Self.price(local["electricityUSD"]),Self.value(local["kWh"]," kWh") + " · " + source])
      estimates.append(["Hardware",Self.price(local["amortizationUSD"]),"Allocated amortization for the elapsed month"])
      estimates.append(["Recorded energy",Self.value(local["recordedWh"]," Wh"),Self.value(local["energyRecords"]," records")])
    }
    table("Forecast and local costs",["Measurement","Value","Basis"],estimates)
    let plans = subscriptions["plans"] as? [Row] ?? []
    let costs = FinanceDisplay()
    table("Subscriptions",["Plan","Monthly fee","Available / accounts","Tokens","API equivalent"],
          plans.map { plan in
            let accounts = Self.value(plan["availableAccounts"]) + " / " + Self.value(plan["accounts"])
            return [Self.masked(plan["id"],"Plan"),Self.price(plan["monthlyUSD"]),accounts,
                    Self.value(plan["tokens"]),costs.planEstimate(plan)]
          })
    var windows = [[String]]()
    var paceRows = [Row]()
    for plan in plans {
      for window in plan["windows"] as? [Row] ?? [] {
        let name = Self.masked(plan["id"],"Plan")
        let span = window["minutes"] as? Int == 300 ? "5h" : "7d"
        let state = window["state"] as? String ?? "unknown"
        var pace = stale ? [:] : FinancePlanPace.row(window,label:name + " · " + span,at:now)
        if !pace.isEmpty, let guidance = plan["planGuidance"] as? Row {
          pace["planGuidance"] = QuotaGuidance.current(guidance,at:now)
        }
        paceRows.append(pace)
        windows.append([name,span,state == "fresh" ? Self.value(window["usedPct"],"%") : Self.missing,
                        state,Self.time(window["observed"]),Self.time(window["reset"])])
      }
    }
    table("Plan windows at capture",["Plan","Window","Used","State","Observed","Resets"],windows)
    if paceRows.contains(where:{ !$0.isEmpty }), let index = sections.indices.last {
      sections[index]["paceRows"] = paceRows
    }
    let alternatives = local["alternatives"] as? [Row] ?? []
    if !alternatives.isEmpty { notes.append("Local alternatives use the recorded feed. " + LabCommand.originNote) }
    table("Local alternatives",["Scenario","API equivalent","Difference","Basis"],alternatives.map { row in
      [Self.masked(row["model"],"Model"),Self.price(row["estimatedUSD"]),Self.price(row["differenceUSD"]),
       row["basis"] as? String ?? Self.missing]
    })
  }

  mutating func prices(_ report:Row,rows:[Row]) {
    card("Rates",Self.value(report["matches"]),"USD per million tokens")
    card("Overrides",Self.value(report["overrideCount"]),"Accounted for in catalog")
    card("Unpriced",Self.value(report["unpricedCount"]),"No applicable rates")
    let cells = rows.compactMap { row -> [String]? in
      guard let rates = row["rates"] as? [Double], rates.count == 8 else { return nil }
      var cells = [Self.masked(row["model"],"Model")]
      cells += rates.prefix(5).map { Self.price($0) }
      cells.append(row["origin"] as? String ?? Self.missing)
      cells += rates[5] > 0 ? [Self.value(rates[5]),Self.value(rates[6],"×"),Self.value(rates[7],"×")] :
        [Self.missing,Self.missing,Self.missing]
      return cells
    }
    table("Price catalog",["Model","Input","Cache","Output","Short write","Long write","Origin",
                           "Above tokens","Input rate","Output rate"],cells)
  }
}
