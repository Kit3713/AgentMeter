import Foundation

/// Local interface restrictions. They deliberately make no claim about who
/// typed a command. They cannot protect a user from another program with the
/// same OS account, or replace an authorization check on the Fleet reporter.
enum AgentAccess {
  static let unavailable = EngineFailure("AgentMeter access settings are unavailable. Check Security & Privacy on this computer.",2)
  static let denied = EngineFailure("This interface is restricted in AgentMeter Security & Privacy on this computer.",2)
  static let changed = EngineFailure("Access settings changed. Reload before saving.",2)

  enum Mode:String,Codable { case allow, noMCP, noAutomation }

  /// Derived only from a version already present in the selected report.
  /// This never probes a remote policy, installation type or audit history.
  static func remoteRequirement(version:String?,fresh:Bool) -> String {
    let message:String
    if fresh, let version, FleetID.validVersion(version),let order = ReleaseVersion.compare(version,"0.9.7") {
      message = order >= 0 ? "This version supports CLI and MCP controls." :
        "Update this machine to AgentMeter 0.9.7 or later for CLI and MCP controls."
    } else {
      message = "Version support for CLI and MCP controls is unconfirmed."
    }
    return message + " Use Security & Privacy on that computer’s desktop. Fleet cannot read the policy or history, or change these settings."
  }

  struct Policy:Codable {
    let version:Int
    let mode:Mode
    let recording:Bool
    init(_ mode:Mode = .allow,_ recording:Bool = false) {
      version = 1
      self.mode = mode
      self.recording = recording
    }
    func permits(_ source:String) -> Bool {
      mode == .allow || (source == "cli" && mode == .noMCP)
    }
  }

  // No OS environment variable, app argument or Fleet action can inject
  // a policy or set this value. Portable tests provide a disposable directory.
  @TaskLocal static var testDirectory:URL?
  static func isFixture(_ directory:URL) -> Bool {
    if let testDirectory { return directory.standardizedFileURL == testDirectory.standardizedFileURL }
    guard let fixture = try? EngineContext.fixture(),
          let expected = try? fixtureDirectory(fixture) else { return false }
    return directory.standardizedFileURL == expected.standardizedFileURL
  }

  private static func fixtureDirectory(_ fixture:EngineContext) throws -> URL {
    let path = fixture.support.appendingPathComponent("AgentAccess",isDirectory:true)
    // A marker in an ordinary support directory cannot turn off protection
    // there. Require the separate fixture layout with no redirected parent.
    guard fixture.support.lastPathComponent == "data",
          fixture.support.deletingLastPathComponent().standardizedFileURL.path == fixture.home.standardizedFileURL.path,
          try AgentAccessFiles.exists(fixture.home,directory:true,privateMode:false) else { throw unavailable }
    _ = try AgentAccessFiles.exists(fixture.support,directory:true,privateMode:false)
    return path
  }

  static func directory() throws -> URL {
    if let testDirectory { return testDirectory }
    if let fixture = try EngineContext.fixture() {
      // A validated test profile can only query its own separate data tree.
      return try fixtureDirectory(fixture)
    }
    return try AgentAccessFiles.registeredSupport().appendingPathComponent("AgentAccess",isDirectory:true)
  }

  static func policy(in directory:URL) throws -> Policy? {
    let support = directory.deletingLastPathComponent()
    guard try AgentAccessFiles.exists(support,directory:true,privateMode:false),
          try AgentAccessFiles.exists(directory,directory:true) else { return nil }
    let data = try AgentAccessFiles.read(directory.appendingPathComponent("policy.json"),limit:256)
    let policy = try JSONDecoder().decode(Policy.self,from:data)
    guard policy.version == 1 else { throw unavailable }
    return policy
  }

  static func status(summary:Bool = false) throws -> ObjectMap {
    do {
      let folder = try directory()
      let saved = try policy(in:folder)
      let current = saved ?? Policy()
      let timestamp = epoch()
      var result:ObjectMap = ["configured":saved != nil,"mode":current.mode.rawValue,
                              "recording":current.recording,"asOf":timestamp,
                              "protection":isFixture(folder) ? "owner" : AgentAccessProtection.protection]
      if !summary {
        let rows = saved == nil ? [] : try? AgentAccessJournal.events(now:timestamp,in:folder)
        result["historyAvailable"] = rows != nil
        result["events"] = rows ?? []
      }
      return result
    } catch { throw unavailable }
  }

  /// Local desktop only. A stale verified form cannot accidentally relax a
  /// stricter policy written while its identity prompt was open.
  static func configure(mode:String,recording:Bool,clear:Bool = false,
                        expectedMode:String? = nil,expectedRecording:Bool? = nil) throws -> ObjectMap {
    guard let next = Mode(rawValue:mode), (expectedMode == nil) == (expectedRecording == nil) else {
      throw unavailable
    }
    do {
      let folder = try directory()
      let observed = try policy(in:folder)
      let existing = observed != nil
      if let expectedMode, let expectedRecording,
         (observed ?? Policy()).mode.rawValue != expectedMode || (observed ?? Policy()).recording != expectedRecording {
        throw changed
      }
      try AgentAccessFiles.ensure(folder)
      try AgentAccessFiles.locked(in:folder) {
        let file = folder.appendingPathComponent("policy.json")
        let current:Policy
        if try existing || AgentAccessFiles.exists(file) {
          guard let saved = try policy(in:folder) else { throw unavailable }
          current = saved
        } else { current = Policy() }
        if let expectedMode, let expectedRecording,
           current.mode.rawValue != expectedMode || current.recording != expectedRecording { throw changed }
        if !existing || current.mode != next || current.recording != recording {
          try AgentAccessFiles.replace(JSONEncoder().encode(Policy(next,recording)),at:file)
        }
        if clear { try AgentAccessJournal.clear(in:folder) }
      }
      return try status(summary:true)
    } catch let error as EngineFailure { throw error }
    catch { throw unavailable }
  }

