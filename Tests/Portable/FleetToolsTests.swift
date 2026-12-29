import Foundation
import XCTest
@testable import AgentMeterEngine

final class FleetToolsTests:XCTestCase {
  typealias Opts = FleetControlCommand.Options
  private let now = 1_798_000_000
  private let live = ["--source","live"]

  private func grant(_ context:EngineContext,_ owner:String,_ scopes:String,at:Int? = nil) throws {
    let action = ["grant",owner,"--role","observer","--allow",scopes,"--hours","1","--apply"]
    _ = try EngineContext.$active.withValue(context) {
      try FleetControlCommand.run(action,now:at ?? now)
    }
  }

  private func pair(_ body:(EngineContext,String,String,@escaping FleetExchange.Transport) throws -> Void) throws {
    try FleetDetailFixture.paired(now:now) { remote,owner,target,send in
      let peer = FleetPeer(host:"studio",windows:false,models:false)
      #if os(Windows)
      throw XCTSkip("The portable paired fixture supplies a Unix route. Windows uses the packaged CLI checks.")
      #else
      var machine = MachineReport(name:"studio",platform:FleetInspection.platformName,sample:FleetFixtures.impact(now))
      machine.machineID = target
      try FleetHub.save(machine,for:peer)
      try EngineContext.$active.withValue(remote) {
        let db = try Archive(write:true)
        let fact = Fact(time:now-70,source:1,model:"private-model",session:"CC-private-session",
                        counts:Counts(fresh:8,cached:4,output:5))
        var impact = FleetFixtures.impact(now-60)
        impact.load.direct = 5
        impact.load.children = 145
        impact.load.diskWrite = 200
        impact.thresholds = ResourceThresholds(cpu:40,memory:22,writes:77)
        impact.includeChildren = true
        var saved = impact.storageReading()
        let id = StorageWork.Identity(provider:"Codex",chain:["codex","private-shell","cargo","rustc"],
                                      run:"cafefeed11223344",anchor:2,session:"c0dec0dec0dec0de",job:nil,folder:nil)
        saved.storage?.work = [StorageWork(id:id,first:now-61,last:now-60,write:145,read:0,count:1,peak:29,peakAt:now-60)]
        saved.storage?.linuxTaskIO = true
        try db.save([("private-entry",fact)],changes:[:],samples:[saved])
        try db.saveCoverage(IndexResult(now:now-60),changed:true)
        let a = Agent(id:"CC-private-session",provider:1,model:"private-model",last:now-70,counts:fact.counts,running:true)
        var amounts = Array(repeating:Counts(),count:sources.count)
        amounts[1] = fact.counts
        let meter = Meter(updated:now,today:amounts,week:amounts,recent:[a],perMinute:1,projectedHour:60,
                          limits:[],exhaust:[:],days:[:],models:[:],problems:["private-note"])
        try JSONEncoder().encode(meter).write(to:cache)
        try JSONEncoder().encode(impact).write(to:Impact.file)
      }
      try body(remote,owner,target,send)
      #endif
    }
  }
  private func checked(_ response:ObjectMap,file:StaticString = #filePath,line:UInt = #line) throws {
    let wire = String(decoding:try JSONSerialization.data(withJSONObject:response),as:UTF8.self)
    for marker in ["private-", "cafefeed11223344", "c0dec0dec0dec0de", "controller-command", "localTag", "serial_number", "credential"] {
      XCTAssertFalse(wire.contains(marker),marker,file:file,line:line)
    }
    let ui = try XCTUnwrap(response["display"] as? ObjectMap,file:file,line:line)
    XCTAssertNotNil(ui["rows"] as? [ObjectMap],file:file,line:line)
    XCTAssertNotNil(ui["title"] as? String,file:file,line:line)
  }
  func testCatalogAndStrictlyTypedInput() throws {
    try FleetFixtures.isolated {
      let catalog = try FleetControlCommand.run(["tools","--json"],now:now)
      let tools = try XCTUnwrap(catalog["tools"] as? [ObjectMap])
      XCTAssertEqual(Set(tools.compactMap { $0["name"] as? String }),Set(FleetToolQuery.Name.allCases.map(\.rawValue)))
      XCTAssertEqual(catalog["enrolled"] as? Bool,false)
      XCTAssertFalse(fm.fileExists(atPath:FleetToolCache.file.path))
      for entry in FleetToolQuery.Name.allCases {
        XCTAssertTrue(FleetToolQuery(name:entry).valid(at:now),entry.rawValue)
      }
      let bad = [
        ["storage","audit","--start"], ["storage","health","--refresh"], ["storage","health","--import","file"],
        ["storage","footprint","scan"], ["storage","folders","--path","/private"], ["storage","--apply"],
        ["storage","--labels"], ["storage","--since","91d"], ["storage","--until",String(now+60)],
        ["storage","writers","--filter","0123456789abcdef"], ["storage","writers","--filter-by","tool","--filter","rustc"],
        ["analytics","--metric","api-microusd"], ["analytics","--by","command"], ["index","restore"], ["finance","set"],
        ["models","--scan"], ["sources","--labels"], ["lab","devices"], ["query","--model","private-name"],
        ["manage","inspect"], ["discover"], ["local","--disconnect"], ["incidents","ack"], ["storage","--source","automatic"]
      ]
      for args in bad {
        XCTAssertThrowsError(try FleetTools.inspect(Opts(["inspect","studio"]+args),now:now,
          transport:{ _,_ in XCTFail("Attempted I/O"); throw FleetTools.invalid }),args.description)
      }
    }
  }

