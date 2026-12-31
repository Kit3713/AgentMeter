import Foundation

// The Mac's part of the phone feed. AgentMeter only sends: one JSON document over an existing trusted SSH
// connection to an always-on computer that serves it (Phone/README.md). Nothing here listens on the network.
struct PhoneLink: Codable, Equatable {
  let host: String
  var titles = false
  static let file = support.appendingPathComponent("phone.json")
  static let command = "umask 077; mkdir -p ai-pocket && cat > ai-pocket/mac.json.part && mv -f ai-pocket/mac.json.part ai-pocket/mac.json"
  var valid: Bool { FleetPeer(host:host,windows:false,models:false).valid }
  var arguments: [String]? {
    guard valid else { return nil }
    return ["-T","-oBatchMode=yes","-oStrictHostKeyChecking=yes","-oConnectTimeout=6",
            "-oForwardAgent=no","-oClearAllForwardings=yes","-oPermitLocalCommand=no",
            "-oControlMaster=no","-oControlPath=none","-oRequestTTY=no","--",host,Self.command]
  }
  static func load(_ url: URL = PhoneLink.file) -> PhoneLink? {
    guard let meta = try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
          meta.isRegularFile == true, meta.isSymbolicLink == false, (meta.fileSize ?? Int.max) < 1024,
          let data = try? Data(contentsOf:url), let link = try? JSONDecoder().decode(PhoneLink.self,from:data),
          link.valid else { return nil }
    return link
  }
  func save(_ url: URL = PhoneLink.file) throws {
    guard valid else { throw PhoneFeed.Failure.name }
    try ensureSupport()
    try JSONEncoder().encode(self).write(to:url,options:.atomic)
  }
  static func remove(_ url: URL = PhoneLink.file) throws {
    if fm.fileExists(atPath:url.path) { try fm.removeItem(at:url) }
  }
}

