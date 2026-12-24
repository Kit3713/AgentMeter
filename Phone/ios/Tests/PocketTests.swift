import XCTest

final class PocketTests: XCTestCase {
  private func sample() throws -> Data {
    try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "sample", withExtension: "json")))
  }
  func testSample() throws {
    let f = try XCTUnwrap(Feed.parse(sample()))
    XCTAssertEqual(f.busy.count, 2)
    XCTAssertEqual(f.fastest, 19.1)
    XCTAssertEqual(f.lowest(f.now)?.name, "Claude Code")
    XCTAssertFalse(f.macIsOld(f.now)); XCTAssertTrue(f.macIsOld(f.now + 200))
    XCTAssertEqual(f.lowest(1_800_150_000)?.window.left, 90, "a window that started again is not counted")
  }
  func testMissingNullAndUnknown() {
    for s in [#"{"v":1,"now":5}"#, #"{"v":1,"now":5,"mac":null,"limits":null,"models":null,"new":[1]}"#,
              #"{"v":1,"now":5,"mac":{},"limits":[{}],"models":[{}],"machines":[{}],"savings":{"tokens":[null],"rows":[{"usd":[null]}]}}"#] {
      XCTAssertNotNil(Feed.parse(Data(s.utf8)), s)
    }
    for s in ["", "[]", "<html>", #"{"v":1}"#, #"{"v":1,"now":"#] { XCTAssertNil(Feed.parse(Data(s.utf8)), s) }
    XCTAssertNil(Feed.parse(Data(count: 1_000_001)))
    XCTAssertTrue(Feed.parse(Data(#"{"v":1,"now":5}"#.utf8))!.macIsOld(5))
  }
  func testFormat() {
    XCTAssertEqual(Format.tokens(42_500_000), "42.5M"); XCTAssertEqual(Format.tokens(145_000_000), "145M")
    XCTAssertEqual(Format.tokens(999), "999"); XCTAssertEqual(Format.tokens(nil), "—"); XCTAssertEqual(Format.tokens(.nan), "—")
    XCTAssertEqual(Format.bytes(24_300_000_000), "24.3 GB"); XCTAssertEqual(Format.bytes(320_000_000), "320 MB")
    XCTAssertEqual(Format.money(12.34), "$12.34"); XCTAssertEqual(Format.money(2345.60), "$2,346")
    XCTAssertEqual(Format.span(12), "12s"); XCTAssertEqual(Format.span(-4), "0s"); XCTAssertEqual(Format.span(90_000), "1d 1h")
    XCTAssertEqual(Format.span(.infinity), "—")
  }
  func testAddress() {
    let want = "https://monitor.example.ts.net/feed.json"
    for s in ["monitor.example.ts.net", " https://monitor.example.ts.net/ ", want, "HTTPS://monitor.example.ts.net?x=1#y"] {
      XCTAssertEqual(Format.address(s)?.absoluteString, want, s)
    }
    for s in ["", "http://a.b", "ftp://a.b", "https://me:pw@a.b", "me@a.b", "a b", "https://", "file:///etc"] { XCTAssertNil(Format.address(s), s) }
  }
}
