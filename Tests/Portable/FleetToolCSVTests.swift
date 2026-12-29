import Foundation
import XCTest
@testable import AgentMeterEngine

extension FleetDetailFixture {
  /// A simulated reporter answers with its compiled platform. Keep the
  /// direct route and the received report in agreement, including Windows.
  static func matchReporterPlatform(_ target:String,now:Int,platform:String = FleetInspection.platformName) throws {
    let host = "studio"
    let registered = try XCTUnwrap(FleetHub.list().first { $0.id == host })
    let peer = FleetPeer(host:host,windows:platform == "Windows",models:false)
    if registered.windows != peer.windows {
      try FleetHub.remove(registered)
      _ = try FleetControlCommand.run(["forget",host,"--apply"],now:now)
      try FleetHub.add(peer)
    }
    var report = MachineReport(name:host,platform:platform,sample:FleetFixtures.impact(now))
    report.machineID = target
    try FleetHub.save(report,for:peer)
    if registered.windows != peer.windows {
      _ = try FleetControlCommand.run(["enroll",host,"--id",target,"--channel","restricted","--apply"],now:now)
    }
  }
}

final class FleetToolCSVTests:XCTestCase {
  private typealias Options = FleetControlCommand.Options
  private let now = 1_799_800_000
  private let noContact:FleetExchange.Transport = { _,_ in
    XCTFail("An export contacted a machine without an eligible explicit live request")
    throw FleetOperator.unavailable
  }

  private func pair(_ test:(String,@escaping FleetExchange.Transport) throws -> Void) throws {
    try FleetDetailFixture.paired(now:now) { remote,owner,target,send in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      try EngineContext.$active.withValue(remote) {
        let grant = ["grant",owner,"--role","observer","--allow","storage,insights,costs","--hours","1","--apply"]
        _ = try FleetControlCommand.run(grant,now:now)
        let db = try Archive(write:true)
        func fact(_ at:Int,_ output:Int) -> Fact {
          Fact(time:at,source:0,model:"private-model",session:"private-session",
               counts:Counts(fresh:8,cached:2,output:output))
        }
        var state = FleetFixtures.impact(now-60)
        state.load.direct = 5
        state.load.children = 145
        state.load.diskWrite = 110
        state.includeChildren = true
        var sample = state.storageReading()
        let id = StorageWork.Identity(provider:"Codex",chain:["codex","private-wrapper","rustc"],
                                      run:"deadcafe12345678",anchor:2,session:nil,job:nil,folder:nil)
        sample.storage?.work = [StorageWork(id:id,first:now-65,last:now-60,write:145,read:0,count:1,peak:29,peakAt:now-60)]
        sample.storage?.linuxTaskIO = true
        try db.save([("current",fact(now-60,5)),("previous",fact(now-720,9))],changes:[:],samples:[sample])
        try db.saveCoverage(IndexResult(now:now-60),changed:true)
      }
      try test(target,send)
    }
  }

  /// Read a single exported record including quoted JSON detail columns.
  private func first(_ response:ObjectMap) throws -> [String:String] {
    let csv = try XCTUnwrap(response["csv"] as? String)
    XCTAssertTrue(csv.hasSuffix("\r\n"))
    for field in ["private-model","private-session","private-wrapper","deadcafe12345678",home.path] {
      XCTAssertFalse(csv.contains(field))
    }
    let lines = csv.components(separatedBy:"\r\n")
    let headers = lines[0].components(separatedBy:",")
    XCTAssertEqual(Set(headers).count,headers.count)
    let line = try XCTUnwrap(lines.dropFirst().first)
    var fields = [String](), value = "", quoted = false
    for char in line {
      if char == "\"" { quoted.toggle() }
      else if char == "," && !quoted { fields.append(value); value = "" }
      else { value.append(char) }
    }
    fields.append(value)
    XCTAssertFalse(quoted)
    XCTAssertEqual(headers.count,fields.count)
    return Dictionary(zip(headers,fields),uniquingKeysWith:{ a,_ in a })
  }

