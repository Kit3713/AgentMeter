import Foundation
import XCTest
@testable import AgentMeterEngine

/// The responses, IDs, helper links and databases below are synthetic.
/// None of these checks needs an installed provider or a running model.
final class ProviderNormalizationTests:IndexFixture {
  private func line(_ row:ObjectMap) throws -> Data {
    try JSONSerialization.data(withJSONObject:row) + Data([10])
  }

  private func record(_ source:Int,_ name:String,_ data:Data) throws {
    let file = sources[source].url.appendingPathComponent(name)
    try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
    try data.write(to:file)
    try fm.setAttributes([.modificationDate:dateAt(now)],ofItemAtPath:file.path)
  }

  func testGeminiConservesPromptToolResultsThoughtsAndCandidatesOnReplay() throws {
    try isolated { _ in
      let usage = ["promptTokenCount":40,"cachedContentTokenCount":4,"candidatesTokenCount":8,
                   "thoughtsTokenCount":2,"toolUsePromptTokenCount":9,"totalTokenCount":59]
      let first:ObjectMap = ["functionCall":["id":"one","args":["private":"do-not-export"]]]
      let second:ObjectMap = ["functionCall":["id":"two"]]
      let result:ObjectMap = ["functionResponse":["id":"one"]]
      let candidates:[ObjectMap] = [["content":["parts":[first,result]]],["content":["parts":[second]]]]
      let data = try line(["responseId":"response","modelVersion":"gemini-test","created":now,
                           "usageMetadata":usage,"candidates":candidates])
      try record(5,"gemini.jsonl",data+data)
      let counter = TokenCounter([5:sources[5].url])
      let headless = try XCTUnwrap(counter.update(now).first)
      XCTAssertEqual([headless.input,headless.cached,headless.output],[45,4,10])
      XCTAssertEqual(counter.meter.totalToday,59)
      XCTAssertEqual(try UsageIndex.update(now:now,budgetMS:0).events,1)
      XCTAssertEqual(try UsageIndex.update(now:now,budgetMS:0).events,0)
      let archived = try facts(Archive())
      XCTAssertEqual(archived.count,1)
      let counts = try XCTUnwrap(archived.first?.counts)
      XCTAssertEqual([counts.fresh,counts.cached,counts.output,counts.total],[45,4,10,59])
      XCTAssertEqual(counts.reasoning,2)
      XCTAssertEqual(counts.telemetry?["tool-prompt-included"],1)
      let report = try EngineRouter.query(["query","--by","model","--details","--json"],now:now)
      let overall = try XCTUnwrap(report["overall"] as? ObjectMap)
      XCTAssertEqual(overall["tool-prompt"] as? Int,9)
      XCTAssertEqual(overall["tool-calls"] as? Int,2)
      XCTAssertEqual(overall["total"] as? Int,59)
      XCTAssertEqual(overall["cachePct"] as? Double,8.16)
      XCTAssertFalse(String(decoding:try JSONEncoder().encode(archived),as:UTF8.self).contains("do-not-export"))
    }
  }

