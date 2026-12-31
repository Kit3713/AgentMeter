import Foundation
import XCTest
import AgentMeterCore
@testable import AgentMeterEngine

/// All inputs are specified here. The reference is the supplied number or
/// a constructed workload. No device, installed archive or network is used.
final class PowerErrorAuditTests:XCTestCase {
  private let origin = 1_800_000_000

  private func host(cores:Int = 8, gib:Int = 16, cpu:Double, gpu:Double? = nil,
                    linked:[(Double,Double?)] = []) -> Impact {
    var l = Load(t:origin,seconds:5,cores:cores,physical:gib*1_073_741_824,
                 systemCPU:cpu,swap:nil,thermal:"Unknown",direct:nil,children:nil,other:nil,
                 visible:linked.count+1,sampled:linked.count,linked:linked.count,processScopeComplete:true)
    l.systemGPUPercent = gpu
    let rows = linked.enumerated().map { i,pair in
      ImpactRow(gpuMsPerSecond:pair.1,id:i+10,parent:1,root:i+10,name:"runtime",provider:"Ollama",
                child:false,cpu:pair.0,memory:nil,read:nil,written:nil)
    }
    return Impact(load:l,rows:rows,notes:[],includeChildren:true)
  }

  func testUnitConversionsAndRAPLRejectsTheWrongPair() throws {
    // Float32 quantization across the accepted SMC interval is at most
    // half of 2^-14 W. The binary64 promotion itself is exact.
    let halfStep = 1.0/32_768
    for value in [0.01,3.335,19.1,73.01,511.9,512+halfStep,991.313,1000] {
      let watts = am_power_mac_system_value(0x666c7420,4,Float(value))
      XCTAssertEqual(watts,Double(Float(value)))
      XCTAssertLessThanOrEqual(abs(watts-value),halfStep)
    }
    XCTAssertEqual(am_power_mac_watts(15_250,-2_000,true,false,false),30.5)
    XCTAssertEqual(am_power_windows_watts(UInt32(bitPattern:-30_500),true,false,false,true),30.5)
    XCTAssertEqual(am_gpu_rate(2_000_000_000,500_000_000,5),300)
    var package = PowerHardware.Package()
    func delta(_ offset:Int,_ joules:Int,_ seconds:Double) -> Double? {
      let meter = PowerHardware.Energy(zone:"package-0",microjoules:UInt64(joules)*1_000_000,
                                       maximum:100_000_000_000)
      return package.observe(meter,now:origin+offset,uptime:Double(offset+100),profile:"fixture",
                             expectedSeconds:seconds)
    }
    XCTAssertNil(delta(0,1,5))
    // Five seconds idle and five at 100 W look like 50 W over ten
    // seconds. That average does not describe the last five seconds.
    XCTAssertNil(delta(10,501,5))
    XCTAssertEqual(delta(15,1_001,5),100)
    XCTAssertNil(delta(20,1_501,4.74))
    XCTAssertEqual(delta(25,2_001,5.25),100)
  }

  func testModelResidualsAgainstSuppliedInputsAreDurationWeighted() throws {
    // The model column is independently worked out from the documented
    // nominal coefficients. The reference column is a synthetic input.
    typealias Case = (cores:Int,gib:Int,cpu:Double,gpu:Double,seconds:Int,model:Double,reference:Double)
    let cases:[Case] = [(8,16,25,0,5,17,24), (12,32,50,75,10,55,44),
                        (32,64,75,0,20,117,95), (16,16,12.5,50,30,33,26)]
    var generic = PowerEnergy(from:origin,until:origin+65)
    var direct = PowerEnergy(from:origin,until:origin+65)
    var absoluteWs = 0.0, totalWs = 0.0, directAbsoluteWs = 0.0
    var end = origin-1
    for (index,c) in cases.enumerated() {
      let workload = host(cores:c.cores,gib:c.gib,cpu:c.cpu,gpu:c.gpu)
      let fallback = try XCTUnwrap(PowerEstimator.estimate(workload))
      XCTAssertEqual(fallback.systemW,c.model,accuracy:1e-12)
      XCTAssertFalse(fallback.systemMeasured == true)
      let sample:PowerSample
      if index == 3 {
        sample = try XCTUnwrap(PowerEstimator.estimate(workload,discharge:c.reference))
      } else {
        let source:[PowerSample.SystemSensor] = [.appleSMC,.linuxACPI,.windowsPMI]
        sample = try XCTUnwrap(PowerEstimator.estimate(workload,measured:.init(c.reference,sensor:source[index])))
      }
      XCTAssertEqual(sample.systemMeasured,true)
      let dt = Double(c.seconds)
      end += c.seconds
      generic.add(fallback,at:end,seconds:dt)
      direct.add(sample,at:end,seconds:dt)
      absoluteWs += abs(fallback.systemW-c.reference)*dt
      directAbsoluteWs += abs(sample.systemW-c.reference)*dt
      totalWs += c.reference*dt
    }
    XCTAssertEqual(totalWs,3_240)
    XCTAssertEqual(absoluteWs,795)
    XCTAssertEqual(absoluteWs/65,12.23076923076923,accuracy:1e-12)
    XCTAssertEqual(100*absoluteWs/totalWs,24.537037037037,accuracy:1e-10)
    XCTAssertEqual(directAbsoluteWs,0)
    XCTAssertEqual(try XCTUnwrap(generic.systemWh),3_965.0/3_600,accuracy:1e-12)
    XCTAssertEqual(try XCTUnwrap(direct.systemWh),0.9,accuracy:1e-12)
    XCTAssertEqual(direct.sensorSeconds,65)
  }

