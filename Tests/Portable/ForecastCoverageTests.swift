// All timestamps are synthetic UTC. The test uses a disposable engine home,
// an explicit account, no provider or network call, and no personal history.
import Foundation
import XCTest
@testable import AgentMeterEngine

final class ForecastCoverageTests: XCTestCase {
  let hour = 3600

  private func sample(_ time:Int, _ used:Double, _ reset:Int) -> Sample {
    Sample(provider:0, minutes:10080, used:used, reset:reset, time:time, profileKey:"CX")
  }

  func testHeldOutOvernightSchedules() throws {
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at:root, withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:root) }
    let context = EngineContext(home:root, support:root.appendingPathComponent("data"),
                                sources:Source.defaults, quotasOnly:true)
    try EngineContext.$active.withValue(context) {
      try ensureSupport()
      try StorageDevices.$offline.withValue(true) {
        var utc = Calendar(identifier:.gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT:0))
        let date = try XCTUnwrap(utc.date(from:DateComponents(year:2026, month:8, day:18)))
        let anchor = stamp(date)
        for (lo, hi, awakeOnly) in [(8,22,true), (8,22,false), (6,22,true), (8,18,true)] {
          try evaluate(lo:lo, hi:hi, awakeOnly:awakeOnly, anchor:anchor, utc:utc)
        }
      }
    }
  }

  private func evaluate(lo:Int, hi:Int, awakeOnly:Bool, anchor:Int, utc:Calendar) throws {
    // Train on six completed weeks ending before the held-out Tuesday.
    // The allowance loses 0.5 percentage points per active hour. Keep
    // both endpoints of each active shift, including its closing reading.
    var history = [Sample]()
    for week in 0..<6 {
      let start = anchor-(6-week)*604800
      for h in 0..<168 {
        let localHour = h%24
        if awakeOnly && !(lo...hi).contains(localHour) { continue }
        let spent = Double((h/24)*(hi-lo) + max(0, min(hi-lo, localHour-lo)))/2.0
        history.append(sample(start+h*hour, spent, start+604800))
      }
    }
    let revision = UInt64.max-UInt64((awakeOnly ? 456 : 457)+lo*1000+hi*10000)
    var trials = 0, personal = 0, largePersonalErrors = 0, largeAllErrors = 0
    var personalSum = 0.0, personalMax = 0.0, sum = 0.0, worst = 0.0, recentSum = 0.0
    for start in 10...hi {
      for balance in 1...14 {
        let t = anchor+start*hour
        let latest = sample(t, Double(100-balance), t+72*hour)
        let prior = sample(t-2*hour, latest.used-1, latest.reset)
        let pace = try XCTUnwrap(QuotaPace.estimate([prior], through:latest, at:t))
        let measured = try XCTUnwrap(pace.remainingSeconds)
        XCTAssertEqual(measured, 2*balance*hour)
        let custom = QuotaPattern.estimate(history, through:latest, pace:pace, calendar:utc,
                                           revision:revision)
        // Replay the unseen days only after forecasting. Completion always
        // precedes the independently specified 72-hour provider reset.
        var heldOutHours = 0, left = 2*balance
        while left > 0 {
          if (lo..<hi).contains((start+heldOutHours)%24) { left -= 1 }
          heldOutHours += 1
        }
        XCTAssertLessThan(heldOutHours, 72)
        let actual = Double(heldOutHours)
        let predicted = Double(custom?.remainingSeconds ?? measured)/3600
        let error = abs(predicted-actual)
        trials += 1
        sum += error
        worst = max(worst, error)
        recentSum += abs(Double(measured)/3600-actual)
        if error >= 8 { largeAllErrors += 1 }
        if let custom {
          XCTAssertNotNil(custom.remainingSeconds)
          personal += 1
          personalSum += error
          personalMax = max(personalMax, error)
          if error >= 8 { largePersonalErrors += 1 }
        }
      }
    }
    XCTAssertEqual(trials, (hi-9)*14)
    XCTAssertGreaterThan(personal, 0)
    XCTAssertEqual(largePersonalErrors, 0)
    if !awakeOnly { XCTAssertEqual(personal, trials) }
    print("SLEEP_SWEEP", lo, hi, "awakeOnly", awakeOnly, "trials", trials,
          "personal", personal, "fallback", trials-personal, "personalMiss8h", largePersonalErrors,
          "personalMAEh", personalSum/Double(max(1,personal)), "personalMaxH", personalMax,
          "allMiss8h", largeAllErrors, "allMAEh", sum/Double(trials), "allMaxH", worst,
          "recentMAEh", recentSum/Double(trials))
  }
}
