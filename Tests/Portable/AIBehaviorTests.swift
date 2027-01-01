import Foundation
import XCTest
@testable import AgentMeterEngine

final class AIBehaviorTests:XCTestCase {
  private typealias Event = AIBehavior.Event
  private typealias Tree = AIBehavior.Tree
  private typealias Signal = AIBehavior.Signal
  private let root = Tree(pid:41,birth:810)
  private let now = 10_000

  private func event(_ signal:Signal,_ offset:Int = 0,_ tree:Tree? = nil,count:Int = 1) -> Event {
    Event(at:now+offset,signal:signal,source:.os,tree:tree ?? root,count:count)
  }
  private func first(_ events:[Event],coverage:AIBehavior.Coverage = .complete) -> AIBehavior.Report {
    var engine = AIBehavior()
    return engine.ingest(events,at:now,coverage:coverage)
  }

  func testUmberFinchTripsOnFirstRunAndUnknownTree() throws {
    // Synthetic categories only. The detector has no vendor or identity input.
    for tree in [root,Tree(pid:72,birth:932)] {
      let report = first([event(.deviceIdentifier,-18,tree),event(.securityHardware,-9,tree),
                          event(.securityProduct,0,tree)])
      let hit = try XCTUnwrap(report.findings.first)
      XCTAssertEqual(hit.rule,.deviceSurvey)
      XCTAssertEqual(hit.severity,.high)
      XCTAssertEqual(hit.confidence,.correlated)
      XCTAssertEqual(hit.signals,[.deviceIdentifier,.securityHardware,.securityProduct])
      XCTAssertEqual(hit.first,now-18)
      XCTAssertEqual(hit.last,now)
      XCTAssertEqual(hit.count,3)
      XCTAssertEqual(report.observed,3)
      XCTAssertEqual(report.coverage,.complete)
      XCTAssertEqual(report.findings.filter { $0.severity == .high }.count,1)
      let data = try JSONEncoder().encode(report)
      XCTAssertEqual(try JSONDecoder().decode(AIBehavior.Report.self,from:data),report)
      let object = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
      XCTAssertEqual(Set(object.keys),["at","coverage","context","observed","dropped","truncated","findings"])
      let rows = try XCTUnwrap(object["findings"] as? [[String:Any]])
      for row in rows {
        XCTAssertEqual(Set(row.keys),["rule","severity","confidence","signals","first","last","count"])
      }
    }
  }

  func testEveryDirectRuleWorksWithoutTraining() {
    let groups:[([Signal],AIBehavior.Rule,AIBehavior.Severity)] = [
      ([.sshRead,.browserRead,.keychainRead,.cloudRead,.environmentRead],.secretAccess,.high),
      ([.deviceIdentifier,.securityHardware,.securityProduct],.deviceQuery,.low),
      ([.startupChange,.rootCertificateChange,.proxyChange,.hostsChange,.agentPermissionChange],.systemIntegrity,.high),
      ([.monitorTamper],.monitorTamper,.critical),([.mcpChange],.mcpChange,.medium),
      ([.newDestination],.newDestination,.low)
    ]
    XCTAssertEqual(Set(groups.flatMap { $0.0 }),Set(Signal.allCases))
    for (signals,rule,severity) in groups {
      for signal in signals {
        let report = first([event(signal,count:11)])
        XCTAssertEqual(report.observed,11)
        XCTAssertEqual(report.findings,[.init(rule:rule,severity:severity,confidence:.observed,
          signals:[signal],first:now,last:now,count:11)])
      }
    }
  }

  func testContextCannotProveOrCompleteAnObservation() {
    XCTAssertTrue(first([]).findings.isEmpty)
    let hooks = Signal.allCases.map { Event(at:now,signal:$0,source:.hook,tree:root,count:2) }
    let report = first(hooks + [event(.deviceIdentifier),event(.securityHardware),event(.newDestination)])
    XCTAssertEqual(report.observed,3)
    XCTAssertEqual(report.context,2 * Signal.allCases.count)
    XCTAssertTrue(report.findings.allSatisfy { $0.confidence == .observed && $0.severity == .low })
    let unknown = first([Event(at:now,signal:.monitorTamper,source:.os),
                         event(.sshRead,0,Tree(pid:0,birth:1)),event(.keychainRead,0,Tree(pid:42,birth:0))])
    XCTAssertEqual(unknown.coverage,.partial)
    XCTAssertEqual(unknown.dropped,3)
    XCTAssertTrue(unknown.findings.isEmpty)
  }

  func testMalformedContextCannotInterruptVerifiedEvidence() {
    var engine = AIBehavior()
    let report = engine.ingest([event(.deviceIdentifier),
      Event(at:0,signal:.monitorTamper,source:.hook,tree:root),
      Event(at:now,signal:.newDestination,source:.hook,count:Int.max),
      Event(at:now,signal:.sshRead,source:.hook)],at:now,coverage:.complete)
    XCTAssertEqual(report.context,Int.max)
    XCTAssertEqual(report.dropped,1)
    XCTAssertTrue(report.truncated)
    XCTAssertEqual(report.findings.map(\.rule),[.deviceQuery])
    let next = engine.ingest([event(.securityProduct,1),event(.securityHardware,2)],at:now+2,coverage:.complete)
    XCTAssertEqual(next.findings.first?.rule,.deviceSurvey)
  }

