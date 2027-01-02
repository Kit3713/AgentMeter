import Foundation
import XCTest
@testable import AgentMeterEngine

final class GlanceTests:XCTestCase {
  private let now = 1_805_123_400
  private let secret = "private-fixture-marker"
  private let link = "aa11bb22cc33dd44"

  private func snap(_ names:[String] = [],at time:Int? = nil) throws -> ObjectMap {
    let result = try GlanceCommand.query(names + ["--json"],now:time ?? now)
    let data = try JSONSerialization.data(withJSONObject:result)
    XCTAssertLessThanOrEqual(data.count,16_384)
    let text = String(decoding:data,as:UTF8.self)
    for excluded in [secret, "private-", home.path, FleetFixtures.north, link] {
      XCTAssertFalse(text.contains(excluded),excluded)
    }
    XCTAssertEqual(result["schema"] as? Int,1)
    XCTAssertEqual(result["source"] as? String,"cached")
    for field in ["scope","host","preset","title","compact","detail","state","ageSeconds","observedAt",
                  "waiting","busy","expired","metrics","quotas"] {
      XCTAssertNotNil(result[field],field)
    }
    if ["fresh","partial"].contains(result["state"] as? String ?? "") {
      XCTAssertGreaterThan(try XCTUnwrap(result["validUntil"] as? Int),time ?? now)
    } else {
      for key in ["waiting","busy","expired"] { XCTAssertTrue(result[key] is NSNull) }
      XCTAssertEqual(result["waitingComplete"] as? Bool,false)
      for key in ["metrics","quotas"] { XCTAssertTrue(try XCTUnwrap(result[key] as? [ObjectMap]).isEmpty) }
      XCTAssertNil(result["validUntil"])
    }
    let fields = try XCTUnwrap(result["metrics"] as? [ObjectMap])
    XCTAssertLessThanOrEqual(fields.count,8)
    XCTAssertEqual(Set(fields.compactMap { $0["id"] as? String }).count,fields.count)
    for row in fields { XCTAssertNotNil(GlanceMetric(rawValue:row["id"] as? String ?? "")) }
    return result
  }

  private func value(_ name:String,_ document:ObjectMap) -> Double? {
    let fields = document["metrics"] as? [ObjectMap]
    return fields?.first { $0["id"] as? String == name }?["value"] as? Double
  }

  private func save(_ report:MachineReport,at directory:URL = MachineReport.direct) throws {
    XCTAssertTrue(report.valid)
    try HubRole.write(JSONEncoder().encode(report),directory.appendingPathComponent(report.id+MachineReport.suffix))
  }

  private func basic() -> Meter {
    let history = History()
    history.tick(now)
    var meter = history.snapshot().meter
    meter.profileKeys = keys
    meter.waiting = []
    meter.recent = [Agent(id:"CX-"+secret,provider:0,model:secret,last:now,running:true)]
    meter.limits = [
      Sample(provider:0,minutes:300,used:61.8,reset:now+3600,time:now-5),
      Sample(provider:3,minutes:10080,used:97,reset:now+74,time:now-10)
    ]
    return meter
  }

