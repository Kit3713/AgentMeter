import Foundation
import XCTest
@testable import AgentMeterEngine

/// Exporter-shaped JSONL through the real incremental index, SQLite and
/// shared query router. No driver, provider process or model is required.
final class LabRuntimeTests: IndexFixture {
  private typealias Row = [String:Any]

  private func ingest(_ records: [Row], expected: Int) throws -> [Fact] {
    let directory = sources[5].url
    try fm.createDirectory(at:directory,withIntermediateDirectories:true)
    var data = Data()
    for record in records {
      data.append(try JSONSerialization.data(withJSONObject:record))
      data.append(10)
    }
    try data.write(to:directory.appendingPathComponent("runtime.jsonl"))
    let initial = try UsageIndex.update(now:now,budgetMS:0)
    XCTAssertFalse(initial.partial)
    XCTAssertEqual(initial.events,expected)
    let replay = try UsageIndex.update(now:now,budgetMS:0)
    XCTAssertEqual(replay.events,0)
    XCTAssertEqual(replay.bytes,0)
    let archive = try Archive()
    var saved = [Fact]()
    try archive.visit(0,now+1,lab:true) { _,fact in saved.append(fact) }
    XCTAssertEqual(saved.count,expected)
    return saved
  }

  private func query(_ args: [String] = []) throws -> Row {
    let result = try EngineRouter.query(["lab"] + args + ["--details","--json"],now:now)
    XCTAssertTrue(JSONSerialization.isValidJSONObject(result))
    let encoded = try JSONSerialization.data(withJSONObject:result)
    XCTAssertFalse(String(decoding:encoded,as:UTF8.self).contains("private-fixture"))
    return result
  }

  private func first(_ result: Row) throws -> Row {
    try XCTUnwrap((result["rows"] as? [Row])?.first)
  }

  private func metric(_ key: String, _ row: Row) throws -> Row {
    try XCTUnwrap((row["metrics"] as? [String: Row])?[key],key)
  }

  private func ollama(_ id: String, ago: Int, revision: String = "a", elapsed: Int = 200) -> Row {
    let active: Row = ["model":"demo:latest","digest":String(repeating:revision,count:64),
                       "context_length":4096,"details":["quantization_level":"Q4_K_M"]]
    let meta: Row = ["host_id":"1234567890abcdef","platform":"linux","instance":active,
                     "server":["version":"0.16.1"],"concurrency":1,"queue_depth":0,"state":"warm"]
    return ["id":id,"model":"demo:latest","created":now-ago,"done":true,"done_reason":"stop",
            "prompt_eval_count":50,"prompt_eval_cached_count":30,"prompt_eval_duration":100_000_000,
            "eval_count":10,"eval_duration":elapsed * 1_000_000,"load_duration":4_000_000,
            "agentmeter":meta,"response":"private-fixture"]
  }

  func testOllamaResidentAndRemoteModelsAreNotLocalInference() throws {
    try isolated { _ in
      let warm = ollama("first",ago:100)
      var unknown = ollama("unlabeled",ago:90)
      var metadata = try XCTUnwrap(unknown["agentmeter"] as? Row)
      metadata.removeValue(forKey:"state")
      unknown["agentmeter"] = metadata
      var cold = ollama("cold",ago:80)
      metadata["state"] = "cold"
      cold["agentmeter"] = metadata
      var remote = ollama("remote",ago:70)
      remote["remote_host"] = "private-fixture"
      remote["remote_model"] = "cloud"
      var preload = ollama("preload",ago:60)
      preload["done_reason"] = "load"
      var unload = ollama("unload",ago:50)
      unload["done_reason"] = "unload"
      let saved = try ingest([warm,warm,cold,unknown,remote,preload,unload],expected:4)
      let counts = try XCTUnwrap(saved.last?.counts)
      XCTAssertNil(counts.lab)
      XCTAssertNil(LabEvidence.decodeTPS(counts))
      XCTAssertEqual(counts.total,60)
      let result = try query()
      XCTAssertEqual(result["observations"] as? Int,3)
      XCTAssertEqual(result["remoteExcluded"] as? Int,1)
      let row = try first(result)
      XCTAssertEqual(row["runtime"] as? String,"ollama")
      XCTAssertEqual(row["runtimeVersion"] as? String,"0.16.1")
      XCTAssertEqual(row["modelRevision"] as? String,String(repeating:"a",count:64))
      XCTAssertEqual(row["quantization"] as? String,"Q4_K_M")
      XCTAssertEqual(row["contextTokens"] as? Int,4096)
      XCTAssertEqual(row["unknownStart"] as? Int,1)
      XCTAssertEqual(try first(query(["--state","cold"]))["completed"] as? Int,1)
      XCTAssertEqual(try first(query(["--state","warm"]))["completed"] as? Int,1)
      let prefill = try metric("prefill-tps",row)
      XCTAssertEqual(prefill["timedTokens"] as? Int,60)
      XCTAssertEqual(prefill["durationMS"] as? Int,300)
      XCTAssertEqual(prefill["weightedTPS"] as? Int,200)
      let decoding = try metric("decode-tps",row)
      XCTAssertEqual(decoding["samples"] as? Int,3)
      XCTAssertEqual(decoding["timedTokens"] as? Int,30)
      XCTAssertEqual(decoding["weightedTPS"] as? Int,50)
    }
  }

