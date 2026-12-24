import Foundation
import AgentMeterCore

// Both desktop variants and command-line tools read the same user-owned override file.
enum PriceBook {
  static let file = home.appendingPathComponent(".agentmeter/prices.json")
  static let fields = ["Input","Cache read","Output","Short write","Long write","Tier above","Input ×","Output ×"]
  static let defaults:[String:[Double]] = {
    var rates = [String:[Double]]()
    for index in 0..<am_rate_count() {
      let r = am_rate_at(index)
      rates[String(cString:r.model)] = [r.input,r.read,r.output,r.write,r.extended,Double(r.threshold),r.longInput,r.longOutput]
    }
    return rates
  }()
  static func valid(_ key:String,_ values:[Double]) -> Bool {
    guard key.range(of:#"\A[a-z0-9][a-z0-9._:/+@ -]{0,94}\z"#,options:.regularExpression) != nil,
      values.count == 8, values[5].rounded() == values[5], (-1...1e9).contains(values[5]) else { return false }
    return values.prefix(5).allSatisfy { (0...100000).contains($0) }
      && values.suffix(2).allSatisfy { (0...100).contains($0) && $0>0 }
  }
  static func load() throws -> [String:[Double]] {
    guard fm.fileExists(atPath:file.path) else { return [:] }
    let data = try Data(contentsOf:file)
    let prices = try JSONDecoder().decode([String:[Double]].self,from:data)
    guard prices.count <= 512, prices.allSatisfy({ valid($0.key,$0.value) }) else { throw CocoaError(.fileReadCorruptFile) }
    return prices
  }
  static let overrides = (try? load()) ?? [:]
  static func quote(_ model:String, at:Int, counts c:Counts) -> AMCost {
    let f = Int64(c.fresh), read = Int64(c.cached), out = Int64(c.output)
    let w = Int64(c.write ?? 0), s = Int64(c.telemetry?["cache-5m"] ?? 0), h = Int64(c.telemetry?["cache-1h"] ?? 0)
    if !overrides.isEmpty {
      let key = model.lowercased()
      let base = am_find_rate(key)
      if let a = overrides[key] ?? base.model.flatMap({ overrides[String(cString:$0)] }) {
        let r = AMRate(model:nil,input:a[0],read:a[1],output:a[2],write:a[3],extended:a[4],
          threshold:Int32(a[5]),longInput:a[6],longOutput:a[7])
        return am_quote(r,Int64(at),f,read,out,w,s,h)
      }
    }
    return am_estimate(model,Int64(at),f,read,out,w,s,h)
  }
}

struct APICost: Codable {
  var input = 0.0, cached = 0.0, output = 0.0, writes = 0.0
  var priced = 0, records = 0, assumed = 0
  var total: Double { input + cached + output + writes }
  static func += (a: inout Self, b: Self) {
    a.input += b.input; a.cached += b.cached; a.output += b.output; a.writes += b.writes
    a.priced += b.priced; a.records += b.records; a.assumed += b.assumed
  }
  static func usd(_ value: Double) -> String {
    value > 0 && value < 0.01 ? "<$0.01" : String(format:"$%.2f",value)
  }
  var label: String { priced == 0 ? "—" : Self.usd(total) + (priced < records ? "*" : "") }
  var coverage: String { "\(priced.formatted()) / \(records.formatted()) priced" }
  var micro: Int? { priced > 0 ? Int(exactly:(total * 1e6).rounded()) : nil }
  static let fields = ["estimatedUSD","inputUSD","cachedUSD","outputUSD","writeUSD","pricedRecords","assumedRecords"]
  var details: [String:Any] {
    func dollars(_ d:Double) -> Any {
      guard priced > 0 else { return NSNull() }
      return (d * 1e9).rounded() / 1e9
    }
    return ["estimatedUSD":dollars(total),"inputUSD":dollars(input),"cachedUSD":dollars(cached),
      "outputUSD":dollars(output),"writeUSD":dollars(writes),"pricedRecords":priced,"assumedRecords":assumed]
  }
}

struct Fact: Codable {
  var cost: APICost {
    guard sources.indices.contains(source), sources[source].kind != 6, !model.utf8.contains(0)
      else { return APICost(records:1) }
    let price = PriceBook.quote(model,at:time,counts:counts)
    return APICost(input:price.input,cached:price.read,output:price.output,writes:price.write,
      priced:Int(price.priced),records:1,assumed:Int(price.assumed))
  }
  var time: Int, source: Int, model: String, session: String, counts: Counts
  var helper: String? = nil
  var helperKey: String { session + "/" + (helper ?? "unattributed") }

}
struct ModelDistribution {
  static let titles = ["Input incl. reads","Output","Excl. reads","First token","Turn time","Total time"]
  let dimension: Int
  let bins: [Int], bounds: [Int], volume: [Int]
  let minimum: Int, maximum: Int, p50: Int, p90: Int, p95: Int, p99: Int
  var samples: Int { bins.reduce(0,+) }
  var key: String { String(cString:am_dimension(Int32(dimension))) }
  var unit: String { dimension < 3 ? "tokens" : "ms" }
  init(_ profile: inout AMModelProfile, _ dimension:Int) {
    self.dimension = dimension
    let d = Int32(dimension)
    let count = Int(am_bin_count(d))
    bins = (0..<count).map { Int(am_frequency(&profile,d,Int32($0))) }
    volume = dimension<3 ? (0..<count).map { Int(am_volume(&profile,d,Int32($0))) } : []
    bounds = (0..<(count-1)).map { Int(am_bound(d,Int32($0))) }
    minimum = Int(am_extreme(&profile,d,0))
    maximum = Int(am_extreme(&profile,d,1))
    p50 = Int(am_percentile_bin(&profile,d,50))
    p90 = Int(am_percentile_bin(&profile,d,90))
    p95 = Int(am_percentile_bin(&profile,d,95))
    p99 = Int(am_percentile_bin(&profile,d,99))
  }
  func label(_ index: Int) -> String {
    guard bins.indices.contains(index) else { return "—" }
    if index == bounds.count { return "> " + bounds[index-1].formatted() }
    return (index == 0 ? "0" : (bounds[index-1]+1).formatted()) + "–" + bounds[index].formatted()
  }
  var json: [String:Any] {
    var values: [String:Any] = ["unit":unit,"samples":samples,"min":minimum,"max":maximum,"upperInclusive":bounds,
     "counts":bins,"p50Bin":p50,"p90Bin":p90,"p95Bin":p95,"p99Bin":p99]
    if !volume.isEmpty { values["tokensByBin"] = volume }
    return values
  }
}

struct ModelContrast {
  let key:String, label:String
  let left:Double?, right:Double?
  let leftSamples:Int, rightSamples:Int
  var delta:Double? {
    guard let left, let right else { return nil }
    return left-right
  }
  var json: [String:Any] {
    ["left":left as Any? ?? NSNull(), "right":right as Any? ?? NSNull(),
     "delta":delta as Any? ?? NSNull(),"leftSamples":leftSamples,"rightSamples":rightSamples]
  }
  init(_ a:AMReading, _ b:AMReading) {
    key=String(cString:a.key); label=String(cString:a.label)
    left=a.value<0 ? nil : a.value
    right=b.value<0 ? nil : b.value
    leftSamples=Int(a.samples); rightSamples=Int(b.samples)
  }
}

struct Report {
  static let outcomes = ["completed","limited","tool-stop","blocked","failed","other-stop"]
  static let extras = ["cache-5m","cache-1h","searches","fetches","turn-ms","ttft-ms","load-ms","eval-ms","prefill-ms","total-ms",
    "decode-tps","prefill-tps","reported-tps","audio-input","audio-output","accepted-prediction","rejected-prediction","tool-prompt","tool-calls"] + outcomes
  static let metrics = [
    "total", "uncached", "input", "cached", "output", "write", "thinking", "responses",
    "cache-rate", "average-uncached", "peak-uncached", "peak-input", "peak-output", "cache-reads", "long-prompts",
    "active-minutes", "tokens-per-active-minute", "peak-minute", "peak-records-minute", "longest-gap",
    "average-input", "average-output", "long-input", "output-share", "thinking-share", "write-share", "api-microusd",
  ] + extras
  static let groups = [
    "all", "provider", "account", "model", "provider-model", "account-model", "session", "helper", "minute", "5m", "15m", "hour", "day",
  ]
  static let flags = [
    "--since", "--until", "--provider", "--account", "--model", "--exact-model", "--session", "--helper", "--metric", "--by",
    "--limit", "--left", "--right",
  ]
  static let waitGuide = """
    agentmeter wait claude|codex|gemini|AGC|ACCOUNT --window 5h|7d --below USED_PERCENT [--timeout SECONDS] [--json]
    Checks local dashboard and Claude status data every 15s. Returns immediately if already below the threshold.
    Only a fresh percentage can wake it. Timeout exits 3 (default 86400, 0 checks once, max 604800).
    """
  static let commands = [
    "-q", "query", "tokens", "models", "tps", "agents", "history", "disk", "impact", "diagnose", "resets",
    "brief", "claude", "quotas", "wait", "helpers", "accounts", "prices", "report", "machines", "fleet", "phone", "savings", "alerts", "sources",
    "--json", "statusline",
  ]
  static let guide = """
    AgentMeter • local usage, no model calls
      agentmeter claude [--json]       Claude totals and primary quota feed status
      agentmeter brief [--json]        busiest tools, system and local runtime impact
      agentmeter report --help         headless Mac/Linux aggregate reporter
      agentmeter fleet --help          add SSH hosts, watch or query the local fleet cache
      agentmeter phone --help          send readings to your own phone feed, off by default
      agentmeter machines --help       inspect reports from a shared folder
      agentmeter savings [--fleet] [--json]      local model tokens at Claude API list prices
      agentmeter tps [--json]          output tok/s last complete minute, timed local speeds by model
      agentmeter -q                    one line of quotas, activity and pace
      agentmeter prices [--json]        effective USD rates per million text tokens
      agentmeter sources               source keys, configured accounts and coverage
      agentmeter query --help          filters, grouping and examples
      agentmeter tokens | models       today's token counts
      agentmeter models --json         today's model profiles by account, up to 1,000 groups
      agentmeter agents [--json]       busy sessions, recent traffic and subagents
        --view recent|running|attention   --filter TEXT (ID, provider, model, PID or job)
        Attention includes failed, blocked or length stops in 15 min and busy runs ≥15 min.
      agentmeter accounts --json      Claude and Codex profiles, usage and plan windows
      agentmeter helpers --json       Claude totals by helper today [--account KEY] [--session ID] [--limit N]
      agentmeter wait claude --window 7d --below 80   wait for less than 80% used
      agentmeter quotas [--json]       used and left, sources, timestamps and stale windows
      agentmeter history 5m            1m, 5m, 15m, 1h or 1d buckets
      agentmeter impact [--json]       process and machine load
      agentmeter impact --tree        show linked processes, optionally below --pid N
      agentmeter impact --at UNIX     archived sample and overlapping usage
      agentmeter --version [--json]    identify the installed helper
      agentmeter diagnose              resource warnings and session changes
      agentmeter disk                  host, client and child process writes
      agentmeter resets | alerts       fresh windows or attention needed
      agentmeter --json                complete usage snapshot
      agentmeter help --json           command schema for agents
    Remaining % is 5h/7d. ? means unavailable. uncapped means no 5h cap. CX Codex, CC Claude Code,
    AGG Antigravity Gemini, AGC Antigravity Claude/GPT, GR Grok.
    Exit 0 success, 1 bad request, 2 stale/missing data. No automatic routing.
    """
  static let queryGuide = """
    agentmeter query [filters] [--by GROUP] [--metric METRIC] [--limit N] [--json]
    --since 30m|2h|today|yesterday|7d|month|all|YYYY-MM-DD|ISO8601   default today
    --until YYYY-MM-DD|ISO8601|1h   exclusive; default now
    --provider codex|claude|antigravity|grok|local|other or source key
    --account "label" or key    --model substring    --exact-model NAME    --session short-id
    --by \(groups.joined(separator:"|"))
    --metric \(metrics.joined(separator:"|"))
    --details  totals and breakdown in one query, including coverage and share before --limit
               use --metric for ranking, omit --compare
    --compare  compare with the preceding equal period when available
    --details includes estimatedUSD at standard API rates, excluding subscriptions.
    api-microusd ranks by millionths of USD. Check pricedRecords for coverage.
    Default total includes cache reads. Input excludes reads. Thinking and writes
    are included subsets. For write and thinking, known/requests shows how many
    records reported the metric. Partial totals omit unreported values.
    Cache rate is cached / (input + cached), in percent.
    Average and peak uncached are per recorded usage event. A record may cover
    multiple requests. Share is percent of total tokens in the filtered range.
    peak-input includes cache reads. cache-reads counts records with reads.
    long-prompts counts records over 100,000 input tokens. Times are Unix seconds.
    Active minutes are distinct clock minutes with activity. Peak minute sums all
    tokens. Longest gap is seconds between adjacent records. Long input counts
    input tokens in records over 100k input. Average input includes reads.
    Output share is % of all tokens. Thinking/write shares are % of output/fresh
    input on reporting records only. Ranked percentages round to whole numbers.
    -ms values are mean milliseconds on reporting records. Codex turn and first
    token times attach to the final matched response. Cache-5m and cache-1h are
    Claude creation tokens. Searches and fetches are server-side request counts.
    Details show reported write/thinking subtotals with known record counts.
    Available indexed history. Dates are local. Intraday labels include the UTC offset.
    Model groups with --details --json include distributions by size and timing.
    observedOutput reports last, peak and mean output tok/s for complete clock minutes.
    decode-tps and prefill-tps use reported evaluation durations only.
    p50Bin, p90Bin, p95Bin and p99Bin are zero-based ranges. The last bucket is above all bounds.
    --left and --right compare two exact model group keys from the same interval.
    Deltas are left minus right. Percent differences are percentage points.
    Outcome counts include only records with a reported finish reason.
    --by helper splits Claude sessions into helper IDs and unattributed usage (including the parent).
    --helper SESSION/ID filters any grouping. These tokens already count toward the parent.
    Examples
      agentmeter models --json
      agentmeter query --by helper --details --json
      agentmeter query --by model --left MODEL_A --right MODEL_B --json
      agentmeter query --since 1h --by session --metric uncached --limit 3
      agentmeter query --provider codex --by model --metric output --json
      agentmeter query --since 30m --by account --compare
      agentmeter query --by provider --details --json
    """
  static func help(_ args: [String]) {
    if args.contains("--json") {
      json([
        "commands": commands, "version": AM_VERSION, "schema": 1,
        "tps":"--json for the last full clock minute, observed output vs timed decode and prefill tok/s",
        "models":"--json for account-model totals, size and timing distributions, API cost, coverage and outcomes",
        "accounts":"[--provider claude|codex | --account KEY] [--models] [--scan] [--json] or add, remove, link, unlink",
        "helpers":"--json [--account KEY] [--session ID] [--limit N] today by Claude helper, including parent / unattributed",
        "wait":waitGuide,
        "quotas":"reported windows, used and remaining percent, source, age and reset, --json",
        "agents":"--view recent|running|attention, --filter TEXT, review counts, machine-wide totals, busySince, signal, processID when verified, contextCapacity if reported, models15m, records15m, last15m, previous15m and recent subagents, --json",
        "claude":"today across enabled Claude accounts, primary quota health, --json",
        "prices":"effective standard USD rates and overrides, --json",
        "savings":"local usage logs at Claude API list prices, --fleet for fresh remote hosts, --json for components and rates",
        "brief":"snapshot only, top CPU, memory and write rate, --json",
        "report":"--name HOST [--tokens] [--details] [--snapshot] [--models] [--history] [--announce] [--folder DIR [--every 15..60]]",
        "fleet":"[add HOST [--windows] [--no-models] | remove HOST | list | refresh [HOST] | watch] or [--by GROUP] [--host HOST] [--filter TEXT] [--limit N] [--json]",
        "machines":"[--folder DIR] [--name HOST] [--json] [--compact] for just fleet totals, leaders and coverage",
        "impact": [
          "filters": ["--provider", "--limit", "--sort", "--by provider", "--since", "--until",
                      "--scope", "--pid", "--tree", "--at"],
          "liveScopes": ["direct", "children", "all", "local"],
          "sort": ["cpu", "ram", "read", "write", "gpu"],
          "scope": "global load, filtered process rows",
          "unit": "bytes per sample, cpuPercent of machine, cpuCores in logical cores, legacy cpu in percent per core",
        ],
        "query": [
          "pair":"--by model|provider-model|account-model --left KEY --right KEY --json (left minus right)",
          "filters": flags, "switches": ["--compare", "--details", "--json"], "metrics": metrics,
          "groups": groups, "default": "today,total,all",
          "time": "30m, 1h, today, yesterday, 7d, month, all or ISO8601",
        ], "exit": ["0": "ok", "1": "invalid", "2": "missing/stale"],
      ])
    } else {
      print(args.contains("query") ? queryGuide : guide)
    }
  }
  static func json(_ value: Any) {
    if let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) {
      print(String(decoding: data, as: UTF8.self))
    }
  }
  static func fail(_ text: String, _ code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(code)
  }
  static func moment(_ s: String, _ now: Int) -> Int? {
    let cal = Calendar.current
    let day = cal.startOfDay(for: Date(timeIntervalSince1970: Double(now)))
    if s == "all" { return 0 }
    if s == "month" {
      return cal.dateInterval(of: .month, for: day).map { Int($0.start.timeIntervalSince1970) }
    }
    if s == "today" || s == "yesterday" || s == "7d" {
      return Int(
        cal.date(byAdding: .day, value: s == "today" ? 0 : s == "7d" ? -6 : -1, to: day)!
          .timeIntervalSince1970)
    }
    if let last = s.last, let unit = ["h": 3600, "m": 60, "d": 86400][String(last)],
      let n = Int(s.dropLast()), (1...10080).contains(n)
    {
      return now + 1 - n * unit
    }
    let iso = ISO8601DateFormatter()
    if let date = iso.date(from: s) { return Int(date.timeIntervalSince1970) }
    iso.formatOptions.insert(.withFractionalSeconds)
    if let date = iso.date(from: s) { return Int(date.timeIntervalSince1970) }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    f.isLenient = false
    if let d = f.date(from: s), f.string(from: d) == s { return Int(d.timeIntervalSince1970) }
    return nil
  }
  static func family(_ i: Int) -> String {
    switch sources[i].kind {
    case 0: return "Codex"
    case 1: return "Claude Code"
    case 2, 3: return "Antigravity"
    case 4: return "Grok"
    case 6: return "Local AI"
    default: return providers[i]
    }
  }
  struct Values {
    // Allocate only for model groups. One fixed-size profile per group.
    private var shape: [AMModelProfile] = []
    private var outputPace = AMOutputPace()
    var lastOutputTPS: Double? { outputPace.end>outputPace.start ? Double(outputPace.last)/60 : nil }
    var peakOutputTPS: Double? { outputPace.end>outputPace.start ? Double(outputPace.peak)/60 : nil }
    var averageOutputTPS: Double? {
      outputPace.end>outputPace.start ? Double(outputPace.total)/Double(outputPace.end-outputPace.start) : nil
    }
    var paceDetails: [String:Any] {
      guard let lastOutputTPS, let peakOutputTPS, let averageOutputTPS else { return [:] }
      var fields: [String:Any] = ["from":outputPace.start,"until":outputPace.end,
        "lastMinuteTPS":lastOutputTPS,"peakMinuteTPS":peakOutputTPS,"averageTPS":averageOutputTPS]
      if outputPace.peak>0 { fields["peakAt"] = outputPace.peakAt }
      return fields
    }
    func distribution(_ dimension:Int) -> ModelDistribution? {
      guard var profile = shape.first else { return nil }
      let value = ModelDistribution(&profile,dimension)
      return value.samples > 0 ? value : nil
    }
    var distributions: [String:Any] {
      var result = [String:Any]()
      for d in 0..<6 {
        if let v = distribution(d) { result[v.key] = v.json }
      }
      return result
    }
    private var modelTotals: AMModelTotals {
      AMModelTotals(records:Int64(requests), fresh:Int64(counts.fresh), cached:Int64(counts.cached),
        output:Int64(counts.output), priced:Int64(cost.priced), usd:(cost.total*1e9).rounded()/1e9,
        ttftMS:Int64(sums["ttft-ms"] ?? 0), ttftSamples:Int64(known("ttft-ms")),
        turnMS:Int64(sums["turn-ms"] ?? 0), turnSamples:Int64(known("turn-ms")),
        limited:Int64(sums["limited"] ?? 0),stopSamples:Int64(known("limited")))
    }
    func comparison(with other:Values) -> [ModelContrast] {
      let a=modelTotals, b=other.modelTotals
      return (0..<Int32(AM_COMPARISON_COUNT)).map { ModelContrast(am_reading(a,$0),am_reading(b,$0)) }
    }
    var cost = APICost()
    var counts = Counts(), requests = 0
    var sums = [String:Int](), samples = [String:Int]()
    var writesKnown = 0, thinkingKnown = 0, peakUncached = 0
    var peakInput = 0, peakOutput = 0, cacheReads = 0, longPrompts = 0
    var firstEvent:Int?, lastEvent:Int?, peakAt:Int?
    // Archive.visit streams events chronologically. One open bucket per group
    // keeps memory proportional to group count, even across years of history.
    private var openMinute: Int?, minuteTokens = 0, minuteRecords = 0
    private var eligibleOutput = 0, eligibleInput = 0
    private(set) var activeMinutes = 0, peakMinute = 0, peakMinuteAt: Int?
    private(set) var peakRecordsMinute = 0, longestGap: Int?, longInput = 0
    private func ratio(_ n: Int?, _ d: Int) -> Double? {
      guard let n, d > 0, n >= 0, n <= d else { return nil }
      return 100 * Double(n) / Double(d)
    }
    var outputShare: Double? { ratio(counts.output, counts.total) }
    var thinkingShare: Double? { ratio(counts.reasoning, eligibleOutput) }
    var writeShare: Double? { ratio(counts.write, eligibleInput) }
    private func average(_ n: Int, _ d: Int) -> Int? {
      d > 0 ? Int((Double(n) / Double(d)).rounded()) : nil
    }
    var cacheRate: Double? { counts.cachePercent }
    func share(of total: Int) -> Double? {
      total > 0 ? 100 * Double(counts.total) / Double(total) : nil
    }
    var averageUncached: Int? {
      requests > 0 ? Int((Double(counts.uncached) / Double(requests)).rounded()) : nil
    }
    static let columns = ["key","total","sharePct","input","cached","output","uncached","records",
                          "cachePct","avgUncached","peakUncached","write","writeKnown","thinking","thinkingKnown",
                          "peakInput","peakOutput","cachedRecords","longPrompts","firstAt","lastAt","peakUncachedAt",
                          "activeMinutes","tokensPerActiveMinute","peakMinute","peakMinuteAt","peakRecordsMinute",
                          "longestGapSeconds","avgInput","avgOutput","longInput","outputSharePct",
                          "thinkingSharePct","writeSharePct","thinkingEligibleOutput","writeEligibleInput"] + APICost.fields + Report.extras.flatMap { [$0,$0+"Known"] }
    func details(_ key: String, total: Int) -> [String: Any] {
      func percent(_ n: Double?) -> Any {
        guard let n else { return NSNull() }
        return (n * 100).rounded() / 100
      }
      var result: [String:Any] = ["key":key, "total":counts.total, "sharePct":percent(share(of:total)),
              "input":counts.fresh,"cached":counts.cached,"output":counts.output,
              "uncached":counts.uncached,"records":requests,"cachePct":percent(cacheRate),
              "avgUncached":averageUncached as Any? ?? NSNull(),
              "peakUncached":value("peak-uncached") as Any? ?? NSNull(),
              "write":counts.write as Any? ?? NSNull(),"writeKnown":writesKnown,
              "thinking":counts.reasoning as Any? ?? NSNull(),"thinkingKnown":thinkingKnown,
              "peakInput":peakInput,"peakOutput":peakOutput,"cachedRecords":cacheReads,"longPrompts":longPrompts,
              "firstAt":firstEvent as Any? ?? NSNull(),"lastAt":lastEvent as Any? ?? NSNull(),
              "peakUncachedAt":peakAt as Any? ?? NSNull(),
              "activeMinutes":activeMinutes, "tokensPerActiveMinute":value("tokens-per-active-minute") as Any? ?? NSNull(),
              "peakMinute":value("peak-minute") as Any? ?? NSNull(), "peakMinuteAt":peakMinuteAt as Any? ?? NSNull(),
              "peakRecordsMinute":value("peak-records-minute") as Any? ?? NSNull(),
              "longestGapSeconds":longestGap as Any? ?? NSNull(), "longInput":longInput,
              "avgInput":value("average-input") as Any? ?? NSNull(), "avgOutput":value("average-output") as Any? ?? NSNull(),
              "outputSharePct":percent(outputShare), "thinkingSharePct":percent(thinkingShare),
              "writeSharePct":percent(writeShare), "thinkingEligibleOutput":eligibleOutput, "writeEligibleInput":eligibleInput]
      for k in Report.extras {
        result[k] = value(k) as Any? ?? NSNull()
        result[k+"Known"] = known(k)
      }
      result.merge(cost.details) { _, new in new }
      return result
    }
    mutating func add(_ c: Counts, at time:Int? = nil, price:APICost? = nil, profile:Bool = false,
                      window:Range<Int>? = nil) {
      if let time, let window {
        if requests==0 {
          // An unbounded query starts at this group's first recorded minute.
          let start = window.lowerBound == 0 ? time - time % 60 : window.lowerBound
          outputPace=am_pace_window(Int64(start),Int64(window.upperBound))
        }
        am_pace_add(&outputPace,Int64(time),Int64(c.output))
      }
      if profile {
        if shape.isEmpty { shape.append(AMModelProfile()) }
        am_observe(&shape[0],0,Int64(c.fresh + c.cached))
        am_observe(&shape[0],1,Int64(c.output))
        am_observe(&shape[0],2,Int64(c.uncached))
        if let fields = c.telemetry {
          for d in 3...5 {
            if let n = fields[String(cString:am_dimension(Int32(d)))] { am_observe(&shape[0],Int32(d),Int64(n)) }
          }
        }
      }
      if let price { cost += price }
      if let time {
        let minute = time - time % 60
        if let lastEvent { longestGap = max(longestGap ?? 0, time - lastEvent) }
        if minute != openMinute {
          openMinute = minute
          activeMinutes += 1
          minuteTokens = 0
          minuteRecords = 0
        }
        minuteTokens += c.total
        minuteRecords += 1
        if minuteTokens > peakMinute { peakMinute = minuteTokens; peakMinuteAt = minute }
        peakRecordsMinute = max(peakRecordsMinute, minuteRecords)
        firstEvent = min(firstEvent ?? time,time)
        lastEvent = max(lastEvent ?? time,time)
        if requests == 0 || c.uncached > peakUncached { peakAt = time }
      }
      let input = c.fresh + c.cached
      peakInput = max(input,peakInput)
      peakOutput = max(c.output,peakOutput)
      if input > Int(AM_LONG_INPUT) { longPrompts += 1; longInput += input }
      if c.cached > 0 { cacheReads += 1 }
      if let fields = c.telemetry {
        for (key,n) in fields {
          if n>0 && (key=="eval-ms" || key=="prefill-ms") {
            let rate = key=="eval-ms" ? "decode-tps" : "prefill-tps"
            sums[rate,default:0] += key=="eval-ms" ? c.output : (fields["prefill-count"] ?? (c.cached+c.fresh))
            samples[rate,default:0] += 1
          }
          if key == "finish-code" {
            for (i, name) in Report.outcomes.enumerated() {
              sums[name,default:0] += n == i+1 ? 1 : 0
              samples[name,default:0] += 1
            }
            continue
          }
          sums[key,default:0] += n
          samples[key,default:0] += 1
        }
      }
      counts += c
      requests += 1
      peakUncached = max(peakUncached, c.uncached)
      if c.write != nil { writesKnown += 1; eligibleInput += c.fresh }
      if c.reasoning != nil { thinkingKnown += 1; eligibleOutput += c.output }
    }
    func known(_ metric: String) -> Int {
      switch metric {
      case "api-microusd": return cost.priced
      case "write", "write-share": return writesKnown
      case "thinking", "thinking-share": return thinkingKnown
      default: return Report.extras.contains(metric) ? samples[metric,default:0] : requests
      }
    }
    func value(_ metric: String) -> Int? {
      switch metric {
      case "api-microusd": return cost.micro
      case "active-minutes": return activeMinutes
      case "tokens-per-active-minute": return average(counts.total, activeMinutes)
      case "peak-minute": return peakMinuteAt == nil ? nil : peakMinute
      case "peak-records-minute": return activeMinutes > 0 ? peakRecordsMinute : nil
      case "longest-gap": return longestGap
      case "average-input": return average(counts.fresh + counts.cached, requests)
      case "average-output": return average(counts.output, requests)
      case "long-input": return longInput
      case "output-share": return outputShare.map { Int($0.rounded()) }
      case "thinking-share": return thinkingShare.map { Int($0.rounded()) }
      case "write-share": return writeShare.map { Int($0.rounded()) }
      case "input": return counts.fresh
      case "cached": return counts.cached
      case "uncached": return counts.uncached
      case "output": return counts.output
      case "write": return counts.write
      case "thinking": return counts.reasoning
      case "responses": return requests
      case "average-uncached": return averageUncached
      case "peak-input": return requests > 0 ? peakInput : nil
      case "peak-output": return requests > 0 ? peakOutput : nil
      case "cache-reads": return cacheReads
      case "long-prompts": return longPrompts
      case "peak-uncached": return requests > 0 ? peakUncached : nil
      case "cache-rate":
        let n = counts.fresh + counts.cached
        return n > 0 ? Int((100 * Double(counts.cached) / Double(n)).rounded()) : nil
      default:
        if Report.extras.contains(metric) {
          guard let n = sums[metric] else { return nil }
          if metric=="reported-tps" {
            return Int((Double(n)/Double(max(1,known(metric)))/1000).rounded())
          }
          if metric=="decode-tps" || metric=="prefill-tps" {
            let ms = sums[metric=="decode-tps" ? "eval-ms" : "prefill-ms"] ?? 0
            return ms>0 ? Int((1000*Double(n)/Double(ms)).rounded()) : nil
          }
          return metric.hasSuffix("-ms") ? average(n, known(metric)) : n
        }
        return counts.total
      }
    }
  }
  static func run(_ args: [String], _ meter: Meter) {
    var opts = [String: String]()
    var seen = Set<String>()
    var it = args.makeIterator()
    while let arg = it.next() {
      guard seen.insert(arg).inserted else { fail("Duplicate option \(arg). Try agentmeter query --help") }
      if ["--json", "--compare", "--details"].contains(arg) { continue }
      guard flags.contains(arg), let val = it.next(), !val.hasPrefix("--"),
            !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        fail("Invalid option \(arg). Try agentmeter query --help")
      }
      opts[arg] = val
    }
    let now = meter.updated
    let since = opts["--since"] ?? "today"
    let group = opts["--by"] ?? "all"
    let metric = opts["--metric"] ?? "total"
    guard metrics.contains(metric), groups.contains(group), let start = moment(since, now),
      start >= 0,
      let end = opts["--until"].map({ moment($0, now) })
        ?? (since == "yesterday" ? moment("today", now) : now + 1), end > start, end <= now + 1,
      let limit = Int(opts["--limit"] ?? "20"), (1...1000).contains(limit)
    else { fail("Invalid time, group, metric or limit. Try agentmeter query --help") }
    let compare = args.contains("--compare")
    let details = seen.contains("--details")
    if details && compare { fail("Use --details or --compare separately.") }
    let byModel = ["model","provider-model","account-model"].contains(group)
    let pair = opts["--left"] != nil || opts["--right"] != nil
    if pair {
      guard byModel, let left=opts["--left"], let right=opts["--right"], left != right,
            seen.contains("--json"), !compare, !details, opts["--metric"] == nil, opts["--limit"] == nil else {
        fail("Use query --by model --left KEY --right KEY --json with two different model keys.")
      }
    }
    let profile = details && byModel
    var overall = Values()
    let prior = start - (end - start)
    if compare && prior < 0 { fail("Select a bounded period to compare.") }
    var allowed = Set(sources.indices.filter { sources[$0].enabled })
    for flag in ["--provider", "--account"] {
      if let f = opts[flag]?.lowercased() {
        allowed = allowed.filter { i in
          let alias = ["codex", "claude", "antigravity", "antigravity", "grok", "other", "local"][
            sources[i].kind]
          return (flag == "--provider" && (alias == f || family(i).lowercased() == f)) || keys[i].lowercased() == f
            || providers[i].lowercased() == f
        }
        if allowed.isEmpty { fail("No matching source. Run agentmeter sources.") }
      }
    }
    let splitHelpers = group == "helper" || opts["--helper"] != nil
    guard let db = try? Archive(resolveSessions:splitHelpers || group == "session" || opts["--session"] != nil) else {
      fail("Usage index unavailable. Open AgentMeter.", 2)
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    // The two local 01:00 hours at the end of DST are different buckets.
    formatter.dateFormat = group == "day" ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm Z"
    var helperModels=[String:Set<String>]()
    if splitHelpers { allowed=allowed.filter { sources[$0].kind == 1 } }
    var bucketStarts = [String: Int]()
    var current = [String: Values]()
    var past = [String: Values]()
    do {
      try db.visit(compare ? prior : start, end, only:Set(allowed), helpers:splitHelpers) { _, f in
        if splitHelpers && sources[f.source].kind != 1 { return }
        if let helper = opts["--helper"], helper != f.helperKey { return }
        guard allowed.contains(f.source) else { return }
        if let exact = opts["--exact-model"], f.model != exact { return }
        if let filter = opts["--model"], !f.model.localizedCaseInsensitiveContains(filter) {
          return
        }
        if let filter = opts["--session"], f.session.caseInsensitiveCompare(filter) != .orderedSame
        {
          return
        }
        let key: String
        switch group {
        case "all": key = "all"
        case "provider": key = family(f.source)
        case "account": key = providers[f.source]
        case "session": key = f.session
        case "helper":
          key = f.helperKey
          if details { helperModels[key,default:[]].insert(f.model) }
        case "model": key = f.model
        case "provider-model": key = family(f.source) + " · " + f.model
        case "account-model": key = keys[f.source] + " · " + f.model
        default:
          let span = ["minute": 60, "5m": 300, "15m": 900, "hour": 3600][group] ?? 60
          let time = f.time + (f.time < start ? end - start : 0)
          let offset = formatter.timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(time)))
          let bucket = time - (time + offset) % span
          key = formatter.string(from: Date(timeIntervalSince1970: Double(bucket)))
          bucketStarts[key] = bucket
        }
        if pair && key != opts["--left"] && key != opts["--right"] { return }
        let price = pair || details || metric == "api-microusd" ? f.cost : nil
        if f.time < start {
          past[key, default: Values()].add(f.counts, at:f.time, price:price)
        } else {
          current[key, default: Values()].add(f.counts, at:f.time, price:price, profile:profile, window:profile ? start..<end : nil)
          if details { overall.add(f.counts, at:f.time, price:price) }
        }
      }
    } catch { fail("Unable to read local history.", 2) }
    if let left=opts["--left"], let right=opts["--right"] {
      guard let a=current[left], let b=current[right] else {
        fail("One or both model keys have no records in this selection.",2)
      }
      let fields = Dictionary(uniqueKeysWithValues:a.comparison(with:b).map { ($0.key,$0.json) })
      json(["from":start,"until":end,"left":left,"right":right,"metrics":fields,
            "warnings":meter.problems,"by":group])
      return
    }
    let timed = groups.suffix(5).contains(group)
    let labels = Set(current.keys).union(past.keys).sorted { a, b in
      if timed { return bucketStarts[a, default: 0] > bucketStarts[b, default: 0] }
      let first = current[a]?.value(metric) ?? -1
      let second = current[b]?.value(metric) ?? -1
      return first == second ? a < b : first > second
    }
    let names = group == "session" ? db.names() : [:]
    if details {
      let total = overall.details("All matched", total: overall.counts.total)
      let entries = labels.prefix(limit).map { key -> [String:Any] in
        var row = current[key]!.details(key,total:overall.counts.total)
        if profile {
          row["distributions"] = current[key]!.distributions
          row["observedOutput"] = current[key]!.paceDetails
        }
        if group=="helper", let separator=key.lastIndex(of:"/") {
          row["session"]=String(key[..<separator])
          row["helper"]=String(key[key.index(after:separator)...])
          row["models"]=helperModels[key]?.sorted()
        }
        if let title = names[key] { row["name"] = title }
        return row
      }
      if seen.contains("--json") {
        json(["from":start, "until":end, "by":group, "rankMetric":metric,
              "matches":labels.count, "overall":total, "rows":entries, "warnings":meter.problems])
      } else {
        if !meter.problems.isEmpty { print("PARTIAL",meter.problems.joined(separator:", ")) }
        let fields = Values.columns + (names.isEmpty ? [] : ["name"])
        print(fields.joined(separator:"\t"))
        for row in (group == "all" ? [total] : entries + [total]) {
          print(fields.map { k in row[k].map { $0 is NSNull ? "?" : String(describing:$0) } ?? "?" }.joined(separator:"\t"))
        }
      }
      return
    }
    let showCoverage = Report.extras.contains(metric) || ["api-microusd","write","thinking","write-share","thinking-share"].contains(metric)
    var rows = [[String: Any]]()
    for name in labels.prefix(limit) {
      let latest = current[name] ?? Values()
      let earlier = past[name] ?? Values()
      let value = latest.value(metric)
      let old = earlier.value(metric)
      var row: [String: Any] = ["key": name, "value": value as Any? ?? NSNull()]
      if let title = names[name] { row["name"] = title }
      if showCoverage {
        row["known"] = latest.known(metric)
        row["requests"] = latest.requests
        if compare {
          row["previousKnown"] = earlier.known(metric)
          row["previousRequests"] = earlier.requests
        }
      }
      if compare {
        row["previous"] = old as Any? ?? NSNull()
        if let a = value, let b = old, latest.known(metric) == latest.requests,
           earlier.known(metric) == earlier.requests { row["delta"] = a - b }
      }
      rows.append(row)
    }
    if args.contains("--json") {
      json([
        "from": start, "until": end, "metric": metric, "by": group, "matches": labels.count,
        "rows": rows, "warnings": meter.problems,
      ])
    } else {
      if !meter.problems.isEmpty { print("PARTIAL", meter.problems.joined(separator: ", ")) }
      if rows.isEmpty {
        print("No matching recorded activity")
        return
      }
      var columns = ["key", "value"]
      if showCoverage { columns += ["known", "requests"] }
      if compare {
        columns.append("previous")
        if showCoverage { columns += ["previousKnown", "previousRequests"] }
        columns.append("delta")
      }
      if !names.isEmpty { columns.append("name") }
      print(([group, metric] + columns.dropFirst(2)).joined(separator: "\t"))
      for row in rows {
        print(
          columns.map { key in row[key].map { $0 is NSNull ? "?" : String(describing: $0) } ?? "?" }
            .joined(separator: "\t"))
      }
    }
  }
}

