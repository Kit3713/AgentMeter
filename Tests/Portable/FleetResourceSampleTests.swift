import Foundation
import XCTest
@testable import AgentMeterEngine

/// Synthetic counters only. Do not start a collector or inspect local services.
final class FleetResourceSampleTests:XCTestCase {
  typealias Row = ObjectMap
  let now = 1_800_000_000
  let key = [UInt8](repeating:0x41,count:32)

  private func sample(_ complete:Bool? = true) -> Impact {
    var load = Load(t:now,seconds:5,cores:8,physical:64_000_000_000,systemCPU:71,
                    swap:nil,thermal:"Unknown",diskRead:1_000_000,diskWrite:3_000_000,
                    direct:nil,children:nil,other:nil,visible:240,sampled:0)
    load.availableMemory = 16_000_000_000
    load.linked = 0
    load.measuredCPU = 0
    load.processScopeComplete = complete
    return Impact(load:load,rows:[],notes:["private-path"],includeChildren:true)
  }

  private func scoped(_ sample:Impact,_ query:FleetToolQuery,requested:Bool = true,source:String = "cache") throws -> Row {
    let command = query.name == .impactLive ? "impact" : "disk"
    let capture = ResourceCapture(impact:sample,signals:EngineDiagnostics(nil),updated:sample.load.t,
                                  liveDashboard:false,source:source)
    let raw = try capture.output(ResourceOptions([command,"--json"],now:now),now:now)
    let projection = FleetProjection(query:query,key:key,includeResourceScope:requested)
    let body = try JSONSerialization.data(withJSONObject:projection.project(raw))
    XCTAssertFalse(String(decoding:body,as:UTF8.self).contains("private-"))
    return try FleetToolReports.checked(query,XCTUnwrap(JSONSerialization.jsonObject(with:body) as? Row),
                                        at:now,resourceScope:requested)
  }

  private func preview(_ report:MachineReport,at time:Int) -> Row {
    let host = FleetTimeline.Host(id:report.id,machineID:nil,platform:report.platform,timestamp:report.timestamp,
                                  state:report.fresh(time) ? "fresh":"stale",route:"folder",cached:true)
    let preview = FleetDashboardPreview(host:host,report:report,now:time,fresh:report.fresh(time))
    return preview.sharedReport(preview.metrics)
  }

  private func tiles(_ panel:Row,scope:String) throws -> [String:String] {
    let rows = try XCTUnwrap(panel["metrics"] as? [Row])
    let items = rows.filter { $0["scope"] as? String == scope }
    return Dictionary(uniqueKeysWithValues:items.map { ($0["title"] as? String ?? "",$0["value"] as? String ?? "") })
  }

