import Foundation
import XCTest
@testable import AgentMeterEngine

/// The two storage paths and the synthetic sync inbox live in the disposable
/// profile. No command below polls a machine, provider or operating system.
final class ActivityDaysTests:XCTestCase {
  typealias Row = ObjectMap
  typealias Usage = FleetTimeline.Usage
  let primary = FleetFixtures.north
  let replacement = FleetFixtures.south
  let now = midnight(1_800_000_000) + 12*3600

  private func report(_ host:String,_ at:Int,_ total:Int,id:String? = FleetFixtures.north) -> MachineReport {
    var machine = FleetFixtures.report(host,at,id:id)
    machine.usageDayStart = midnight(at)
    machine.tools = [FleetTool(id:"Codex",input:total,cached:0,output:0,records:1)]
    return machine
  }
  private func peer(_ name:String) throws -> FleetPeer {
    let peer = FleetPeer(host:name,windows:false,models:false)
    try FleetHub.add(peer)
    return peer
  }
  private func file(_ peer:FleetPeer) -> URL {
    MachineReport.direct.appendingPathComponent(peer.id+".day-totals")
  }
  private func save(_ report:MachineReport) throws {
    XCTAssertTrue(report.valid)
    try HubRole.write(JSONEncoder().encode(report),
                      MachineReport.direct.appendingPathComponent(report.id+MachineReport.suffix))
  }
  private func activityReport(_ flags:[String] = [],at time:Int? = nil) throws -> Row {
    let document = try ActivityDays.run(["days","--json"] + flags,now:time ?? now)
    let data = try JSONSerialization.data(withJSONObject:document)
    let text = String(decoding:data,as:UTF8.self)
    for token in ["private-",home.path,"PABCDEF"] { XCTAssertFalse(text.contains(token),token) }
    return try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? Row)
  }
  private func day(_ doc:Row,_ offset:Int = 0) throws -> Row {
    let rows = try XCTUnwrap(doc["dates"] as? [Row])
    return try XCTUnwrap(rows.indices.contains(offset) ? rows[offset] : nil)
  }
  private func reading(_ document:Row,day offset:Int = 0,host index:Int = 0) throws -> Row {
    let hosts = try XCTUnwrap(day(document,offset)["hosts"] as? [Any])
    return try XCTUnwrap(hosts.indices.contains(index) ? hosts[index] as? Row : nil)
  }
  private func sync(_ rows:[Usage],for machine:MachineReport,partial:Bool = false) throws {
    let id = try XCTUnwrap(machine.machineID)
    let start = try XCTUnwrap(rows.map(\.minute).min())
    let end = try XCTUnwrap(rows.map(\.minute).max())+60
    let request = FleetRequest(kind:.sync,id:FleetID.make(),actor:FleetID.make(),target:id,
                               at:now,since:start,until:end,usage:true)
    let page = FleetSync.Page(from:start,until:end,points:[],usage:rows,partial:partial)
    try FleetSync.ingest(page,request:request,report:machine,now:now)
  }

  func testLocalProfilesAndLocalRuntimeUseOneArchiveWithoutDoubleCounting() throws {
    try FleetFixtures.isolated {
      let extra = Source(label:"private-secondary",key:"PABCDEF",kind:0,path:"~/private-secondary",enabled:true)
      let runtime = Source(label:"private-local",key:"LOC",kind:6,path:"~/private-runtime",enabled:true)
      let context = EngineContext(home:home,support:support,sources:Source.defaults+[extra,runtime])
      try EngineContext.$active.withValue(context) {
        let archive = try Archive(write:true)
        func event(_ at:Int,_ provider:Int,_ input:Int,_ cache:Int,_ output:Int) -> Fact {
          Fact(time:at,source:provider,model:"private-model",session:"private-session",
               counts:Counts(fresh:input,cached:cache,output:output))
        }
        let first = event(midnight(now),0,10,1,2)
        let events = [("private-a",first),("private-a",first),
                      ("private-b",event(now-30,1,20,2,3)),
                      ("private-c",event(now-20,sources.count-2,30,3,4)),
                      ("private-d",event(now,sources.count-1,40,4,5)),
                      ("private-next",event(now+1,1,500,0,0)),
                      ("private-before",event(midnight(now)-1,0,7,0,0)),
                      ("private-flat",event(midnight(now,-2)+60,0,0,0,0))]
        try archive.save(events,changes:[:],samples:[])
        try archive.saveCoverage(IndexResult(now:now),changed:true)
        let document = try activityReport()
        XCTAssertEqual((document["dates"] as? [Row])?.count,28)
        XCTAssertEqual(document["scope"] as? String,"machine")
        let today = try reading(document)
        for (field,expected) in ["total":124,"input":100,"cached":10,"output":14,"local":49,"uncached":114,"asOf":now] {
          XCTAssertEqual(today[field] as? Int,expected,field)
        }
        XCTAssertEqual(today["source"] as? String,"archive")
        XCTAssertEqual(today["partial"] as? Bool,false)
        XCTAssertEqual(try day(document,1)["total"] as? Int,7)
        XCTAssertEqual(try day(document,2)["total"] as? Int,0)
        XCTAssertEqual(try day(document,2)["reporting"] as? Int,1)
        XCTAssertTrue(try day(document,3)["total"] is NSNull)
        XCTAssertEqual(try day(document,3)["reporting"] as? Int,0)
        let display = try XCTUnwrap(document["display"] as? Row)
        let dates = try XCTUnwrap(display["dates"] as? [Row])
        XCTAssertEqual((dates[2]["cells"] as? [String])?.first,"0")
        XCTAssertEqual((dates[3]["cells"] as? [String])?.first,"—")
        XCTAssertEqual((dates[2]["bars"] as? [Double])?.first,0)
        XCTAssertEqual((dates[3]["bars"] as? [Double])?.first,-1)
        XCTAssertTrue(ActivityDays.text(document).contains("Local AI"))
        let cli = try EngineRouter.query(["days","--days","7","--json"],now:now)
        XCTAssertEqual(try day(cli)["total"] as? Int,124)
        // Removing a profile from the active catalog must not make that
        // account visible through the old archive's numeric profile ID.
        let fewer = EngineContext(home:home,support:support,sources:Source.defaults)
        let subset = try EngineContext.$active.withValue(fewer) { try activityReport() }
        XCTAssertEqual(try day(subset)["total"] as? Int,38)
        XCTAssertEqual(try reading(subset)["local"] as? Int,0)
      }
    }
  }

  func testMissingArchiveAndUnsupportedArgumentsNeverStartCollection() throws {
    try FleetFixtures.isolated {
      let empty = try activityReport(["--days","84"])
      XCTAssertEqual((empty["hosts"] as? [Row])?.first?["state"] as? String,"unavailable")
      XCTAssertEqual((empty["dates"] as? [Row])?.count,84)
      XCTAssertTrue(try day(empty)["total"] is NSNull)
      for flags in [["--days","0"],["--days","8"],["--days","7","--days","7"],
                    ["--days"],["--machine"],["--machine","../private"],["--machine","unknown"],
                    ["--fleet","--machine","box"],["--machine","box","--fleet"],
                    ["--json"],["--source","live"],["--scan"],["--account","CX"]] {
        XCTAssertThrowsError(try activityReport(flags),flags.description)
      }
      XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
      XCTAssertFalse(fm.fileExists(atPath:FleetPolicy.file.path))
      XCTAssertFalse(fm.fileExists(atPath:FleetTimeline.file.path))
    }
  }

  func testCalendarUsesLocalMidnightsAndOnlyObservedCompletedWeekdays() throws {
    var eastern = Calendar(identifier:.gregorian)
    eastern.timeZone = try XCTUnwrap(TimeZone(identifier:"America/New_York"))
    for (month,dayNumber,hours) in [(3,9,23),(11,2,25)] {
      let instant = try XCTUnwrap(eastern.date(from:DateComponents(year:2025,month:month,day:dayNumber+1,hour:12)))
      let at = stamp(instant)
      let dates = ActivityDays.intervals(now:at,days:28,calendar:eastern)
      XCTAssertEqual(dates.count,28)
      XCTAssertEqual(dates[0].until,at+1)
      XCTAssertEqual(dates[1].until-dates[1].start,hours*3600)
      XCTAssertEqual(dates[1].date,month == 3 ? "2025-03-09":"2025-11-02")
      XCTAssertEqual(dates[0].weekday,0)
      XCTAssertEqual(dates[1].weekday,6)
      for i in 1..<dates.count { XCTAssertEqual(dates[i].until,dates[i-1].start) }
      var host = ActivityDays.Host(name:"This computer",status:"local",at:at)
      for (i,total) in [(0,9000),(7,0),(21,5),(1,41)] {
        host.days[dates[i].start] = ActivityDays.Reading(input:total,observed:dates[i].start+60,
                                                         source:"archive",partial:false)
      }
      let document = ActivityDays.document(dates:dates,hosts:[host],fleet:false,now:at)
      let weekdays = try XCTUnwrap(document["weekdays"] as? [Row])
      let monday = try XCTUnwrap(weekdays.first)
      XCTAssertEqual(monday["weekday"] as? Int,1)
      XCTAssertEqual((monday["averages"] as? [Any])?.first as? Int,3)
      XCTAssertEqual((monday["days"] as? [Int])?.first,2)
      XCTAssertEqual((weekdays[6]["averages"] as? [Any])?.first as? Int,41)
      XCTAssertTrue((weekdays[1]["averages"] as? [Any])?.first is NSNull)
      XCTAssertEqual((weekdays[1]["days"] as? [Int])?.first,0)
    }
  }

  func testFleetDeduplicatesAliasesAndLocalInstallationAndRejectsSwappedIdentity() throws {
    try FleetFixtures.isolated {
      let identity = try FleetControlCommand.run(["identity","--apply"],now:now)
      let own = try XCTUnwrap(identity["machineID"] as? String)
      try save(report("self-copy",now,700,id:own))
      try save(report("first",now-20,13))
      try save(report("builder",now,41))
      let local = Fact(time:now-1,source:0,model:"private-model",session:"private-session",counts:Counts(fresh:9))
      try Archive(write:true).save([("private-event",local)],changes:[:],samples:[])
      let fleet = try activityReport(["--fleet"])
      XCTAssertEqual(fleet["columns"] as? [String],["Fleet","This computer","builder"])
      XCTAssertEqual(try day(fleet)["total"] as? Int,50)
      XCTAssertEqual(try day(fleet)["reporting"] as? Int,2)
      for key in ["BuIlDeR","first",primary] {
        let selected = try activityReport(["--machine",key])
        XCTAssertEqual(try day(selected)["total"] as? Int,41)
        XCTAssertEqual((selected["hosts"] as? [Row])?.count,1)
        XCTAssertEqual((selected["hosts"] as? [Row])?.first?["host"] as? String,"builder")
      }
      XCTAssertThrowsError(try activityReport(["--machine",own]))
      try save(report("builder",now,65,id:replacement))
      XCTAssertEqual(try day(activityReport(["--machine","builder"]))["total"] as? Int,65)
      XCTAssertEqual(try day(activityReport(["--machine",primary]))["total"] as? Int,13)
      XCTAssertEqual(try day(activityReport(["--fleet"]))["total"] as? Int,87)
    }
  }

  func testRemoteCalendarUsesTheSameViewerZoneForSnapshotsMinutesAndLabels() throws {
    var viewer = Calendar(identifier:.gregorian)
    viewer.timeZone = try XCTUnwrap(TimeZone(identifier:"America/Santiago"))
    let start = try XCTUnwrap(parseTime("2024-09-08T04:00:00Z"))
    let next = try XCTUnwrap(parseTime("2024-09-09T03:00:00Z"))
    let at = next+120
    let dates = ActivityDays.intervals(now:at,days:7,calendar:viewer)
    XCTAssertEqual(dates[1].start,start)
    XCTAssertEqual(dates[1].until,next)
    XCTAssertEqual(dates[1].until-dates[1].start,23*3600)
    let host = FleetTimeline.Host(id:"station",machineID:primary,timestamp:at,state:"fresh")
    let minutes = [next-60,next,next+120].enumerated().map { i,time in
      Usage(minute:time,provider:"Local AI",account:nil,fresh:(i+1)*10,cached:0,output:0,records:1,partial:false)
    }
    var snapshot = report(host.id,at,88)
    snapshot.usageDayStart = next
    func read() -> ActivityDays.Host {
      ActivityDays.remote(host,dates:dates,reports:MachineReport.Inventory(items:[snapshot]),now:at,minutes:minutes)
    }
    let selected = read()
    XCTAssertEqual(selected.days[start]?.total,10)
    XCTAssertEqual(selected.days[next]?.total,88)
    XCTAssertEqual(selected.days[next]?.source,"snapshot")
    let document = ActivityDays.document(dates:dates,hosts:[selected],fleet:false,now:at)
    XCTAssertEqual(document["timezone"] as? String,"America/Santiago")
    XCTAssertEqual(try day(document)["total"] as? Int,88)
    snapshot.usageDayStart = next+60
    XCTAssertEqual(read().days[next]?.total,20)
    snapshot = report(host.id,at+2,88)
    snapshot.usageDayStart = next
    XCTAssertEqual(read().days[next]?.total,20)
    let retained = ActivityDays.intervals(now:at,days:84,calendar:viewer)
    let cutoff = at-FleetTimeline.retention
    let earliest = Usage(minute:cutoff,provider:"Codex",account:"CX",fresh:1,cached:0,output:0,records:1,partial:false)
    let boundary = ActivityDays.remote(host,dates:retained,reports:MachineReport.Inventory(),now:at,minutes:[earliest])
    XCTAssertEqual(boundary.days[midnight(cutoff,using:viewer)]?.partial,true)
  }

  func testDirectReceiptKeepsOnlyLastSameDayCorrectionAndMatchingBoundaries() throws {
    try FleetFixtures.isolated {
      let machine = try peer("station")
      let yesterday = midnight(now,-1)
      try FleetHub.save(report(machine.id,yesterday+120,90),for:machine)
      try FleetHub.save(report(machine.id,yesterday+360,15),for:machine)
      XCTAssertFalse(fm.fileExists(atPath:file(machine).path))
      let today = report(machine.id,now,11)
      try FleetHub.save(today,for:machine)
      let retained = ActivityReceipts.read(today,now:now)
      XCTAssertEqual(retained.map(\.total),[15])
      XCTAssertEqual(retained.first?.observed,yesterday+360)
      let selected = try activityReport(["--machine",machine.id])
      let old = try reading(selected,day:1)
      XCTAssertEqual(old["source"] as? String,"snapshot")
      XCTAssertEqual(old["total"] as? Int,15)
      XCTAssertEqual(old["partial"] as? Bool,true)
      XCTAssertEqual(try day(selected)["total"] as? Int,11)
      var foreign = today
      foreign.usageDayStart = midnight(now)+3600
      try save(foreign)
      let otherZone = try activityReport(["--machine",machine.id])
      XCTAssertTrue(try day(otherZone)["total"] is NSNull)
      XCTAssertEqual(try day(otherZone,1)["total"] as? Int,15)
      var partial = today
      partial.tokensPartial = true
      XCTAssertNil(ActivityReceipt.current(partial))
      var unbound = today
      unbound.usageDayStart = nil
      XCTAssertNil(ActivityReceipt.current(unbound))
      let changed = report(machine.id,now+1,200,id:replacement)
      XCTAssertTrue(ActivityReceipts.read(changed,now:now+1).isEmpty)
      try FleetHub.save(changed,for:machine)
      XCTAssertFalse(fm.fileExists(atPath:file(machine).path))
      XCTAssertTrue(try day(activityReport(["--machine",replacement],at:now+1),1)["total"] is NSNull)
    }
  }

  func testSnapshotSourcesAndIncompleteOrEmptyReadings() throws {
    try FleetFixtures.isolated {
      var machine = report("box",now,9)
      machine.tokensSince = midnight(now)
      machine.tokens = [TokenTotal(provider:"Local AI",input:9,cached:2,output:3)]
      XCTAssertTrue(machine.valid)
      XCTAssertEqual(ActivityReceipt.current(machine)?.total,9)
      machine.tools = []
      XCTAssertEqual(ActivityReceipt.current(machine)?.total,14)
      XCTAssertEqual(ActivityReceipt.current(machine)?.local,14)
      machine.tools = nil
      machine.usageDayStart = nil
      XCTAssertTrue(machine.valid)
      XCTAssertEqual(ActivityReceipt.current(machine)?.total,14)
      machine.tokens = []
      XCTAssertEqual(ActivityReceipt.current(machine)?.total,0)
      machine.tokens = nil
      XCTAssertNil(ActivityReceipt.current(machine))
      machine = report("box",now,0)
      machine.tools = [FleetTool(id:"Local AI",input:1,cached:2,output:3,records:1),
                       FleetTool(id:"Claude",input:7,cached:0,output:0,records:1)]
      let reading = try XCTUnwrap(ActivityReceipt.current(machine))
      XCTAssertEqual(reading.total,13)
      XCTAssertEqual(reading.local,6)
      XCTAssertFalse(ActivityReceipt(start:now,observed:now+90_001,input:0,cached:0,output:0,local:0).valid)
      XCTAssertFalse(ActivityReceipt(start:now,observed:now,input:1,cached:0,output:0,local:2).valid)
    }
  }

  func testOfflineCounterRemainsHistoricalAndNeverEntersTodaysFleetTotal() throws {
    try FleetFixtures.isolated {
      let machine = try peer("sleeping")
      try FleetHub.save(report(machine.id,midnight(now)-1,62),for:machine)
      try FleetHub.save(report(machine.id,now-151,80),for:machine)
      try save(report("current",now,12,id:replacement))
      let fleet = try activityReport(["--fleet","--days","7"])
      XCTAssertEqual(try day(fleet)["total"] as? Int,12)
      XCTAssertEqual(try day(fleet)["reporting"] as? Int,1)
      XCTAssertEqual(try day(fleet,1)["total"] as? Int,62)
      let display = try XCTUnwrap(fleet["display"] as? Row)
      let dates = try XCTUnwrap(display["dates"] as? [Row])
      XCTAssertEqual((dates[0]["cells"] as? [String])?.last,"—")
      let selected = try activityReport(["--machine",machine.id])
      XCTAssertTrue(try day(selected)["total"] is NSNull)
      XCTAssertEqual(try reading(selected)["total"] as? Int,80)
      XCTAssertTrue(ActivityDays.text(selected).contains("Historical"))
      XCTAssertEqual(try day(selected,1)["total"] as? Int,62)
    }
  }

  func testSynchronizedMinutesReplaceOverlapsAndDoNotAddToCumulativeSnapshots() throws {
    try FleetFixtures.isolated {
      let minute = now/60*60-60
      func usage(_ amount:Int,_ provider:String = "Codex",partial:Bool = false) -> Usage {
        Usage(minute:minute,provider:provider,account:provider == "Codex" ? "CX":nil,
              fresh:amount,cached:1,output:2,records:1,partial:partial)
      }
      let machine = report("builder",minute+59,500)
      try save(machine)
      for _ in 0..<2 { try sync([usage(10),usage(5,"Local AI")],for:machine) }
      let first = try reading(activityReport(["--machine",primary]))
      XCTAssertEqual(first["source"] as? String,"sync")
      XCTAssertEqual(first["total"] as? Int,21)
      XCTAssertEqual(first["local"] as? Int,8)
      try sync([usage(200,partial:true)],for:machine,partial:true)
      XCTAssertEqual(try day(activityReport(["--machine",primary]))["total"] as? Int,21)
      try sync([usage(8)],for:machine)
      XCTAssertEqual(try day(activityReport(["--machine",primary]))["total"] as? Int,11)
      try save(report("builder",now,5))
      let later = try reading(activityReport(["--machine",primary]))
      XCTAssertEqual(later["source"] as? String,"snapshot")
      XCTAssertEqual(later["total"] as? Int,5)
      try save(report("builder",now,6,id:replacement))
      XCTAssertEqual(try day(activityReport(["--machine","builder"]))["total"] as? Int,6)
      XCTAssertThrowsError(try activityReport(["--machine",primary]))
      XCTAssertEqual(try day(activityReport(["--fleet"]))["total"] as? Int,6)
    }
  }

  func testReceiptRetentionAndAppliedRevocationPurgeAllAliases() throws {
    try FleetFixtures.isolated {
      let controller = try FleetControlCommand.run(["identity","--apply"],now:now)
      XCTAssertNotNil(controller["machineID"])
      let a = try peer("station"), duplicate = try peer("mirror"), other = try peer("extra")
      for host in [a,duplicate,other] {
        let id = host.id == other.id ? replacement : primary
        let initial = report(host.id,midnight(now,-36)+3600,1,id:id)
        try FleetHub.save(initial,for:host)
        var previous = initial
        for i in (-35)...(-1) {
          let next = report(host.id,midnight(now,i)+3600,-i,id:id)
          ActivityReceipts.record(previous,replacingWith:next)
          previous = next
        }
        let newest = report(host.id,now,2,id:id)
        try FleetHub.save(previous,for:host)
        try FleetHub.save(newest,for:host)
        let retained = ActivityReceipts.read(newest,now:now)
        let expected = ((-30)...(-1)).map { midnight(now,$0)+3600 }
          .filter { $0 >= now-FleetTimeline.retention }
        XCTAssertEqual(retained.map(\.observed),expected)
        XCTAssertLessThanOrEqual(retained.count,30)
        XCTAssertTrue(retained.allSatisfy { $0.observed >= now-FleetTimeline.retention })
        XCTAssertTrue(ActivityReceipts.read(newest,now:now+FleetTimeline.retention+1).isEmpty)
        XCTAssertTrue(fm.fileExists(atPath:file(host).path))
      }
      _ = try FleetControlCommand.run(["enroll",a.id,"--id",primary,"--channel","restricted","--apply"],now:now)
      _ = try FleetControlCommand.run(["revoke",a.id],now:now)
      XCTAssertTrue(fm.fileExists(atPath:file(a).path))
      _ = try FleetControlCommand.run(["revoke",a.id,"--apply"],now:now)
      XCTAssertFalse(fm.fileExists(atPath:file(a).path))
      XCTAssertFalse(fm.fileExists(atPath:file(duplicate).path))
      XCTAssertTrue(fm.fileExists(atPath:file(other).path))
      XCTAssertThrowsError(try activityReport(["--machine",primary]))
      XCTAssertThrowsError(try activityReport(["--machine",a.id]))
      XCTAssertEqual(try day(activityReport(["--fleet"]))["total"] as? Int,2)
      try FleetHub.remove(other)
      XCTAssertFalse(fm.fileExists(atPath:file(other).path))
    }
  }
}
