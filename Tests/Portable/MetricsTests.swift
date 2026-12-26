import Foundation
import XCTest
@testable import AgentMeterEngine

final class MetricsTests: XCTestCase {
  func testCacheReviewRequiresVolumeAndFreshGrowth() throws {
    let h=History(), t=h.now
    for (id,old,new) in [("drop",90000,10000),("low",9000,0),("stable",90000,85000)] {
      h.record("a"+id,0,"m",id,t-1000,Counts(fresh:1000,cached:old))
      h.record("b"+id,0,"m",id,t-10,Counts(fresh:id=="low" ? 3000 : 20000,cached:new))
    }
    let hits=h.snapshot().meter.recent.filter { $0.review?.flagged==true }
    XCTAssertEqual(hits.map(\.id),["drop"])
    XCTAssertEqual(hits.first?.review?.cacheBeforePct,99)
    XCTAssertEqual(hits.first?.review?.cacheAfterPct,33)
  }
  func testAttentionHasIndependentExpiryAndTurnIdentity() throws {
    let h=History(), t=h.now
    h.turn("CX-a",0,t-920,true,id:"a")
    h.turn("CX-a",0,t-901,true,id:"b")
    h.turn("CX-a",0,t-2,false,id:"a")
    h.record("working",0,"model","CX-a",t-5,Counts(fresh:2))
    for i in 1...6 {
      h.record("event\(i)",1,"m","CC-review",t-180,Counts(output:2,telemetry:["finish-code":i]))
    }
    h.record("old",1,"m","CC-old",t-900,Counts(output:1,telemetry:["finish-code":5]))
    let meter=h.snapshot().meter
    XCTAssertEqual(meter.recent.count,1)
    XCTAssertEqual(meter.busyCount,1)
    XCTAssertTrue(meter.recent.first?.review?.longRun == true)
    let quiet=try XCTUnwrap(meter.quietReview?.first)
    XCTAssertEqual(quiet.id,"CC-review")
    XCTAssertEqual(quiet.review?.failed,1)
    XCTAssertEqual(quiet.review?.limited,1)
    XCTAssertEqual(quiet.review?.blocked,1)
    XCTAssertEqual(quiet.review?.reported,6)
    XCTAssertFalse(quiet.visible("recent",now:t))
    XCTAssertEqual(meter.estimatedAgents,1)
    h.turn("CX-a",0,t,false,id:"b")
    XCTAssertEqual(h.snapshot().meter.busyCount,0)
    h.tick(t+720)
    XCTAssertTrue(h.snapshot().meter.quietReview?.isEmpty == true)
  }

