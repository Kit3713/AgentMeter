import Foundation
import XCTest
@testable import AgentMeterEngine

/// Independent observations for cache partitions, overlapping aliases and
/// precise durations. Real provider data and machine counters are never read.
final class ProtocolLedgerTests: IndexFixture {
  private let example = "ledger"
  private let tariff = [2.0,0.5,4,3,8,0,1,1]

  func testBedrockLifetimeBreakdownAndAggregateMustReconcile() throws {
    try isolated { _ in
      let h = History()
      h.tick(now)
      let reader = LogReader(h)
      let detail:[ObjectMap] = [["ttl":"1h","inputTokens":15],["ttl":"5m","inputTokens":5]]
      func add(_ id:String,_ input:Int,_ writes:Int?,_ split:[ObjectMap]?) {
        var usage:ObjectMap = ["inputTokens":input,"outputTokens":10,"totalTokens":60,"cacheReadInputTokens":10]
        usage["cacheWriteInputTokens"] = writes
        usage["cacheDetails"] = split
        let record:ObjectMap = ["id":id,"created":now,"model":example,"usage":usage]
        reader.local(record,0)
        reader.local(record,0)
      }
      add("inclusive",50,20,detail)
      add("exclusive",20,nil,detail)
      add("onlyLong",50,20,[["ttl":"1h","inputTokens":20]])
      add("mismatch",50,19,detail)
      add("duplicateTTL",50,20,[detail[0],detail[0]])
      add("ambiguousTTL",50,20,[["ttl":"1d","inputTokens":20]])
      add("unknown",50,20,nil)
      add("explicitZero",50,nil,[])
      let rows = h.pending.map { $0.1.counts }
      XCTAssertEqual(rows.map(\.total),Array(repeating:60,count:8))
      XCTAssertEqual(rows.map(\.write),[20,20,20,19,20,20,20,0])
      let catalog = try PriceBook.Catalog(overrides:[example:tariff])
      for (index,item) in rows.enumerated() {
        let cost = catalog.quote(example,at:now,counts:item).cost
        XCTAssertEqual([item.fresh,item.cached,item.output],[40,10,10])
        if (3...5).contains(index) {
          XCTAssertEqual(cost.priced,0)
          XCTAssertNil(item.telemetry?["cache-1h"])
          XCTAssertNil(item.telemetry?["cache-5m"])
        } else {
          XCTAssertEqual(cost.priced,1)
          XCTAssertEqual(Int(cost.assumed),index == 6 ? 1 : 0)
          let expected = [220,220,245,0,0,0,145,125][index]
          XCTAssertEqual(cost.input+cost.read+cost.output+cost.write,Double(expected)/1e6,accuracy:1e-15)
        }
      }
    }
  }

  func testPartialAliasesNeverManufactureUsageOrOverwriteImpossibleReads() throws {
    try isolated { _ in
      let h = History()
      h.tick(now)
      let reader = LogReader(h)
      let bed:ObjectMap = ["input_tokens":3,"output_tokens":8,"cache_creation_input_tokens":NSNull(),
        "cache_creation":["ephemeral_5m_input_tokens":10,"ephemeral_1h_input_tokens":3]]
      reader.local(["id":"claude","created":now,"model":example,"usage":bed],0)
      let aliases:ObjectMap = ["input_tokens":30,"output_tokens":6,"cached_input_tokens":10,
                               "input_tokens_details":["cached_tokens":10],"reasoning_output_tokens":5,
                               "output_tokens_details":["reasoning_tokens":4]]
      reader.local(["id":"ambiguous","created":now,"model":example,"usage":aliases],0)
      var conflict = aliases
      conflict["prompt_tokens_details"] = ["cached_tokens":5]
      let timed:ObjectMap = ["cache_n":10,"prompt_n":20,"prompt_ms":100,"predicted_n":6,"predicted_ms":200]
      for i in [0,5] {
        reader.local(["id":"cache","created":now,"model":example,"usage":conflict,"timings":timed],i)
      }
      var invalid = aliases
      invalid["prompt_tokens"] = 40
      reader.local(["id":"inconsistent","created":now,"model":example,"usage":invalid],0)
      let items = h.pending.map { $0.1 }
      XCTAssertEqual(items.map { $0.counts.total },[24,36,36,36])
      XCTAssertEqual(items.first?.counts.write,13)
      XCTAssertEqual(items.dropFirst().first?.counts.cached,10)
      XCTAssertNil(items.dropFirst().first?.counts.reasoning)
      for item in items.suffix(2) {
        XCTAssertEqual(item.counts.cached,0)
        XCTAssertFalse(item.counts.cacheObserved)
        XCTAssertNil(TimedTokens(prefill:true,counts:item.counts))
        XCTAssertEqual(TimedTokens(prefill:false,counts:item.counts)?.rate,30)
        XCTAssertEqual(item.counts.telemetry?["cache-observed"],0)
      }
    }
  }