  func testEveryMeasuredSourcePreservesCalibratedIdleReserve() throws {
    let all = host(cpu:100,linked:[(800,nil)])
    let anchors:PowerEstimator.Calibration = (10,100)
    for watts in [8.0,10,15,100,155] {
      let expected = min(90,max(0,watts-10))
      var readings = [try XCTUnwrap(PowerEstimator.estimate(all,discharge:watts,calibration:anchors))]
      for kind in PowerSample.SystemSensor.allCases {
        readings.append(try XCTUnwrap(PowerEstimator.estimate(all,calibration:anchors,
                                                              measured:.init(watts,sensor:kind))))
      }
      for p in readings {
        XCTAssertEqual(p.systemW,watts)
        if watts <= 10 {
          XCTAssertNil(p.aiW)
          XCTAssertTrue(p.partial)
        } else {
          XCTAssertEqual(try XCTUnwrap(p.aiW),expected,accuracy:1e-10)
          XCTAssertGreaterThanOrEqual(try XCTUnwrap(p.otherW),10-1e-10)
        }
      }
    }
    // The frozen proportional battery path reserved just 1.5 W of 15.
    let prior = 90.0*15/100
    XCTAssertEqual(prior-5,8.5)
    XCTAssertEqual((prior-5)*60/3_600,0.14166666666666666,accuracy:1e-12)
  }

  func testAttributionSensitivityToIntensityAndQueueOverlap() throws {
    let sample = try XCTUnwrap(PowerEstimator.estimate(host(cpu:50,linked:[(200,nil)]),
                     calibration:(10,90),measured:.init(50,sensor:.appleSMC)))
    // Half the CPU time, 40 W above idle. Holding time fixed but allowing
    // a 1:2 or 2:1 energy ratio changes the unknown contribution.
    let cpu = try XCTUnwrap(sample.aiW)
    XCTAssertEqual(cpu,20,accuracy:1e-10)
    XCTAssertEqual(abs(cpu - 40.0/3),20.0/3,accuracy:1e-10)
    XCTAssertEqual(abs(cpu - 80.0/3),20.0/3,accuracy:1e-10)
    let pair = host(cpu:0,gpu:100,linked:[(0,500),(0,500)])
    let graphics = try XCTUnwrap(PowerEstimator.estimate(pair,measured:.init(25,sensor:.appleSMC)))
    let estimated = try XCTUnwrap(graphics.aiW)
    XCTAssertEqual(estimated,16,accuracy:1e-10)
    // Under uniform energy per busy second, the same two 500 ms counters
    // can cover between 500 and 1,000 distinct ms of a fully busy GPU.
    XCTAssertEqual(estimated-16*0.5,8,accuracy:1e-10)
    XCTAssertLessThanOrEqual(estimated,graphics.systemW)
    for unknown in [host(cpu:0,linked:[(0,500)]),host(cpu:0,gpu:0,linked:[(0,500)]),
                    host(cpu:0,gpu:100,linked:[(0,500),(0,nil)])] {
      let reading = try XCTUnwrap(PowerEstimator.estimate(unknown,measured:.init(40,sensor:.appleSMC)))
      XCTAssertEqual(reading.systemW,40)
      XCTAssertTrue(reading.partial)
    }
    let noBusy = PowerHardware(deviceW:30,deviceType:"NVIDIA")
    let board = try XCTUnwrap(PowerEstimator.estimate(host(cpu:20,linked:[(0,nil)]),hardware:noBusy,
                                                     measured:.init(40,sensor:.linuxACPI)))
    XCTAssertTrue(board.partial)
    XCTAssertEqual(board.systemW,40)
  }