  func testPerRecordPricing() {
    func quote(_ model:String, _ c:Counts) -> APICost {
      Fact(time:0,source:0,model:model,session:"test",counts:c).cost
    }
    XCTAssertGreaterThan(PriceBook.defaults.count,80)
    for (id,row) in PriceBook.defaults {
      XCTAssertTrue(PriceBook.valid(id,row),id)
      XCTAssertEqual(quote(id,Counts(fresh:1)).priced,1,id)
    }
    XCTAssertEqual(quote("claude-sonnet-4-5-20250929",Counts(fresh:10)).micro,30)
    XCTAssertEqual(quote("gpt-4.1-2025-04-14",Counts(fresh:10)).micro,20)
    XCTAssertEqual(quote("models/gemini-3.1-pro-preview",Counts(fresh:200001)).micro,800004)
    XCTAssertEqual(quote("grok-4.7-latest",Counts(fresh:10)).micro,20)
    let short = quote("gpt-6.3-astra",Counts(fresh:270000,cached:2000,output:10,reasoning:5))
    XCTAssertEqual(short.micro,2161200)
    XCTAssertEqual(quote("gpt-6.3-astra",Counts(fresh:270001,cached:2000,output:10)).micro,4322216)
    let writes = Counts(fresh:30,cached:100,output:4,write:20,telemetry:["cache-5m":8,"cache-1h":12])
    XCTAssertEqual(quote("claude-opus-5-6",writes).micro,276)
    XCTAssertEqual(quote("gemini-4-carbon",Counts(cached:100,output:3)).micro,80)
    XCTAssertEqual(quote("grok-4.7",Counts(fresh:1,cached:2,output:1)).micro,9)
    XCTAssertNil(quote("gpt-6.3-astra-other",writes).micro)
    XCTAssertNil(quote("claude-opus-5-6",Counts(fresh:1,write:2)).micro)
    XCTAssertTrue(quote("unknown",writes).details["estimatedUSD"] is NSNull)
  }
  func testActivityAndCoverage() throws {
    var v = Report.Values()
    XCTAssertNil(v.value("peak-minute"))
    XCTAssertNil(v.value("thinking-share"))
    v.add(Counts(fresh: 20, cached: 80, output: 10, write: 5, reasoning: 4), at: 61)
    XCTAssertNil(v.longestGap)
    v.add(Counts(fresh: 10, cached: 0, output: 90), at: 119)
    v.add(Counts(fresh: 30, cached: 0, output: 10, write: 0, reasoning: 0), at: 240)
    XCTAssertEqual(v.activeMinutes, 2)
    XCTAssertEqual(v.peakMinuteAt, 60)
    XCTAssertEqual(v.peakMinute, 210)
    XCTAssertEqual(v.longestGap, 121)
    XCTAssertEqual(v.value("tokens-per-active-minute"), 125)
    XCTAssertEqual(v.peakRecordsMinute, 2)
    XCTAssertEqual(v.thinkingShare, 20)
    XCTAssertEqual(v.writeShare, 10)
    XCTAssertEqual(v.outputShare, 44)
    XCTAssertEqual(v.known("write-share"), 2)
    XCTAssertEqual(v.known("thinking-share"), 2)
    XCTAssertEqual(v.value("average-input"), 47)
    XCTAssertEqual(v.value("average-output"), 37)
    v.add(Counts(fresh: 1, cached: 100000), at: 241)
    XCTAssertEqual(v.longInput, 100001)
    XCTAssertEqual(v.peakMinuteAt, 240)
    let fields = v.details("all", total: v.counts.total)
    XCTAssertEqual(Set(fields.keys), Set(Report.Values.columns))
    XCTAssertTrue(JSONSerialization.isValidJSONObject(fields))
  }
}

