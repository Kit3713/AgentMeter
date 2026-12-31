import Foundation
import AgentMeterCore

typealias ObjectMap = [String: Any]
private func reportedCount(_ value: Any?) -> Int? {
  guard let raw = value as? NSNumber, !isBoolean(raw),
    let n = value as? Int, (0...1_000_000_000).contains(n) else { return nil }
  return n
}
func number(_ d: ObjectMap, _ k: String) -> Int { reportedCount(d[k]) ?? 0 }

private func subset(_ value:Any?,of total:Int) -> Int? {
  reportedCount(value).flatMap { $0 <= total ? $0 : nil }
}

// Some exporters include both a provider counter and its API-compatible
// alias. A disagreement must follow the invalid-counter path. This value
// is rejected by reportedCount and never stored as a measurement.
private let conflictingCounter = -1
private func provided(_ value:Any?) -> Bool { value != nil && !(value is NSNull) }
private func matchingCounter(_ first:Any?,_ second:Any?) -> Any? {
  guard let first, !(first is NSNull) else { return provided(second) ? second : nil }
  guard let second, !(second is NSNull) else { return first }
  guard let value = reportedCount(first), reportedCount(second) == value else { return conflictingCounter }
  return first
}

extension Counts {
  /// Individual records only. Historical nonzero reads are affirmative evidence.
  /// Legacy zeros may be missing fields. Preserve that distinction for diagnostics.
  var cacheObserved: Bool { telemetry?["cache-observed"].map { $0 == 1 } ?? (cached > 0) }

  fileprivate func notingCache(_ raw: Any?, input: Any?) -> Counts {
    let valid = reportedCount(raw) == cached && reportedCount(input) != nil
    // A supplied but impossible reading must not become a cache hit in
    // mixed-coverage sums, or receive a full fresh-input price. An omitted
    // field is different from a conflicting numeric observation.
    let invalid = raw != nil && !(raw is NSNull) && !valid
    guard valid != cacheObserved || invalid else { return self }
    var result = self, fields = telemetry ?? [:]
    fields["cache-observed"] = valid ? 1 : 0
    result.telemetry = fields
    return result
  }

  fileprivate mutating func markInvalidWrite() {
    var fields = telemetry ?? [:]
    fields["cache-write-invalid"] = 1
    telemetry = fields
  }
}
func dateAt(_ t: Int) -> Date { Date(timeIntervalSince1970: Double(t)) }
func stamp(_ d: Date) -> Int { Int(d.timeIntervalSince1970) }
let calendar = Calendar.autoupdatingCurrent
func midnight(_ time: Int, _ offset: Int = 0, using cal: Calendar = .autoupdatingCurrent) -> Int {
  let start = cal.startOfDay(for:dateAt(time))
  guard offset != 0, let target = cal.date(byAdding:.day,value:offset,to:start) else { return stamp(start) }
  // Some civil days begin at 01:00. Adding days preserves the hour, so
  // resolve the destination's own first instant before using it as a cutoff.
  return stamp(cal.startOfDay(for:target))
}
func dayKey(_ seconds: Int) -> String {
  var civil = Calendar(identifier:.gregorian)
  civil.timeZone = calendar.timeZone
  let d = civil.dateComponents([.year, .month, .day], from: dateAt(seconds))
  return String(format: "%04d-%02d-%02d", d.year!, d.month!, d.day!)
}
func parseTime(_ value: String) -> Int? {
  if let date = try? Date(value, strategy: .iso8601.time(includingFractionalSeconds: true)) {
    return stamp(date)
  }
  if let date = try? Date(value, strategy: .iso8601) { return stamp(date) }
  return nil
}
// Byte search without per-byte Data access. Long histories hold many multi-megabyte lines.
func holds(_ base: UnsafeRawPointer, _ count: Int, _ needle: Data) -> Bool {
  #if os(macOS)
  return needle.withUnsafeBytes { memmem(base, count, $0.baseAddress!, needle.count) != nil }
  #else
  let slice = Data(bytesNoCopy:UnsafeMutableRawPointer(mutating:base),count:count,deallocator:.none)
  return slice.range(of:needle) != nil
  #endif
}
// Claude writes subagent logs to <session>/subagents/. Count them with the session that started them.
func sessionID(_ url: URL, _ kind: Int) -> String {
  let parts = url.pathComponents
  if kind == 1, let i = parts.lastIndex(of: "subagents"), i > 0 {
    return String(parts[i - 1].suffix(10))
  }
  return String(
    (kind == 4 ? url.deletingLastPathComponent() : url.deletingPathExtension())
      .lastPathComponent.suffix(10))
}
final class LogReader {
  let h: History
  // Match a completed turn only to its final observed response. Never sum
  // turn_token_usage or thread_token_usage into per-response token counts.
  private var latestResponse = [String:(turn:String,id:String)]()
  private func fields(_ pairs: [(String,Any?)]) -> [String:Int]? {
    var result = [String:Int]()
    for (name,raw) in pairs {
      if let n = raw as? NSNumber, !isBoolean(n),
         let v = raw as? Int, (0...1_000_000_000).contains(v) { result[name] = v }
    }
    return result.isEmpty ? nil : result
  }

  // Count model-emitted invocations. Result blocks and declarations of
  // available tools describe other things. A missing array is not zero.
  private static func invocation(_ item:ObjectMap) -> Bool {
    switch item["type"] as? String {
    case "tool_use","server_tool_use","mcp_tool_use","tool_call","function_call","custom_tool_call",
         "file_search_call","web_search_call","computer_call","code_interpreter_call","image_generation_call",
         "mcp_call","local_shell_call","shell_call","apply_patch_call","tool_search_call": return true
    default: return false
    }
  }

