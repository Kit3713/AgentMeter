// Standalone Linux QA only. No CLI entry point or production provider alias.
#if os(Linux)
import Foundation
import Glibc
@testable import AgentMeterEngine

private func stop(_ reason:String, skip:Bool = false) -> Never {
  print(skip ? "SKIP" : "FAIL",reason)
  exit(skip ? 77 : 1)
}

private func run() throws {
  guard CommandLine.arguments.count == 2 else { stop("Expected the fixture runner") }
  if CommandLine.arguments[1] == "--check" {
    guard try StorageLinuxAccounting.writes("8:0 wbytes=7\n")["8:0"] == 7 else { stop("Wrong engine") }
    print("READY")
    return
  }
  let files = FileManager.default, root = files.currentDirectoryPath
  let env = ProcessInfo.processInfo.environment
  guard CommandLine.arguments[1] == "--fixture", getuid() == geteuid(), getuid() != 0,
        env["AGENTMETER_TEST_HOME"] == root, files.fileExists(atPath:".agentmeter-test"),
        files.fileExists(atPath:"prime.done"), !files.fileExists(atPath:"begin"),
        let unit = env["AMQA_SCOPE"],
        unit.range(of:#"\Aamqa-[0-9a-f]{16}\.(scope|service)\z"#,options:.regularExpression) != nil
  else { stop("Expected an isolated worker fixture") }

  // Validate only the three known PIDs. Never enumerate a user's processes.
  var reader = StorageLinuxReader.live(LinuxProbe())
  var rows = [ImpactRow]()
  var group:String?
  for (role,name) in [("agent","amqa-agent"),("build","amqa-build"),("compiler","amqa-compile")] {
    let text = try String(contentsOfFile:role+".pid",encoding:.utf8)
    guard let pid = Int32(text), pid > 1, text == String(pid),
          let record = reader.current(Int(pid)), record.name == name, record.born > 0,
          rows.last.map({ $0.id == record.parent }) ?? true,
          try files.destinationOfSymbolicLink(atPath:"/proc/\(pid)/exe") == root+"/"+name else {
      stop("Worker identity changed")
    }
    let path = try StorageLinuxAccounting.path(reader.read("/proc/\(pid)/cgroup"))
    guard path.hasSuffix("/"+unit), group == nil || group == path else { stop("Worker is outside the disposable group") }
    group = path
    rows.append(ImpactRow(born:record.born,id:record.pid,parent:record.parent,root:rows.first?.id ?? record.pid,
                          name:name,provider:"Fixture",child:!rows.isEmpty,cpu:nil,memory:nil,read:nil,written:nil))
  }

  let gate = StorageAuditGate()
  guard gate.begin() else { stop("Busy") }
  defer { _ = gate.cancelled(finish:true) }
  // Omitting a single verified child must reject the entire group.
  let mixed = reader.measure(rows:Array(rows.dropLast()),seconds:1,gate:gate)
  if ["denied","unavailable"].contains(mixed.state) { stop("No usable whole disks or cgroup counters",skip:true) }
  guard mixed.state == "no-targets", mixed.groupsExcluded == 1, mixed.groupBytes == nil else {
    stop("An incomplete selection was accepted")
  }

  // Trigger writes only after the real initial membership and disk snapshot.
  let pause = reader.pause
  var began = false
  reader.pause = { seconds in
    if !began {
      do { try Data().write(to:URL(fileURLWithPath:"begin"),options:.withoutOverwriting) }
      catch { stop("Could not start fixture") }
      began = true
    }
    pause(seconds)
  }
  let result = reader.measure(rows:rows,seconds:2,gate:gate)
  guard began else {
    guard let group, let stats = try? reader.read("/sys/fs/cgroup"+group+"/io.stat") else {
      stop("No readable io.stat for this group",skip:true)
    }
    if stats.isEmpty { stop("Empty io.stat after priming the scratch disk",skip:true) }
    stop("No stable io.stat baseline",skip:true)
  }
  guard ["agent","build","compiler"].allSatisfy({ files.fileExists(atPath:$0+".done") })
  else { stop("Payload did not finish inside the sample",skip:true) }
  guard let charged = result.groupBytes, let host = result.diskBytes else {
    stop("No comparable group and whole-disk deltas",skip:true)
  }
  let json = result.json(seconds:2,now:1)
  guard ["reported","partial"].contains(result.state), result.groupsMeasured == 1,
        result.groupsExcluded == 0, result.processesUnavailable == 0, result.disksMeasured > 0,
        (2000...3500).contains(result.elapsedMs ?? 0), charged >= 0, charged <= host,
        json["aiWriteBytes"] is NSNull, json["directWriteBytes"] is NSNull, json["childWriteBytes"] is NSNull
  else { stop("Invalid group-only result") }
  // Some filesystems charge delayed writeback elsewhere. Metadata alone
  // must not be mistaken for successful accounting of the fixture payload.
  guard charged >= 14 * 65536 else { stop("Insufficient group writeback charged in this window",skip:true) }
  print("PASS",result.state,"groupBytes",charged,"elapsedMs",result.elapsedMs ?? 0)
}

do { try run() }
catch StorageLinuxAccounting.Failure.denied { stop("Counter access denied",skip:true) }
catch StorageLinuxAccounting.Failure.unsupported { stop("Unified cgroups required",skip:true) }
catch { stop("Could not verify fixture") }
#endif