extension MetricsTests {
  func testProviderDetailsSurviveReopen() throws {
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at:dir,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:dir) }
    let h = History(), url = dir.appendingPathComponent("data.sqlite")
    let reader = LogReader(h)
    let iso = ISO8601DateFormatter().string(from:dateAt(h.now))
    func event(_ p: ObjectMap, _ type: String = "event_msg") throws {
      let line: ObjectMap = ["timestamp":iso,"type":type,"payload":p]
      reader.parse(try JSONSerialization.data(withJSONObject:line),"CX-1",false)
    }
    try event(["type":"task_started"])
    try event(["response_id":"abc","turn_id":"test","model":"model-a","usage":["input_tokens":100,"output_tokens":10]],"token_usage_record")
    try event(["type":"token_count","info":["model_context_window":120000]])
    let busy = try XCTUnwrap(h.snapshot().meter.recent.first)
    XCTAssertEqual(busy.busySince,h.now)
    XCTAssertEqual(busy.models15m?["model-a"]?.total,110)
    XCTAssertEqual(busy.contextCapacity,120000)
    try event(["type":"task_complete","turn_id":"test","duration_ms":1330,"time_to_first_token_ms":250])
    XCTAssertNil(h.snapshot().meter.recent.first?.busySince)
    let usage: ObjectMap = ["input_tokens":5,"output_tokens":10,"cache_creation_input_tokens":15,
      "cache_creation":["ephemeral_5m_input_tokens":10,"ephemeral_1h_input_tokens":5],
      "server_tool_use":["web_search_requests":3,"web_fetch_requests":0]]
    let obj: ObjectMap = ["timestamp":iso,"type":"assistant","message":["id":"m","usage":usage]]
    reader.parse(try JSONSerialization.data(withJSONObject:obj),"CC-1",true)
    let db = try Archive(write:true,url:url)
    for _ in 0..<2 { try db.save(h.pending,changes:[:],samples:[],timings:h.timings) }
    var totals = Report.Values()
    try Archive(url:url).visit(h.now,h.now+1) { _,f in totals.add(f.counts,at:f.time) }
    XCTAssertEqual(totals.counts.total,140)
    XCTAssertEqual(totals.value("turn-ms"),1330)
    XCTAssertEqual(totals.value("ttft-ms"),250)
    XCTAssertEqual(totals.value("cache-5m"),10)
    XCTAssertEqual(totals.value("cache-1h"),5)
    XCTAssertEqual(totals.value("fetches"),0)
    XCTAssertEqual(totals.value("searches"),3)
    XCTAssertEqual(totals.known("searches"),1)
    XCTAssertNil(totals.value("load-ms"))
  }
  func testAdditionalProvidersAndTimedInference() throws {
    let h=History(), reader=LogReader(h)
    reader.local(["id":"c","model":"command","created":h.now,"usage":["tokens":["input_tokens":31,"output_tokens":3],
      "billed_units":["input_tokens":1,"output_tokens":2]]],0)
    reader.local(["id":"b","model":"nova","created":h.now,"usage":["inputTokens":30,"outputTokens":5,
      "cacheReadInputTokens":20,"cacheWriteInputTokens":10,"totalTokens":65]],0)
    reader.local(["id":"bad","model":"nova","created":h.now,"usage":["inputTokens":10,"outputTokens":8,"totalTokens":2]],0)
    reader.local(["id":"t","model":"local","created":h.now,"usage":["prompt_tokens":50,"completion_tokens":10],
      "timings":["prompt_n":20 as Any,"cache_n":30,"prompt_ms":100.2,"predicted_n":10,"predicted_ms":200.4]],0)
    XCTAssertEqual(h.pending.map { $0.1.counts.total },[34,65,60])
    XCTAssertEqual(h.pending.map { $0.1.counts.cached },[0,20,30])
    XCTAssertEqual(h.pending.last?.1.counts.telemetry?["prefill-count"],20)
    XCTAssertEqual(h.pending.last?.1.counts.telemetry?["eval-ms"],200)
  }
  func testUsageShapes() throws {
    let h = History(), reader = LogReader(h)
    reader.local(["id":"d","created":h.now,"model":"deepseek-chat","usage":["prompt_tokens":50,
      "prompt_cache_hit_tokens":30,"completion_tokens":9,"completion_tokens_details":["reasoning_tokens":4]]],0)
    reader.local(["responseId":"g","created":h.now,"modelVersion":"gemini","usageMetadata":[
      "promptTokenCount":50,"cachedContentTokenCount":30,"candidatesTokenCount":5,"thoughtsTokenCount":4]],0)
    reader.local(["id":"o","created":h.now,"model":"qwen","done":true,"prompt_eval_count":50,
      "prompt_eval_cached_count":30,"eval_count":9,"eval_duration":121000000],0)
    XCTAssertEqual(h.pending.count,3)
    for (_,f) in h.pending {
      XCTAssertEqual(f.counts.total,59)
      XCTAssertEqual(f.counts.cached,30)
      XCTAssertEqual(f.counts.fresh,20)
    }
    XCTAssertEqual(h.pending.first?.1.counts.reasoning,4)
    XCTAssertEqual(h.pending.last?.1.counts.telemetry?["eval-ms"],121)
  }
}