  func testForwardedRecordsStayInTotalsAndOutOfLocalPriceAndEnergyScenarios() throws {
    try isolated { _ in
      var local = ollama("local",ago:0)
      local["agentmeter"] = ["request_energy_wh":0.5]
      let unidentified:Row = ["id":"older","model":"unknown","created":now,
                              "input":40,"cached":4,"output":6]
      var remote = ollama("remote",ago:1)
      remote["remote_model"] = "private-fixture"
      remote["prompt_eval_count"] = 200_000
      remote["prompt_eval_cached_count"] = 40_000
      remote["eval_count"] = 99
      let saved = try ingest([local,unidentified,remote,remote],expected:3)
      XCTAssertEqual(saved.filter { $0.counts.telemetry?["remote-execution"] == 1 }.count,1)
      let archive = try Archive()
      let reader = Savings.Reader()
      func checked(_ raw:Row,_ query:FleetToolQuery) throws -> Row {
        let projected = try FleetProjection(query:query,key:[UInt8](repeating:7,count:32)).project(raw)
        let bytes = try JSONSerialization.data(withJSONObject:projected)
        XCTAssertFalse(String(decoding:bytes,as:UTF8.self).contains("private-fixture"))
        let wire = try XCTUnwrap(JSONSerialization.jsonObject(with:bytes) as? Row)
        return try FleetToolReports.checked(query,wire,at:now)
      }
      for time in [now,now+120,now+121] {
        let views = try reader.read(archive,time)
        for savings in [views.rolling,views.calendar] {
          XCTAssertEqual(savings.first,now)
          let last = try XCTUnwrap(savings.periods.last)
          XCTAssertEqual(last.records,2)
          XCTAssertEqual(last.counts.total,110)
          XCTAssertEqual(last.longRecords,0)
          XCTAssertEqual(last.longCounts.total,0)
        }
      }
      let savings = try Savings.load(archive,now)
      let prices = try checked(savings.comparison,FleetToolQuery(name:.savings))
      let all = try XCTUnwrap((prices["periods"] as? [Row])?.last)
      XCTAssertEqual(all["total"] as? Int,110)
      XCTAssertEqual(all["input"] as? Int,60)
      XCTAssertEqual(all["cached"] as? Int,34)
      XCTAssertEqual(all["output"] as? Int,16)
      let month = try FinanceCommand.run(["--json"],now:now,includeModeled:false)
      var selection = FleetToolQuery(name:.finance)
      selection.selections = ["--details":""]
      for result in [month,try checked(month,selection)] {
        let total = try XCTUnwrap(result["overall"] as? Row)
        XCTAssertEqual(total["records"] as? Int,3)
        XCTAssertEqual(total["total"] as? Int,200_209)
        XCTAssertEqual(total["localRecords"] as? Int,2)
        XCTAssertEqual(total["unpricedRecords"] as? Int,1)
        let costs = try XCTUnwrap(result["local"] as? Row)
        XCTAssertEqual(costs["tokens"] as? Int,110)
        XCTAssertEqual(costs["energyObservations"] as? Int,2)
        XCTAssertEqual(costs["energyRecords"] as? Int,1)
        XCTAssertEqual(costs["recordedWh"] as? Double,0.5)
        XCTAssertEqual(costs["energySource"] as? String,"partial-requests")
        let alternatives = try XCTUnwrap(costs["alternatives"] as? [Row])
        XCTAssertEqual(alternatives.count,ClaudePrice.list.count)
        XCTAssertTrue(alternatives.allSatisfy { $0["pricedRecords"] as? Int == 2 })
      }
    }
  }