  func testExplicitGrantRequiredAndNoSideEffectsFromCacheRead() throws {
    try pair { remote,owner,target,send in
      let query = ["inspect","studio","storage","--expected-id",target,"--since","24h"]
      XCTAssertThrowsError(try FleetTools.inspect(Opts(query),now:now,
        transport:{ _,_ in XCTFail("Cache used network"); throw FleetTools.invalid }))
      XCTAssertThrowsError(try FleetTools.inspect(Opts(query+live),now:now,transport:send))
      try grant(remote,owner,"storage")
      let result = try FleetTools.inspect(Opts(query+live),now:now,transport:send)
      try checked(result)
      let summary = try XCTUnwrap(result["summary"] as? ObjectMap)
      XCTAssertEqual(summary["hostWriteBytes"] as? Int,200)
      XCTAssertEqual(summary["aiWriteBytes"] as? Int,150)
      XCTAssertEqual(summary["childWriteBytes"] as? Int,145)
      XCTAssertEqual(summary["directWriteBytes"] as? Int,5)
      let fleet = try XCTUnwrap(result["fleet"] as? ObjectMap)
      XCTAssertEqual(fleet["source"] as? String,"live")
      XCTAssertEqual(fleet["machineID"] as? String,target)
      XCTAssertEqual(fleet["expiresAt"] as? Int,now+3600)
      XCTAssertEqual(fleet["stale"] as? Bool,false)
      let prior = try FleetTools.inspect(Opts(query),now:now+180)
      XCTAssertEqual((prior["fleet"] as? ObjectMap)?["source"] as? String,"cached")
      XCTAssertEqual((prior["fleet"] as? ObjectMap)?["stale"] as? Bool,true)
      XCTAssertThrowsError(try FleetTools.inspect(Opts(["inspect","studio","storage"]),now:now+180))
      XCTAssertThrowsError(try FleetTools.inspect(Opts(query),now:now+3600))
      XCTAssertThrowsError(try FleetTools.inspect(Opts(query+live),now:now+180,transport:send))
      let changed = ["inspect","studio","storage","--expected-id",FleetID.make()]
      XCTAssertThrowsError(try FleetTools.inspect(Opts(changed+live),now:now,
        transport:{ _,_ in XCTFail("Wrong machine"); throw FleetTools.invalid }))
      XCTAssertFalse(fm.fileExists(atPath:remote.support.appendingPathComponent("StorageHealth").path))
      XCTAssertFalse(fm.fileExists(atPath:remote.support.appendingPathComponent("storage-footprint.json").path))
    }
  }