  private static func toolCount(_ row:ObjectMap) -> Int? {
    var observed = false, anonymous = 0
    var ids = Set<Int>()
    func add(_ item:ObjectMap) {
      if let id = (item["call_id"] ?? item["id"] ?? item["toolUseId"]) as? String, !id.isEmpty {
        ids.insert(fingerprint(id.utf8))
      } else { anonymous += 1 }
    }
    func message(_ object:ObjectMap) {
      if let tools = object["tool_calls"] as? [ObjectMap] {
        observed = true
        for tool in tools { add(tool) }
      } else if let call = object["function_call"] as? ObjectMap {
        observed = true
        add(call)
      }
    }
    if let choices = row["choices"] as? [ObjectMap] {
      for choice in choices {
        if let object = choice["message"] as? ObjectMap { message(object) }
      }
    } else if let candidates = row["candidates"] as? [ObjectMap] {
      for candidate in candidates {
        guard let parts = (candidate["content"] as? ObjectMap)?["parts"] as? [ObjectMap] else { continue }
        observed = true
        for part in parts {
          if let function = part["functionCall"] as? ObjectMap { add(function) }
        }
      }
    } else if let blocks = (row["content"] ?? row["output"]) as? [ObjectMap] {
      observed = true
      for block in blocks where invocation(block) { add(block) }
    } else if let output = row["output"] as? ObjectMap, let message = output["message"] as? ObjectMap,
              let parts = message["content"] as? [ObjectMap] {
      observed = true
      for part in parts {
        if let call = part["toolUse"] as? ObjectMap { add(call) }
      }
    } else if let object = row["message"] as? ObjectMap {
      message(object)
    }
    return observed ? anonymous + ids.count : nil
  }

  // Only aggregate numeric metadata. No free-form tool names, arguments or content.
  private func enrich(_ row:ObjectMap, _ c:inout Counts, fragments:Bool = false) {
    let choice = (row["choices"] as? [ObjectMap])?.first
    let candidate = (row["candidates"] as? [ObjectMap])?.first
    let incomplete = row["incomplete_details"] as? ObjectMap
    let stop = (row["stop_reason"] ?? row["finish_reason"] ?? row["stopReason"] ?? choice?["finish_reason"]) as? String
    let fallback = (candidate?["finishReason"] ?? row["done_reason"] ?? incomplete?["reason"]) as? String
    var extra = c.telemetry ?? [:]
    if let reason = stop ?? fallback ?? row["status"] as? String, !reason.isEmpty {
      extra["finish-code"] = Int(am_finish(reason.lowercased()))
    }
    if !fragments { extra["tool-calls"] = Self.toolCount(row) }
    let t = fields([("ttft-ms",row["time_to_first_token_ms"]), ("total-ms",row["duration_ms"])])
    extra.merge(t ?? [:]) { old,_ in old }
    c.telemetry = extra.isEmpty ? nil : extra
  }
  private func anthropic(_ usage:ObjectMap) -> Counts {
    let creation = usage["cache_creation"] as? ObjectMap
    let server = usage["server_tool_use"] as? ObjectMap
    let extra = fields([("cache-5m",creation?["ephemeral_5m_input_tokens"]),
                        ("cache-1h",creation?["ephemeral_1h_input_tokens"]),
                        ("searches",server?["web_search_requests"]),("fetches",server?["web_fetch_requests"])])
    let details = usage["output_tokens_details"] as? ObjectMap
    let output = number(usage,"output_tokens")
    let declared = usage["cache_creation_input_tokens"]
    let short = extra?["cache-5m"], long = extra?["cache-1h"]
    let split = short.flatMap { a in long.map { a + $0 } }
    let written = provided(declared) ? reportedCount(declared) : reportedCount(split)
    var counts = Counts(fresh:number(usage,"input_tokens") + (written ?? 0),
                        cached:number(usage,"cache_read_input_tokens"),output:output,write:written,
                        reasoning:subset(details?["thinking_tokens"],of:output),telemetry:extra)
      .notingCache(usage["cache_read_input_tokens"],input:usage["input_tokens"])
    if (provided(declared) && written == nil) ||
       (provided(usage["cache_creation"]) && creation == nil) ||
       (provided(creation?["ephemeral_5m_input_tokens"]) && short == nil) ||
       (provided(creation?["ephemeral_1h_input_tokens"]) && long == nil) ||
       (short ?? 0) + (long ?? 0) > (written ?? 0) || (split != nil && split != written) {
      counts.telemetry?["cache-5m"] = nil
      counts.telemetry?["cache-1h"] = nil
      counts.markInvalidWrite()
    }
    return counts
  }

  // OpenAI's two TTL buckets are disjoint subsets of the prompt. Keep
  // writes inside fresh input, then let pricing partition that input once.
  private func cacheWrites(_ usage:ObjectMap, details:ObjectMap?, alias:ObjectMap? = nil, counts:inout Counts) {
    let writes = matchingCounter(details?["cache_write_tokens"],alias?["cache_write_tokens"])
    let raw = matchingCounter(usage["cache_write_input_tokens"],writes)
    let first = details?["cache_write_tokens_details"], second = alias?["cache_write_tokens_details"]
    guard raw != nil || provided(first) || provided(second) else { return }
    let a = first as? ObjectMap, b = second as? ObjectMap
    let short = reportedCount(matchingCounter(a?["ttl_30m_tokens"],b?["ttl_30m_tokens"]))
    let long = reportedCount(matchingCounter(a?["ttl_12h_tokens"],b?["ttl_12h_tokens"]))
    let split = short.flatMap { a in long.map { a + $0 } }
    counts.write = subset(raw ?? split,of:counts.fresh)
    if provided(first) || provided(second) {
      guard !provided(first) || a != nil, !provided(second) || b != nil,
            let short, let long, let split, split == counts.write else {
        counts.markInvalidWrite()
        return
      }
      var extra = counts.telemetry ?? [:]
      extra["cache-30m"] = short
      extra["cache-12h"] = long
      counts.telemetry = extra
    } else if counts.write == nil, raw != nil, !(raw is NSNull) {
      counts.markInvalidWrite()
    }
  }

