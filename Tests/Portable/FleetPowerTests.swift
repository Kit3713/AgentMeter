import Foundation
import XCTest
@testable import AgentMeterEngine

/// Value fixtures and a temporary archive only. No OS power adapter runs.
final class FleetPowerTests:XCTestCase {
  typealias Row = ObjectMap
  typealias Options = FleetControlCommand.Options
  let now = 1_800_000_000
  let key = [UInt8](repeating:0x51,count:32)
  let watts = PowerSample(systemW:45,source:.battery,localW:2,clientW:3,localChildW:1,clientChildW:4)

  private func sample(_ end:Int) -> Impact {
    var point = FleetFixtures.impact(end)
    point.load.seconds = 10
    point.load.power = watts
    return point
  }

  private func clean(_ query:FleetToolQuery,_ raw:Row,scope:Bool = true) throws -> Row {
    let projection = FleetProjection(query:query,key:key,inspectionAt:now,includeResourceScope:scope)
    let data = try JSONSerialization.data(withJSONObject:projection.project(raw))
    let text = String(decoding:data,as:UTF8.self)
    for marker in ["private-","calibration","electricity","energyBudget","estimatedUSD","price"] {
      XCTAssertFalse(text.contains(marker),marker)
    }
    return try FleetToolReports.checked(query,XCTUnwrap(JSONSerialization.jsonObject(with:data) as? Row),
                                        at:now,resourceScope:scope)
  }

  func testLivePowerIsTypedAndExistingReadersReceiveOnlyTheirSupportedFields() throws {
    let live = FleetToolQuery(name:.impactLive)
    let raw:Row = ["asOf":now-12,"sampleSeconds":10,"source":"cache",
                   "impact":["systemCPUPercent":71,"power":watts.json,
                             "calibration":"private-device","electricityBudget":100] as Row,
                   "estimatedUSD":2.50,"rows":[Row]()]
    let current = try clean(live,raw)
    XCTAssertEqual(PowerSample.checked(current["power"]),watts)
    XCTAssertEqual(PowerSample.checked(current["power"])?.aiW,10)
    XCTAssertNil((current["impact"] as? Row)?["power"])
    XCTAssertThrowsError(try FleetToolReports.checked(live,current,at:now,resourceScope:false))
    let old = try clean(live,raw,scope:false)
    XCTAssertNil(old["power"])
    XCTAssertEqual((old["impact"] as? Row)?["systemCPUPercent"] as? Int,71)
    let io = try clean(FleetToolQuery(name:.diskLive),raw)
    XCTAssertNil(io["power"])
    let alterations:Row = ["systemW":0,"source":"private-sensor","localW":50,"clientChildW":-1,
                           "partial":1,"coverage":true,"path":"private-file","electricity":2]
    for (name,value) in alterations {
      var invalid = watts.json
      invalid[name] = value
      var wire = current
      wire["power"] = invalid
      XCTAssertThrowsError(try FleetToolReports.checked(live,wire,at:now),name)
    }
    for stamp in [now-91,now+6] {
      var shifted = current
      shifted["asOf"] = stamp
      XCTAssertThrowsError(try FleetToolReports.checked(live,shifted,at:now))
    }
  }

