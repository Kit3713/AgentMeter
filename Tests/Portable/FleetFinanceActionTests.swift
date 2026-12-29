import Foundation
import XCTest
@testable import AgentMeterEngine

final class FleetFinanceActionTests:XCTestCase {
  private let now = 1_798_000_000
  typealias Options = FleetControlCommand.Options

  @discardableResult
  private func manage(_ args:[String],_ offset:Int = 0) throws -> ObjectMap {
    try FleetControlCommand.run(args,now:now+offset)
  }

  private func privileged(_ scopes:String) throws {
    try manage(["identity","--apply"])
    try manage(["grant","self","--role","operator","--allow",scopes,"--apply"])
  }

  private func request(_ args:[String],_ offset:Int = 0) throws -> String {
    try XCTUnwrap(manage(args,offset)["request"] as? String)
  }

  private func grant(_ actor:String,_ caps:String) throws {
    try manage(["grant",actor,"--role","operator","--allow",caps,"--apply"])
  }

  private func enroll(_ target:String) throws {
    try manage(["enroll","studio","--id",target,"--channel","restricted","--role","operator","--apply"])
  }

  private func seed() throws {
    let value = FinanceSettings(allocations:["CX-private-session":.init(project:"private-alias",task:nil)],
      plans:[.init(id:"private-plan",accounts:["CX"],monthlyCents:1111)],
      bills:[.init(id:"private-bill",month:"2026-12",cents:2222)],
      local:.init(usdPerKWh:0.00000001,kWhByMonth:["2026-12":2.75],
                  hardware:.init(purchaseCents:3333,months:15,from:"2026-01")),
      budgets:[.init(basis:"api",limitCents:10020,warnPct:73.5),
               .init(basis:"api",limitCents:2499,warnPct:65,project:"private-alias")])
    try value.validate()
    try IndexDatabase.ensureDirectory(FinanceStore().directory)
    try FinanceFile.write(JSONEncoder().encode(value),to:FinanceSettings.file)
  }

  private func checkPrivate(_ response:FleetResponse) throws {
    let text = String(decoding:try JSONEncoder().encode(response),as:UTF8.self)
    for privateValue in ["private-","finance.json","finance-backups",".sqlite","allocations","budgets",
                         "kWhByMonth","purchaseCents","raw-command","/Users/","agentmeter-test"] {
      XCTAssertFalse(text.contains(privateValue),privateValue)
    }
  }

  func testOnlyTypedCostsCanonicalWarningsAndNoPaths() throws {
    for raw in ["0.01","5","1.2","1.00","1000000000","off","100.00@80","1.23@25.25"] {
      XCTAssertTrue(FleetChange(operation:.apiBudget,value:raw).valid,raw)
    }
    for raw in ["0","0.00","0.00000001","0.123456","10000","off"] {
      XCTAssertTrue(FleetChange(operation:.powerRate,value:raw).valid,raw)
    }
    let unsafe = ["---","1x","--apply"," 10","-1","NaN","inf","0.","+2","/private-name",
                  "10;/path","1,3","01","..","1\n",String(repeating:"7",count:1024)]
    for raw in unsafe + ["0","0.00","0.001","1000000000.01","off@75","2@50","1.00@0",
                         "1.00@101","1.00@80.0","1.00@NaN","1.00@1@2","2.00@"] {
      XCTAssertFalse(FleetChange(operation:.apiBudget,value:raw).valid,raw)
    }
    for raw in unsafe + ["1.00@50","10001","10000.00000000000001","1e3","1E-5","-0.0"] {
      XCTAssertFalse(FleetChange(operation:.powerRate,value:raw).valid,raw)
    }
    for op in [FleetChange.Operation.pollIncidents,.backupIndex,.updateIndex] {
      XCTAssertTrue(FleetChange(operation:op).valid)
      for raw in ["","0","--apply","/private/folder","--backup","restore","retention","--fleet"] {
        XCTAssertFalse(FleetChange(operation:op,value:raw).valid)
      }
    }
    let change = FleetChange(operation:.apiBudget,value:"99")
    var effect = FleetEffect(before:"off",after:"99.00",recovery:.init(operation:.apiBudget,value:"off"))
    XCTAssertFalse(effect.valid(for:change))
    effect.financeRevision = FleetID.make()
    XCTAssertTrue(effect.valid(for:change))
    effect.recovery = .init(operation:.powerRate,value:"off")
    XCTAssertFalse(effect.valid(for:change))
    effect.recovery = .init(operation:.apiBudget,value:"off")
    let forged = FleetEffect(before:"off",after:"99.00@100",recovery:effect.recovery,financeRevision:FleetID.make())
    XCTAssertFalse(forged.valid(for:change))
    effect.financeRevision = "private-value"
    XCTAssertFalse(effect.valid(for:change))
  }

