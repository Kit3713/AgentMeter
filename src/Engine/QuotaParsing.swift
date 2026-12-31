import Foundation
import AgentMeterCore
#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#elseif os(Windows)
import WinSDK
#endif

// Only counters cross the status-line boundary. Never retain the incoming payload.
enum ClaudeFeed {
  static var file: URL { support.appendingPathComponent("claude-limits.json") }
  static func path(_ index:Int) -> URL {
    index==1 ? file : support.appendingPathComponent("claude-limits-\(keys[index]).json")
  }
  static func readings(_ index:Int) -> [Sample] {
    guard sources.indices.contains(index),sources[index].kind==1,sources[index].enabled,
      let info = try? path(index).resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey]),
      info.isRegularFile == true, info.isSymbolicLink == false, (info.fileSize ?? Int.max) <= 8192,
      let bytes=try? Data(contentsOf:path(index)), bytes.count <= 8192,
      let rows=try? JSONDecoder().decode([Sample].self,from:bytes)
    else { return [] }
    return rows.compactMap { row in
      guard row.provider == 1, row.profileKey == nil || row.profileKey == keys[index] else { return nil }
      // Callbacks never establish a plan tier, regardless of extra fields in a file.
      return Sample(provider:index, minutes:row.minutes, used:row.used, reset:row.reset,
                    time:row.time, profileKey:keys[index])
    }
  }
  static var heartbeat: URL { support.appendingPathComponent("claude-status-time") }
  static func readInput(_ input: FileHandle) throws -> Data? {
    let maximum = 1_048_576
    var bytes = Data()
    while let chunk = try input.read(upToCount:min(65536,maximum + 1 - bytes.count)), !chunk.isEmpty {
      bytes.append(chunk)
      if bytes.count > maximum { return nil }
    }
    return bytes
  }

  /// Compare the account's configuration directory, not two spellings of
  /// its projects subfolder. A status callback can arrive before that
  /// subfolder exists. The same private lookup is used by the Qt adapter.
  static func profile(_ args:[String], config:String?) throws -> Int {
    let target:Int?
    if args.count == 2, args.first == "--account" {
      target = QuotaPolicy.index(args[1])
    } else if args.isEmpty {
      if let config {
        guard !config.isEmpty, !config.utf8.contains(0), (config as NSString).isAbsolutePath else {
          throw EngineFailure("Use an absolute Claude profile folder or statusline --account KEY.")
        }
        func identity(_ url:URL) -> String {
          // Windows callbacks can use a short (8.3) path and settings a
          // long one. Compare existing directories by volume and file ID.
          // For an offline directory require the same nonempty path.
          let path = url.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
          #if os(Windows)
          let handle = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, 0, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
                        nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
          }
          if let handle, handle != INVALID_HANDLE_VALUE {
            defer { CloseHandle(handle) }
            var id = BY_HANDLE_FILE_INFORMATION()
            if GetFileInformationByHandle(handle,&id),
               id.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0,
               id.nFileIndexHigh != 0 || id.nFileIndexLow != 0 {
              return "id:\(id.dwVolumeSerialNumber):\(id.nFileIndexHigh):\(id.nFileIndexLow)"
            }
          }
          return "path:" + path.replacingOccurrences(of:"\\",with:"/")
          #else
          return path
          #endif
        }
        let folder = identity(URL(fileURLWithPath:config,isDirectory:true))
        let matches = sources.indices.filter {
          sources[$0].kind == 1 && sources[$0].configRoot.map(identity) == folder
        }
        target = matches.count == 1 ? matches.first : nil
      } else {
        target = 1
      }
    } else { target = nil }
    guard let index = target, sources[index].kind == 1, sources[index].enabled else {
      throw EngineFailure("Unknown Claude profile. Use statusline --account KEY.")
    }
    return index
  }

  static func accept(_ args:[String], input:FileHandle, config:String?, now:Int) throws -> String? {
    let index = try profile(args,config:config)
    guard let data = try readInput(input), let rates = rateFields(data) else { return nil }
    let result = try accept(rates:rates, index:index, now:now)
    return result["summary"] as? String
  }

  /// Both status-line hosts use this entry point. A Qt caller supplies the
  /// previous receipt under its QLockFile and atomically commits the result.
  /// A native caller uses the original per-profile lock and array format.
  static func accept(rates:ObjectMap, index:Int, now:Int, legacy:ObjectMap? = nil) throws -> ObjectMap {
    guard QuotaPolicy.supported(index), sources[index].kind == 1 else {
      throw EngineFailure("Unknown Claude profile. Use statusline --account KEY.")
    }
    let rows = parseRates(rates,now:now)
    if rows.isEmpty {
      // A valid status callback can arrive without any quota readings. Keep
      // at most one heartbeat per five minutes, without extending a window.
      if index == 1 {
        let last = lastEmpty() ?? 0
        if last <= 0 || last > now || now - last >= 300 {
          try ensureSupport()
          try StateFile.replace(Data(String(now).utf8),to:heartbeat)
        }
      }
      return ["changed":false]
    }
    if let legacy {
      let previous = QuotaBridge.receiptSamples(legacy,provider:index,now:now)
      let update = mergeReceipt(previous, rows, index:index, now:now)
      var saved = QuotaBridge.windows(update.rows,now:now)
      // These are private receipts, not display rows. Keep a corrected reset
      // across updates to the other window until every older reading is stale.
      for row in update.rows where row.reset <= now {
        saved[QuotaBridge.key(index,row.minutes)] =
          ["usedPct":row.used, "observed":row.time, "reset":row.reset] as ObjectMap
      }
      saved["binding"] = QuotaBridge.binding(index)
      let summary = rows.map {
        $0.window + " " + $0.leftPct.formatted(.number.precision(.fractionLength(0...4))) + "% left"
      }.joined(separator:"   ")
      return ["changed":update.changed || legacy["binding"] == nil, "summary":summary, "receipt":saved]
    }
    try ensureSupport()
    try save(rows,now:now,index:index)
    let summary = rows.map { "\(keys[index]) \($0.window) \($0.remaining)% left" }.joined(separator:"  ")
    return ["summary":summary]
  }

  private static func rateFields(_ data: Data) -> ObjectMap? {
    guard data.count <= 1_048_576, let root = try? JSONSerialization.jsonObject(with:data) as? ObjectMap else { return nil }
    return root["rate_limits"] as? ObjectMap ?? [:]
  }
  static func parse(_ data: Data, now: Int) -> [Sample]? {
    rateFields(data).map { parseRates($0,now:now) }
  }
  static func parseRates(_ rates: ObjectMap, now: Int) -> [Sample] {
    var out = [Sample]()
    for (name, minutes) in [("five_hour",300),("seven_day",10080)] {
      guard let window = rates[name] as? [String:Any],
        let n = QuotaPolicy.number(window["used_percentage"]), (0...100).contains(n.doubleValue),
        let reset = QuotaPolicy.number(window["resets_at"]) as? Int,
        QuotaPolicy.validReset(reset,after:now) else { continue }
      out.append(Sample(provider:1,minutes:minutes,used:n.doubleValue,reset:reset,time:now))
    }
    return out
  }
  // A partial status update must never refresh the other window's timestamp.
  static func merged(_ previous: [Sample], _ incoming: [Sample], now: Int) -> [Sample] {
    var windows = [Int: Sample]()
    for value in previous + incoming where value.provider == 1 && QuotaPolicy.validReset(value.reset,after:value.time) &&
      am_quota_fresh(1,Int32(clamping:value.minutes),value.used,Int64(value.reset),Int64(value.time),Int64(now)) {
      if let old = windows[value.minutes], old.time > value.time { continue }
      windows[value.minutes] = value
    }
    return windows.values.sorted { $0.minutes < $1.minutes }
  }
  private static func mergeReceipt(_ previous:[Sample], _ incoming:[Sample], index:Int,
                                   now:Int) -> (rows:[Sample], changed:Bool) {
    var old = previous
    for i in old.indices { old[i].provider = 1 }
    var next = merged(old,incoming,now:now)
    for i in next.indices {
      next[i].provider = index
      next[i].profileKey = keys[index]
    }
    for row in previous where row.reset <= now && row.time > now - 1800 && QuotaPolicy.valid(row) &&
      !next.contains(where: { $0.minutes == row.minutes }) {
      next.append(row)
    }
    let unchanged = previous.count == next.count && previous.allSatisfy { a in
      next.contains { b in
        a.minutes == b.minutes && a.reset == b.reset && a.used == b.used &&
        b.time >= a.time && b.time - a.time < 60
      }
    }
    return (next,!unchanged)
  }
  static func save(_ incoming: [Sample], now: Int, index:Int=1) throws {
    let file=path(index)
    // Separate lock inode because atomic replacement changes the data inode.
    let lock = file.deletingPathExtension().appendingPathExtension("lock")
    #if os(Windows)
    let handle = lock.path.withCString(encodedAs: UTF16.self) {
      CreateFileW($0, DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_ALWAYS), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
    }
    guard let handle, handle != INVALID_HANDLE_VALUE else { throw CocoaError(.fileWriteUnknown) }
    defer { CloseHandle(handle) }
    #else
    let fd = open(lock.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
    defer { _ = close(fd) }
    guard lockf(fd, F_LOCK, 0) == 0 else { throw CocoaError(.fileWriteUnknown) }
    #endif
    let update = mergeReceipt(readings(index),incoming,index:index,now:now)
    guard update.changed else { return }
    // Preserve the legacy provider slot in each account's separate receipt.
    var next = update.rows
    for i in next.indices { next[i].provider = 1 }
    try StateFile.replace(JSONEncoder().encode(next),to:file)
  }
  static func lastEmpty() -> Int? {
    guard let info = try? heartbeat.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey]),
          info.isRegularFile == true, info.isSymbolicLink == false, (info.fileSize ?? Int.max) <= 20,
          let value = try? String(contentsOf:heartbeat,encoding:.utf8),
          let t = Int(value), t > 0 else { return nil }
    return t
  }
  static func status(_ m: Meter, now: Int) -> String {
    guard sources[1].enabled else { return "Claude Code is disabled in Sources." }
    let windows = m.limits.filter { $0.provider == 1 && $0.valid(now) }
    if m.noFiveHourCap(1,at:now) == "Ultra" { return "Claude Ultra · No 5-hour cap. The weekly limit still applies." }
    if windows.count >= 2 { return "Both Claude Code quota windows are fresh." }
    if let w = windows.first {
      return "Claude Code reports the \(w.minutes == 300 ? "5-hour" : "7-day") window only. The other window has no fresh data."
    }
    if let warning = m.problems.first(where: { $0.hasPrefix("Claude quota") }) { return warning }
    if let t = lastEmpty(), t <= now && now - t < 1800 {
      return "Claude Code ran the status line \(duration(now-t)) ago without a current 5-hour or 7-day quota. Token tracking is independent."
    }
    if m.limits.contains(where: { $0.provider == 1 }) {
      return "The last Claude Code quota expired. Waiting for a fresh status update."
    }
    let settings = home.appendingPathComponent(".claude/settings.json")
    guard let bytes = try? Data(contentsOf:settings),
          let obj = try? JSONSerialization.jsonObject(with:bytes) as? [String:Any],
          let line = obj["statusLine"] as? [String:Any], let cmd = line["command"] as? String,
          cmd.contains("agentmeter"), cmd.contains("statusline") else {
      return "No AgentMeter status line detected in personal Claude Code settings. See Settings → Connect subscription limits."
    }
    guard fm.isExecutableFile(atPath:home.appendingPathComponent(".local/bin/agentmeter").path) else {
      return "The AgentMeter CLI link is missing. Check Diagnostics."
    }
    return "No Claude quota received. Desktop can log tokens without running a terminal status line. Check Claude usage or let an eligible interactive Claude Code terminal session respond normally."
  }
}

