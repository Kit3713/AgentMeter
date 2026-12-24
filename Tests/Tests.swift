import Foundation
import SQLite3

@main struct TestSuite {
  static func main() throws {
    let quotas = Data(#"{"rate_limits":{"five_hour":{"used_percentage":42.4,"resets_at":200},"seven_day":{"used_percentage":0,"resets_at":900}}}"#.utf8)
    precondition(ClaudeFeed.parse(quotas,now:100)?.map(\.remaining) == [58,100])
    precondition(ClaudeFeed.parse(quotas,now:200)?.map(\.minutes) == [10080])
    precondition(ClaudeFeed.parse(Data(#"{"rate_limits":{"five_hour":{"used_percentage":true,"resets_at":222}}}"#.utf8),now:100)?.isEmpty == true)
    precondition(ClaudeFeed.parse(Data("{}".utf8),now:100)?.isEmpty == true)
    precondition(ClaudeFeed.parse(Data("bad".utf8),now:100) == nil)
    print("PASS • Claude window expiry, independent windows, explicit zero, booleans and missing reports")
    let both = ClaudeFeed.parse(quotas,now:100)!
    let claudeWeek = Sample(provider:1,minutes:10080,used:6.25,reset:900,time:130)
    let combined = ClaudeFeed.merged(both,[claudeWeek],now:130)
    precondition(combined.map(\.used) == [42.4,6.25] && combined.map(\.time) == [100,130])
    precondition(ClaudeFeed.merged(combined,both,now:140).map(\.time) == [100,130])
    precondition(ClaudeFeed.merged(combined,[],now:200).map(\.minutes) == [10080])
    precondition(ClaudeFeed.merged(combined,[],now:900).isEmpty)
    print("PASS • independent partial updates, older callbacks and expiry")
    let testTime = 1798061955
    let screen = """
    Current session
    ███░░░ 14% used
    Resets 5:30pm (America/Chicago)
    Current week (all models)
    ████░░ 19% used
    Resets Mon 9pm (America/Chicago)
    Current week (Sonnet only)
    77% used
    Resets Tue 8pm
    """
    let read = PlanParser.claude(screen,now:testTime)
    precondition(read.map(\.used) == [14,19] && read.last?.reset == 1798513200)
    precondition(PlanParser.claude("Current session 101% used Resets 5pm (America/Chicago)",now:testTime).isEmpty)
    var grid = PlanScreen()
    let ansi = "\u{1B}[2J\u{1B}[HCurrent\u{1B}[9Gweek (all models)\r\u{1B}[1B81% left\r\u{1B}[1BResets Dec 28, 9pm (America/Chicago)"
    precondition(PlanParser.claude(grid.render(Data(ansi.utf8)),now:testTime).first?.used == 19)
    let payload = Data(#"{"id":2,"result":{"rateLimits":{"primary":{"windowDurationMins":10080,"usedPercent":13,"resetsAt":1798513200},"secondary":null}}}"#.utf8)
    let cxPlan = PlanParser.codex(payload,now:testTime)
    precondition(cxPlan.count == 1 && cxPlan[0].minutes == 10080 && cxPlan[0].remaining == 87)
    print("PASS • Claude terminal updates, local resets, plan separation and Codex account limits")
    let uncappedScreen = "Claude Ultra\nCurrent week (all models)\n20% used\nResets Dec 28 at 9pm (America/Chicago)"
    let uncapped = PlanParser.claude(uncappedScreen,now:testTime)
    precondition(uncapped.first?.weeklyOnlyPlan == "Ultra")
    precondition(PlanParser.claude("Claude Ultra\n"+screen,now:testTime).last?.weeklyOnlyPlan == nil)
    precondition(PlanParser.claude(uncappedScreen+"\nCurrent session\nLoading",now:testTime).first?.weeklyOnlyPlan == nil)
    precondition(PlanParser.claude(uncappedScreen.replacingOccurrences(of:"Ultra",with:"Max"),now:testTime).first?.weeklyOnlyPlan == nil)
    let proMax = Data(#"{"id":2,"result":{"rateLimits":{"planType":"promax","primary":{"windowDurationMins":10080,"usedPercent":14,"resetsAt":1798513200},"secondary":null}}}"#.utf8)
    let proLimits = PlanParser.codex(proMax,now:testTime)
    precondition(proLimits.first?.weeklyOnlyPlan == "Pro Max" && cxPlan.first?.weeklyOnlyPlan == nil)
    var planMeter = History().snapshot().meter
    planMeter.limits = uncapped + proLimits
    precondition(planMeter.noFiveHourCap(0,at:testTime) == "Pro Max")
    precondition(planMeter.noFiveHourCap(1,at:testTime) == "Ultra")
    precondition(planMeter.noFiveHourCap(1,at:testTime+1800) == nil)
    planMeter.limits.append(read[0])
    precondition(planMeter.noFiveHourCap(1,at:testTime) == nil)
    let rolling = History()
    let boundary = rolling.now - rolling.now % 60
    for offset in [-18001,-18000,-1,0] {
      rolling.record(String(offset),1,"m","CC-example",boundary+offset,Counts(fresh:2,cached:1))
    }
    precondition(rolling.snapshot().meter.fiveHourTokens?[1].total == 6)
    print("PASS • verified weekly plans, real session precedence, stale tiers and 300-minute boundaries")
    let live = History()
    let clock = live.now
    live.claudeBusy("CC-a",clock)
    live.child("CC-a","sub1",clock,"m")
    live.child("CC-a","sub1",clock,"m")
    live.record("resp",1,"m","CC-a",clock,Counts(fresh:10,output:3))
    live.turn("CX-b",0,clock,true)
    let initial = live.snapshot().meter
    precondition(initial.busyCount == 2 && initial.childCount == 1 && initial.totalToday == 13)
    let resumed = History()
    resumed.resume(initial)
    precondition(resumed.snapshot().meter.busyCount == 1)
    live.turn("CX-b",0,clock,false)
    precondition(live.snapshot().meter.busyCount == 1)
    live.tick(clock+121)
    precondition(live.snapshot().meter.childCount == 0)
    let probeAG = AGReader(live)
    let future = ISO8601DateFormatter().string(from:dateAt(clock+10000))
    probeAG.limits("Gemini Models\tWeekly Limit Used\t13%\t\(future)\nUnknown\tWeekly Limit Used\t88%\t\(future)")
    for raw in ["12","1%2","5%%","nan%","101%","-1%"] {
      probeAG.limits("Gemini Models\tWeekly Limit Used\t\(raw)\t\(future)")
    }
    let weekly = live.snapshot().meter.tightest(2)
    precondition(weekly?.remaining == 87 && weekly?.window == "7d")
    precondition(live.snapshot().meter.limit(3,10080) == nil)
    precondition(weekly?.valid(clock+601) == false)
    probeAG.limits("Gemini Models\tFive Hour Limit Remaining\t96%\t\(future)\nClaude/GPT\tWeekly Limit Used\t8%\t\(future)")
    let pools = live.snapshot().meter
    precondition(pools.limit(2,300)?.remaining == 96 && pools.limit(2,10080)?.remaining == 87)
    precondition(pools.limit(3,10080)?.remaining == 92 && pools.limit(3,300) == nil)
    precondition(pools.noFiveHourCap(2,at:clock) == nil && pools.noFiveHourCap(3,at:clock) == nil)
    print("PASS • live status, resume, child attribution, stale quotas and used vs remaining")
    let recovery = History()
    let recoveryReader = LogReader(recovery)
    let turnFile = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString+".jsonl")
    defer { try? fm.removeItem(at:turnFile) }
    let turnTime = ISO8601DateFormatter().string(from:dateAt(recovery.now-4500))
    func eventLine(_ type:String) -> String {
      "{\"type\":\"event_msg\",\"timestamp\":\"\(turnTime)\",\"payload\":{\"type\":\"\(type)\"}}\n"
    }
    let session = "CX-" + sessionID(turnFile,0)
    recovery.record("id",0,"model",session,recovery.now,Counts(fresh:4))
    var budget = 4096
    try Data(eventLine("task_started").utf8).write(to:turnFile)
    recoveryReader.recoverTurn(turnFile,0,budget:&budget)
    precondition(recovery.snapshot().meter.busyCount == 1)
    try Data((eventLine("task_started")+eventLine("task_complete")).utf8).write(to:turnFile)
    recoveryReader.recoverTurn(turnFile,0,budget:&budget)
    precondition(recovery.snapshot().meter.busyCount == 0 && recovery.snapshot().meter.totalToday == 4)
    print("PASS • recover started and ended Codex turns without replaying usage")
    var detail = Report.Values()
    precondition(detail.cacheRate == nil && detail.averageUncached == nil && detail.share(of:0) == nil)
    precondition(detail.details("all",total:0)["thinking"] is NSNull)
    detail.add(Counts(fresh:10,cached:90,output:10,write:0,reasoning:nil))
    detail.add(Counts(fresh:30,cached:0,output:10,write:nil,reasoning:5))
    let row = detail.details("all",total:300)
    precondition(row["sharePct"] as? Double == 50 && row["cachePct"] as? Double == 69.23)
    precondition(detail.averageUncached == 30 && detail.peakUncached == 40)
    precondition(detail.writesKnown == 1 && detail.thinkingKnown == 1 && detail.counts.write == 0)
    precondition(detail.counts.total == 150 && detail.counts.uncached == 60)
    print("PASS • weighted cache ratio, filtered share, record peaks and partial reporting")
    precondition(gpuRate(200_000_500,500,2) == 100 && gpuRate(100,100,6) == 0)
    precondition(gpuRate(4,5,2) == nil && gpuRate(5,0,0) == nil && gpuRate(5,0,100) == nil)
    let empty = History().snapshot().meter
    precondition([5,6,7].allSatisfy { empty.visible.contains($0) })
    precondition(empty.visible.contains(4) == available.contains(4))
    precondition(empty.providerPreview(5).contains("Development"))
    precondition(!empty.providerPreview(4).contains("Unlimited"))
    print("PASS • empty custom accounts and detected Grok have cards with no invented quota")
    try testArchive()
    try testGroupSwitch()
    testFutureEvent()
    testImpact()
    testLocal()
    let h = History()
    let reader = LogReader(h)
    let base = midnight(epoch(), -1) + 43200
    h.tick(base)
    let iso = ISO8601DateFormatter().string(from: dateAt(base - 120))
    let cx: ObjectMap = [
      "timestamp": iso, "type": "token_usage_record",
      "payload": [
        "model": "example", "response_id": "example-1",
        "usage": [
          "input_tokens": 250, "cached_input_tokens": 220, "output_tokens": 15,
          "reasoning_output_tokens": 6,
        ],
      ],
    ]
    let cc: ObjectMap = [
      "timestamp": iso, "type": "assistant",
      "message": [
        "id": "example-1", "model": "example",
        "usage": [
          "input_tokens": 10, "cache_read_input_tokens": 20, "cache_creation_input_tokens": 12,
          "output_tokens": 9, "output_tokens_details": ["thinking_tokens": 3],
        ],
      ],
    ]
    for _ in 0..<3 {
      reader.parse(try JSONSerialization.data(withJSONObject: cx), "session1", false)
      reader.parse(try JSONSerialization.data(withJSONObject: cc), "session2", true)
    }
    let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: temp) }
    var next = cx
    var p = next["payload"] as! ObjectMap
    p["response_id"] = "example-2"
    next["payload"] = p
    let data = try JSONSerialization.data(withJSONObject: next)
    try data.write(to: temp)
    reader.read(temp, false)
    precondition(h.seen.count == 2)
    try (data + Data([10])).write(to: temp)
    reader.read(temp, false)
    reader.read(temp, false)
    precondition(h.seen.count == 3)
    h.record("event", 2, "Gemini", "ag1", base - 120, Counts(fresh: 1, cached: 4, output: 2))
    h.record("event", 3, "Claude", "ag2", base - 120, Counts(fresh: 2, cached: 1, output: 2))
    let rate: ObjectMap = [
      "timestamp": iso,
      "payload": [
        "type": "token_count",
        "rate_limits": [
          "primary": ["window_minutes": 300, "used_percent": 12, "resets_at": base + 300]
        ],
      ],
    ]
    reader.parse(try JSONSerialization.data(withJSONObject: rate), "session1", false)
    precondition(h.snapshot().meter.limit(0, 300)?.reset == base + 300)
    h.observe(Sample(provider: 0, minutes: 10080, used: 40, reset: base + 86400, time: base - 1800))
    h.observe(Sample(provider: 0, minutes: 10080, used: 50, reset: base + 86400, time: base))
    let d = h.snapshot()
    let s = d.meter
    precondition(s.today.map { $0.total } == [530, 51, 7, 5, 0, 0, 0, 0])
    var glance = d
    glance.meter.recent = [
      Agent(id: "b", provider: 0, model: "m", last: 90), Agent(id: "a", provider: 0, model: "m", last: 90),
      Agent(id: "c", provider: 0, model: "m", last: 10, running: true), Agent(id: "d", provider: 0, model: "m", last: 99),
      Agent(id: "log", provider: 7, model: "m", last: 99),
    ]
    precondition(Source.defaults[2].folders.map(\.path).map { $0.hasSuffix("/.gemini/antigravity-cli/conversations") || $0.hasSuffix("/.gemini/antigravity/conversations") } == [true, true])
    precondition(Source.defaults[0].folders == [Source.defaults[0].url])
    precondition(glance.activeAgents.map(\.id) == ["c", "d", "a", "b"])
    precondition(s.totalToday == 593 && sum(s.today).uncached == 128)
    precondition(sum(s.today).reasoning == 15 && sum(s.today).write == 12)
    precondition(s.risk(0, 10080) == base + 9000)
    precondition(s.projectedHour == 593 && s.perMinute == 39)
    for label in Timeline.labels {
      precondition(d.time.rows(label).map { $0.total }.reduce(0, +) == 593)
    }
    reader.parse(try JSONSerialization.data(withJSONObject: cx), "extra", false, profile: 5)
    let grok: ObjectMap = [
      "timestamp": base - 30,
      "params": [
        "update": [
          "sessionUpdate": "turn_completed",
          "usage": ["inputTokens": 120, "cachedReadTokens": 100, "outputTokens": 20],
        ]
      ],
    ]
    let generic: ObjectMap = [
      "timestamp": iso, "model": "custom", "input": 5, "cached": 7, "output": 3, "id": "one",
    ]
    for _ in 0..<2 {
      reader.other(try JSONSerialization.data(withJSONObject: grok), "grok", 4)
      reader.other(try JSONSerialization.data(withJSONObject: generic), "other", 6)
    }
    let after = h.snapshot()
    precondition(after.meter.today.map { $0.total } == [530, 51, 7, 5, 140, 265, 15, 0])
    precondition(after.time.rows("5m").map { $0.total }.reduce(0, +) == 1013)
    precondition(after.activity["session1"]?.delta == 45)
    precondition(after.activity["session1"]?.current.value("cache-rate") == 88)
    precondition(Report.moment("15m", base) == base - 899)
    h.tick(base + 900)
    precondition(h.snapshot().activity["session1"]?.delta == -45)
    h.tick(midnight(base, 1))
    precondition(h.snapshot().meter.totalToday == 0 && sum(h.snapshot().meter.week).total == 1013)
    precondition(h.snapshot().meter.risk(0, 10080) == nil)
    precondition(Wire(Data([16, 128, 1, 24, 13])).nums == [2: 128, 3: 13])
    let sid = "11111111-2222-3333-4444-555555555555"
    precondition(
      sessionID(URL(fileURLWithPath: "/p/\(sid)/subagents/agent-abc.jsonl"), 1) == "5555555555"
        && sessionID(URL(fileURLWithPath: "/p/\(sid)/subagents/a/b/agent-1.jsonl"), 1) == "5555555555"
        && sessionID(URL(fileURLWithPath: "/p/\(sid).jsonl"), 1) == "5555555555"
        && sessionID(URL(fileURLWithPath: "/g/session-abc/updates.jsonl"), 4) == "ession-abc")
    let titled = fm.temporaryDirectory.appendingPathComponent(sid + ".jsonl")
    defer { try? fm.removeItem(at: titled) }
    let lines = [
      "{\"type\":\"custom-title\",\"customTitle\":\"First\"}",
      "{\"type\":\"custom-title\",\"customTitle\":\"Book\\nindex\"}",
      "{\"type\":\"user\",\"customTitle\":\"ignored\"}",
    ]
    try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: titled)
    reader.read(titled, true)
    precondition(h.names == ["CC-5555555555": "Book index"])
    let ag = AGReader(h)
    let reset = ISO8601DateFormatter().string(from: Date().addingTimeInterval(7200))
    h.tick(epoch())
    ag.limits(
      "Gemini Models\tFive Hour Limit Remaining\t80%\t\(reset)\nClaude and GPT models\tWeekly Limit Remaining\t72%\t\(reset)"
    )
    precondition(
      h.snapshot().meter.limit(2, 300)?.remaining == 80
        && h.snapshot().meter.limit(3, 10080)?.remaining == 72)
    print(
      "PASS • response deduplication, partial lines, cache accounting, quota parsing, prediction, time intervals and day rollover"
    )
  }

  static func testArchive() throws {
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let path = dir.appendingPathComponent("test.sqlite")
    let old = midnight(epoch(), -90)
    let f = Fact(
      time: old, source: 1, model: "test", session: "CC-sample",
      counts: Counts(fresh: 100, cached: 7, output: 12))
    let db = try Archive(write: true, url: path)
    try db.save([("same", f), ("same", f)], changes: ["x": 23], samples: [])
    let reader = try Archive(url: path)
    var sum = 0
    try reader.visit(old, old + 1) { id, item in
      precondition(item.session == f.session && id == "same")
      sum += item.counts.total
    }
    let offsets = try reader.positions()
    precondition(sum == 119 && offsets["x"] == 23)
    try reader.visit(old + 1, epoch()) { _, _ in preconditionFailure("end is exclusive") }
    precondition(reader.names().isEmpty)
    try db.save([], changes: [:], samples: [], names: ["CC-sample": "Old"])
    try db.save([], changes: [:], samples: [], names: ["CC-sample": "Title"])
    precondition(reader.names() == ["CC-sample": "Title"])
    try db.save([("new", f)], changes: ["x": 28], samples: [])
    try reader.visit(0, epoch()) { _, item in sum += item.counts.total }
    precondition(sum == 357)
    var filtered = 0
    try reader.visit(0,epoch(),only:[1]) { _, fact in filtered += fact.counts.total }
    precondition(filtered == 238)
    try reader.visit(0,epoch(),only:[0,5]) { _,_ in preconditionFailure("Cross-account data") }
    try reader.visit(0,epoch(),only:[]) { _,_ in preconditionFailure("Empty scope") }
    print("PASS • provider page isolates the selected account before decoding records")
    print("PASS • old records, restart cursors, deduplication and independent reader")
  }
  static func testFutureEvent() {
    let h = History()
    let boundary = midnight(epoch(), 1)
    h.tick(boundary - 5)
    for _ in 0..<2 {
      h.record("ahead", 0, "test", "CX-ahead", boundary + 1, Counts(fresh: 9))
    }
    precondition(h.pending.count == 1 && h.snapshot().meter.totalToday == 0)
    h.tick(boundary)
    precondition(h.snapshot().meter.totalToday == 0)
    h.tick(boundary + 1)
    h.tick(boundary + 2)
    precondition(h.snapshot().meter.totalToday == 9 && h.pending.count == 1)
    precondition(Report.moment("2025-06-15T15:06:40.000Z", boundary) == 1750000000)
    print("PASS • deferred records across local midnight and fractional ISO timestamps")
  }

  static func testGroupSwitch() throws {
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let file = dir.appendingPathComponent(UUID().uuidString + ".db")
    var handle: OpaquePointer?
    precondition(sqlite3_open(file.path, &handle) == SQLITE_OK)
    // Single Claude record with 10 input, 5 output and one linked step.
    let sql = """
      CREATE TABLE gen_metadata(idx INTEGER, data BLOB);
      CREATE TABLE steps(idx INTEGER, metadata BLOB);
      INSERT INTO steps VALUES(1,X'0A060880C3BBC206');
      INSERT INTO gen_metadata VALUES(2,X'0A0F2204100A18059A0106436C61756465120101');
      """
    precondition(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK)
    sqlite3_close(handle)
    let archive = try Archive(write: true, url: dir.appendingPathComponent("index.sqlite"))
    for reader in [2, 3] {
      let h = History()
      AGReader(h).read(file, profile: reader)
      precondition(h.pending.count == 1 && h.pending[0].1.session.hasPrefix("AGC-"))
      try archive.save(h.pending, changes: [:], samples: [])
    }
    var tokens = 0
    try archive.visit(0, epoch() + 1) { _, f in tokens += f.counts.total }
    precondition(tokens == 15)
    let both = AGReader.cursor(2, gemini: true, other: true)
    precondition(both != AGReader.cursor(2, gemini: true, other: false))
    precondition(both != AGReader.cursor(3, gemini: false, other: true))
    print("PASS • stable Antigravity usage and sessions across provider toggles")
  }
  static func testLocal() {
    let h = History()
    let now = h.now - 5
    let ts = ISO8601DateFormatter().string(from:dateAt(now))
    let reader = LogReader(h)
    let a: ObjectMap = ["model":"foo:1b", "done":true, "created_at":ts, "eval_count":15,
      "prompt_eval_count":12, "response":"ignored"]
    let b: ObjectMap = ["id":"sample", "model":"model-1", "created":now,
      "usage":["prompt_tokens":25,"completion_tokens":4,"prompt_tokens_details":["cached_tokens":21]]]
    for item in [a,a,b,b] {
      reader.other(try! JSONSerialization.data(withJSONObject:item),"test",7)
    }
    reader.local(["model":"unsupported","created":now,"id":"bad","input":-42,"output":5],7)
    let total = sum(h.pending.map { $0.1.counts })
    precondition(h.pending.count == 2 && total.fresh == 16 && total.output == 19 && total.cached == 21)
    print("PASS • local model usage, cache subsets, invalid data and duplicate responses")
  }
  static func testImpact() {
    let load = Load(
      t: 100, seconds: 2, cores: 4, physical: 100000, systemCPU: 60, swap: 0, thermal: "Nominal",
      diskRead: 3000, diskWrite: 6000, direct: nil, children: nil, other: nil, visible: 4,
      sampled: 0)
    var probe = ProcessTracker()
    func sample(_ pid: Int, _ parent: Int, _ name: String) -> Counter {
      Counter(
        pid: pid, parent: parent, born: UInt64(pid), name: name, cpu: 1, memory: 100, read: 2,
        written: 10)
    }
    var records = [
      1: sample(1, 0, "codex"), 2: sample(2, 1, "build"), 3: sample(3, 2, "swift"),
      4: sample(4, 0, "Terminal"), 5: sample(5, 1, "AgentMeter"),
    ]
    let first = probe.update(records, load: load, monitor: 5, children: true)
    precondition(first.load.written == nil && first.rows.count == 3)
    records[1]?.written = 110
    records[3]?.cpu = 3
    records[3]?.written = 410
    records[4]?.written = 310
    let next = probe.update(records, load: load, monitor: 5, children: true)
    precondition(
      next.load.machineShare == 25 && next.load.written == 500 && next.load.children == 400
        && next.load.direct == 100 && next.load.other == 300)
    precondition(next.rows.last?.root == 1 && next.load.memory == 300)
    let grouped = next.clients("write")
    precondition(grouped.count == 1 && grouped.first?.tools == 2 && grouped.first?.written == 500)
    records[3]?.born = 42
    records[3]?.written = 10000
    let reused = probe.update(records, load: load, monitor: 5, children: true)
    precondition(reused.rows.last?.written == nil)
    let clients = probe.update(records, load: load, monitor: 5, children: false)
    precondition(clients.rows.count == 1 && clients.load.children == nil)
    print("PASS • CPU share, process tree, write classification, PID reuse and direct-only mode")
  }
}