  func testLMStudioLegacyAndFinalEventExtractOnlyRequestBoundData() throws {
    try isolated { _ in
      let legacy: Row = ["id":"v0","model":"demo","created":now-90,
        "usage":["prompt_tokens":128,"completion_tokens":21],
        "stats":["tokens_per_second":51.375,"time_to_first_token":0.111,"generation_time":0.998,
                 "stop_reason":"eosFound"] as Row,
        "model_info":["quant":"Q4_K_M","context_length":8192] as Row,
        "runtime":["name":"llama.cpp-mac-arm64-apple-metal","version":"1.3.0"]]
      let instance: Row = ["quantization":["name":"Q5_K_M"],"max_context_length":131072,
        "loaded_instances":[["id":"other","config":["context_length":16384]] as Row,
                            ["id":"demo-v1","config":["context_length":4096]] as Row]]
      let response: Row = ["response_id":"private-fixture-id","model_instance_id":"demo-v1",
        "output":[["type":"message","content":"private-fixture"]],
        "stats":["input_tokens":100,"total_output_tokens":30,"reasoning_output_tokens":10,
                 "tokens_per_second":38.125,"time_to_first_token_seconds":0.125,"model_load_time_seconds":1.2] as Row]
      let final: Row = ["type":"chat.end","timestamp":now-10,"result":response,"agentmeter":["instance":instance]]
      let progress: Row = ["type":"model_load.end","timestamp":now-12,"id":"loading","model_instance_id":"demo-v1"]
      let saved = try ingest([legacy,progress,final,final],expected:2)
      XCTAssertEqual(saved.first?.counts.telemetry?["ttft-ms"],111)
      XCTAssertEqual(saved.first?.counts.telemetry?["finish-code"],1)
      XCTAssertEqual(saved.first?.counts.telemetry?["reported-tps"],51_375)
      XCTAssertNil(saved.first?.counts.telemetry?["eval-ms"])
      XCTAssertEqual(saved.last?.counts.total,130)
      let v0 = try first(query(["--model","demo"]))
      XCTAssertEqual(v0["backend"] as? String,"llama.cpp-mac-arm64-apple-metal")
      XCTAssertEqual(v0["runtimeVersion"] as? String,"1.3.0")
      XCTAssertEqual(v0["contextTokens"] as? Int,8192)
      XCTAssertEqual(v0["quantization"] as? String,"Q4_K_M")
      XCTAssertEqual(try metric("reported-tps",v0)["p50"] as? Double,51.375)
      XCTAssertTrue(v0["weightedDecodeTPS"] is NSNull)
      let v1 = try first(query(["--runtime","lmstudio","--state","cold"]))
      XCTAssertEqual(v1["model"] as? String,"demo-v1")
      XCTAssertEqual(v1["contextTokens"] as? Int,4096)
      XCTAssertEqual(v1["quantization"] as? String,"Q5_K_M")
      XCTAssertEqual(try metric("load-ms",v1)["p50"] as? Double,1200)
      XCTAssertEqual(try metric("ttft-ms",v1)["p50"] as? Double,125)
    }
  }

