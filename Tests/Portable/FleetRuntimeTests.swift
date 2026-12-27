import Foundation
import XCTest
@testable import AgentMeterEngine

final class FleetRuntimeTests: XCTestCase {
  func testNativeTransportReceivesOnlyBoundedTypedRequests() throws {
    var calls = [Int]()
    func invoke(_ action:String, _ body:Data?, result:Int32 = 2) throws -> Data {
      try FleetRuntime.nativeRequest(action,body:body) { operation, input, size, output, capacity in
        calls.append(Int(operation.rawValue))
        XCTAssertEqual(size,body?.count ?? 0)
        if let body, let input { XCTAssertEqual(Data(bytes:input,count:size),body) }
        XCTAssertEqual(capacity,1_048_576)
        output?[0] = 123
        output?[1] = 125
        return result
      }
    }
    let json = Data("{}".utf8)
    XCTAssertThrowsError(try invoke("list",json))
    XCTAssertThrowsError(try invoke("load",nil))
    XCTAssertThrowsError(try invoke("unload",Data()))
    XCTAssertThrowsError(try invoke("load",Data(count:4097)))
    XCTAssertThrowsError(try invoke("generate",json))
    XCTAssertEqual(calls,[])
    XCTAssertEqual(try invoke("list",nil),json)
    XCTAssertEqual(try invoke("load",json),json)
    XCTAssertEqual(try invoke("unload",json),json)
    XCTAssertThrowsError(try invoke("list",nil,result:0))
    XCTAssertThrowsError(try invoke("load",json,result:1_048_577))
    XCTAssertEqual(calls,[1,2,3,1,2])
  }

  private final class Broker {
    let now: Int
    let machine: String
    var loaded = false
    var failedReadback = false
    var draining = false
    var permit = FleetID.make()
    var calls = [String]()

    init(now: Int, machine: String) { self.now = now; self.machine = machine }

