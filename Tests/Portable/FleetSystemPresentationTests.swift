import Foundation
import XCTest
@testable import AgentMeterEngine

final class FleetSystemPresentationTests:XCTestCase {
  private let now = 1_798_761_900

  private func panel(_ name:FleetToolQuery.Name,_ input:ObjectMap,stale:Bool = false) throws -> ObjectMap {
    let query = FleetDashboard.query(name)
    let projected = try FleetProjection(query:query,key:Array(repeating:0x42,count:32)).project(input)
    var display = FleetToolDisplay(query:query,result:projected)
    let value = display.render(stale:stale,platform:"Windows")
    let bytes = try JSONSerialization.data(withJSONObject:value)
    XCTAssertFalse(String(decoding:bytes,as:UTF8.self).contains("private-"))
    if stale { XCTAssertTrue((value["rows"] as? [ObjectMap] ?? []).allSatisfy { $0["actionID"] == nil }) }
    return try XCTUnwrap(value["system"] as? ObjectMap)
  }

  func testSharedRuntimeHistoryUsesOnlySelectedReadingsAndKeepsGaps() throws {
    let tools:[ObjectMap] = [["id":"Ollama","cpuPercent":0,"processes":2,"memoryBytes":1024],
                             ["id":"Codex","cpuPercent":73,"processes":1]]
    let data:ObjectMap = ["timestamp":now,"fresh":false,"runtimes":["Ollama"],"tools":tools,
                          "runtimeCPUPercent":0,"platform":"Windows",
                          "history":[[now-120,55,10,80,50],[now-60,50,10,80,-1],[now,40,10,75,0]]]
    let panel = try XCTUnwrap(FleetSystemPresentation.shared(.savings,report:data))
    let cards = try XCTUnwrap(panel["cards"] as? [ObjectMap])
    XCTAssertEqual(cards.first?["value"] as? String,IncidentDisplay.measurement(0,"%"))
    XCTAssertEqual(cards.last?["value"] as? String,"—")
    let sections = try XCTUnwrap(panel["sections"] as? [ObjectMap])
    let runtimes = try XCTUnwrap(sections.first?["rows"] as? [[String]])
    XCTAssertEqual(runtimes.count,1)
    XCTAssertEqual(runtimes.first?.first,"Ollama")
    let bars = try XCTUnwrap(sections.last?["bars"] as? [[Any]])
    XCTAssertEqual(bars.count,3)
    XCTAssertEqual(bars.first?.first as? Double,5)
    XCTAssertTrue(bars[1][0] is NSNull)
    XCTAssertEqual(bars.last?.first as? Double,0)
    XCTAssertTrue((panel["notes"] as? [String])?.first?.contains("Historical") == true)
    XCTAssertNil(FleetSystemPresentation.shared(.settings,report:data))
    XCTAssertNil(FleetSystemPresentation.shared(.incidents,report:data))
    XCTAssertNil(FleetSystemPresentation.shared(.lab,report:data))
    XCTAssertNil(FleetSystemPresentation.shared(.diagnose,report:[:]))
    var incomplete = data
    incomplete["tokensPartial"] = true
    incomplete["tools"] = [["id":"Local AI","input":44,"cached":0,"output":11,"records":1,"cacheKnown":0] as ObjectMap]
    let partial = try XCTUnwrap(FleetSystemPresentation.shared(.savings,report:incomplete))
    let groups = try XCTUnwrap(partial["sections"] as? [ObjectMap])
    let usage = try XCTUnwrap(groups.last?["rows"] as? [[String]])
    XCTAssertEqual(groups.last?["title"] as? String,"Local AI feed since reporter midnight")
    XCTAssertTrue((partial["notes"] as? [String])?.contains(LabCommand.originNote) == true)
    XCTAssertEqual(usage.first,["Local AI","44","—","11","1"])
  }