  func testStreamProgressIsNotAnotherRequestAndFractionalLatenciesRoundTrip() throws {
    try isolated { _ in
      func result(_ id:String, delay:Double) -> Row {
        let stats:Row = ["input_tokens":12,"total_output_tokens":6,"tokens_per_second":18.625,
                         "time_to_first_token_seconds":delay/1_000,"model_load_time_seconds":0.000125]
        return ["model_instance_id":"demo","response_id":id,"created":now-10,
                "stats":stats,"duration_ms":1.625,"agentmeter":["queue_ms":0.375]]
      }
      let events = ["prompt_processing.start","prompt_processing.progress","prompt_processing.end",
                    "model_load.progress","reasoning.delta","tool_call.arguments","message.end"]
      var records = events.enumerated().map { index,event -> Row in
        var row = result("intermediate-\(index)",delay:0.75)
        row["type"] = event
        row["progress"] = Double(index % 3) / 2
        return row
      }
      let final:Row = ["type":"chat.end","result":result("finished",delay:0.125)]
      records += [final,final,result("second",delay:0.625)]
      let saved = try ingest(records,expected:2)
      XCTAssertEqual(saved.map { $0.counts.total },[18,18])
      XCTAssertEqual(saved.compactMap { $0.counts.telemetry?["ttft-ms"] }.sorted(),[0,1])
      XCTAssertEqual(saved.compactMap { $0.counts.telemetry?["ttft-nanos"] }.sorted(),[125_000,625_000])
      var selection = FleetToolQuery(name:.lab)
      selection.selections = ["--details":""]
      let range = try XCTUnwrap(selection.interval(at:now))
      func date(_ time:Int) -> String { ISO8601DateFormatter().string(from:Date(timeIntervalSince1970:Double(time))) }
      let report = try query(["--since",date(range.lowerBound),"--until",date(range.upperBound)])
      let exported = try FleetProjection(query:selection,key:[UInt8](repeating:42,count:32)).project(report)
      let managed = try FleetToolReports.checked(selection,exported,at:now)
      for row in [try first(report),try first(managed)] {
        XCTAssertEqual(row["completed"] as? Int,2)
        XCTAssertEqual(try metric("ttft-ms",row)["p50"] as? Double,0.125)
        XCTAssertEqual(try metric("ttft-ms",row)["p95"] as? Double,0.625)
        XCTAssertEqual(try metric("load-ms",row)["p50"] as? Double,0.125)
        XCTAssertEqual(try metric("queue-ms",row)["p50"] as? Double,0.375)
        XCTAssertEqual(try metric("total-ms",row)["p50"] as? Double,1.625)
        XCTAssertEqual(try metric("reported-tps",row)["p50"] as? Double,18.625)
        XCTAssertEqual(row["meanReportedTPS"] as? Int,19)
        XCTAssertTrue(row["weightedDecodeTPS"] is NSNull)
        let bin = try XCTUnwrap((row["timeline"] as? [Row])?.first)
        XCTAssertEqual(bin["ttft-msKnown"] as? Int,2)
        XCTAssertEqual(bin["ttft-ms"] as? Double,0.375)
      }
    }
  }

  func testLatencyThresholdUsesFractionalMeasurementsAndAComparableBaseline() {
    func result(_ old:[String:Int],_ new:[String:Int],_ metric:String = "ttft-ms") -> (summary:Row,state:String) {
      let pair = LabPair()
      for i in 0..<8 {
        pair.before.add(time:i,evidence:nil,counts:Counts(output:10,telemetry:old))
        pair.after.add(time:i+10,evidence:nil,counts:Counts(output:10,telemetry:new))
      }
      return pair.comparison(metric,partial:false)
    }
    let old = ["ttft-ms":200,"ttft-nanos":490_000]
    let new = ["ttft-ms":250,"ttft-nanos":510_000]
    XCTAssertEqual(result(old,new).state,"no-signal")
    XCTAssertEqual(result(["ttft-ms":200],["ttft-ms":250]).state,"slower")
    // 200.008 × 1.25 and (10 / 33) × 0.8 are not exact in binary.
    let border = ["ttft-ms":200,"ttft-nanos":8_000]
    XCTAssertEqual(result(border,["ttft-ms":250,"ttft-nanos":10_000]).state,"slower")
    XCTAssertEqual(result(border,["ttft-ms":250,"ttft-nanos":9_999]).state,"no-signal")
    XCTAssertEqual(result(["eval-ms":33],["eval-ms":41,"eval-nanos":250_000],"decode-tps").state,"slower")
    XCTAssertEqual(result(["eval-ms":33],["eval-ms":41,"eval-nanos":249_999],"decode-tps").state,"no-signal")
    let zero = result(["ttft-ms":0],["ttft-ms":60])
    XCTAssertTrue(zero.summary["medianChangePct"] is NSNull)
    XCTAssertEqual(zero.state,"insufficient")
    XCTAssertEqual(result(["ttft-ms":0,"ttft-nanos":500_000],new).state,"insufficient")
  }