    var runtime: FleetRuntime {
      FleetRuntime(lease: { [self] in
        FleetRuntime.Evidence(schema:1, machineID:machine, lease:permit, runtime:"lmstudio",
                              operation:loaded ? "unload" : "load", model:"demo/model",
                              instance:loaded ? "demo/model:1" : nil, context:4096,
                              admissionClosed:true, inFlight:draining ? 1 : 0, queued:0,
                              affected:["editor"], availableBytes:100_000, requiredBytes:90_000,
                              issued:now, expires:now+120)
      },exchange: { [self] operation, body in
        calls.append(operation)
        switch operation {
        case "list":
          XCTAssertNil(body)
          if failedReadback && loaded { throw FleetRuntime.unreachable }
          let instances = loaded ? #"[{"id":"demo/model:1","config":{"context_length":4096}}]"# : "[]"
          return Data(#"{"models":[{"key":"demo/model","size_bytes":80000,"loaded_instances":\#(instances)}]}"#.utf8)
        case "load":
          let request = try JSONSerialization.jsonObject(with:XCTUnwrap(body)) as? [String:Any]
          XCTAssertEqual(request?["model"] as? String,"demo/model")
          XCTAssertEqual(request?["context_length"] as? Int,4096)
          XCTAssertNil(request?["prompt"])
          loaded = true
          return Data(#"{"instance_id":"demo/model:1","status":"loaded"}"#.utf8)
        case "unload":
          let request = try JSONSerialization.jsonObject(with:XCTUnwrap(body)) as? [String:String]
          XCTAssertEqual(request,["instance_id":"demo/model:1"])
          loaded = false
          return Data(#"{"instance_id":"demo/model:1"}"#.utf8)
        default: XCTFail("Unexpected endpoint"); throw FleetRuntime.blocked
        }
      })
    }
  }

  private func withAuthorizedBroker(_ test: (Broker) throws -> Void) throws {
    try FleetFixtures.isolated {
      let now = epoch()
      let id = try XCTUnwrap(FleetControlCommand.run(["identity","--apply"],now:now)["machineID"] as? String)
      _ = try FleetControlCommand.run(["grant","self","--role","operator","--allow","runtime","--apply"],now:now)
      try test(Broker(now:now,machine:id))
    }
  }

  func testInterlockReadbackAndScopedRecovery() throws {
    try withAuthorizedBroker { broker in
      func call(_ args: [String]) throws -> [String:Any] {
        try FleetExchange.execute(FleetControlCommand.Options(args),now:broker.now,runtime:broker.runtime)
      }
      let preview = ["preview","@local","load","demo/model"]
      broker.draining = true
      XCTAssertThrowsError(try call(preview))
      XCTAssertEqual(broker.calls,[])
      broker.draining = false
      let ticket = try XCTUnwrap(call(preview)["request"] as? String)
      XCTAssertEqual(broker.calls,["list"])
      let applied = try call(["apply","@local",ticket,"--apply"])
      XCTAssertEqual(applied["instance"] as? String,"demo/model:1")
      XCTAssertEqual(applied["phase"] as? String,"verified")
      XCTAssertEqual(broker.calls,["list","list","load","list"])
      XCTAssertThrowsError(try call(["preview","@local","unload","different"]))
      XCTAssertThrowsError(try call(["recover","@local",ticket]))
      XCTAssertTrue(broker.loaded)
      broker.permit = FleetID.make()
      let rollback = try XCTUnwrap(call(["recover","@local",ticket])["request"] as? String)
      let result = try call(["apply","@local",rollback,"--apply"])
      XCTAssertEqual(result["phase"] as? String,"verified")
      XCTAssertFalse(broker.loaded)
      XCTAssertEqual(broker.calls.filter { $0 == "unload" }.count,1)
      let audit = try FleetControlCommand.run(["audit"],now:broker.now)
      let data = String(decoding:try JSONSerialization.data(withJSONObject:audit),as:UTF8.self)
      XCTAssertFalse(data.contains("demo/model"))
      XCTAssertFalse(data.contains("editor"))
      XCTAssertFalse(data.contains(home.path))
    }
  }

  func testLeaseExpiryChangedLeaseAndNoRetryAfterUncertainResponse() throws {
    try withAuthorizedBroker { broker in
      func call(_ args: [String], delta: Int = 0) throws -> [String:Any] {
        try FleetExchange.execute(FleetControlCommand.Options(args),now:broker.now+delta,runtime:broker.runtime)
      }
      let load = ["preview","@local","load","demo/model"]
      XCTAssertThrowsError(try call(load,delta:100))
      XCTAssertTrue(broker.calls.isEmpty)
      let first = try XCTUnwrap(call(load)["request"] as? String)
      broker.permit = FleetID.make()
      XCTAssertThrowsError(try call(["apply","@local",first,"--apply"]))
      XCTAssertFalse(broker.loaded)
      let second = try XCTUnwrap(call(load)["request"] as? String)
      broker.failedReadback = true
      let outcome = try call(["apply","@local",second,"--apply"])
      XCTAssertEqual(outcome["phase"] as? String,"uncertain")
      XCTAssertEqual(outcome["applied"] as? Bool,false)
      XCTAssertThrowsError(try call(["apply","@local",second,"--apply"]))
      XCTAssertThrowsError(try call(["recover","@local",second]))
      XCTAssertEqual(broker.calls.filter { $0 == "load" }.count,1)
    }
  }

  func testUpdateSlotRequiresExactReceiptAndRegularFiles() throws {
    #if !os(Windows)
    try FleetFixtures.isolated {
      let slot = FleetUpdate.slot("1.0.0",root:home)
      let bin = home.appendingPathComponent(".local/bin")
      try fm.createDirectory(at:bin,withIntermediateDirectories:true)
      try fm.createDirectory(at:slot.appendingPathComponent("lib"),withIntermediateDirectories:true)
      XCTAssertThrowsError(try FleetUpdate.files(version:"1.0.0",root:home))
      let receipt = Data(#"{"schema":1,"product":"AgentMeter","platform":"linux-x86_64","control":1,"version":"1.0.0"}"#.utf8)
      try receipt.write(to:slot.appendingPathComponent("release.json"))
      for rel in ["agentmeter","lib/agentmeter"] {
        let file = slot.appendingPathComponent(rel)
        try Data("synthetic, never launched".utf8).write(to:file)
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:file.path)
      }
      let link = bin.appendingPathComponent("agentmeter")
      try fm.createSymbolicLink(at:link,withDestinationURL:slot.appendingPathComponent("agentmeter"))
      XCTAssertEqual(try FleetUpdate.selected(root:home),"1.0.0")
      XCTAssertEqual(try FleetUpdate.files(version:"1.0.0",root:home),["agentmeter","lib/agentmeter","release.json"])
      try fm.createSymbolicLink(at:slot.appendingPathComponent("alias"),withDestinationURL:bin)
      XCTAssertThrowsError(try FleetUpdate.files(version:"1.0.0",root:home))
      XCTAssertThrowsError(try FleetUpdate.files(version:"1.0.0/../host",root:home))
    }
    #endif
  }
}

extension FleetRuntimeTests {
  func testRuntimeClockAdvancingDuringPreflightStopsMutation() throws {
    try withAuthorizedBroker { broker in
      let owner = try XCTUnwrap(FleetPolicy.load()?.machineID)
      let request = FleetRequest(kind:.preview,id:FleetID.make(),actor:owner,target:owner,at:broker.now,
                                 change:FleetChange(operation:.load,value:"demo/model"))
      let preview = try FleetOperator.receive(request,boundActor:owner,now:broker.now,runtime:broker.runtime)
      let ticket = try XCTUnwrap(preview.ticket)
      XCTAssertEqual(ticket.expires,broker.now+85)
      let submit = FleetRequest(kind:.apply,id:request.id,actor:owner,target:owner,at:ticket.expires-1)
      var time: TimeInterval = 0
      let probe = FleetRuntime(lease:broker.runtime.lease) { op,data in
        if op == "list" { time += 4 }
        return try broker.runtime.exchange(op,data)
      }
      XCTAssertThrowsError(try FleetOperator.receive(submit,boundActor:owner,now:submit.at,
                                                     runtime:probe,uptime:{ time }))
      XCTAssertFalse(broker.loaded)
      XCTAssertFalse(broker.calls.contains("load"))
      let description = FleetDisplay.description(ticket.json,action:"preview")
      for label in ["Required permission","Available","Context","Recovery"] { XCTAssertTrue(description.contains(label)) }
    }
  }

  func testNoRecoveryAfterChangedRuntimeContextOrModel() throws {
    try withAuthorizedBroker { broker in
      func call(_ args: [String]) throws -> [String:Any] {
        try FleetExchange.execute(FleetControlCommand.Options(args),now:broker.now,runtime:broker.runtime)
      }
      let req = try XCTUnwrap(call(["preview","@local","load","demo/model"])["request"] as? String)
      _ = try call(["apply","@local",req,"--apply"])
      let target = try XCTUnwrap(FleetPolicy.load()?.machineID)
      let old = try FleetJournal(write:false).plan(req,binding:target)
      func evidence(_ model:String, _ n:Int) -> FleetEffect {
        .init(before:"loaded",after:"unloaded",recovery:.init(operation:.load,value:model),
              runtime:.init(schema:1,machineID:target,lease:FleetID.make(),runtime:"lmstudio",
                            operation:"unload",model:model,instance:"demo/model:1",context:n,
                            admissionClosed:true,inFlight:0,queued:0,affected:[],availableBytes:1000,
                            requiredBytes:500,issued:broker.now,expires:broker.now+120))
      }
      XCTAssertTrue(old.permitsRecovery(evidence("demo/model",4096)))
      XCTAssertFalse(old.permitsRecovery(evidence("other/model",4096)))
      XCTAssertFalse(old.permitsRecovery(evidence("demo/model",16384)))
      XCTAssertFalse(old.permitsRecovery(.init(before:"unknown",after:"loaded")))
    }
  }

  #if os(Linux) && arch(x86_64)
  func testApprovedStagedLauncherChangeAndRollbackWithoutExecutingSlots() throws {
    try FleetFixtures.isolated {
      let now = epoch()
      func call(_ args:[String]) throws -> [String:Any] { try FleetControlCommand.run(args,now:now) }
      _ = try call(["identity","--apply"])
      _ = try call(["grant","self","--role","administrator","--allow","update","--apply"])
      let bin = home.appendingPathComponent(".local/bin",isDirectory:true)
      try fm.createDirectory(at:bin,withIntermediateDirectories:true)
      let initial = "1.0.0", candidate = "1.0.1-alpha.1"
      for version in [initial,candidate] {
        let slot = FleetUpdate.slot(version,root:home)
        try fm.createDirectory(at:slot.appendingPathComponent("lib"),withIntermediateDirectories:true)
        let receipt = Data(#"{"schema":1,"product":"AgentMeter","platform":"linux-x86_64","control":1,"version":"\#(version)"}"#.utf8)
        try receipt.write(to:slot.appendingPathComponent("release.json"))
        for rel in ["agentmeter","lib/agentmeter"] {
          let file = slot.appendingPathComponent(rel)
          try Data("synthetic, never launched".utf8).write(to:file)
          try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:file.path)
        }
        let command = ["approve-update",version]
        let digest = try XCTUnwrap(call(command)["manifest"] as? String)
        XCTAssertThrowsError(try call(command+["--apply"]))
        _ = try call(command+["--apply","--manifest",digest])
      }
      try fm.createSymbolicLink(at:bin.appendingPathComponent("agentmeter"),
                                withDestinationURL:FleetUpdate.slot(initial,root:home).appendingPathComponent("agentmeter"))
      let plan = try XCTUnwrap(call(["preview","@local","activate",candidate])["request"] as? String)
      _ = try call(["apply","@local",plan,"--apply"])
      XCTAssertEqual(try FleetUpdate.selected(root:home),candidate)
      let undo = try XCTUnwrap(call(["recover","@local",plan])["request"] as? String)
      _ = try call(["apply","@local",undo,"--apply"])
      XCTAssertEqual(try FleetUpdate.selected(root:home),initial)
      let changed = try XCTUnwrap(call(["preview","@local","activate",candidate])["request"] as? String)
      try Data("different".utf8).write(to:FleetUpdate.slot(candidate,root:home).appendingPathComponent("lib/agentmeter"))
      XCTAssertThrowsError(try call(["apply","@local",changed,"--apply"]))
      XCTAssertEqual(try FleetUpdate.selected(root:home),initial)
    }
  }
  #endif
}