extension MetricsTests {
  func testReplacedLogWithSameSize() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".jsonl")
    defer { try? FileManager.default.removeItem(at:url) }
    let history=History(), reader=LogReader(history)
    let iso=ISO8601DateFormatter().string(from:Date())
    for id in ["a","b","b"] {
      let line = "{\"type\":\"token_usage_record\",\"timestamp\":\"\(iso)\",\"payload\":{\"response_id\":\"\(id)\",\"usage\":{\"input_tokens\":5}}}\n"
      try Data(line.utf8).write(to:url,options:.atomic)
      reader.read(url,false)
    }
    XCTAssertEqual(history.pending.count,2)
  }
  func testAllHistoryStartsAtFirstRecordMinute() {
    var v = Report.Values()
    v.add(Counts(fresh:0,cached:0,output:120),at:6001,profile:true,window:0..<6125)
    XCTAssertEqual(v.paceDetails["averageTPS"] as? Double,1)
    XCTAssertEqual(v.lastOutputTPS,0)
    XCTAssertEqual(v.peakOutputTPS,2)
    for raw in [true, -1, 1.5, 1_000_000_001] as [Any] {
      XCTAssertEqual(number(["value":raw],"value"),0)
    }
    XCTAssertEqual(number(["value":1],"value"),1)
  }
  func testModelProfileBoundariesAndPartialTiming() throws {
    var v = Report.Values()
    for i in 1...20 {
      let meta = i <= 2 ? ["ttft-ms":i == 1 ? 0 : 10001,"finish-code":i] : nil
      v.add(Counts(fresh:i == 20 ? 100001 : 500,cached:500,output:64,telemetry:meta),profile:true)
    }
    let input = try XCTUnwrap(v.distribution(0))
    XCTAssertEqual(input.bins,[19,0,0,0,0,1,0,0,0,0,0])
    XCTAssertEqual(input.volume,[19000,0,0,0,0,100501,0,0,0,0,0])
    XCTAssertEqual(input.p90,0)
    XCTAssertEqual(input.p95,0)
    XCTAssertEqual(input.p99,5)
    XCTAssertEqual(input.maximum,100501)
    let ttft = try XCTUnwrap(v.distribution(3))
    XCTAssertEqual(ttft.minimum,0)
    XCTAssertEqual(ttft.samples,2)
    XCTAssertEqual(ttft.p50,0)
    XCTAssertEqual(ttft.p95,5)
    XCTAssertNil(v.distribution(4))
    XCTAssertEqual(v.known("blocked"),2)
    XCTAssertEqual(v.value("blocked"),0)
    XCTAssertEqual(v.value("limited"),1)
    XCTAssertTrue(JSONSerialization.isValidJSONObject(v.distributions))
  }

  func testModelContrastUsesReportedSamples() throws {
    var a=Report.Values(), b=Report.Values()
    a.add(Counts(fresh:10,cached:90,output:8,telemetry:["ttft-ms":0,"finish-code":2]),
          price:APICost(input:0.12,priced:1,records:1))
    a.add(Counts(fresh:100,output:2))
    b.add(Counts(fresh:0,output:0,telemetry:["ttft-ms":10,"finish-code":1]))
    let rows=Dictionary(uniqueKeysWithValues:a.comparison(with:b).map { ($0.key,$0) })
    XCTAssertEqual(rows["cachePct"]?.left,45)
    XCTAssertNil(rows["cachePct"]?.delta)
    XCTAssertEqual(rows["usdPerPricedRecord"]?.left,0.12)
    XCTAssertNil(rows["usdPerPricedRecord"]?.right)
    XCTAssertEqual(rows["firstTokenMs"]?.delta,-10)
    XCTAssertEqual(rows["firstTokenMs"]?.leftSamples,1)
    XCTAssertEqual(rows["limitStopPct"]?.delta,100)
    XCTAssertEqual(rows["outputPerRecord"]?.delta,5)
    XCTAssertTrue(JSONSerialization.isValidJSONObject(rows.mapValues { $0.json }))
  }

  func testMetadataAndWeightedThroughput() throws {
    let h=History(), reader=LogReader(h)
    let row:ObjectMap=["id":"test","created":h.now,"model":"m","duration_ms":300,
      "usage":["input_tokens":20,"output_tokens":10,"cache_creation_input_tokens":5,
               "cache_read_input_tokens":100,"server_tool_use":["web_search_requests":2]],
      "stop_reason":"max_tokens","content":[["type":"tool_use","input":"private argument"]]]
    reader.local(row,0)
    reader.local(row,0)
    reader.local(["created":h.now,"id":"x","model":"m","usage":["prompt_tokens":50,"completion_tokens":20,
      "prompt_tokens_details":["audio_tokens":7],"completion_tokens_details":["rejected_prediction_tokens":4,
      "accepted_prediction_tokens":0,"audio_tokens":true]]],0)
    XCTAssertEqual(h.pending.count,2)
    var v=Report.Values()
    for (_,f) in h.pending { v.add(f.counts,profile:true) }
    XCTAssertEqual(v.counts.total,205)
    XCTAssertEqual(v.value("searches"),2)
    XCTAssertEqual(v.value("tool-calls"),1)
    XCTAssertEqual(v.value("total-ms"),300)
    XCTAssertEqual(v.value("limited"),1)
    XCTAssertEqual(v.value("audio-input"),7)
    XCTAssertEqual(v.value("accepted-prediction"),0)
    XCTAssertEqual(v.value("rejected-prediction"),4)
    XCTAssertNil(v.value("audio-output"))
    XCTAssertNil(v.value("decode-tps"))
    v.add(Counts(fresh:4,output:20,telemetry:["eval-ms":1000,"prefill-ms":100]))
    v.add(Counts(fresh:40,output:80,telemetry:["eval-ms":3000,"prefill-ms":0]))
    XCTAssertEqual(v.value("decode-tps"),25)
    XCTAssertEqual(v.value("prefill-tps"),40)
    XCTAssertEqual(v.known("prefill-tps"),1)
  }
}