  func testHardwareAndIndexInputsAreBoundedAndRecoverable() throws {
    for invalid in ["1200/0/2026-12","200/601/2026-10","100/12/2026-13","1.11/12/2026-03/-1",
                    "1/12/2026-03/101","2/36/2026-01/NaN","1000000000.01/24/2026-01",
                    "25.00@1/12/2026-03","1/2/2026-01/10/extra","off/12/2025-11","1/01/2026-09"] {
      XCTAssertFalse(FleetChange(operation:.hardwareCost,value:invalid).valid,invalid)
    }
    for invalid in ["0001","0","30001","-1","1.0","500ms"] {
      XCTAssertFalse(FleetChange(operation:.updateIndex,value:invalid).valid,invalid)
    }
    for value in ["1","1500","30000"] {
      let op = FleetChange(operation:.updateIndex,value:value)
      let preview = try FleetFinanceAction.preview(op,now:now)
      XCTAssertTrue(preview.valid(for:op))
      XCTAssertTrue(preview.after.contains(value + " ms"))
    }
    try FleetDetailFixture.paired(now:now) { remote,actor,target,send in
      try enroll(target)
      try EngineContext.$active.withValue(remote) {
        try seed()
        try grant(actor,"costs")
      }
      func call(_ args:[String],_ offset:Int) throws -> ObjectMap {
        try FleetExchange.execute(Options(args),now:now+offset,transport:{ channel,request in
          let response = try send(channel,request)
          try self.checkPrivate(response)
          return response
        })
      }
      func apply(_ review:ObjectMap,_ offset:Int) throws -> String {
        let id = try XCTUnwrap(review["request"] as? String)
        let result = try call(["apply","studio",id,"--apply"],offset)
        XCTAssertEqual(result["phase"] as? String,"verified")
        return id
      }
      func local() throws -> FinanceSettings.Local {
        try XCTUnwrap(EngineContext.$active.withValue(remote) { try FinanceSettings.load().local })
      }
      let hardware = ["preview","studio","hardware-cost"]
      let proposed = hardware + ["1200.15","36","2026-10","55.5"]
      XCTAssertThrowsError(try call(proposed,0))
      try EngineContext.$active.withValue(remote) { try grant(actor,"costs,costs-control") }
      XCTAssertThrowsError(try call(hardware+["200/12/2026-02"],1))
      let summary = try call(proposed,1)
      XCTAssertEqual(summary["before"] as? String,"33.33/15/2026-01/100")
      XCTAssertTrue(FleetDisplay.description(summary,action:"preview").contains("55.5%"))
      XCTAssertEqual(try local().hardware?.purchaseCents,3333)
      let originalRate = try local().usdPerKWh
      let id = try apply(summary,2)
      XCTAssertEqual(try local().hardware?.purchaseCents,120015)
      XCTAssertEqual(try local().hardware?.allocationPct,55.5)
      XCTAssertEqual(try local().hardware?.months,36)
      _ = try apply(call(["recover","studio",id],3),4)
      XCTAssertEqual(try local().hardware?.purchaseCents,3333)
      let removed = try apply(call(hardware+["off"],5),6)
      XCTAssertNil(try local().hardware)
      XCTAssertEqual(try local().usdPerKWh,originalRate)
      _ = try apply(call(["recover","studio",removed],7),8)
      XCTAssertEqual(try local().hardware?.purchaseCents,3333)
      _ = try apply(call(hardware+["0","600","2026-01"],9),10)
      XCTAssertEqual(try local().hardware?.purchaseCents,0)
      XCTAssertEqual(try local().hardware?.allocationPct,100)
    }
  }

