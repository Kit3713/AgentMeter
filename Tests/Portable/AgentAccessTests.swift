import Foundation
import XCTest
import AgentMeterCore
@testable import AgentMeterEngine

final class AgentAccessTests:XCTestCase {
  func testKnownFolderHelperNeverReadsAnAccountOnOtherPlatforms() {
    XCTAssertEqual(am_access_local_data(nil,0),0)
    #if !os(Windows)
    var bytes = [UInt16](repeating:42,count:16)
    let count = bytes.withUnsafeMutableBufferPointer { am_access_local_data($0.baseAddress,$0.count) }
    XCTAssertEqual(count,0)
    XCTAssertTrue(bytes.allSatisfy { $0 == 42 })
    #endif
  }

  private func isolated(_ work:(URL) throws -> Void) throws {
    try FleetFixtures.isolated {
      let folder = support.appendingPathComponent("AgentAccess",isDirectory:true)
      try AgentAccess.$testDirectory.withValue(folder) { try work(folder) }
    }
  }

  private func history() throws -> [ObjectMap] {
    let result = try AgentAccess.status()
    XCTAssertEqual(result["historyAvailable"] as? Bool,true)
    return try XCTUnwrap(result["events"] as? [ObjectMap])
  }

  func testReadOnlyDefaultAndDesktopOnlyPolicy() throws {
    try isolated { folder in
      let clean = try AgentAccess.status(summary:true)
      XCTAssertEqual(clean["configured"] as? Bool,false)
      XCTAssertEqual(clean["mode"] as? String,"allow")
      XCTAssertEqual(clean["recording"] as? Bool,false)
      XCTAssertNil(clean["events"])
      try AgentAccess.cli(["glance","--machine","example"])
      try AgentAccess.authorize(.init(source:"mcp",scope:"fleet",verb:"activity_days"))
      XCTAssertFalse(fm.fileExists(atPath:folder.path))

      func request(_ args:[String],_ payload:ObjectMap,cli:Bool = false) throws -> ObjectMap {
        let data = try JSONSerialization.data(withJSONObject:[
          "schema":1,"args":args,"payload":payload,"context":ObjectMap(),"cli":cli
        ] as ObjectMap)
        return try EngineBridge.reply(data)
      }
      let setup:ObjectMap = ["mode":"noAutomation","recording":true,"clear":false,
                             "expectedMode":"allow","expectedRecording":false]
      XCTAssertFalse(EngineRouter.handles(["agent-access"]))
      XCTAssertThrowsError(try request(["agent-access"],setup,cli:true))
      XCTAssertThrowsError(try request(["agent-access"],["mode":"allow","recording":1]))
      XCTAssertThrowsError(try request(["agent-access"],["mode":"unknown","recording":false]))
      let saved = try request(["agent-access"],setup)
      XCTAssertNil(saved["events"])
      XCTAssertEqual(saved["mode"] as? String,"noAutomation")
      XCTAssertThrowsError(try request(["agent-access"],setup))
      XCTAssertThrowsError(try request(["agent-access-check"],["arguments":["brief"]]))
      XCTAssertFalse(AgentAccess.collectorOutput())
      for args in [["summary"],["--json"],["--machines"],["report","--name","another"],
                   ["--report","remote","--snapshot"],["--scan","--json"],["power","--fleet"],
                   ["--statusline","--machines"],["--version","--report","host"],
                   ["manage","inspect","peer","doctor"],["--json","--filter","--help"]] {
        XCTAssertThrowsError(try AgentAccess.cli(args))
      }
      for args in [["--help"],["--version"],["help","glance"],["doctor","--help"],["statusline"],
                   ["mcp"],["fleet","watch","--history"],["manage","serve","actor"]] {
        XCTAssertNoThrow(try AgentAccess.cli(args))
      }
      // A restricted caller can still see the public tool schema. Native
      // in-process renders remain available without going through the CLI.
      XCTAssertFalse(AgentTools.catalog.isEmpty)
      XCTAssertNoThrow(try EngineRouter.query(["glance","--json"]))
      XCTAssertNil(try request(["agent-access"],["summary":true])["events"])
    }
  }

