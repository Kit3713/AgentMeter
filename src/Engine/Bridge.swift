import Foundation
import AgentMeterCore

enum EngineBridge {
  static let inputLimit = 8 * 1024 * 1024
  static let outputLimit = 32 * 1024 * 1024

  typealias Projection = ([String:Any], MachineCommand.Options?) throws -> [String:Any]
  // Connection settings don't need the usage archive, archived feed catalog
  // or local pricing. Folder queries must keep the full profile because the
  // lightweight quota context intentionally omits the reports directory.
  static func fleetMetadataOnly(_ args:[String], payload:[String:Any], folder:Bool) -> Bool {
    guard args.first == "manage" else { return false }
    if let action = payload["fleetAction"] as? String {
      if action == "machineHelp" || action == "localPresentation" || (action == "machines" && !folder) { return true }
      guard action == "command", let command = (payload["arguments"] as? [String])?.first else { return false }
      return ["list","add","remove","pause","resume","hub","address","setup","help","--help"].contains(command)
    }
    let verb = args.dropFirst().first(where: { $0 != "--json" }) ?? "list"
    // Direct inspections and saved selections resolve an enrollment, then
    // use its cache or reporter. Never enumerate the controller's usage
    // folders to do that. The receiving "serve" path still needs its feeds.
    if ["tools","inspect","wait","timer-wait","views","open-view","save-view","remove-view"].contains(verb) {
      return !args.contains("@local")
    }
    if ["identity","grants","grant","deny","audit","revoke","forget","enroll","label","disable",
        "approve-update","withdraw-update","approve-alerts","withdraw-alerts"].contains(verb) { return true }
    return !folder && ["list","history"].contains(verb)
  }
  static func reply(_ bytes: Data, projection:Projection? = nil) throws -> [String:Any] {
    guard bytes.count <= inputLimit,
          let request = try? JSONSerialization.jsonObject(with:bytes) as? [String:Any],
          let schema = request["schema"] as? NSNumber, !isBoolean(schema),
          schema == 1, let args = request["args"] as? [String], !args.isEmpty,
          let spec = request["context"] as? [String:Any],
          let payload = (request["payload"] ?? [String:Any]()) as? [String:Any] else {
      throw EngineFailure("Invalid request for AgentMeter engine v1.")
    }
    // Local library calls only. Neither path is a registered CLI, Fleet,
    // socket or MCP operation. Policy reads never need a usage archive.
    if args == ["agent-access"] || args == ["agent-access-check"] {
      guard request["cli"] as? Bool == false, projection == nil else { throw AgentAccess.denied }
      if args == ["agent-access"] { return try AgentAccess.desktop(payload) }
      if payload["service"] as? Bool == true { return ["allowed":AgentAccess.collectorOutput()] }
      guard let arguments = payload["arguments"] as? [String] else { throw AgentAccess.unavailable }
      try AgentAccess.cli(arguments,repeatSample:payload["continued"] as? Bool == true)
      return ["allowed":true]
    }
    // A one-off resource report never needs usage feeds. Explicit token
    // totals need the configured folders, but no connection to the index.
    var report: MachineCommand.Options?
    if let command = payload["reportCommand"] {
      guard projection != nil, args == ["project"], let values = command as? [String],
            values.first == "report", values.count <= 16 else { throw EngineFailure(MachineCommand.guide) }
      report = try MachineCommand.Options(values)
    }
    let glance = args.first == "glance"
    let metadataOnly = glance || (report.map { !$0.details && !$0.tokens } ?? false) ||
      args.first == "quota-bridge" || args.first == "account-catalog" || args.first == "storage" ||
      fleetMetadataOnly(args,payload:payload,folder:spec["fleetFolder"] != nil) ||
      (args.first == "resource-bridge" && ["findings", "prepare", "dashboard"].contains(args.dropFirst().first ?? ""))
    let context = try EngineContext.fixture() ?? EngineContext(desktop:spec, quotasOnly:metadataOnly,
      skipUsageArchive:report?.details == false || payload["fleetAction"] as? String == "machines",
      keepFleetFolder:glance)
    return try EngineContext.$active.withValue(context) {
      let command = request["cli"] as? Bool == true
      if command && (!payload.isEmpty || !EngineRouter.handles(args)) {
        throw EngineFailure("Invalid CLI request.")
      }
      if let projection {
        guard args == ["project"], !command else { throw EngineFailure("Invalid rendering request.") }
        return try projection(payload,report)
      }
      if command {
        let (text, status) = try EngineRouter.command(args,desktop:true)
        return ["text":text,"exit":status]
      }
      return try EngineRouter.query(args, payload:payload)
    }
  }

