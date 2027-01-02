import AgentMeterCore
import Foundation
import XCTest

final class WidgetPresentationTests:XCTestCase {
  /// Independent quadrant oracle. An even-sized canvas has no pixels on
  /// either axis. The first quadrant clocks from north to east.
  private func icon(_ provider:Int,_ percent:Double,style:Int = 0,dark:Int = 1,edge:Int = 24) -> [UInt8] {
    var bytes = [UInt8](repeating:0,count:edge*edge*4)
    let result = bytes.withUnsafeMutableBufferPointer {
      am_quota_mark($0.baseAddress,Int32(edge),Int32(provider),percent,Int32(style),Int32(dark))
    }
    XCTAssertEqual(result,1)
    return bytes
  }
  func testDepletionAndCoverageMasks() {
    for size in [12,18,24,48] {
      for provider in 0...4 {
        for dark in 0...1 {
          let full = icon(provider,100,dark:dark,edge:size)
          let empty = icon(provider,0,dark:dark,edge:size)
          let unknown = icon(provider,-1,dark:dark,edge:size)
          let stale = icon(provider,-2,dark:dark,edge:size)
          XCTAssertNotEqual(full,empty)
          XCTAssertNotEqual(empty,unknown)
          XCTAssertNotEqual(unknown,stale)
          XCTAssertNotEqual(empty,stale)
          let split = size/2
          for consumed in 1...3 {
            let actual = icon(provider,Double(100-25*consumed),dark:dark,edge:size)
            var expected = full
            for y in 0..<size {
              for x in 0..<size {
                let offset = 4*(y*size+x)
                let quadrant = x >= split ? (y < split ? 1:2) : (y < split ? 4:3)
                if quadrant <= consumed {
                  for channel in 0...3 { expected[offset+channel] = empty[offset+channel] }
                }
                if consumed == 1 {
                  XCTAssertEqual(empty[offset],empty[offset+1])
                  XCTAssertEqual(empty[offset+1],empty[offset+2])
                  XCTAssertEqual(full[offset+3],empty[offset+3])
                }
              }
            }
            XCTAssertTrue(actual == expected,"\(size) px · provider \(provider) · group \(consumed) · dark \(dark)")
          }
        }
      }
    }
  }
  func testSplitProviderAndStyles() {
    for style in 0...5 {
      for balance in [0.0,15.5,50,83.6,100] {
        let a = icon(2,balance,style:style), c = icon(1,balance,style:style)
        let split = icon(3,balance,style:style)
        var expected = a
        for i in 0..<split.count where i/4%24 >= 12 { expected[i] = c[i] }
        XCTAssertTrue(split == expected)
      }
    }
    var byte:UInt8 = 37
    for invalid in [Double.nan,Double.infinity,-3.0,100.1] {
      XCTAssertEqual(am_quota_mark(&byte,24,2,invalid,1,0),0)
    }
    XCTAssertEqual(byte,37)
    XCTAssertEqual(am_quota_mark(nil,24,1,0,0,0),0)
  }
  func testWaitingNeedsAConfirmedTransitionAndCanRemind() {
    var gate = AMGlanceWait()
    func signal(_ count:Int32,at time:Int64,_ remind:Bool = true) -> Bool {
      am_glance_wait_update(&gate,count,time,time+91,remind)
    }
    let t:Int64 = 1_820_000_000
    XCTAssertFalse(signal(2,at:t))
    XCTAssertFalse(signal(0,at:t+1))
    XCTAssertFalse(signal(1,at:t+92)) // Exact expiry cannot establish a transition.
    XCTAssertFalse(signal(0,at:t+93))
    XCTAssertTrue(signal(1,at:t+94))
    XCTAssertFalse(signal(2,at:t+95))
    for offset in 1..<30 { XCTAssertFalse(signal(1,at:t+94+60*Int64(offset))) }
    XCTAssertFalse(signal(1,at:t+1894,false))
    XCTAssertTrue(signal(1,at:t+1895))
    XCTAssertFalse(signal(0,at:t+1896))
    XCTAssertFalse(signal(1,at:t+1897))
    am_glance_wait_pause(&gate)
    XCTAssertFalse(signal(1,at:t+1900))
    XCTAssertFalse(signal(-1,at:t+1910))
    XCTAssertFalse(signal(2,at:t+1920))
  }
  func testAttentionRequiresSustainedObservedActivity() {
    var gate = AMGlanceActivity()
    func observe(_ second:Int64,_ busy:Int32,waiting:Int32 = 0,age:Int64 = 0) -> Bool {
      let at = 1_800_000_000+second
      return am_glance_activity_observe(&gate,at,at+91,at+age,busy,waiting)
    }
    XCTAssertFalse(observe(0,0))
    XCTAssertFalse(observe(15,1))
    XCTAssertFalse(observe(45,1))
    XCTAssertFalse(observe(60,0))
    XCTAssertFalse(observe(90,0))
    XCTAssertFalse(observe(110,3))
    XCTAssertFalse(observe(170,2))
    XCTAssertFalse(observe(180,0))
    XCTAssertFalse(observe(180,0,age:20))
    XCTAssertTrue(observe(201,0))
    XCTAssertFalse(observe(230,0))
    XCTAssertFalse(observe(245,1))
    XCTAssertFalse(observe(310,1))
    XCTAssertFalse(observe(320,0,waiting:1))
    XCTAssertFalse(observe(341,0))
    XCTAssertFalse(observe(367,0))
    XCTAssertFalse(observe(400,1))
    XCTAssertFalse(observe(460,2))
    XCTAssertFalse(observe(500,0,age:95))
    XCTAssertFalse(observe(610,0))
    XCTAssertFalse(observe(625,0))
  }
}