  /// Choose the normalized token tuple first. Encode it four different
  /// ways and require the same result including zero and saturated subsets.
  func testSmallDomainConservationAcrossFourProviderFormats() throws {
    try isolated { _ in
      let history = History()
      history.tick(now)
      let reader = LogReader(history)
      var tuples = 0
      func check(_ fresh:Int,_ read:Int,_ output:Int,_ additional:Int,_ thinking:Int) {
        let ordinary = fresh-additional, total = fresh+read+output
        let openAI:ObjectMap = ["input_tokens":fresh+read,"output_tokens":output,
          "input_tokens_details":["cached_tokens":read,"cache_write_tokens":additional],
          "output_tokens_details":["reasoning_tokens":thinking]]
        let claude = ["input_tokens":ordinary,"cache_creation_input_tokens":additional,
                      "cache_read_input_tokens":read,"output_tokens":output]
        let bedrock = ["inputTokens":ordinary,"outputTokens":output,"totalTokens":total,
                       "cacheReadInputTokens":read,"cacheWriteInputTokens":additional]
        let gemini = ["promptTokenCount":ordinary+read,"cachedContentTokenCount":read,
                      "toolUsePromptTokenCount":additional,"candidatesTokenCount":output-thinking,
                      "thoughtsTokenCount":thinking,"totalTokenCount":total]
        let schemas:[ObjectMap] = [["usage":openAI],["usage":claude],["usage":bedrock],["usageMetadata":gemini]]
        for (schema,var record) in schemas.enumerated() {
          let id = "\(tuples)-\(schema)"
          record["id"] = id
          record["created"] = now
          record["model"] = "example"
          reader.local(record,5)
          guard let last = history.pending.last,last.0 == id else { return XCTFail("Dropped tuple \(id)") }
          let c = last.1.counts
          XCTAssertEqual([c.fresh,c.cached,c.output,c.total],[fresh,read,output,total],id)
          XCTAssertTrue(c.cacheObserved,id)
          XCTAssertEqual(c.write,schema == 3 ? nil:additional,id)
          XCTAssertEqual(c.reasoning,schema == 0 || schema == 3 ? thinking:nil,id)
        }
        tuples += 1
      }
      for fresh in 0...3 {
        for read in 0...2 {
          for output in 1...3 {
            for additional in 0...fresh {
              for thinking in 0...output { check(fresh,read,output,additional,thinking) }
            }
          }
        }
      }
      XCTAssertEqual(tuples,270)
      XCTAssertEqual(history.pending.count,1_080)
    }
  }

  func testPromptOnlyGeminiNeedsAnIndependentZeroAndConsistentTotal() throws {
    try isolated { _ in
      let h = History()
      h.tick(now)
      let reader = LogReader(h)
      for (i,usage) in [["promptTokenCount":10],["promptTokenCount":10,"totalTokenCount":10],
                        ["promptTokenCount":10,"totalTokenCount":8,"candidatesTokenCount":2]].enumerated() {
        reader.local(["id":String(i),"created":now,"model":"gemini","usageMetadata":usage],5)
      }
      XCTAssertEqual(h.pending.map { $0.0 },["1"])
      XCTAssertEqual(h.pending.first?.1.counts.total,10)
      XCTAssertNil(h.pending.first?.1.counts.reasoning)
    }
  }

  func testResponsesTerminalEnvelopeNestedWritesAndAccountIsolation() throws {
    try isolated { root in
      let feed = Source(label:"Example",key:"P02",kind:5,path:root.appendingPathComponent("feed").path,enabled:true)
      let second = Source(label:"Extra",key:"P03",kind:0,path:root.appendingPathComponent("extra").path,enabled:true)
      let context = EngineContext(home:root,support:support,sources:sources+[feed,second])
      try EngineContext.$active.withValue(context) {
        let details:ObjectMap = ["cached_tokens":40,"cache_write_tokens":70,
          "cache_write_tokens_details":["ttl_30m_tokens":30,"ttl_12h_tokens":40]]
        let usage:ObjectMap = ["input_tokens":120,"output_tokens":10,"total_tokens":130,
          "input_tokens_details":details,"output_tokens_details":["reasoning_tokens":4]]
        let blocks = [["type":"function_call","call_id":"c"],["type":"function_call_output","call_id":"c"],
                      ["type":"web_search_call","id":"w"],["type":"message"]]
        let response:ObjectMap = ["id":"r","model":"example","usage":usage,"output":blocks,"created_at":now]
        let terminal = try line(["type":"response.completed","response":response,"id":"wrapper","session":"work"])
        let partial = try line(["type":"response.in_progress","id":"pending","usage":usage,"model":"example","created":now])
        try record(6,"api.jsonl",partial+terminal+terminal)
        let ts = ISO8601DateFormatter().string(from:dateAt(now))
        let payload:ObjectMap = ["response_id":"r","model":"example","usage":usage]
        let event = try line(["type":"token_usage_record","timestamp":ts,"payload":payload])
        for profile in [0,7] { try record(profile,"work.jsonl",event+event) }
        XCTAssertEqual(try UsageIndex.update(now:now,budgetMS:0).events,3)
        let rows = try facts(Archive())
        XCTAssertEqual(Set(rows.map(\.session)),["CX-work","P02-work","P03-work"])
        XCTAssertEqual(rows.first { $0.source == 6 }?.counts.telemetry?["tool-calls"],2)
        for row in rows {
          let c = row.counts
          XCTAssertEqual([c.fresh,c.cached,c.output,c.total],[80,40,10,130])
          XCTAssertEqual(c.write,70)
          XCTAssertEqual(c.reasoning,4)
          XCTAssertEqual(c.telemetry?["cache-30m"],30)
          XCTAssertEqual(c.telemetry?["cache-12h"],40)
        }
        let query = try EngineRouter.query(["query","--by","account","--details","--json"],now:now)
        XCTAssertEqual((query["overall"] as? ObjectMap)?["total"] as? Int,390)
        XCTAssertEqual((query["rows"] as? [ObjectMap])?.count,3)
      }
    }
  }

