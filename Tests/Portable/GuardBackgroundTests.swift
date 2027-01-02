import Foundation
import XCTest
import AgentMeterCore
@testable import AgentMeterEngine

final class GuardBackgroundTests:XCTestCase {
  let now = 1_806_000_000
  private let policy = UInt32(AM_GUARD_POLICY), trust = UInt32(AM_GUARD_TRUST)
  private let hosts = UInt32(AM_GUARD_HOSTS), startup = UInt32(AM_GUARD_STARTUP)
  private func change(_ flags:UInt32 = 0) -> AMLiveNotice {
    AMLiveNotice(active:UInt32(AM_GUARD_ALL),changed:flags,lost:0)
  }
  func testOrdinaryEditsAndIsolatedNoticesStayQuiet() throws {
    for i in 0..<GuardObservation.areas.count {
      XCTAssertEqual(GuardIncidents.contributors(1 << i),0)
    }
    var sample = GuardObservation(at:now,platform:.linux,options:.all,background:true)
    for tick in 0..<12 {
      sample.record(change(UInt32(AM_GUARD_AI)),at:now+tick)
      sample.record(access:AMLiveNotice(active:15,changed:8,lost:0))
      XCTAssertNil(sample.importantID)
    }
    XCTAssertTrue(sample.pending)
    let signal = GuardBackground.signal(sample)
    XCTAssertEqual(signal["pending"] as? Bool,false)
    XCTAssertEqual(Set(signal.keys),["fresh","asOf","partial","pending","canReview"])
    XCTAssertNil(signal["rows"])
    XCTAssertNil(signal["token"])
  }

  func testGroupedSignalCannotLeakCategoryOrCount() throws {
    var sample = GuardObservation(at:now,background:true)
    sample.record(change(hosts),at:now+1)
    XCTAssertNil(sample.importantID)
    sample.record(change(trust),at:now+2)
    let original = try XCTUnwrap(sample.importantID)
    XCTAssertTrue(FleetID.valid(original))
    for i in 3...11 { sample.record(change(hosts | trust),at:now+i) }
    XCTAssertEqual(sample.importantID,original)
    let status = GuardBackground.signal(sample)
    XCTAssertEqual(status["pending"] as? Bool,true)
    XCTAssertEqual(status["token"] as? String,original)
    XCTAssertEqual(Set(status.keys),["fresh","asOf","partial","pending","canReview","token"])
    let rows = try XCTUnwrap(sample.review(host:"sender",expires:now+50)["rows"] as? [ObjectMap])
    XCTAssertEqual(rows.count,12)
    XCTAssertEqual(rows.first?["at"] as? Int,now+2)
    XCTAssertTrue((rows.first?["note"] as? String)?.contains("hosts") == true)
  }

  func testMissingIntervalsBreakCorrelationAndReconnectsRequireFreshEvidence() {
    var sample = GuardObservation(at:now,background:true)
    sample.record(change(hosts),at:now)
    sample.record(change(startup),at:now+18)
    XCTAssertNil(sample.importantID)
    XCTAssertNotEqual(sample.lost,0)
    var group = GuardIncidents()
    group.observeConnections(active:3,seen:2,at:now)
    group.observeConnections(active:0,seen:0,at:now+60)
    group.observeConnections(active:3,seen:2,at:now+121)
    group.observe(Int(startup),at:now+121)
    XCTAssertNil(group.id)
    group.observeConnections(active:3,seen:0,at:now+150)
    group.observeConnections(active:3,seen:2,at:now+180)
    XCTAssertNotNil(group.id)
    var secrets = GuardIncidents()
    secrets.observe(3 << GuardOptions.accessOffset,at:now+10)
    XCTAssertNil(secrets.id)
    secrets.observeConnections(active:3,seen:2,at:now+12)
    XCTAssertNotNil(secrets.id)
  }