  func testTaskLedgerCorrectsAnUnequalSplitWithoutIncreasingTheBudget() throws {
    var tasks = host(cpu:50,linked:[(200,nil),(200,nil)])
    tasks.rows[1].provider = "Codex"
    func estimate(_ watts:Double) throws -> PowerSample {
      try XCTUnwrap(PowerEstimator.estimate(tasks,calibration:(10,90),measured:.init(watts,sensor:.appleSMC)))
    }
    let fallback = try estimate(50)
    XCTAssertEqual(fallback.localW,20)
    XCTAssertEqual(fallback.clientW,20)
    XCTAssertNil(fallback.taskCPUW)
    // The cumulative value is past binary64's exact integer range.
    // Subtract before unit conversion and preserve a one-nJ increment.
    let prior = (UInt64(1) << 55) + 7
    XCTAssertEqual(am_mac_energy_delta(prior,prior+1,5),1)
    XCTAssertLessThan(am_mac_energy_delta(prior,prior-1,5),0)
    for i in tasks.rows.indices {
      let delta:UInt64 = i == 0 ? 50_000_000_000:150_000_000_000
      tasks.rows[i].taskEnergyNJ = Int(am_mac_energy_delta(prior,prior+delta,5))
    }
    let sample = try estimate(50)
    XCTAssertEqual(sample.taskCPUW,40)
    XCTAssertEqual(sample.localW,10)
    XCTAssertEqual(sample.clientW,30)
    XCTAssertEqual(sample.aiW,40)
    XCTAssertEqual(sample.otherW,10)
    XCTAssertEqual(sample.systemW,50)
    let conflict = try estimate(35)
    XCTAssertNil(conflict.aiW)
    XCTAssertTrue(conflict.partial)
    XCTAssertEqual(conflict.systemW,35)
  }
}

extension PowerErrorAuditTests {
  private func poll(_ end:Int,_ width:Double,_ watts:Double?,cpu:Double = 0,direct:Bool = false) -> Load {
    var load = host(cpu:50).load
    load.t = origin+end-1
    load.seconds = width
    if let watts {
      load.power = PowerSample(systemW:watts,source:direct ? .device:.modeled,localW:cpu,clientW:0,
                               systemSensor:direct ? .appleSMC:nil)
    }
    return load
  }

  private func energy(_ load:Load,_ from:Int,_ until:Int) -> PowerEnergy {
    var total = PowerEnergy(from:origin+from,until:origin+until)
    total.add(load)
    return total
  }

  func testFirmwareWindowIsIndependentOfObservedDuration() throws {
    // Every reference step covers one second. The high state (110 W)
    // starts just before the end. A trailing mean is only representative
    // of the collector's duration if the two windows align.
    for (seconds,average) in [(5,1),(5,5),(5,10),(30,5),(30,60)] {
      let peak = min(seconds,average)
      let exactWs = 10*(seconds-peak)+110*peak
      let reading = Double(10*(average-peak)+110*peak)/Double(average)
      let bound = 100.0*Double(seconds)*(1-Double(peak)/Double(max(seconds,average)))
      for sensor in [PowerSample.SystemSensor.linuxACPI,.windowsPMI] {
        let observed = PowerSensor.Reading(reading,sensor:sensor,averagingMilliseconds:average*1000)
        let sample = try XCTUnwrap(PowerEstimator.estimate(host(cpu:50),measured:observed))
        var result = PowerEnergy(from:origin,until:origin+seconds)
        result.add(sample,at:origin+seconds-1,seconds:Double(seconds))
        let ws = try XCTUnwrap(result.systemWh)*3_600
        XCTAssertEqual(result.seconds,Double(seconds))
        XCTAssertEqual(result.sensorSeconds,Double(seconds))
        XCTAssertEqual(ws,reading*Double(seconds),accuracy:1e-10)
        XCTAssertEqual(abs(ws-Double(exactWs)),bound,accuracy:1e-9)
      }
    }
  }

