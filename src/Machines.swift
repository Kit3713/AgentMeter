import Foundation

/// A single host's aggregate readings. Intentionally no paths, process names, IDs or prompts.
struct MachineReport: Identifiable, Codable {
  var version = 1
  let id: String, platform: String, timestamp: Int, cores: Int
  let sampleSeconds: Double
  let systemCPUPercent: Double?, aiCPUPercent: Double?, runtimeCPUPercent: Double?
  let aiMemoryBytes: Int?, runtimeMemoryBytes: Int?, writeBytesPerSecond: Int?
  let linked: Int, measured: Int, runtimes: [String]
  var tokens: [TokenTotal]?, tokensSince: Int?, tokensPartial: Bool?
  static let suffix = ".agentmeter.json"
  static let preference = support.appendingPathComponent("reports-folder")
  static var folder: URL? {
    guard let s = try? String(contentsOf: preference, encoding: .utf8), s.hasPrefix("/") else { return nil }
    return URL(fileURLWithPath:s, isDirectory:true)
  }
  static func validName(_ name: String) -> Bool {
    name.range(of: #"\A[A-Za-z0-9][A-Za-z0-9_-]{0,31}\z"#,options:.regularExpression) != nil
  }
  init(name: String, platform: String, sample: Impact) {
    let l = sample.load
    id = name
    self.platform = platform
    timestamp = l.t
    cores = l.cores
    sampleSeconds = l.seconds
    systemCPUPercent = l.systemCPU
    aiCPUPercent = l.machineShare
    aiMemoryBytes = l.memory
    runtimeCPUPercent = l.share(cpuSum(sample.localRows))
    runtimeMemoryBytes = measuredSum(sample.localRows.map { $0.memory })
    writeBytesPerSecond = perSecond(l.written, l.seconds)
    linked = sample.rows.count
    measured = sample.rows.filter { $0.cpu != nil }.count
    runtimes = Set(sample.localRows.map { $0.provider }).sorted()
  }
  func fresh(_ now: Int) -> Bool { (now - 150...now + 10).contains(timestamp) }
  var valid: Bool {
    guard version == 1, Self.validName(id), ["macOS","Linux"].contains(platform),
      (1...65536).contains(cores), (1...4102444800).contains(timestamp),
      sampleSeconds.isFinite, sampleSeconds > 0, sampleSeconds <= 95,
      (0...10000000).contains(linked), (0...linked).contains(measured),
      runtimes.count <= 16, runtimes.allSatisfy(LocalEngine.isLocal)
    else { return false }
    if let tokens {
      guard tokens.count <= TokenTotal.names.count, tokens.allSatisfy({ $0.valid }),
        Set(tokens.map { $0.provider }).count == tokens.count,
        let tokensSince, (0...timestamp).contains(tokensSince), timestamp - tokensSince <= 90000 else { return false }
    }
    return [aiCPUPercent, runtimeCPUPercent, systemCPUPercent].compactMap { $0 }.allSatisfy { (0...101).contains($0) }
      && [aiMemoryBytes,runtimeMemoryBytes,writeBytesPerSecond].compactMap { $0 }.allSatisfy { $0 >= 0 }
  }
  static func read(_ url: URL) -> MachineReport? {
    guard let info = try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
      info.isRegularFile == true, info.isSymbolicLink == false, (info.fileSize ?? Int.max) <= 16384,
      let handle = try? FileHandle(forReadingFrom:url) else { return nil }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount:16385), data.count <= 16384,
      let item = try? JSONDecoder().decode(Self.self,from:data), item.valid,
      url.lastPathComponent == item.id + suffix else { return nil }
    return item
  }
  var tokenSummary: String? {
    guard let tokens else { return nil }
    let list = tokens.map { "\($0.provider) \(compact($0.uncached)) + \(compact($0.cached)) cached" }
    return (list.isEmpty ? "none" : list.joined(separator: ", ")) + (tokensPartial == true ? " (partial)" : "")
  }
  struct Inventory {
    var items = [MachineReport]()
    var ignored = 0
    var unavailable = false
  }
  static func scan(_ folder: URL) -> Inventory {
    guard let list = try? fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)
    else { return Inventory(unavailable:true) }
    var result = Inventory()
    let urls = list.filter { $0.lastPathComponent.hasSuffix(suffix) }.sorted { $0.path < $1.path }
    result.ignored = max(0, urls.count - 64)
    for url in urls.prefix(64) {
      if let report = read(url) { result.items.append(report) } else { result.ignored += 1 }
    }
    return result
  }
}

/// Speeds from an AI speed monitor (github.com/abc3-Mac/ai-speed-monitor) at an address the user enters.
struct SpeedReport: Decodable {
  struct Host: Decodable, Identifiable {
    struct Memory: Decodable { let gpu_temp: Double? }
    let name: String, model: String?
    let last_write: Double?, live_write: Double?, phase: String?, seen_ago: Double?, recent_n: Int?
    let mem: Memory?, hot: Double?, periods: [String: [Double]]?
    var id: String { name }
    var busy: Bool { (seen_ago ?? .infinity) < 60 && ((phase ?? "idle") != "idle" || (recent_n ?? 0) > 0) }
    /// Tokens written per second now, or in the last finished reply.
    var speed: Double? { [live_write, last_write].compactMap { $0 }.first { $0 > 0 && $0.isFinite } }
    var hotNow: Bool { (mem?.gpu_temp ?? 0) >= (hot ?? 80) }
    var idleAllWeek: Bool { !busy && periods?["week"].map { $0.allSatisfy { $0 == 0 } } == true }
  }
  let hosts: [Host]
  static let preference = "speedMonitor"
  static func address(_ text: String?) -> URL? {
    guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
      let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil
    else { return nil }
    return url.path.hasSuffix("/api/state") ? url : url.appendingPathComponent("api/state")
  }
  static func parse(_ data: Data) -> SpeedReport? {
    guard data.count <= 1_048_576 else { return nil }
    return try? JSONDecoder().decode(Self.self, from: data)
  }
}