enum PhoneFeed {
  enum Failure: String, Error {
    case name = "Use a short computer name or SSH alias."
    case stale = "No fresh readings yet. Open AgentMeter."
    case unavailable = "Can't reach the computer. Check its name, SSH access and trusted host key."
  }
  static func document(_ meter: Meter, impact: Impact?, savings: Savings?, machines: [MachineReport],
                       names: [String:String], titles: Bool, now: Int) -> [String:Any] {
    var doc = [String:Any]()
    let shown = meter.recent.filter { sources.indices.contains($0.provider) && sources[$0.provider].kind != 6 }
    let sameDay = midnight(meter.updated) == midnight(now)
    var local:ObjectMap = ["seen":meter.updated,"activeAgents":meter.estimatedAgents,
      "agents":shown.prefix(12).map { a in
        ["title":String((titles ? names[a.id] : nil) ?? providers[a.provider]).prefix(80).description,"busy":a.running] as [String:Any]
      }]
    if sameDay { local["tokensToday"] = meter.totalToday }
    doc["mac"] = local
    doc["limits"] = sources.indices.compactMap { i -> [String:Any]? in
      let windows = [300,10080].compactMap { meter.limit(i,$0) }.filter { $0.valid(now) && meter.matchesQuotaBinding($0) && $0.time <= meter.updated+5 }
      guard !windows.isEmpty else { return nil }
      var row: [String:Any] = ["name":i<5 ? providers[i] : Report.family(i)+" · "+String(keys[i].prefix(8)),
        "windows":windows.map { ["label":$0.window,"left":$0.leftPct,"reset":$0.reset] as [String:Any] }]
      row["plan"] = meter.noFiveHourCap(i,at:now)
      if sameDay,meter.today.indices.contains(i) { row["tokensToday"] = meter.today[i].total }
      return row
    }
    if let savings, savings.first != nil {
      let last = savings.periods[savings.periods.count-1]
      doc["savings"] = ["seen":meter.updated,"periods":savings.periods.map { $0.id == "All recorded" ? "All" : $0.id },
        "tokens":savings.periods.map { $0.counts.total },
        "rows":ClaudePrice.list.sorted { $0.estimate(last) > $1.estimate(last) }.map { price in
          ["name":price.name.replacingOccurrences(of:"Claude ",with:""),
           "usd":savings.periods.map { (price.estimate($0)*100).rounded()/100 }] as [String:Any]
        }] as [String:Any]
    }
    var rows = [[String:Any]]()
    func add(_ name: String, _ cpu: Double?, _ memory: Int?, _ seen: Int) {
      var row: [String:Any] = ["name":name,"seen":seen]
      row["cpu"] = MachineReport.cpu(cpu); row["mem"] = memory
      rows.append(row)
    }
    if let load = impact?.load, ExecutionSnapshot.state(load.t,now:now) == "fresh" {
      #if os(macOS)
        add("Mac",load.machineShare,load.memory,load.t)
      #else
        add("This computer",load.machineShare,load.memory,load.t)
      #endif
    }
    // The legacy relay understands observation times, not route pauses.
    for m in machines where !m.routePaused && m.timestamp <= now+10 { add(m.id,m.aiCPUPercent,m.aiMemoryBytes,m.timestamp) }
    doc["machines"] = rows
    return doc
  }
  // Reads the snapshots the dashboard already saves, so a send adds no provider checks or process sampling.
  static func current(titles: Bool, now: Int = epoch()) throws -> Data {
    guard let data = try? Data(contentsOf:cache), let meter = try? JSONDecoder().decode(Meter.self,from:data),
          meter.matchesProfiles, ExecutionSnapshot.state(meter.updated,now:now) == "fresh" else { throw Failure.stale }
    let impact = (try? Data(contentsOf:Impact.file)).flatMap { try? JSONDecoder().decode(Impact.self,from:$0) }
    let db = try? Archive(resolveSessions:false)
    let doc = document(meter,impact:impact,savings:Savings.indices.isEmpty ? nil : db.flatMap { try? Savings.load($0,now) },
      machines:MachineReport.combined(MachineReport.folder,linked:false).items,names:titles ? db?.names().filter { key,_ in !sources.contains { $0.kind == 0 && key.hasPrefix($0.key + "-") } } ?? [:] : [:],titles:titles,now:now)
    return try JSONSerialization.data(withJSONObject:doc,options:.sortedKeys)
  }
  static func send(_ link: PhoneLink) -> Result<Void,Failure> {
    guard let args = link.arguments else { return .failure(.name) }
    guard let data = try? current(titles:link.titles) else { return .failure(.stale) }
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath:"/usr/bin/ssh")
    process.arguments = args
    process.standardInput = pipe
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    signal(SIGPIPE,SIG_IGN) // a refused connection closes the pipe before the document is written
    do { try process.run() } catch { return .failure(.unavailable) }
    let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
    DispatchQueue.global().asyncAfter(deadline:.now()+22,execute:timeout)
    defer { timeout.cancel() }
    try? pipe.fileHandleForWriting.write(contentsOf:data)
    try? pipe.fileHandleForWriting.close()
    process.waitUntilExit()
    return process.terminationStatus == 0 ? .success(()) : .failure(.unavailable)
  }

  static let guide = """
  agentmeter phone                         Show whether readings are sent, and where
  agentmeter phone preview [--titles]      Print the document. Sends nothing
  agentmeter phone connect HOST [--titles] Send readings to HOST every minute while the Mac dashboard runs
  agentmeter phone send                    Send once now
  agentmeter phone off                     Stop sending. The last document stays on HOST
  Off by default. HOST is a trusted SSH alias of an always-on computer that serves the feed (Phone/README.md).
  Session titles are left out unless you add --titles. Add --json for structured status.
  """
  static func run(_ args: [String]) {
    let json = args.contains("--json"), titles = args.contains("--titles")
    let a = args.filter { $0 != "--json" && $0 != "--titles" }
    func status(_ link: PhoneLink?) {
      if json {
        var row: [String:Any] = ["enabled":link != nil]
        row["host"] = link?.host; row["titles"] = link?.titles
        Report.json(row)
      } else { print(link.map { "Sending to \($0.host) every minute while the dashboard runs · session titles \($0.titles ? "included" : "left out")" } ?? "Phone feed off") }
    }
    guard !titles || ["preview","connect"].contains(a.first ?? "") else { Report.fail(guide) }
    switch a.first {
    case nil: status(PhoneLink.load())
    case "preview":
      guard a.count == 1 else { Report.fail(guide) }
      do { print(String(decoding:try current(titles:titles),as:UTF8.self)) }
      catch { Report.fail((error as? Failure ?? .stale).rawValue,2) }
    case "connect":
      guard a.count == 2 else { Report.fail(guide) }
      let link = PhoneLink(host:a[1],titles:titles)
      guard link.valid else { Report.fail(Failure.name.rawValue) }
      do { try link.save() } catch { Report.fail("Could not save the phone connection.",2) }
      status(link)
    case "send":
      guard a.count == 1 else { Report.fail(guide) }
      guard let link = PhoneLink.load() else { Report.fail("Phone feed off. Use agentmeter phone connect HOST.",2) }
      switch send(link) {
      case .success: if json { Report.json(["sent":true,"host":link.host]) } else { print("Sent to",link.host) }
      case .failure(let reason): Report.fail(reason.rawValue,2)
      }
    case "off":
      guard a.count == 1 else { Report.fail(guide) }
      do { try PhoneLink.remove() } catch { Report.fail("Could not turn the phone feed off.",2) }
      status(nil)
    default: Report.fail(guide)
    }
  }
}