  static func response(_ bytes:Data, projection:Projection? = nil) -> Data {
    let envelope:[String:Any]
    do {
      let result = try reply(bytes, projection:projection)
      envelope = ["schema":1, "status":0, "value":result]
    } catch let failure as EngineFailure {
      envelope = ["schema":1, "status":failure.code, "error":failure.message]
    } catch {
      envelope = ["schema":1, "status":2, "error":"Unable to read local engine data."]
    }
    if JSONSerialization.isValidJSONObject(envelope),
       let result = try? JSONSerialization.data(withJSONObject:envelope, options:.withoutEscapingSlashes),
       result.count <= outputLimit { return result }
    return Data(#"{"schema":1,"status":2,"error":"Result unavailable. Narrow the selection or reduce the limit."}"#.utf8)
  }
}

@_cdecl("am_engine_v1_handles")
public func engineHandles(_ name:UnsafePointer<UInt8>?, _ length:Int64) -> Int32 {
  guard let name, length > 0, length <= 64 else { return 0 }
  let verb = String(decoding:UnsafeBufferPointer(start:name,count:Int(length)), as:UTF8.self)
  return EngineRouter.help[verb] == nil ? 0 : 1
}

@_cdecl("am_engine_v1_request")
public func engineRequest(_ input:UnsafePointer<UInt8>?, _ size:Int64,
                          _ outputSize:UnsafeMutablePointer<Int64>?) -> UnsafeMutablePointer<UInt8>? {
  engineReply(input, size, outputSize, projection:nil)
}

private func engineReply(_ input:UnsafePointer<UInt8>?, _ size:Int64,
                         _ outputSize:UnsafeMutablePointer<Int64>?,
                         projection:EngineBridge.Projection?) -> UnsafeMutablePointer<UInt8>? {
  guard let outputSize else { return nil }
  outputSize.pointee = 0
  guard let input, size > 0, size <= EngineBridge.inputLimit else { return nil }
  return autoreleasepool {
    let reply = EngineBridge.response(Data(bytes:input, count:Int(size)), projection:projection)
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity:reply.count)
    reply.copyBytes(to:buffer, count:reply.count)
    outputSize.pointee = Int64(reply.count)
    return buffer
  }
}

@_cdecl("am_engine_v1_free")
public func releaseEngineBuffer(_ buffer:UnsafeMutablePointer<UInt8>?) {
  buffer?.deallocate()
}

@_cdecl("am_engine_v1_reader")
public func createEngineReader() -> UnsafeMutableRawPointer {
  Unmanaged.passRetained(DesktopSession()).toOpaque()
}

@_cdecl("am_engine_v1_close")
public func closeEngineReader(_ session:UnsafeMutableRawPointer?) {
  if let session { Unmanaged<DesktopSession>.fromOpaque(session).release() }
}

@_cdecl("am_engine_v1_project")
public func engineProject(_ session:UnsafeMutableRawPointer?, _ input:UnsafePointer<UInt8>?, _ size:Int64,
                          _ outputSize:UnsafeMutablePointer<Int64>?, _ owner:UnsafeMutableRawPointer?,
                          _ visit:AMVisitBucketV1?) -> UnsafeMutablePointer<UInt8>? {
  outputSize?.pointee = 0
  guard let session, let visit else { return nil }
  let reader = Unmanaged<DesktopSession>.fromOpaque(session).takeUnretainedValue()
  return engineReply(input, size, outputSize) { payload, report in
    try reader.project(payload, owner:owner, visitor:visit, report:report)
  }
}