  func testLlamaNativeCompletionAndOpenAICompatibleDurationsStayPaired() throws {
    try isolated { _ in
      let timed: Row = ["prompt_n":20,"cache_n":30,"prompt_ms":100,"predicted_n":10,"predicted_ms":200]
      let native: Row = ["id":"first","model":"demo","created":now-100,
        "stop":true,"stop_type":"limit","tokens_evaluated":50,"tokens_predicted":10,"tokens_cached":59,"timings":timed,
        "generation_settings":["n_ctx":8192],"prompt":"private-fixture"]
      var unfinished = native
      unfinished["stop"] = false
      var zero = native
      zero["created"] = now-90
      zero["id"] = "zero"
      zero["timings"] = ["prompt_n":20,"cache_n":30,"prompt_ms":0.2,"predicted_n":10,"predicted_ms":0] as Row
      var missing = native
      missing["id"] = "missing"
      missing["created"] = now-80
      missing["timings"] = ["prompt_n":20,"cache_n":30,"predicted_n":10]
      let openai: Row = ["id":"compatible","model":"demo-2","created":now-10,"system_fingerprint":"b4200-abcdef12",
        "time_to_first_token_ms":11.6,
        "usage":["prompt_tokens":50,"prompt_tokens_details":["cached_tokens":30],"completion_tokens":10] as Row,
        "timings":["prompt_n":20,"prompt_ms":100,"predicted_n":11,"predicted_ms":150]]
      let saved = try ingest([unfinished,native,missing,zero,openai],expected:4)
      for fact in saved {
        XCTAssertEqual(fact.counts.total,60)
        XCTAssertEqual(fact.counts.cached,30)
        XCTAssertTrue(fact.counts.cacheObserved)
      }
      XCTAssertEqual(saved.last?.counts.lab?.runtimeVersion,"b4200-abcdef12")
      XCTAssertEqual(saved.first?.counts.telemetry?["finish-code"],2)
      XCTAssertEqual(saved.last?.counts.telemetry?["ttft-ms"],12)
      XCTAssertEqual(try first(query(["--model","demo-2"]))["timingConflicts"] as? Int,1)
      XCTAssertEqual(saved.last.flatMap { LabEvidence.prefillTPS($0.counts) },200)
      XCTAssertNil(saved.last.flatMap { LabEvidence.decodeTPS($0.counts) })
      let group = try first(query(["--model","demo"]))
      XCTAssertEqual(group["contextTokens"] as? Int,8192)
      XCTAssertEqual(try metric("prefill-ms",group)["samples"] as? Int,2)
      XCTAssertEqual(try metric("prefill-ms",group)["p50"] as? Double,0.2)
      XCTAssertEqual(try metric("eval-ms",group)["samples"] as? Int,2)
      XCTAssertEqual(try metric("decode-tps",group)["samples"] as? Int,1)
      XCTAssertEqual(try metric("prefill-tps",group)["timedTokens"] as? Int,40)
      XCTAssertEqual(try metric("prefill-tps",group)["durationMS"] as? Double,100.2)
      XCTAssertEqual(group["weightedPrefillTPS"] as? Int,399)
      XCTAssertEqual(try metric("decode-tps",group)["timedTokens"] as? Int,10)
      XCTAssertEqual(group["weightedDecodeTPS"] as? Int,50)
    }
  }

