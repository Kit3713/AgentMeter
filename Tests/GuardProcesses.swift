// A standalone test peer, never part of a shipped product. The fixture has
// no SSH credentials, no live profile and no command for reading notices.
#if GUARD_PROCESS_TEST && (os(macOS) || os(Linux))
import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
import AgentMeterCore
#endif
@testable import AgentMeterEngine

@main struct GuardProcesses {
  static let viewer = String(repeating:"b",count:32)
  static func send(_ text:String) {
    FileHandle.standardOutput.write(Data((text+"\n").utf8))
  }

  // Inspect this fixture process only. Process-accounted I/O never
  // establishes drive-wide or physical flash writes.
  static func measurement() throws {
    let memory:UInt64, written:UInt64
    #if os(Linux)
    func field(_ path:String,_ name:String) throws -> UInt64 {
      let stream = try FileHandle(forReadingFrom:URL(fileURLWithPath:path))
      defer { try? stream.close() }
      guard let data = try stream.read(upToCount:32_768) else { throw FleetOperator.denied }
      let contents = String(decoding:data,as:UTF8.self)
      guard let line = contents.split(separator:"\n").first(where:{ $0.hasPrefix(name+":") }),
            let number = line.split(whereSeparator:{ $0.isWhitespace }).dropFirst().first,
            let value = UInt64(number) else { throw FleetOperator.denied }
      return value
    }
    memory = try field("/proc/self/status","VmRSS")*1024
    written = try field("/proc/self/io","write_bytes")
    #else
    var usage = AMMacTaskCounters()
    guard am_mac_task_counters(getpid(),false,&usage) else { throw FleetOperator.denied }
    memory = usage.ri_phys_footprint
    written = usage.ri_diskio_byteswritten
    #endif
    let seconds = Double(clock()) / Double(CLOCKS_PER_SEC)
    send("\(seconds) \(memory) \(written)")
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
    let extended = args[1] == "measure-cost"
    if (extended || args[1] == "collect") && args.count == 3 {
      guard Aggregator.claim() else { send("occupied"); return }
      if extended {
        send("control")
        // Warm the same instrumentation that is used in both intervals.
        for _ in 0..<3 {
          guard readLine() == "measure" else { throw FleetOperator.denied }
          try measurement()
        }
        guard readLine() == "arm" else { throw FleetOperator.denied }
      }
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
        if extended { try measurement() }
        else { send(String(Double(clock()) / Double(CLOCKS_PER_SEC))) }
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