  func testVerifiedPairedWaitCountsAndWindowsAcrossPresets() throws {
    try FleetFixtures.isolated {
      var impact = FleetFixtures.impact(now)
      impact.load.processScopeComplete = true
      impact.rows.append(ImpactRow(born:123,id:31,parent:1,root:31,name:"claude",provider:"Claude",child:false))
      var meter = basic()
      meter.waiting = [Agent(processBorn:123,signal:"Waiting for permission",processID:31,
        id:"CC-"+secret,provider:1,model:secret,last:now-40)]
      try HubRole.write(JSONEncoder().encode(meter),cache)
      try HubRole.write(JSONEncoder().encode(impact),Impact.file)
      for preset in GlanceCommand.Preset.allCases {
        let data = try snap(["--preset",preset.rawValue])
        XCTAssertEqual(data["host"] as? String,"@local")
        XCTAssertEqual(data["waiting"] as? Int,1)
        XCTAssertEqual(data["waitingComplete"] as? Bool,true)
        XCTAssertEqual(data["busy"] as? Int,1)
        XCTAssertEqual(data["validUntil"] as? Int,now+74)
        let rows = try XCTUnwrap(data["quotas"] as? [ObjectMap])
        XCTAssertEqual(rows.compactMap { $0["provider"] as? Int },[3,0])
        XCTAssertEqual(rows[0]["minutes"] as? Int,10080)
        XCTAssertEqual(rows[0]["label"] as? String,"AG Claude/GPT")
        XCTAssertEqual(rows[1]["leftPct"] as? Double,38.2)
        if preset == .quota {
          XCTAssertEqual(value("quota.left",data),3)
          XCTAssertEqual(value("quota.reset",data),Double(now+74))
        }
      }
      let after = try snap(at:now+74)
      XCTAssertEqual((after["quotas"] as? [ObjectMap])?.count,1)
      XCTAssertEqual(after["validUntil"] as? Int,now+91)
      XCTAssertEqual(try snap(at:now+91)["state"] as? String,"stale")
      impact.rows[1].born = 124
      try HubRole.write(JSONEncoder().encode(impact),Impact.file)
      XCTAssertTrue(try snap()["waiting"] is NSNull)
    }
  }

  func testLocalTokensPowerChildrenAndMeasuredIdle() throws {
    try FleetFixtures.isolated {
      let local = Source(label:secret,key:"LOCAL",kind:6,path:"/private-fixture-marker",enabled:true)
      let context = EngineContext(home:home,support:support,sources:Source.defaults+[local],quotasOnly:true)
      try EngineContext.$active.withValue(context) {
        var meter = basic()
        meter.today[5] = Counts(fresh:22,cached:3,output:11)
        var impact = FleetFixtures.impact(now)
        impact.load.children = 125
        impact.load.power = PowerSample(systemW:45,source:.battery,localW:2,clientW:3,localChildW:1,clientChildW:4)
        impact.rows[0].provider = "Ollama"
        try HubRole.write(JSONEncoder().encode(meter),cache)
        try HubRole.write(JSONEncoder().encode(impact),Impact.file)
        let build = try snap(["--preset","build"])
        XCTAssertEqual(value("ai.cpu",build),25)
        let metric = FleetInspection.platformName == "Windows" ? "transfers" : "writes"
        XCTAssertEqual(value("ai."+metric,build),30)
        XCTAssertEqual(value("children."+metric,build),25)
        XCTAssertEqual(value("system.power",build),45)
        XCTAssertEqual(value("ai.power",build),10)
        let runtime = try snap(["--preset","local"])
        XCTAssertEqual(value("local.tokens",runtime),36)
        XCTAssertEqual(value("local.runtimes",runtime),1)
        XCTAssertEqual(value("local.cpu",runtime),25)
        XCTAssertEqual(value("local.power",runtime),3)
        try fm.removeItem(at:cache)
        var idle = FleetFixtures.impact(now)
        idle.load.processScopeComplete = true
        idle.load.cpu = nil; idle.load.memory = nil; idle.load.written = nil
        idle.rows = []
        try HubRole.write(JSONEncoder().encode(idle),Impact.file)
        let empty = try snap()
        XCTAssertEqual(empty["title"] as? String,"No AI detected")
        XCTAssertTrue(empty["waiting"] is NSNull)
        XCTAssertTrue(empty["busy"] is NSNull)
      }
    }
  }

  func testNoSnapshotReceiptOnlyAndReadOnlyCountdown() throws {
    try FleetFixtures.isolated {
      XCTAssertEqual(try snap()["state"] as? String,"unavailable")
      XCTAssertFalse(fm.fileExists(atPath:TimerStore.file.path))
      let receipt = Sample(provider:1,minutes:300,used:25,reset:now+10,time:now-30)
      try HubRole.write(JSONEncoder().encode([receipt]),ClaudeFeed.file)
      let before = try snap(["--preset","quota"])
      XCTAssertEqual(value("quota.left",before),75)
      XCTAssertEqual(before["validUntil"] as? Int,now+10)
      XCTAssertEqual(try snap(at:now+10)["state"] as? String,"stale")
      _ = try TimerCommand.run(["set","5s","--name",secret,"--json"],now:now)
      let original = try Data(contentsOf:TimerStore.file)
      let countdown = try snap()
      XCTAssertEqual(countdown["validUntil"] as? Int,now+5)
      XCTAssertEqual(value("timers.next",countdown),Double(now+5))
      XCTAssertEqual(try snap(at:now+5)["expired"] as? Int,1)
      XCTAssertEqual(try Data(contentsOf:TimerStore.file),original)
    }
  }