  func testBusySystemWithConfirmedEmptyProcessScopeOnBothPages() throws {
    try FleetFixtures.isolated {
      let impact = sample()
      var machine = MachineReport(name:"builder",platform:"Linux",sample:impact)
      machine.collectorState = "on-demand"
      machine.lastHistoryAt = now-60
      XCTAssertTrue(machine.valid)
      let shared = preview(machine,at:now+12)
      for name:FleetToolQuery.Name in [.impactLive,.diskLive] {
        let query = FleetToolQuery(name:name)
        let managed = try scoped(impact,query)
        let live = try XCTUnwrap(FleetActivityPresentation.managed(query,report:managed,platform:"Linux",
                                                                  stale:false,at:now+12,freshUntil:now+80))
        let local = try XCTUnwrap(FleetActivityPresentation.local(impact,platform:"Linux",disk:name == .diskLive,at:now+12))
        let remote = try XCTUnwrap(FleetActivityPresentation.shared(name,report:shared))
        for panel in [live,local,remote] {
          let first = try XCTUnwrap((panel["metrics"] as? [Row])?.first)
          XCTAssertEqual(first["scope"] as? String,"host")
          let host = try tiles(panel,scope:"host")
          XCTAssertEqual(host["System CPU"],"71%")
          XCTAssertEqual(host["Available memory (est.)"],"16 GB")
          XCTAssertEqual(host["Host disk reads"],"200 kB/s")
          XCTAssertEqual(host["Host disk writes"],"600 kB/s")
          let ai = try tiles(panel,scope:"ai")
          XCTAssertEqual(ai.count,4)
          XCTAssertTrue(ai.values.allSatisfy { $0.hasPrefix("0") })
          XCTAssertTrue((panel["attribution"] as? String)?.contains("No AI detected") == true)
          XCTAssertEqual((panel["sample"] as? Row)?["ageSeconds"] as? Int,12)
          XCTAssertTrue((panel["rows"] as? [Row])?.isEmpty == true)
        }
        XCTAssertEqual((remote["sample"] as? Row)?["source"] as? String,"On-demand sample")
        XCTAssertEqual((remote["sample"] as? Row)?["lastHistoryAt"] as? Int,now-60)
        XCTAssertEqual((live["sample"] as? Row)?["freshUntil"] as? Int,now+80)
        var simple = FleetToolDisplay(query:query,result:managed)
        let table = simple.render(stale:false,platform:"Linux",at:now+12)
        let cells = try XCTUnwrap(table["rows"] as? [Row])
        XCTAssertTrue(cells.contains { $0["title"] as? String == "System CPU" && $0["value"] as? String == "71%" })
        XCTAssertTrue((table["notes"] as? [String])?.contains(where:{ $0.contains("No AI detected") }) == true)
      }
      let mac = try XCTUnwrap(FleetActivityPresentation.local(impact,platform:"macOS",disk:false,at:now+12))
      XCTAssertEqual(try tiles(mac,scope:"host")["Available memory (est.)"],"16 GB")
      let memory = (mac["metrics"] as? [Row])?.first { $0["title"] as? String == "Available memory (est.)" }
      XCTAssertTrue((memory?["note"] as? String)?.contains("Free + inactive pages") == true)
      var missing = impact
      missing.load.availableMemory = nil
      let legacy = try XCTUnwrap(FleetActivityPresentation.local(missing,platform:"macOS",disk:false,at:now+12))
      XCTAssertEqual(try tiles(legacy,scope:"host")["Installed memory"],"64 GB")
      for system in ["Windows","Linux"] {
        let total = try XCTUnwrap(FleetActivityPresentation.local(missing,platform:system,disk:false,at:now+12))
        XCTAssertEqual(try tiles(total,scope:"host")["Total memory"],"64 GB")
        XCTAssertNil(try tiles(total,scope:"host")["Installed memory"])
      }
      let windows = try XCTUnwrap(FleetActivityPresentation.local(impact,platform:"Windows",disk:false,at:now+12))
      XCTAssertEqual(try tiles(windows,scope:"host")["Available memory"],"16 GB")
    }
  }