/// US dollars per million tokens. Update the list and the date together.
struct ClaudePrice {
  let name: String, input: Double, cached: Double, output: Double
  static let checked = "2026-12-23"
  static let page = "https://platform.claude.com/docs/en/about-claude/pricing"
  static let threshold = 100_000
  static let list: [ClaudePrice] = [
    ("Claude Opus 5.6","claude-opus-5-6"), ("Claude Sonnet 5.6","claude-sonnet-5-6"),
    ("Claude Haiku 5.5","claude-haiku-5-5")
  ].map { name,key in
    let r=am_find_rate(key)
    return ClaudePrice(name:name,input:r.input,cached:r.read,output:r.output,longMultiplier:r.longInput)
  }
  var longMultiplier: Double = 1
  func cost(_ c: Counts) -> Double {
    (Double(c.fresh) * input + Double(c.cached) * cached + Double(c.output) * output) / 1_000_000
  }
  func estimate(_ period: Savings.Period) -> Double {
    cost(period.counts) + (longMultiplier - 1) * cost(period.longCounts)
  }
  func components(_ p:Savings.Period) -> [String:Double] {
    let extra=longMultiplier-1
    func component(_ n:Int,_ longer:Int,_ rate:Double) -> Double {
      (Double(n)+Double(longer)*extra)*rate/1e6
    }
    return ["input":component(p.counts.fresh,p.longCounts.fresh,input),
            "cached":component(p.counts.cached,p.longCounts.cached,cached),
            "output":component(p.counts.output,p.longCounts.output,output)]
  }
  func breakdown(_ p:Savings.Period) -> String {
    let parts=components(p)
    return String(format:"USD · Input %.6f · Cache reads %.6f · Output %.6f",
      parts["input",default:0],parts["cached",default:0],parts["output",default:0])
  }
  static func dollars(_ value: Double) -> String {
    value > 0 && value < 0.01 ? "<$0.01" : String(format: "$%.2f", value)
  }
}