  func testDirectPinPausedRevokedAndStale() throws {
    try FleetFixtures.isolated {
      let peer = FleetPeer(host:"builder",windows:false,models:false)
      try FleetHub.add(peer)
      var host = FleetFixtures.report(peer.id,now)
      host.busy = 2
      host.waiting = FleetWaiting(observed:now,tools:[.init(tool:"Claude",count:1,oldestWaitSince:now-40)])
      host.timers = TimerSummary(asOf:now,active:1,expired:0,nextDeadline:now+20)
      host.readings = ["quotas":[FleetReading(tool:"Codex",values:["sourceIndex":0,"usedPct":50,
        "remainingPct":50,"minutes":300,"reset":Double(now+50),"observed":Double(now)],account:link)]]
      try save(host)
      let pin = ["--machine","id:"+FleetFixtures.north]
      let current = try snap(pin)
      XCTAssertEqual(current["host"] as? String,"builder")
      XCTAssertEqual(current["waiting"] as? Int,1)
      XCTAssertEqual(current["busy"] as? Int,2)
      XCTAssertEqual(current["expired"] as? Int,0)
      XCTAssertEqual(current["validUntil"] as? Int,now+20)
      XCTAssertTrue(try snap(pin,at:now+20)["expired"] is NSNull)
      XCTAssertTrue(try snap(pin,at:now+91)["waiting"] is NSNull)
      XCTAssertEqual(try snap(pin,at:now+151)["state"] as? String,"stale")
      try FleetHub.pause(peer,true)
      XCTAssertEqual(try snap(pin)["state"] as? String,"stale")
      try FleetHub.pause(peer,false)
      var policy = FleetPolicy()
      policy.devices[peer.id] = FleetDevice(machineID:FleetFixtures.north,role:.observer,channel:peer.host,
        revision:FleetID.make(),tags:[],revoked:true)
      try policy.save()
      XCTAssertEqual(try snap(pin)["state"] as? String,"denied")
      XCTAssertEqual(try snap(["--machine","Builder"])["state"] as? String,"denied")
      XCTAssertTrue(try snap(["--fleet"])["busy"] is NSNull)
    }
  }

  func testFleetCombinesOnlyFreshEvidenceAndDeduplicatesExplicitLinks() throws {
    try FleetFixtures.isolated {
      func host(_ name:String,_ id:String,_ t:Int,_ used:Double) -> MachineReport {
        var report = FleetFixtures.report(name,t,id:id)
        report.busy = 2
        report.readings = ["quotas":[FleetReading(tool:"Codex",values:["sourceIndex":0,"usedPct":used,
          "remainingPct":100-used,"minutes":300,"reset":Double(now+900),"observed":Double(t)],account:link)]]
        return report
      }
      try save(host("north",FleetFixtures.north,now-3,12))
      try save(host("alias",FleetFixtures.north,now-7,11))
      try save(host("south",FleetFixtures.south,now-1,13))
      try save(host("expired",FleetID.make(),now-151,99))
      let fleet = try snap(["--fleet","--preset","fleet"])
      XCTAssertEqual(fleet["state"] as? String,"partial")
      XCTAssertEqual(fleet["busy"] as? Int,4)
      XCTAssertEqual(fleet["waitingComplete"] as? Bool,false)
      XCTAssertEqual(value("fleet.reporting",fleet),2)
      XCTAssertEqual(value("fleet.total",fleet),4)
      XCTAssertEqual(value("quota.left",fleet),87)
      let windows = try XCTUnwrap(fleet["quotas"] as? [ObjectMap])
      XCTAssertEqual(windows.count,1)
      XCTAssertEqual(windows.first?["label"] as? String,"south · Codex")
      XCTAssertEqual(try snap(["--machine","alias"])["host"] as? String,"alias")
    }
  }

