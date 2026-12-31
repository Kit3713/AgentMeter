import Foundation
import XCTest
@testable import AgentMeterEngine

/// Controller-only fixtures. Never contact a machine or sample a process.
final class FleetActivityPresentationTests:XCTestCase {
  private let now = 1_805_123_400
  private let opaque = String(repeating:"a",count:32)

  private func read(_ query:FleetToolQuery,_ result:ObjectMap,platform:String = "Linux",stale:Bool = false) throws -> ObjectMap {
    var view = FleetToolDisplay(query:query,result:result)
    let data = try JSONSerialization.data(withJSONObject:view.render(stale:stale,platform:platform))
    let display = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? ObjectMap)
    return try XCTUnwrap(display["activity"] as? ObjectMap)
  }

  func testSharedActivityRetainsUnknownCountersAndHistoricalScope() throws {
    let readings:[String:[ObjectMap]] = [
      "agents":[["tool":"Codex","values":["running":1.0,"total":2.0,"last15mUncached":0.0]]],
      "processes":[["tool":"Claude","values":["cpuPct":0.0,"memoryBytes":256.0]]]]
    let history = [[now-180,100,70,1000,1],[now-120,-1,0,-1,1],[now-60,0,-1,0,1],[now,200,1024,512,1]]
    let report:ObjectMap = ["timestamp":now,"fresh":false,"platform":"Windows","sampleSeconds":1,
                            "readings":readings,"history":history,"writeBytesPerSecond":0,"busy":0]
    let agents = try XCTUnwrap(FleetActivityPresentation.shared(.agents,report:report))
    let stats = try XCTUnwrap(agents["metrics"] as? [ObjectMap])
    XCTAssertEqual(stats[0]["value"] as? String,"—")
    XCTAssertEqual(stats[1]["value"] as? String,"0")
    XCTAssertEqual(agents["historical"] as? Bool,true)
    let cells = try XCTUnwrap((agents["rows"] as? [ObjectMap])?.first?["cells"] as? [String])
    XCTAssertEqual(Array(cells.suffix(4)),["2","0","—","—"])
    let live = try XCTUnwrap(FleetActivityPresentation.shared(.diskLive,report:report))
    let charts = try XCTUnwrap(live["charts"] as? [ObjectMap])
    XCTAssertTrue(charts.allSatisfy { ($0["bucketOrigin"] as? Int) == 0 && ($0["bucketSeconds"] as? Int) == 60 })
    let writes = try XCTUnwrap(charts.first?["points"] as? [ObjectMap])
    XCTAssertEqual(writes.compactMap { $0["time"] as? Int },[now-180,now-60,now])
    XCTAssertEqual(writes.compactMap { $0["value"] as? Double },[1000,0,512])
    XCTAssertEqual(charts.first?["title"] as? String,"AI transfers")
    let process = try XCTUnwrap((live["rows"] as? [ObjectMap])?.first)
    XCTAssertNil(process["selector"])
    XCTAssertEqual((process["cells"] as? [String])?[1],"—")
    XCTAssertTrue((live["notes"] as? [String])?.contains(where:{ $0.contains("network") }) == true)
    XCTAssertNil(FleetActivityPresentation.shared(.impact,report:report))
    XCTAssertNil(FleetActivityPresentation.shared(.agents,report:[:]))
  }

  func testManagedTreeKeepsDirectAndBranchBytesSeparateAndRedactsNames() throws {
    var query = FleetToolQuery(name:.tree)
    query.selections = ["--details":""]
    let node:ObjectMap = ["id":"private-session","label":"private-title","kind":"session","state":"busy",
                          "depth":2,"evidence":"session-log","provider":"Codex","model":"private-model",
                          "direct":["total":0,"writtenBytes":0],"inclusive":["total":42,"writtenBytes":120]]
    let projected = try FleetProjection(query:query,key:[UInt8](repeating:0x21,count:32)).project(
      ["rows":[node],"from":now+1-3600,"until":now+1])
    let report = try FleetToolReports.checked(query,projected,at:now)
    let table = try read(query,report)
    let row = try XCTUnwrap((table["rows"] as? [ObjectMap])?.first)
    XCTAssertEqual(row["depth"] as? Int,2)
    XCTAssertEqual((row["cells"] as? [String])?[2],"42")
    XCTAssertEqual((row["direct"] as? [String])?[2],"0")
    XCTAssertEqual((row["cells"] as? [String])?.last,"120 B")
    XCTAssertEqual((row["direct"] as? [String])?.last,"0 B")
    XCTAssertTrue(FleetID.valid(try XCTUnwrap(row["selector"] as? String)))
    XCTAssertFalse(String(describing:table).contains("private-"))
  }

  func testScopedLiveCountersAreNeverReplacedByControllerReadings() throws {
    let query = FleetToolQuery(name:.impactLive)
    let raw:ObjectMap = ["impact":["cpuPct":100,"cpuPctRaw":102,"linkedProcesses":2,"cpuSamples":1],
                         "rows":[["processID":opaque,"provider":"Codex","child":true,"writeBps":0] as ObjectMap],
                         "sampleSeconds":10,"sampleSource":"cache"]
    let content = try read(query,raw,platform:"Windows",stale:true)
    let tiles = try XCTUnwrap(content["metrics"] as? [ObjectMap])
    XCTAssertEqual(tiles.first?["value"] as? String,"102%")
    XCTAssertEqual(tiles[1]["value"] as? String,"—")
    let row = try XCTUnwrap((content["rows"] as? [ObjectMap])?.first)
    XCTAssertEqual(row["selector"] as? String,opaque)
    XCTAssertEqual((row["cells"] as? [String])?[1],"Child")
    XCTAssertEqual((row["cells"] as? [String])?[5],"0 B/s")
    XCTAssertEqual(content["historical"] as? Bool,true)
    XCTAssertTrue((content["charts"] as? [ObjectMap])?.isEmpty == true)
    let agents = try read(FleetToolQuery(name:.agents),["sessions":[["id":opaque,"tokens":0]]])
    let session = try XCTUnwrap((agents["rows"] as? [ObjectMap])?.first)
    XCTAssertEqual((session["cells"] as? [String])?[3],"—")
  }

  private func load(_ t:Int,seconds:Double = 10) -> Load {
    Load(t:t,seconds:seconds,cores:4,physical:1000,systemCPU:65,swap:nil,thermal:"Unknown",
         cpu:100,memory:60,read:0,written:100,direct:40,children:60,other:nil,visible:2,sampled:2)
  }

  func testChartAdjacencyNeverRequiresMoreThanOneSamplePerMinute() {
    let start = now - 17
    for (duration,width) in [(3600,60),(7200,60),(7201,61),(86_400,720),(604_800,5040)] {
      var chart:ObjectMap = [:]
      ResourceSeries.annotateChart(&chart,from:start,until:start+duration)
      XCTAssertEqual(chart["bucketOrigin"] as? Int,width == 60 ? 0 : start)
      XCTAssertEqual(chart["bucketSeconds"] as? Int,width)
    }
    var invalid:ObjectMap = [:]
    ResourceSeries.annotateChart(&invalid,from:now,until:now)
    XCTAssertTrue(invalid.isEmpty)
  }

  func testArchiveSeriesUsesOnlyMeasuredIntervalsAndFitsOneWireRead() throws {
    let range = (now-7199)..<(now+1)
    var series = ResourceSeries(range)
    XCTAssertEqual(series.step,60)
    series.append(load(range.lowerBound-1))
    series.append(load(range.lowerBound+2,seconds:0))
    series.append(load(range.lowerBound+10))
    var later = load(range.lowerBound+30,seconds:20)
    later.cpu = 200
    later.written = nil
    later.direct = nil
    later.children = nil
    later.peakMemoryBytes = 170
    series.append(later)
    var unknown = load(now)
    unknown.cpu = nil
    unknown.read = nil
    unknown.children = 0
    series.append(unknown)
    let rows = series.rows
    XCTAssertEqual(rows.count,2)
    XCTAssertEqual(rows[0]["writeBps"] as? Double,10)
    XCTAssertEqual(rows[0]["peakMemoryBytes"] as? Int,170)
    XCTAssertEqual(try XCTUnwrap(rows[0]["cpuPercent"] as? Double),125.0/3,accuracy:0.001)
    XCTAssertNil(rows[1]["cpuPercent"])
    XCTAssertNil(rows[1]["readBps"])
    XCTAssertEqual(rows[1]["childWriteBps"] as? Double,0)
    for name in [FleetToolQuery.Name.impact,.disk] {
      var query = FleetToolQuery(name:name)
      query.since = "2h"
      query.selections = ["--details":""]
      let raw:ObjectMap = ["from":range.lowerBound,"until":range.upperBound,"samples":3,"series":rows]
      let projection = FleetProjection(query:query,key:[UInt8](repeating:0x29,count:32))
      let data = try JSONSerialization.data(withJSONObject:projection.project(raw))
      XCTAssertLessThan(data.count,FleetInspection.maximum)
      let received = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? ObjectMap)
      let checked = try FleetToolReports.checked(query,received,at:now)
      let panel = try read(query,checked)
      let charts = try XCTUnwrap(panel["charts"] as? [ObjectMap])
      XCTAssertEqual(charts.count,4)
      XCTAssertTrue(charts.allSatisfy { ($0["bucketOrigin"] as? Int) == 0 && ($0["bucketSeconds"] as? Int) == 60 })
      var unexpected = received
      var extras = rows
      extras[0]["path"] = "untrusted"
      unexpected["series"] = extras
      XCTAssertThrowsError(try FleetToolReports.checked(query,unexpected,at:now))
      query.selections = nil
      let legacy = try FleetProjection(query:query,key:nil).project(raw)
      XCTAssertNil(legacy["series"])
      XCTAssertNoThrow(try FleetToolReports.checked(query,legacy,at:now))
    }
  }

  func testBoundsVersionAndOptions() throws {
    let range = now-7199..<now+1
    var series = ResourceSeries(range)
    for t in range { series.append(load(t,seconds:1)) }
    XCTAssertEqual(series.rows.count,ResourceSeries.limit)
    let data = try JSONSerialization.data(withJSONObject:series.rows)
    XCTAssertLessThan(data.count,FleetInspection.maximum)
    let point = try XCTUnwrap(series.rows.first)
    XCTAssertThrowsError(try ResourceSeries.checked([point,point],range:range,samples:120))
    XCTAssertThrowsError(try ResourceSeries.checked([point],range:range,samples:1))
    XCTAssertThrowsError(try ResourceSeries.checked([["sampleEnd":now+1,"samples":1]],range:range,samples:1))
    XCTAssertThrowsError(try ResourceSeries.checked([["sampleEnd":now,"samples":1,"cpuPercent":true]],range:range,samples:1))
    XCTAssertFalse(FleetTools.supportsSeries(nil))
    XCTAssertFalse(FleetTools.supportsSeries("0.8.0"))
    XCTAssertTrue(FleetTools.supportsSeries("0.8.1-dev.1"))
    XCTAssertTrue(FleetTools.supportsSeries("0.8.1"))
    XCTAssertTrue(FleetTools.supportsSeries("0.10.0"))
    for tool in ["impact","disk"] {
      XCTAssertTrue(try ResourceOptions([tool,"--since","1h","--details","--json"],now:now).details)
      XCTAssertThrowsError(try ResourceOptions([tool,"--details"],now:now))
      XCTAssertThrowsError(try ResourceOptions([tool,"--since","1h","--compact","--details"],now:now))
      let query = try FleetToolQuery(FleetControlCommand.Options(["inspect","studio",tool,"--since","1h","--details"]),now:now)
      XCTAssertTrue(query.details)
      XCTAssertEqual(query.permission,.insights)
      XCTAssertFalse(query.liveOnly)
    }
  }
}
