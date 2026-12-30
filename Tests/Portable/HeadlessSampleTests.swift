import Foundation
import XCTest
@testable import AgentMeterEngine

final class HeadlessSampleTests:XCTestCase {
  private func impact(_ now:Int) -> Impact {
    var sample = FleetFixtures.impact(now)
    sample.includeChildren = true
    sample.load.linked = 1
    sample.load.measuredCPU = 1
    sample.load.processScopeComplete = true
    sample.load.seconds = 60
    sample.load.availableMemory = 440
    sample.load.diskWrite = 60_000
    sample.load.power = PowerEstimator.estimate(sample,calibration:(idle:10,load:110))
    return sample
  }

  func testOnlyCommittedMinuteCanPublishPrivateWatcherEvidence() throws {
    try FleetFixtures.isolated {
      let now = midnight(epoch())+43_200
      let sample = impact(now)
      var attempts = 0
      func accept(_ value:Impact) -> ObjectMap {
        FleetSync.observe(impact:value,now:value.load.t,indexedPartial:false) { attempts += 1; return nil }
      }
      let outcome = accept(sample)
      XCTAssertEqual(outcome["recorded"] as? Bool,true)
      XCTAssertEqual(outcome["liveSample"] as? Bool,true)
      XCTAssertEqual(attempts,1)
      XCTAssertFalse(fm.fileExists(atPath:Impact.file.path))
      XCTAssertFalse(fm.fileExists(atPath:cache.path))
      XCTAssertNil(try FleetPolicy.load())
      XCTAssertNil(HubRole.load())
      XCTAssertEqual(accept(impact(now+3))["state"] as? String,"already-sampled")
      XCTAssertEqual(attempts,1)
      let headless = try XCTUnwrap(HeadlessSample.read(now:now+70))
      XCTAssertEqual(headless.impact.load.t,now)
      XCTAssertEqual(try headless.usage(now:now+70).meter.updated,now)
      XCTAssertNil(HeadlessSample.read(now:now+91))
      XCTAssertNil(HeadlessSample.read(now:now-1))
      let capture = try ResourceCapture.local(now:now+70,options:ResourceOptions(["impact"],now:now+70))
      XCTAssertEqual(capture.source,"history")
      XCTAssertEqual(capture.updated,now)
      let options = try MachineCommand.Options(["report","--name","node","--snapshot"])
      let source = try MachineCommand.Reporter(options,now:now+70)
      let encoded = try XCTUnwrap(source.published(now:now+70,platform:"Linux"))
      let text = String(decoding:encoded,as:UTF8.self)
      for term in ["private-name","private-note",home.path,"profiles","decisions","sessionID"] {
        XCTAssertFalse(text.contains(term),term)
      }
      let decoded = try JSONDecoder().decode(MachineReport.self,from:encoded)
      XCTAssertTrue(decoded.valid)
      XCTAssertEqual(decoded.collectorState,"history")
      XCTAssertEqual(decoded.timestamp,now)
      XCTAssertEqual(decoded.lastHistoryAt,now)
      XCTAssertEqual(decoded.power?.systemW,50)
      XCTAssertEqual(decoded.powerEnergy?.seconds,60)
      XCTAssertEqual(decoded.diskWriteBytesPerSecond,1000)
      XCTAssertEqual(decoded.availableBytes,440)
      XCTAssertNil(source.published(now:now+91,platform:"Linux"))
      XCTAssertNil(HeadlessSample.read(now:now-5))
      XCTAssertThrowsError(try headless.usage(now:now+100))
    }
  }

  func testCorruptUncommittedAndWrongProfileSamplesAreNotPromoted() throws {
    try FleetFixtures.isolated {
      let now = midnight(epoch())+43_200
      var sample = impact(now)
      let draft = HeadlessSample(sample,meter:nil,partial:false)
      try draft.save(now:now)
      XCTAssertThrowsError(try draft.usage(now:now))
      let db = try Archive(write:true)
      try db.save([],changes:[:],samples:[impact(now-60).load])
      XCTAssertThrowsError(try draft.usage(now:now))
      let other = home.appendingPathComponent("profile")
      let context = EngineContext(home:other,support:support,sources:Array(Source.defaults.dropLast()))
      EngineContext.$active.withValue(context) {
        XCTAssertNil(HeadlessSample.read(now:now))
      }
      sample.rows += sample.rows
      XCTAssertThrowsError(try HeadlessSample(sample,meter:nil,partial:true).save(now:now))
      try HubRole.write(Data("{}".utf8),HeadlessSample.file)
      XCTAssertNil(HeadlessSample.read(now:now))
      let late = impact(midnight(now,1)-1)
      try db.save([],changes:[:],samples:[late.load])
      let prior = HeadlessSample(late,meter:nil,partial:false)
      XCTAssertThrowsError(try prior.usage(now:late.load.t+1))
    }
  }

  func testWatcherYieldsToDesktopAndTimerDetailsRemainLocal() throws {
    try FleetFixtures.isolated {
      let now = midnight(epoch())+43_200
      let id = FleetID.make()
      let item = try TimerStore.change("set",id:id,durationSeconds:60,name:"private-name",now:now,apply:true)
      XCTAssertEqual(item.after.deadline,now+60)
      let sample = impact(now)
      try HubRole.write(JSONEncoder().encode(sample),Impact.file)
      let result = FleetSync.observe(impact:sample,now:now) {
        XCTFail("A second collector must not run"); return nil
      }
      XCTAssertEqual(result["state"] as? String,"collector")
      XCTAssertNil(HeadlessSample.read(now:now))
      var report = MachineReport(name:"node",platform:"Linux",sample:sample)
      report.setCollection(source:"desktop",snapshot:true)
      XCTAssertEqual(report.timers?.active,1)
      let wire = String(decoding:try JSONEncoder().encode(report),as:UTF8.self)
      XCTAssertFalse(wire.contains(id))
      XCTAssertFalse(wire.contains("private-name"))
      report.setCollection(source:"desktop",snapshot:false)
      XCTAssertNil(report.timers)
      XCTAssertEqual(TimerStore.peek(now:now+61)?.expired,1)
    }
  }
}