  // Bedrock can report a write total, an array partitioned by retention
  // duration, or both. One full breakdown is sufficient. Inconsistent detail
  // cannot justify pricing all writes at the shorter tariff.
  private static func bedrock(_ usage:ObjectMap) -> Counts? {
    guard let input = reportedCount(usage["inputTokens"]),
          let output = reportedCount(usage["outputTokens"]),
          let total = reportedCount(usage["totalTokens"]) else { return nil }
    let readField = usage["cacheReadInputTokens"], writeField = usage["cacheWriteInputTokens"]
    let read = reportedCount(readField) ?? 0
    guard !provided(readField) || reportedCount(readField) != nil else { return nil }
    let declared = reportedCount(writeField)
    var invalid = provided(writeField) && declared == nil
    var split:[String:Int]?
    if provided(usage["cacheDetails"]) {
      if let rows = usage["cacheDetails"] as? [ObjectMap], rows.count <= 2 {
        var amounts = [String:Int]()
        for row in rows {
          guard let ttl = row["ttl"] as? String, ttl == "1h" || ttl == "5m", amounts[ttl] == nil,
                let value = reportedCount(row["inputTokens"]) else { invalid = true; break }
          amounts[ttl] = value
        }
        if !invalid {
          split = ["cache-5m":amounts["5m"] ?? 0,"cache-1h":amounts["1h"] ?? 0]
        }
      } else { invalid = true }
    }
    let detailed = split?.values.reduce(0,+)
    if let declared, let detailed, declared != detailed { invalid = true }
    let write = declared ?? detailed
    // Exporters differ on whether input already includes cache reads and
    // writes. The independent total must agree with one complete partition.
    guard total == input + output + read + (write ?? 0) || total == input + output,
          total >= output + read + (write ?? 0) else { return nil }
    var counts = Counts(fresh:total-output-read,cached:read,output:output,write:write,
                        telemetry:invalid ? nil : split).notingCache(readField,input:usage["inputTokens"])
    if invalid { counts.markInvalidWrite() }
    return counts
  }
  // Stable local fingerprints for deduplication only. Do not persist tool arguments or raw IDs.
  static func fingerprint<S: Sequence>(_ bytes:S) -> Int where S.Element == UInt8 {
    Int(truncatingIfNeeded:bytes.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 })
  }
  private var checkedHeader = Set<String>()
  var checkpoints = [String:Int]()
  var offsets = [String: UInt64]()
  let assistant = Data("\"assistant\"".utf8)
  private static let boundaries = ExecutionTurn.Boundary.names.keys.map { Data("\"\($0)\"".utf8) }
  private static let tags = ["session_meta","turn_context","token_usage_record","token_count"].map {
    Data("\"\($0)\"".utf8)
  } + boundaries

  // The type can follow a long final-message field. Check both ends before
  // deserializing a large record, including in bounded startup recovery.
  private static func containsTag(_ tags:[Data], in data:Data, range:Range<Int>) -> Bool {
    let prefix = range.prefix(4096)
    if tags.contains(where:{ data.range(of:$0,in:prefix) != nil }) { return true }
    return range.count > 4096 && tags.contains(where:{ data.range(of:$0,in:range.suffix(4096)) != nil })
  }
  init(_ history: History) { h = history }
  // Session metadata is usually the first line. Recover only the folder label
  // when resuming an indexed file, without reading the full conversation again.
  func folderLabel(_ row:ObjectMap, _ session:String) {
    guard let type = row["type"] as? String, ["session_meta","turn_context"].contains(type),
      let payload = row["payload"] as? ObjectMap, let cwd = payload["cwd"] as? String,
      cwd.utf8.count <= 4096, !cwd.contains("://"),
      let part = cwd.split(whereSeparator:{ $0 == "/" || $0 == "\\" }).last,
      part != ".", part != "..", !part.hasSuffix(":"),
      !part.unicodeScalars.contains(where:{ CharacterSet.controlCharacters.contains($0) }) else { return }
    h.name(session,String(part))
  }
  // A split oversized record must be discarded through its newline. Without
  // this marker a JSON-looking suffix could be counted as another event.
  var discarding = Set<String>()
  // The archive needs observations in source order, even when the live
  // quota display has already seen a newer reading from another file. Only
  // attached importers stage them. A Codex record supplies at most two rows.
  var captureQuotas = false
  private(set) var stagedQuotas = [Sample]()
  var quotaBatchFull:Bool { stagedQuotas.count >= 2047 }
  struct Progress {
    let start: UInt64
    let length: UInt64
    var skipped = 0
  }
  func resumeResponse(_ file:URL, _ profile:Int, from archive:Archive) throws {
    guard sources[profile].kind == 0, offsets[file.path,default:0] > 0, checkpoints[file.path] != nil else { return }
    let id = sessionID(file,0), key = keys[profile] + "-" + id
    if latestResponse[key] == nil { latestResponse[key] = try archive.openResponse(profile,id) }
  }
  func read(_ url: URL, _ claude: Bool, profile: Int? = nil) {
    _ = readProgress(url, claude, profile:profile)
  }
  func readProgress(_ url: URL, _ claude: Bool, profile: Int? = nil, recoverHeader:Bool = true) -> Progress? {
    let index = profile ?? (claude ? 1 : 0)
    let kind = sources[index].kind
    let path = url.path
    let s = keys[index] + "-" + sessionID(url, kind)
    let titled = claude && !url.pathComponents.contains("subagents")
    let childID = claude && !titled ? String(url.deletingPathExtension().lastPathComponent.suffix(10)) : nil
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    var offset = offsets[path] ?? 0
    guard let length = try? handle.seekToEnd() else { return nil }
    func checkpoint(_ cursor:UInt64) -> Int? {
      let count = min(cursor,512)
      guard count>0, (try? handle.seek(toOffset:cursor-count)) != nil,
        let bytes = try? handle.read(upToCount:Int(count)), bytes.count == Int(count) else { return nil }
      return Self.fingerprint(bytes)
    }
    if offset > length || (checkpoints[path] != nil && checkpoint(offset) != checkpoints[path]) {
      offset = 0
      offsets[path] = 0
      checkpoints[path] = nil
    }
    defer { checkpoints[path] = checkpoint(offsets[path] ?? 0) }
    var progress = Progress(start:offset,length:length)
    if offset == 0 { discarding.remove(path); latestResponse[s] = nil }
    if recoverHeader, kind == 0, offset > 0, h.names[s] == nil, !checkedHeader.contains(path) {
      checkedHeader.insert(path)
      if (try? handle.seek(toOffset:0)) != nil, let head = try? handle.read(upToCount:262144),
         let end = head.firstIndex(of:10),
         let row = try? JSONSerialization.jsonObject(with:head.prefix(upTo:end)) as? ObjectMap {
        folderLabel(row,s)
      }
    }
    guard length != offset else { return progress }
    let stop = min(length, offset + 4 * 1024 * 1024)
    guard (try? handle.seek(toOffset:offset)) != nil else { return nil }
    var pending = Data()
    var searched = 0  // Leading bytes of pending known to hold no newline.
    var skipping = discarding.contains(path)
    while offset < length {
      guard let chunk = try? handle.read(upToCount: Int(min(length - offset, 524288))), !chunk.isEmpty
      else { return nil }
      pending.append(chunk)
      offset += UInt64(chunk.count)
      var consumed = 0, quotaBoundary = false
      pending.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
        guard let base = raw.baseAddress else { return }
        var start = 0
        var from = searched
        while from < raw.count, let nl = memchr(base + from, 10, raw.count - from) {
          if quotaBatchFull { quotaBoundary = true; break }
          let end = UnsafeRawPointer(nl) - base
          defer {
            start = end + 1
            from = start
          }
          if skipping { skipping = false; discarding.remove(path); continue }
          if end - start > 16 * 1024 * 1024 { progress.skipped += 1; continue }
          if end - start < 10 { continue }
          let line = Data(
            bytesNoCopy: UnsafeMutableRawPointer(mutating: base + start), count: end - start,
            deallocator: .none)
          if kind >= 4 {
            if kind >= 5 || line.range(of: Data("turn_completed".utf8)) != nil {
              autoreleasepool { other(line, s, index) }
            }
            continue
          }
          if claude {
            let at = base + start
            // A leading type key identifies the record without searching the whole line.
            if line.count > 24 && memcmp(at, "{\"type\":\"", 9) == 0
              && memcmp(at + 9, "assistant\"", 10) != 0
            {
              if titled && memcmp(at + 9, "custom-title\"", 13) == 0 {
                autoreleasepool { rename(line, s) }
              }
              continue
            }
            if titled && line.range(of: Data("\"custom-title\"".utf8), in:0..<min(384,line.count)) != nil {
              autoreleasepool { rename(line,s) }
            }
            if !holds(at, line.count, assistant) { continue }
          } else if !Self.containsTag(Self.tags,in:line,range:line.startIndex..<line.endIndex) {
            continue
          }
          autoreleasepool { parse(line, s, claude, profile: index, childID: childID) }
        }
        offsets[path] = offset - UInt64(raw.count - start)
        consumed = start
      }
      // Leave the cursor at the last completed line, including when the
      // unread portion of this buffer contains the physical end of file.
      if quotaBoundary { more.insert(path); break }
      if consumed > 0 {
        pending = Data(pending.dropFirst(consumed))
        if offset >= stop { break }
      }
      if skipping || pending.count > 16 * 1024 * 1024 {
        if !skipping { progress.skipped += 1 }
        skipping = true
        discarding.insert(path)
        pending.removeAll()
        offsets[path] = offset
        if offset >= stop { break }
      }
      searched = pending.count
    }
    if offset < length { more.insert(path) }
    return progress
  }
  // Recover a turn boundary independently from token cursors. Only inspect complete
  // event lines in a bounded tail. Never replay usage or infer a turn from a token.
  func recoverTurn(_ file:URL, _ profile:Int, budget:inout Int) {
    guard budget > 0, sources[profile].kind == 0,
          let info = try? file.resourceValues(forKeys:[.isSymbolicLinkKey,.isRegularFileKey]),
          info.isRegularFile == true, info.isSymbolicLink == false,
          let handle = try? FileHandle(forReadingFrom:file) else { return }
    defer { try? handle.close() }
    let key = keys[profile] + "-" + sessionID(file,0)
    guard let size = try? handle.seekToEnd() else { return }
    let count = min(budget,8*1024*1024,Int(clamping:size))
    guard count > 0 else { return }
    budget -= count
    let start = size - UInt64(count)
    guard (try? handle.seek(toOffset:start)) != nil,
          let data = try? handle.read(upToCount:count) else { return }
    var end = data.lastIndex(of:10) ?? 0
    while end > 0 {
      let separator = data[..<end].lastIndex(of:10)
      if separator == nil && start != 0 { break }
      let offset = (separator ?? -1)+1
      if Self.containsTag(Self.boundaries,in:data,range:offset..<end),
         let row = try? JSONSerialization.jsonObject(with:Data(data[offset..<end])) as? ObjectMap,
         row["type"] as? String == "event_msg", let payload = row["payload"] as? ObjectMap,
         let marker = ExecutionTurn.Boundary(payload["type"] as? String),
         let stamp = row["timestamp"] as? String, let event = parseTime(stamp), event <= h.now+5 {
        let last = max(event,h.lastSeen[key]?.last ?? 0)
        guard last >= h.now-900 else { return }
        let turn = ExecutionTurn.key(payload["turn_id"] as? String)
        if marker == .started && !ExecutionTurn.canRefresh(turn,from:event,with:h.lastSeen[key]?.turnKey,at:last) {
          return
        }
        h.turn(key,profile,last,marker == .started,archivedKey:turn)
        if marker == .started, h.lastSeen[key]?.running == true, h.lastSeen[key]?.turnKey == turn {
          h.lastSeen[key]?.busySince = event
        }
        return
      }
      end = separator ?? 0
    }
  }
  var more = Set<String>()
  func rename(_ line: Data, _ s: String) {
    guard let obj = try? JSONSerialization.jsonObject(with: line) as? ObjectMap,
      obj["type"] as? String == "custom-title", let title = obj["customTitle"] as? String
    else { return }
    h.name(s, title)
  }
  func parse(_ line: Data, _ s: String, _ claude: Bool, profile: Int? = nil, childID: String? = nil) {
    let index = profile ?? (claude ? 1 : 0)
    guard let obj = try? JSONSerialization.jsonObject(with: line) as? ObjectMap else { return }
    let type = obj["type"] as? String
    if !claude && (type == "session_meta" || type == "turn_context") {
      folderLabel(obj,s)
      return
    }
    guard let ts = obj["timestamp"] as? String, let t = parseTime(ts)
    else { return }
    if claude {
      guard obj["type"] as? String == "assistant", let m = obj["message"] as? ObjectMap,
        let usage = m["usage"] as? ObjectMap, let id = m["id"] as? String
      else { return }
      if let childID { h.child(s,childID,t,m["model"] as? String ?? "Claude") }
      var counts = anthropic(usage)
      enrich(m,&counts,fragments:true)
      if let content = m["content"] as? [ObjectMap], !id.isEmpty, t <= h.now+120, t>0 {
        var calls = Set<Int>(), anonymous = 0
        for item in content where Self.invocation(item) {
          if let key = item["id"] as? String, !key.isEmpty { calls.insert(Self.fingerprint(key.utf8)) }
          else { anonymous += 1 }
        }
        var fields = counts.telemetry ?? [:]
        fields["tool-calls"] = calls.count + anonymous
        counts.telemetry = fields
        if !calls.isEmpty { h.toolCalls.append((index,id,calls)) }
      }
      if let childID, !childID.isEmpty, !id.isEmpty, counts.total > 0, t > 0, t <= h.now+120,
         childID.range(of:#"\A[A-Za-z0-9_-]+\z"#,options:.regularExpression) != nil {
        h.helperLinks.append((index,id,s,childID))
      }
      h.record(id,index,m["model"] as? String ?? "Claude",s,t,counts)
    } else if let p = obj["payload"] as? ObjectMap {
      let event = p["type"] as? String
      let turnKey = ExecutionTurn.key(p["turn_id"] as? String)
      if type == "token_usage_record" || (type == "event_msg" && event == "token_usage_record") {
        guard let u = p["usage"] as? ObjectMap else { return }
        let id = p["response_id"] as? String ?? s + ts
        guard !id.isEmpty, !id.utf8.contains(0) else { return }
        let input = number(u,"input_tokens"), output = number(u,"output_tokens")
        let details = u["input_tokens_details"] as? ObjectMap
        let cachedValue = matchingCounter(u["cached_input_tokens"],details?["cached_tokens"])
        let cached = subset(cachedValue,of:input) ?? 0
        let thoughts = matchingCounter(u["reasoning_output_tokens"],
                                       (u["output_tokens_details"] as? ObjectMap)?["reasoning_tokens"])
        var counts = Counts(fresh:input-cached,cached:cached,output:output,reasoning:subset(thoughts,of:output))
          .notingCache(cachedValue,input:u["input_tokens"])
        cacheWrites(u,details:details,counts:&counts)
        let before = h.pending.count
        h.record(id,index,p["model"] as? String ?? "Codex",s,t,counts,turnKey:turnKey)
        // Duplicates, rejected timestamps and empty records must not steal the
        // timing of the turn's last actual response.
        if let turnKey, h.pending.count > before { latestResponse[s] = (turnKey,id) }
      } else if event == "token_count", type == "event_msg" || type == nil {
        // info may repeat both thread totals and the last request. Neither is
        // an independent response. Quota and context observations still apply.
        if let info = p["info"] as? ObjectMap, let size = reportedCount(info["model_context_window"]),
           size > 0, t >= (h.lastSeen[s]?.last ?? 0), t <= h.now+5 {
          h.lastSeen[s]?.contextCapacity = size
        }
        guard let q = p["rate_limits"] as? ObjectMap else { return }
        for reading in PlanParser.codexWindows(q,account:false,index:index,at:t) {
          if captureQuotas && t <= h.now + 90 && QuotaPolicy.valid(reading) { stagedQuotas.append(reading) }
          h.observe(reading)
        }
      } else if type == "event_msg", let marker = ExecutionTurn.Boundary(event), t > 0, t <= h.now+120 {
        let began = marker == .started
        h.turns.append(ExecutionTurn(source:index,session:s,key:turnKey ?? ExecutionTurn.sessionMarker(at:t),
                                     started:began ? t : nil,ended:began ? nil : t,aborted:marker == .aborted))
        if !began, let match = latestResponse[s], match.turn == turnKey {
          latestResponse.removeValue(forKey:s)
          if marker == .completed,
             let timing = fields([("turn-ms",p["duration_ms"]),("ttft-ms",p["time_to_first_token_ms"])]) {
            h.timings.append((index,match.id,timing))
          }
        }
        h.turn(s,index,t,began,archivedKey:turnKey)
      }
    }
  }
}