  func testPollCooldownRequiresOneBoundedDurationAndMatchingPreview() throws {
    for value in ["60","61","900","3600","86400"] {
      let change = FleetChange(operation:.pollIncidents,value:value)
      XCTAssertTrue(change.valid)
      let local = try IncidentOptions(["poll","--cooldown",value],now:now)
      XCTAssertEqual(String(local.cooldown),value)
      var effect = try FleetFinanceAction.preview(change,now:now)
      XCTAssertTrue(effect.valid(for:change))
      XCTAssertEqual(effect.after,"One local poll with a \(value == "3600" ? "1 h" : value + " s") cooldown")
      XCTAssertFalse(effect.valid(for:.init(operation:.pollIncidents,value:"90")))
      effect.financeRevision = FleetID.make()
      XCTAssertFalse(effect.valid(for:change))
      XCTAssertEqual(FleetChange(operation:.updateIndex,value:value).valid,(Int(value) ?? 0) <= 30_000)
      XCTAssertFalse(FleetChange(operation:.backupIndex,value:value).valid)
    }
    for value in ["59","86401","-60","+60","060","60.0","60\n","--cooldown 60","1e2","120/extra"," 60",
                  "60 90",String(repeating:"0",count:200)] {
      let change = FleetChange(operation:.pollIncidents,value:value)
      XCTAssertFalse(change.valid,value)
      XCTAssertThrowsError(try FleetFinanceAction.preview(change,now:now))
    }
    let standard = try FleetFinanceAction.preview(.init(operation:.pollIncidents),now:now)
    XCTAssertEqual(standard.after,"One local poll with a 1 h cooldown")
  }

