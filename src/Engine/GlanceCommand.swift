import Foundation

/// One read of committed summaries. The in-process API never streams, waits
/// for a fresh sample, runs a collector or contacts another machine.
enum GlanceCommand {
  enum Preset:String,CaseIterable { case attention, quota, build, local, fleet }
  enum Format:String,CaseIterable { case text, waybar, i3bar, polybar, genmon }
  enum Target:Equatable {
    case local, machine(String), installation(String), fleet
    var scope:String {
      switch self {
      case .local: return "local"
      case .fleet: return "fleet"
      default: return "machine"
      }
    }
  }
  struct Options {
    var target = Target.local
    var preset = Preset.attention
    var format = Format.text
    var json = false, watch = false, catalog = false
    var interval = 5
    var samples:Int?

    init(_ args:[String]) throws {
      let invalid = EngineFailure(GlanceCommand.help)
      guard args.count <= 16, args.allSatisfy({ $0.utf8.count <= 64 && !$0.utf8.contains(0) }) else { throw invalid }
      var it = args.makeIterator(), seen = Set<String>()
      func count(_ raw:String?,_ range:ClosedRange<Int>) throws -> Int {
        guard let raw, raw.utf8.allSatisfy({ (48...57).contains($0) }),
              let n = Int(raw), range.contains(n) else { throw invalid }
        return n
      }
      while let arg = it.next() {
        guard seen.insert(arg).inserted else { throw invalid }
        switch arg {
        case "--json": json = true
        case "--watch": watch = true
        case "--catalog": catalog = true
        case "--fleet": target = .fleet
        case "--machine":
          guard let name = it.next() else { throw invalid }
          if name == "@local" { target = .local }
          else if name.hasPrefix("id:"), FleetID.valid(String(name.dropFirst(3))) {
            target = .installation(String(name.dropFirst(3)))
          } else if MachineReport.validName(name) { target = .machine(name) }
          else { throw invalid }
        case "--preset":
          guard let raw = it.next(), let value = Preset(rawValue:raw) else { throw invalid }
          preset = value
        case "--format":
          guard let raw = it.next(), let value = Format(rawValue:raw) else { throw invalid }
          format = value
        case "--interval": interval = try count(it.next(),1...3600)
        case "--samples": samples = try count(it.next(),1...86400)
        default: throw invalid
        }
      }
      guard !seen.isSuperset(of:["--fleet","--machine"]), !(json && seen.contains("--format")),
            watch || (!seen.contains("--interval") && samples == nil),
            !catalog || seen.isSubset(of:["--catalog","--json"]) else { throw invalid }
    }
  }

  static let help = """
    agentmeter glance [--machine HOST|--fleet] [--preset attention|quota|build|local|fleet]
        [--json|--format text|waybar|i3bar|polybar|genmon]
        [--watch [--interval SECONDS] [--samples N]]
    agentmeter glance --catalog [--json]
    Defaults to attention on @local. Use an enrolled nickname or id:INSTALLATION_ID
    to select a machine. --fleet includes this computer. Presets change the focus.
    Reads saved reports only. No live sampling, SSH, indexing or provider refresh.
    --watch prints one update every 1..3600 seconds (default 5) until stopped
    or --samples 1..86400. --json streams JSON Lines. i3bar includes a stream header.
    Fresh and partial rows expire at validUntil (Unix seconds, exclusive).
    Unknown values are omitted or null. --catalog lists metric IDs and units.
    """

  static func query(_ args:[String],now:Int = epoch()) throws -> ObjectMap {
    let options = try Options(args)
    guard !options.watch else { throw EngineFailure("Use --watch only in the command-line client.") }
    if options.catalog {
      return ["schema":1,"presets":Preset.allCases.map(\.rawValue),
        "formats":Format.allCases.map(\.rawValue),"metrics":GlanceMetric.allCases.map(\.catalog)]
    }
    return try read(options,now:now)
  }

