import Foundation
import XCTest
@testable import AgentMeterEngine

final class TokenCounterTests: XCTestCase {
  private let now = epoch()

  private func isolated(_ body: (URL) throws -> Void) throws {
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory:true)
    let nested = root.appendingPathComponent(".codex/sessions/account/sessions")
    let local = root.appendingPathComponent("runtime")
    let custom = root.appendingPathComponent("runtime/excluded")
    let profiles = Source.defaults + [
      Source(label:"Secret label", key:"P01", kind:0, path:nested.path, enabled:true),
      Source(label:"Local AI", key:"P02", kind:6, path:local.path, enabled:true),
      Source(label:"Other", key:"P03", kind:5, path:custom.path, enabled:true)
    ]
    for dir in [nested,custom] { try fm.createDirectory(at:dir,withIntermediateDirectories:true) }
    defer { try? fm.removeItem(at:root) }
    let context = EngineContext(home:root,support:root.appendingPathComponent("storage"),sources:profiles)
    try EngineContext.$active.withValue(context) { try body(root) }
  }

  private func line(_ object:ObjectMap) throws -> Data {
    try JSONSerialization.data(withJSONObject:object) + Data([10])
  }

  private func codex(_ id:String, at timestamp:Int? = nil) throws -> Data {
    try line(["type":"token_usage_record","timestamp":ISO8601DateFormatter().string(from:dateAt(timestamp ?? now)),
              "payload":["response_id":id,"model":"private-model","usage":[
                "input_tokens":20,"cached_input_tokens":7,"output_tokens":3]] as ObjectMap])
  }

  private func append(_ data:Data, to file:URL) throws {
    let handle = try FileHandle(forWritingTo:file)
    defer { try? handle.close() }
    _ = try handle.seekToEnd()
    try handle.write(contentsOf:data)
  }

  func testNestedAndExcludedProfilesMatchIndexOwnershipWithoutWriting() throws {
    try isolated { root in
      let first = sources[0].url.appendingPathComponent("first.jsonl")
      let second = sources[5].url.appendingPathComponent("second.jsonl")
      let record = try codex("same")
      try (record + record).write(to:first)
      try record.write(to:second)
      try codex("hidden").write(to:sources[0].url.appendingPathComponent(".hidden.jsonl"))
      #if os(macOS) || os(Linux)
      let outside = root.appendingPathComponent("outside.jsonl")
      try codex("link").write(to:outside)
      try fm.createSymbolicLink(at:sources[0].url.appendingPathComponent("link.jsonl"),withDestinationURL:outside)
      #endif
      let local = try line(["timestamp":ISO8601DateFormatter().string(from:dateAt(now)),
                            "id":"local","model":"private-model","input":12,"cached":1,"output":3])
      try local.write(to:sources[6].url.appendingPathComponent("local.jsonl"))
      try local.write(to:sources[7].url.appendingPathComponent("custom.jsonl"))
      try fm.createDirectory(at:sources[4].url,withIntermediateDirectories:true)
      let grok = try line(["timestamp":now,"params":["update":["sessionUpdate":"turn_completed",
                                 "usage":["inputTokens":7,"cachedReadTokens":3,"outputTokens":2]]]])
      try grok.write(to:sources[4].url.appendingPathComponent("updates.jsonl"))
      try grok.write(to:sources[4].url.appendingPathComponent("excluded.jsonl"))

      let counter = TokenCounter()
      let totals = counter.update(now)
      XCTAssertFalse(counter.partial)
      XCTAssertEqual(counter.progress.files,4)
      XCTAssertEqual(counter.progress.bytes,3*record.count + local.count + grok.count)
      XCTAssertEqual(totals.map(\.provider),["Codex","Grok","Local AI"])
      XCTAssertEqual(totals.first,TokenTotal(provider:"Codex",input:26,cached:14,output:6))
      XCTAssertEqual(counter.meter.today[0].total,23)
      XCTAssertEqual(counter.meter.today[5].total,23)
      XCTAssertEqual(counter.meter.today[7].total,0)
      XCTAssertEqual(counter.update(now),totals)
      XCTAssertEqual(counter.progress.bytes,0)
      XCTAssertFalse(fm.fileExists(atPath:support.path))

      // A detail request includes enabled API usage in its meter. The
      // legacy token-only payload and persistent archive are unchanged.
      let detailed = TokenCounter(includeDetailedSources:true)
      XCTAssertEqual(detailed.update(now),totals)
      XCTAssertEqual(detailed.meter.today[7].total,16)
      XCTAssertEqual(detailed.update(now),totals)
      XCTAssertEqual(detailed.progress.bytes,0)
      XCTAssertFalse(fm.fileExists(atPath:support.path))

      // An ephemeral report leaves all cursor positions to the real writer.
      let result = try UsageIndex.update(now:now,budgetMS:0)
      XCTAssertEqual(result.events,5)
      let db = try Archive(resolveSessions:false)
      let cursors = try db.positions()
      let next = try codex("next")
      try append(next,to:second)
      try IndexLease.withWriter(Archive.file) {
        XCTAssertEqual(counter.update(now).first?.output,9)
        XCTAssertEqual(counter.progress.bytes,next.count)
        XCTAssertEqual(try db.positions(),cursors)
      }
      let delta = try UsageIndex.update(now:now,budgetMS:0)
      XCTAssertEqual(delta.bytes,next.count)
      XCTAssertEqual(delta.events,1)
    }
  }

  func testShortBudgetsResumeTheCurrentChunkAndDirectory() throws {
    try isolated { _ in
      let path = sources[5].url
      let filler = Data((String(repeating:" ",count:131071)+"\n").utf8)
      var data = try codex("first")
      for _ in 0..<36 { data.append(filler) }
      data += try codex("last")
      try data.write(to:path.appendingPathComponent("large.jsonl"))
      let extra = try codex("other")
      try extra.write(to:path.appendingPathComponent("small.jsonl"))
      let counter = TokenCounter([5:path])
      _ = counter.update(now,budget:0.000000000001)
      XCTAssertTrue(counter.partial)
      XCTAssertTrue(counter.progress.exhausted)
      var steps = 1
      while counter.progress.exhausted && steps < 10 {
        _ = counter.update(now,budget:0.000000000001)
        steps += 1
      }
      XCTAssertFalse(counter.partial)
      XCTAssertEqual(counter.progress.files,2)
      XCTAssertEqual(counter.progress.bytes,data.count+extra.count)
      XCTAssertEqual(counter.meter.today[5].total,69)
      XCTAssertEqual(counter.update(now).first?.output,9)
      XCTAssertEqual(counter.progress.bytes,0)
      XCTAssertFalse(fm.fileExists(atPath:support.path))
    }
  }

  func testIncompleteRotationOfflineAndDayRollover() throws {
    try isolated { _ in
      let folder = sources[5].url
      let file = folder.appendingPathComponent("live.jsonl")
      let counter = TokenCounter([5:folder])
      let a = try codex("a"), b = try codex("b")
      try (a+b.dropLast()).write(to:file)
      XCTAssertEqual(counter.update(now).first?.output,3)
      XCTAssertTrue(counter.partial)
      XCTAssertEqual(counter.progress.unfinished,1)
      XCTAssertEqual(counter.update(now).first?.output,3)
      XCTAssertEqual(counter.progress.bytes,0)
      try append(Data([10]),to:file)
      XCTAssertEqual(counter.update(now).first?.output,6)
      XCTAssertFalse(counter.partial)
      XCTAssertEqual(counter.progress.bytes,b.count)
      try codex("c").write(to:file,options:.atomic)
      XCTAssertEqual(counter.update(now).first?.output,9)
      let away = folder.deletingLastPathComponent().appendingPathComponent("offline")
      try fm.moveItem(at:folder,to:away)
      XCTAssertEqual(counter.update(now).first?.output,9)
      XCTAssertTrue(counter.partial)
      XCTAssertEqual(counter.progress.offline,1)
      try fm.moveItem(at:away,to:folder)
      let tomorrow = midnight(now,1)+1
      XCTAssertTrue(counter.update(tomorrow).isEmpty)
      XCTAssertFalse(counter.partial)
      XCTAssertEqual(counter.since,midnight(tomorrow))
      try append(codex("d",at:tomorrow),to:file)
      try fm.setAttributes([.modificationDate:dateAt(tomorrow)],ofItemAtPath:file.path)
      XCTAssertEqual(counter.update(tomorrow).first?.output,3)
      XCTAssertFalse(fm.fileExists(atPath:support.path))
    }
  }

  func testHeadlessReportAndAggregatorPhoneProjectionAreLocalAndPrivate() throws {
    try isolated { root in
      let file = sources[5].url.appendingPathComponent("private-session.jsonl")
      try codex("private-response").write(to:file)
      let load = Load(t:now,seconds:2,cores:4,physical:16384,systemCPU:5,swap:nil,thermal:"Unknown",
                      direct:nil,children:nil,other:nil,visible:1,sampled:1)
      let impact = Impact(load:load,rows:[],notes:[])
      let counter = TokenCounter()
      var report = MachineReport(name:"synthetic",platform:"Linux",sample:impact)
      report.tokens = counter.update(now,budget:5)
      report.tokensSince = counter.since
      report.tokensPartial = counter.partial
      report.enrich(impact,meter:counter.meter)
      report.capture(impact,counter.meter,false)
      XCTAssertTrue(report.valid)
      XCTAssertEqual(report.readings?["usage"]?.first?.values["total"],23)
      let summary = Aggregator.phone([report],now:now)
      let object = try XCTUnwrap(JSONSerialization.jsonObject(with:summary) as? ObjectMap)
      let device = try XCTUnwrap((object["machines"] as? [ObjectMap])?.first)
      // A report can carry both legacy tokens and enriched rows. Count usage once.
      XCTAssertEqual(device["tokensToday"] as? Int,23)
      let payload = String(decoding:try JSONEncoder().encode(report)+summary,as:UTF8.self)
      for field in ["private-", "Secret label", root.path] { XCTAssertFalse(payload.contains(field)) }
      XCTAssertFalse(fm.fileExists(atPath:support.path))
    }
  }
}