  func testPairedBudgetPreservesWarningAndProtectsOtherSettings() throws {
    try FleetDetailFixture.paired(now:now) { remote,actor,target,send in
      let wire:FleetExchange.Transport = { channel,request in
        let response = try send(channel,request)
        try self.checkPrivate(response)
        return response
      }
      func call(_ args:[String],_ offset:Int = 0) throws -> ObjectMap {
        try FleetExchange.execute(Options(args),now:now+offset,transport:wire)
      }
      func settings() throws -> FinanceSettings {
        try EngineContext.$active.withValue(remote) { try FinanceSettings.load() }
      }
      let change = ["preview","studio","api-budget","50.1"]
      XCTAssertThrowsError(try call(change))
      try enroll(target)
      try EngineContext.$active.withValue(remote) {
        try seed()
        try grant(actor,"costs")
      }
      XCTAssertThrowsError(try call(change))
      XCTAssertFalse(fm.fileExists(atPath:FinanceSettings.file.path))
      try EngineContext.$active.withValue(remote) { try grant(actor,"costs,costs-control") }
      XCTAssertThrowsError(try call(change,151))
      XCTAssertThrowsError(try call(["preview","studio","update-index"]))
      XCTAssertThrowsError(try call(["preview","studio","api-budget","40.00@79"]))
      let original = try call(change)
      XCTAssertEqual(original["before"] as? String,"100.20@73.5")
      XCTAssertEqual(original["after"] as? String,"50.10@73.5")
      XCTAssertEqual(original["required"] as? String,"costs-control")
      XCTAssertNil(original["financeRevision"])
      XCTAssertEqual(try settings().budgets?.first?.limitCents,10020)
      let id = try XCTUnwrap(original["request"] as? String)
      XCTAssertEqual(try call(["apply","studio",id,"--apply"],1)["phase"] as? String,"verified")
      XCTAssertThrowsError(try call(["apply","studio",id,"--apply"],2))
      XCTAssertEqual(try settings().budgets?.first?.limitCents,5010)
      let off = try XCTUnwrap(call(["preview","studio","api-budget","off"],3)["request"] as? String)
      _ = try call(["apply","studio",off,"--apply"],4)
      XCTAssertNil(try settings().budgets?.first { $0.project == nil })
      let inverse = try call(["recover","studio",off],5)
      XCTAssertEqual(inverse["value"] as? String,"50.10@73.5")
      let undo = try XCTUnwrap(inverse["request"] as? String)
      XCTAssertEqual(try call(["apply","studio",undo,"--apply"],6)["phase"] as? String,"verified")
      let restored = try settings()
      let global = try XCTUnwrap(restored.budgets?.first { $0.project == nil })
      XCTAssertEqual(global.limitCents,5010)
      XCTAssertEqual(global.warnPct,73.5)
      XCTAssertEqual(restored.budgets?.first { $0.project != nil }?.limitCents,2499)
      XCTAssertEqual(restored.allocations?["CX-private-session"]?.project,"private-alias")
      XCTAssertEqual(restored.bills?.first?.cents,2222)
      XCTAssertEqual(restored.plans?.first?.monthlyCents,1111)
      XCTAssertEqual(restored.local?.hardware?.purchaseCents,3333)
      XCTAssertEqual(try EngineContext.$active.withValue(remote) { try FinanceStore().backups().count },3)
      XCTAssertFalse(fm.fileExists(atPath:FinanceSettings.file.path))
      let pending = try XCTUnwrap(call(["preview","studio","power-rate","1"],7)["request"] as? String)
      try EngineContext.$active.withValue(remote) { _ = try manage(["deny",actor,"--apply"],8) }
      XCTAssertThrowsError(try call(["apply","studio",pending,"--apply"],9))
      XCTAssertEqual(try settings().local?.usdPerKWh,0.00000001)
    }
  }

  func testLocalZeroAbsentAndTinyRateUndoWithUnchangedHardware() throws {
    try FleetFixtures.isolated {
      try privileged("costs,costs-control")
      let preview = try request(["preview","@local","power-rate","0"])
      XCTAssertFalse(fm.fileExists(atPath:FinanceSettings.file.path))
      try manage(["apply","@local",preview,"--apply"],1)
      XCTAssertEqual(try FinanceSettings.load().local?.usdPerKWh,0)
      let inverse = try request(["recover","@local",preview],2)
      try manage(["apply","@local",inverse,"--apply"],3)
      XCTAssertNil(try FinanceSettings.load().local?.usdPerKWh)
      try seed()
      let clear = try request(["preview","@local","power-rate","off"],4)
      try manage(["apply","@local",clear,"--apply"],5)
      let cleared = try FinanceSettings.load().local
      XCTAssertNil(cleared?.usdPerKWh)
      XCTAssertEqual(cleared?.kWhByMonth?["2026-12"],2.75)
      XCTAssertEqual(cleared?.hardware?.months,15)
      let restore = try request(["recover","@local",clear],6)
      try manage(["apply","@local",restore,"--apply"],7)
      XCTAssertEqual(try FinanceSettings.load().local?.usdPerKWh,0.00000001)
      let local = try FinanceCommand.run(["set","--kwh-usd","off","--apply"],now:now+8)
      XCTAssertEqual(local["applied"] as? Bool,true)
      XCTAssertNil(try FinanceSettings.load().local?.usdPerKWh)
    }
  }