  func testFractionalPhaseTimesSurviveReplayTimelineAndManagedProjection() throws {
    try isolated { _ in
      var a = ollama("a",ago:5), b = ollama("b",ago:4)
      a["eval_count"] = 1
      a["eval_duration"] = 400_000
      b["eval_count"] = 2
      b["eval_duration"] = 600_000
      a["prompt_eval_duration"] = 500_000
      b["prompt_eval_duration"] = 625_000
      let saved = try ingest([a,b,a],expected:2)
      let one = try XCTUnwrap(saved.first?.counts)
      let two = try XCTUnwrap(saved.last?.counts)
      XCTAssertEqual(one.telemetry?["eval-ms"],0)
      XCTAssertEqual(two.telemetry?["eval-ms"],1)
      XCTAssertEqual(one.telemetry?["eval-nanos"],400_000)
      XCTAssertEqual(two.telemetry?["eval-nanos"],600_000)
      XCTAssertEqual(LabEvidence.decodeTPS(one),2_500)
      XCTAssertEqual(try XCTUnwrap(LabEvidence.decodeTPS(two)),10_000.0/3,accuracy:1e-9)
      XCTAssertEqual(TimedTokens(prefill:false,counts:two)?.rate,3_333)
      var summary = Report.Values()
      summary.add(one,profile:true)
      summary.add(two,profile:true)
      XCTAssertEqual(summary.value("decode-tps"),3_000)
      XCTAssertEqual(summary.known("decode-tps"),2)
      XCTAssertEqual(summary.value("prefill-tps"),35_556)
      let q = FleetToolQuery(name:.lab)
      let range = try XCTUnwrap(q.interval(at:now))
      func date(_ time:Int) -> String { ISO8601DateFormatter().string(from: Date(timeIntervalSince1970:Double(time))) }
      let report = try query(["--since",date(range.lowerBound),"--until",date(range.upperBound)])
      let rendered = LabCommand.table(report)
      XCTAssertTrue(rendered.contains("40 timed tok / 1.125 ms"))
      let local = try first(report)
      let timeline = try XCTUnwrap((local["timeline"] as? [Row])?.first)
      XCTAssertEqual(timeline["prefill-tps"] as? Int,35_556)
      XCTAssertEqual(timeline["decode-tpsKnown"] as? Int,2)
      let exported = try FleetProjection(query:q,key:[UInt8](repeating:42,count:32)).project(report)
      let managed = try first(FleetToolReports.checked(q,exported,at:now))
      for row in [local,managed] {
        XCTAssertEqual(row["requests"] as? Int,2)
        XCTAssertEqual(row["weightedDecodeTPS"] as? Int,3_000)
        XCTAssertEqual(row["weightedPrefillTPS"] as? Int,35_556)
        let speeds = try metric("prefill-tps",row)
        XCTAssertEqual(speeds["durationMS"] as? Double,1.125)
        XCTAssertEqual(speeds["timedTokens"] as? Int,40)
        XCTAssertEqual(speeds["weightedTPS"] as? Int,35_556)
        XCTAssertEqual(try metric("eval-ms",row)["p50"] as? Double,0.4)
        XCTAssertEqual(try metric("eval-ms",row)["p95"] as? Double,0.6)
      }
    }
  }

  func testOnlyMatchingPreciseDurationsSupplyRates() throws {
    XCTAssertEqual(preciseTimedRate(2,1,-400_000),3_333)
    XCTAssertEqual(preciseTimedRate(1,0,400_000),2_500)
    XCTAssertEqual(preciseTimedRate(1,1,-500_000),2_000)
    XCTAssertEqual(preciseTimedRate(1,0,1),1_000_000_000)
    XCTAssertEqual(preciseTimedRate(1,0,0),-1)
    XCTAssertEqual(preciseTimedRate(1,0,-1),-1)
    XCTAssertEqual(preciseTimedRate(1,1,-1_000_000),-1)
    XCTAssertEqual(preciseTimedRate(1,Int64.max,1),-1)
    XCTAssertEqual(preciseTimedRate(.max,.max,0),1_000)
    XCTAssertEqual(preciseTimedRate(1,400,0),3)
    let legacy = Counts(output:10,telemetry:["eval-ms":125])
    XCTAssertEqual(LabEvidence.decodeTPS(legacy),80)
    for pair in [(0,0),(0,500_000),(1,-1),(1,1_000_000),(86_400_000,1)] {
      let malformed = Counts(output:1,telemetry:["eval-ms":pair.0,"eval-nanos":pair.1])
      XCTAssertNil(LabEvidence.decodeTPS(malformed))
    }
    try isolated { _ in
      let metrics:Row = ["queue_time_ms":0,"time_to_first_token_ms":2.0,
                         "generation_time_ms":0.375,"mean_itl_ms":0.125]
      let completed:Row = ["id":"v","created":now-3,"model":"test",
                           "usage":["prompt_tokens":10,"completion_tokens":4],"metrics":metrics]
      var failed = completed, batch = completed, single = completed
      failed["id"] = "f"
      failed["status"] = "failed"
      batch["id"] = "b"
      batch["n"] = 2
      single["id"] = "s"
      single["usage"] = ["prompt_tokens":10,"completion_tokens":1]
      let saved = try ingest([completed,batch,failed,single],expected:4)
      XCTAssertEqual(saved.compactMap { $0.counts.telemetry?["eval-nanos"] },[375_000])
      XCTAssertEqual(saved.compactMap { LabEvidence.decodeTPS($0.counts) },[8_000])
      let row = try first(query())
      XCTAssertEqual(row["weightedDecodeTPS"] as? Int,8_000)
      XCTAssertEqual(try metric("decode-tps",row)["timedTokens"] as? Int,3)
      XCTAssertEqual(try metric("decode-tps",row)["durationMS"] as? Double,0.375)
    }
  }

