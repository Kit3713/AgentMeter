import Foundation
import XCTest
@testable import AgentMeterEngine

final class FeedCatalogTests: IndexFixture {
  func testBothHostsDiscoverOneFeedAndRetainOfflineHistoryWithoutSavingAccounts() throws {
    try isolated { root in
      let storage = support
      let folder = root.appendingPathComponent(".agentmeter/feeds/Priority")
      try fm.createDirectory(at:folder, withIntermediateDirectories:true)
      let file = folder.appendingPathComponent("results.jsonl")
      let stamp = ISO8601DateFormatter().string(from:dateAt(now-10))
      let data = Data("{\"id\":\"feed-1\",\"model\":\"example\",\"timestamp\":\"\(stamp)\",\"input\":10,\"cached\":3,\"output\":2}\n".utf8)
      try data.write(to:file)
      func native(_ skip:Bool = false) -> EngineContext {
        EngineContext(discoveringFeedsIn:root,support:storage,configured:Source.defaults,skipUsageArchive:skip)
      }
      func desktop() throws -> EngineContext {
        try EngineContext(desktop:["home":root.path, "storage":storage.path, "accounts":[]])
      }
      let live = native()
      XCTAssertEqual(live.sources.count,6)
      XCTAssertTrue(live.sources[5].automaticFeed)
      XCTAssertEqual(live.labels.last,"API / Priority")
      XCTAssertEqual(try desktop().sources,live.sources)
      try EngineContext.$active.withValue(live) {
        XCTAssertEqual(try UsageIndex.update(now:now,budgetMS:0).events,1)
        XCTAssertEqual(try facts(Archive()).first?.counts.total,15)
        #if os(macOS) || os(Linux)
        _ = try ProfileSettings.edit(["link","CC","1234567890abcdef"])
        let user = Source.load()
        XCTAssertEqual(user.count,5)
        XCTAssertEqual(user[1].fleetID,"1234567890abcdef")
        XCTAssertFalse(user.contains(where:\.automaticFeed))
        #endif
      }
      try fm.removeItem(at:folder)
      XCTAssertEqual(native(true).sources,Source.defaults)
      for client in [native(),try desktop()] {
        XCTAssertEqual(client.keys,live.keys)
        try EngineContext.$active.withValue(client) {
          let result = try UsageIndex.update(now:now,budgetMS:0)
          XCTAssertEqual(result.bytes,0)
          XCTAssertEqual(result.offline,1)
          XCTAssertEqual(try facts(Archive()).first?.counts.total,15)
        }
      }
    }
  }

  func testManualProfilesIncludingDisabledAndNestedSourcesTakePrecedence() throws {
    try isolated { root in
      let feeds = root.appendingPathComponent(".agentmeter/feeds")
      let folder = feeds.appendingPathComponent("Example")
      let nested = folder.appendingPathComponent("Configured")
      try fm.createDirectory(at:nested,withIntermediateDirectories:true)
      try fm.createDirectory(at:feeds.appendingPathComponent(".Hidden"),withIntermediateDirectories:true)
      for path in [feeds,folder,nested] {
        for enabled in [true,false] {
          let manual = Source(label:"My feed",key:"PA12",kind:5,path:path.path,enabled:enabled)
          let list = Source.defaults + [manual]
          let context = EngineContext(discoveringFeedsIn:root,support:support,configured:list)
          XCTAssertEqual(context.sources,list)
        }
      }
      #if !os(Windows)
      let other = root.appendingPathComponent("Elsewhere")
      try fm.createDirectory(at:other,withIntermediateDirectories:true)
      try fm.createSymbolicLink(at:feeds.appendingPathComponent("Redirect"),withDestinationURL:other)
      let normal = EngineContext(discoveringFeedsIn:root,support:support,configured:Source.defaults)
      XCTAssertEqual(normal.labels,Source.defaults.map(\.label)+["API / Example"])
      try fm.moveItem(at:feeds,to:other.appendingPathComponent("Original"))
      try fm.createSymbolicLink(at:feeds,withDestinationURL:other)
      let redirected = EngineContext(discoveringFeedsIn:root,support:support,configured:Source.defaults)
      XCTAssertEqual(redirected.sources,Source.defaults)
      #endif
    }
  }
}