  func testLegacyBoundAndExactNewEdgesIncludingTaskEnergyAndSensorTime() throws {
    var a = poll(30,30,10,cpu:1,direct:true)
    a.power?.taskCPUW = 0.5
    let b = poll(60,30,110,cpu:11)
    let minute = Load.rollup([a,b])
    XCTAssertNotNil(minute.powerSlices)
    var old = minute
    old.powerSlices = nil
    let full = energy(minute,0,60)
    XCTAssertEqual(full,energy(old,0,60))
    XCTAssertEqual(full.systemWh,1)
    XCTAssertEqual(full.sensorSeconds,30)
    XCTAssertEqual(try XCTUnwrap(full.taskCPUWh),15.0/3600,accuracy:1e-12)
    var before = 0.0, after = 0.0
    for cut in 1..<60 {
      let q = Double(cut)
      let bound = (110-10)*q*(60-q)/60
      let exact = min(q,30)*10 + max(0,q-30)*110
      let first = energy(minute,0,cut)
      let last = energy(minute,cut,60)
      let prior = try XCTUnwrap(energy(old,0,cut).systemWh)*3600
      let ws = try XCTUnwrap(first.systemWh)*3600
      let tail = try XCTUnwrap(last.systemWh)*3600
      before = max(before,abs(prior-exact))
      after = max(after,abs(ws-exact))
      XCTAssertLessThanOrEqual(abs(prior-exact),bound+1e-9)
      XCTAssertEqual(ws,exact,accuracy:1e-9)
      XCTAssertEqual(ws+tail,3600,accuracy:1e-9)
      XCTAssertEqual(try XCTUnwrap(first.aiWh)*3600,exact/10,accuracy:1e-9)
      XCTAssertEqual(try XCTUnwrap(first.sensorSeconds),min(q,30),accuracy:1e-10)
      XCTAssertEqual(try XCTUnwrap(first.taskCPUWh)*3600,min(q,30)*0.5,accuracy:1e-9)
      if cut >= 30 { XCTAssertNil(last.taskCPUWh) }
      XCTAssertEqual(PowerEnergy.checked(first.json,from:first.from,until:first.until),first)
    }
    XCTAssertEqual(before,1500,accuracy:1e-9)
    XCTAssertLessThan(after,1e-9)
    XCTAssertEqual(energy(old,0,30).sensorSeconds,15)
    XCTAssertEqual(energy(minute,0,30).systemSensor,.appleSMC)
    XCTAssertEqual(energy(minute,30,60).sources,[.modeled])
  }

  func testAllSecondSubrangesHandleGapsNestedRollupsAndOverlap() throws {
    let a = poll(10,10,10,cpu:3,direct:true)
    let gap = poll(30,20,nil)
    var b = poll(50,20,30,cpu:2)
    b.power?.localChildW = 1
    b.power?.clientChildW = 4
    b.power?.clientW = 0.5
    b.power?.gpuActive = true
    b.power?.gpuLinked = true
    let tail = poll(60,10,nil)
    let flat = Load.rollup([a,gap,b,tail])
    let nested = Load.rollup([Load.rollup([a,gap]),Load.rollup([b,tail])])
    for lo in 0..<60 {
      for hi in (lo+1)...60 {
        let low = Double(max(0,min(hi,10)-lo))
        let high = Double(max(0,min(hi,50)-max(30,lo)))
        let row = energy(nested,lo,hi)
        XCTAssertEqual(row,energy(flat,lo,hi))
        XCTAssertEqual(row.seconds,low+high,accuracy:1e-9)
        XCTAssertEqual((row.systemWh ?? 0)*3600,low*10+high*30,accuracy:1e-9)
        XCTAssertEqual((row.aiWh ?? 0)*3600,low*3+high*7.5,accuracy:1e-9)
        XCTAssertEqual((row.childrenWh ?? 0)*3600,high*5,accuracy:1e-9)
        XCTAssertEqual(row.gpuLinked,high > 0)
        if low+high == 0 { XCTAssertNil(row.systemWh); XCTAssertEqual(row.samples,0) }
      }
    }
    let middle = energy(nested,11,56)
    XCTAssertEqual(middle.firstAt,origin+30)
    XCTAssertEqual(middle.lastAt,origin+49)
    XCTAssertEqual(middle.lastLocalAt,origin+49)
    var overlap = PowerEnergy(from:origin,until:origin+60)
    overlap.add(poll(35,35,5))
    overlap.add(nested)
    overlap.add(nested)
    XCTAssertEqual(overlap.seconds,50)
    XCTAssertEqual(try XCTUnwrap(overlap.systemWh)*3600,35*5+15*30,accuracy:1e-9)
    XCTAssertEqual(try XCTUnwrap(overlap.childrenWh)*3600,15*5,accuracy:1e-9)
  }

