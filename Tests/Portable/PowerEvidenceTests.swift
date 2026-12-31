import Foundation
import Dispatch
import XCTest
import AgentMeterCore
@testable import AgentMeterEngine

/// Independent numerical examples. Never read a real power sensor in this suite.
final class PowerEvidenceTests: XCTestCase {
  private let now = 1_810_000_000
  private func host(_ watts:Double, sensor:PowerSample.SystemSensor = .appleSMC,
                    seconds:Double = 10) -> Load {
    var l = Load(t:now,seconds:seconds,cores:18,physical:64*1_073_741_824,systemCPU:100,swap:nil,
                 thermal:"Unknown",direct:nil,children:nil,other:nil,visible:2,sampled:1,
                 linked:1,processScopeComplete:true)
    l.systemGPUPercent = 21
    l.power = PowerSample(systemW:watts,source:.device,localW:0,clientW:4,localChildW:0,
                          clientChildW:1,systemSensor:sensor)
    return l
  }
  private func input(cpu:Double?=100) -> Impact {
    var l = host(76)
    l.power = nil
    l.systemCPU = cpu
    let p = ImpactRow(id:10,parent:1,root:10,name:"client",provider:"Codex",child:false,
                      cpu:900,memory:nil,read:nil,written:nil)
    return Impact(load:l,rows:[p],notes:[],includeChildren:true)
  }

  func testSystemReadingSupersedesGenericEstimateAndNeverAddsComponents() throws {
    let run = input()
    // 5 + 64 / 4 + 18 * 4 + 18 * 2 * 0.21 = 100.56.
    let old = try XCTUnwrap(PowerEstimator.estimate(run))
    XCTAssertEqual(old.systemW,100.56,accuracy:1e-10)
    XCTAssertEqual(old.systemMeasured,false)
    let p = try XCTUnwrap(PowerEstimator.estimate(run,measured:.init(76,sensor:.appleSMC)))
    XCTAssertEqual(p.systemW,76)
    XCTAssertEqual(p.systemSensor,.appleSMC)
    XCTAssertTrue(p.systemMeasured == true)
    XCTAssertEqual(try XCTUnwrap(p.aiW),36*76/100.56,accuracy:1e-8)
    XCTAssertEqual(try XCTUnwrap(p.otherW) + (p.aiW ?? -1),76,accuracy:1e-9)
    let hardware = PowerHardware(packageW:50,deviceW:60,deviceBusy:40,deviceType:"NVIDIA")
    for key in [PowerSample.SystemSensor.linuxACPI,.windowsPMI] {
      let m = try XCTUnwrap(PowerEstimator.estimate(run,hardware:hardware,
                                measured:.init(71,sensor:key,averagingMilliseconds:500)))
      XCTAssertEqual(m.systemW,71)
      XCTAssertEqual(m.deviceW,60)
      XCTAssertEqual(m.packageW,50)
      XCTAssertEqual(m.averagingMilliseconds,500)
      XCTAssertEqual(PowerSample.checked(m.json),m)
      XCTAssertLessThanOrEqual(try XCTUnwrap(m.aiW),71)
    }
    let battery = try XCTUnwrap(PowerEstimator.estimate(run,discharge:16))
    XCTAssertEqual(battery.systemMeasured,true)
    XCTAssertEqual(battery.systemW,16)
    XCTAssertNil(battery.systemSensor)
    let noCPU = try XCTUnwrap(PowerEstimator.estimate(input(cpu:nil),measured:.init(76,sensor:.appleSMC)))
    XCTAssertTrue(noCPU.valid && noCPU.partial)
    XCTAssertNil(noCPU.aiW)
    XCTAssertEqual(noCPU.systemW,76)
  }