  private static func read(_ options:Options,now:Int) throws -> ObjectMap {
    guard (1...4_102_444_800).contains(now) else { throw EngineFailure("Invalid Glance time.",2) }
    let folder = options.target == .local ? nil : MachineReport.folder
    // A command-line subscription reads its current policy and snapshots at
    // each tick. Native metadata reads never discover feeds or open the index.
    let profile = EngineContext.active ?? EngineContext.nativeCatalog(metadataOnly:true)
    return EngineContext.$active.withValue(profile) {
      GlanceReading.document(options,folder:folder,now:now)
    }
  }

  static func output(_ flags:[String],result:ObjectMap) throws -> String {
    let options = try Options(flags)
    if options.catalog {
      return ([help] + GlanceMetric.allCases.map { "\($0.rawValue)  \($0.label)  \($0.unit)" }).joined(separator:"\n")
    }
    return try render(result,options:options)
  }

  private static func encoded(_ value:Any) throws -> String {
    let data = try JSONSerialization.data(withJSONObject:value,options:[.sortedKeys,.withoutEscapingSlashes])
    guard data.count <= 16_384 else { throw EngineFailure("Glance output too large.",2) }
    return String(decoding:data,as:UTF8.self)
  }

  private static func escape(_ text:String) -> String {
    text.replacingOccurrences(of:"&",with:"&amp;").replacingOccurrences(of:"<",with:"&lt;")
      .replacingOccurrences(of:">",with:"&gt;")
  }

  private static func render(_ result:ObjectMap,options:Options) throws -> String {
    if options.json { return try encoded(result) }
    let state = result["state"] as? String ?? "unavailable"
    let nickname = result["host"] as? String ?? "Machine"
    let host = nickname == "@fleet" ? "Fleet" : nickname == "@local" ? "This computer" : nickname
    let compact = result["compact"] as? String ?? "Unavailable"
    let summary = (nickname == "@local" ? "" : host + " · ") + compact
    let age = (result["ageSeconds"] as? Int).map { " · \($0)s old" } ?? ""
    let status = "\(host) · cached · \(state)\(age)"
    let lines = [status,result["title"] as? String ?? compact,result["detail"] as? String ?? ""]
      .filter { !$0.isEmpty }
    switch options.format {
    case .text: return lines.joined(separator:" · ")
    case .polybar: return summary
    case .waybar:
      var row:ObjectMap = ["text":escape(summary),"alt":state,"class":["agentmeter",state,options.preset.rawValue],
                           "tooltip":escape(lines.joined(separator:"\n"))]
      if options.preset == .quota, let first = (result["quotas"] as? [ObjectMap])?.first,
         let left = first["leftPct"] as? Double, (0...100).contains(left) {
        row["percentage"] = left == 0 || left == 100 ? Int(left) : max(1,min(99,Int(left.rounded())))
      }
      return try encoded(row)
    case .i3bar:
      let block:ObjectMap = ["name":"agentmeter","full_text":summary,"markup":"none",
                             "urgent":(result["expired"] as? Int ?? 0) > 0 || (result["waiting"] as? Int ?? 0) > 0]
      return try encoded([block])
    case .genmon: return "<txt>" + escape(summary) + "</txt><tool>" + escape(lines.joined(separator:" · ")) + "</tool>"
    }
  }

  /// Both CLI hosts enter here. Only one snapshot is alive at a time and a
  /// slow consumer supplies back pressure rather than building an output queue.
  static func watch(_ args:[String],check:() throws -> Void = {},clock:() -> Int = epoch,
                    pause:(TimeInterval) -> Void = { Thread.sleep(forTimeInterval:$0) },
                    send:(String) throws -> Void = { try FileHandle.standardOutput.write(contentsOf:Data($0.utf8)) }) throws {
    let options = try Options(args)
    guard options.watch else { throw EngineFailure(help) }
    let i3 = options.format == .i3bar
    if i3 { try send("{\"version\":1}\n[\n") }
    var remaining = options.samples
    var prefix = ""
    while true {
      try check()
      let line = try render(read(options,now:clock()),options:options)
      try send(prefix + line + "\n")
      if let n = remaining {
        if n == 1 { break }
        remaining = n-1
      }
      if i3 { prefix = "," }
      pause(TimeInterval(options.interval))
    }
    if i3 { try send("]\n") }
  }
}