  func testFractionalPollDurationsAndPartialSourceCoverage() throws {
    var a = poll(2,2.25,40,cpu:1,direct:true)
    a.power?.coverage = 0.5
    a.power?.partial = true
    var b = poll(5,2.75,80,cpu:4)
    b.power?.source = .mixed
    b.power?.sensorFraction = 0.25
    b.power?.attributionCoverage = 0.5
    b.power?.partial = true
    let roll = Load.rollup([a,b])
    let edge = energy(roll,1,4)
    let low = 1.25*0.5, high = 1.75
    XCTAssertEqual(edge.seconds,low+high,accuracy:1e-10)
    XCTAssertEqual(edge.localSeconds,low+high*0.5,accuracy:1e-10)
    XCTAssertEqual(try XCTUnwrap(edge.sensorSeconds),low+high*0.25,accuracy:1e-10)
    XCTAssertEqual(try XCTUnwrap(edge.systemWh)*3600,low*40+high*80,accuracy:1e-9)
    XCTAssertEqual(try XCTUnwrap(edge.aiWh)*3600,low+high*4,accuracy:1e-9)
    XCTAssertEqual(PowerEnergy.checked(edge.json,from:edge.from,until:edge.until),edge)
  }

  func testArchiveOnlyEncodingBoundedStorageAndInvalidSupplements() throws {
    try FleetFixtures.isolated {
      let minute = Load.rollup([poll(30,30,10,cpu:1,direct:true),poll(60,30,110,cpu:11)])
      let archive = try Archive(write:true)
      try archive.save([],changes:[:],samples:[minute])
      let reopened = try Archive(resolveSessions:false)
      let roundTrip = try XCTUnwrap(reopened.loads(origin,origin+60).first)
      let left = try PowerEnergy.read(reopened,from:origin,until:origin+30)
      XCTAssertEqual(left,energy(minute,0,30))
      XCTAssertEqual(try XCTUnwrap(left.systemWh),1.0/12,accuracy:1e-12)
      for load in [minute,roundTrip] {
        let wire = try JSONEncoder().encode(load)
        XCTAssertFalse(String(decoding:wire,as:UTF8.self).contains("powerSlices"))
        XCTAssertNil(try JSONDecoder().decode(Load.self,from:wire).powerSlices)
      }
      let query = try FleetToolQuery(FleetControlCommand.Options(["inspect","studio","impact",
          "--since",String(origin),"--until",String(origin+30)]),now:origin+60)
      let payload = try FleetToolReports.export(query,now:origin+60,key:[UInt8](repeating:7,count:32))
      XCTAssertFalse(String(decoding:try JSONSerialization.data(withJSONObject:payload),as:UTF8.self).contains("powerSlices"))
      XCTAssertEqual(PowerEnergy.checked(payload["powerEnergy"],from:origin,until:origin+30),left)
      let data = try JSONEncoder().encode(minute.archiveRow)
      let object = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? ObjectMap)
      let detail = try XCTUnwrap(object["powerSlices"] as? String)
      var rows = try JSONDecoder().decode([[Double]].self,from:Data(detail.utf8))
      rows[1][3] += 20 // A numeric value cannot override the validated total.
      let inconsistent = String(decoding:try JSONEncoder().encode(rows),as:UTF8.self)
      for invalid:Any in [false,1,NSNull(),["unknown"],String(repeating:"0",count:2_017),"[]","[[1,0],[1],[2]]",inconsistent] {
        var malformed = object
        malformed["powerSlices"] = invalid
        let decoded = try JSONDecoder().decode(Load.self,from:JSONSerialization.data(withJSONObject:malformed))
        XCTAssertEqual(decoded.power,minute.power)
        XCTAssertEqual(energy(decoded,0,30).systemWh,0.5)
      }
      var swapped = minute
      swapped.t += 60
      XCTAssertEqual(energy(swapped,60,90).systemWh,0.5)
      XCTAssertNil(Load.rollup([poll(30,30,20),poll(60,30,20)]).powerSlices)

      for width in [1,2,3,5,10,15,20,30] {
        let polls = (1...60/width).map { i in poll(i*width,Double(width),.pi*Double(i),cpu:sqrt(Double(i)),direct:true) }
        let saved = Load.rollup(polls)
        let bytes = try JSONEncoder().encode(saved.archiveRow).count - JSONEncoder().encode(saved).count
        XCTAssertGreaterThan(bytes,0)
        XCTAssertLessThanOrEqual(bytes,2_048)
        let a = energy(saved,0,30), b = energy(saved,30,60), all = energy(saved,0,60)
        let one = try XCTUnwrap(a.systemWh), two = try XCTUnwrap(b.systemWh)
        XCTAssertEqual(one+two,try XCTUnwrap(all.systemWh),accuracy:1e-10)
      }
    }
  }

  func testDayAgainstIntegerMilliwattSecondsWithSourceAndAttributionGaps() throws {
    // 8,640 poll records, including unknown AI shares and fractional
    // sensor coverage. The independent ledger uses integer units throughout.
    var hostMws = 0, linkedMws = 0, observed = 0, linked = 0, eighths = 0
    var total = PowerEnergy(from:origin,until:origin+86_400)
    var rolled = PowerEnergy(from:origin,until:origin+86_400)
    var minute = [Load]()
    for i in 0..<8_640 {
      let system = 10_000 + (37*i)%100_000, ai = 1_000 + i%1_000
      let width = [2,5,8,10][i%4]
      let missing = i%7 == 0
      let source:[PowerSample.Source] = [.battery,.modeled,.mixed,.device]
      let fraction = [8,0,3,8][i%4]
      var p = PowerSample(systemW:Double(system)/1_000,source:source[i%4],
                          localW:missing ? nil:Double(ai)/1_000,clientW:missing ? nil:0,
                          partial:true,coverage:Double(width)/10)
      if p.source == .mixed { p.sensorFraction = 0.375 }
      if p.source == .device { p.systemSensor = .appleSMC }
      var load = poll((i+1)*10,10,nil)
      load.power = p
      total.add(load)
      minute.append(load)
      if minute.count == 6 {
        rolled.add(Load.rollup(minute))
        minute.removeAll(keepingCapacity:true)
      }
      hostMws += system*width
      observed += width
      eighths += width*fraction
      if !missing {
        linkedMws += ai*width
        linked += width
      }
    }
    for value in [total,rolled] {
      XCTAssertEqual(value.seconds,Double(observed),accuracy:1e-8)
      XCTAssertEqual(value.localSeconds,Double(linked),accuracy:1e-8)
      XCTAssertEqual(try XCTUnwrap(value.sensorSeconds),Double(eighths)/8,accuracy:1e-8)
      XCTAssertEqual(try XCTUnwrap(value.systemWh),Double(hostMws)/3_600_000,accuracy:1e-8)
      XCTAssertEqual(try XCTUnwrap(value.aiWh),Double(linkedMws)/3_600_000,accuracy:1e-8)
      XCTAssertEqual(PowerEnergy.checked(value.json,from:value.from,until:value.until),value)
    }
  }

  func testDenseCollectionPreservesCounterChangesInsideThePayloadLimit() throws {
    var polls = (1...60).map { i in poll(i,1,.pi*Double(i),cpu:sqrt(Double(i)),direct:true) }
    polls[0].power?.taskCPUW = 0.5
    polls[0].power?.localChildW = 0.25
    polls[0].power?.clientChildW = 0
    polls[0].power?.gpuActive = true
    polls[0].power?.gpuLinked = true
    polls[59].power?.taskCPUW = 0.75
    let saved = Load.rollup(polls)
    let bytes = try JSONEncoder().encode(saved.archiveRow).count - JSONEncoder().encode(saved).count
    XCTAssertGreaterThan(bytes,0)
    XCTAssertLessThanOrEqual(bytes,2_048)
    let first = energy(saved,0,1), middle = energy(saved,1,59), last = energy(saved,59,60)
    XCTAssertEqual(try XCTUnwrap(first.taskCPUWh)*3600,0.5,accuracy:1e-10)
    XCTAssertEqual(try XCTUnwrap(first.childrenWh)*3600,0.25,accuracy:1e-10)
    XCTAssertTrue(first.gpuLinked)
    XCTAssertNil(middle.taskCPUWh)
    XCTAssertNil(middle.childrenWh)
    XCTAssertFalse(middle.gpuLinked)
    XCTAssertEqual(try XCTUnwrap(last.taskCPUWh)*3600,0.75,accuracy:1e-10)
    // No compatible neighbors remain in this alternating sequence.
    for i in polls.indices { polls[i].power?.taskCPUW = i.isMultiple(of:2) ? 0.5:nil }
    XCTAssertNil(Load.rollup(polls).powerSlices)
  }
}
