import Foundation
import XCTest
import AgentMeterCore
@testable import AgentMeterEngine

final class FleetSetupTests:XCTestCase {
  private func script(_ plan:RemoteSetup) throws -> String {
    let value = try XCTUnwrap(plan.command)
    guard plan.os == "windows" else { return value }
    let prefix = "powershell.exe -NoProfile -NonInteractive -EncodedCommand "
    XCTAssertTrue(value.hasPrefix(prefix))
    XCTAssertLessThan(value.utf8.count,8191)
    let data = try XCTUnwrap(Data(base64Encoded:String(value.dropFirst(prefix.count))))
    return try XCTUnwrap(String(data:data,encoding:.utf16LittleEndian))
  }

  func testHistoryNeedsAReviewedStartupChoice() throws {
    for os in ["linux","macos","windows"] {
      let base = ["setup","test-server","--os",os]
      for invalid in [["--history"],["--install","--history"],["--start","--history","--history"]] {
        XCTAssertThrowsError(try RemoteSetup.response(base+invalid))
      }
      let plain = try RemoteSetup.response(base+["--start"])
      XCTAssertFalse((plain["plan"] as? String ?? "").contains("watch --history"))
      let result = try RemoteSetup.response(base+["--install","--start","--history"])
      XCTAssertEqual(result["applied"] as? Bool,false)
      let preview = try XCTUnwrap(result["plan"] as? String)
      XCTAssertTrue(preview.contains("fleet watch --history"))
      XCTAssertTrue(preview.contains("minute resource readings"))
      XCTAssertTrue(preview.contains("no new access"))
      XCTAssertTrue(preview.contains(os=="macos" ? "CLI helper":"CLI only"))
      XCTAssertEqual((result["viewing"] as? ObjectMap)?["registeredBySetup"] as? Bool,false)
    }
    XCTAssertNil(RemoteSetup(host:"test-server",history:true).command)
    XCTAssertNil(RemoteSetup(host:"bad alias",start:true,history:true).command)
    XCTAssertNil(RemoteSetup(host:"test-server",peer:"bad alias",start:true,history:true).command)
  }

  func testStartupUsesOnlyTheSelectedCLIAndKeepsLegacyABI() throws {
    var old = [CChar](repeating:0,count:8192)
    XCTAssertEqual(am_setup(&old,old.count,"linux","server","","",0,0,0,0,0,1),1)
    XCTAssertEqual(String(cString:old),RemoteSetup(host:"server",start:true).command)
    XCTAssertEqual(am_setup_with_history(&old,16,"linux","server","","",0,0,0,0,0,1,1),0)
    XCTAssertEqual(am_setup_with_history(&old,old.count,"linux","server","","",0,0,0,0,0,0,1),0)
    let full = String(repeating:"a",count:32)
    for os in ["linux","macos","windows"] {
      let old = try script(RemoteSetup(host:"server",os:os,start:true))
      XCTAssertFalse(old.contains("--history"))
      let start = try script(RemoteSetup(host:"server",os:os,start:true,history:true))
      for term in ["https://","fleet add","fleet hub","manage grant","sudo","--share","--phone","--models"] {
        XCTAssertFalse(start.contains(term),term)
      }
      let all = try script(RemoteSetup(host:"server",os:os,hub:"hub",peer:full,install:true,
                                       phone:true,share:true,link:true,windows:true,start:true,history:true))
      XCTAssertTrue(all.contains("SHA256SUMS"))
      if os=="windows" {
        XCTAssertTrue(all.contains("Windows-x64-CLI.zip"))
        XCTAssertTrue(start.contains("-Argument 'fleet watch --history'"))
        XCTAssertTrue(start.contains("-RunLevel Limited"))
        XCTAssertLessThan(try XCTUnwrap(all.range(of:"Get-ScheduledTask")?.lowerBound),
                          try XCTUnwrap(all.range(of:"Invoke-WebRequest")?.lowerBound))
      } else if os=="linux" {
        XCTAssertTrue(all.contains("Linux-x86_64-CLI.tar.gz"))
        XCTAssertFalse(all.contains("AppImage"))
        XCTAssertTrue(start.contains("ExecStart=$launcher fleet watch --history"))
        XCTAssertTrue(start.contains("systemctl --user"))
      } else {
        XCTAssertTrue(all.contains("Contents/Helpers/agentmeter"))
        XCTAssertTrue(start.contains("ProgramArguments.3 -json '\"--history\"'"))
      }
    }
  }

