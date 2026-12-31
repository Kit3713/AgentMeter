import Foundation
import XCTest
@testable import AgentMeterEngine

final class TimerEvidenceTests:XCTestCase {
  private var now:Int { midnight(1_800_000_000)+43200 }
  private func isolated(_ body:() throws -> Void) throws {
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:root) }
    for path in [".codex/sessions",".claude/projects","local"] {
      try fm.createDirectory(at:root.appendingPathComponent(path),withIntermediateDirectories:true)
    }
    let local = Source(label:"Private local",key:"LOCAL",kind:6,path:root.appendingPathComponent("local").path,enabled:true)
    let context = EngineContext(home:root,support:root.appendingPathComponent("data"),sources:Source.defaults+[local])
    try EngineContext.$active.withValue(context) {
      try ensureSupport()
      try StorageDevices.$offline.withValue(true) { try body() }
    }
  }
  private func timer(_ name:String,_ threshold:Double?,_ provider:String? = nil,
                     seconds:Int = 0,started:Int? = nil,inclusive:Bool = false) -> WatchdogTimer {
    let start = started ?? now-300
    let watch = TimerWatch(metric:name,above:threshold,provider:provider,atLeast:inclusive)
    return WatchdogTimer(id:FleetID.make(),mode:"condition",watch:watch,createdAt:start,
                         checkedAt:start,durationSeconds:seconds,generation:1,state:"active")
  }
  private func observed(_ timer:WatchdogTimer,at time:Int? = nil,meter:Meter? = nil,impact:Impact? = nil) throws -> TimerObservation {
    let t = time ?? now
    XCTAssertTrue(timer.valid(at:t))
    let result:[String:TimerObservation]
    if meter != nil || impact != nil {
      result = try TimerEvidence.withReadings(meter:meter,impact:impact) {
        try TimerEvidence.evaluate([timer],now:t)
      }
    } else {
      result = try TimerEvidence.evaluate([timer],now:t)
    }
    let item = try XCTUnwrap(result[timer.id])
    XCTAssertTrue(item.valid)
    return item
  }
  private func quota(_ percentage:Double,_ time:Int,_ reset:Int,minutes:Int = 300,provider:Int = 1) -> Sample {
    Sample(provider:provider,minutes:minutes,used:percentage,reset:reset,time:time,profileKey:keys[provider])
  }
  private func meter(_ time:Int,_ samples:[Sample] = []) -> Meter {
    let h = History()
    h.tick(time)
    for sample in samples { h.observe(sample) }
    return h.snapshot().meter
  }

  func testClaudeMilestonesAndMeasuredPaceAreIndependentAndPrivate() throws {
    try isolated {
      let points = [quota(30,now-1800,now+8000),quota(50,now,now+8000),
                    quota(55,now-1800,now+10000,minutes:10080),quota(60,now,now+10000,minutes:10080)]
      let db = try Archive(write:true)
      try db.save([],changes:[:],samples:[],quotas:points,index:IndexResult(now:now))
      let generation = try db.generation()
      let watches = [timer("quota-5h",50,"CC"),timer("quota-5h",50,"CC",inclusive:true),
                     timer("pace-5h",39,"CC"),timer("pace-7d",10,"CC"),
                     timer("quota-7d",59,"CC"),timer("quota-7d",10,"CX")]
      let values = try TimerEvidence.evaluate(watches,now:now)
      XCTAssertEqual(watches.map { values[$0.id]?.state },["clear","triggered","triggered","clear","triggered","unavailable"])
      XCTAssertEqual(values[watches[2].id]?.value,40)
      XCTAssertEqual(values[watches[3].id]?.value,10)
      XCTAssertEqual(values[watches[2].id]?.triggeredAt,now)
      XCTAssertEqual(values[watches[2].id]?.reset,now+8000)
      XCTAssertEqual(try db.generation(),generation)
      let wire = String(decoding:try JSONEncoder().encode(Array(values.values)),as:UTF8.self)
      for unsafe in ["Claude","profile","session","private","/","CC"] { XCTAssertFalse(wire.contains(unsafe)) }
      let old = timer("quota-5h",49,"CC",started:now+1)
      XCTAssertNil(try observed(old,at:now+1).triggeredAt)
      let stale = try observed(watches[0],at:now+1800)
      XCTAssertNil(stale.value)
      XCTAssertNil(stale.triggeredAt)
    }
  }

  func testRepeatedReadRefillMovedDeadlineAndMissingObservationCannotExtendAWatch() throws {
    try isolated {
      let first = quota(80,now-120,now+900)
      var sustained = timer("quota-5h",60,"CC",seconds:120)
      let initial = try observed(sustained,at:now-120,meter:meter(now-120,[first]))
      XCTAssertEqual(initial.state,"observing")
      sustained.observation = initial
      let reread = try observed(sustained,meter:meter(now,[first]))
      XCTAssertEqual(reread,initial)
      let current = quota(85,now,now+900)
      let fired = try observed(sustained,meter:meter(now,[first,current]))
      XCTAssertEqual(fired.triggeredAt,now)
      for renewed in [quota(65,now,now+900),quota(86,now,now+1800),quota(87,now,now+300)] {
        let reset = try observed(sustained,meter:meter(now,[first,renewed]))
        XCTAssertNil(reset.triggeredAt)
        XCTAssertEqual(reset.since,now)
        let burn = try observed(timer("pace-5h",1,"CC"),meter:meter(now,[first,renewed]))
        XCTAssertEqual(burn.state,"unavailable")
      }
      let afterGap = try observed(sustained,at:now+300,meter:meter(now+300,[quota(95,now+300,now+900)]))
      XCTAssertEqual(afterGap.since,now+300)
      XCTAssertNil(afterGap.triggeredAt)
      let atReset = try observed(sustained,at:now+900,meter:meter(now+900,[current]))
      XCTAssertEqual(atReset.state,"stale")
      XCTAssertNil(atReset.triggeredAt)
    }
  }

  func testWholeProviderAndLocalTokensAtMinuteAndDayBoundaries() throws {
    try isolated {
      let db = try Archive(write:true)
      func fact(_ when:Int,_ provider:Int,_ input:Int,_ cache:Int = 0,_ output:Int = 0) -> (String,Fact) {
        let e = Fact(time:when,source:provider,model:"private",session:keys[provider]+"-private",
                     counts:Counts(fresh:input,cached:cache,output:output))
        return (UUID().uuidString,e)
      }
      let start = fact(now-60,1,20,25,5)
      try db.save([fact(now-61,1,200),start,start,fact(now-1,0,10),fact(now-20,5,40),fact(now,1,100)],
                  changes:[:],samples:[],index:IndexResult(now:now))
      let all = timer("tokens-minute",100,inclusive:true)
      let claude = timer("tokens-minute",50,"CC")
      let local = timer("tokens-minute",40,"LOCAL",inclusive:true)
      let day = timer("tokens-today",400,inclusive:true)
      let rows = try TimerEvidence.evaluate([all,claude,local,day],now:now)
      XCTAssertEqual(rows[all.id]?.value,100)
      XCTAssertEqual(rows[all.id]?.triggeredAt,now)
      XCTAssertEqual(rows[claude.id]?.state,"clear")
      XCTAssertEqual(rows[claude.id]?.value,50)
      XCTAssertEqual(rows[local.id]?.value,40)
      XCTAssertEqual(rows[day.id]?.value,400)
      XCTAssertEqual(rows[day.id]?.reset,midnight(now,1))
      XCTAssertEqual(try observed(day,at:now+91).state,"stale")
      XCTAssertEqual(try observed(timer("tokens-today",0,"GR",inclusive:true)).state,"unavailable")
      var view = meter(now)
      view.today[5] = Counts(fresh:55,cached:70,output:5)
      XCTAssertEqual(try observed(timer("tokens-today",125,"LOCAL"),meter:view).value,130)
      view.today[5].fresh = Int.max
      XCTAssertEqual(try observed(timer("tokens-today",1,"LOCAL"),meter:view).state,"unavailable")
      let midnight = midnight(now,1)
      var repeated = timer("tokens-today",1,"CC",seconds:60,started:midnight-120)
      var previous = meter(midnight-50)
      previous.today[1] = Counts(fresh:20)
      repeated.observation = try observed(repeated,at:midnight-50,meter:previous)
      var next = meter(midnight+20)
      next.today[1] = Counts(fresh:25)
      let renewed = try observed(repeated,at:midnight+20,meter:next)
      XCTAssertNil(renewed.triggeredAt)
      XCTAssertEqual(renewed.since,midnight+20)
    }
  }

  func testQuietUsesLastProviderActivityAndOnlyPairedCoverage() throws {
    try isolated {
      let db = try Archive(write:true)
      func load(_ t:Int,seconds:Double = 60) -> Load {
        var sample = FleetFixtures.impact(t).load
        sample.seconds = seconds
        return sample
      }
      let cc = Fact(time:now-95,source:1,model:"private",session:"CC-private",counts:Counts(fresh:10))
      let cx = Fact(time:now,source:0,model:"private",session:"CX-private",counts:Counts(fresh:20))
      try db.save([("CC",cc),("CX",cx)],changes:[:],
                  samples:[load(now-120),load(now-60),load(now)],index:IndexResult(now:now))
      let quiet = timer("inactive",nil,"CC",seconds:90,started:now-180)
      let busy = timer("inactive",nil,"CX",seconds:90,started:now-180)
      let rows = try TimerEvidence.evaluate([quiet,busy],now:now+15)
      XCTAssertEqual(rows[quiet.id]?.since,now-95)
      XCTAssertEqual(rows[quiet.id]?.through,now)
      XCTAssertEqual(rows[quiet.id]?.value,95)
      XCTAssertEqual(rows[quiet.id]?.triggeredAt,now)
      XCTAssertEqual(rows[busy.id]?.state,"clear")
      XCTAssertEqual(try observed(quiet,at:now+91).state,"stale")
      try db.save([],changes:[:],samples:[load(now+600,seconds:10)],index:IndexResult(now:now+600))
      let resumed = try observed(quiet,at:now+600)
      XCTAssertNil(resumed.triggeredAt)
      XCTAssertEqual(resumed.since,now+590)
      try db.save([],changes:[:],samples:[load(now+660)],index:IndexResult(now:now+660,unreadable:1))
      XCTAssertEqual(try observed(quiet,at:now+660).state,"unavailable")
      XCTAssertNil(try observed(timer("inactive",nil,"GR",seconds:10),at:now+660).triggeredAt)
    }
  }

  private func load(_ t:Int) -> Impact {
    var result = FleetFixtures.impact(t)
    result.load.seconds = 10
    result.load.systemCPU = 90
    result.load.cpu = 400
    result.load.cores = 8
    result.load.linked = 1
    result.load.measuredCPU = 1
    result.load.diskWrite = 1_000_000
    result.load.written = 200_000
    result.load.processScopeComplete = true
    result.load.power = PowerSample(systemW:100,source:.modeled,localW:20,clientW:10,
                                    localChildW:5,clientChildW:3)
    result.rows[0].written = 200_000
    return result
  }

  func testLoadWatchRequiresConsecutiveIntervalsAndCompleteScope() throws {
    try isolated {
      let impact = load(now)
      for (name,expected) in ["system-cpu":90.0,"ai-cpu":50,"local-watts":25,
                              "ai-watts":38,"host-writes":100000,"ai-writes":20000] {
        let rule = timer(name,expected,inclusive:true)
        let value = try observed(rule,impact:impact)
        #if os(Windows)
        if name == "ai-writes" {
          XCTAssertEqual(value.state,"unavailable")
          continue
        }
        #endif
        XCTAssertEqual(value.value,expected,name)
        XCTAssertEqual(value.triggeredAt,now,name)
      }
      var sustained = timer("system-cpu",80,seconds:20)
      let first = try observed(sustained,at:now-10,impact:load(now-10))
      XCTAssertEqual(first.since,now-20)
      sustained.observation = first
      // CLI status between live deliveries has no newer on-disk sample.
      XCTAssertEqual(try observed(sustained),first)
      XCTAssertEqual(try observed(sustained,impact:load(now-10)),first)
      XCTAssertEqual(try observed(sustained,impact:impact).triggeredAt,now)
      let interrupted = try observed(sustained,at:now+10,impact:load(now+10))
      XCTAssertEqual(interrupted.since,now)
      XCTAssertNil(interrupted.triggeredAt)
      var partial = impact
      partial.load.systemCPU = nil
      partial.rows[0].taskIOPartial = true
      partial.load.measuredCPU = 0
      partial.load.power?.partial = true
      for name in ["ai-cpu","local-watts","ai-watts","ai-writes"] {
        XCTAssertEqual(try observed(timer(name,1),impact:partial).state,"unavailable")
      }
      XCTAssertEqual(try observed(sustained,impact:partial).state,"unavailable")
      XCTAssertEqual(try observed(sustained,at:now+91,impact:impact).state,"stale")
      XCTAssertNil(try observed(sustained,at:now+91).triggeredAt)
    }
  }

  func testWaitingCountUsesTheVerifiedOverlappingLifetime() throws {
    try isolated {
      var live = load(now)
      live.rows = [11,12].map { id in
        ImpactRow(born:UInt64(id+100),id:id,parent:1,root:id,name:"claude",provider:"Claude",child:false)
      }
      live.load.linked = 2
      live.load.visible = 7
      var m = meter(now)
      m.waiting = [11,12].map { id in
        Agent(processBorn:UInt64(id+100),signal:"Waiting for permission",processID:id,
              id:"CC-private-\(id)",provider:1,model:"private",last:now-(id == 11 ? 120:12))
      }
      let one = timer("waiting",0,seconds:60), two = timer("waiting",1,seconds:60)
      XCTAssertEqual(try observed(one,meter:m,impact:live).triggeredAt,now)
      let short = try observed(two,meter:m,impact:live)
      XCTAssertEqual(short.since,now-12)
      XCTAssertEqual(short.value,2)
      XCTAssertNil(short.triggeredAt)
      XCTAssertFalse(String(decoding:try JSONEncoder().encode(short),as:UTF8.self).contains("private"))
      let watcher = HeadlessSample(live,meter:m,partial:false)
      try watcher.save(now:now)
      let headless = try TimerEvidence.withReadings(meter:nil,impact:live,source:"archive") {
        try TimerEvidence.evaluate([one],now:now)
      }
      XCTAssertEqual(headless[one.id]?.triggeredAt,now)
      live.rows[0].born = 999
      XCTAssertEqual(try observed(one,meter:m,impact:live).state,"unavailable")
      m.waiting = nil
      XCTAssertEqual(try observed(one,meter:m,impact:live).state,"unavailable")
    }
  }

  func testHeadlessWaitingThresholdRestartsWhenTheRequiredWaitIsReplaced() throws {
    try isolated {
      // The oldest session stays open. The second one changes while the
      // number waiting remains two. A saved count alone cannot prove overlap.
      func pair(_ t:Int,second:Int,began:Int) throws -> (Meter,Impact) {
        let identifiers = [second,11]
        var impact = load(t)
        impact.rows = identifiers.map { id in
          ImpactRow(born:UInt64(id+100),id:id,parent:1,root:id,name:"claude",provider:"Claude",child:false)
        }
        impact.load.linked = 2
        impact.load.visible = 7
        var view = meter(t)
        view.waiting = identifiers.map { id in
          Agent(processBorn:UInt64(id+100),signal:"Waiting for input",processID:id,
                id:"CC-private-\(id)",provider:1,model:"private",last:id == 11 ? now-240:began)
        }
        try HeadlessSample(impact,meter:view,partial:false).save(now:t)
        return (view,impact)
      }
      var rules = [timer("waiting",1,seconds:60,started:now-60),
                   timer("waiting",2,seconds:60,started:now-60,inclusive:true)]
      func headless(_ impact:Impact,other:Meter? = nil) throws -> [TimerObservation] {
        let all = try TimerEvidence.withReadings(meter:other,impact:impact,source:"archive") {
          try TimerEvidence.evaluate(rules,now:impact.load.t)
        }
        return try rules.map { try XCTUnwrap(all[$0.id]) }
      }
      let first = try pair(now-60,second:12,began:now-200)
      let prior = try headless(first.1)
      XCTAssertEqual(prior.map(\.since),[now-60,now-60])
      for i in rules.indices { rules[i].observation = prior[i] }
      let changed = try pair(now,second:13,began:now-1)
      let next = try headless(changed.1)
      XCTAssertEqual(next.map(\.since),[now-1,now-1])
      XCTAssertEqual(next.map(\.state),["observing","observing"])
      XCTAssertEqual(try headless(changed.1,other:first.0),next)
      XCTAssertEqual(try observed(rules[0],meter:changed.0,impact:changed.1),next[0])
      for i in rules.indices { rules[i].observation = next[i] }
      let steady = try pair(now+59,second:13,began:now-1)
      let completed = try headless(steady.1)
      XCTAssertEqual(completed.map(\.triggeredAt),[now+59,now+59])
      let payload = String(decoding:try JSONEncoder().encode(completed),as:UTF8.self)
      XCTAssertFalse(payload.contains("private"))
    }
  }

  func testTimerObservationHasAClosedVocabularyAndNoOverflow() throws {
    XCTAssertFalse(TimerObservation(state:"observing",since:1,through:3,value:2,source:"private/path").valid)
    XCTAssertFalse(TimerObservation(state:"triggered",since:5,through:1,value:2,triggeredAt:1,source:"archive").valid)
    XCTAssertFalse(TimerObservation(state:"clear",through:2,value:Double.infinity,source:"waiting").valid)
    XCTAssertFalse(TimerObservation(state:"cleared",through:2,value:0,source:"quota").valid)
    XCTAssertFalse(TimerObservation(state:"observing",since:1,through:2,value:1,source:"quota",reset:2).valid)
    XCTAssertFalse(TimerObservation(state:"stale",through:Int.max,source:"quota").valid)
    XCTAssertNil(TimerEvidence.tokens(Int.max,Int.max,Int.max))
    XCTAssertNil(TimerEvidence.tokens(-1,1,1))
    XCTAssertTrue(try TimerEvidence.evaluate([timer("waiting",0)],now:Int.max).isEmpty)
  }
}