  func testMixedCacheCoverageCannotTurnMalformedInputIntoHits() throws {
    try isolated { _ in
      let h = History()
      h.tick(now)
      let reader = LogReader(h)
      for (i,reads) in [25,0].enumerated() {
        let payload:ObjectMap = ["response_id":String(i),"model":"gpt-4.1",
          "usage":["input_tokens":10,"cached_input_tokens":reads,"output_tokens":1]]
        let data = try line(["type":"token_usage_record","timestamp":ISO8601DateFormatter().string(from:dateAt(now)),
                             "payload":payload])
        reader.parse(data,"CX-test",false)
      }
      var v = Report.Values()
      for (_,f) in h.pending { v.add(f.counts) }
      XCTAssertEqual([v.counts.total,v.counts.fresh,v.counts.cached,v.cacheKnown],[22,20,0,1])
      XCTAssertEqual(v.cacheRate,0)
      XCTAssertTrue(v.cachePartial)
      XCTAssertEqual(h.pending.first?.1.counts.telemetry?["cache-observed"],0)
      XCTAssertEqual(h.pending.last?.1.counts.telemetry?["cache-observed"],1)
      XCTAssertEqual(h.pending.first?.1.cost.priced,0)
    }
  }

  func testConflictingWritesAndReasoningNeverExceedTheirBase() throws {
    try isolated { _ in
      let h = History()
      h.tick(now)
      let reader = LogReader(h)
      for (i,write) in [80,50].enumerated() {
        let details:ObjectMap = ["cached_tokens":30,"cache_write_tokens":write,
          "cache_write_tokens_details":["ttl_30m_tokens":25,"ttl_12h_tokens":2]]
        let usage:ObjectMap = ["input_tokens":100,"output_tokens":3,"input_tokens_details":details,
                               "output_tokens_details":["reasoning_tokens":4]]
        reader.local(["id":String(i),"model":"gpt-4.1","created":now,"usage":usage],5)
      }
      XCTAssertEqual(h.pending.map { $0.1.counts.total },[103,103])
      XCTAssertEqual(h.pending.map { $0.1.counts.write },[nil,50])
      for (_,fact) in h.pending {
        XCTAssertNil(fact.counts.reasoning)
        XCTAssertEqual(fact.counts.telemetry?["cache-write-invalid"],1)
        XCTAssertNil(fact.counts.telemetry?["cache-12h"])
      }
    }
  }