  func testMeasuredHostHonorsCalibratedIdleWithoutInventingAIWatts() throws {
    var run = input()
    run.load.systemGPUPercent = 0
    let low = try XCTUnwrap(PowerEstimator.estimate(run,calibration:(20,100),measured:.init(75,sensor:.appleSMC)))
    // 55 W remain above the configured 20 W. CPU time covers half.
    XCTAssertEqual(try XCTUnwrap(low.aiW),27.5,accuracy:1e-8)
    let high = try XCTUnwrap(PowerEstimator.estimate(run,calibration:(20,100),measured:.init(150,sensor:.appleSMC)))
    XCTAssertEqual(high.aiW,40)
    let impossible = try XCTUnwrap(PowerEstimator.estimate(run,calibration:(20,100),measured:.init(15,sensor:.appleSMC)))
    XCTAssertEqual(impossible.systemW,15)
    XCTAssertNil(impossible.aiW)
  }

  func testRejectsInvalidReadingsAndLateEvents() throws {
    let scalar:UInt32 = 0x666c7420
    XCTAssertEqual(am_power_mac_system_value(scalar,4,76.5),76.5)
    for n:Float in [-1,0,0.00001,1001,.nan,.infinity] {
      XCTAssertLessThan(am_power_mac_system_value(scalar,4,n),0)
    }
    XCTAssertLessThan(am_power_mac_system_value(0,4,76),0)
    XCTAssertLessThan(am_power_mac_system_value(scalar,8,76),0)
    for value in [0.0,0.0009,1001,Double.infinity] {
      XCTAssertNil(PowerSensor.Reading(value,sensor:.appleSMC).watts)
      XCTAssertFalse(try XCTUnwrap(host(value).power).valid)
    }
    for key in [PowerSample.SystemSensor.linuxACPI,.windowsPMI] {
      XCTAssertNil(PowerSensor.Reading(76,sensor:key,averagingMilliseconds:95_001).watts)
      var candidate = try XCTUnwrap(host(76,sensor:key).power)
      candidate.averagingMilliseconds = 95_001
      XCTAssertNil(PowerSample.checked(candidate.json))
      candidate.averagingMilliseconds = 95_000
      XCTAssertEqual(PowerSample.checked(candidate.json),candidate)
    }
    XCTAssertNil(PowerSensor.Reading(.nan,sensor:.appleSMC).watts)
    XCTAssertNil(PowerSensor.Reading(12,sensor:.appleSMC,averagingMilliseconds:100).watts)
    let done = DispatchSemaphore(value:0)
    let entered = DispatchSemaphore(value:0)
    let reader = PowerSensor.Reader {
      entered.signal()
      _ = done.wait(timeout:.now() + .seconds(1))
      return PowerSensor.Reading(45,sensor:.appleSMC)
    }
    defer { done.signal() }
    XCTAssertNil(reader.read(budget:.milliseconds(40)).watts)
    if entered.wait(timeout:.now()) == .success {
      XCTAssertNil(reader.read(budget:.milliseconds(20)).watts)
      XCTAssertNotEqual(entered.wait(timeout:.now()),.success)
    }
    var m = try XCTUnwrap(host(18).power)
    for key in ["source","systemSensor","sensorFraction","averagingMilliseconds"] {
      var raw = m.json
      raw[key] = key == "source" ? "modeled" as Any : 1
      XCTAssertNil(PowerSample.checked(raw))
    }
    m.source = .modeled
    XCTAssertFalse(m.valid)
  }