  func testGenericAndDedicatedRecordsKeepTheSamePhaseDenominators() throws {
    try isolated { _ in
      let h = History()
      h.tick(now)
      let reader = LogReader(h)
      for i in [0,5] {
        let raw:ObjectMap = ["id":"a","model":example,"created":now,
          "usage":["prompt_tokens":30,"completion_tokens":6],
          "timings":["prompt_n":20,"cache_n":10,"prompt_ms":0.625,"predicted_n":6,"predicted_ms":1.5] as ObjectMap]
        reader.local(raw,i)
        reader.local(raw,i)
        let ollama:ObjectMap = ["id":"b","model":example,"created":now,"done":true,"eval_count":2,
          "eval_duration":500_000,"prompt_eval_count":5,"prompt_eval_duration":375_000]
        reader.local(ollama,i)
        var failed = raw
        failed["id"] = "failed"
        failed["status"] = "failed"
        reader.local(failed,i)
        var multi = raw
        multi["id"] = "parallel"
        multi["n"] = 2
        reader.local(multi,i)
        var remote = ollama
        remote["id"] = "external"
        remote["remote_model"] = "external"
        reader.local(remote,i)
      }
      let db = try Archive(write:true)
      try db.save(h.pending,changes:[:],samples:[])
      let events = try facts(Archive())
      for source in [0,5] {
        var result = Report.Values()
        let selected = events.filter { $0.source == source }
        for event in selected { result.add(event.counts) }
        XCTAssertEqual(selected.count,5)
        XCTAssertEqual(result.known("prefill-tps"),2)
        XCTAssertEqual(result.known("decode-tps"),2)
        // 25 processed tokens / 1 ms and 8 generated tokens / 2 ms.
        XCTAssertEqual(result.value("prefill-tps"),25_000)
        XCTAssertEqual(result.value("decode-tps"),4_000)
        XCTAssertEqual(result.counts.total,36*3+7*2)
        if source == 0 { XCTAssertTrue(selected.allSatisfy { $0.counts.lab == nil }) }
      }
    }
  }

  func testHalfMicrodollarTiesAndNearestNonTies() throws {
    let catalog = try PriceBook.Catalog(overrides:[example:[0.5,0,0,0,0,0,1,1]])
    for n in 1...140 {
      let raw = catalog.quote(example,at:now,counts:Counts(fresh:n)).cost
      let cost = APICost(input:raw.input,priced:1,records:1)
      XCTAssertEqual(cost.micro,(n+1)/2,"input \(n)")
    }
    XCTAssertEqual(APICost(input:0.0000074999,priced:1).micro,7)
    XCTAssertEqual(APICost(input:0.0000075001,priced:1).micro,8)
    XCTAssertEqual(APICost(input:0,priced:1).micro,0)
    XCTAssertNil(APICost(input:.infinity,priced:1).micro)
    XCTAssertNil(APICost().micro)
    var group = APICost(), combined = APICost()
    let checks:Set<Int> = [1,3,7,9,13,15,21,31,41,51,81,103,125,157,207,255,501,777,
                           999,1001,1225,1701,2327,2801,3001,4001,5001]
    for n in 1...5001 {
      group += APICost(input:0.5e-6,priced:1,records:1)
      XCTAssertEqual(group.micro,(n+1)/2,"group \(n)")
      guard checks.contains(n) else { continue }
      let bytes = try JSONEncoder().encode(group)
      let object = try XCTUnwrap(JSONSerialization.jsonObject(with:bytes) as? ObjectMap)
      XCTAssertEqual(Set(object.keys),Set(["input","cached","output","writes","priced","records","assumed"]))
      let restored = try JSONDecoder().decode(APICost.self,from:bytes)
      XCTAssertEqual(restored.micro,group.micro)
      combined += group
    }
    XCTAssertEqual(combined.records,24_455)
    XCTAssertEqual(combined.micro,12_228)
  }

  func testDatedPricePrecedenceAtBothSidesOfEachBoundary() throws {
    let base = "gpt-4.1", snapshot = "gpt-4.1-2025-04-14"
    func tier(_ input:Double) -> [Double] { [input,0,0,0,0,0,1,1] }
    let history = PriceBook.History(schema:1,revisions:[
      .init(id:"family",effective:100,rates:[base:tier(7)]),
      .init(id:"special",effective:200,rates:[snapshot:tier(11)]),
      .init(id:"retired",effective:300,unpriced:[base]),
      .init(id:"clear",effective:400,reset:[snapshot]),
      .init(id:"restore",effective:500,reset:[base])
    ])
    let catalog = try PriceBook.Catalog(overrides:[snapshot:tier(5)],history:history)
    let expected:[Double?] = [5,7,7,11,11,11,11,nil,nil,5]
    for (i,t) in [99,100,199,200,299,300,399,400,499,500].enumerated() {
      let cost = catalog.quote(snapshot,at:t,counts:Counts(fresh:1_000_000)).cost
      if let value = expected[i] {
        XCTAssertEqual(cost.priced,1)
        XCTAssertEqual(cost.input,value,accuracy:1e-12)
      } else { XCTAssertEqual(cost.priced,0) }
    }
  }
}