  func testMeasuredEnergyAndBucketValuesStayInsideTheRequestedInterval() throws {
    try FleetFixtures.isolated {
      let db = try Archive(write:true)
      try db.save([],changes:[:],samples:[sample(now-30).load,sample(now-5).load])
      let request = ["inspect","studio","impact","--since",String(now-60),"--until",String(now+1),"--details"]
      let query = try FleetToolQuery(Options(request),now:now)
      XCTAssertTrue(query.supportsResourceScope)
      let report = try FleetToolReports.export(query,now:now,key:key)
      let checked = try FleetToolReports.checked(query,report,at:now)
      let energy = try XCTUnwrap(PowerEnergy.checked(checked["powerEnergy"],from:now-60,until:now+1))
      XCTAssertEqual(energy.seconds,20,accuracy:0.0001)
      XCTAssertEqual(try XCTUnwrap(energy.systemWh),0.25,accuracy:0.000001)
      XCTAssertEqual(try XCTUnwrap(energy.aiWh),10*20/3600.0,accuracy:0.000001)
      XCTAssertTrue(energy.partial)
      XCTAssertEqual(energy.sources,[.battery])
      let series = try XCTUnwrap(checked["series"] as? [Row])
      XCTAssertEqual(series.compactMap { $0["systemW"] as? Double },[45,45])
      XCTAssertEqual(series.compactMap { $0["aiW"] as? Double },[10,10])
      for (field,value) in ["from":now-55,"until":now,"sources":["private-source"],"seconds":10000,
                            "localDirectWh":90,"calibration":"private-name","cost":2] as Row {
        var invalid = energy.json
        invalid[field] = value
        var altered = report
        altered["powerEnergy"] = invalid
        XCTAssertThrowsError(try FleetToolReports.checked(query,altered,at:now),field)
      }
      var bad = series
      bad[0]["aiW"] = -1
      var wire = report
      wire["series"] = bad
      XCTAssertThrowsError(try FleetToolReports.checked(query,wire,at:now))
      let old = try FleetToolReports.export(query,now:now,key:key,resourceScope:false)
      XCTAssertNil(old["powerEnergy"])
      let legacy = try XCTUnwrap(old["series"] as? [Row])
      XCTAssertTrue(legacy.allSatisfy { $0["systemW"] == nil && $0["aiW"] == nil })
      XCTAssertThrowsError(try FleetToolReports.checked(query,report,at:now,resourceScope:false))
      let selected = try FleetToolQuery(Options(["inspect","studio","impact","--at",String(now-32)]),now:now)
      let detail = try FleetToolReports.export(selected,now:now,key:key)
      XCTAssertEqual(PowerSample.checked(try FleetToolReports.checked(selected,detail,at:now)["power"]),watts)
      XCTAssertEqual(detail["sampleEnd"] as? Int,now-30)
      XCTAssertNil(detail["powerEnergy"])
      var shifted = detail
      shifted["seconds"] = 1
      XCTAssertThrowsError(try FleetToolReports.checked(selected,shifted,at:now))
      let disk = try FleetToolQuery(Options(request.map { $0 == "impact" ? "disk" : $0 }),now:now)
      let storage = try FleetToolReports.export(disk,now:now,key:key)
      XCTAssertNil(storage["powerEnergy"])
      XCTAssertTrue((storage["series"] as? [Row])?.allSatisfy { $0["systemW"] == nil && $0["aiW"] == nil } == true)
    }
  }

  func testPowerFollowsInsightsGrantAndRemainsHistoricalOnlyWhilePermitted() throws {
    try FleetDetailFixture.paired(now:now) { reporter,actor,target,send in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      let base = ["inspect","studio","impact","live","--expected-id",target]
      let live = try Options(base+["--source","live"])
      let offline = try Options(base)
      XCTAssertThrowsError(try FleetTools.inspect(live,now:now,transport:send))
      try EngineContext.$active.withValue(reporter) {
        _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","insights",
                                          "--hours","1","--apply"],now:now)
        try JSONEncoder().encode(sample(now-10)).write(to:Impact.file)
      }
      let prior = try FleetTools.inspect(live,now:now+1) { channel,packet in
        var old = packet
        old.resourceScope = nil
        return try send(channel,old)
      }
      XCTAssertNil(prior["power"])
      let result = try FleetTools.inspect(live,now:now+2) { channel,packet in
        XCTAssertEqual(packet.resourceScope,true)
        XCTAssertNil(packet.energyBudget)
        return try send(channel,packet)
      }
      XCTAssertEqual(PowerSample.checked(result["power"]),watts)
      XCTAssertEqual((result["fleet"] as? Row)?["observedAt"] as? Int,now-10)
      XCTAssertEqual((result["fleet"] as? Row)?["permission"] as? String,"insights")
      let noContact:FleetExchange.Transport = { _,_ in
        XCTFail("An offline power report cannot initiate a hardware request")
        throw FleetTools.invalid
      }
      let historical = try FleetTools.inspect(offline,now:now+180,transport:noContact)
      let display = try XCTUnwrap(historical["display"] as? Row)
      XCTAssertEqual((historical["fleet"] as? Row)?["stale"] as? Bool,true)
      XCTAssertEqual((display["activity"] as? Row)?["historical"] as? Bool,true)
      XCTAssertEqual(PowerSample.checked(historical["power"]),watts)
      XCTAssertThrowsError(try FleetTools.inspect(offline,now:now+3600,transport:noContact))
      try EngineContext.$active.withValue(reporter) {
        _ = try FleetControlCommand.run(["deny",actor,"--apply"],now:now+181)
      }
      try FleetDetailFixture.matchReporterPlatform(target,now:now+181)
      XCTAssertThrowsError(try FleetTools.inspect(live,now:now+181,transport:send))
      XCTAssertThrowsError(try FleetTools.inspect(offline,now:now+181,transport:noContact))
    }
  }
}
