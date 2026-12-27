import Foundation
import AgentMeterCore
#if !os(Linux) && canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The model list does not report outstanding requests. A separate local
/// admission controller must drain work and hold an exclusive, short-lived
/// maintenance interlock before even a preview can inspect this runtime.
struct FleetRuntime {
  static let blocked = EngineFailure("LM Studio requires a fresh local maintenance interlock, drained requests and a verified instance.", 2)
  static let unreachable = EngineFailure("LM Studio loopback control unavailable. Check local service compatibility.", 2)
  static var file: URL { support.appendingPathComponent("fleet-runtime.json") }

  struct Evidence: Codable, Equatable {
    let schema: Int
    let machineID: String, lease: String, runtime: String, operation: String, model: String
    var instance: String?
    let context: Int
    let admissionClosed: Bool
    let inFlight: Int, queued: Int
    let affected: [String]
    let availableBytes: Int, requiredBytes: Int
    let issued: Int, expires: Int

    func valid(for change: FleetChange) -> Bool {
      guard schema == 1, runtime == "lmstudio", FleetID.valid(lease), FleetID.valid(machineID),
            (1...4_102_444_800).contains(issued), expires > issued, expires <= issued + 180,
            operation == change.operation.rawValue, FleetRuntime.validModel(model),
            (1...1_048_576).contains(context), admissionClosed, inFlight == 0, queued == 0,
            affected.count <= 16, affected.allSatisfy(MachineReport.validName),
            (0...1_000_000_000_000_000).contains(availableBytes),
            (1...1_000_000_000_000_000).contains(requiredBytes) else { return false }
      switch change.operation {
      case .load: return instance == nil && model == change.value && availableBytes >= requiredBytes
      case .unload: return instance == change.value && instance.map(FleetRuntime.validModel) == true
      default: return false
      }
    }

    var json: [String:Any] {
      ["runtime":runtime, "model":model, "instance":instance as Any? ?? NSNull(), "context":context,
       "admissionClosed":admissionClosed, "inFlight":inFlight, "queued":queued, "affected":affected,
       "availableBytes":availableBytes, "requiredBytes":requiredBytes, "expires":expires,
       "source":"Target admission controller and LM Studio v1 inventory"]
    }
  }

  private struct Inventory: Decodable {
    struct Model: Decodable {
      struct Instance: Decodable {
        struct Config: Decodable { let context_length: Int }
        let id: String, config: Config
      }
      let key: String
      let size_bytes: Int
      let loaded_instances: [Instance]
    }
    let models: [Model]
  }

  private struct Result: Decodable { let instance_id: String, status: String? }
  let lease: () throws -> Evidence
  let exchange: (_ operation: String, _ body: Data?) throws -> Data

  static let local = Self(lease: {
    guard let bytes = HubRole.limited(file, 8192),
          let evidence = try? JSONDecoder().decode(Evidence.self,from:bytes) else { throw blocked }
    #if !os(Windows)
    let attrs = try fm.attributesOfItem(atPath:file.path)
    guard let mode = attrs[.posixPermissions] as? NSNumber, mode.uint32Value & 0o077 == 0,
          let owner = attrs[.ownerAccountID] as? NSNumber, owner.uint32Value == getuid() else { throw blocked }
    #endif
    return evidence
  }, exchange: { operation, body in
    #if os(Linux)
    return try nativeRequest(operation,body:body,transport:am_lmstudio_request)
    #elseif canImport(FoundationNetworking) || canImport(Darwin)
    _ = try validate(operation,body:body)
    return try FleetRuntimeHTTP().send(operation, body:body)
    #else
    throw unreachable
    #endif
  })

  private static func validate(_ operation:String, body:Data?) throws -> AMRuntimeOperation {
    guard ["list","load","unload"].contains(operation), (operation == "list") == (body == nil),
          body.map({ !$0.isEmpty && $0.count <= 4096 }) ?? true else { throw blocked }
    switch operation {
    case "list": return AM_LMSTUDIO_LIST
    case "load": return AM_LMSTUDIO_LOAD
    case "unload": return AM_LMSTUDIO_UNLOAD
    default: throw blocked
    }
  }

