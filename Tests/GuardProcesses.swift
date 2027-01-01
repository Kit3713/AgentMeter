// A standalone test peer, never part of a shipped product. The fixture has
// no SSH credentials, no live profile and no command for reading notices.
#if GUARD_PROCESS_TEST && (os(macOS) || os(Linux))
import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif
@testable import AgentMeterEngine

@main struct GuardProcesses {
  static let viewer = String(repeating:"b",count:32)
  static func send(_ text:String) {
    FileHandle.standardOutput.write(Data((text+"\n").utf8))
  }
  static func main() {
    do {
      guard let fixture = try EngineContext.fixture(),
            fixture.home.lastPathComponent.hasPrefix("am-guard-process-"),
            let raw = realpath(fixture.home.path,nil), getuid() != 0 else { throw FleetOperator.denied }
      defer { free(raw) }
      let root = URL(fileURLWithPath:String(cString:raw),isDirectory:true)
      let context = EngineContext(home:root,support:root.appendingPathComponent("data"),sources:[],quotasOnly:true)
      try EngineContext.$active.withValue(context) { try run() }
    } catch { send("unavailable"); exit(2) }
  }

  static func run() throws {
    let args = CommandLine.arguments
    guard StorageDevices.isolated, (3...4).contains(args.count), GuardPublicKey.validPin(args[2]),
          let policy = try FleetPolicy.load(), policy.grants.count == 1, policy.grants[viewer] != nil else {
      throw FleetOperator.denied
    }
    if args[1] == "collect" && args.count == 3 {
      guard Aggregator.claim() else { send("occupied"); return }
      #if os(Linux)
      let scope:GuardOptions = .access
      #else
      let scope:GuardOptions = []
      #endif
      let reporter = try GuardReporter(pin:args[2],options:scope)
      defer { reporter.stop() }
      send("ready")
      while let command = readLine(),command == "measure" {
        // CPU time for this entire process, including the test control pipe.
        send(String(Double(clock()) / Double(CLOCKS_PER_SEC)))
      }
      return
    }
    guard args[1] == "check" else { throw FleetOperator.denied }
    let request = FleetRequest(kind:.privateReview,id:FleetID.make(),actor:viewer,target:policy.machineID,
                               at:epoch(),alertPin:args[2],alertCheck:args.count == 4 ? args[3] : nil)
    let input = try FleetRequest.read(request.command(),actor:viewer)
    let reply = try FleetExchange.answer(input,boundActor:viewer,now:epoch())
    guard reply.matches(request,now:epoch()),reply.alertEnvelope != nil else { throw FleetOperator.denied }
    send(String(decoding:try JSONEncoder().encode(reply),as:UTF8.self))
  }
}
#endif
