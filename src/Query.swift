import Foundation
import AgentMeterCore

struct APICost: Codable {
  var input = 0.0, cached = 0.0, output = 0.0, writes = 0.0
  var priced = 0, records = 0, assumed = 0
  private enum CodingKeys:String,CodingKey { case input,cached,output,writes,priced,records,assumed }
  // These low-order terms belong to the running sum only. Each stored
  // component already includes the representable part of its correction.
  private var carry = (input:0.0,cached:0.0,output:0.0,writes:0.0)
  init(input:Double = 0,cached:Double = 0,output:Double = 0,writes:Double = 0,
       priced:Int = 0,records:Int = 0,assumed:Int = 0) {
    self.input = input
    self.cached = cached
    self.output = output
    self.writes = writes
    self.priced = priced
    self.records = records
    self.assumed = assumed
  }
  var total: Double { input + cached + output + writes }
  static func += (a: inout Self, b: Self) {
    // Neumaier's magnitude-ordered error term also handles a new amount
    // larger than the running subtotal. Fold it back before serialization.
    func merge(_ sum:inout Double,_ remainder:inout Double,_ next:Double,_ tail:Double) {
      let high = sum + next
      let low = abs(sum) >= abs(next) ? (sum-high) + next : (next-high) + sum
      let correction = low + (remainder + tail)
      sum = high + correction
      remainder = correction - (sum-high)
    }
    merge(&a.input,&a.carry.input,b.input,b.carry.input)
    merge(&a.cached,&a.carry.cached,b.cached,b.carry.cached)
    merge(&a.output,&a.carry.output,b.output,b.carry.output)
    merge(&a.writes,&a.carry.writes,b.writes,b.carry.writes)
    a.priced += b.priced; a.records += b.records; a.assumed += b.assumed
  }
  static func usd(_ value: Double) -> String {
    value > 0 && value < 0.01 ? "<$0.01" : String(format:"$%.2f",value)
  }
  var label: String { priced == 0 ? "—" : Self.usd(total) + (priced < records ? "*" : "") }
  var coverage: String { "\(priced.formatted()) / \(records.formatted()) priced" }
  var micro: Int? {
    let amount = total * 1e6
    guard priced > 0, amount.isFinite, amount >= 0 else { return nil }
    // The per-million conversion can put an exact half one floating-point
    // step below the tie. Never correct by more than half a displayed
    // nanodollar, and leave the underlying dollar estimate untouched.
    let nearHalf = amount.ulp <= 0.0005 && amount.nextUp - amount.rounded(.down) == 0.5
    return Int(exactly:(nearHalf ? amount.nextUp : amount).rounded())
  }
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
  var helperAmbiguous: Bool? = nil
  var turnKey: String? = nil
  var helperKey: String { session + "/" + (helper ?? "unattributed") }

}
struct ModelDistribution {
  static let titles = (0..<AM_DIMENSIONS).map { String(cString:am_dimension_title($0)) }
  let dimension: Int
  let bins: [Int], bounds: [Int], volume: [Int]
  let minimum: Int, maximum: Int, p50: Int, p90: Int, p95: Int, p99: Int
  var samples: Int { bins.reduce(0,+) }
  var key: String { String(cString:am_dimension(Int32(dimension))) }
  var unit: String { String(cString: am_dimension_unit(Int32(dimension))) }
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
  /// An optional exact identity projection for managed report selectors.
  /// Its result is used only in comparisons, never as a command or file name.
  typealias SelectionKey = (_ dimension:String,_ value:String) throws -> String
  static let outcomes = ["completed","limited","tool-stop","blocked","failed","other-stop"]
  static let extras = ["cache-5m","cache-1h","searches","fetches","turn-ms","ttft-ms","load-ms","eval-ms","prefill-ms","total-ms",
    "decode-tps","prefill-tps","reported-tps","audio-input","audio-output","accepted-prediction","rejected-prediction","tool-prompt","tool-calls"] + outcomes + ["queue-ms"]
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
    "-q", "query", "tokens", "models", "tps", "agents", "history", "disk", "storage", "impact", "diagnose", "resets",
    "brief", "claude", "quotas", "wait", "helpers", "accounts", "prices", "report", "machines", "fleet", "phone", "savings", "alerts", "sources",
    "--json", "statusline",
  ]
  static let guide = """
    AgentMeter • local usage, no model calls
      agentmeter summary [--compact] [--json] [--scan]   activity, usage and valid limits
      agentmeter discover --help      find private services on supported networks
      agentmeter manage --help        inventory and optional authorised actions
      agentmeter manage wait --help   wait locally for a fresh quota from one enrolled machine
      agentmeter manage timer-wait --help   wait for a watchdog alert from an enrolled machine
      agentmeter claude [--json]       Claude totals and primary quota feed status
      agentmeter brief [--json]        busiest tools, system and local runtime impact
      agentmeter days [--days 7|28|84] [--fleet|--machine HOST]    date and weekday comparison
      agentmeter timer --help          countdowns, heartbeats and usage watchdogs
      agentmeter glance --help         cached local, selected or Fleet readings for widgets and status bars
      agentmeter mcp                  local stdio server for the Claude Code and Codex plugins
      Display accessibility settings follow the viewer on this computer and across Fleet views.
      agentmeter timer set --watch quota-used --provider claude --window 7d --at-least 80 --wait --json
      agentmeter timer set --watch quota-left --provider codex --window 5h --above 15 --json
      agentmeter report --help         headless resource and optional usage reports
      agentmeter fleet --help          add SSH hosts, watch or query the local fleet cache
      agentmeter phone --help          send readings to your own phone feed, off by default
      agentmeter machines --help       inspect reports from a shared folder
      agentmeter savings [--fleet|--cached|--scan] [--calendar] [--json]   local tokens at API list prices
      agentmeter tps [--json]          output tok/s last complete minute, timed local speeds by model
      agentmeter -q                    one line of quotas, activity and pace
      agentmeter prices [--json]        effective USD rates per million text tokens
      agentmeter sources               source keys, configured accounts and coverage
      agentmeter local --help          select a dedicated local usage folder
      agentmeter query --help          filters, grouping and examples
      agentmeter index update           import new records, resume interrupted indexing
      agentmeter analytics --help      custom ranges, heatmaps, saved views and exports
      agentmeter tree --json           direct and inclusive execution costs and resources
      agentmeter incidents --details   historical findings, evidence and actions
      agentmeter lab --json            local model performance and matched comparisons
      agentmeter finance --json        monthly estimates, bills, subscriptions and budgets
      agentmeter tokens | models       today's token counts
      agentmeter models --json         today's model profiles by account, up to 1,000 groups
      agentmeter agents [--json] [--compact] [--limit N]   sessions and subagents
        --view recent|running|attention|waiting   --filter TEXT (ID, provider, model, PID or job)
        Attention includes failed, blocked or length stops in 15 min and busy runs ≥15 min.
      agentmeter accounts --json      Claude and Codex profiles, usage and plan windows
      agentmeter helpers --json       Claude totals by helper today [--account KEY] [--session ID] [--limit N]
      agentmeter wait claude --window 7d --below 80   wait for less than 80% used
      agentmeter quotas [--json]       used and left, sources, timestamps and stale windows
      agentmeter history 5m            1m, 5m, 15m, 1h or 1d buckets
      agentmeter impact [--json]       process and machine load
      agentmeter power [--fleet|--machine HOST]            current system watts and estimated AI share
      agentmeter power --since 24h --details --json       energy and observed intervals
      agentmeter impact --tree        show linked processes, optionally below --pid N
      agentmeter impact --at UNIX     archived sample and overlapping usage
      agentmeter --version [--json]    identify the installed helper
      agentmeter diagnose              resource warnings and session changes
      agentmeter doctor [--inspect] [--machine HOST]   AI tool versions, drivers and system checks
      agentmeter privacy [--inspect | --watch] [--machine HOST]   Review AI access or watch for changes
      agentmeter doctor --privacy [--inspect] [--machine HOST]   Same privacy report for existing scripts
      agentmeter update --all [--machine HOST]   open Update Center for the selected computer
      agentmeter update --tool ID --refresh [--machine HOST]   check a publisher from this viewer
      agentmeter update --history       review, resume or remove saved local downloads
      agentmeter update --refresh       check for a stable AgentMeter update and preview the package
      agentmeter disk                  host, client and child process writes
      agentmeter storage [--since 7d] [--json]   Host and AI writes, space, disk health and folder growth
      agentmeter resets | alerts       fresh windows or attention needed
      agentmeter --json                complete usage snapshot
      agentmeter help --json           command schema for agents
    Remaining % is 5h/7d. ? means unavailable. uncapped means no 5h cap. CX Codex, CC Claude Code,
    AGG Antigravity Gemini, AGC Antigravity Claude/GPT, GR Grok.
    Use --scan on summary, agents, tokens, brief or history for an explicit local import.
    Exit 0 success, 1 bad request, 2 stale/missing data, 3 wait timeout. No automatic routing.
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
    Cache rate is recorded reads / all input. Check cacheKnown in detailed
    results. No cache observation or no input gives an unknown percentage.
    For cached tokens and cache-reads, known counts records with cache
    evidence. A reported zero is measured. No observation gives an unknown value.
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
    token times attach to the final matched response. Cache-5m and cache-1h count
    Claude and Bedrock writes by lifetime. Searches and fetches count server requests.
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
  static func commandSchema(compact:Bool, desktop:Bool) -> ObjectMap {
    let platformCommands = commands.filter { !desktop || $0 != "phone" }
    let verbs = Set(platformCommands).union(EngineRouter.help.keys).sorted()
    let codes = ["0": "ok", "1": "invalid", "2": "missing/stale", "3":"wait timeout",
                 "4":"timer wait timeout", "5":"timer stopped"]
    if compact { return ["commands":verbs,"version":AM_VERSION,"schema":1,"exit":codes] }
    var result:ObjectMap = [
        "commands": verbs, "version": AM_VERSION, "schema": 1,
        "engine": EngineRouter.help,
        "timerExit":["0":"ok or watchdog fired", "3":"expired timer status", "4":"timer wait timeout", "5":"timer stopped"],
        "tps":"--json for the last full clock minute, observed output vs timed decode and prefill tok/s",
        "models":"--json for account-model totals, size and timing distributions, API cost, coverage and outcomes",
        "accounts":"[--provider claude|codex | --account KEY] [--models] [--scan] [--json] or add, remove, link, unlink",
        "helpers":"--json [--account KEY] [--session ID] [--limit N] today by Claude helper, including parent / unattributed",
        "wait":waitGuide,
        "manageWait":FleetQuotaWait.help,
        "manageTimerWait":FleetTimerWait.help,
        "quotas":"reported windows, used and remaining percent, source, age and reset, --json",
        "glance":GlanceCommand.help,
        "agents":"--view recent|running|attention|waiting, --filter TEXT, review counts, machine-wide totals, busySince, signal, processID when verified, contextCapacity if reported, models15m, records15m, last15m, previous15m and recent subagents, --json",
        "claude":"today across enabled Claude accounts, primary quota health, --json",
        "prices":"effective standard USD rates and overrides, --json",
        "savings":SavingsCommand.help,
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
        ], "exit": codes,
      ]
    if desktop {
      result["report"] = "--name HOST [--tokens] [--details] [--snapshot] [--models] [--history] [--folder DIR [--every 15..60]]"
    }
    return result
  }
  static func help(_ args: [String]) {
    if args.contains("--json") { json(commandSchema(compact:args.contains("--compact"),desktop:false)) }
    else { print(args.contains("query") ? queryGuide : guide) }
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
  static func moment(_ s: String, _ now: Int, timeZone: TimeZone = .current) -> Int? {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = timeZone
    let day = cal.startOfDay(for: Date(timeIntervalSince1970: Double(now)))
    if s == "all" { return 0 }
    if s == "month" {
      return cal.dateInterval(of: .month, for: day).map { Int($0.start.timeIntervalSince1970) }
    }
    if s == "today" || s == "yesterday" || s == "7d" {
      return midnight(now,s == "today" ? 0 : s == "7d" ? -6 : -1,using:cal)
    }
    if let last = s.last, let unit = ["h": 3600, "m": 60, "d": 86400][String(last)],
      let n = Int(s.dropLast()), (1...10080).contains(n)
    {
      return now + 1 - n * unit
    }
    // Date-only input selects a civil day. In a midnight clock gap an
    // exact 00:00 can be invalid even when the date itself is valid.
    if s.utf8.count == 10 {
      let parts = s.split(separator:"-",omittingEmptySubsequences:false)
      guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
            (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day),
            String(format:"%04d-%02d-%02d",year,month,day) == s,
            let date = cal.date(from:DateComponents(year:year,month:month,day:day)) else { return nil }
      let actual = cal.dateComponents([.year,.month,.day],from:date)
      guard actual.year == year, actual.month == month, actual.day == day else { return nil }
      return stamp(cal.startOfDay(for:date))
    }
    let iso = ISO8601DateFormatter()
    if let date = iso.date(from: s) { return Int(date.timeIntervalSince1970) }
    iso.formatOptions.insert(.withFractionalSeconds)
    if let date = iso.date(from: s) { return Int(date.timeIntervalSince1970) }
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
    private(set) var shape: [AMModelProfile] = []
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
      guard ModelDistribution.titles.indices.contains(dimension), var profile = shape.first else { return nil }
      let value = ModelDistribution(&profile,dimension)
      return value.samples > 0 ? value : nil
    }
    var distributions: [String:Any] {
      var result = [String:Any]()
      for d in ModelDistribution.titles.indices {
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
      return (0..<Int32(AM_COMPARISON_COUNT)).map {
        ModelContrast(am_reading_with_cache(a,$0,Int64(cacheKnown)), am_reading_with_cache(b,$0,Int64(other.cacheKnown)))
      }
    }
    var cost = APICost()
    var counts = Counts(), requests = 0
    var sums = [String:Int](), samples = [String:Int]()
    var writesKnown = 0, thinkingKnown = 0, cacheKnown = 0, peakUncached = 0
    var peakInput = 0, peakOutput = 0, cacheReads = 0, longPrompts = 0
    var firstEvent:Int?, lastEvent:Int?, peakAt:Int?
    // Archive.visit streams events chronologically. One open bucket per group
    // keeps memory proportional to group count, even across years of history.
    private var openMinute: Int?, minuteTokens = 0, minuteRecords = 0
    private var eligibleOutput = 0, eligibleInput = 0
    private(set) var activeMinutes = 0, peakMinute = 0, peakMinuteAt: Int?
    private(set) var peakRecordsMinute = 0, longestGap: Int?
    var longInput = 0
    private func ratio(_ n: Int?, _ d: Int) -> Double? {
      guard let n, d > 0, n >= 0, n <= d else { return nil }
      return 100 * Double(n) / Double(d)
    }
    var outputShare: Double? { ratio(counts.output, counts.total) }
    var thinkingShare: Double? { ratio(counts.reasoning, eligibleOutput) }
    var writeShare: Double? { ratio(counts.write, eligibleInput) }
    private static func average(_ n: Int, _ d: Int) -> Int? {
      let value = roundedRatio(Int64(n),1,Int64(d))
      return value >= 0 ? Int(value) : nil
    }
    // This is recorded cache traffic as a share of *all* input. Keep the
    // weighted denominator, and expose how many requests reported the field.
    var cacheRate: Double? {
      let value = measuredCacheRate(Int64(counts.fresh),Int64(counts.cached),Int64(cacheKnown),Int64(requests))
      return value < 0 ? nil : value
    }
    var cachePartial: Bool { cacheKnown > 0 && cacheKnown < requests }
    var cacheLabel: String { cacheRate.map { pct($0) + (cachePartial ? "*" : "") } ?? "—" }
    func share(of total: Int) -> Double? {
      total > 0 ? 100 * Double(counts.total) / Double(total) : nil
    }
    var averageUncached: Int? {
      Self.average(counts.uncached,requests)
    }
    static let columns = ["key","total","sharePct","input","cached","output","uncached","records",
                          "cachePct","cacheKnown","avgUncached","peakUncached","write","writeKnown","thinking","thinkingKnown",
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
              "uncached":counts.uncached,"records":requests,"cachePct":percent(cacheRate),"cacheKnown":cacheKnown,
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
          for d in 3..<Int(AM_RATE_DIMENSION) {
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
      if c.cached > 0 && c.cacheObserved { cacheReads += 1 }
      if c.cacheObserved { cacheKnown += 1 }
      if let fields = c.telemetry {
        for prefill in [true, false] {
          guard let timed = TimedTokens(prefill: prefill, counts: c) else { continue }
          let key = prefill ? "prefill-tps" : "decode-tps"
          sums[key,default:0] += timed.count
          sums[key+"-duration",default:0] += timed.milliseconds
          if timed.adjustmentNS != 0 { sums[key+"-ns-adjustment",default:0] += timed.adjustmentNS }
          samples[key,default:0] += 1
          if profile { am_observe(&shape[0], prefill ? 10 : 11, Int64(timed.rate)) }
        }
        if profile, let raw = fields["reported-tps"] {
          am_observe(&shape[0], 12, reportedRate(Int64(raw), 1))
        }
        for (key,n) in fields {
          guard n >= 0, Report.extras.contains(key) || key == "finish-code",
                key != "decode-tps", key != "prefill-tps" else { continue }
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
      case "cache-rate", "cached", "cache-reads": return cacheKnown
      case "write", "write-share": return writesKnown
      case "thinking", "thinking-share": return thinkingKnown
      default: return Report.extras.contains(metric) ? samples[metric,default:0] : requests
      }
    }
    func value(_ metric: String) -> Int? {
      switch metric {
      case "api-microusd": return cost.micro
      case "active-minutes": return activeMinutes
      case "tokens-per-active-minute": return Self.average(counts.total, activeMinutes)
      case "peak-minute": return peakMinuteAt == nil ? nil : peakMinute
      case "peak-records-minute": return activeMinutes > 0 ? peakRecordsMinute : nil
      case "longest-gap": return longestGap
      case "average-input": return Self.average(counts.fresh + counts.cached, requests)
      case "average-output": return Self.average(counts.output, requests)
      case "long-input": return longInput
      case "output-share": return outputShare.map { Int($0.rounded()) }
      case "thinking-share": return thinkingShare.map { Int($0.rounded()) }
      case "write-share": return writeShare.map { Int($0.rounded()) }
      case "input": return counts.fresh
      case "cached": return cacheKnown > 0 ? counts.cached : nil
      case "uncached": return counts.uncached
      case "output": return counts.output
      case "write": return counts.write
      case "thinking": return counts.reasoning
      case "responses": return requests
      case "average-uncached": return averageUncached
      case "peak-input": return requests > 0 ? peakInput : nil
      case "peak-output": return requests > 0 ? peakOutput : nil
      case "cache-reads": return cacheKnown > 0 ? cacheReads : nil
      case "long-prompts": return longPrompts
      case "peak-uncached": return requests > 0 ? peakUncached : nil
      case "cache-rate": return cacheRate.map { Int($0.rounded()) }
      default:
        if Report.extras.contains(metric) {
          guard let n = sums[metric] else { return nil }
          return Self.detail(metric,sum:n,samples:known(metric),duration:sums[metric+"-duration"] ?? 0,
                             adjustmentNS:sums[metric+"-ns-adjustment"] ?? 0)
        }
        return counts.total
      }
    }

    static func detail(_ key:String, sum:Int, samples:Int, duration:Int, adjustmentNS:Int = 0) -> Int? {
      guard samples > 0, sum >= 0 else { return nil }
      switch key {
      case "reported-tps":
        let rate = reportedRate(Int64(sum),Int64(samples))
        return rate < 0 ? nil : Int(rate)
      case "decode-tps", "prefill-tps":
        let rate = preciseTimedRate(Int64(sum),Int64(duration),Int64(adjustmentNS))
        return rate < 0 ? nil : Int(rate)
      default:
        return key.hasSuffix("-ms") ? average(sum,samples) : sum
      }
    }
  }
  static func result(_ args: [String], now: Int, warnings: [String], archive db: Archive,
                     includeRank: Bool = false, selectionKey: SelectionKey? = nil) throws -> [String:Any] {
    var opts = [String: String]()
    var seen = Set<String>()
    var it = args.makeIterator()
    while let arg = it.next() {
      guard seen.insert(arg).inserted else { throw EngineFailure("Duplicate option \(arg). Try agentmeter query --help") }
      if ["--json", "--compare", "--details"].contains(arg) { continue }
      guard flags.contains(arg), let val = it.next(), !val.hasPrefix("--"),
            !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw EngineFailure("Invalid option \(arg). Try agentmeter query --help")
      }
      opts[arg] = val
    }
    let since = opts["--since"] ?? "today"
    let group = opts["--by"] ?? "all"
    let metric = opts["--metric"] ?? "total"
    guard metrics.contains(metric), groups.contains(group), let start = moment(since, now),
      start >= 0,
      let end = opts["--until"].map({ moment($0, now) })
        ?? (since == "yesterday" ? moment("today", now) : now + 1), end > start, end <= now + 1,
      let limit = Int(opts["--limit"] ?? "20"), (1...1000).contains(limit)
    else { throw EngineFailure("Invalid time, group, metric or limit. Try agentmeter query --help") }
    let compare = args.contains("--compare")
    let details = seen.contains("--details")
    if details && compare { throw EngineFailure("Use --details or --compare separately.") }
    let byModel = ["model","provider-model","account-model"].contains(group)
    let pair = opts["--left"] != nil || opts["--right"] != nil
    if pair {
      guard byModel, let left=opts["--left"], let right=opts["--right"], left != right,
            seen.contains("--json"), !compare, !details, opts["--metric"] == nil, opts["--limit"] == nil else {
        throw EngineFailure("Use query --by model --left KEY --right KEY --json with two different model keys.")
      }
    }
    let profile = details && byModel
    var overall = Values(), previousOverall = Values()
    let prior = start - (end - start)
    if compare && prior < 0 { throw EngineFailure("Select a bounded period to compare.") }
    var allowed = Set(sources.indices.filter { sources[$0].enabled })
    for flag in ["--provider", "--account"] {
      if let f = opts[flag]?.lowercased() {
        allowed = try allowed.filter { i in
          let alias = ["codex", "claude", "antigravity", "antigravity", "grok", "other", "local"][
            sources[i].kind]
          if let selectionKey {
            if flag == "--provider" { return alias == f }
            return try selectionKey("account",keys[i]) == f
          }
          return (flag == "--provider" && (alias == f || family(i).lowercased() == f)) || keys[i].lowercased() == f
            || providers[i].lowercased() == f
        }
        if allowed.isEmpty { throw EngineFailure("No matching source. Run agentmeter sources.") }
      }
    }
    let splitHelpers = group == "helper" || opts["--helper"] != nil
    // The two local 01:00 hours at the end of DST are different buckets.
    let zone = TimeZone.current
    let formatter = ReportClock(zone:zone,format:group == "day" ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm",
      offset:group != "day")
    var civil = Calendar(identifier:.gregorian)
    civil.timeZone = zone
    let step = ["minute":60,"5m":300,"15m":900,"hour":3600][group]
    var lastSlot:(range:Range<Int>,label:String)?
    var helperModels=[String:Set<String>]()
    if splitHelpers { allowed=allowed.filter { sources[$0].kind == 1 } }
    var bucketStarts = [String: Int]()
    var current = [String: Values]()
    var past = [String: Values]()
    do {
      try db.visit(compare ? prior : start, end, only:Set(allowed), helpers:splitHelpers) { _, f in
        if splitHelpers && sources[f.source].kind != 1 { return }
        if let helper = opts["--helper"], try (selectionKey?("helper",f.helperKey) ?? f.helperKey) != helper { return }
        guard allowed.contains(f.source) else { return }
        if let exact = opts["--exact-model"], try (selectionKey?("model",f.model) ?? f.model) != exact { return }
        if let filter = opts["--model"], !f.model.localizedCaseInsensitiveContains(filter) {
          return
        }
        if let filter = opts["--session"] {
          if let selectionKey {
            if try selectionKey("session",f.session) != filter { return }
          } else if f.session.caseInsensitiveCompare(filter) != .orderedSame { return }
        }
        var key: String
        func provider() -> String { selectionKey != nil && sources[f.source].kind == 5 ? "Other" : family(f.source) }
        switch group {
        case "all": key = "all"
        case "provider": key = provider()
        case "account": key = selectionKey == nil ? providers[f.source] : keys[f.source]
        case "session": key = f.session
        case "helper":
          key = f.helperKey
          if details { helperModels[key,default:[]].insert(f.model) }
        case "model": key = f.model
        case "provider-model": key = provider() + " · " + f.model
        case "account-model": key = keys[f.source] + " · " + f.model
        default:
          let time = f.time + (f.time < start ? end - start : 0)
          if let lastSlot, lastSlot.range.contains(time) { key = lastSlot.label }
          else {
            let slot:Range<Int>
            if let step { slot = AnalyticsClock.intraday(containing:time,in:zone,step:step) }
            else if let day = civil.dateInterval(of:.day,for:dateAt(time)) {
              slot = stamp(day.start)..<stamp(day.end)
            } else { throw EngineFailure("Calendar day unavailable.") }
            key = formatter.string(from:dateAt(slot.lowerBound))
            lastSlot = (slot,key)
            bucketStarts[key] = slot.lowerBound
          }
        }
        if pair {
          key = try selectionKey?(group,key) ?? key
          if key != opts["--left"] && key != opts["--right"] { return }
        }
        let price = pair || details || metric == "api-microusd" ? f.cost : nil
        if f.time < start {
          past[key, default: Values()].add(f.counts, at:f.time, price:price)
          if includeRank && compare { previousOverall.add(f.counts,at:f.time,price:price) }
        } else {
          current[key, default: Values()].add(f.counts, at:f.time, price:price, profile:profile, window:profile ? start..<end : nil)
          if details || (includeRank && compare) { overall.add(f.counts, at:f.time, price:price) }
        }
      }
    } catch { throw EngineFailure("Unable to read local history.", 2) }
    if let left=opts["--left"], let right=opts["--right"] {
      guard let a=current[left], let b=current[right] else {
        throw EngineFailure("One or both model keys have no records in this selection.",2)
      }
      let fields = Dictionary(uniqueKeysWithValues:a.comparison(with:b).map { ($0.key,$0.json) })
      return ["from":start,"until":end,"left":left,"right":right,"metrics":fields,
              "warnings":warnings,"by":group]
    }
    let timed = groups.suffix(5).contains(group)
    let labels = Set(current.keys).union(past.keys).sorted { a, b in
      if timed { return bucketStarts[a, default: 0] > bucketStarts[b, default: 0] }
      let first = current[a]?.value(metric) ?? -1
      let second = current[b]?.value(metric) ?? -1
      return first == second ? a < b : first > second
    }
    let names = group == "session" && selectionKey == nil ? db.names() : [:]
    if details {
      // Fleet needs the selected measurement and coverage alongside token
      // components. Reuse this exact accumulator and archive snapshot.
      func detailsFor(_ value:Values, _ key:String) -> ObjectMap {
        var row = value.details(key,total:overall.counts.total)
        if includeRank {
          row["value"] = value.value(metric) as Any? ?? NSNull()
          row["known"] = value.value(metric) == nil ? 0 : value.known(metric)
        }
        return row
      }
      let total = detailsFor(overall,"All matched")
      let entries = labels.prefix(limit).map { key -> [String:Any] in
        var row = detailsFor(current[key]!,key)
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
      return ["from":start, "until":end, "by":group, "rankMetric":metric,
              "matches":labels.count, "overall":total, "rows":entries, "warnings":warnings]
    }
    let showCoverage = Report.extras.contains(metric) ||
      ["api-microusd","cache-rate","cached","cache-reads","write","thinking","write-share","thinking-share"].contains(metric)
    func rowFor(_ name:String,_ latest:Values,_ earlier:Values) -> [String:Any] {
      let value = latest.value(metric)
      let old = earlier.value(metric)
      var row: [String: Any] = ["key": name, "value": value as Any? ?? NSNull()]
      if let title = names[name] { row["name"] = title }
      if includeRank {
        row["records"] = latest.requests
        row["total"] = latest.counts.total
      }
      if showCoverage || includeRank {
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
      return row
    }
    let rows = labels.prefix(limit).map { rowFor($0,current[$0] ?? Values(),past[$0] ?? Values()) }
    var report:ObjectMap = ["from":start,"until":end,"metric":metric,"by":group,"matches":labels.count,
                            "rows":rows,"warnings":warnings]
    if includeRank && compare {
      report["overall"] = rowFor("All matched",overall,previousOverall)
      report["comparison"] = ["from":prior,"until":start]
    }
    return report
  }

  static func table(_ result:[String:Any], compare:Bool) -> String {
    let rows = result["rows"] as? [[String:Any]] ?? []
    let group = result["by"] as? String ?? "all"
    let warnings = result["warnings"] as? [String] ?? []
    var lines = warnings.isEmpty ? [] : ["PARTIAL " + warnings.joined(separator:", ")]
    var fields = [String](), entries = rows
    let names = rows.contains { $0["name"] != nil }
    if let total = result["overall"] as? [String:Any] {
      fields = Values.columns + (names ? ["name"] : [])
      entries = group == "all" ? [total] : rows + [total]
      lines.append(fields.joined(separator:"\t"))
    } else {
      if rows.isEmpty { return (lines + ["No matching recorded activity"]).joined(separator:"\n") }
      let coverage = rows[0]["known"] != nil
      fields = ["key","value"]
      if coverage { fields += ["known","requests"] }
      if compare {
        fields.append("previous")
        if coverage { fields += ["previousKnown","previousRequests"] }
        fields.append("delta")
      }
      if names { fields.append("name") }
      lines.append(([group, result["metric"] as? String ?? "total"] + fields.dropFirst(2)).joined(separator:"\t"))
    }
    for row in entries {
      lines.append(fields.map { key in
        row[key].map { $0 is NSNull ? "?" : String(describing:$0) } ?? "?"
      }.joined(separator:"\t"))
    }
    return lines.joined(separator:"\n")
  }
}