enum MachineCommand {
  static let guide = """
  agentmeter report --name HOST [--tokens] [--folder DIR [--every 15..60]]
  agentmeter machines [--folder DIR] [--name HOST] [--json]
  report measures this machine independently for one second. Without --folder it prints JSON.
  A folder must already exist. Use a unique label per machine. With --every, keep updating a
  single HOST.agentmeter.json file until stopped. No network listener or automatic file transfer.
  --tokens adds today's Codex, Claude Code and Grok totals from this user's local logs, counted
  from the machine's own midnight. No session, model, account label or path is included.
  machines reads the specified folder or the one selected in the desktop app. Results older than
  150 seconds or over 10 seconds in the future are marked stale. Linux memory is summed RSS.
  """
  static func run(_ args: [String]) {
    var options = [String:String]()
    var it = args.dropFirst().makeIterator()
    let send = args[0] == "report"
    while let key = it.next() {
      guard options[key] == nil else { Report.fail(guide) }
      if (key == "--json" && !send) || (key == "--tokens" && send) { options[key] = "yes"; continue }
      guard key == "--name" || key == "--folder" || (send && key == "--every"),
        let value = it.next(), !value.isEmpty, !value.hasPrefix("--") else { Report.fail(guide) }
      options[key] = value
    }
    if let name = options["--name"], !MachineReport.validName(name) { Report.fail(guide) }
    let folder = options["--folder"].map { URL(fileURLWithPath:$0,isDirectory:true) }
    if !send {
      guard let dir = folder ?? MachineReport.folder else { Report.fail("Choose a reports folder or pass --folder DIR.",2) }
      let inventory = MachineReport.scan(dir)
      guard !inventory.unavailable else { Report.fail("Reports folder unavailable",2) }
      let now = epoch()
      let reports = inventory.items.filter { options["--name"] == nil || $0.id == options["--name"] }
      if options["--json"] != nil {
        let data = reports.map { r -> [String:Any] in
          var fields = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(r)) as? [String:Any]) ?? [:]
          fields["fresh"] = r.fresh(now)
          fields["ageSeconds"] = now - r.timestamp
          fields["memoryBasis"] = r.platform == "Linux" ? "rss" : "footprint"
          return fields
        }
        Report.json(["machines":data,"ignored":inventory.ignored])
      } else {
        for r in reports {
          let state = r.fresh(now) ? "current" : "STALE"
          print(r.id,r.platform,state,"age=\(now-r.timestamp)s","AI",pct(r.aiCPUPercent),"runtimes",pct(r.runtimeCPUPercent),
            "RAM",bytes(r.aiMemoryBytes),"writes",bytes(r.writeBytesPerSecond)+"/s",r.runtimes.joined(separator:","))
          if let usage = r.tokenSummary { print("  tokens since host midnight ·",usage) }
        }
        if reports.isEmpty { print("No matching reports") }
        if inventory.ignored > 0 { print("Ignored",inventory.ignored,"unreadable, invalid or excess reports") }
      }
      return
    }
    guard let name = options["--name"] else { Report.fail(guide) }
    var interval = 0
    if let raw = options["--every"] {
      guard folder != nil, let n = Int(raw), (15...60).contains(n) else { Report.fail(guide) }
      interval = n
    }
    #if os(macOS)
    let probe = MacProbe()
    let platform = "macOS"
    #elseif os(Linux)
    let probe = LinuxProbe()
    let platform = "Linux"
    #else
    Report.fail("This platform has no process sampler.",2)
    #endif
    #if os(macOS) || os(Linux)
    let counter = options["--tokens"] == nil ? nil : TokenCounter()
    // Read existing logs first so that import work stays out of the process sample.
    if interval == 0 { _ = counter?.update(epoch()) }
    _ = probe.sample(epoch(),children:true)
    Thread.sleep(forTimeInterval:1)
    repeat {
      let sample = probe.sample(epoch(),children:true)
      var report = MachineReport(name:name,platform:platform,sample:sample)
      if let counter {
        report.tokens = counter.update(report.timestamp,budget:interval > 0 ? 5 : 0)
        report.tokensSince = counter.since
        report.tokensPartial = counter.partial
      }
      if report.valid && sample.load.visible > 0 {
        do {
          let bytes = try JSONEncoder().encode(report)
          if let folder {
            let url = folder.appendingPathComponent(name + MachineReport.suffix)
            if fm.fileExists(atPath:url.path) && MachineReport.read(url)?.id != name {
              Report.fail("Destination is not a matching report.",2)
            }
            try bytes.write(to:url,options:.atomic)
          } else { print(String(decoding:bytes,as:UTF8.self)) }
        } catch { Report.fail("Cannot write report. Check the selected directory.",2) }
      } else if interval == 0 { Report.fail("No usable sample. Retry after wake.",2) }
      if interval > 0 { Thread.sleep(forTimeInterval: Double(interval)) }
    } while interval > 0
    #endif
  }
}