  func testCacheAliasesMustAgreeWithOneAnotherAndThePrompt() throws {
    try isolated { _ in
      let h = History()
      h.tick(now)
      let reader = LogReader(h)
      for (i,counters) in [(3,7),(4,6),(3,5)].enumerated() {
        let usage:ObjectMap = ["prompt_tokens":10,"completion_tokens":2,
          "prompt_tokens_details":["cached_tokens":3],"prompt_cache_hit_tokens":counters.0,
          "prompt_cache_miss_tokens":counters.1]
        reader.local(["id":String(i),"model":"deepseek-chat","created":now,"usage":usage],5)
      }
      let writes:ObjectMap = ["input_tokens":10,"output_tokens":2,"cache_write_input_tokens":5,
                              "input_tokens_details":["cache_write_tokens":4]]
      reader.local(["id":"writes","model":"gpt-6","created":now,"usage":writes],5)
      let events = h.pending.map { $0.1.counts }
      XCTAssertEqual(events.map(\.total),[12,12,12,12])
      XCTAssertEqual(events.map(\.cached),[3,0,0,0])
      XCTAssertEqual(events.map(\.cacheObserved),[true,false,false,false])
      XCTAssertEqual(events.map { $0.telemetry?["cache-observed"] },[nil,0,0,nil])
      XCTAssertNil(events.last?.write)
      XCTAssertEqual(events.last?.telemetry?["cache-write-invalid"],1)
    }
  }

  func testExplicitToolArraysAndBedrockTotalReconciliation() throws {
    try isolated { _ in
      let h = History()
      h.tick(now)
      let reader = LogReader(h)
      let tools = [["function":["name":"private-function"]],["function":["name":"private-function"]]]
      reader.local(["id":"one","model":"local","created":now,"done":true,"prompt_eval_count":12,"eval_count":3,
                    "message":["tool_calls":tools]],5)
      reader.local(["id":"two","model_instance_id":"local","created":now,
                    "stats":["input_tokens":12,"total_output_tokens":3],
                    "output":[["type":"tool_call"],["type":"message"]]],5)
      let parts:[ObjectMap] = [["toolUse":["toolUseId":"a"]],["toolResult":["toolUseId":"a"]]]
      for total in [32,47] {
        let usage = ["inputTokens":30,"outputTokens":2,"cacheReadInputTokens":10,
                     "cacheWriteInputTokens":5,"totalTokens":total]
        reader.local(["id":String(total),"model":"vendor","created":now,"usage":usage,
                      "stopReason":"tool_use","output":["message":["content":parts]]],5)
      }
      let cohort:ObjectMap = ["tokens":["input_tokens":7,"output_tokens":3],
                              "billed_units":["input_tokens":1,"output_tokens":3]]
      reader.local(["id":"five","model":"vendor","created":now,"usage":cohort,
                    "message":["tool_calls":[ObjectMap]()]],5)
      XCTAssertEqual(h.pending.map { $0.1.counts.total },[15,15,32,47,10])
      XCTAssertEqual(h.pending.map { $0.1.counts.fresh },[12,12,20,35,7])
      XCTAssertEqual(h.pending.map { $0.1.counts.telemetry?["tool-calls"] },[2,1,1,1,0])
      XCTAssertEqual(h.pending[2].1.counts.telemetry?["finish-code"],3)
    }
  }

  func testGrokSeparateReasoningRequiresMatchingDeclaredChatTotal() throws {
    try isolated { _ in
      let h = History()
      h.tick(now)
      let reader = LogReader(h)
      let choices:[ObjectMap] = [["message":["tool_calls":[["id":"a"]]]],
                                  ["message":["tool_calls":[["id":"a"],["id":"b"]]]]]
      for (i,model) in ["grok-4.7","grok-4.7","other"].enumerated() {
        let usage:ObjectMap = ["prompt_tokens":100,"completion_tokens":8,"total_tokens":i == 1 ? 108:148,
          "completion_tokens_details":["reasoning_tokens":40]]
        reader.local(["id":String(i),"model":model,"created":now,"usage":usage,"choices":choices],5)
      }
      XCTAssertEqual(h.pending.map { $0.1.counts.total },[148,108,108])
      XCTAssertEqual(h.pending.map { $0.1.counts.reasoning },[40,nil,nil])
      XCTAssertEqual(h.pending.first?.1.counts.telemetry?["tool-calls"],2)
      let models:[String:ObjectMap] = ["first":["inputTokens":8,"cachedReadTokens":30,"outputTokens":2,
        "cacheCreationTokens":-1,"reasoningTokens":Int.max],"second":["inputTokens":6,"cachedReadTokens":3,"outputTokens":1]]
      let update:ObjectMap = ["sessionUpdate":"turn_completed","usage":["modelUsage":models,"inputTokens":9999]]
      let raw = try line(["params":["update":update],"timestamp":now*1000])
      reader.other(raw,"GR-fixture",4)
      reader.other(raw,"GR-fixture",4)
      let grok = h.snapshot().meter.today[4]
      XCTAssertEqual([grok.total,grok.fresh,grok.cached,grok.output],[17,11,3,3])
      XCTAssertNil(grok.write)
      XCTAssertNil(grok.reasoning)
      XCTAssertEqual(grok.cacheCoverage,CacheCoverage(known:1,records:2))
    }
  }

