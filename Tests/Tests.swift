import Foundation

@main struct TestSuite {
  static func main() throws {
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
    precondition(s.today.map { $0.total } == [530, 51, 7, 5, 0, 0, 0])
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
    precondition(after.meter.today.map { $0.total } == [530, 51, 7, 5, 140, 265, 15])
    precondition(after.time.rows("5m").map { $0.total }.reduce(0, +) == 1013)
    precondition(after.activity["session1"]?.delta == 45)
    precondition(after.activity["session1"]?.current.value("cache-rate") == 88)
    precondition(Report.moment("15m",base) == base-899)
    h.tick(base + 900)
    precondition(h.snapshot().activity["session1"]?.delta == -45)
    h.tick(midnight(base, 1))
    precondition(h.snapshot().meter.totalToday == 0 && sum(h.snapshot().meter.week).total == 1013)
    precondition(h.snapshot().meter.risk(0, 10080) == nil)
    precondition(Wire(Data([16, 128, 1, 24, 13])).nums == [2: 128, 3: 13])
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
}