  func testBridgeReadsSelectedFolderWithoutDiscoveringFeeds() throws {
    try FleetFixtures.isolated {
      let dir = home.appendingPathComponent("shared")
      let feeds = home.appendingPathComponent(".agentmeter/feeds/private-fixture-marker")
      try fm.createDirectory(at:feeds,withIntermediateDirectories:true)
      let spec:ObjectMap = ["home":home.path,"accounts":[],"storage":support.path,"fleetFolder":dir.path]
      let metadata = try EngineContext(desktop:spec,quotasOnly:true,keepFleetFolder:true)
      XCTAssertEqual(metadata.sources.count,Source.defaults.count)
      XCTAssertTrue(metadata.readable.isEmpty)
      XCTAssertEqual(metadata.fleetFolder?.path,dir.path)
      XCTAssertNil(try EngineContext(desktop:spec,quotasOnly:true).fleetFolder)
      XCTAssertGreaterThan(try EngineContext(desktop:spec).sources.count,metadata.sources.count)
      var old = FleetFixtures.report("relay",epoch(),id:nil)
      old.agentMeterVersion = nil
      old.tools = nil
      try save(old,at:dir)
      let input:ObjectMap = ["schema":1,"args":["glance","--machine","relay","--preset","build","--json"],
                            "context":spec]
      let result = try EngineBridge.reply(JSONSerialization.data(withJSONObject:input))
      XCTAssertEqual(result["host"] as? String,"relay")
      XCTAssertEqual(result["state"] as? String,"partial")
      XCTAssertEqual(value("ai.cpu",result),25)
      XCTAssertTrue(result["waiting"] is NSNull)
      XCTAssertFalse(fm.fileExists(atPath:support.appendingPathComponent("activity.sqlite").path))
    }
  }

  func testWaitCoverageIndependentOfOtherFleetMetrics() throws {
    try FleetFixtures.isolated {
      let impact = FleetFixtures.impact(now)
      try HubRole.write(JSONEncoder().encode(impact),Impact.file)
      try HubRole.write(JSONEncoder().encode(basic()),cache)
      var remote = FleetFixtures.report("worker",now)
      remote.waiting = FleetWaiting(observed:now,tools:[])
      remote.power = PowerSample(systemW:45,source:.battery,localW:2,clientW:3,localChildW:1,clientChildW:4)
      try save(remote)
      let covered = try snap(["--fleet"])
      XCTAssertEqual(covered["state"] as? String,"partial")
      XCTAssertEqual(covered["waitingComplete"] as? Bool,true)
      XCTAssertEqual(covered["waiting"] as? Int,0)
      remote.waiting = nil
      try save(remote)
      let gap = try snap(["--fleet"])
      XCTAssertEqual(gap["waitingComplete"] as? Bool,false)
      XCTAssertEqual(gap["waiting"] as? Int,0)
      XCTAssertEqual(gap["state"] as? String,"partial")
    }
  }