// The CLI paints a terminal using cursor movement, including incremental updates.
// Keep a bounded character grid in memory. Never log or persist terminal output.
struct PlanScreen {
  var rows = Array(repeating:Array(repeating:Character(" "),count:140),count:48)
  var x = 0, y = 0
  // Everything printed so far. A long startup message pushes the plan name off the screen.
  var printed = ""
  mutating func render(_ data:Data) -> String {
    var state = 0, seq = ""
    for c in String(decoding:data,as:UTF8.self).unicodeScalars {
      if state == 3 {
        if c.value == 7 { state = 0 } else if c.value == 27 { state = 1 }
        continue
      }
      if c.value == 27 { state = 1; continue }
      if state == 1 {
        state = c == "[" ? 2 : c == "]" ? 3 : 0
        seq = ""
        continue
      }
      if state == 2 {
        if c.value < 64 { if seq.count < 32 { seq.unicodeScalars.append(c) }; continue }
        state = 0
        if c != "m" { printed += " " }
        let args = seq.split(separator:";").compactMap { Int($0) }
        let n = min(1000,max(1,args.first ?? 1))
        switch c {
        case "A": y -= n
        case "B": y += n
        case "C": x += n
        case "D": x -= n
        case "G": x = n-1
        case "H","f": y = n-1; x = args.count > 1 ? min(140,max(1,args[1]))-1 : 0
        case "J": if seq == "2" { rows = PlanScreen().rows }
        case "K": for i in (seq == "2" ? 0 : min(x,140))..<140 { rows[y][i] = " " }
        default: break
        }
        x = min(140,max(0,x)); y = min(47,max(0,y))
        continue
      }
      if c.value == 10 || c.value >= 32 { printed.unicodeScalars.append(c) }
      if c.value == 13 { x = 0 }
      else if c.value == 10 { y = min(47,y+1) }
      else if c.value >= 32 && x < 140 { rows[y][x] = Character(c); x += 1 }
    }
    return rows.map { String($0).trimmingCharacters(in:.whitespaces) }.joined(separator:"\n")
  }
}
enum PlanParser {
  static func codexTier(_ value:Any?) -> String? {
    switch (value as? String)?.lowercased() {
    case "promax": return "Pro Max"
    case "pro": return "Pro"
    case "prolite": return "Pro Lite"
    default: return nil
    }
  }
  static func codex(_ data:Data,now:Int) -> [Sample] {
    guard data.count <= 1_048_576, let root = try? JSONSerialization.jsonObject(with:data) as? ObjectMap,
          QuotaPolicy.number(root["id"]) as? Int == 2, let result = root["result"] as? ObjectMap else { return [] }
    let keyed = (result["rateLimitsByLimitId"] as? ObjectMap)?["codex"] as? ObjectMap
    guard let windows = keyed ?? result["rateLimits"] as? ObjectMap else { return [] }
    return codexWindows(windows, account:true, index:0, at:now)
  }