extension LogReader {
  func other(_ line: Data, _ s: String, _ index: Int) {
    guard let json = try? JSONSerialization.jsonObject(with: line) as? ObjectMap else { return }
    let wrapped = (json["type"] as? String).map { $0.hasPrefix("response.") || $0 == "chat.end" } ?? false
    if sources[index].kind == 6 || (sources[index].kind == 5 && (wrapped || json["usage"] != nil ||
      json["usageMetadata"] != nil || json["stats"] != nil || json["eval_count"] != nil ||
      json["timings"] != nil || json["agentmeter"] != nil)) {
      local(json, index)
      return
    }
    if sources[index].kind == 4 {
      guard let params = json["params"] as? ObjectMap, let update = params["update"] as? ObjectMap,
        update["sessionUpdate"] as? String == "turn_completed",
        let usage = update["usage"] as? ObjectMap,
        let at = json["timestamp"] as? Int
      else { return }
      let meta = params["_meta"] as? ObjectMap
      let id = String(describing: meta?["eventId"] ?? at)
      let models = usage["modelUsage"] as? [String: ObjectMap] ?? [:]
      for (model, u) in models.isEmpty ? ["Grok": usage] : models {
        let input = number(u, "inputTokens")
        let cached = subset(u["cachedReadTokens"],of:input) ?? 0
        let output = number(u,"outputTokens")
        var counts = Counts(fresh:input-cached,cached:cached,output:output,
                            write:subset(u["cacheCreationTokens"],of:input-cached),
                            reasoning:subset(u["reasoningTokens"],of:output))
          .notingCache(u["cachedReadTokens"],input:u["inputTokens"])
        if let raw = u["cacheCreationTokens"], !(raw is NSNull), counts.write == nil {
          counts.markInvalidWrite()
        }
        h.record(s + id + model,index,model,s,at > 10_000_000_000 ? at / 1000 : at,counts)
      }
    } else {
      guard let id = json["id"] as? String, !id.isEmpty, let t = json["timestamp"] as? String,
        let when = parseTime(t),
        let model = json["model"] as? String,
        model.range(of: "^[a-zA-Z0-9./ _:-]{1,100}$", options: .regularExpression) != nil
      else { return }
      let session = (json["session"] as? String).flatMap { v in
        v.range(of: "^[a-zA-Z0-9_-]+$", options: .regularExpression) == nil
          ? nil : String(v.suffix(10))
      }
      let input = number(json, "input")
      let cache = number(json, "cached")
      let out = number(json, "output")
      guard max(input, cache, out) <= 1_000_000_000 else { return }
      h.record(
        id, index, model, keys[index] + "-" + (session ?? "local"), when,
        Counts(fresh: input, cached: cache, output: out).notingCache(json["cached"], input: json["input"]))
    }
  }
}