  func testSameMCPConnectionHonorsRestrictionAndDoesNotWriteWatchdog() throws {
    try isolated { _ in
      let now = epoch()
      var server = AgentPlugin()
      func request(_ method:String,_ args:ObjectMap) throws -> ObjectMap {
        let packet:ObjectMap = ["jsonrpc":"2.0","id":8,"method":method,"params":args]
        let reply = try server.reply(JSONSerialization.data(withJSONObject:packet),now:now)
        return try XCTUnwrap(reply?["result"] as? ObjectMap)
      }
      _ = try AgentAccess.configure(mode:"allow",recording:true)
      _ = try request("initialize",["protocolVersion":"2025-11-25"])
      let list:ObjectMap = ["name":"watchdogs"]
      XCTAssertEqual(try request("tools/call",list)["isError"] as? Bool,false)
      _ = try AgentAccess.configure(mode:"noMCP",recording:true)
      XCTAssertNotNil(try request("tools/list",[:])["tools"])
      XCTAssertEqual(try request("tools/call",list)["isError"] as? Bool,true)
      let create:ObjectMap = ["name":"set_watchdog","arguments":["duration":"2h"]]
      XCTAssertEqual(try request("tools/call",create)["isError"] as? Bool,true)
      let fleet:ObjectMap = ["name":"plans","arguments":["machine":"sensitive-host"]]
      let blocked = try request("tools/call",fleet)
      XCTAssertNil(blocked["structuredContent"])
      XCTAssertEqual(blocked["isError"] as? Bool,true)
      XCTAssertTrue(try TimerStore.rows(now:now).isEmpty)
      try AgentAccess.cli(["glance","--fleet"])
      _ = try AgentAccess.configure(mode:"allow",recording:true)
      XCTAssertEqual(try request("tools/call",list)["isError"] as? Bool,false)
      let rows = try history()
      XCTAssertEqual(rows.count,4)
      XCTAssertEqual(rows.compactMap { $0["count"] as? Int }.sorted(),[1,1,2,2])
      XCTAssertEqual(Set(rows.compactMap { $0["scope"] as? String }),["local","machine","fleet"])
    }
  }

  func testStreamRevocationAndRetainedCounts() throws {
    try isolated { folder in
      let flags = ["--watch","--json","--samples","2"]
      let args = ["glance"] + flags
      _ = try AgentAccess.configure(mode:"allow",recording:true)
      try AgentAccess.cli(args)
      var lines = 0
      XCTAssertThrowsError(try GlanceCommand.watch(flags,check:{ try AgentAccess.cli(args,repeatSample:true) },
        pause:{ _ in },send:{ _ in
          lines += 1
          _ = try AgentAccess.configure(mode:"noAutomation",recording:true)
        }))
      XCTAssertEqual(lines,1)
      XCTAssertEqual(try history().count,2)
      _ = try AgentAccess.configure(mode:"noAutomation",recording:false)
      XCTAssertThrowsError(try AgentAccess.cli(args))
      XCTAssertEqual(try history().compactMap { $0["count"] as? Int },[1,1])
      _ = try AgentAccess.configure(mode:"noAutomation",recording:false,clear:true)
      XCTAssertTrue(try history().isEmpty)
      XCTAssertFalse(try fm.contentsOfDirectory(atPath:folder.path).contains { $0.hasPrefix("hour-") })
      XCTAssertThrowsError(try AgentAccess.cli(args))
    }
  }