  func testEligibilityCheckedBeforeAnyContactOrEdit() throws {
    try FleetDetailFixture.paired(now:now) { _,_,_,_ in
      let accepted = Set(["analytics","analytics costs","storage","storage writers"])
      for name in FleetToolQuery.Name.allCases {
        XCTAssertEqual(name.catalog["csv"] as? Bool,accepted.contains(name.rawValue))
        if accepted.contains(name.rawValue) { continue }
        var args = ["inspect","studio"] + name.rawValue.split(separator:" ").map(String.init)
        if name == .compare { args += ["--before","1.2","--after","1.3"] }
        let options = try Options(args + ["--source","live","--csv"])
        XCTAssertThrowsError(try FleetTools.inspect(options,now:now,transport:noContact))
      }
      for args in [["inspect","studio","storage","--csv","--json"],["inspect","studio","analytics","--csv","--csv"],
                   ["save-view","test","studio","storage","--csv","--apply"],["remove-view","test","--csv","--apply"],
                   ["views","--csv"],["preview","studio","health-refresh","--csv"]] {
        XCTAssertThrowsError(try Options(args))
      }
      let invalid = try Options(["inspect","studio","storage","--csv","--file","out.csv","--source","live"])
      XCTAssertThrowsError(try FleetTools.inspect(invalid,now:now,transport:noContact))
      _ = try FleetControlCommand.run(["save-view","usage","studio","tokens","--apply"],now:now)
      let view = try Options(["open-view","usage","--csv","--source","live"])
      XCTAssertThrowsError(try FleetSavedTools.run(view,now:now,transport:noContact))
      XCTAssertFalse(fm.fileExists(atPath:FleetToolCache.file.path))
    }
  }

  func testExplicitAndSavedCSVUseIdenticalBoundSnapshots() throws {
    try pair { target,send in
      let options = ["analytics","--by","model","--since",String(now-600),"--until",String(now),
                     "--timezone","UTC","--details"]
      let read = ["inspect","studio"] + options + ["--expected-id",target,"--csv"]
      let live = try FleetTools.inspect(Options(read + ["--source","live"]),now:now,transport:send)
      let row = try first(live)
      XCTAssertEqual(row["fleet.host"],"studio")
      XCTAssertEqual(row["fleet.machineID"],target)
      XCTAssertEqual(row["fleet.source"],"live")
      XCTAssertEqual(row["fleet.permission"],"insights")
      XCTAssertEqual(row["by"],"model")
      XCTAssertEqual(row["metric"],"total")
      XCTAssertEqual(row["unit"],"tokens")
      XCTAssertEqual(row["value"],"15")
      XCTAssertEqual(row["previous.value"],"19")
      XCTAssertEqual(row["delta"],"-4")
      XCTAssertTrue(FleetID.valid(row["key"] ?? ""))
      for field in ["estimatedUSD","pricedRecords","previous.estimatedUSD"] { XCTAssertNil(row[field]) }
      let saved = try FleetControlCommand.run(["save-view","past","studio"] + options + ["--apply"],now:now)
      let revision = try XCTUnwrap(saved["revision"] as? String)
      let open = ["open-view","past","--source","cached","--expected-id",target,"--revision",revision,"--csv"]
      let cached = try FleetSavedTools.run(Options(open),now:now+200,transport:noContact)
      let archived = try first(cached)
      XCTAssertEqual(archived["fleet.source"],"cached")
      XCTAssertEqual(archived["fleet.stale"],"1")
      XCTAssertEqual(archived["fleet.ageSeconds"],"200")
      XCTAssertEqual(archived["value"],row["value"])
      XCTAssertEqual(cached["tool"] as? String,"analytics")
      XCTAssertEqual(cached["view"] as? String,"past")
      XCTAssertEqual(cached["revision"] as? String,revision)
      let terminal = try EngineRouter.command(["manage"] + read,now:now+200)
      XCTAssertEqual(terminal.1,0)
      XCTAssertEqual(terminal.0,cached["csv"] as? String)
      XCTAssertEqual(try EngineRouter.command(["manage"] + open,now:now+200).0,terminal.0)
      XCTAssertThrowsError(try FleetSavedTools.run(Options(open),now:now+3600,transport:noContact))
      let cost = try Options(["inspect","studio","analytics","costs","--details","--source","live","--csv"])
      let money = try first(FleetTools.inspect(cost,now:now,transport:send))
      XCTAssertEqual(money["fleet.permission"],"costs")
      XCTAssertEqual(money["unit"],"microUSD")
      XCTAssertNotNil(money["estimatedUSD"])
      XCTAssertNotNil(money["previous.pricedRecords"])
    }
  }