  func testGroupedWritersAndGrantScopedDrilldown() throws {
    try pair { remote,owner,_,send in
      try grant(remote,owner,"storage")
      let base = ["inspect","studio","storage","writers","--since","1h"]
      let groups = FleetToolQuery.Name.writers.groups
      for field in groups {
        let grouped = try FleetTools.inspect(Opts(base+live+["--by",field]),now:now,transport:send)
        try checked(grouped)
        let rows = try XCTUnwrap(grouped["rows"] as? [ObjectMap])
        XCTAssertEqual(rows.count,1,field)
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row["writeBytes"] as? Int,145)
        XCTAssertEqual(row["chain"] as? [String],["codex","Tool 1","cargo","rustc"])
        let token = try XCTUnwrap(row["key"] as? String)
        let options = base + ["--filter-by",field,"--filter",token,"--by","chain"]
        let second = try FleetTools.inspect(Opts(options+live),now:now,transport:send)
        try checked(second)
        let summary = try XCTUnwrap(second["summary"] as? ObjectMap)
        XCTAssertEqual(summary["selectedWriteBytes"] as? Int,145)
        XCTAssertEqual(summary["unlinkedWriteBytes"] as? Int,5)
        XCTAssertEqual((try FleetTools.inspect(Opts(options),now:now)["rows"] as? [ObjectMap])?.count,1)
      }
      let before = try FleetTools.inspect(Opts(base),now:now)
      let key = try XCTUnwrap((before["rows"] as? [ObjectMap])?.first?["key"] as? String)
      try grant(remote,owner,"storage")
      let after = try FleetTools.inspect(Opts(base+live),now:now,transport:send)
      XCTAssertNotEqual((after["rows"] as? [ObjectMap])?.first?["key"] as? String,key)
      XCTAssertThrowsError(try FleetTools.inspect(Opts(base+["--by","tool"]),now:now))
      let empty = try FleetTools.inspect(Opts(base+live+["--filter-by","chain","--filter",key]),now:now,transport:send)
      XCTAssertEqual((empty["rows"] as? [ObjectMap])?.count,0)
      XCTAssertFalse(String(decoding:try Data(contentsOf:FleetToolCache.file),as:UTF8.self).contains("private-"))
    }
  }

  func testGrantedReportsAreBoundedAndPrivacyProjected() throws {
    try pair { remote,owner,_,send in
      try grant(remote,owner,"insights,storage,costs")
      for name in FleetToolQuery.Name.allCases where name != .savings {
        let args = ["inspect","studio"] + name.rawValue.split(separator:" ").map(String.init)
        do {
          let result = try FleetTools.inspect(Opts(args+live),now:now,transport:send)
          try checked(result)
          let cached = try FleetTools.inspect(Opts(args),now:now)
          try checked(cached)
          XCTAssertEqual(cached["tool"] as? String,name.rawValue)
          if name == .analytics || name == .query || name == .tree {
            XCTAssertEqual((result["overall"] as? ObjectMap)?["total"] as? Int,17)
          }
          if name.permission == .insights {
            let text = String(decoding:try JSONSerialization.data(withJSONObject:cached),as:UTF8.self)
            XCTAssertFalse(text.contains("estimatedUSD"))
          }
        } catch { XCTFail("\(name.rawValue) · \(error)") }
      }
    }
  }

  func testRevocationExpirationAndInvalidResponsesCannotRefreshTheCache() throws {
    try pair { remote,owner,target,send in
      let args = ["inspect","studio","storage"]
      try grant(remote,owner,"storage")
      let page = try FleetTools.inspect(Opts(args+live),now:now,transport:send)
      try checked(page)
      for attempt in 0...3 {
        XCTAssertThrowsError(try FleetTools.inspect(Opts(args+live),now:now,transport:{ alias,request in
          var reply = try send(alias,request)
          if attempt == 0 { reply = FleetResponse(request,now:self.now-100) }
          if attempt == 1 { reply.toolDenied = true }
          if attempt == 2 {
            let other = FleetRequest(kind:.inspect,id:request.id,actor:owner,target:target,at:self.now,tool:FleetToolQuery(name:.health))
            reply = try send(alias,other)
          }
          if attempt == 3 {
            let old = try XCTUnwrap(reply.inspection)
            let bad = Data(#"{"from":1,"until":2,"secret":"private-note"}"#.utf8)
            reply.inspection = FleetInspection(actor:owner,target:target,query:old.query,grant:old.grant,sampledAt:old.sampledAt,
                                              expiresAt:old.expiresAt,platform:old.platform,version:old.version,data:bad)
          }
          return reply
        }))
        try checked(FleetTools.inspect(Opts(args),now:now))
      }
      _ = try EngineContext.$active.withValue(remote) {
        try FleetControlCommand.run(["deny",owner,"--apply"],now:now)
      }
      XCTAssertThrowsError(try FleetTools.inspect(Opts(args+live),now:now,transport:send))
      XCTAssertThrowsError(try FleetTools.inspect(Opts(args),now:now))
      let catalog = try FleetControlCommand.run(["tools","studio"],now:now)
      let storage = (catalog["tools"] as? [ObjectMap])?.first { $0["name"] as? String == "storage" }
      XCTAssertEqual(storage?["access"] as? String,"denied")
      try grant(remote,owner,"storage")
      _ = try FleetTools.inspect(Opts(args+live),now:now,transport:send)
      _ = try FleetControlCommand.run(["revoke","studio","--apply"],now:now)
      XCTAssertThrowsError(try FleetTools.inspect(Opts(args),now:now))
    }
  }
}