  func testRollingBoundMinimalStorageAndNoCallerStrings() throws {
    try isolated { folder in
      let now = 1_800_000_000
      _ = try AgentAccess.configure(mode:"allow",recording:true)
      let request = AgentAccess.Request(source:"mcp",scope:"machine",verb:"unrecognized-private")
      for offset in 0..<25 {
        try AgentAccess.authorize(request,now:now + 3600 * offset)
      }
      let last = now + 24 * 3600
      for _ in 0..<70 { try AgentAccess.authorize(request,now:last) }
      let records = try AgentAccessJournal.events(now:last,in:folder)
      XCTAssertEqual(records.count,24)
      XCTAssertEqual(records.first?["count"] as? Int,60)
      XCTAssertEqual(records.last?["hour"] as? Int,now + 3600)
      XCTAssertTrue(try AgentAccessJournal.events(now:last + 24 * 3600,in:folder).isEmpty)
      try AgentAccess.cli(["glance","--machine","sensitive-host","--path","/home/private-user"])
      let files = try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)
      XCTAssertEqual(files.filter { $0.lastPathComponent.hasPrefix("hour-") }.count,24)
      for file in files {
        let bytes = try Data(contentsOf:file)
        XCTAssertLessThanOrEqual(bytes.count,512)
        let text = String(decoding:bytes,as:UTF8.self)
        for marker in ["unrecognized","sensitive-host","private-user","--machine","--path","glance",folder.path] {
          XCTAssertFalse(text.contains(marker))
        }
        #if !os(Windows)
        let permissions = try fm.attributesOfItem(atPath:file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue,0o600)
        #endif
      }
      #if !os(Windows)
      let permissions = try fm.attributesOfItem(atPath:folder.path)[.posixPermissions] as? NSNumber
      XCTAssertEqual(permissions?.intValue,0o700)
      #endif
    }
  }

  func testInvalidPolicyNeverDefaultsToAllow() throws {
    try isolated { folder in
      _ = try AgentAccess.configure(mode:"noAutomation",recording:false)
      let file = folder.appendingPathComponent("policy.json")
      for raw in ["{}","x",String(repeating:"x",count:259),
                  #"{"mode":"allow","recording":false,"version":9}"#] {
        try AgentAccessFiles.replace(Data(raw.utf8),at:file)
        XCTAssertThrowsError(try AgentAccess.cli(["summary"]))
        XCTAssertThrowsError(try AgentAccess.authorize(.init(source:"mcp",scope:"local",verb:"plans")))
        XCTAssertFalse(AgentAccess.collectorOutput())
      }
      try fm.removeItem(at:file)
      XCTAssertThrowsError(try AgentAccess.cli(["summary"]))
      #if !os(Windows)
      let decoy = folder.appendingPathComponent("decoy")
      try AgentAccessFiles.replace(JSONEncoder().encode(AgentAccess.Policy()),at:decoy)
      try fm.createSymbolicLink(at:file,withDestinationURL:decoy)
      XCTAssertThrowsError(try AgentAccess.cli(["summary"]))
      XCTAssertThrowsError(try AgentAccess.configure(mode:"allow",recording:true))
      try fm.removeItem(at:file)
      try fm.linkItem(at:decoy,to:file)
      XCTAssertThrowsError(try AgentAccess.cli(["summary"]))
      #endif
    }
  }

  func testControllerUsesOnlyTheReportedVersion() throws {
    try isolated { _ in
      let now = 1_800_000_000
      try FleetHub.add(FleetPeer(host:"studio",windows:false,models:false))
      var report = FleetFixtures.report("studio",now-10,id:nil)
      report.agentMeterVersion = "0.9.7"
      let url = MachineReport.direct.appendingPathComponent(report.id + MachineReport.suffix)
      try HubRole.write(JSONEncoder().encode(report),url)
      func note(at stamp:Int) throws -> String {
        let response = try EngineRouter.query(["manage","list","--dashboard","--selected","studio","--json"],now:stamp)
        let machine = try XCTUnwrap((response["dashboard"] as? [ObjectMap])?.first { $0["host"] as? String == "studio" })
        XCTAssertNil(machine["recording"])
        XCTAssertNil(machine["events"])
        return try XCTUnwrap(machine["agentAccess"] as? String)
      }
      let supported = try note(at:now)
      XCTAssertTrue(supported.contains("supports CLI"))
      _ = try AgentAccess.configure(mode:"noAutomation",recording:true)
      XCTAssertEqual(try note(at:now),supported)
      XCTAssertTrue(try note(at:now+900).contains("unconfirmed"))
      report.agentMeterVersion = "0.9.6"
      try HubRole.write(JSONEncoder().encode(report),url)
      XCTAssertTrue(try note(at:now).contains("Update this machine"))
      XCTAssertTrue(AgentAccess.remoteRequirement(version:nil,fresh:true).contains("unconfirmed"))
    }
  }
}
