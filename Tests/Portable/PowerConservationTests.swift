import XCTest
@testable import AgentMeterEngine

/// Arithmetic and classification only. A physical calibration cannot be
/// inferred from a fixture or from two programs reading the same sensor.
final class PowerConservationTests:XCTestCase {
  private let origin = 3_800_000_000
  private func grid(cpu:Int,gpu:Int,work:Int) -> Impact {
    let host = Load(t:origin,seconds:10,cores:8,physical:16*1_073_741_824,systemCPU:Double(cpu),
                    swap:nil,thermal:"Unknown",direct:nil,children:nil,other:nil,visible:5,sampled:4,
                    linked:4,processScopeComplete:true)
    var rows = [ImpactRow]()
    for j in 0..<4 {
      let owner = j%2 == 0 ? "Ollama":"Codex"
      let pct = Double(work*(j+1))
      rows.append(ImpactRow(gpuMsPerSecond:Double((j+2)*work),id:10+j,parent:j >= 2 ? 8+j : 1,
                            root:10+j%2,name:owner,provider:owner,child:j >= 2,
                            cpu:pct,memory:nil,read:nil,written:nil))
    }
    var impact = Impact(load:host,rows:rows,notes:[],includeChildren:true)
    impact.load.systemGPUPercent = Double(gpu)
    return impact
  }

  /// A single uncalibrated CPU produces a 32 W dynamic span on this fixture.
  /// For an unclipped 50% host with no GPU, each CPU percent of one core
  /// corresponds to exactly 0.04 W. Every selected category differs.
  func testAnalyticAttributionAndTotalIndependentOfActivity() throws {
    let run = grid(cpu:50,gpu:0,work:20)
    let targets:[Double] = [0.8,1.6,2.4,3.2]
    for p in [25.0,50.0,500.0] {
      let row = try XCTUnwrap(PowerEstimator.estimate(run,measured:.init(p,sensor:.appleSMC)))
      XCTAssertEqual(row.systemW,p)
      for (part,target) in zip([row.localW,row.clientW,row.localChildW,row.clientChildW],targets) {
        XCTAssertEqual(try XCTUnwrap(part),target,accuracy:1e-12)
      }
      XCTAssertEqual(try XCTUnwrap(row.aiW),8,accuracy:1e-12)
    }
  }

  func testSensorAndComponentEnvelopeConservationGrid() throws {
    var count = 0
    let devices = [PowerHardware(),PowerHardware(packageW:9),
      PowerHardware(packageW:12,deviceW:23,deviceBusy:40,deviceType:"AMD"),
      PowerHardware(packageW:37,deviceW:62,deviceBusy:77,deviceType:"NVIDIA")]
    let anchors:[PowerEstimator.Calibration?] = [nil,(10,110)]
    for host in [0,7,50,100] {
      for graphics in [0,17,100] {
        for work in [0,1,40,200] {
          let impact = grid(cpu:host,gpu:graphics,work:work)
          for hardware in devices {
            for calibration in anchors {
              for watts in [1.0,10,50,75,400] {
                let input = PowerSensor.Reading(watts,sensor:.appleSMC)
                let row = try XCTUnwrap(PowerEstimator.estimate(impact,discharge:37,hardware:hardware,
                                     calibration:calibration,measured:input))
                XCTAssertEqual(row.systemW,watts)
                XCTAssertTrue(row.valid)
                XCTAssertTrue(row.systemMeasured == true)
                if let ai = row.aiW {
                  let other = try XCTUnwrap(row.otherW)
                  XCTAssertGreaterThanOrEqual(ai,0)
                  XCTAssertLessThanOrEqual(ai,watts+1e-10)
                  XCTAssertEqual(other+ai,watts,accuracy:1e-10)
                  XCTAssertEqual(try XCTUnwrap(row.localTotalW)+(row.clientW ?? 0)+(row.clientChildW ?? 0),
                                 ai,accuracy:1e-10)
                  if calibration != nil { XCTAssertLessThanOrEqual(ai,max(0,watts-10)+1e-10) }
                } else { XCTAssertTrue(row.partial) }
                count += 1
              }
            }
          }
        }
      }
    }
    XCTAssertEqual(count,1920)
  }

  /// The independent oracle enumerates tenths of a second using integers.
  /// It never invokes the interval reducer or floating-point timestamps.
  func testIntervalUnionAndEnergyAgainstIntegerTenths() throws {
    struct Tick { let watts:Int, linked:Int }
    var recorded = [Int:Tick]()
    var input = [(PowerSample,Int,Double)]()
    for i in 1...600 {
      let end = i*4, width = [1,3,7,11,39,44,87,90][i%8]
      let watts = 18+i%57, linked = i%12
      let sample = PowerSample(systemW:Double(watts),source:.device,localW:Double(linked),clientW:0,
                               localChildW:0,clientChildW:0,systemSensor:.appleSMC)
      input.append((sample,origin+end-1,Double(width)/10))
      if i%5 == 0 { input.append(input.last!) }
      // End timestamps are increasing. A previous observation owns its
      // interval through its end. A later sample never backfills older gaps.
      for tenth in max((end-4)*10,end*10-width)..<(end*10) {
        recorded[tenth] = Tick(watts:watts,linked:linked)
      }
    }
    func energy(_ lo:Int,_ hi:Int) throws -> Double {
      var result = PowerEnergy(from:origin+lo,until:origin+hi)
      for (sample,t,duration) in input { result.add(sample,at:t,seconds:duration) }
      var ticks = 0, total = 0, linked = 0
      for tenth in (lo*10)..<(hi*10) {
        if let v = recorded[tenth] { ticks += 1; total += v.watts; linked += v.linked }
      }
      XCTAssertEqual(result.seconds,Double(ticks)/10,accuracy:1e-9)
      XCTAssertEqual(try XCTUnwrap(result.sensorSeconds),result.seconds,accuracy:1e-10)
      XCTAssertEqual(try XCTUnwrap(result.aiWh),Double(linked)/36_000,accuracy:1e-10)
      let wh = try XCTUnwrap(result.systemWh)
      XCTAssertEqual(wh,Double(total)/36_000,accuracy:1e-10)
      XCTAssertEqual(PowerEnergy.checked(result.json,from:origin+lo,until:origin+hi),result)
      return wh
    }
    let entire = try energy(1,2397)
    let parts = try energy(1,931) + energy(931,2397)
    XCTAssertEqual(entire,parts,accuracy:1e-10)
  }
}