extension MetricsTests {
  func testOutputPaceExcludesPartialMinutes() {
    var profile = Report.Values()
    for (time,tokens) in [(61,9999),(120,60),(179,120),(240,30),(300,9999)] {
      profile.add(Counts(output:tokens),at:time,profile:true,window:61..<310)
    }
    XCTAssertEqual(profile.lastOutputTPS,0.5)
    XCTAssertEqual(profile.peakOutputTPS,3)
    XCTAssertEqual(profile.averageOutputTPS,210.0/180.0)
    XCTAssertNil(profile.value("decode-tps"))
    var short = Report.Values()
    short.add(Counts(output:5),at:12,profile:true,window:0..<59)
    XCTAssertNil(short.lastOutputTPS)
  }
}

extension MetricsTests {
  func testLocalReportedSpeedAndCachedPrefill() {
    let h=History(), reader=LogReader(h)
    let stats:ObjectMap=["input_tokens":50,"total_output_tokens":20,"reasoning_output_tokens":7,
      "tokens_per_second":23.75,"time_to_first_token_seconds":0.125,"model_load_time_seconds":1.5]
    let row:ObjectMap=["model_instance_id":"sample","response_id":"lm1","created":h.now,"stats":stats]
    reader.local(row,0)
    reader.local(row,0)
    reader.local(["created":h.now,"model_instance_id":"sample","stats":stats],0)
    reader.local(["created":h.now,"response_id":"bad","model_instance_id":"sample",
      "stats":["input_tokens":1,"total_output_tokens":1,"reasoning_output_tokens":2]],0)
    XCTAssertEqual(h.pending.count,1)
    var v=Report.Values()
    for (_,f) in h.pending { v.add(f.counts) }
    XCTAssertEqual(v.counts.total,70)
    XCTAssertEqual(v.counts.reasoning,7)
    XCTAssertEqual(v.value("reported-tps"),24)
    XCTAssertEqual(v.value("ttft-ms"),125)
    XCTAssertEqual(v.value("load-ms"),1500)
    XCTAssertNil(v.value("decode-tps"))
    reader.local(["id":"ollama1","created":h.now,"model":"sample","done":true,"prompt_eval_count":50,
      "prompt_eval_cached_count":30,"eval_count":9,"prompt_eval_duration":100000000,"eval_duration":300000000],0)
    if let last=h.pending.last { v.add(last.1.counts) }
    XCTAssertEqual(v.value("decode-tps"),30)
    XCTAssertEqual(v.value("prefill-tps"),200)
    XCTAssertEqual(v.known("reported-tps"),1)
  }
}