  func testFullFileRevisionExpiryAndExecutionPhaseAreRequired() throws {
    try FleetFixtures.isolated {
      try privileged("costs,costs-control")
      try seed()
      let id = try request(["preview","@local","api-budget","249.99"])
      let machine = try XCTUnwrap(FleetPolicy.load()?.machineID)
      var ticket = try FleetJournal(write:false).plan(id,binding:machine)
      XCTAssertThrowsError(try FleetFinanceAction.commit(ticket,now:now))
      ticket.phase = .executing
      XCTAssertThrowsError(try FleetFinanceAction.commit(ticket,now:ticket.expires))
      // The selected API budget remains identical while another field changes.
      _ = try FinanceCommand.run(["set","--kwh-usd","0.30","--apply"],now:now+1)
      let prior = try Data(contentsOf:FinanceSettings.file)
      let backups = try FinanceStore().backups()
      XCTAssertThrowsError(try FleetFinanceAction.commit(ticket,now:now+2))
      XCTAssertThrowsError(try manage(["apply","@local",id,"--apply"],3))
      XCTAssertEqual(try Data(contentsOf:FinanceSettings.file),prior)
      XCTAssertEqual(try FinanceStore().backups(),backups)
      XCTAssertEqual(try FinanceSettings.load().local?.usdPerKWh,0.30)
      XCTAssertEqual(try FinanceSettings.load().budgets?.first?.limitCents,10020)
      let retry = try request(["preview","@local","api-budget","249.99"],4)
      try manage(["deny","self","--apply"],5)
      XCTAssertThrowsError(try manage(["apply","@local",retry,"--apply"],6))
      XCTAssertEqual(try Data(contentsOf:FinanceSettings.file),prior)
    }
  }

  func testMaximumSizeFinanceSettingsStayLocalAndVerified() throws {
    try FleetFixtures.isolated {
      try privileged("costs,costs-control")
      try seed()
      let path = FinanceSettings.file
      var maximum = try Data(contentsOf:path)
      maximum.append(Data(repeating:32,count:FinanceFile.maxBytes-maximum.count))
      try FinanceFile.write(maximum,to:path)
      let id = try request(["preview","@local","api-budget","120"])
      XCTAssertEqual(try Data(contentsOf:path),maximum)
      try manage(["apply","@local",id,"--apply"],1)
      let value = try FinanceSettings.load()
      XCTAssertEqual(value.budgets?.first?.limitCents,12000)
      XCTAssertEqual(value.allocations?["CX-private-session"]?.project,"private-alias")
      XCTAssertEqual(try FinanceStore().backups().count,1)
      maximum.append(32)
      try FinanceFile.write(maximum,to:path)
      XCTAssertThrowsError(try manage(["preview","@local","power-rate","0.5"],2))
      XCTAssertEqual(try Data(contentsOf:path),maximum)
    }
  }