  /// Session logs use snake_case and the signed-in CLI uses camelCase. Both
  /// describe the same provider limits. Neither exposes them in token counts.
  static func codexWindows(_ plan:ObjectMap, account:Bool, index:Int, at:Int) -> [Sample] {
    // A signed-in check can target a secondary Codex profile even when the
    // default account is disabled. The adapter binds the result to its owner.
    guard sources.indices.contains(index), sources[index].kind == 0, account || sources[index].enabled,
          ["limit_id","limitId"].allSatisfy({ plan[$0] == nil || plan[$0] as? String == "codex" }) else {
      return []
    }
    return ["primary","secondary"].compactMap { key in
      guard let obj = plan[key] as? ObjectMap,
            let m = QuotaPolicy.number(obj[account ? "windowDurationMins" : "window_minutes"]) as? Int,
            QuotaPolicy.windows.contains(m),
            let pct = QuotaPolicy.number(obj[account ? "usedPercent" : "used_percent"]),
            pct.doubleValue >= 0,
            let reset = QuotaPolicy.number(obj[account ? "resetsAt" : "resets_at"]) as? Int,
            QuotaPolicy.validReset(reset,after:at) else { return nil }
      // Codex RateLimitWindow.used_percent can exceed 100. The account
      // server forwards it rounded to Int32. An overage leaves zero
      // allowance and must retire an older positive balance. Keep this
      // normalization at the provider boundary.
      // https://github.com/openai/codex/blob/main/codex-rs/protocol/src/protocol.rs#L2622-L2631
      // https://github.com/openai/codex/blob/main/codex-rs/app-server-protocol/src/protocol/v2/account.rs#L900-L914
      if account,pct.doubleValue > 100,Int32(exactly:pct.doubleValue) == nil { return nil }
      let used = min(100,pct.doubleValue)
      let only = m == 10080 && key == "primary" && plan["secondary"] is NSNull
      return Sample(provider:index, minutes:m, used:used, reset:reset, time:at,
                    feed:account ? "Codex account" : nil,
                    weeklyOnlyPlan:only ? codexTier(plan[account ? "planType" : "plan_type"]) : nil,
                    profileKey:keys[index])
    }
  }