  func testManagedQuotaOnlyUsesExistingPermittedReceipt() throws {
    try FleetDetailFixture.paired(now:now) { reporter,actor,target,send in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      let selector = ["--machine","studio","--preset","quota"]
      XCTAssertNil(value("quota.left",try snap(selector)))
      try EngineContext.$active.withValue(reporter) {
        _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","insights",
          "--hours","1","--apply"],now:now)
        var source = basic()
        source.limits = [source.limits[0]]
        try HubRole.write(JSONEncoder().encode(source),cache)
      }
      let binding = try FleetTools.Binding("studio",expected:target)
      let query = FleetDashboard.query(.quotas)
      _ = try FleetTools.inspect(binding,query:query,source:"live",now:now,transport:send)
      let result = try snap(selector)
      XCTAssertEqual(value("quota.left",result),38.2)
      XCTAssertEqual((result["quotas"] as? [ObjectMap])?.first?["label"] as? String,"Codex")
      XCTAssertEqual(try snap(selector,at:now+151)["state"] as? String,"stale")
      try FleetToolCache.withdraw(binding,permission:.insights,now:now+1)
      XCTAssertNil(value("quota.left",try snap(selector,at:now+1)))
    }
  }

  func testHeadlessAndLegacyMachineKeepUnknownsDistinct() throws {
    try FleetFixtures.isolated {
      var sample = FleetFixtures.impact(now)
      sample.load.processScopeComplete = true
      let source = basic()
      try HeadlessSample(sample,meter:source,partial:false).save(now:now)
      let document = try snap(["--preset","build"])
      XCTAssertEqual(value("ai.cpu",document),25)
      XCTAssertEqual(document["waiting"] as? Int,0)
      XCTAssertTrue(document["busy"] is NSNull)
      var legacy = FleetFixtures.report("archive",now,id:nil)
      legacy.agentMeterVersion = nil
      legacy.tools = nil
      try save(legacy)
      let result = try snap(["--machine","archive"])
      XCTAssertTrue(result["waiting"] is NSNull)
      XCTAssertEqual(result["waitingComplete"] as? Bool,false)
      XCTAssertTrue(result["expired"] is NSNull)
      XCTAssertEqual(result["state"] as? String,"partial")
    }
  }

  func testSelectorsHelpAndBoundedStreamExpireWithoutPollingSideEffects() throws {
    try FleetFixtures.isolated {
      let bad = [["--machine","-x"],["--machine","a.b"],["--machine","../../x"],["--machine","id:short"],
        ["--machine","@local","--fleet"],["--watch","--interval","0"],["--watch","--samples","86401"],
        ["--interval","1"],["--samples","2"],["--preset","bogus"],["--format","waybar","--json"],
        ["--fleet","--fleet"],["--catalog","--watch"],["--format","csv"],["--scan"]]
      for args in bad { XCTAssertThrowsError(try GlanceCommand.Options(args),args.joined(separator:" ")) }
      XCTAssertThrowsError(try GlanceCommand.query(["--watch"],now:now))
      XCTAssertTrue(EngineRouter.handles(["glance"]))
      let catalog = try EngineRouter.query(["glance","--catalog","--json"],now:now)
      XCTAssertEqual((catalog["metrics"] as? [ObjectMap])?.count,GlanceMetric.allCases.count)
      XCTAssertEqual((catalog["presets"] as? [String])?.count,5)
      try HubRole.write(JSONEncoder().encode(basic()),cache)
      var counter = now
      var updates = [String]()
      try GlanceCommand.watch(["--watch","--interval","91","--samples","2","--json"],clock:{ counter },
          pause:{ counter += Int($0) },send:{ updates.append($0) })
      XCTAssertEqual(counter,now+91)
      let states = try updates.map { line -> String? in
        XCTAssertEqual(line.filter { $0 == "\n" }.count,1)
        return (try JSONSerialization.jsonObject(with:Data(line.utf8)) as? ObjectMap)?["state"] as? String
      }
      XCTAssertEqual(states,["fresh","stale"])
    }
  }

  func testFractionalAllowanceNeverRendersEmptyOrFull() throws {
    try FleetFixtures.isolated {
      let cases:[(Double,String,Int)] = [(0,"100%",100),(0.000001,">99%",99),(0.01,">99%",99),
                                          (1,"99%",99),(99,"1%",1),(99.99,"<1%",1),
                                          (99.999999,"<1%",1),(100,"0%",0)]
      for (used,text,percent) in cases {
        var meter = basic()
        meter.limits = [Sample(provider:0,minutes:300,used:used,reset:now+500,time:now)]
        try HubRole.write(JSONEncoder().encode(meter),cache)
        let flags = ["--preset","quota"]
        let result = try snap(flags)
        let rows = try XCTUnwrap(result["metrics"] as? [ObjectMap])
        XCTAssertEqual(rows.first { $0["id"] as? String == "quota.left" }?["text"] as? String,text)
        for key in ["title","compact"] { XCTAssertTrue((result[key] as? String)?.contains(text) == true) }
        if used > 0 && used < 100 {
          let remaining = try XCTUnwrap(value("quota.left",result))
          XCTAssertGreaterThan(remaining,0)
          XCTAssertLessThan(remaining,100)
        }
        let output = try GlanceCommand.output(flags + ["--format","waybar"],result:result)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(output.utf8)) as? ObjectMap)
        XCTAssertEqual(json["percentage"] as? Int,percent)
      }
    }
  }
}
