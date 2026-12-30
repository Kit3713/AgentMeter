import Foundation
import XCTest
@testable import AgentMeterEngine

final class FleetWaitingTests:XCTestCase {
  private let now = 1_805_123_400
  private func sample(_ at:Int) -> Impact {
    var impact = FleetFixtures.impact(at)
    impact.load.visible = 8
    impact.load.processScopeComplete = true
    impact.rows = [11,12].map { pid in
      ImpactRow(born:UInt64(100+pid),id:pid,parent:1,root:pid,name:"claude",provider:"Claude",child:false)
    }
    return impact
  }
  private func pending(_ pid:Int,_ age:Int) -> Agent {
    Agent(processBorn:UInt64(100+pid),signal:"Waiting for permission",processID:pid,
          id:"CC-private-session-\(pid)",provider:1,model:"private-model",last:now-age)
  }
  private func meter(_ waits:[Agent]?) -> Meter {
    let history = History()
    history.tick(now)
    var meter = history.snapshot().meter
    meter.waiting = waits
    return meter
  }
  private func report(_ alias:String) -> MachineReport {
    var value = MachineReport(name:alias,platform:"Linux",sample:sample(now))
    value.machineID = FleetFixtures.north
    value.tools = [FleetTool(id:"Claude",input:1,cached:0,output:1,records:1)]
    return value
  }
  private func save(_ report:MachineReport, at directory:URL) throws {
    XCTAssertTrue(report.valid)
    try HubRole.write(JSONEncoder().encode(report),directory.appendingPathComponent(report.id+MachineReport.suffix))
  }
  private func waiting(_ extra:[String]=[], at time:Int?=nil, folder:URL?=nil) throws -> ObjectMap {
    try FleetHub.response(["--by","waiting"]+extra,now:time ?? now,folder:folder)
  }

  func testVerifiedCaptureIsBoundToOneProcessLifetimeAndRedacted() throws {
    try FleetFixtures.isolated {
      let older = pending(11,420), newer = pending(12,15)
      let live = sample(now)
      var view = meter([newer,older])
      var report = report("desk")
      report.capture(live,view,false)
      let evidence = try XCTUnwrap(report.waiting)
      XCTAssertEqual(evidence.tools,[.init(tool:"Claude",count:2,oldestWaitSince:now-420)])
      XCTAssertTrue(evidence.valid(at:now))
      let encoded = try JSONEncoder().encode(report)
      let safe = String(decoding:encoded,as:UTF8.self)
      for term in ["private-","signal","permission","processID","processBorn","prompt","sessionId"] {
        XCTAssertFalse(safe.contains(term),term)
      }
      XCTAssertEqual(try JSONDecoder().decode(MachineReport.self,from:encoded).waiting,evidence)
      XCTAssertNil(FleetWaiting.capture(meter(nil),live))
      XCTAssertNil(FleetWaiting.capture(view,sample(now+1)))
      XCTAssertNil(FleetWaiting.capture(meter([older,older]),live))
      var recycled = live
      recycled.rows[0].born = 333
      XCTAssertNil(FleetWaiting.capture(view,recycled))
      for signal in ["idle","timed_out","resolved","quiet","Waiting for response"] {
        var quiet = older
        quiet.signal = signal
        XCTAssertNil(FleetWaiting.capture(meter([quiet]),live))
      }
      view.recent = [older]
      XCTAssertNil(FleetWaiting.capture(view,live))
      var unsupported = older
      unsupported.provider = 0
      XCTAssertNil(FleetWaiting.capture(meter([unsupported]),live))
      for row in [FleetWaiting.Tool(tool:"private-flag",count:1,oldestWaitSince:now-50),
                  .init(tool:"Claude",count:0,oldestWaitSince:now-50),
                  .init(tool:"Claude",count:1,oldestWaitSince:now+1)] {
        report.waiting = .init(observed:now,tools:[row])
        XCTAssertFalse(report.valid)
      }
    }
  }