  static func antigravity(_ text: String, now: Int) -> [Sample] {
    guard text.utf8.count <= 1_048_576 else { return [] }
    return text.split(whereSeparator: \.isNewline).compactMap { line in
      let parts = line.components(separatedBy:"\t")
      guard parts.count >= 4 else { return nil }
      let name = parts[0].lowercased(), label = parts[1].lowercased()
      let gemini = name.contains("gemini"), other = name.contains("claude") || name.contains("gpt")
      let words = label.split { !$0.isLetter && !$0.isNumber }
      let week = words.contains("weekly") || words.contains("week")
      let session = words.contains("5h") || zip(words,words.dropFirst()).contains {
        ($0.0 == "5" || $0.0 == "five") && ($0.1 == "hour" || $0.1 == "hours")
      }
      let i = gemini ? 2 : 3
      guard gemini != other, week != session, QuotaPolicy.supported(i),
            words.contains("remaining") != words.contains("used"), !parts[2].utf8.contains(0),
            let reset = parseTime(parts[3].trimmingCharacters(in:.whitespacesAndNewlines)),
            QuotaPolicy.validReset(reset,after:now) else {
        return nil
      }
      // The shared validator rejects counts and signs. Parse the accepted
      // decimal once instead of accumulating binary tenths digit by digit.
      guard am_usage_percentage(parts[2]) >= 0,
            let pct = Double(parts[2].trimmingCharacters(in:CharacterSet(charactersIn:" %"))),
            (0...100).contains(pct) else { return nil }
      let used = words.contains("remaining") ? QuotaPolicy.points(from:pct,to:100) : pct
      return Sample(provider:i, minutes:week ? 10080 : 300, used:used,
                    reset:reset, time:now, profileKey:keys[i])
    }
  }
  static func match(_ pattern:String,_ input:String) -> [String]? {
    guard let re = try? NSRegularExpression(pattern:pattern,options:.caseInsensitive),
          let m = re.firstMatch(in:input,range:NSRange(input.startIndex...,in:input)) else { return nil }
    return (1..<m.numberOfRanges).map { i in Range(m.range(at:i),in:input).map { String(input[$0]) } ?? "" }
  }
  static func reset(_ raw:String, minutes:Int, now:Int) -> Int? {
    var cal = Calendar(identifier:.gregorian)
    if let tz = match(#"\(([A-Za-z_]+/[A-Za-z_/+0-9-]+|UTC|GMT)\)"#,raw)?.first {
      guard let zone = TimeZone(identifier:tz) else { return nil }
      cal.timeZone = zone
    }
    let date = Date(timeIntervalSince1970:Double(now))
    // A reset in another calendar year includes the year in Claude Code's
    // /usage screen. Bind it explicitly so an expired date can't roll forward.
    guard let parts = match(#"resets?\s+(?:on\s+)?(?:(mon|tue|wed|thu|fri|sat|sun)[a-z]*,?\s+|([a-z]{3})[a-z]*\s+(\d{1,2})(?:,?\s+(\d{4}))?,?\s+)?(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)\b"#,raw),
      let hour = Int(parts[4]), (1...12).contains(hour), let minute = Int(parts[5].isEmpty ? "0" : parts[5]), minute < 60 else { return nil }
    var c = DateComponents()
    c.hour = hour % 12 + (parts[6].lowercased() == "pm" ? 12 : 0)
    c.minute = minute
    c.second = 0
    if !parts[0].isEmpty { c.weekday = ["sun","mon","tue","wed","thu","fri","sat"].firstIndex(of:parts[0].lowercased()).map { $0+1 } }
    if !parts[1].isEmpty {
      guard let month = ["jan","feb","mar","apr","may","jun","jul","aug","sep","oct","nov","dec"].firstIndex(of:parts[1].lowercased()) else { return nil }
      guard let day = Int(parts[2]), (1...31).contains(day) else { return nil }
      c.month = month+1
      c.day = day
      if !parts[3].isEmpty {
        let current = cal.component(.year,from:date)
        guard let stated = Int(parts[3]), stated == current || stated == current + 1 else { return nil }
        c.year = stated
      }
    }
    if minutes == 10080 && c.weekday == nil && c.month == nil { return nil }
    guard let next = cal.nextDate(after:date,matching:c,matchingPolicy:.strict),
      next.timeIntervalSince(date) <= Double(minutes*60+3600) else { return nil }
    return Int(next.timeIntervalSince1970)
  }
  static func claude(_ screen:String, printed:String = "", now:Int) -> [Sample] {
    var result = [Sample](), section = "", minutes = 0
    func finish() {
      guard minutes > 0, let parts = match(#"(?<![\d.\-])(\d{1,3}(?:\.\d+)?)\s*%\s*(used|left|remaining|consumed)\b"#,section),
        let pct = Double(parts[0]), pct <= 100, let reset = reset(section,minutes:minutes,now:now) else { return }
      let used = ["left","remaining"].contains(parts[1].lowercased()) ? QuotaPolicy.points(from:pct,to:100) : pct
      result.append(Sample(provider:1,minutes:minutes,used:used,reset:reset,time:now,feed:"Claude /usage"))
    }
    for line in screen.split(separator:"\n") {
      let original = line.trimmingCharacters(in:.whitespaces)
      let s = original.lowercased()
      if s.hasPrefix("current ") || s.hasPrefix("weekly") || s.hasPrefix("extra usage") || s.hasPrefix("usage credits") {
        finish()
        minutes = s.hasPrefix("current session") ? 300 :
          (s.hasPrefix("current week") || s.hasPrefix("weekly")) && s.contains("all models") ? 10080 : 0
        section = ""
      }
      if minutes > 0 { section += " " + original }
    }
    finish()
    // Never infer an unlimited plan from a missing percentage alone. Ultra
    // accounts with temporary caps still have a Current session section.
    let text = screen.lowercased()
    if result.count == 1, result[0].minutes == 10080,
       text.range(of:#"(?m)(?:^|·)[ \t]*claude[ \t]+ultra\b"#,options:.regularExpression) != nil
         || printed.range(of:#"·[ \t]*claude[ \t]+ultra\b"#,options:[.regularExpression,.caseInsensitive]) != nil,
       !text.contains("current session"),
       !text.contains("5-hour"), !text.contains("five-hour") {
      result[0].weeklyOnlyPlan = "Ultra"
    }
    return result
  }
}