extension LogReader {
  // Dedicated local usage folders only. Never save response text or prompt fields.
  func local(_ original: ObjectMap, _ index: Int) {
    let dedicated = sources[index].kind == 6
    guard let json = LabResponse.terminal(original) else { return }
    var lab = dedicated ? LabEvidence.parse(json) : nil
    let model = (json["model"] ?? json["modelVersion"] ?? json["model_instance_id"]) as? String ?? ""
    guard (model.isEmpty && lab != nil && lab?.kind != .request) ||
      model.range(of: #"\A[a-zA-Z0-9./ _:@+-]{1,120}\z"#, options:.regularExpression) != nil else { return }
    let iso = (json["timestamp"] ?? json["created_at"] ?? json["createTime"]) as? String
    let isoTime = iso.flatMap(parseTime)
    func unixTime(_ raw: Any?) -> Int? {
      guard let value = raw as? NSNumber, !isBoolean(value) else { return nil }
      return raw as? Int
    }
    guard let when = isoTime ?? unixTime(json["created"]) ?? unixTime(json["created_at"]) ??
      (dedicated ? unixTime(json["timestamp"]) : nil) else { return }
    let ollama = json["eval_count"] != nil
    let rawID = json["id"] ?? json["responseId"] ?? json["response_id"]
    // A generated key needs a real timestamp. Never collapse every invalid
    // response from the same model onto a single model-name placeholder.
    let fallback = ollama && isoTime != nil ? model + "@" + (iso ?? "") : ""
    let identifier = rawID as? String ?? fallback
    guard !identifier.isEmpty, identifier.utf8.count <= 256, !identifier.utf8.contains(0),
          when > 0, when <= h.now + 120 else { return }
    // An explicit restart or failed request remains useful even without a token
    // record. Never synthesize a billable request or a zero-token completion.
    var withUsage = false
    defer {
      if !withUsage, let lab, lab.kind != .request {
        h.labEvents.append(LabEvent(source:index,id:identifier,time:when,model:model,evidence:lab))
      }
    }
    if lab?.kind == .restart || model.isEmpty { return }
    let valid = reportedCount
    var counts = Counts()
    if ollama {
      guard let done = json["done"] as? NSNumber, isBoolean(done), done.boolValue,
            let input = valid(json["prompt_eval_count"]), let out = valid(json["eval_count"]),
            let cached = valid(json["prompt_eval_cached_count"] ?? 0), cached <= input else { return }
      var extra = [String:Int]()
      for (name,key) in [("load-ms","load_duration"),("eval-ms","eval_duration"),("prefill-ms","prompt_eval_duration"),("total-ms","total_duration")] {
        if let ns = json[key] as? Int, (0...86_400_000_000_000).contains(ns),
           let n = json[key] as? NSNumber, !isBoolean(n) {
          extra[name] = Int(durationMilliseconds(Int64(ns)))
        }
      }
      if extra["prefill-ms"] != nil { extra["prefill-count"]=input-cached }
      counts = Counts(fresh:input-cached,cached:cached,output:out,telemetry:extra.isEmpty ? nil : extra)
        .notingCache(json["prompt_eval_cached_count"], input: input)
    } else if let stats=json["stats"] as? ObjectMap, json["model_instance_id"] is String {
      guard let input=valid(stats["input_tokens"]),let output=valid(stats["total_output_tokens"]) else { return }
      let thinking=valid(stats["reasoning_output_tokens"])
      guard (thinking ?? 0)<=output else { return }
      let extra = LabResponse.studioTiming(stats,legacy:false,rateLimit:dedicated ? 1_000_000 : 86_400)
      counts=Counts(fresh:input,output:output,reasoning:thinking,telemetry:extra)
    } else if lab?.runtime == "llama.cpp", json["usage"] == nil,
              json["tokens_evaluated"] != nil || json["tokens_predicted"] != nil {
      // Native /completion reports all prompt tokens, including reads.
      // tokens_cached describes the resulting context, not the cache hit.
      guard let stop = json["stop"] as? NSNumber, isBoolean(stop), stop.boolValue,
            let input = valid(json["tokens_evaluated"]), let output = valid(json["tokens_predicted"])
      else { return }
      counts = Counts(fresh:input,output:output)
    } else if let u = json["usageMetadata"] as? ObjectMap {
      // GenerateContent defines total = prompt + tool prompts + candidates
      // + thoughts. Cached content is already part of promptTokenCount.
      guard let input = valid(u["promptTokenCount"]) else { return }
      let reads = subset(u["cachedContentTokenCount"],of:input) ?? 0
      let thoughts = valid(u["thoughtsTokenCount"]), tools = valid(u["toolUsePromptTokenCount"])
      let stated = valid(u["totalTokenCount"])
      let accounted = input + (tools ?? 0) + (thoughts ?? 0)
      // A prompt-only terminal response can omit the zero candidate field.
      guard let output = valid(u["candidatesTokenCount"]) ??
              (u["candidatesTokenCount"] == nil && stated == accounted ? 0:nil),
            stated == nil || stated == accounted + output else { return }
      var extra = ["tool-prompt-included":1]
      extra["tool-prompt"] = tools
      counts = Counts(fresh:input-reads+(tools ?? 0),cached:reads,output:output+(thoughts ?? 0),
                      reasoning:thoughts,telemetry:extra)
        .notingCache(u["cachedContentTokenCount"], input: input)
    } else if let u=json["usage"] as? ObjectMap, let tokens=u["tokens"] as? ObjectMap {
      // Cohere reports measured tokens separately from billed units.
      guard let input=valid(tokens["input_tokens"]), let output=valid(tokens["output_tokens"]) else { return }
      counts=Counts(fresh:input,output:output)
    } else if let u=json["usage"] as? ObjectMap, u["inputTokens"] != nil {
      guard let measured = Self.bedrock(u) else { return }
      counts = measured
    } else if let usage = json["usage"] as? ObjectMap {
      guard let input = valid(matchingCounter(usage["prompt_tokens"],usage["input_tokens"])),
            let out = valid(matchingCounter(usage["completion_tokens"],usage["output_tokens"])) else { return }
      if provided(usage["input_tokens"]) && (provided(usage["cache_creation_input_tokens"]) ||
        provided(usage["cache_creation"]) || provided(usage["cache_read_input_tokens"]) || provided(usage["server_tool_use"])) {
        counts = anthropic(usage)
      } else {
        let promptDetails = usage["prompt_tokens_details"] as? ObjectMap
        let inputDetails = usage["input_tokens_details"] as? ObjectMap
        let details = promptDetails ?? inputDetails
        let nested = matchingCounter(promptDetails?["cached_tokens"],inputDetails?["cached_tokens"])
        let direct = matchingCounter(usage["cached_input_tokens"],usage["cached_tokens"])
        var rawCache = matchingCounter(nested,matchingCounter(usage["prompt_cache_hit_tokens"],direct))
        // DeepSeek's hit and miss counters partition the inclusive prompt.
        if let misses = usage["prompt_cache_miss_tokens"], !(misses is NSNull),
           let hits = reportedCount(rawCache), reportedCount(misses) != input-hits {
          rawCache = conflictingCounter
        }
        let cached = subset(rawCache,of:input) ?? 0
        let completionDetails = usage["completion_tokens_details"] as? ObjectMap
        let outputDetails = usage["output_tokens_details"] as? ObjectMap
        let detailsOut = completionDetails ?? outputDetails
        let extra = fields([("audio-input",details?["audio_tokens"]),("audio-output",detailsOut?["audio_tokens"]),
                            ("accepted-prediction",detailsOut?["accepted_prediction_tokens"]),
                            ("rejected-prediction",detailsOut?["rejected_prediction_tokens"])])
        // Grok Chat can report final text and reasoning separately. Require
        // independent reconciliation before adding reasoning to the output.
        // Responses and ordinary OpenAI completions already include it.
        let reasoning = matchingCounter(completionDetails?["reasoning_tokens"],outputDetails?["reasoning_tokens"])
        let thoughts = valid(matchingCounter(usage["reasoning_output_tokens"],reasoning))
        var output = out
        if let thoughts, thoughts > 0, usage["completion_tokens"] != nil,
           valid(usage["total_tokens"]) == input + out + thoughts,
           model.lowercased().split(separator:"/").last?.hasPrefix("grok-") == true {
          output += thoughts
        }
        counts = Counts(fresh:input-cached,cached:cached,output:output,
                        reasoning:thoughts.flatMap { $0 <= output ? $0:nil },telemetry:extra)
          .notingCache(rawCache, input: input)
        cacheWrites(usage,details:inputDetails,alias:promptDetails,counts:&counts)
      }
    } else {
      guard let input = valid(json["input"]),let out = valid(json["output"]) else { return }
      counts = Counts(fresh:input,cached:valid(json["cached"]) ?? 0,output:out)
        .notingCache(json["cached"], input: input)
    }
    if lab?.runtime == "lmstudio", LabResponse.lmStudioLegacy(json), let stats = json["stats"] as? ObjectMap {
      var extra = counts.telemetry ?? [:]
      extra.merge(LabResponse.studioTiming(stats,legacy:true)) { old,_ in old }
      counts.telemetry = extra
    }
    if let t=json["timings"] as? ObjectMap, !ollama, lab == nil || lab?.runtime == "llama.cpp" {
      func ms(_ key:String) -> Int? {
        guard let n=t[key] as? NSNumber, !isBoolean(n),
          (0...86400000).contains(n.doubleValue) else { return nil }
        return Int(n.doubleValue.rounded())
      }
      var extra=counts.telemetry ?? [:]
      let predicted = valid(t["predicted_n"])
      if predicted == counts.output, let duration=ms("predicted_ms") {
        extra["eval-ms"]=duration
      }
      let fallbackRead = counts.cacheObserved ? counts.cached : 0
      let read = valid(t["cache_n"] ?? fallbackRead)
      let processed = valid(t["prompt_n"])
      let total = counts.fresh + counts.cached
      let duration = ms("prompt_ms")
      let invalidCache = extra["cache-observed"] == 0
      if dedicated {
        if invalidCache { extra["timing-conflict"] = 1 }
        if let predicted, predicted != counts.output { extra["timing-conflict"] = 1 }
        if let read, counts.cacheObserved && counts.cached != read { extra["timing-conflict"] = 1 }
        if let processed, let read, processed + read != total,
           t["cache_n"] != nil || counts.cacheObserved || processed > total {
          extra["timing-conflict"] = 1
        }
      }
      if !invalidCache, let n = processed, let read, n+read == total,
         (counts.cached==read || !counts.cacheObserved), counts.write==nil {
        // A missing timer cannot erase a separately reported cache count.
        counts.cached = read
        counts.fresh = n
        if t["cache_n"] != nil { extra["cache-observed"] = 1 }
        if let duration {
          extra["prefill-count"] = n
          extra["prefill-ms"] = duration
        }
      }
      if !extra.isEmpty { counts.telemetry=extra }
    }
    enrich(json,&counts)
    if dedicated {
      // Optional exporter times can be fractional milliseconds. Keep
      // provider-specific values when both the envelope and runtime report.
      var fields = counts.telemetry ?? [:]
      for (source,destination) in [("time_to_first_token_ms","ttft-ms"),("duration_ms","total-ms")] {
        if fields[destination] == nil, let n = json[source] as? NSNumber, !isBoolean(n),
           (0...86_400_000).contains(n.doubleValue) {
          fields[destination] = Int(n.doubleValue.rounded())
          LabEvidence.keepDuration(String(destination.dropLast(3)),milliseconds:n,in:&fields)
        }
      }
      counts.telemetry = fields.isEmpty ? nil : fields
    }
    if LabResponse.remote(json) {
      // Keep usage once for the source, excluding remote execution from
      // local rates and residency evidence. Never store the remote host.
      var fields = counts.telemetry ?? [:]
      for key in ["eval-ms","eval-nanos","prefill-ms","prefill-nanos","prefill-count",
                  "ttft-ms","ttft-nanos","load-ms","load-nanos","total-ms","total-nanos"] { fields[key] = nil }
      fields["remote-execution"] = 1
      counts.telemetry = fields
    }
    if lab?.kind == .request && counts.telemetry?["finish-code"] == 5 { lab?.kind = .failed }
    counts.lab = lab
    if let lab {
      lab.apply(to:&counts,native:json)
    } else if !dedicated, ollama || json["timings"] != nil,
              let timing = LabEvidence.parse(json), timing.runtime == "llama.cpp" || timing.runtime == "ollama" {
      // API folders can receive the same native timing fields. Preserve
      // precision without treating those responses as local lab activity.
      timing.apply(to:&counts,native:json)
    }
    withUsage = counts.total > 0
    let session = (json["session"] as? String).flatMap {
      $0.range(of:#"\A[A-Za-z0-9_-]+\z"#,options:.regularExpression) == nil ? nil : String($0.suffix(10))
    }
    h.record(identifier,index,model,keys[index]+"-"+(session ?? "local"),when,counts)
  }
}