  func testRepeatsDifferentTreesAndReusedPIDCannotCompleteSurvey() {
    for other in [Tree(pid:42,birth:810),Tree(pid:41,birth:811)] {
      let report = first([event(.deviceIdentifier,count:5),event(.deviceIdentifier,count:8),
                          event(.securityHardware),event(.securityProduct,0,other)])
      XCTAssertEqual(report.observed,15)
      XCTAssertEqual(report.findings.first { $0.signals == [.deviceIdentifier] }?.count,13)
      XCTAssertTrue(report.findings.allSatisfy { $0.rule == .deviceQuery })
    }
    var engine = AIBehavior()
    _ = engine.ingest([event(.cloudRead)],at:now,coverage:.complete)
    _ = engine.ingest([event(.mcpChange,1,Tree(pid:41,birth:811))],at:now+1,coverage:.complete)
    let late = engine.ingest([event(.newDestination,2)],at:now+2,coverage:.complete)
    XCTAssertEqual(late.findings.map(\.rule),[.newDestination])
  }

  func testWindowIncludesBoundaryAndConsumesMatchesOnce() {
    var engine = AIBehavior()
    _ = engine.ingest([event(.securityProduct)],at:now,coverage:.complete)
    _ = engine.ingest([event(.securityHardware,30)],at:now+30,coverage:.complete)
    let hit = engine.ingest([event(.deviceIdentifier,60)],at:now+60,coverage:.complete)
    XCTAssertEqual(hit.observed,1)
    XCTAssertEqual(hit.findings.first?.rule,.deviceSurvey)
    XCTAssertEqual(hit.findings.first?.count,3)
    XCTAssertTrue(engine.ingest([],at:now+61,coverage:.complete).findings.isEmpty)
    let next = engine.ingest([event(.securityProduct,62)],at:now+62,coverage:.complete)
    XCTAssertEqual(next.findings.map(\.rule),[.deviceQuery])
  }

  func testOnlyOrderedObservedReadsCorrelateWithNewDestination() {
    let report = first([event(.browserRead,-3,count:4),event(.newDestination)])
    XCTAssertEqual(report.findings.first?.rule,.sensitiveEgress)
    XCTAssertEqual(report.findings.first?.signals,[.browserRead,.newDestination])
    XCTAssertEqual(report.findings.first?.confidence,.correlated)
    XCTAssertEqual(report.findings.first?.count,5)
    XCTAssertEqual(report.observed,5)
    for sequence in [[event(.newDestination,-2),event(.browserRead)],
                     [event(.browserRead),event(.newDestination,-2)],
                     [event(.browserRead),event(.newDestination,0,Tree(pid:9,birth:8))]] {
      XCTAssertTrue(first(sequence).findings.allSatisfy { $0.confidence == .observed })
    }
  }

  func testCoverageBreakAndExpiryNeverBridgeEvidence() {
    for coverage in [AIBehavior.Coverage.partial,.unavailable] {
      var engine = AIBehavior()
      _ = engine.ingest([event(.deviceIdentifier)],at:now,coverage:.complete)
      _ = engine.ingest([],at:now+1,coverage:coverage)
      let result = engine.ingest([event(.securityHardware,2),event(.securityProduct,3)],at:now+3,coverage:.complete)
      XCTAssertFalse(result.findings.contains { $0.rule == .deviceSurvey })
    }
    let events = [event(.deviceIdentifier),event(.securityHardware),event(.securityProduct)]
    XCTAssertEqual(first(events,coverage:.partial).findings.first?.rule,.deviceSurvey)
    let blind = first(events,coverage:.unavailable)
    XCTAssertEqual(blind.coverage,.unavailable)
    XCTAssertEqual(blind.dropped,3)
    XCTAssertTrue(blind.findings.isEmpty)
    var engine = AIBehavior()
    _ = engine.ingest([event(.sshRead)],at:now,coverage:.complete)
    let gap = engine.ingest([event(.newDestination,61)],at:now+61,coverage:.complete)
    XCTAssertEqual(gap.coverage,.partial)
    XCTAssertEqual(gap.findings.map(\.rule),[.newDestination])
    XCTAssertEqual(engine.ingest([],at:now,coverage:.complete).coverage,.partial)
  }

  func testPollingDoesNotRenewAQueryOrRead() {
    var engine = AIBehavior()
    _ = engine.ingest([event(.deviceIdentifier),event(.browserRead)],at:now,coverage:.complete)
    _ = engine.ingest([event(.securityHardware,45)],at:now+45,coverage:.complete)
    let report = engine.ingest([event(.securityProduct,61),event(.newDestination,61)],
                               at:now+61,coverage:.complete)
    XCTAssertEqual(report.coverage,.complete)
    XCTAssertEqual(report.observed,2)
    XCTAssertTrue(report.findings.allSatisfy { $0.severity == .low })
  }

  func testBadTimesCountsAndOverflowAreVisible() {
    let report = first([event(.monitorTamper,-61,count:2),event(.sshRead,1),event(.mcpChange,count:0)])
    XCTAssertEqual(report.dropped,4)
    XCTAssertEqual(report.coverage,.partial)
    XCTAssertTrue(report.findings.isEmpty)
    let saturated = first([event(.sshRead,count:Int.max),event(.sshRead)])
    XCTAssertEqual(saturated.observed,Int.max)
    XCTAssertEqual(saturated.findings.first?.count,Int.max)
    XCTAssertTrue(saturated.truncated)
    XCTAssertEqual(saturated.coverage,.partial)
  }

  func testBoundedTrailsKeepDirectCountsAndCriticalResult() {
    let n = AIBehavior.treeLimit * 3
    let many = (1...n).map { event(.deviceIdentifier,0,Tree(pid:$0,birth:5),count:7) }
    let report = first(many + [event(.monitorTamper)])
    XCTAssertEqual(report.findings.count,2)
    XCTAssertEqual(report.findings.first?.rule,.monitorTamper)
    XCTAssertEqual(report.observed,n * 7 + 1)
    XCTAssertEqual(report.dropped,0)
    XCTAssertEqual(report.coverage,.partial)
    XCTAssertTrue(report.truncated)
  }
}
