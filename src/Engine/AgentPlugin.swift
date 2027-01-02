import Foundation
import AgentMeterCore

/// Both desktop agent integrations start this same local, newline-delimited
/// stdio server. It never starts a listener or accepts command text. The only
/// mutations exposed to a tool are explicit, local watchdog operations.
struct AgentPlugin {
  static let help = """
    agentmeter mcp
    Run the local stdio tool server for the AgentMeter Claude Code and Codex plugins.
    Tools read summaries and existing Fleet reports. They can set and manage local
    watchdogs. Use agentmeter timer wait ID --json for a background notification.
    No shell, model calls, credentials, provider refreshes or remote changes.
    """
  static let current = "2026-07-28"
  static let legacy = ["2025-11-25","2025-06-18","2025-03-26","2024-11-05"]
  static let inputLimit = 64 * 1024
  static let outputLimit = 160 * 1024
  private var initialized = false

  static func serve(input:FileHandle = .standardInput,output:FileHandle = .standardOutput) throws {
    var state = Self(), pending = Data(), over = false
    func write(_ row:ObjectMap?) throws {
      guard let row else { return }
      var data = try JSONSerialization.data(withJSONObject:row,options:[.withoutEscapingSlashes,.sortedKeys])
      data.append(10)
      try output.write(contentsOf:data)
    }
    // Do not wait for EOF before responding. Drain an oversized line in
    // bounded memory and resume at its following newline.
    while true {
      // read(upToCount:) can try to fill the entire buffer on a pipe.
      // An MCP client keeps stdin open until all tool calls have finished.
      let bytes = input.availableData
      if bytes.isEmpty { break }
      for byte in bytes {
        if byte == 10 {
          if over { try write(error(-32600,"Request is too large.")) }
          else if !pending.isEmpty { try write(state.reply(pending,now:epoch())) }
          pending.removeAll(keepingCapacity:true)
          over = false
        } else if pending.count >= inputLimit { over = true }
        else if !over { pending.append(byte) }
      }
    }
  }

  private static func error(_ code:Int,_ message:String,id:Any = NSNull()) -> ObjectMap {
    ["jsonrpc":"2.0","id":id,"error":["code":code,"message":message] as ObjectMap]
  }
  private static let serverInfo = ["name":"agentmeter","version":AM_VERSION]
  private static let capabilities:ObjectMap = ["tools":["listChanged":false]]

  mutating func reply(_ data:Data,now:Int) -> ObjectMap? {
    guard data.count <= Self.inputLimit else { return Self.error(-32600,"Request is too large.") }
    guard let object = try? JSONSerialization.jsonObject(with:data,options:.fragmentsAllowed) else {
      return Self.error(-32700,"Expected one JSON document per line.")
    }
    guard let request = object as? ObjectMap, request["jsonrpc"] as? String == "2.0",
          let method = request["method"] as? String else { return Self.error(-32600,"Invalid request.") }
    // A notification can never create a watchdog.
    guard let id = request["id"] else { return nil }
    guard ((id as? String).map { $0.utf8.count <= 256 } == true) || QuotaPolicy.number(id) as? Int != nil else {
      return Self.error(-32600,"Invalid request ID.")
    }
    let params = request["params"] as? ObjectMap ?? [:]
    guard request["params"] == nil || request["params"] is ObjectMap else {
      return Self.error(-32602,"Invalid parameters.",id:id)
    }
    let meta = params["_meta"] as? ObjectMap
    let version = meta?["io.modelcontextprotocol/protocolVersion"] as? String
    let modern = version == Self.current
    func success(_ body:ObjectMap) -> ObjectMap {
      var result = body
      if modern || method == "server/discover" { result["resultType"] = "complete" }
      return ["jsonrpc":"2.0","id":id,"result":result]
    }
    switch method {
    case "initialize":
      guard let proposed = params["protocolVersion"] as? String else {
        return Self.error(-32602,"A protocol version is required.",id:id)
      }
      initialized = true
      return success(["protocolVersion":Self.legacy.contains(proposed) ? proposed : Self.legacy[0],
                      "capabilities":Self.capabilities,"serverInfo":Self.serverInfo])
    case "server/discover":
      return success(["supportedVersions":[Self.current],"capabilities":Self.capabilities,
                      "_meta":["io.modelcontextprotocol/serverInfo":Self.serverInfo],
                      "ttlMs":300_000,"cacheScope":"private"])
    case "ping": return success([:])
    default: break
    }
    guard modern || (initialized && version == nil) else {
      return Self.error(-32600,"Initialize the connection or provide supported protocol metadata.",id:id)
    }
    switch method {
    case "tools/list":
      return success(["tools":AgentTools.catalog])
    case "tools/call":
      guard let name = params["name"] as? String, params["arguments"] == nil || params["arguments"] is ObjectMap else {
        return Self.error(-32602,"Expected a tool name and typed arguments.",id:id)
      }
      do {
        let values = params["arguments"] as? ObjectMap ?? [:]
        try AgentTools.validate(name,values)
        let scope = values["machine"] != nil ? "machine" : (values["fleet"] as? Bool == true ? "fleet" : "local")
        do { try AgentAccess.authorize(.init(source:"mcp",scope:scope,verb:name),now:now) }
        catch {
          return success(["isError":true,"content":[["type":"text",
            "text":"AgentMeter tool access is restricted or unavailable on this computer."]]])
        }
        let result = try AgentTools.call(name,values,now:now)
        let bytes = try JSONSerialization.data(withJSONObject:result,options:[.withoutEscapingSlashes,.sortedKeys])
        guard bytes.count <= Self.outputLimit else { throw EngineFailure("Narrow the scope or shorten the requested history.",2) }
        return success(["content":[["type":"text","text":String(decoding:bytes,as:UTF8.self)]],
                        "isError":false,"structuredContent":result])
      } catch let failure as EngineFailure where failure.code == 1 {
        return Self.error(-32602,"Use a listed tool and its exact argument schema.",id:id)
      } catch {
        // Do not relay error paths or transport input through the agent.
        return success(["isError":true,"content":[["type":"text",
          "text":"AgentMeter has no matching permitted reading or the requested change is unavailable. Check the host, sample age, ID and scope."]]])
      }
    default: return Self.error(-32601,"Unknown method.",id:id)
    }
  }
}