  func testPairedImportBackupAndSingleIncidentPollStayOnTarget() throws {
    try FleetDetailFixture.paired(now:now) { remote,actor,target,send in
      try enroll(target)
      let index = remote.support.appendingPathComponent("activity.sqlite")
      let state = remote.support.appendingPathComponent("incident-state.json")
      let wire:FleetExchange.Transport = { channel,request in
        let response = try send(channel,request)
        try self.checkPrivate(response)
        return response
      }
      func call(_ args:[String],_ offset:Int) throws -> ObjectMap {
        try FleetExchange.execute(Options(args),now:now+offset,transport:wire)
      }
      func apply(_ op:String,_ offset:Int) throws {
        let preview = try call(["preview","studio",op],offset)
        if op == "backup-index" {
          XCTAssertTrue(try XCTUnwrap(preview["before"] as? String).contains("MiB index"))
          XCTAssertTrue(IndexBackup.list(index).isEmpty)
        }
        XCTAssertTrue(preview["recovery"] is NSNull)
        let id = try XCTUnwrap(preview["request"] as? String)
        let result = try call(["apply","studio",id,"--apply"],offset+1)
        XCTAssertEqual(result["phase"] as? String,"verified")
        XCTAssertNil(result["backup"])
        XCTAssertThrowsError(try call(["recover","studio",id],offset+2))
        XCTAssertThrowsError(try call(["apply","studio",id,"--apply"],offset+2))
      }
      try EngineContext.$active.withValue(remote) {
        XCTAssertThrowsError(try grant(actor,"index-control"))
        XCTAssertThrowsError(try grant(actor,"incident-control"))
        XCTAssertThrowsError(try grant(actor,"costs-control"))
        try grant(actor,"insights")
      }
      XCTAssertThrowsError(try call(["preview","studio","update-index"],0))
      try EngineContext.$active.withValue(remote) { try grant(actor,"insights,index-control") }
      XCTAssertThrowsError(try call(["preview","studio","poll-incidents"],0))
      XCTAssertThrowsError(try call(["preview","studio","backup-index"],0))
      XCTAssertFalse(fm.fileExists(atPath:index.path))
      try apply("update-index",1)
      XCTAssertTrue(fm.fileExists(atPath:index.path))
      XCTAssertTrue(IndexBackup.list(index).isEmpty)
      try apply("backup-index",4)
      XCTAssertEqual(IndexBackup.list(index).count,1)
      try EngineContext.$active.withValue(remote) {
        try grant(actor,"insights,incident-control")
        let facts = (1...4).map { i in
          ("private-event-\(i)",Fact(time:now-i,source:0,model:"private-model",session:"CX-private-session",
                                    counts:Counts(fresh:10,output:1,telemetry:["finish-code":5])))
        }
        try Archive(write:true).save(facts,changes:[:],samples:[])
      }
      XCTAssertThrowsError(try call(["preview","studio","update-index"],7))
      XCTAssertFalse(fm.fileExists(atPath:state.path))
      try apply("poll-incidents",8)
      XCTAssertTrue(fm.fileExists(atPath:state.path))
      let saved = try JSONDecoder().decode(IncidentState.self,from:Data(contentsOf:state))
      let entry = try XCTUnwrap(saved.entries.values.first)
      XCTAssertEqual(entry.next-entry.changed,3600)
      let result = try EngineContext.$active.withValue(remote) { try DiagnosticsCommand.run(["list"],now:now+12) }
      XCTAssertEqual(result["suppressed"] as? Int,1)
      XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
      XCTAssertFalse(fm.fileExists(atPath:support.appendingPathComponent("incident-state.json").path))
    }
  }