  func testAmbiguousInventoryAndContradictoryLabelsStayUnknown() throws {
    let duplicate: Row = ["id":"served","config":["context_length":4096]]
    let instance: Row = ["quantization":["name":"Q5_K_M"],"max_context_length":131072,
                         "loaded_instances":[duplicate,duplicate]]
    let meta: Row = ["instance":instance,"state":"warm"]
    var sample: Row = ["model_instance_id":"served","stats":["model_load_time_seconds":1.4],"agentmeter":meta]
    let lm = try XCTUnwrap(LabEvidence.parse(sample))
    XCTAssertNil(lm.context)
    XCTAssertNil(lm.quantization)
    XCTAssertNil(lm.state)
    sample["agentmeter"] = ["runtime":"llama.cpp"]
    XCTAssertNil(LabEvidence.parse(sample))
    let card: Row = ["id":"other","max_model_len":4096]
    let server: Row = ["version":"https://private-fixture.invalid"]
    sample = ["model":"served","agentmeter":["runtime":"vllm","instance":card,"server":server] as Row,
              "metrics":["time_to_first_token_ms":150,"time_to_first_content_token_ms":120]]
    let vllm = try XCTUnwrap(LabEvidence.parse(sample))
    XCTAssertNil(vllm.runtimeVersion)
    XCTAssertNil(vllm.context)
    XCTAssertNil(vllm.firstContentMS)
    XCTAssertNil(LabEvidence.parse(["model":"served","system_fingerprint":"b4102-12345678"]))
  }

  func testVLLMStreamQueueAndFailuresNeverInflateRateSamples() throws {
    try isolated { _ in
      let usage: Row = ["input_tokens":32,"output_tokens":21]
      let metrics: Row = ["time_to_first_token_ms":80.0,"time_to_first_content_token_ms":160.5,
                          "generation_time_ms":200,"queue_time_ms":8,"mean_itl_ms":10,"tokens_per_second":75]
      let metadata: Row = ["server":["version":"0.18.2"],"instance":["id":"demo","max_model_len":4096,
                                                                      "root":"private-fixture"] as Row]
      let response: Row = ["id":"completed","model":"demo","created_at":now-30,"status":"completed",
                           "usage":usage,"metrics":metrics,"output":[["text":"private-fixture"]]]
      let stream: Row = ["type":"response.completed","response":response,"agentmeter":metadata]
      var batch = response
      batch["agentmeter"] = metadata
      batch["id"] = "multi"
      batch["n"] = 2
      var partial = response
      partial["id"] = "failure"
      partial["status"] = "failed"
      partial["error"] = ["code":"out_of_memory","message":"private-fixture"]
      let failed: Row = ["type":"response.failed","response":partial,"agentmeter":metadata]
      var pending = response
      pending["status"] = "in_progress"
      let error: Row = ["created":now-3,"id":"runtime-lost","agentmeter":["runtime":"vllm"],
                        "status":"error","error":"private-fixture"]
      let saved = try ingest([pending,stream,batch,failed,error],expected:3)
      XCTAssertEqual(saved.compactMap { LabEvidence.decodeTPS($0.counts) },[100])
      let result = try query(["--runtime","vllm"])
      let row = try XCTUnwrap((result["rows"] as? [Row])?.first { $0["model"] as? String == "demo" })
      XCTAssertEqual(row["requests"] as? Int,3)
      XCTAssertEqual(row["multipleStreams"] as? Int,1)
      XCTAssertEqual(row["completed"] as? Int,2)
      XCTAssertEqual(row["outOfMemory"] as? Int,1)
      XCTAssertEqual(row["runtimeVersion"] as? String,"0.18.2")
      XCTAssertEqual(row["contextTokens"] as? Int,4096)
      XCTAssertEqual(try metric("first-content-ms",row)["p50"] as? Double,160.5)
      XCTAssertEqual(try metric("inter-token-ms",row)["p50"] as? Double,10)
      XCTAssertEqual(try metric("ttft-ms",row)["p50"] as? Double,80)
      XCTAssertEqual(try metric("queue-ms",row)["p50"] as? Double,8)
      let speed = try metric("decode-tps",row)
      XCTAssertEqual(speed["timedTokens"] as? Int,20)
      XCTAssertEqual(speed["durationMS"] as? Int,200)
      XCTAssertEqual(speed["samples"] as? Int,1)
      XCTAssertEqual(speed["weightedTPS"] as? Int,100)
      let runtime = try XCTUnwrap((result["rows"] as? [Row])?.first { $0["model"] is NSNull })
      XCTAssertEqual(runtime["failures"] as? Int,1)
    }
  }