  func testStorageSeriesAndMaskedWriterRowsUseReporterAccounting() throws {
    try pair { _,send in
      let interval = ["--since",String(now-120),"--until",String(now),"--timezone","UTC","--bucket","day"]
      for writer in [false,true] {
        let base = ["inspect","studio","storage"] + (writer ? ["writers"] : []) + interval
        let json = try FleetTools.inspect(Options(base+["--source","live"]),now:now,transport:send)
        let options = try Options(base+["--csv"])
        let report = try FleetTools.inspect(options,now:now,transport:noContact)
        let fields = try first(report)
        XCTAssertEqual(fields["ioKind"],json["ioKind"] as? String)
        XCTAssertEqual(fields["fleet.source"],"cached")
        XCTAssertEqual(fields["fleet.permission"],"storage")
        XCTAssertEqual(fields["childWriteBytes"],"145")
        if writer {
          XCTAssertEqual(fields["breakdownPartial"],"1")
          XCTAssertEqual(fields["summary.partial"],"1")
          XCTAssertEqual(fields["role"],"child")
          XCTAssertTrue(StorageWork.Identity.token(fields["key"] ?? ""))
          XCTAssertEqual(fields["readBytes"],"0")
          XCTAssertEqual(fields["directWriteBytes"],"")
        } else {
          XCTAssertEqual(fields["hostWriteBytes"],"110")
          XCTAssertEqual(fields["aiWriteBytes"],"150")
          XCTAssertEqual(fields["directWriteBytes"],"5")
        }
        var simulated = json
        simulated["ioKind"] = "transfer"
        let query = try FleetToolQuery(options,now:now)
        let windows = try FleetToolCSV.response(options,query:query) { simulated }
        XCTAssertEqual(try first(windows)["ioKind"],"transfer")
      }
    }
  }

  func testSharedRendererQuotesFormulaLikeTextAndKeepsSignedNumbers() throws {
    for value in ["=1+2"," +2","\t-3","@note","  =SUM(1,2)"] {
      let context = AnalyticsExport.Context([("fleet.host",value)])
      let report:ObjectMap = ["rows":[["key":value,"value":-5] as ObjectMap]]
      let csv = AnalyticsExport.csv(report,context:context)
      XCTAssertTrue(csv.contains("\"'" + value + "\""))
      XCTAssertTrue(csv.contains(",-5,"))
    }
  }

  func testDesktopBridgeReturnsVerifiedMetadataForACachedFile() throws {
    // The desktop bridge uses the current time, so anchor both synthetic
    // profiles to one reading taken when the test starts.
    let stamp = epoch()
    try FleetDetailFixture.paired(now:stamp) { remote,owner,target,send in
      try FleetDetailFixture.matchReporterPlatform(target,now:stamp)
      _ = try EngineContext.$active.withValue(remote) {
        try FleetControlCommand.run(["grant",owner,"--role","observer","--allow","storage","--apply"],now:stamp)
      }
      let inspect = ["inspect","studio","storage","writers"]
      _ = try FleetTools.inspect(Options(inspect+["--source","live"]),now:stamp,transport:send)
      let saved = try FleetControlCommand.run(["save-view","builds","studio","storage","writers","--apply"],now:stamp)
      let revision = try XCTUnwrap(saved["revision"] as? String)
      let profile:ObjectMap = ["home":home.path,"storage":support.path,"accounts":[],"fleetFolder":"not-absolute"]
      for route in [inspect, ["open-view","builds","--revision",revision]] {
        let args = ["manage"] + route + ["--expected-id",target,"--source","cached","--csv"]
        let request:ObjectMap = ["schema":1,"args":args,"context":profile]
        let result = try EngineBridge.reply(JSONSerialization.data(withJSONObject:request))
        let fleet = try XCTUnwrap(result["fleet"] as? ObjectMap)
        XCTAssertEqual(fleet["source"] as? String,"cached")
        XCTAssertEqual(fleet["machineID"] as? String,target)
        XCTAssertEqual(fleet["sampledAt"] as? Int,stamp)
        XCTAssertEqual(result["tool"] as? String,"storage writers")
        XCTAssertEqual(result["view"] as? String,route == inspect ? nil : "builds")
        XCTAssertEqual(result["revision"] as? String,route == inspect ? nil : revision)
        let header = try XCTUnwrap(result["csv"] as? String)
        XCTAssertTrue(header.contains("childWriteBytes"))
        XCTAssertFalse(header.contains(home.path))
      }
    }
  }
}
