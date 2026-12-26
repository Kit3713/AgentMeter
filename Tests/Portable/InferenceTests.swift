import XCTest
@testable import AgentMeterEngine

final class InferenceTests: XCTestCase {
  func testRates() {
    XCTAssertEqual(timedRate(0, 50), 0)
    XCTAssertEqual(timedRate(10, 0), -1)
    XCTAssertEqual(timedRate(-1, 1), -1)
    XCTAssertEqual(timedRate(1, 400), 3)
    XCTAssertEqual(timedRate(100, 4000), 25)
    XCTAssertEqual(timedRate(.max, .max), 1000)
    XCTAssertEqual(timedRate(.max, 1000), .max)
    XCTAssertEqual(timedRate(.max, 1), -1)
    XCTAssertEqual(reportedRate(23_750, 1), 24)
    XCTAssertEqual(reportedRate(47_000, 2), 24)
    XCTAssertEqual(reportedRate(0, 0), -1)
    XCTAssertEqual(reportedRate(1, .max), -1)
  }
  func testDurationBoundaries() {
    XCTAssertEqual(durationMilliseconds(-1), -1)
    XCTAssertEqual(durationMilliseconds(499_999), 0)
    XCTAssertEqual(durationMilliseconds(500_000), 1)
    XCTAssertEqual(durationMilliseconds(86_400_000_000_000), 86_400_000)
    XCTAssertEqual(durationMilliseconds(86_400_000_000_001), -1)
    XCTAssertEqual(milliUnits(.nan), -1)
    XCTAssertEqual(milliUnits(.infinity), -1)
    XCTAssertEqual(milliUnits(0.125), 125)
    XCTAssertEqual(milliUnits(-0.1), -1)
  }
  func testCacheEvidence() {
    XCTAssertEqual(prefillTokens(20, 20, 30), 20)
    XCTAssertEqual(prefillTokens(0, 0, 30), 0)
    XCTAssertEqual(prefillTokens(-1, 20, 30), -1)
    XCTAssertEqual(prefillTokens(-1, 20, 0), 20)
    XCTAssertEqual(prefillTokens(50, 20, 30), -1)
  }
}

extension InferenceTests {
  func testMissingLegacyCountsDoNotDiluteOrInflateRates() throws {
    var values = Report.Values()
    values.add(Counts(fresh:20,cached:30,output:3,telemetry:["prefill-ms":1000]),profile:true)
    XCTAssertNil(values.value("prefill-tps"))
    XCTAssertEqual(values.known("prefill-tps"),0)
    XCTAssertEqual(values.known("prefill-ms"),1)
    XCTAssertNil(values.distribution(10))
    values.add(Counts(fresh:20,cached:30,output:3,telemetry:["prefill-ms":100,"prefill-count":20]),profile:true)
    XCTAssertEqual(values.value("prefill-tps"),200)
    for count in [-2,-1,21] {
      values.add(Counts(fresh:20,cached:30,output:3,telemetry:["prefill-ms":100,"prefill-count":count]),profile:true)
    }
    XCTAssertEqual(values.known("prefill-tps"),1)
    XCTAssertEqual(values.distribution(7)?.samples,5)
    XCTAssertEqual(values.distribution(10)?.samples,1)
    XCTAssertEqual(values.distribution(10)?.unit,"tok/s")
    values.add(Counts(fresh:0,cached:0,output:3,telemetry:["prefill-ms":100]),profile:true)
    XCTAssertEqual(values.value("prefill-tps"),100)
    XCTAssertEqual(values.distribution(10)?.minimum,0)
  }

  func testPerRequestRatesAndWeightedTotalsAreSeparate() {
    var values = Report.Values()
    values.add(Counts(output:11,telemetry:["eval-ms":100,"decode-count":10,"queue-ms":0]),profile:true)
    values.add(Counts(output:90,telemetry:["eval-ms":1900,"load-ms":1000]),profile:true)
    values.add(Counts(output:10,telemetry:["eval-ms":0,"reported-tps":23_750]),profile:true)
    values.add(Counts(output:1,telemetry:["eval-ms":500,"decode-count":3]),profile:true)
    XCTAssertEqual(values.value("decode-tps"),50)
    XCTAssertEqual(values.known("decode-tps"),2)
    XCTAssertEqual(values.distribution(11)?.minimum,47)
    XCTAssertEqual(values.distribution(11)?.maximum,100)
    XCTAssertEqual(values.distribution(11)?.samples,2)
    XCTAssertEqual(values.distribution(8)?.samples,4)
    XCTAssertEqual(values.distribution(6)?.minimum,1000)
    XCTAssertEqual(values.distribution(9)?.minimum,0)
    XCTAssertEqual(values.distribution(12)?.minimum,24)
    XCTAssertNil(values.distribution(-1))
    XCTAssertNil(values.distribution(13))
  }
}