  func testMixedCoverageConservesEnergyAndDistinguishesHostFromAI() throws {
    var a = host(60,seconds:10)
    var b = host(90,seconds:20)
    b.t = now+20
    b.power?.systemSensor = nil
    b.power?.source = .modeled
    a.power?.coverage = 0.5
    a.power?.partial = true
    let roll = try XCTUnwrap(PowerSample.rollup([a,b]))
    XCTAssertEqual(roll.source,.mixed)
    XCTAssertEqual(roll.systemW,84,accuracy:1e-9) // (60 × 5 + 90 × 20) / 25
    XCTAssertEqual(roll.coverage,25.0/30,accuracy:1e-9)
    XCTAssertEqual(try XCTUnwrap(roll.sensorFraction),5.0/25,accuracy:1e-9)
    var e = PowerEnergy(from:now-9,until:now+21)
    e.add(a); e.add(b); e.add(b)
    var rolled = PowerEnergy(from:e.from,until:e.until)
    rolled.add(roll,at:now+20,seconds:30)
    for x in [e,rolled] {
      XCTAssertEqual(x.seconds,25,accuracy:1e-9)
      XCTAssertEqual(try XCTUnwrap(x.sensorSeconds),5,accuracy:1e-9)
      XCTAssertEqual(try XCTUnwrap(x.systemWh),2100.0/3600,accuracy:1e-9)
      XCTAssertEqual(try XCTUnwrap(x.aiWh),125.0/3600,accuracy:1e-9)
      XCTAssertNil(x.systemSensor)
      XCTAssertEqual(PowerEnergy.checked(x.json,from:x.from,until:x.until),x)
      XCTAssertEqual(PowerPresentation.hourLabel(x),"Last hour · mixed")
      var impossible = x.json
      impossible["sensorSeconds"] = 30
      XCTAssertNil(PowerEnergy.checked(impossible,from:x.from,until:x.until))
    }
    b.power?.source = .device // A component-only sample also uses "device".
    XCTAssertEqual(PowerSample.rollup([a,b])?.source,.mixed)
    b.power?.systemSensor = .appleSMC
    let direct = try XCTUnwrap(PowerSample.rollup([a,b]))
    XCTAssertEqual(direct.systemSensor,.appleSMC)
    XCTAssertNil(direct.sensorFraction)
    var period = PowerEnergy(from:e.from,until:e.until)
    period.add(a);period.add(b)
    XCTAssertEqual(period.systemSensor,.appleSMC)
    XCTAssertEqual(period.sensorSeconds,25)
    XCTAssertEqual(PowerEnergy.checked(period.json,from:e.from,until:e.until),period)
    var wrong = period.json
    wrong["sensorSeconds"] = 23
    XCTAssertNil(PowerEnergy.checked(wrong,from:e.from,until:e.until))
    XCTAssertEqual(PowerPresentation.hourLabel(period),"Last hour · sensor")
  }

  func testLegacyMixedAndFleetTotalsCannotBecomeDirectSensorMeasurements() throws {
    let direct = try XCTUnwrap(host(61).power)
    var old = host(63)
    old.power?.systemSensor = nil
    old.power?.source = .mixed
    let mixed = try XCTUnwrap(PowerSample.rollup([host(61),old]))
    XCTAssertNil(mixed.measuredFraction)
    var period = PowerEnergy(from:now-100,until:now+1)
    period.add(mixed,at:now-10,seconds:20)
    period.add(direct,at:now,seconds:10)
    XCTAssertNil(period.sensorSeconds)
    let client = PowerSample(systemW:40,source:.modeled,localW:0,clientW:4)
    func item(_ p:PowerSample,_ h:String,_ live:Bool) -> ObjectMap {
      PowerCommand.sample(p,host:h,at:now,duration:10,now:now,source:"cache",fresh:live)
    }
    let rows = [item(direct,"a",true),item(client,"b",true),item(direct,"c",false)]
    let fleet = PowerCommand.combined(rows,now:now)
    XCTAssertEqual(fleet["systemW"] as? Double,101)
    XCTAssertEqual(fleet["measuredSystemW"] as? Double,61)
    XCTAssertEqual(fleet["systemMeasuredHosts"] as? Int,1)
    XCTAssertEqual(fleet["systemWHosts"] as? Int,2)
    XCTAssertEqual(fleet["aiW"] as? Double,9)
    XCTAssertEqual(rows[0]["estimatedAI"] as? Bool,true)
    XCTAssertEqual((rows[0]["display"] as? ObjectMap)?["systemLabel"] as? String,"System sensor")
    XCTAssertEqual((rows[1]["display"] as? ObjectMap)?["systemLabel"] as? String,"System estimate")
    XCTAssertTrue((rows[0]["powerBasis"] as? String)?.contains("PSTR") == true)
  }
}