  func testOldAndIncompleteReportsNeverInventZerosOrSuppressHostReadings() throws {
    try FleetFixtures.isolated {
      let query = FleetToolQuery(name:.impactLive)
      for raw in try [scoped(sample(),query,requested:false),scoped(sample(nil),query),scoped(sample(false),query)] {
        let panel = try XCTUnwrap(FleetActivityPresentation.managed(query,report:raw,platform:"Windows",
                                                                   stale:true,at:now+400))
        XCTAssertEqual(panel["historical"] as? Bool,true)
        XCTAssertEqual(try tiles(panel,scope:"host")["System CPU"],"71%")
        XCTAssertTrue(try tiles(panel,scope:"ai").values.allSatisfy { $0 == "—" })
        XCTAssertTrue((panel["attribution"] as? String)?.contains("unconfirmed") == true)
        XCTAssertTrue((panel["notes"] as? [String])?.contains(where:{ $0.contains("network") }) == true)
      }
      var filtered = try scoped(sample(nil),query)
      var impact = try XCTUnwrap(filtered["impact"] as? Row)
      impact["linkedProcesses"] = 7
      filtered["impact"] = impact
      filtered["matches"] = 0
      let page = try XCTUnwrap(FleetActivityPresentation.managed(query,report:filtered,platform:"Linux",stale:false))
      XCTAssertTrue((page["attribution"] as? String)?.contains("7 linked") == true)
      impact["noAIDetected"] = true
      filtered["impact"] = impact
      XCTAssertThrowsError(try FleetToolReports.checked(query,filtered,at:now))
      let current = try scoped(sample(),query)
      XCTAssertThrowsError(try FleetToolReports.checked(query,current,at:now,resourceScope:false))
      let history = try scoped(sample(),query,source:"history")
      let panel = try XCTUnwrap(FleetActivityPresentation.managed(query,report:history,platform:"Linux",stale:false))
      XCTAssertEqual((panel["sample"] as? Row)?["source"] as? String,"Recorded history")
      XCTAssertEqual((panel["sample"] as? Row)?["lastHistoryAt"] as? Int,now)
      XCTAssertNil(try scoped(sample(),query,requested:false,source:"history")["sampleSource"])
      var compact = sample()
      compact.load.linked = 2
      compact.load.measuredCPU = 1
      let aggregate = try XCTUnwrap(FleetActivityPresentation.local(compact,platform:"Windows",disk:false,at:now))
      XCTAssertEqual((aggregate["sample"] as? Row)?["linked"] as? Int,2)
      XCTAssertTrue((aggregate["attribution"] as? String)?.contains("2 linked") == true)
    }
  }

