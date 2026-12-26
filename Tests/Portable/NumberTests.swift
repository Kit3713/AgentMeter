import Foundation
import XCTest
@testable import AgentMeterEngine

final class NumberTests: XCTestCase {
  func testJSONBooleansDoNotMasqueradeAsCounts() throws {
    let values = try XCTUnwrap(JSONSerialization.jsonObject(with:Data("[true,false,0,1,1.25,42]".utf8)) as? [NSNumber])
    XCTAssertEqual(values.map(isBoolean), [true,true,false,false,false,false])
    XCTAssertEqual(number(["x":true],"x"),0)
    XCTAssertEqual(number(["x":1],"x"),1)
  }
}
