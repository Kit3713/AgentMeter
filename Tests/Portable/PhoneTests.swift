import Foundation
import XCTest
@testable import AgentMeterEngine

final class PhoneTests: XCTestCase {
  private let now = 1_800_000_000
  private func meter() throws -> Meter {
    let empty = sources.map { _ in ["fresh":0,"cached":0,"output":0] }
    let json: [String:Any] = ["updated":now-5,"today":empty,"week":empty,"recent":[],"perMinute":0,"projectedHour":0,
      "limits":[],"exhaust":[:],"days":[:],"models":[:],"problems":[]]
    var m = try JSONDecoder().decode(Meter.self,from:JSONSerialization.data(withJSONObject:json))
    m.recent = [Agent(id:"CC-abc",provider:1,model:"example",last:now-9,running:true)]
    if let local = sources.firstIndex(where:{ $0.kind == 6 }) {
      m.recent.append(Agent(id:"LO-x",provider:local,model:"example",last:now-9))
    }
    return m
  }
  private func document(titles: Bool, savings: Savings? = nil) throws -> [String:Any] {
    PhoneFeed.document(try meter(),impact:nil,savings:savings,machines:[],names:["CC-abc":"Private project"],titles:titles,now:now)
  }
  func testNewDayAndChangedAccountCannotInheritPreviousMeasurements() throws {
    var snapshot = try meter()
    snapshot.limits = [Sample(provider:0,minutes:300,used:18,reset:now+900,time:now-5)]
    func doc(_ value:Meter,_ t:Int) -> ObjectMap {
      PhoneFeed.document(value,impact:nil,savings:nil,machines:[],names:[:],titles:false,now:t)
    }
    XCTAssertEqual((doc(snapshot,now)["limits"] as? [ObjectMap])?.count,1)
    snapshot.quotaTrace = ["0-300":try JSONDecoder().decode(QuotaPace.Trace.self,
      from:Data(#"{"binding":"different","points":[]}"#.utf8))]
    XCTAssertEqual((doc(snapshot,now)["limits"] as? [ObjectMap])?.count,0)
    let cut = midnight(now)
    snapshot.updated = cut-1
    XCTAssertNil((doc(snapshot,cut+1)["mac"] as? ObjectMap)?["tokensToday"])
  }
  func testTitlesNeedPermission() throws {
    let hidden = try document(titles:false), shown = try document(titles:true)
    XCTAssertFalse(String(decoding:try JSONSerialization.data(withJSONObject:hidden),as:UTF8.self).contains("Private"))
    let agents = (shown["mac"] as? [String:Any])?["agents"] as? [[String:Any]]
    XCTAssertEqual(agents?.count,1)
    XCTAssertEqual(agents?.first?["title"] as? String,"Private project")
    XCTAssertEqual(agents?.first?["busy"] as? Bool,true)
  }
  func testSavings() throws {
    XCTAssertNil(try document(titles:false,savings:Savings())["savings"])
    var s = Savings()
    s.first = now
    for i in s.periods.indices { s.periods[i].counts = Counts(fresh:1_000_000*(i+1),cached:0,output:0) }
    let out = try XCTUnwrap(document(titles:false,savings:s)["savings"] as? [String:Any])
    XCTAssertEqual(out["periods"] as? [String],["Today","7 days","All"])
    XCTAssertEqual(out["tokens"] as? [Int],[1_000_000,2_000_000,3_000_000])
    let all = try XCTUnwrap(out["rows"] as? [[String:Any]]).compactMap { ($0["usd"] as? [Double])?.last }
    XCTAssertEqual(all,all.sorted(by:>))
    XCTAssertEqual(all.count,ClaudePrice.list.count)
  }
  func testConnection() throws {
    for bad in ["","-oProxyCommand=x","a b","a;b","$(x)","user@host","a\n"] {
      XCTAssertNil(PhoneLink(host:bad).arguments,bad)
      XCTAssertThrowsError(try PhoneLink(host:bad).save())
    }
    let args = try XCTUnwrap(PhoneLink(host:"lab").arguments)
    XCTAssertEqual(Array(args.suffix(3)),["--","lab",PhoneLink.command])
    XCTAssertTrue(args.contains("-oStrictHostKeyChecking=yes") && args.contains("-oBatchMode=yes"))
    let file = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at:file) }
    XCTAssertNil(PhoneLink.load(file))
    try Data(#"{"host":"-bad","titles":true}"#.utf8).write(to:file)
    XCTAssertNil(PhoneLink.load(file))
    try JSONEncoder().encode(PhoneLink(host:"lab",titles:true)).write(to:file)
    XCTAssertEqual(PhoneLink.load(file),PhoneLink(host:"lab",titles:true))
    try PhoneLink.remove(file)
    XCTAssertNil(PhoneLink.load(file))
  }
}
