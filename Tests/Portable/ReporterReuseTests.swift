import Foundation
import XCTest
@testable import AgentMeterEngine

final class ReporterReuseTests:XCTestCase {
  func testOnlyCurrentMatchedAppSamplesCanAnswerOneShotFleetSnapshots() throws {
    try FleetFixtures.isolated {
      let now = midnight(epoch()) + 12*3600
      func publish(_ meterAt:Int,_ processAt:Int,children:Bool = true) throws {
        let history = History()
        history.tick(meterAt)
        history.record("never-export-this-title",0,"test-only-model","hidden",meterAt,Counts(fresh:72,output:8))
        try HubRole.write(JSONEncoder().encode(history.snapshot().meter),cache)
        var impact = FleetFixtures.impact(processAt)
        impact.includeChildren = children
        try HubRole.write(JSONEncoder().encode(impact),Impact.file)
      }
      func view(_ flags:[String]) throws -> Data? {
        let options = try MachineCommand.Options(["report","--name","demo"]+flags)
        return try MachineCommand.Reporter(options,now:now).published(now:now,platform:"Linux")
      }
      try publish(now-26,now-30)
      let data = try XCTUnwrap(view(["--snapshot"]))
      let text = String(decoding:data,as:UTF8.self)
      XCTAssertFalse(text.contains("never-export-this-title"))
      XCTAssertFalse(text.contains("private-name"))
      XCTAssertFalse(text.contains("private-note"))
      XCTAssertFalse(text.contains("test-only-model"))
      let source = FleetPeer(host:"demo",windows:false,models:false)
      let value = try XCTUnwrap(source.accept(data,now:now))
      XCTAssertEqual(value.timestamp,now-30)
      XCTAssertEqual(value.sampleSeconds,5)
      XCTAssertEqual(value.collectorSnapshot,true)
      XCTAssertEqual(value.tools?.first?.total,80)
      XCTAssertFalse(value.fresh(now+121))
      XCTAssertNil(try view([]))
      XCTAssertNil(try view(["--details"]))
      XCTAssertNil(try view(["--snapshot","--tokens"]))
      XCTAssertNil(try view(["--snapshot","--history"]))
      try publish(now-31,now-31)
      XCTAssertNil(try view(["--snapshot"]))
      try publish(now-2,now-9)
      XCTAssertNil(try view(["--snapshot"]))
      try publish(now,now+1)
      XCTAssertNil(try view(["--snapshot"]))
      try publish(now-2,now-2,children:false)
      let restricted = try XCTUnwrap(source.accept(try XCTUnwrap(view(["--snapshot"])),now:now))
      XCTAssertTrue(restricted.partial)
      try HubRole.write(Data("{}".utf8),Impact.file)
      XCTAssertNil(try view(["--snapshot"]))
    }
  }

  func testPublishedPairDoesNotCrossMidnightOrReportAnUnmeasuredRate() throws {
    try FleetFixtures.isolated {
      let now = midnight(epoch()) + 2
      let history = History()
      history.tick(now)
      try HubRole.write(JSONEncoder().encode(history.snapshot().meter),cache)
      let options = try MachineCommand.Options(["report","--name","demo","--snapshot"])
      let report = try MachineCommand.Reporter(options,now:now)
      var sample = FleetFixtures.impact(now-4)
      try HubRole.write(JSONEncoder().encode(sample),Impact.file)
      XCTAssertNil(report.published(now:now,platform:"Linux"))
      sample.load.t = now
      sample.load.seconds = 0
      try HubRole.write(JSONEncoder().encode(sample),Impact.file)
      XCTAssertNil(report.published(now:now,platform:"Linux"))
    }
  }
}
