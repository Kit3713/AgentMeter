import Foundation

typealias ObjectMap = [String: Any]
func number(_ d: ObjectMap, _ k: String) -> Int { max(0, d[k] as? Int ?? 0) }
func dateAt(_ t: Int) -> Date { Date(timeIntervalSince1970: Double(t)) }
func stamp(_ d: Date) -> Int { Int(d.timeIntervalSince1970) }
let calendar = Calendar.autoupdatingCurrent
func midnight(_ time: Int, _ offset: Int = 0) -> Int {
  stamp(calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: dateAt(time)))!)
}
func dayKey(_ seconds: Int) -> String {
  let d = calendar.dateComponents([.year, .month, .day], from: dateAt(seconds))
  return String(format: "%04d-%02d-%02d", d.year!, d.month!, d.day!)
}
func parseTime(_ value: String) -> Int? {
  if let date = try? Date(value, strategy: .iso8601.time(includingFractionalSeconds: true)) {
    return stamp(date)
  }
  if let date = try? Date(value, strategy: .iso8601) { return stamp(date) }
  return nil
}
final class LogReader {
  let h: History
  var offsets = [String: UInt64]()
  let assistant = Data("\"type\":\"assistant\"".utf8)
  let tags = ["\"token_usage_record\"", "\"token_count\"", "\"task_", "\"turn_aborted\""].map {
    Data($0.utf8)
  }
  init(_ history: History) { h = history }
  func read(_ url: URL, _ claude: Bool) {
    let path = url.path
    let s =
      (claude ? "CC-" : "CX-") + String(url.deletingPathExtension().lastPathComponent.suffix(10))
    guard let handle = try? FileHandle(forReadingFrom: url) else { return }
    defer { try? handle.close() }
    var offset = offsets[path] ?? 0
    guard let length = try? handle.seekToEnd(), length != offset else { return }
    if offset > length { offset = 0 }
    try? handle.seek(toOffset: offset)
    var pending = Data()
    while offset < length,
      let chunk = try? handle.read(upToCount: Int(min(length - offset, 524288))), !chunk.isEmpty
    {
      pending.append(chunk)
      offset += UInt64(chunk.count)
      pending.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
        guard let base = raw.baseAddress else { return }
        var start = 0
        while start < raw.count, let nl = memchr(base + start, 10, raw.count - start) {
          let end = UnsafeRawPointer(nl) - base
          defer { start = end + 1 }
          if end - start < 10 || end - start > 16 * 1024 * 1024 { continue }
          let line = Data(
            bytesNoCopy: UnsafeMutableRawPointer(mutating: base + start), count: end - start,
            deallocator: .none)
          if claude {
            if line.range(of: assistant) == nil { continue }
          } else if !tags.contains(where: {
            line.range(of: $0, in: 0..<min(220, line.count)) != nil
          }) {
            continue
          }
          autoreleasepool { parse(line, s, claude) }
        }
        offsets[path] = offset - UInt64(raw.count - start)
      }
      if let end = pending.lastIndex(of: 10) { pending.removeSubrange(...end) }
      if pending.count > 16 * 1024 * 1024 { pending.removeAll() }
    }
  }
  func parse(_ line: Data, _ s: String, _ claude: Bool) {
    guard let obj = try? JSONSerialization.jsonObject(with: line) as? ObjectMap,
      let ts = obj["timestamp"] as? String, let t = parseTime(ts), t >= h.since
    else { return }
    if claude {
      guard obj["type"] as? String == "assistant", let m = obj["message"] as? ObjectMap,
        let usage = m["usage"] as? ObjectMap, let id = m["id"] as? String
      else { return }
      let write = usage["cache_creation_input_tokens"] as? Int
      let think = (usage["output_tokens_details"] as? ObjectMap)?["thinking_tokens"] as? Int
      h.record(
        id, 1, m["model"] as? String ?? "Claude", s, t,
        Counts(
          fresh: number(usage, "input_tokens") + (write ?? 0),
          cached: number(usage, "cache_read_input_tokens"), output: number(usage, "output_tokens"),
          write: write, reasoning: think))
    } else if let p = obj["payload"] as? ObjectMap {
      if obj["type"] as? String == "token_usage_record", let u = p["usage"] as? ObjectMap {
        let input = number(u, "input_tokens")
        let cached = min(input, number(u, "cached_input_tokens"))
        let id = p["response_id"] as? String ?? s + ts
        h.record(
          id, 0, p["model"] as? String ?? "Codex", s, t,
          Counts(
            fresh: input - cached, cached: cached, output: number(u, "output_tokens"),
            write: u["cache_write_input_tokens"] as? Int,
            reasoning: u["reasoning_output_tokens"] as? Int))
      } else if p["type"] as? String == "token_count", let q = p["rate_limits"] as? ObjectMap,
        (q["limit_id"] as? String ?? "codex") == "codex"
      {
        for k in ["primary", "secondary"] {
          guard let d = q[k] as? ObjectMap, let percent = d["used_percent"] as? Double else {
            continue
          }
          h.observe(
            Sample(
              provider: 0, minutes: number(d, "window_minutes"), used: percent,
              reset: number(d, "resets_at"), time: t))
        }
      } else if let k = p["type"] as? String,
        ["task_started", "task_complete", "turn_aborted"].contains(k), t >= h.now - 21600
      {
        var a = h.lastSeen[s] ?? Agent(id: s, provider: 0, model: "Codex", last: t)
        if t >= a.last {
          a.last = t
          a.running = k == "task_started"
          h.lastSeen[s] = a
        }
      }
    }
  }
}