  func testSplitClaudeCallsShareOneChargeAndParent() throws {
    try isolated { _ in
      let usage:ObjectMap = ["input_tokens":3,"cache_read_input_tokens":11,"output_tokens":5,
        "cache_creation":["ephemeral_5m_input_tokens":4,"ephemeral_1h_input_tokens":3]]
      func fragment(_ type:String,_ id:String) throws -> Data {
        let content = [["type":type,"id":id],["type":"mcp_tool_result","tool_use_id":id]]
        let message:ObjectMap = ["id":"response","model":"fixture","usage":usage,"content":content]
        return try line(["type":"assistant","timestamp":ISO8601DateFormatter().string(from:dateAt(now)),"message":message])
      }
      let a = try fragment("tool_use","a"), b = try fragment("mcp_tool_use","b")
      try record(1,"parent/subagents/child.jsonl",a+a+b+b)
      XCTAssertEqual(try UsageIndex.update(now:now,budgetMS:0).events,1)
      let rows = try facts(Archive())
      let fact = try XCTUnwrap(rows.first)
      XCTAssertEqual(fact.session,"CC-parent")
      XCTAssertEqual(fact.helper,"child")
      XCTAssertEqual([fact.counts.total,fact.counts.fresh,fact.counts.cached,fact.counts.output],[26,10,11,5])
      XCTAssertEqual(fact.counts.write,7)
      XCTAssertEqual(fact.counts.telemetry?["tool-calls"],2)
    }
  }

  func testAntigravityExplicitZeroAndInvalidSubsets() throws {
    try isolated { _ in
      let file = sources[2].url.appendingPathComponent(UUID().uuidString+".db")
      try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
      do {
        let db = try IndexDatabase(url:file,write:true,create:true)
        // Two rows of 10 input and 5 output. Row 2 explicitly supplies
        // 0 reads and impossible subsets of 11 writes and 6 thoughts.
        // Row 3's truncated cache varint makes the token record unusable.
        try db.run("""
          CREATE TABLE gen_metadata(idx INTEGER PRIMARY KEY, data BLOB);
          CREATE TABLE steps(idx INTEGER,metadata BLOB);
          INSERT INTO steps VALUES(1,X'0A060880C3BBC206');
          INSERT INTO gen_metadata VALUES(1,X'0A0F2204100A18059A0106436C61756465120101');
          INSERT INTO gen_metadata VALUES(2,X'0A15220A100A1805200B280048069A0106436C61756465120101');
          INSERT INTO gen_metadata VALUES(3,X'0A112206100A180528809A0106436C61756465120101');
          """)
      }
      XCTAssertEqual(try UsageIndex.update(now:now,budgetMS:0).events,2)
      let rows = try facts(Archive())
      XCTAssertEqual(rows.map(\.source),[3,3])
      XCTAssertEqual(rows.map(\.counts.total),[15,15])
      XCTAssertEqual(rows.filter { $0.counts.cacheObserved }.count,1)
      XCTAssertTrue(rows.allSatisfy { $0.counts.reasoning == nil && $0.counts.write == nil })
      var offset = 0
      XCTAssertNil(Wire.next(Data(repeating:0x80,count:9)+Data([2]),&offset))
    }
  }
}
