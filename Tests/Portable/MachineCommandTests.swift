import Foundation
import XCTest
@testable import AgentMeterEngine

final class MachineCommandTests: XCTestCase {
  private func usage(_ id: String, now: Int) throws -> Data {
    let payload: ObjectMap = ["response_id":id, "model":"log-model",
      "usage":["input_tokens":30, "cached_input_tokens":8, "output_tokens":12]]
    let event: ObjectMap = ["type":"token_usage_record", "payload":payload,
      "timestamp":ISO8601DateFormatter().string(from:dateAt(now))]
    return try JSONSerialization.data(withJSONObject:event) + Data([10])
  }

  func testCachedDetailsNeverBroadenPlainOrTokensOnlyReports() throws {
    try FleetFixtures.isolated {
      let now = epoch()
      let history = History()
      history.tick(now)
      history.record("private",0,"cached-model","session",now,Counts(fresh:987,output:12))
      try JSONEncoder().encode(history.snapshot().meter).write(to:cache)
      XCTAssertNotNil(MachineReport.cachedMeter(now:now))
      try fm.createDirectory(at:sources[0].url,withIntermediateDirectories:true)
      try usage("first",now:now).write(to:sources[0].url.appendingPathComponent("sample.jsonl"))
      func result(_ args: [String]) throws -> MachineReport {
        let options = try MachineCommand.Options(["report","--name","node"] + args)
        let reporter = try MachineCommand.Reporter(options,now:now)
        let bytes = try XCTUnwrap(reporter.encode(FleetFixtures.impact(now),platform:"Linux"))
        return try JSONDecoder().decode(MachineReport.self,from:bytes)
      }
      let plain = try result(["--history"])
      XCTAssertNil(plain.tools)
      XCTAssertNil(plain.tokens)
      XCTAssertNil(plain.tokensPartial)
      XCTAssertNil(plain.readings)
      XCTAssertNil(plain.models)
      XCTAssertNil(plain.localUsage)
      XCTAssertEqual(plain.history?.count,1)
      let totals = try result(["--tokens"])
      XCTAssertNil(totals.tools)
      XCTAssertNil(totals.jobs)
      XCTAssertNil(totals.readings)
      XCTAssertEqual(totals.tokens,[TokenTotal(provider:"Codex",input:22,cached:8,output:12)])
      let detail = try result(["--details"])
      XCTAssertEqual(detail.tools?.first?.total,999)
      XCTAssertNil(detail.models)
      XCTAssertNil(detail.readings)
      XCTAssertEqual(try result(["--models"]).models?.first?.model,"cached-model")
      XCTAssertEqual(try result(["--models","--tokens"]).models?.first?.model,"log-model")
      XCTAssertEqual(try result(["--details","--tokens"]).tools?.first?.total,42)
      XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
    }
  }

  func testContinuousQtReportsRetainEphemeralOffsetsAndRejectChangedPlans() throws {
    try FleetFixtures.isolated {
      let now = epoch()
      let session = DesktopSession()
      let args = ["report","--tokens","--name","node","--every","15","--folder",home.path]
      let options = try MachineCommand.Options(args)
      let location = sources[0].url
      try fm.createDirectory(at:location,withIntermediateDirectories:true)
      let path = location.appendingPathComponent("sample.jsonl")
      let first = try usage("first",now:now)
      try (first+first).write(to:path)
      let impact: ObjectMap = ["sampleSeconds":1.0, "linkedProcesses":0,
                               "monitor":["memoryBytes":4096]]
      let input: ObjectMap = ["from":midnight(now), "until":now+1, "now":now, "cores":4,
                              "resourcesOnly":true, "impact":impact]
      func project(_ payload: ObjectMap, _ plan: MachineCommand.Options?) throws -> ObjectMap {
        try session.project(payload,owner:nil,visitor:{ _,_ in },report:plan)
      }
      func report() throws -> MachineReport {
        let text = try XCTUnwrap(project(input,options)["text"] as? String)
        return try JSONDecoder().decode(MachineReport.self,from:Data(text.utf8))
      }
      let plan = try project(["prepare":true],options)
      XCTAssertEqual(plan["interval"] as? Int,15)
      XCTAssertEqual(try report().tokens?.first?.output,12)
      let next = try usage("next",now:now)
      let stream = try FileHandle(forWritingTo:path)
      _ = try stream.seekToEnd()
      try stream.write(contentsOf:next + next)
      try stream.close()
      XCTAssertEqual(try report().tokens?.first?.output,24)
      XCTAssertEqual(try report().tokens?.first?.output,24)
      XCTAssertThrowsError(try project(input,nil))
      XCTAssertThrowsError(try project(input,MachineCommand.Options(args + ["--details"])))
      var wrong = input
      wrong["resourcesOnly"] = false
      XCTAssertThrowsError(try project(wrong,options))
      let changed = EngineContext(home:home,support:support,sources:Source.defaults + [
        Source(label:"Second",key:"P1",kind:0,path:"~/alternate/sessions",enabled:true)])
      try EngineContext.$active.withValue(changed) {
        XCTAssertThrowsError(try project(input,options))
      }
      XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
      XCTAssertFalse(fm.fileExists(atPath:cache.path))
    }
  }
}