  func testResourceStatusPreservesOldReadersAndIsRestrictedToLiveResourceReports() throws {
    let query = FleetToolQuery(name:.impactLive)
    var request = FleetRequest(kind:.inspect,id:FleetID.make(),actor:FleetFixtures.north,target:FleetFixtures.south,
                               at:now,tool:query,inspectionFormat:.expanded,resourceScope:true)
    XCTAssertTrue(request.valid)
    request.inspectionFormat = nil
    XCTAssertFalse(request.valid)
    request.inspectionFormat = .expanded
    request.tool = FleetToolQuery(name:.storage)
    XCTAssertFalse(request.valid)
    request.resourceScope = nil
    request.energyBudget = true
    XCTAssertFalse(request.valid)
    request.tool = FleetToolQuery(name:.financeSettings)
    XCTAssertTrue(request.valid)
    try FleetDetailFixture.paired(now:now) { reporter,actor,target,send in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      let base = ["inspect","studio","impact","live","--expected-id",target]
      let live = try FleetControlCommand.Options(base+["--source","live"])
      try EngineContext.$active.withValue(reporter) {
        _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","insights",
                                          "--hours","1","--apply"],now:now)
        try JSONEncoder().encode(sample()).write(to:Impact.file)
      }
      let previous = try FleetTools.inspect(live,now:now) { alias,packet in
        XCTAssertEqual(packet.resourceScope,true)
        XCTAssertNil(packet.quotaPace)
        var old = packet
        old.resourceScope = nil
        return try send(alias,old)
      }
      XCTAssertNil((previous["impact"] as? Row)?["noAIDetected"])
      XCTAssertEqual((previous["impact"] as? Row)?["systemCPUPercent"] as? Int,71)
      let current = try FleetTools.inspect(live,now:now+1,transport:send)
      XCTAssertEqual((current["impact"] as? Row)?["noAIDetected"] as? Bool,true)
      let fallback = try FleetTools.inspect(FleetControlCommand.Options(base),now:now+93) { _,_ in
        XCTFail("A cached historical sample should never trigger a new scan")
        throw FleetTools.invalid
      }
      let panel = try XCTUnwrap((fallback["display"] as? Row)?["activity"] as? Row)
      XCTAssertEqual(panel["historical"] as? Bool,true)
      XCTAssertEqual(try tiles(panel,scope:"host")["System CPU"],"71%")
      XCTAssertEqual((panel["sample"] as? Row)?["ageSeconds"] as? Int,93)
    }
  }

  func testHistoryKeepsGapsZeroAndMachineScopeDistinct() throws {
    try FleetFixtures.isolated {
      var report = MachineReport(name:"builder",platform:"Linux",sample:sample())
      report.systemHistory = [[now-180,200,500,0,20],[now-120,-1,0,42,-1],[now-60,0,-1,-1,0]]
      report.history = [[now-180,35,700,300,-1],[now-60,60,800,-1,-1]]
      XCTAssertTrue(report.valid)
      let shared = preview(report,at:now+180)
      let page = try XCTUnwrap(FleetActivityPresentation.shared(.impactLive,report:shared))
      XCTAssertEqual(page["historical"] as? Bool,true)
      let charts = try XCTUnwrap(page["charts"] as? [Row])
      func points(_ title:String) -> [Double] {
        let chart = charts.first { $0["title"] as? String == title }
        return (chart?["points"] as? [Row] ?? []).compactMap { $0["value"] as? Double }
      }
      XCTAssertEqual(points("System CPU"),[20,0,71])
      XCTAssertEqual(points("Available memory (est.)"),[500,0,16_000_000_000])
      XCTAssertEqual(points("Host disk reads"),[0,42,200_000])
      XCTAssertEqual(points("Host disk writes"),[20,0,600_000])
      XCTAssertEqual(points("AI CPU"),[3.5,6])
      XCTAssertEqual(charts.first?["scope"] as? String,"host")
      let series = (0...75).map { [now-60*$0,0,1,2,3] } + [[now+1,0,15,0,0],[now,1,3,2,1]]
      let recent = FleetResourceSample.recent(series,through:now)
      XCTAssertEqual(recent.count,60)
      XCTAssertEqual(recent.last,[now,1,3,2,1])
    }
  }

  func testRecognizedServiceIsSeparateAndDoesNotTurnMissingIOIntoZero() throws {
    try FleetFixtures.isolated {
      var input = sample()
      input.load.serviceMetrics = [RuntimeServiceReading(id:"whisper-api.service",memory:500_000_000),
                                   RuntimeServiceReading(id:"ollama.service",cpu:200,memory:0,read:500,written:0)]
      let report = MachineReport(name:"builder",platform:"Linux",sample:input)
      XCTAssertTrue(report.valid)
      let query = FleetToolQuery(name:.diskLive)
      let managed = try scoped(input,query)
      let shared = preview(report,at:now)
      let live = try XCTUnwrap(FleetActivityPresentation.managed(query,report:managed,platform:"Linux",stale:false))
      let summary = try XCTUnwrap(FleetActivityPresentation.shared(.diskLive,report:shared))
      let local = try XCTUnwrap(FleetActivityPresentation.local(input,platform:"Linux",disk:true,at:now))
      for panel in [live,summary,local] {
        let services = try XCTUnwrap(panel["services"] as? [Row])
        XCTAssertEqual(services.count,2)
        XCTAssertEqual(services[0]["cells"] as? [String],["whisper-api","—","500 MB","—","—"])
        XCTAssertEqual(services[1]["cells"] as? [String],["ollama","25%","0 B","100 B/s","0 B/s"])
        XCTAssertEqual(try tiles(panel,scope:"host")["Host disk writes"],"600 kB/s")
        XCTAssertEqual(try tiles(panel,scope:"ai")["AI writes"],"—")
        XCTAssertTrue((panel["attribution"] as? String)?.contains("services detected") == true)
        XCTAssertTrue((panel["serviceNote"] as? String)?.contains("overlap") == true)
      }
      let bad = [["id":"private-path","memoryBytes":1] as Row]
      XCTAssertThrowsError(try FleetResourceSample.checkedServices(bad))
      let item:Row = ["id":"whisper-api.service","memoryBytes":50]
      XCTAssertThrowsError(try FleetResourceSample.checkedServices([item,item]))
      XCTAssertThrowsError(try FleetResourceSample.checkedServices([["id":"ollama.service","readBps":false] as Row]))
      let old = try scoped(input,query,requested:false)
      XCTAssertNil((old["impact"] as? Row)?["services"])
    }
  }
}