  // Keep the bounded Swift/C conversion testable without a listening service.
  static func nativeRequest(_ operation:String, body:Data?,
                            transport:(AMRuntimeOperation,UnsafePointer<UInt8>?,Int,
                                       UnsafeMutablePointer<UInt8>?,Int) -> Int32) throws -> Data {
    let action = try validate(operation, body:body)
    var data = Data(count:1_048_576)
    let bytes = data.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
      (body ?? Data()).withUnsafeBytes { (input: UnsafeRawBufferPointer) in
        transport(action, input.bindMemory(to:UInt8.self).baseAddress, input.count,
                  output.bindMemory(to:UInt8.self).baseAddress, output.count)
      }
    }
    guard bytes > 0, bytes <= data.count else { throw unreachable }
    data.count = Int(bytes)
    return data
  }

  static func validModel(_ value: String) -> Bool {
    value.utf8.count <= 128 && !value.contains("..") && !value.contains("://") &&
      value.range(of:#"\A[A-Za-z0-9][A-Za-z0-9._:+/@-]{0,127}\z"#,options:.regularExpression) != nil
  }

  private func inventory(_ lease: Evidence) throws -> Inventory.Model {
    let data = try exchange("list", nil)
    guard data.count <= 1_048_576, let list = try? JSONDecoder().decode(Inventory.self,from:data),
          list.models.count <= 2048 else { throw Self.unreachable }
    let matches = list.models.filter { $0.key == lease.model }
    guard matches.count == 1, let model = matches.first, model.size_bytes > 0,
          model.size_bytes <= lease.requiredBytes,
          !list.models.contains(where: { $0.key != lease.model && !$0.loaded_instances.isEmpty }) else {
      throw Self.blocked
    }
    return model
  }

  func preview(_ change: FleetChange, policy: FleetPolicy, now: Int) throws -> FleetEffect {
    let evidence = try lease()
    guard evidence.valid(for:change), evidence.machineID == policy.machineID,
          evidence.issued <= now, evidence.expires > now + 35 else { throw Self.blocked }
    let model = try inventory(evidence)
    if change.operation == .load {
      guard model.loaded_instances.isEmpty else { throw Self.blocked }
      return FleetEffect(before:"unloaded", after:"loaded", runtime:evidence)
    }
    guard model.loaded_instances.count == 1, let prior = model.loaded_instances.first,
          prior.id == evidence.instance, prior.config.context_length == evidence.context else { throw Self.blocked }
    return FleetEffect(before:"loaded", after:"unloaded", recovery:.init(operation:.load,value:evidence.model),
                       runtime:evidence)
  }

  func apply(_ ticket: FleetTicket, current: () -> Int) throws -> String {
    guard let evidence = ticket.effect.runtime, evidence.machineID == ticket.target,
          evidence.valid(for:ticket.change), evidence.expires > current() + 30, try lease() == evidence else {
      throw Self.blocked
    }
    let load = ticket.change.operation == .load
    let fields: [String:Any] = load
      ? ["model":evidence.model, "context_length":evidence.context, "echo_load_config":true]
      : ["instance_id":evidence.instance ?? ""]
    let body = try JSONSerialization.data(withJSONObject:fields)
    guard current() < ticket.expires else { throw Self.blocked }
    let data = try exchange(load ? "load" : "unload", body)
    guard data.count <= 1_048_576, let reply = try? JSONDecoder().decode(Result.self,from:data),
          !load || reply.status == "loaded",
          Self.validModel(reply.instance_id) else { throw Self.unreachable }
    let after = try inventory(evidence)
    if load {
      guard after.loaded_instances.count == 1, let instance = after.loaded_instances.first,
            instance.id == reply.instance_id, instance.config.context_length == evidence.context else { throw Self.blocked }
    } else {
      guard reply.instance_id == evidence.instance, after.loaded_instances.isEmpty else { throw Self.blocked }
    }
    return reply.instance_id
  }
}

#if !os(Linux) && (canImport(FoundationNetworking) || canImport(Darwin))
/// One bounded request to one fixed loopback service. No cookie storage,
/// redirects, authentication forwarding, inference calls or transport retries.
private final class FleetRuntimeHTTP: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private let done = DispatchSemaphore(value:0)
  private let limit = 1_048_576
  // The single serial URLSession delegate publishes these values once via done.
  private var bytes = Data()
  private var success = false
  private var tooLarge = false

  func send(_ operation: String, body: Data?) throws -> Data {
    let suffix = operation == "list" ? "" : "/" + operation
    guard let url = URL(string:"http://127.0.0.1:1234/api/v1/models" + suffix) else { throw FleetRuntime.blocked }
    let maximum: TimeInterval = body == nil ? 4 : 20
    let conf = URLSessionConfiguration.ephemeral
    conf.httpCookieStorage = nil
    conf.urlCredentialStorage = nil
    conf.urlCache = nil
    conf.connectionProxyDictionary = [:]
    conf.timeoutIntervalForResource = maximum
    conf.timeoutIntervalForRequest = maximum
    let session = URLSession(configuration:conf,delegate:self,delegateQueue:nil)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url:url)
    request.httpMethod = body == nil ? "GET" : "POST"
    request.httpBody = body
    request.setValue("application/json", forHTTPHeaderField:"Accept")
    if body != nil { request.setValue("application/json",forHTTPHeaderField:"Content-Type") }
    session.dataTask(with:request).resume()
    guard done.wait(timeout:.now() + maximum) == .success, success else { throw FleetRuntime.unreachable }
    return bytes
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    guard !tooLarge, bytes.count <= limit - data.count else { tooLarge = true; dataTask.cancel(); return }
    bytes.append(data)
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    if let http = task.response as? HTTPURLResponse {
      success = !tooLarge && error == nil && (200..<300).contains(http.statusCode)
    }
    done.signal()
  }
}
#endif