  func testWrappedBatchKeepsUsageWithoutPerStreamRates() throws {
    try isolated { _ in
      let response:Row = ["id":"batch","model":"demo","created_at":now-10,"n":1,
        "usage":["input_tokens":4,"output_tokens":6],
        "metrics":["time_to_first_token_ms":3,"generation_time_ms":10,"queue_time_ms":8,"mean_itl_ms":2]]
      let stream:Row = ["type":"response.completed","response":response,"prompt":[[1,2],[3,4]]]
      let terminal = try XCTUnwrap(LabResponse.terminal(stream))
      XCTAssertNil(terminal["prompt"])
      XCTAssertTrue(LabResponse.multipleStreams(terminal))
      let saved = try ingest([stream],expected:1)
      XCTAssertEqual(saved.first?.counts.total,10)
      let group = try first(query())
      XCTAssertEqual(group["multipleStreams"] as? Int,1)
      XCTAssertTrue(group["weightedDecodeTPS"] is NSNull)
      XCTAssertNil((group["metrics"] as? [String:Row])?["ttft-ms"])
    }
  }

  func testModelUpgradeRegressionExcludesInconsistentSettingsAndOtherHosts() throws {
    try isolated { _ in
      var records = [Row]()
      for i in 0..<10 {
        records.append(ollama("prior-\(i)",ago:500+i))
        records.append(ollama("next-\(i)",ago:100+i,revision:"b",elapsed:400))
      }
      let changes: [(String,Any)] = [("context_tokens",8192), ("quantization","FP16"),
        ("backend","different"), ("host_id","eeeeeeeeeeeeeeee"), ("runtime_version","0.20.0"),
        ("instance",["model":"another-model","digest":String(repeating:"b",count:64)])]
      for (i,change) in changes.enumerated() {
        var item = ollama("mismatch-\(i)",ago:30+i,revision:"b",elapsed:100)
        var meta = try XCTUnwrap(item["agentmeter"] as? Row)
        meta[change.0] = change.1
        item["agentmeter"] = meta
        records.append(item)
      }
      _ = try ingest(records,expected:records.count)
      let result = try query(["compare","--vary","model","--before",String(repeating:"a",count:64),
                              "--after",String(repeating:"b",count:64)])
      XCTAssertEqual(result["matches"] as? Int,1)
      XCTAssertEqual(result["unmatchedRequests"] as? Int,changes.count)
      let matched = try first(result)
      XCTAssertEqual(matched["assessment"] as? String,"slower")
      XCTAssertEqual(matched["afterRequests"] as? Int,10)
      let rate = try metric("decode-tps",matched)
      XCTAssertEqual(rate["medianChangePct"] as? Double,-50)
      XCTAssertEqual((rate["before"] as? Row)?["timedTokens"] as? Int,100)
      XCTAssertEqual((rate["after"] as? Row)?["durationMS"] as? Int,4000)
    }
  }
}