  func testPairedPollAppliesCooldownAndPreservesUnauthorizedCostNotices() throws {
    try FleetDetailFixture.paired(now:now) { remote,actor,target,send in
      try enroll(target)
      let state = remote.support.appendingPathComponent("incident-state.json")
      func ledger() throws -> [String:IncidentState.Entry] {
        let data = try Data(contentsOf:state)
        let current = try JSONDecoder().decode(IncidentState.self,from:data)
        return current.entries
      }
      func fixture(_ window:Int) -> [(String,Fact)] {
        let spike = window == 0
        let counts = Counts(fresh:spike ? 150_000 : 2_000,cached:spike ? 0 : 20_000,output:100,
                            telemetry:["cache-observed":1,"finish-code":spike ? 5 : 1])
        return (0..<5).map { i in
          ("\(window)-\(i)",Fact(time:now-900*window-i,source:0,model:"gpt-6.3-astra",
                                session:"CX-private-session",counts:counts))
        }
      }
      func finding(_ rule:IncidentObservation.Rule,_ at:Int) throws -> ObjectMap {
        let result = try EngineContext.$active.withValue(remote) { try DiagnosticsCommand.run(["list"],now:at) }
        let rows = try XCTUnwrap(result["rows"] as? [ObjectMap])
        return try XCTUnwrap(rows.first { $0["rule"] as? String == rule.rawValue })
      }
      let wire:FleetExchange.Transport = { channel,request in
        let response = try send(channel,request)
        try self.checkPrivate(response)
        let text = String(decoding:try JSONEncoder().encode(response),as:UTF8.self)
        for marker in ["cost-spike","repeated-failures","gpt-6.3-astra","financeRevision","USD",
                       "\"rows\"","\"active\"","\"suppressed\"","nextNotification"] {
          XCTAssertFalse(text.contains(marker),marker)
        }
        return response
      }
      func inspect(_ name:FleetToolQuery.Name,_ offset:Int) throws -> ObjectMap {
        let query = FleetToolQuery(name:name)
        let request = FleetRequest(kind:.inspect,id:FleetID.make(),actor:actor,target:target,at:now+offset,tool:query)
        let reply = try send("restricted",request)
        XCTAssertTrue(reply.matches(request,now:now+offset))
        let page = try XCTUnwrap(reply.inspection)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with:page.data) as? ObjectMap)
        return try FleetToolReports.checked(query,object,at:page.sampledAt)
      }
      func token(_ report:ObjectMap) throws -> String {
        let rows = try XCTUnwrap(report["rows"] as? [ObjectMap])
        return try XCTUnwrap(rows.first { $0["rule"] as? String == "cost-spike" }?["id"] as? String)
      }
      func act(_ change:[String],_ offset:Int) throws {
        let before = try? Data(contentsOf:state)
        let args = try Options(["preview","studio"] + change)
        let preview = try FleetExchange.execute(args,now:now+offset,transport:wire)
        XCTAssertEqual(try? Data(contentsOf:state),before)
        XCTAssertEqual(preview["value"] as? String,change.dropFirst().joined(separator:"/"))
        if change.first == "poll-incidents" { XCTAssertTrue(preview["recovery"] is NSNull) }
        let id = try XCTUnwrap(preview["request"] as? String)
        let apply = try Options(["apply","studio",id,"--apply"])
        let result = try FleetExchange.execute(apply,now:now+offset+1,transport:wire)
        XCTAssertEqual(result["phase"] as? String,"verified")
      }
      let scopes = "insights,incident-control"
      try EngineContext.$active.withValue(remote) {
        try grant(actor,scopes+",costs")
        try Archive(write:true).save((0...8).flatMap(fixture),changes:[:],samples:[],index:IndexResult(now:now))
      }
      let costID = try XCTUnwrap(finding(.cost,now)["id"] as? String)
      let failureID = try XCTUnwrap(finding(.failures,now)["id"] as? String)
      try act(["poll-incidents","75"],0)
      let failure = try XCTUnwrap(ledger()[failureID])
      XCTAssertEqual(failure.next-failure.changed,75)
      XCTAssertNil(try ledger()[costID])
      // Exclude cost checks before computing totals or applying row limits.
      let ordinary = try inspect(.incidents,5), costs = try inspect(.incidentCosts,5)
      XCTAssertEqual(ordinary["active"] as? Int,3)
      XCTAssertEqual(ordinary["matches"] as? Int,3)
      XCTAssertEqual(ordinary["suppressed"] as? Int,3)
      XCTAssertEqual(costs["active"] as? Int,1)
      XCTAssertEqual(costs["matches"] as? Int,1)
      XCTAssertEqual(costs["suppressed"] as? Int,0)
      XCTAssertEqual(try finding(.failures,failure.next-1)["state"] as? String,"cooldown")
      XCTAssertEqual(try finding(.failures,failure.next)["state"] as? String,"open")

