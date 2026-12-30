import Foundation
import XCTest
@testable import AgentMeterEngine

final class LinuxRuntimeTests:XCTestCase {
  private typealias Row = ObjectMap
  private let now = 1_798_761_900
  private let unit = "whisper-api.service"
  private var empty:Row {
    ["sampleSeconds":2,"visibleProcesses":8,"linkedProcesses":0,"cpuSamples":0,
     "processScopeComplete":true,"processes":[Row]()]
  }

  private func desktop(_ raw:Row) -> Impact { Impact.desktop(raw,at:now,cores:8) }

  func testEmptyProcessInventoryNeedsExplicitCompleteProof() {
    XCTAssertEqual(desktop(empty).noAIDetected,true)
    XCTAssertEqual(desktop(empty).load.visible,8)
    XCTAssertEqual(desktop(empty).load.linked,0)
    for key in ["visibleProcesses","linkedProcesses","cpuSamples","processScopeComplete","processes","sampleSeconds"] {
      var missing = empty
      missing[key] = nil
      XCTAssertNil(desktop(missing).noAIDetected,key)
    }
    let bad:[(String,Any)] = [("visibleProcesses",0),("processScopeComplete",1),("processScopeComplete",false),
                              ("linkedProcesses",1),("cpuSamples",1),("sampleSeconds",0.05),
                              ("sampleSeconds",96),("processes",[["name":"unreadable"]])]
    for (key,value) in bad {
      var malformed = empty
      malformed[key] = value
      XCTAssertNil(desktop(malformed).noAIDetected,key)
    }
  }

  func testServiceEvidenceIsIndependentAndKeepsIntervalUnits() throws {
    var input = empty
    input["serviceMetrics"] = [
      ["id":unit,"cpu":150.0,"memory":1_000_000] as Row,
      ["id":"ollama.service","cpu":0.0,"memory":0,"read":400,"written":0] as Row
    ]
    let value = desktop(input)
    XCTAssertEqual(value.noAIDetected,false)
    XCTAssertEqual(value.load.linked,0)
    XCTAssertTrue(value.rows.isEmpty)
    XCTAssertNil(value.load.memory)
    XCTAssertNil(value.load.cpu)
    XCTAssertNil(value.load.read)
    XCTAssertNil(value.load.written)
    let expected = [RuntimeServiceReading(id:unit,cpu:150,memory:1_000_000),
                    RuntimeServiceReading(id:"ollama.service",cpu:0,memory:0,read:400,written:0)]
    XCTAssertEqual(value.load.serviceMetrics,expected)
    let bytes = try JSONEncoder().encode(value)
    XCTAssertEqual(try JSONDecoder().decode(Impact.self,from:bytes).load.serviceMetrics,expected)
    let raw = try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(expected)) as? [Row])
    XCTAssertEqual(Set(raw[0].keys),["id","cpu","memory"])
    XCTAssertEqual(Set(raw[1].keys),["id","cpu","memory","read","written"])
    input["sampleSeconds"] = 0
    XCTAssertEqual(desktop(input).load.serviceMetrics,[RuntimeServiceReading(id:unit,memory:1_000_000),
                                                       RuntimeServiceReading(id:"ollama.service",memory:0)])
  }

  func testOnlyFixedUnitsAndBoundedPublicCountersAreAccepted() {
    let good:Row = ["id":unit,"memory":1]
    XCTAssertEqual(RuntimeServiceReading.ids.count,6)
    for name in RuntimeServiceReading.ids {
      XCTAssertTrue(RuntimeServiceReading(id:name,memory:1).valid)
    }
    XCTAssertFalse(RuntimeServiceReading(id:unit,cpu:.infinity).valid)
    XCTAssertFalse(RuntimeServiceReading(id:unit,cpu:.nan).valid)
    let invalid:[[Row]] = [
      [good,good],[["id":"python.service","cpu":1]],[["id":unit]],
      [good.merging(["path":"private"]){ $1 }],[["id":unit,"cpu":-1]],
      [["id":unit,"memory":false]],[["id":unit,"memory":1.5]],[["id":unit,"read":1]],
      [["id":unit,"written":1]],[["id":unit,"memory":1_000_000_000_000_001]]
    ]
    for rows in invalid {
      var raw = empty
      raw["serviceMetrics"] = rows
      XCTAssertNil(desktop(raw).load.serviceMetrics)
      XCTAssertNil(desktop(raw).noAIDetected)
    }
  }
}
