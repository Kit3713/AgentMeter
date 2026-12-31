import Foundation
import XCTest
@testable import AgentMeterEngine

/// Independent arithmetic on synthetic v1 observations. No OS counter,
/// connection or installed profile is read by these tests.
final class FleetMeasurementTests:XCTestCase {
  private let now = 1_800_000_000
  private typealias Row = ObjectMap

  private func host(_ name:String,os:String = "Linux",age:Int = 0,cores:Int = 4,
                    cpu:Double? = nil,memory:Int? = nil,writes:Int? = nil,seconds:Double = 2) -> MachineReport {
    let load = Load(t:now-age,seconds:seconds,cores:cores,physical:123_456,systemCPU:25,
                    swap:nil,thermal:"Unknown",cpu:cpu,memory:memory,written:writes,
                    direct:nil,children:nil,other:nil,visible:8,sampled:8)
    let impact = Impact(load:load,rows:[],notes:[])
    return MachineReport(name:name,platform:os,sample:impact)
  }

  private func folder(_ reports:[MachineReport]) throws -> URL {
    let location = home.appendingPathComponent("Shared")
    try fm.createDirectory(at:location,withIntermediateDirectories:true)
    for item in reports {
      XCTAssertTrue(item.valid)
      try JSONEncoder().encode(item).write(to:location.appendingPathComponent(item.id+MachineReport.suffix))
    }
    return location
  }

  func testZeroAbsenceAndSeparateJobEvidence() throws {
    try FleetFixtures.isolated {
      let resource = host("basic")
      let blank = FleetSummary([resource],now:now)
      XCTAssertEqual(blank.hosts,1)
      XCTAssertEqual(blank.partialHosts,1)
      XCTAssertTrue(blank.label.contains("— agents · — tokens"))
      for key in ["tokens","jobs","estimatedAgents","records","cpuPercent","memoryBytes","writeBps"] {
        XCTAssertEqual(blank.reporting[key],0)
      }
      XCTAssertNil(blank.reportingCores)
      XCTAssertNil(blank.aiCPUPercent)
      XCTAssertNil(blank.memoryBytes)
      XCTAssertNil(blank.writeBps)
      var idle = host("idle",cpu:0,memory:0,writes:0)
      idle.tools = []
      idle.jobs = 7
      var partial = host("legacy")
      partial.tokens = []
      partial.tokensSince = midnight(now)
      let result = FleetSummary([resource,idle,partial],now:now)
      XCTAssertEqual(result.jobs,7)
      XCTAssertEqual(result.reporting["jobs"],1)
      XCTAssertEqual(result.reporting["estimatedAgents"],1)
      XCTAssertEqual(result.reporting["tokens"],2)
      XCTAssertEqual(result.reporting["records"],1)
      XCTAssertEqual(result.reportingCores,4)
      XCTAssertEqual(result.aiCPUPercent,0)
      XCTAssertEqual(result.memoryBytes,0)
      XCTAssertEqual(result.writeBps,0)
      XCTAssertEqual(result.processStorageBps,0)
      XCTAssertNil(result.windowsTransferBps)
      XCTAssertTrue(result.label.contains("≈0 agents · 0 tokens"))
      XCTAssertTrue(result.leaders.isEmpty)
    }
  }

