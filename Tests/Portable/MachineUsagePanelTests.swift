import Foundation
import XCTest
@testable import AgentMeterEngine

final class MachineUsagePanelTests:XCTestCase {
  private let key = String(repeating:"a",count:32)
  private let stamp = 1_798_761_900

  private func panel(_ name:FleetToolQuery.Name,_ report:ObjectMap,by:String? = nil,
                     metric:String? = nil,stale:Bool = false) throws -> ObjectMap {
    var query = FleetToolQuery(name:name)
    if let by { query.by = by }
    if let metric { query.metric = metric }
    let result = try XCTUnwrap(MachineUsagePanel.managed(query:query,report:report,stale:stale))
    let data = try JSONSerialization.data(withJSONObject:result)
    let text = String(decoding:data,as:UTF8.self)
    XCTAssertFalse(text.contains(key))
    XCTAssertFalse(text.contains("private-"))
    return try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? ObjectMap)
  }

  private func part(_ page:ObjectMap,_ index:Int = 0) throws -> ObjectMap {
    let items = try XCTUnwrap(page["sections"] as? [ObjectMap])
    return try XCTUnwrap(items.indices.contains(index) ? items[index] : nil)
  }

  func testHistoryOrderingMaskedAccountColumnsAndAbsentIntervals() throws {
    let raw:ObjectMap = ["keys":[key],"sampleSource":"archive","rows":[
      ["start":stamp,"total":90,"counts":[90]],["start":stamp-7200,"total":7,"counts":[7]]
    ] as [ObjectMap]]
    let result = try panel(.history,raw,by:"1h")
    let section = try part(result)
    XCTAssertEqual(section["mode"] as? String,"time")
    XCTAssertEqual(section["bars"] as? [[Int]],[[7],[90]])
    XCTAssertEqual((section["columns"] as? [String])?.last,"Account aaaaaaaa")
    XCTAssertEqual((section["rows"] as? [[String]])?.first?.last,"7")
    XCTAssertTrue((result["notes"] as? [String])?.contains(where: { $0.contains("omitted") }) == true)
    XCTAssertNil(MachineUsagePanel.managed(query:FleetToolQuery(name:.history),report:[:],stale:true))
  }

  func testQuotaSnapshotsSeparateZeroMissingAndExpiredReadings() throws {
    let windows:[ObjectMap] = [
      ["provider":"Codex","account":key,"minutes":300,"remainingPct":0,"usedPct":100,"state":"fresh","observed":stamp],
      ["provider":"Claude","account":key,"minutes":10080,"remainingPct":66,"state":"reset passed"],
      ["minutes":300,"state":"no 5h cap"],["minutes":10080,"state":"not reported"]
    ]
    let result = try panel(.quotas,["windows":windows],stale:true)
    let section = try part(result)
    let cells = try XCTUnwrap(section["rows"] as? [[String]])
    XCTAssertEqual(cells[0][1],"0%")
    XCTAssertEqual(cells[0][3],"At capture")
    XCTAssertEqual(cells[1][1],"—")
    XCTAssertEqual(cells[2][3],"No 5h cap")
    let bars = try XCTUnwrap(section["bars"] as? [[Any]])
    XCTAssertEqual(bars.first?.first as? Int,0)
    XCTAssertTrue(bars.dropFirst().allSatisfy { $0.first is NSNull })
    let entry:ObjectMap = ["tool":"Codex","values":["minutes":300.0,"remainingPct":0.0,"observed":Double(stamp)]]
    var snapshot:ObjectMap = ["fresh":false,"timestamp":stamp,"readings":["quotas":[entry]]]
    XCTAssertNil(MachineUsagePanel.shared(page:"Quotas",report:snapshot))
    snapshot["fresh"] = true
    let shared = try XCTUnwrap(MachineUsagePanel.shared(page:"Quotas",report:snapshot))
    XCTAssertEqual(try part(shared)["bars"] as? [[Int]],[[0]])
    XCTAssertTrue((shared["links"] as? [[String:String]])?.isEmpty == true)
  }

  func testComparisonKeepsCoverageAndMissingDeltaWithoutRecalculation() throws {
    let row:ObjectMap = ["key":"Codex","value":0,"total":20,"known":1,"records":2,"state":"partial",
                         "delta":NSNull(),"previous":["value":4],"input":17,"output":3,"cached":0,"cacheKnown":0]
    let report:ObjectMap = ["rows":[row],"overall":row]
    let result = try panel(.analytics,report,metric:"cache-rate")
    let ranked = try part(result)
    let cells = try XCTUnwrap(ranked["rows"] as? [[String]])
    XCTAssertEqual(Array(cells[0].prefix(5)),["Codex","0%","4%","—","1 / 2"])
    XCTAssertEqual(ranked["bars"] as? [[Int]],[[0,4]])
    let mix = try part(result,1)
    let points = try XCTUnwrap(mix["bars"] as? [[Any]])
    XCTAssertTrue(points[0][1] is NSNull)
    XCTAssertEqual((mix["rows"] as? [[String]])?.first?[3],"—")
    let costs = try panel(.analyticsCosts,["overall":["value":1_500_000],"rows":[]])
    let cards = try XCTUnwrap(costs["cards"] as? [ObjectMap])
    XCTAssertFalse((cards.first?["value"] as? String ?? "").contains("1500000"))
    XCTAssertEqual(cards.first?["detail"] as? String,"API equivalent · USD")
  }

  func testCustomHistoryBreakdownKeepsCostScopeAndReportedFields() throws {
    let history = try panel(.history,["rows":[["start":stamp,"total":21]]])
    let tools = (history["links"] as? [[String:String]] ?? []).compactMap { $0["tool"] }
    XCTAssertTrue(tools.contains("query"))
    XCTAssertTrue(tools.contains("query costs"))
    XCTAssertEqual(FleetToolQuery(name:.query).permission,.insights)
    XCTAssertEqual(FleetToolQuery(name:.queryCosts).permission,.costs)
    let sample:ObjectMap = ["key":"Codex","input":18,"output":3,"total":21,"value":21,"known":1,
                            "records":1,"activeMinutes":1,"peakOutput":3,"cacheKnown":0,"failed":0,
                            "avgUncached":21,"estimatedUSD":987.65,"pricedRecords":1]
    let data:ObjectMap = ["overall":sample,"rows":[sample]]
    let breakdown = try panel(.query,data)
    let sections = try XCTUnwrap(breakdown["sections"] as? [ObjectMap])
    let titles = sections.compactMap { $0["title"] as? String }
    XCTAssertTrue(["Efficiency","Reporting coverage","Pace","Peaks","Outcomes"].allSatisfy(titles.contains))
    XCTAssertFalse(titles.contains("API components"))
    let costs = try panel(.queryCosts,data)
    XCTAssertTrue((costs["sections"] as? [ObjectMap])?.contains { $0["title"] as? String == "API components" } == true)
  }

  func testSharedUsageUsesOneSourceAndNeverLeaksPrivateNames() throws {
    let usage:ObjectMap = ["tool":"Codex","account":"private-account","cacheKnown":1,"records":2,
                           "values":["cached":0.0,"input":5.0,"output":3.0,"total":8.0,"estimatedUSD":0.0,"pricedRecords":2.0]]
    let model:ObjectMap = ["tool":"Codex","model":"private-model","values":["cached":0.0,"input":4.0,"output":1.0]]
    let snapshot:ObjectMap = ["timestamp":stamp,"tokensSince":stamp-3600,"fresh":true,"tokensPartial":true,
                              "readings":["usage":[usage],"models":[model]],
                              "tools":[["id":"Codex","input":5,"cached":0,"output":3] as ObjectMap]]
    for name in ["History","Analytics","Costs"] {
      let page = try XCTUnwrap(MachineUsagePanel.shared(page:name,report:snapshot))
      let data = try JSONSerialization.data(withJSONObject:page)
      let text = String(decoding:data,as:UTF8.self)
      XCTAssertFalse(text.contains("private-"))
      XCTAssertEqual(try (part(page)["rows"] as? [[String]])?.count,1)
      XCTAssertTrue((page["links"] as? [[String:String]])?.isEmpty == true)
      if name == "Analytics" {
        XCTAssertTrue(text.contains("0*"))
        XCTAssertEqual(try part(page,1)["title"] as? String,"Reported models")
      }
    }
    XCTAssertNil(MachineUsagePanel.shared(page:"Usage",report:snapshot))
    XCTAssertNil(MachineUsagePanel.shared(page:"Costs",report:["timestamp":stamp]))
  }

  func testSparseHeatmapKeepsCalendarPositionsWithoutFillingGaps() throws {
    let rows:[ObjectMap] = [["key":"Mon 00:00","value":0,"previous":["value":3]],
                            ["key":"Fri 14:00","value":18,"previous":["value":6]]]
    let page = try panel(.analytics,["rows":rows],by:"heatmap")
    let section = try part(page)
    XCTAssertEqual(section["mode"] as? String,"heatmap")
    let slots = try XCTUnwrap(section["slots"] as? [Int])
    XCTAssertEqual(slots.count,168)
    XCTAssertEqual(slots[0],0)
    XCTAssertEqual(slots[1],-1)
    XCTAssertEqual(slots[4*24+14],1)
    XCTAssertEqual(section["bars"] as? [[Int]],[[0],[18]])
    XCTAssertEqual((section["rows"] as? [[String]])?.first?[2],"3")
    XCTAssertEqual((page["links"] as? [[String:String]])?.filter { $0["group"] == "heatmap" }.count,0)
  }

  func testFinanceSeparatesBillsFeesAndPartialBudgets() throws {
    let budget:ObjectMap = ["basis":"local","usedUSD":NSNull(),"minimumUSD":5,"limitUSD":10,"minimumPct":50]
    let costs:ObjectMap = ["overall":["estimatedUSD":2,"pricedRecords":1,"unpricedRecords":2],
                           "observed":["billedUSD":4,"entries":1],"subscriptions":["monthlyUSD":9],"budgets":[budget]]
    let page = try panel(.finance,costs)
    let cards = try XCTUnwrap(page["cards"] as? [ObjectMap])
    XCTAssertEqual(cards.map { $0["label"] as? String },["API equivalent","Entered bills","Monthly fees","Local operating cost"])
    XCTAssertEqual(cards.last?["value"] as? String,"—")
    let rows = try XCTUnwrap(try part(page)["rows"] as? [[String]])
    XCTAssertTrue(rows[0][1].hasPrefix("≥ "))
    XCTAssertEqual(rows[0][3],"≥ 50%")
    for name:FleetToolQuery.Name in [.financeBackups,.financeSettings,.financeValidate,.storage,.agents] {
      XCTAssertNil(MachineUsagePanel.managed(query:FleetToolQuery(name:name),report:costs,stale:false))
    }
  }
}