      let readOnly = try token(costs)
      let denied = try Options(["preview","studio","incident-ack",readOnly,"125"])
      XCTAssertThrowsError(try FleetExchange.execute(denied,now:now+6,transport:wire))
      XCTAssertNil(try ledger()[costID])
      try EngineContext.$active.withValue(remote) { try grant(actor,scopes+",costs,costs-control") }
      let allowed = try token(inspect(.incidentCosts,8))
      XCTAssertNotEqual(allowed,readOnly)
      XCTAssertThrowsError(try FleetExchange.execute(denied,now:now+9,transport:wire))
      try act(["incident-ack",allowed,"125"],10)
      let muted = try XCTUnwrap(ledger()[costID])
      XCTAssertEqual(muted.muted-muted.changed,125)
      XCTAssertEqual(try ledger()[failureID],failure)
      try act(["poll-incidents","60"],13)
      XCTAssertEqual(try ledger()[costID],muted)
      try act(["incident-unack",allowed],16)
      XCTAssertEqual(try ledger()[costID]?.muted,0)
      XCTAssertEqual(try ledger()[failureID],failure)
      try act(["poll-incidents","60"],21)
      let cost = try XCTUnwrap(ledger()[costID])
      XCTAssertEqual(cost.next-cost.changed,60)
      XCTAssertEqual(try ledger()[failureID],failure)
      try EngineContext.$active.withValue(remote) { try grant(actor,scopes) }
      try act(["poll-incidents","120"],95)
      XCTAssertEqual(try ledger()[costID],cost)
      let repeated = try XCTUnwrap(ledger()[failureID])
      XCTAssertEqual(repeated.next-repeated.changed,120)

      // A measured recovery is a pending notice too. Keep it until the
      // owner or a controller authorized for costs actually consumes it.
      try EngineContext.$active.withValue(remote) {
        try Archive(write:true).save(fixture(-1),changes:[:],samples:[],index:IndexResult(now:now+900))
      }
      XCTAssertEqual(try finding(.cost,now+901)["state"] as? String,"recovered")
      try FleetHub.save(FleetFixtures.report("studio",now+901,id:target),for:FleetPeer(host:"studio",windows:false,models:false))
      try act(["poll-incidents","900"],902)
      XCTAssertEqual(try ledger()[costID],cost)
      XCTAssertNil(try ledger()[failureID])
      try EngineContext.$active.withValue(remote) {
        let local = try DiagnosticsCommand.run(["poll"],now:now+910)
        let rows = try XCTUnwrap(local["rows"] as? [ObjectMap])
        XCTAssertEqual(rows.first?["rule"] as? String,"cost-spike")
        XCTAssertEqual(rows.first?["state"] as? String,"recovered")
      }
      XCTAssertNil(try ledger()[costID])
      XCTAssertFalse(fm.fileExists(atPath:support.appendingPathComponent("incident-state.json").path))
    }
  }

  func testBackupSizeMustMatchAndAnActiveCollectorKeepsItsWriterLock() throws {
    try FleetFixtures.isolated {
      try privileged("insights,index-control")
      let db = try Archive(write:true)
      let version = try db.generation()
      let id = try request(["preview","@local","backup-index"])
      let machine = try XCTUnwrap(FleetPolicy.load()?.machineID)
      let current = try FleetJournal(write:false).plan(id,binding:machine)
      let size = try XCTUnwrap(current.effect.before.split(separator:" ").first.flatMap { Int($0) })
      let stale = FleetEffect(before:"\(size+1) MiB index (rounded up)",after:current.effect.after)
      let plan = FleetTicket(id:current.id,actor:current.actor,target:current.target,issued:current.issued,
        expires:current.expires,grant:current.grant,revision:current.revision,nextRevision:current.nextRevision,
        change:current.change,effect:stale,phase:.executing)
      XCTAssertTrue(plan.valid)
      XCTAssertThrowsError(try FleetFinanceAction.commit(plan,now:now+1))
      XCTAssertTrue(IndexBackup.list(Archive.file).isEmpty)
      let bad = FleetEffect(before:"private-file.sqlite",after:current.effect.after)
      XCTAssertFalse(bad.valid(for:current.change))
      let update = try request(["preview","@local","update-index"],2)
      try IndexLease.withWriter(Archive.file) {
        XCTAssertThrowsError(try manage(["apply","@local",update,"--apply"],3))
      }
      XCTAssertEqual(try manage(["status","@local",update],4)["phase"] as? String,"uncertain")
      XCTAssertThrowsError(try manage(["apply","@local",update,"--apply"],5))
      XCTAssertEqual(try db.generation(),version)
    }
  }
}