  /// Called by the desktop library directly, never registered with the CLI,
  /// MCP, Fleet transport, live socket, saved views or command discovery.
  static func desktop(_ payload:ObjectMap) throws -> ObjectMap {
    func bool(_ key:String) throws -> Bool {
      guard let value = payload[key] as? NSNumber, isBoolean(value) else { throw unavailable }
      return value.boolValue
    }
    if payload.isEmpty { return try status() }
    if payload.count == 1, try bool("summary") { return try status(summary:true) }
    guard let mode = payload["mode"] as? String,
          Set(payload.keys).isSubset(of:["mode","recording","clear","expectedMode","expectedRecording"]),
          payload["expectedMode"] == nil || payload["expectedMode"] is String else { throw unavailable }
    return try configure(mode:mode,recording:bool("recording"),clear:payload["clear"] == nil ? false : bool("clear"),
                         expectedMode:payload["expectedMode"] as? String,
                         expectedRecording:payload["expectedRecording"] == nil ? nil : bool("expectedRecording"))
  }

  struct Request {
    let source:String, scope:String, operation:String
    init(source:String,scope:String,verb:String) {
      self.source = source
      self.scope = scope
      switch verb {
      case "plans","quotas","wait","-q","finance","savings","prices": operation = "plans"
      case "summary","brief","activity_days","agents","tokens","query","days","analytics","models",
           "history","tps","helpers","accounts","index","tree","--json": operation = "activity"
      case "resources","impact","disk","diagnose","lab": operation = "resources"
      case "power": operation = "power"
      case "developer_checks","doctor","incidents","update": operation = "diagnostics"
      case "watchdogs","set_watchdog","change_watchdog","timer": operation = "watchdogs"
      case "glance","storage","privacy": operation = verb
      case "manage","machines","fleet","report","--report","--machines": operation = "fleet"
      default: operation = "other"
      }
    }
  }

  /// The decision must not depend on successful telemetry. A missing, invalid
  /// or unreadable *configured policy* does fail closed. A full journal or
  /// missing encryption provider never permits an otherwise blocked request.
  static func authorize(_ request:Request,repeatSample:Bool = false,now:Int = epoch()) throws {
    let folder:URL, setting:Policy
    do {
      folder = try directory()
      guard let saved = try policy(in:folder) else { return }
      setting = saved
    } catch { throw unavailable }
    var allowed = setting.permits(request.source)
    if setting.recording && (!repeatSample || !allowed) {
      do {
        try AgentAccessFiles.locked(in:folder) {
          guard let current = try policy(in:folder) else { throw unavailable }
          allowed = current.permits(request.source)
          if current.recording {
            try? AgentAccessJournal.record(request,allowed:allowed,now:now,in:folder)
          }
        }
      } catch { throw unavailable }
    }
    if !allowed { throw denied }
  }

  static func cli(_ args:[String],repeatSample:Bool = false) throws {
    let name = args.first ?? "summary"
    // Only exempt commands whose dispatch cannot return a reading. An option
    // buried in a legacy query might be a value, not a request for help.
    if args == ["mcp"] || ["help","-h","--help"].contains(name) ||
        (["--version","--statusline","statusline"].contains(name) &&
         (args.count == 1 || (name == "--version" && args == ["--version","--json"]) ||
          (name != "--version" && args.count == 3 && args[1] == "--account" && !args[2].hasPrefix("-")))) {
      return
    }
    if (args == [name,"--help"] || args == [name,"-h"]), !name.hasPrefix("-") { return }
    let values = args.dropFirst().filter { $0 != "--json" }
    // Dispatch to the existing bound, grant-checked service only. Do not
    // classify a user or a session from SSH or other environment variables.
    if name == "manage", values.first == "serve" { return }
    // This is the continuous collector. Its stdout is gated independently.
    if name == "fleet", values.first == "watch", !args.contains("--help") { return }
    let scope:String
    if let i = args.firstIndex(of:"--machine"), i+1 < args.count {
      scope = args[i+1] == "@local" ? "local" : "machine"
    } else if args.contains("--host") || args.contains("--selected") { scope = "machine" }
    else if args.contains("--fleet") || ["fleet","machines","--machines","manage"].contains(name) { scope = "fleet" }
    else { scope = "local" }
    try authorize(Request(source:"cli",scope:scope,verb:name),repeatSample:repeatSample)
  }

  static func collectorOutput() -> Bool {
    do { return try policy(in:directory())?.permits("cli") ?? true }
    catch { return false }
  }
}