  #if os(macOS) || os(Linux)
  // Only exercise an existing synthetic CLI. No installer, user manager,
  // network client, profile or running collector participates in this test.
  func testLinuxHistoryUnitPreservesLauncherAndRefusesExistingServices() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("Setup " + UUID().uuidString)
    let bin = root.appendingPathComponent(".local/bin")
    let unit = root.appendingPathComponent(".config/systemd/user/agentmeter-fleet.service")
    let lock = root.appendingPathComponent(".local/share/AgentMeter/FleetWatcher.lock")
    try FileManager.default.createDirectory(at:bin,withIntermediateDirectories:true)
    defer { try? FileManager.default.removeItem(at:root) }
    func stub(_ name:String,_ body:String) throws {
      let file = bin.appendingPathComponent(name)
      try ("#!/bin/sh\nset -eu\n"+body+"\n").write(to:file,atomically:true,encoding:.utf8)
      try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:file.path)
    }
    try stub("uname","echo Linux")
    try stub("flock",#"test "$*" = "-n 9" && test "$LOCKED" = 0"#)
    try stub("systemctl","""
      case "$*" in
        '--user show -p LoadState --value agentmeter-fleet.service') echo "$LOAD_STATE" ;;
        '--user daemon-reload'|'--user enable --now agentmeter-fleet.service'|'--user is-active --quiet agentmeter-fleet.service')
          echo "$*" >> "$HOME/calls" ;;
        *) exit 94 ;;
      esac
      """)
    #if os(macOS)
    try stub("ln",#"test "$1" = -T && test ! -L "$3" && test ! -e "$3" || exit 94; /bin/ln "$2" "$3""#)
    #endif
    try stub("launcher","""
      case "$*" in
        '--version --json') echo '{}' ;;
        'fleet --help') echo "$GUIDE" ;;
        *) exit 94 ;;
      esac
      """)
    let cli = bin.appendingPathComponent("agentmeter")
    try FileManager.default.createSymbolicLink(atPath:cli.path,withDestinationPath:"launcher")
    let command = try script(RemoteSetup(host:"fixture",start:true,history:true))
    func run(_ state:String="not-found",_ guide:String="fleet watch [--history]",locked:Bool=false) throws -> Int32 {
      let process = Process()
      process.executableURL = URL(fileURLWithPath:"/bin/sh")
      process.currentDirectoryURL = root
      process.environment = ["HOME":root.path,"PATH":bin.path+":/usr/bin:/bin","LOAD_STATE":state,
                             "GUIDE":guide,"LOCKED":locked ? "1":"0"]
      process.arguments = ["-c",command]
      process.standardOutput = FileHandle.nullDevice
      try process.run()
      process.waitUntilExit()
      return process.terminationStatus
    }
    XCTAssertEqual(try run("loaded"),42)
    XCTAssertEqual(try run(""),46)
    XCTAssertEqual(try run("not-found","fleet watch"),45)
    try FileManager.default.createDirectory(at:lock.deletingLastPathComponent(),withIntermediateDirectories:true)
    try Data().write(to:lock)
    XCTAssertEqual(try run(locked:true),42)
    XCTAssertFalse(FileManager.default.fileExists(atPath:unit.path))
    XCTAssertEqual(try run(),0)
    let text = try String(contentsOf:unit,encoding:.utf8)
    XCTAssertTrue(text.contains("ExecStart=%h/.local/bin/agentmeter fleet watch --history\n"))
    XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath:cli.path),"launcher")
    XCTAssertEqual(try run(),42)
    XCTAssertEqual(try String(contentsOf:unit,encoding:.utf8),text)
    try FileManager.default.removeItem(at:unit)
    try FileManager.default.createSymbolicLink(atPath:unit.path,withDestinationPath:"missing")
    XCTAssertEqual(try run(),42)
    XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath:unit.path),"missing")
    XCTAssertEqual(try String(contentsOf:root.appendingPathComponent("calls"),encoding:.utf8)
      .split(separator:"\n").count,3)
  }
  #endif
}