  func testOnlyOptedInBackgroundReviewRetainsImportantEvidence() throws {
    let a = FleetID.make(), b = FleetID.make(), p = FleetID.make(), id = FleetID.make()
    var sample = GuardObservation(at:now,platform:.linux,background:true)
    sample.record(change(hosts | trust),at:now)
    sample.record(change(),at:now+901)
    let reply = GuardEnvelope(actor:a,target:b,pin:String(repeating:"a",count:64),permit:p,id:id,
        observed:sample.asOf,expires:sample.asOf+90,sealed:Data())
    let legacy = try GuardFrame.encode(sample,actor:a,target:b,permit:p,id:id)
    XCTAssertEqual(legacy.count,193)
    XCTAssertFalse(try GuardFrame.decode(legacy,envelope:reply,platform:"Linux").pending)
    let extended = try GuardFrame.encode(sample,actor:a,target:b,permit:p,id:id,includeHistory:true)
    XCTAssertLessThanOrEqual(extended.count,300)
    let decoded = try GuardFrame.decode(extended,envelope:reply,platform:"Linux")
    XCTAssertTrue(decoded.pending)
    XCTAssertEqual(decoded.incidents.groups,sample.incidents.groups)
    XCTAssertNil(decoded.importantID)
    var broken = extended
    broken[12] = 0xff
    XCTAssertThrowsError(try GuardFrame.decode(broken,envelope:reply,platform:"Linux"))
    XCTAssertThrowsError(try GuardFrame.decode(extended.dropLast(),envelope:reply,platform:"Linux"))
    sample.record(change(),at:now+GuardObservation.backgroundRetention)
    XCTAssertFalse(sample.pending)
    XCTAssertNil(sample.importantID)
  }

  func testCapacityAndDesktopScope() throws {
    var sample = GuardObservation(at:now,platform:.windows,background:true)
    for i in 0...7 { sample.record(change(hosts | policy),at:now+i*601) }
    XCTAssertTrue(sample.incidents.truncated)
    XCTAssertEqual(sample.incidents.groups.count,5)
    let input = sample.incidents.encoded()
    let history = try GuardIncidents.decode(input,began:now,at:sample.asOf,mask:sample.options.mask,last:sample.last)
    XCTAssertEqual(history.groups,sample.incidents.groups)
    XCTAssertTrue(history.truncated)
    XCTAssertThrowsError(try GuardIncidents.decode(input,began:now,at:sample.asOf,mask:Int(hosts),last:sample.last))
    XCTAssertThrowsError(try GuardDesktop.request("monitor",host:"other",identity:FleetID.make()))
    XCTAssertThrowsError(try GuardDesktop.request("monitor-open",session:FleetID.make()))
    XCTAssertThrowsError(try GuardDesktop.request("signal",recipient:Data([1])))
    XCTAssertFalse(EngineRouter.handles(["monitor-open"]))
    XCTAssertFalse(EngineRouter.handles(["signal"]))
    XCTAssertFalse(EngineRouter.handles(["monitor-share"]))
  }

  func testSharedQuotaColorsUseTypedProviderAndRetainMissingSlots() throws {
    let windows:[ObjectMap] = [("Codex",0),("Claude Code",1),("Antigravity",2),("Antigravity",3),("Other",0)].map { name, index in
      ["tool":name,"values":["sourceIndex":index,"remainingPct":0,"usedPct":100,"minutes":300,
                   "observed":now,"reset":now+900]] as ObjectMap
    }
    let input:ObjectMap = ["timestamp":now,"fresh":true,"readings":["quotas":windows]]
    let panel = try XCTUnwrap(MachineUsagePanel.shared(page:"Quotas",report:input,at:now))
    let rows = try XCTUnwrap(panel["sections"] as? [ObjectMap])
    let kinds = try XCTUnwrap(rows.first?["providers"] as? [Any])
    XCTAssertEqual(kinds.compactMap { $0 as? Int },[0,1,2,3])
    XCTAssertTrue(kinds.last is NSNull)
  }
}