struct Savings {
  struct Period: Identifiable {
    let id: String
    var counts = Counts(), longCounts = Counts()
    var records = 0, longRecords = 0
  }
  var periods = ["Today", "7 days", "All recorded"].map { Period(id:$0) }
  var first: Int?
  static var indices: [Int] { sources.indices.filter { sources[$0].enabled && sources[$0].kind == 6 } }
  /// Today, this week from Monday, this calendar month and everything recorded.
  static func calendar(_ db: Archive, _ now: Int, _ indices: [Int] = Savings.indices) throws -> Savings {
    let date = Date(timeIntervalSince1970: Double(now))
    guard let monday = Calendar(identifier: .iso8601).dateInterval(of: .weekOfYear, for: date)?.start,
      let month = Report.moment("month", now) else { throw Archive.Failure.database }
    var result = try load(db, now, indices, since: Int(monday.timeIntervalSince1970))
    let monthly = try load(db, now, indices, since: month).periods[1]
    func named(_ id: String, _ p: Period) -> Period {
      Period(id: id, counts: p.counts, longCounts: p.longCounts, records: p.records, longRecords: p.longRecords)
    }
    let p = result.periods
    result.periods = [p[0], named("Week", p[1]), named("Month", monthly), named("All", p[2])]
    return result
  }
  static func load(_ db: Archive, _ now: Int, _ indices: [Int] = Savings.indices, since: Int? = nil) throws -> Savings {
    var result = Savings()
    guard let today = Report.moment("today", now), let week = since ?? Report.moment("7d", now) else {
      throw Archive.Failure.database
    }
    try db.costBuckets(indices, today: today, week: week, now: now, threshold: ClaudePrice.threshold) {
      bucket, long, counts, first, records in
      result.first = min(result.first ?? first, first)
      for i in bucket..<result.periods.count {
        result.periods[i].counts += counts
        result.periods[i].records += records
        if long {
          result.periods[i].longCounts += counts
          result.periods[i].longRecords += records
        }
      }
    }
    return result
  }
  static let assumptions = "One record per prompt. Haiku rates are 5× above 100,000 input tokens including cache reads. Cache writes use standard input rates."
  static func run(_ args: [String]) {
    guard args == ["savings"] || args == ["savings", "--json"] else {
      Report.fail("Usage: agentmeter savings [--fleet] [--json]")
    }
    guard !indices.isEmpty else { Report.fail("No local usage log connected. See Local AI in AgentMeter.", 2) }
    guard let db = try? Archive(), let s = try? load(db, epoch()) else {
      Report.fail("Usage index unavailable. Open AgentMeter.", 2)
    }
    guard s.first != nil else { Report.fail("No local usage records yet. Check Local AI in AgentMeter.", 2) }
    s.printComparison(json:args.contains("--json"))
  }
  var numeric: [[String:Int]] {
    periods.map { p in
      ["input":p.counts.fresh,"cached":p.counts.cached,"output":p.counts.output,"records":p.records,
       "longInput":p.longCounts.fresh,"longCached":p.longCounts.cached,"longOutput":p.longCounts.output,"longPrompts":p.longRecords]
    }
  }
  var comparison: [String:Any] {
    var details = [[String:Any]]()
    for (i,p) in periods.enumerated() {
      var fields:[String:Any]=numeric[i]
      fields["period"]=p.id
      fields["total"]=p.counts.total
      var costs=[String:Double](), parts=[String:[String:Double]]()
      for price in ClaudePrice.list {
        costs[price.name]=price.estimate(p)
        parts[price.name]=price.components(p)
      }
      fields["cost"]=costs
      fields["components"]=parts
      details.append(fields)
    }
    let rates=ClaudePrice.list.map { p -> [String:Any] in
      ["model":p.name,"input":p.input,"cached":p.cached,"output":p.output,
       "threshold":p.longMultiplier>1 ? ClaudePrice.threshold : 0,"inputMultiplier":p.longMultiplier,"outputMultiplier":p.longMultiplier]
    }
    return ["currency":"USD","pricesChecked":ClaudePrice.checked,"first":first as Any? ?? NSNull(),
      "estimate":true,"basis":"Claude API list prices","assumptions":Self.assumptions,"periods":details,"ratesPerMillion":rates]
  }
  func printComparison(json:Bool,reporting:Int?=nil,hosts:Int?=nil) {
    let s=self
    if json {
      var fields=comparison
      fields["reporting"]=reporting
      fields["hosts"]=hosts
      Report.json(fields)
      return
    }
    if let reporting,let hosts { print("Local usage from \(reporting) of \(hosts) live hosts") }
    func row(_ title: String, _ cell: (Period) -> String) {
      print(([title] + s.periods.map(cell)).joined(separator: "\t"))
    }
    row("Est. USD at API rates") { $0.id }
    for price in ClaudePrice.list { row(price.name) { ClaudePrice.dollars(price.estimate($0)) } }
    row("Fresh input") { String($0.counts.fresh) }
    row("Cache reads") { String($0.counts.cached) }
    row("Output") { String($0.counts.output) }
    row("Tokens") { String($0.counts.total) }
    row("Requests") { String($0.records) }
    row("Long prompts") { String($0.longRecords) }
    print("Prices checked \(ClaudePrice.checked). Excludes electricity and hardware. " + Self.assumptions)
  }
}
