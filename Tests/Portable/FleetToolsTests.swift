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

  private func pair(includeLocal:Bool = false,
                    _ body:(EngineContext,String,String,@escaping FleetExchange.Transport) throws -> Void) throws {
    let local = Source(label:"private-local",key:"LOC",kind:6,path:"~/local",enabled:true)
    try FleetDetailFixture.paired(now:now,profiles:Source.defaults + (includeLocal ? [local] : [])) { remote,owner,target,send in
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
        if includeLocal {
          let localFact = Fact(time:now-30,source:sources.count-1,model:"private-local-model",
            session:"private-local-session",counts:Counts(fresh:9,cached:2,output:5))
          try db.save([("private-local-id",localFact)],changes:[:],samples:[])
        }
        try db.saveCoverage(IndexResult(now:now-60),changed:true)
        let a = Agent(id:"CC-private-session",provider:1,model:"private-model",last:now-70,counts:fact.counts,running:true)
        var amounts = Array(repeating:Counts(),count:sources.count)
        amounts[1] = fact.counts
        let meter = Meter(updated:now,today:amounts,week:amounts,recent:[a],perMinute:1,projectedHour:60,
                          limits:[],exhaust:[:],days:[:],models:[:],problems:["private-note"],profileKeys:keys)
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
        var query = FleetToolQuery(name:entry)
        if entry == .compare { query.before = "1.0"; query.after = "1.1" }
        XCTAssertTrue(query.valid(at:now),entry.rawValue)
      }
      let bad = [
        ["storage","audit","--start"], ["storage","health","--refresh"], ["storage","health","--import","file"],
        ["storage","footprint","scan"], ["storage","folders","--path","/private"], ["storage","--apply"],
        ["storage","--labels"], ["storage","--since","91d"], ["storage","--until",String(now+60)],
        ["storage","writers","--filter","0123456789abcdef"], ["storage","writers","--filter-by","tool","--filter","rustc"],
        ["analytics","--metric","api-microusd"], ["analytics","--by","command"], ["index","restore"], ["finance","set"],
        ["models","--scan"], ["sources","--labels"], ["lab","compare"], ["query","--model","private-name"],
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

  func testEverySelectedPageUsesItsGrantedReporterQueryAndExactOfflineCache() throws {
    try pair(includeLocal:true) { remote,owner,target,send in
      try grant(remote,owner,"insights,storage,costs")
      let roster = try FleetControlCommand.run(["list","--dashboard","--selected","studio"],now:now)
      let dashboard = try XCTUnwrap(roster["dashboard"] as? [ObjectMap])
      let host = try XCTUnwrap(dashboard.first { $0["machineID"] as? String == target })
      let pages = try XCTUnwrap(host["pages"] as? [String:ObjectMap])
      XCTAssertEqual(pages.count,15)
      let security = try XCTUnwrap(pages["Security & Privacy/Security & Privacy"])
      XCTAssertEqual(security["automatic"] as? Bool,false)
      XCTAssertEqual(security["privacyPermissions"] as? [String],FleetInspection.privacyScopes)
      func verify(_ page:String) throws {
        let recipe = try XCTUnwrap(pages[page])
        let flags = try XCTUnwrap(recipe["arguments"] as? [String])
        let selection = ["inspect","studio"] + flags + ["--expected-id",target]
        let current = try FleetTools.inspect(Opts(selection+live),now:now,transport:send)
        try checked(current)
        XCTAssertEqual(current["tool"] as? String,recipe["tool"] as? String,page)
        let receipt = try XCTUnwrap(current["fleet"] as? ObjectMap)
        XCTAssertEqual(receipt["machineID"] as? String,target,page)
        XCTAssertEqual(receipt["permission"] as? String,recipe["permission"] as? String,page)
        XCTAssertEqual(receipt["source"] as? String,"live",page)
        let cached = try FleetTools.inspect(Opts(selection),now:now+180,transport:{ _,_ in
          XCTFail("Offline navigation contacted the reporter on \(page)")
          throw FleetOperator.unavailable
        })
        try checked(cached)
        let meta = try XCTUnwrap(cached["fleet"] as? ObjectMap)
        XCTAssertEqual(meta["machineID"] as? String,target,page)
        XCTAssertEqual(meta["stale"] as? Bool,true,page)
        XCTAssertEqual(meta["source"] as? String,"cached",page)
        func data(_ report:ObjectMap) throws -> Data {
          // Coverage age and historical labels are evaluated at read time.
          var facts = report.filter { !["fleet","display"].contains($0.key) }
          if let coverage = facts["observerCoverage"] as? ObjectMap {
            XCTAssertEqual(coverage["historical"] as? Bool,(report["fleet"] as? ObjectMap)?["stale"] as? Bool)
            var stable = coverage.filter { !["historical","ageSeconds","summary"].contains($0.key) }
            stable["rows"] = (coverage["rows"] as? [ObjectMap])?.map { row in
              row.filter { !["historical","ageSeconds","value"].contains($0.key) }
            }
            facts["observerCoverage"] = stable
          }
          return try JSONSerialization.data(withJSONObject:facts,options:.sortedKeys)
        }
        XCTAssertEqual(try data(cached),try data(current),page)
        if current["tool"] as? String == "savings" {
          XCTAssertEqual((current["periods"] as? [ObjectMap])?.last?["total"] as? Int,16)
        }
      }
      for page in pages.keys.sorted() {
        do { try verify(page) }
        catch { XCTFail("\(page) · \(error)") }
      }
      XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
    }
  }

  func testGrantedReportsAreBoundedAndPrivacyProjected() throws {
    try pair { remote,owner,_,send in
      try grant(remote,owner,"insights,storage,costs,timers")
      // Never start a hardware query in this transport fixture.
      for name in FleetToolQuery.Name.allCases where name != .savings && name != .devices {
        var args = ["inspect","studio"] + name.rawValue.split(separator:" ").map(String.init)
        if name == .compare { args += ["--before","1.0","--after","1.1"] }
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

  func testCanonicalWireHasTypedZeroFalseAndUnknown() throws {
    let query = FleetToolQuery(name:.index)
    let sample:ObjectMap = ["exists":true,"generation":0,"migrationRequired":false,
                            "coverage":["partial":false,"firstEvent":NSNull()] as ObjectMap]
    let bytes = try JSONSerialization.data(withJSONObject:sample)
    let wire = try XCTUnwrap(JSONSerialization.jsonObject(with:bytes) as? ObjectMap)
    let output = try FleetToolReports.checked(query,wire,at:now)
    XCTAssertTrue(isBoolean(try XCTUnwrap(output["migrationRequired"] as? NSNumber)))
    XCTAssertFalse(isBoolean(try XCTUnwrap(output["generation"] as? NSNumber)))
    XCTAssertTrue((output["coverage"] as? ObjectMap)?["firstEvent"] is NSNull)
    for (field,replacement) in [("generation",false as Any),("migrationRequired",0 as Any),
                                 ("coverage",["private-field":"private-note"] as Any),("raw",1 as Any)] {
      var altered = wire
      altered[field] = replacement
      XCTAssertThrowsError(try FleetToolReports.checked(query,altered,at:now),field)
    }
  }

  func testOpaqueActionIdentifiersAndCurrentState() throws {
    let testKey = [UInt8](repeating:0xab,count:32)
    let localID = "private-target-identifier"
    let folder:ObjectMap = ["id":localID,"allocatedBytes":0,"state":"ready","alias":"private-project",
                            "scheduled":true,"everyHours":6,"path":"/private-path"]
    let issue:ObjectMap = ["id":localID,"rule":"high-cpu","state":"acknowledged",
                           "acknowledgedUntil":now+300,"nextNotification":now+60,"observed":55,"samples":8,
                           "title":"private-incident"]
    var identifiers = Set<String>()
    for (name,section,kind,key,record) in [(FleetToolQuery.Name.folders,"storage-folder","folder","folders",folder),
                                           (.incidents,"incident","incident","rows",issue)] {
      let query = FleetToolQuery(name:name)
      let projection = FleetProjection(query:query,key:testKey)
      let raw:ObjectMap = [key:[record],"since":now+1-7*86400,"until":now+1]
      let response = try FleetToolReports.checked(query,projection.project(raw),at:now)
      let entry = try XCTUnwrap((response[key] as? [ObjectMap])?.first)
      let id = try XCTUnwrap(entry["id"] as? String)
      XCTAssertTrue(FleetID.valid(id))
      XCTAssertEqual(id,try projection.secret(localID,section:section))
      XCTAssertTrue(identifiers.insert(id).inserted)
      if key == "folders" {
        XCTAssertEqual(entry["scheduled"] as? Bool,true)
        XCTAssertEqual(entry["everyHours"] as? Int,6)
      } else {
        XCTAssertEqual(entry["acknowledgedUntil"] as? Int,now+300)
        XCTAssertEqual(entry["nextNotification"] as? Int,now+60)
      }
      var display = FleetToolDisplay(query:query,result:response)
      let rendered = display.render(stale:false,platform:"Linux")
      let row = try XCTUnwrap((rendered["rows"] as? [ObjectMap])?.first { $0["actionKind"] as? String == kind })
      XCTAssertEqual(row["actionID"] as? String,id)
      var historical = FleetToolDisplay(query:query,result:response)
      let old = historical.render(stale:true,platform:"Linux")
      let previous = try XCTUnwrap(old["rows"] as? [ObjectMap])
      XCTAssertTrue(previous.allSatisfy { $0["actionID"] == nil && $0["actionKind"] == nil })
      let data = try JSONSerialization.data(withJSONObject:[response,rendered])
      XCTAssertFalse(String(decoding:data,as:UTF8.self).contains("private-"))
    }
  }

  func testDeviceFixtureAndSavingsWithoutADeviceProbeOrImport() throws {
    let query = FleetToolQuery(name:.devices)
    let sample:ObjectMap = ["source":"NVML","id":"private-device","workerMemory":["measured":1,
                             "eligible":1,"bytes":500,"state":"reported"] as ObjectMap,
                            "busyPct":0,"temperatureC":21,"state":"partial","powerW":NSNull()]
    let input:ObjectMap = ["sampledAt":now,"devices":[sample],"adapters":["NVML":"reported"]]
    let key = [UInt8](repeating:0xac,count:32)
    let masked = try FleetProjection(query:query,key:key).project(input)
    let result = try FleetToolReports.checked(query,masked,at:now)
    let device = try XCTUnwrap((result["devices"] as? [ObjectMap])?.first)
    XCTAssertEqual(device["busyPct"] as? Int,0)
    XCTAssertEqual((device["workerMemory"] as? ObjectMap)?["bytes"] as? Int,500)
    XCTAssertTrue(device["powerW"] is NSNull)
    XCTAssertNil(device["id"])
    try FleetFixtures.isolated {
      let source = Source(label:"private-local",key:"LOC",kind:6,path:"~/local",enabled:true)
      let context = EngineContext(home:home,support:support,sources:Source.defaults+[source])
      try EngineContext.$active.withValue(context) {
        let db = try Archive(write:true)
        let fact = Fact(time:now-7,source:sources.count-1,model:"private-model",session:"private-session",
                        counts:Counts(fresh:8,cached:4,output:5))
        try db.save([("private-id",fact)],changes:[:],samples:[])
        let cmd = FleetToolQuery(name:.savings)
        let reply = try FleetToolReports.export(cmd,now:now,key:key)
        let checked = try FleetToolReports.checked(cmd,reply,at:now)
        let rolling = try XCTUnwrap(checked["periods"] as? [ObjectMap])
        XCTAssertEqual(rolling.last?["period"] as? String,"All recorded")
        XCTAssertEqual(rolling.last?["total"] as? Int,17)
        XCTAssertFalse(String(decoding:try JSONSerialization.data(withJSONObject:reply),as:UTF8.self).contains("private-"))
      }
    }
  }

  func testOlderReportersDoNotAdvertiseLivePermission() throws {
    try pair { _,_,target,_ in
      let peer = FleetPeer(host:"studio",windows:false,models:false)
      var report = MachineReport(name:"studio",platform:FleetInspection.platformName,sample:FleetFixtures.impact(now))
      report.machineID = target
      report.agentMeterVersion = "0.7.0"
      try FleetHub.save(report,for:peer)
      let tools = try FleetControlCommand.run(["tools","studio"],now:now)
      XCTAssertEqual(tools["enrolled"] as? Bool,true)
      XCTAssertEqual(tools["controlRoute"] as? Bool,false)
      XCTAssertTrue((tools["reason"] as? String)?.contains("0.8.0") == true)
      XCTAssertThrowsError(try FleetTools.inspect(Opts(["inspect","studio","summary"]+live),now:now,
        transport:{ _,_ in XCTFail("Older peer contacted"); throw FleetTools.invalid }))
    }
  }

  func testVerifiedUnavailableResponseExplainsStaleInputAndHonorsGrantReplacement() throws {
    try pair { remote,owner,_,send in
      try grant(remote,owner,"insights,costs")
      let args = ["inspect","studio","agents"]
      _ = try FleetTools.inspect(Opts(args+live),now:now,transport:send)
      let inspect:FleetExchange.Transport = { channel,request in
        let reply = try send(channel,request)
        let page = try XCTUnwrap(reply.inspection)
        XCTAssertTrue(page.data.isEmpty)
        XCTAssertEqual(page.unavailable,request.tool?.name == .savings ? .source : .stale)
        XCTAssertTrue(reply.matches(request,now:request.at))
        let text = String(decoding:try JSONEncoder().encode(reply),as:UTF8.self)
        XCTAssertFalse(text.contains("private-"))
        return reply
      }
      XCTAssertThrowsError(try FleetTools.inspect(Opts(["inspect","studio","savings"]+live),now:now,transport:inspect)) {
        XCTAssertEqual(($0 as? EngineFailure)?.message,FleetInspection.Issue.source.error.message)
      }
      XCTAssertThrowsError(try FleetTools.inspect(Opts(args+live),now:now+120,transport:inspect)) {
        XCTAssertEqual(($0 as? EngineFailure)?.message,FleetInspection.Issue.stale.error.message)
      }
      let cached = try FleetTools.inspect(Opts(args),now:now+120)
      XCTAssertEqual((cached["fleet"] as? ObjectMap)?["sampledAt"] as? Int,now)
      XCTAssertEqual((cached["fleet"] as? ObjectMap)?["stale"] as? Bool,true)
      XCTAssertEqual((cached["fleet"] as? ObjectMap)?["freshUntil"] as? Int,now+91)
      XCTAssertEqual((cached["fleet"] as? ObjectMap)?["observationAgeSeconds"] as? Int,120)
      try grant(remote,owner,"insights,costs",at:now+121)
      XCTAssertThrowsError(try FleetTools.inspect(Opts(args+live),now:now+121,transport:inspect))
      XCTAssertThrowsError(try FleetTools.inspect(Opts(args),now:now+121))
      XCTAssertThrowsError(try FleetTools.inspect(Opts(args+live),now:now,transport:{ channel,packet in
        var reply = try send(channel,packet)
        reply.inspection?.unavailable = .coverage
        XCTAssertFalse(reply.matches(packet,now:self.now))
        return reply
      }))
      let safe = FleetInspection.Issue(EngineFailure("private-note"),query:FleetToolQuery(name:.agents))
      XCTAssertEqual(safe,.unavailable)
      XCTAssertFalse(safe.error.message.contains("private-note"))
    }
  }
}