  func testDiagnosticsRespectMissingCountersAndSettingsAccess() throws {
    let old = try panel(.diagnose,["source":"cache","readErrors":0,"monitor":["memoryBytes":0]])
    XCTAssertFalse((old["sections"] as? [ObjectMap] ?? []).contains { $0["title"] as? String == "AI process activity" })
    let reading:ObjectMap = ["linkedProcesses":3,"childProcesses":1,"directProcesses":2,
                             "writeBps":320,"childWriteBps":0,"directWriteBps":320,"diskWriteBps":NSNull(),
                             "diagnostics":[["check":"High AI writes","severity":"warning","reading":"private-note"]]]
    let current = try panel(.diagnose,reading)
    let sections = try XCTUnwrap(current["sections"] as? [ObjectMap])
    let process = try XCTUnwrap(sections.first { $0["title"] as? String == "AI process activity" })
    XCTAssertTrue((process["columns"] as? [String] ?? []).contains("Outbound"))
    XCTAssertEqual((process["rows"] as? [[String]])?.last?.last,IncidentDisplay.measurement(0,"bytes/s"))
    let settings = try panel(.settings,["includeChildren":false,"enabledSources":0,"pollSeconds":60,
                                        "thresholds":["cpuPct":70,"ramPct":30,"writeMBps":5],"path":"private-source"])
    XCTAssertEqual((settings["cards"] as? [ObjectMap])?.last?["value"] as? String,"No")
    XCTAssertEqual((settings["links"] as? [[String:String]])?.compactMap { $0["tool"] },["sources","accounts"])
  }

  func testIncidentsKeepBaselinesDistinctAndSeparateCosts() throws {
    let records:[ObjectMap] = [
      ["id":"private-child","rule":"child-writes","state":"open","severity":"warning",
       "observed":30_000,"baseline":10_000,"unit":"bytes/s","action":"private-note"],
      ["id":"private-cost","rule":"cost-spike","state":"recovered","severity":"review",
       "observed":0,"baseline":NSNull(),"unit":"estimated USD / 15 min"]
    ]
    let general = try panel(.incidents,["rows":records],stale:true)
    let items = try XCTUnwrap(general["findings"] as? [ObjectMap])
    XCTAssertEqual(items.count,1)
    XCTAssertEqual(items.first?["observedFraction"] as? Double,1)
    XCTAssertEqual(items.first?["baselineFraction"] as? Double,1.0/3.0)
    let costs = try panel(.incidentCosts,["rows":records],stale:true)
    let cost = try XCTUnwrap((costs["findings"] as? [ObjectMap])?.first)
    XCTAssertEqual(cost["baseline"] as? String,"—")
    XCTAssertNil(cost["baselineFraction"])
    XCTAssertNil(cost["observedFraction"])
  }

  func testModelLabKeepsTimingAndFiltersPrivateLabels() throws {
    let group:ObjectMap = ["model":"private-model","source":"private-account","hostID":"private-host",
                           "runtime":"ollama","runtimeVersion":"1.0.0","contextTokens":8192,
                           "requests":2,"completed":1,"failures":1,"weightedDecodeTPS":40,
                           "metrics":["ttft-ms":["samples":1,"p50":0,"p95":0]]]
    let report = try panel(.lab,["observations":2,"rows":[group],"remoteExcluded":1])
    let build = try XCTUnwrap((report["builds"] as? [ObjectMap])?.first)
    XCTAssertTrue((build["label"] as? String)?.contains("ollama 1.0.0") == true)
    let summary = try XCTUnwrap(build["panel"] as? ObjectMap)
    let percentiles = try XCTUnwrap((summary["sections"] as? [ObjectMap])?.last?["rows"] as? [[String]])
    XCTAssertEqual(percentiles.first?.dropFirst().map { $0 },["1","0","—","0","—"])
    XCTAssertEqual((build["choices"] as? [[String:String]])?.compactMap { $0["key"] },["completed","ttft-ms"])
  }
}