  func testMixedPlatformCountsRatesAndPricingUseTheirOwnDenominators() throws {
    try FleetFixtures.isolated {
      var a = host("alpha",os:"macOS",age:150,cores:4,cpu:40,memory:50,writes:5)
      a.machineID = FleetFixtures.north
      a.tools = [FleetTool(id:"Claude",agents:3,input:5,records:1,priced:1,estimatedUSD:0.15,cacheKnown:1)]
      var b = host("beta",os:"Windows",age:-10,cores:12,cpu:1_200,memory:150,writes:15)
      b.machineID = FleetFixtures.south
      b.tokensSince = midnight(now)
      b.tokens = [TokenTotal(provider:"Codex",input:9,cached:1,output:2)]
      var copy = host("copy",os:"macOS",cores:4,cpu:400,memory:999,writes:999)
      copy.machineID = a.machineID
      let missing = host("unknown",cores:64)
      let old = host("stale",age:151,cores:32,cpu:3_200,memory:999,writes:999)
      let skew = host("future",age:-11,cores:32,cpu:3_200,memory:999,writes:999)
      let all = MachineReport.merge(.init(items:[a,b]),.init(items:[copy,missing,old,skew]),now:now)
      XCTAssertEqual(all.items.count,5)
      let summary = FleetSummary(all.items,now:now)
      XCTAssertEqual(summary.hosts,3)
      XCTAssertEqual(summary.stale,2)
      XCTAssertEqual(summary.reporting["cpuPercent"],2)
      XCTAssertEqual(summary.reportingCores,16)
      XCTAssertEqual(summary.aiCPUPercent,77.5)
      XCTAssertEqual(summary.memoryBytes,200)
      XCTAssertEqual(summary.writeBps,9)
      XCTAssertEqual(summary.processStorageBps,2)
      XCTAssertEqual(summary.windowsTransferBps,7)
      XCTAssertEqual(summary.reporting["processStorage"],1)
      XCTAssertEqual(summary.reporting["windowsTransfers"],1)
      XCTAssertEqual(summary.tokens,17)
      XCTAssertEqual(summary.cached,1)
      XCTAssertNil(summary.cacheKnown)
      XCTAssertEqual(summary.records,1)
      XCTAssertEqual(summary.priced,1)
      XCTAssertEqual(summary.reporting["tokens"],2)
      XCTAssertEqual(summary.reporting["records"],1)
      XCTAssertEqual(summary.reporting["estimatedUSD"],1)
      XCTAssertEqual(summary.reporting["incompletePricing"],1)
      XCTAssertEqual(summary.estimatedUSD,0.15)
      XCTAssertTrue(summary.apiLabel?.hasSuffix("*") == true)
      let bridge = try FleetBridge.summary(all,now:now,decorated:true)
      XCTAssertEqual(bridge["reportingCores"] as? Int,16)
      XCTAssertEqual(bridge["processStorageBps"] as? Int,2)
      XCTAssertEqual(bridge["windowsTransferBps"] as? Int,7)
      XCTAssertTrue((bridge["estimatedLabel"] as? String)?.hasSuffix("*") == true)
      let wire = try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(a)) as? Row)
      XCTAssertNil(wire["reportingCores"])
      XCTAssertNil(wire["reporting"])
      XCTAssertNil(wire["processStorageBps"])
    }
  }

  func testHostFilterMatchesTotalsBeforePaginationAndHistoryAgeUsesEachPoint() throws {
    try FleetFixtures.isolated {
      var a = host("alpha",cpu:40,memory:50,writes:5)
      var b = host("beta",os:"Windows",cores:12,cpu:1_200,memory:150,writes:15)
      a.tools = [FleetTool(id:"Codex",agents:2,input:40,records:2)]
      b.tools = [FleetTool(id:"Claude",agents:1,input:5,records:1)]
      var points = [[now-600,32,250,900,14]]
      a.includeHistory(&points)
      let path = try folder([b,a])
      let selected = try FleetHub.response(["--by","hosts","--filter","BeTa"],now:now,folder:path)
      XCTAssertEqual(selected["fresh"] as? Int,1)
      XCTAssertEqual(selected["tokens"] as? Int,5)
      XCTAssertEqual(selected["estimatedAgents"] as? Int,1)
      XCTAssertEqual(selected["aiCPUPercent"] as? Double,100)
      XCTAssertEqual(selected["writeBps"] as? Int,7)
      XCTAssertEqual(selected["windowsTransferBps"] as? Int,7)
      XCTAssertNil(selected["processStorageBps"])
      XCTAssertEqual((selected["rows"] as? [Row])?.first?["writeBasis"] as? String,"process transfers")
      let page = try FleetHub.response(["--by","hosts","--limit","1"],now:now,folder:path)
      XCTAssertEqual(page["matches"] as? Int,2)
      XCTAssertEqual((page["rows"] as? [Row])?.count,1)
      XCTAssertEqual(page["tokens"] as? Int,45)
      XCTAssertEqual(page["aiCPUPercent"] as? Double,77.5)
      let data = try FleetHub.response(["--by","history","--host","alpha"],now:now,folder:path)
      let rows = try XCTUnwrap(data["rows"] as? [Row])
      XCTAssertEqual(rows.compactMap { $0["ageSeconds"] as? Int },[0,600])
      XCTAssertEqual(rows.last?["cpuPct"] as? Double,3.2)
      XCTAssertEqual(rows.last?["memoryBytes"] as? Int,250)
      XCTAssertEqual(rows.last?["writeBasis"] as? String,"process storage")
    }
  }

  func testOverCapacityCPUIsUnavailableWithoutErasingOtherFields() throws {
    try FleetFixtures.isolated {
      let a = host("alpha",cpu:40,memory:50)
      let base = host("overshoot",cores:64,memory:150,writes:0)
      var raw = try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(base)) as? Row)
      raw["aiCPUPercent"] = 101.0
      raw["runtimeCPUPercent"] = 100.1
      raw["history"] = [[now-60,1010,333,0,1001],[now,999,333,55,942]]
      let skew = try JSONDecoder().decode(MachineReport.self,from:JSONSerialization.data(withJSONObject:raw))
      XCTAssertTrue(skew.valid)
      let total = FleetSummary([a,skew],now:now)
      XCTAssertEqual(total.aiCPUPercent,10)
      XCTAssertEqual(total.reportingCores,4)
      XCTAssertEqual(total.reporting["cpuPercent"],1)
      XCTAssertEqual(total.memoryBytes,200)
      XCTAssertEqual(total.writeBps,0)
      XCTAssertNil(total.leaders["runtimeCPUPercent"])
      let inventory = MachineReport.Inventory(items:[skew])
      let expected = [[now-60,-1,333,0,-1],[now,-1,150,0,-1]]
      let path = home.appendingPathComponent("timeline.sqlite")
      try FleetTimeline.record(inventory,now:now,file:path)
      for current in [inventory,MachineReport.Inventory()] {
        let list = try FleetTimeline.hosts(now:now,since:now-120,until:now+1,file:path,
                                           inventory:current,peers:[],policy:nil)
        XCTAssertEqual(list.first?.history,expected)
      }
      XCTAssertEqual(skew.history?.first?[1],1010)
      let preview = FleetDashboardPreview(host:.init(id:"overshoot",machineID:nil),report:skew,now:now,fresh:true)
      XCTAssertNil(preview.metrics["aiCPUPercent"])
      XCTAssertEqual(preview.metrics["aiMemoryBytes"] as? Int,150)
    }
  }

  func testLegacyAliasKeepsWindowsTransfersOutOfLinuxStorageHistory() throws {
    try FleetFixtures.isolated {
      let path = home.appendingPathComponent("alias.sqlite")
      let earlier = now - 3600
      // A v1 controller archived an unpinned Windows reporter under this
      // alias. Its transfer counter includes non-storage I/O.
      do {
        let db = try XCTUnwrap(FleetTimeline.database(path,write:true))
        try db.run("""
          INSERT INTO hosts VALUES('legacy:desk','desk','Windows','',\(earlier),0,'folder');
          INSERT INTO samples VALUES('legacy:desk',\(earlier),\(earlier),1000,700,1000,-1);
          """)
      }
      func selected(_ reports:[MachineReport], at time:Int) throws -> FleetTimeline.Host {
        let hosts = try FleetTimeline.hosts(now:time,since:earlier,until:time+1,file:path,
                                            inventory:.init(items:reports),peers:[],policy:nil)
        XCTAssertEqual(hosts.count,1)
        let result = try XCTUnwrap(hosts.first)
        XCTAssertEqual(result.key,"legacy:desk")
        XCTAssertNil(result.machineID)
        return result
      }

      let linux = host("Desk",age:120,cores:8,cpu:400,memory:100,writes:20)
      let second = host("desk",age:60,cores:8,cpu:0,memory:101,writes:0)
      let windows = host("desk",os:"Windows",cores:8,cpu:80,memory:250,writes:60)
      // A cache may arrive before the archive writer. It gets the same
      // isolation as a persisted observation, including case-only renames.
      let current = try selected([linux],at:now-120)
      XCTAssertEqual(current.history,[[now-120,500,100,10,-1]])
      for report in [linux,second] {
        try FleetTimeline.record(.init(items:[report]),now:report.timestamp,file:path)
      }
      let saved = try selected([],at:now-60)
      XCTAssertEqual(saved.platform,"Linux")
      XCTAssertEqual(saved.history.map { $0[3] },[10,0])
      try FleetTimeline.record(.init(items:[windows]),now:now,file:path)
      let back = try selected([],at:now)
      XCTAssertEqual(back.platform,"Windows")
      XCTAssertEqual(back.history.map { $0[3] },[1000,30])
      let prior = try selected([second],at:now)
      XCTAssertEqual(prior.history.map { $0[3] },[10,0])
      let db = try XCTUnwrap(FleetTimeline.database(path,write:false))
      XCTAssertEqual(try db.scalar("PRAGMA user_version"),1)
      XCTAssertEqual(try db.scalar("SELECT writes FROM samples WHERE key='legacy:desk' AND t=\(earlier)"),1000)
    }
  }

  func testOverCapacityDoesNotLeakThroughProviderOrPhoneProjections() throws {
    try FleetFixtures.isolated {
      var report = host("worker",memory:25)
      var raw = try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(report)) as? Row)
      raw["aiCPUPercent"] = 101
      report = try JSONDecoder().decode(MachineReport.self,from:JSONSerialization.data(withJSONObject:raw))
      report.tools = [FleetTool(id:"Codex",cpuPercent:100.1,memoryBytes:25)]
      report.readings = ["processes":[FleetReading(tool:"Codex",values:["cpuPct":101,"memoryBytes":25])]]
      let path = try folder([report])
      for group in ["providers","processes"] {
        let data = try FleetHub.response(["--by",group,"--details"],now:now,folder:path)
        let row = try XCTUnwrap((data["rows"] as? [Row])?.first)
        XCTAssertNil(row["cpuPct"])
        XCTAssertNil(row["cpuPercent"])
        XCTAssertEqual((row["memoryBytes"] as? NSNumber)?.intValue,25)
      }
      let preview = FleetDashboardPreview(host:.init(id:report.id,machineID:nil),report:report,now:now,fresh:true)
      let qt = try FleetBridge.summary(.init(items:[report]),now:now,decorated:true)
      let machine = try XCTUnwrap((qt["machines"] as? [Row])?.first)
      for projected in [machine,preview.sharedReport(preview.metrics)] {
        let tool = try XCTUnwrap((projected["tools"] as? [Row])?.first)
        XCTAssertNil(tool["cpuPercent"])
        XCTAssertEqual(tool["memoryBytes"] as? Int,25)
        let groups = try XCTUnwrap(projected["readings"] as? [String:[Row]])
        let values = try XCTUnwrap(groups["processes"]?.first?["values"] as? Row)
        XCTAssertNil(values["cpuPct"])
        XCTAssertEqual((values["memoryBytes"] as? NSNumber)?.intValue,25)
      }
      let hub = try XCTUnwrap(JSONSerialization.jsonObject(with:Aggregator.phone([report],now:now)) as? Row)
      var documents = [hub]
      #if !os(Windows)
      let history = History()
      history.tick(now)
      documents.append(PhoneFeed.document(history.snapshot().meter,impact:nil,savings:nil,machines:[report],
                                          names:[:],titles:false,now:now))
      #endif
      for document in documents {
        let row = try XCTUnwrap((document["machines"] as? [Row])?.first)
        XCTAssertNil(row["cpu"])
        XCTAssertEqual(row["mem"] as? Int,25)
      }
      XCTAssertEqual(report.tools?.first?.cpuPercent,100.1)
      XCTAssertEqual(report.readings?["processes"]?.first?.values["cpuPct"],101)
    }
  }

  func testMinuteWinnerAndArithmeticErrorBounds() throws {
    try FleetFixtures.isolated {
      let first = now-3600
      let panel = FleetDisplay.timeline([[first+5,900],[first+59,-1],[first+120,1010],[first+90,0],
                                         [first+88,900],[first+180,321],[now,950]],start:first)
      let values = try XCTUnwrap(panel["values"] as? [Any])
      XCTAssertEqual(values.count,60)
      XCTAssertTrue(values[0] is NSNull)
      XCTAssertEqual(values[1] as? Double,0)
      XCTAssertTrue(values[2] is NSNull)
      XCTAssertEqual(values[3] as? Double,32.1)
      var actual = 0.0, reports = [MachineReport]()
      for i in 0..<32 {
        let cores = 1+i%16
        let cpu = Double(1_234+i*7)/100
        let bytes = i*19, duration = Double(2+i%7)
        let r = host("m\(i)",cores:cores,cpu:cpu*Double(cores),writes:bytes,seconds:duration)
        let compact = Double(r.point[1])/10
        XCTAssertLessThanOrEqual(abs(compact-cpu),0.05+1e-12)
        actual += Double(bytes)/duration
        reports.append(r)
        let summary = FleetSummary(reports,now:now)
        let shown = Double(try XCTUnwrap(summary.writeBps))
        XCTAssertLessThanOrEqual(shown,actual)
        XCTAssertLessThan(actual,shown+Double(i+1))
      }
    }
  }
}