  func testReadOnlyQueueAndDashboardExpireClearAndDeduplicate() throws {
    try FleetFixtures.isolated {
      let shared = home.appendingPathComponent("shared")
      let impact = sample(now)
      try HubRole.write(JSONEncoder().encode(impact),Impact.file)
      try HubRole.write(JSONEncoder().encode(meter([pending(11,180)])),cache)
      var direct = report("desk")
      direct.capture(impact,meter([pending(11,600),pending(12,60)]),false)
      try save(direct,at:MachineReport.direct)
      var duplicate = report("other-route")
      duplicate.waiting = direct.waiting
      try save(duplicate,at:shared)
      let queue = try waiting(["--details"],folder:shared)
      XCTAssertEqual(queue["count"] as? Int,3)
      XCTAssertEqual(queue["oldestWaitSeconds"] as? Int,600)
      XCTAssertEqual(queue["coveredMachines"] as? Int,2)
      let rows = try XCTUnwrap(queue["rows"] as? [ObjectMap])
      XCTAssertEqual(rows.compactMap { $0["host"] as? String },["desk","@local"])
      XCTAssertEqual(rows.first?["tool"] as? String,"Claude")
      XCTAssertEqual(rows.first?["validUntil"] as? Int,now+91)
      XCTAssertEqual(try waiting(["--host","@local"])["count"] as? Int,1)
      XCTAssertEqual(try waiting(["--host","desk"])["count"] as? Int,2)
      XCTAssertEqual(try waiting(["--filter","claude","--limit","1"])["matches"] as? Int,2)
      XCTAssertEqual(try waiting(at:now+90)["count"] as? Int,3)
      XCTAssertTrue(try waiting(at:now+91)["count"] is NSNull)
      let visible = try FleetControlCommand.run(["list","--dashboard","--selected","desk"],now:now)
      let cards = try XCTUnwrap(visible["dashboard"] as? [ObjectMap])
      XCTAssertEqual((cards.first?["waiting"] as? ObjectMap)?["count"] as? Int,1)
      XCTAssertEqual((cards.last?["waiting"] as? ObjectMap)?["count"] as? Int,2)
      let page = try XCTUnwrap((cards.last?["pages"] as? ObjectMap)?["Activity/Agents"] as? ObjectMap)
      XCTAssertEqual((page["waiting"] as? ObjectMap)?["oldestWaitSince"] as? Int,now-600)
      let text = String(decoding:try JSONSerialization.data(withJSONObject:queue),as:UTF8.self)
      for term in ["private-","machineID","session","prompt","command","processID",FleetFixtures.north] {
        XCTAssertFalse(text.contains(term),term)
      }
      let resolved = meter([])
      direct.waiting = FleetWaiting.capture(resolved,impact)
      try save(direct,at:MachineReport.direct)
      try HubRole.write(JSONEncoder().encode(resolved),cache)
      XCTAssertEqual(try waiting(folder:shared)["count"] as? Int,0)
      XCTAssertEqual(try waiting(["--filter","Claude"],folder:shared)["count"] as? Int,0)
      direct.truncated = true
      try save(direct,at:MachineReport.direct)
      XCTAssertTrue(try waiting(["--host","desk"])["count"] is NSNull)
      direct.truncated = false
      direct.waiting = nil
      try save(direct,at:MachineReport.direct)
      XCTAssertTrue(try waiting(["--host","desk"])["count"] is NSNull)
      XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
      XCTAssertFalse(fm.fileExists(atPath:FleetPolicy.file.path))
      XCTAssertFalse(fm.fileExists(atPath:FleetToolCache.file.path))
    }
  }

  func testRuntimeOrLocalUsageCannotEstablishAHumanDecision() throws {
    try FleetFixtures.isolated {
      let local = Source(label:"Private runtime",key:"LOCAL",kind:6,path:home.path,enabled:true)
      let profile = EngineContext(home:home,support:support,sources:Source.defaults+[local])
      try EngineContext.$active.withValue(profile) {
        var agent = pending(11,10)
        agent.provider = sources.count-1
        agent.id = "LOCAL-private"
        var runtime = sample(now)
        runtime.rows[0].name = "ollama"
        runtime.rows[0].provider = "Ollama"
        XCTAssertNil(FleetWaiting.capture(meter([agent]),runtime))
        try HubRole.write(JSONEncoder().encode(meter([agent])),cache)
        try HubRole.write(JSONEncoder().encode(runtime),Impact.file)
        let queue = try waiting(["--host","@local"])
        XCTAssertTrue(queue["count"] is NSNull)
        XCTAssertEqual(queue["localAI"] as? String,"unknown")
        XCTAssertFalse(String(describing:queue).contains("private"))
      }
    }
  }

  func testHeadlessStatusPassRequiresCurrentUnambiguousOwnership() throws {
    try FleetFixtures.isolated {
      let directory = home.appendingPathComponent(".claude/sessions")
      try fm.createDirectory(at:directory,withIntermediateDirectories:true)
      func saveStatus(_ state:String,_ key:String="private-session") throws {
        let row:ObjectMap = ["sessionId":key,"pid":11,"status":state,"statusUpdatedAt":(now-600)*1000,
                             "title":"private-title","prompt":"not-shared"]
        try JSONSerialization.data(withJSONObject:row).write(to:directory.appendingPathComponent(key+".json"))
      }
      var impact = sample(now)
      impact.rows.removeLast()
      func capture(_ born:UInt64 = 111) -> FleetWaiting? {
        let meter = StorageWatchMeter.collect(impact,profiles:[1],budgetMS:2_000,reportWaiting:true) { _,_ in
          .init(born:born,started:self.now-900)
        }
        return meter.flatMap { FleetWaiting.capture($0,impact) }
      }
      XCTAssertNil(capture())
      try saveStatus("waiting_for_input")
      XCTAssertEqual(capture()?.tools.first?.oldestWaitSince,now-600)
      let current = try XCTUnwrap(StorageWatchMeter.collect(impact,profiles:[1],budgetMS:2_000,reportWaiting:true) { _,_ in
        .init(born:111,started:self.now-900)
      })
      try HeadlessSample(impact,meter:current,partial:false).save(now:now)
      XCTAssertEqual(try waiting(["--host","@local"])["count"] as? Int,1)
      XCTAssertTrue(try waiting(["--host","@local"],at:now+91)["count"] is NSNull)
      try HeadlessSample(impact,meter:current,partial:true).save(now:now)
      XCTAssertTrue(try waiting(["--host","@local"])["count"] is NSNull)
      XCTAssertNil(capture(222))
      try saveStatus("idle")
      XCTAssertEqual(capture()?.tools.count,0)
      try saveStatus("busy")
      XCTAssertEqual(capture()?.tools.count,0)
      try saveStatus("waiting_for_permission","other")
      XCTAssertNil(capture())
      impact.load.processScopeComplete = false
      XCTAssertNil(capture())
    }
  }
}
