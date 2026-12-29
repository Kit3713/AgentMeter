import Foundation
import XCTest
@testable import AgentMeterEngine

/// Only disposable home directories and typed in-process reports.
final class FleetFinanceRestoreTests:XCTestCase {
  private let now = 1_805_123_200, actor = FleetID.make(), target = FleetID.make()
  private let scopes:Set<FleetCapability> = [.costs,.costControl,.financeRestore]

  private func document(_ prices:Bool,_ n:Int) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    if prices {
      let rates = [Double(n),0.1,5,1.25,2,100000,2,3]
      let revision = PriceBook.Revision(id:"private-version-\(n)",effective:now-n,
                                        rates:["private-model":rates],unpriced:["private-legacy"])
      return try encoder.encode(PriceBook.History(schema:1,revisions:[revision]))
    }
    let settings = FinanceSettings(allocations:["CX-private-session":.init(project:"private-project",task:nil)],
        plans:[.init(id:"private-plan",accounts:["CX"],monthlyCents:2186)],
        bills:[.init(id:"private-invoice",month:"2026-09",cents:4330+n)],
        local:.init(usdPerKWh:0.00000001,kWhByMonth:["2026-08":6.37],
                    hardware:.init(purchaseCents:12345,months:36,from:"2026-08",allocationPct:35.125)),
        budgets:[.init(basis:"api",limitCents:15678,warnPct:82.75)])
    try settings.validate()
    return try encoder.encode(settings)
  }

  private func seed(_ prices:Bool) throws -> URL {
    let store = FinanceStore()
    try IndexDatabase.ensureDirectory(store.archive)
    try FinanceFile.write(document(false,1),to:store.preferences)
    try FinanceFile.write(document(true,1),to:store.history)
    let stem = prices ? "price-history" : "finance"
    let name = "\(stem)-\(now-60)-\(UUID().uuidString).json"
    let file = store.archive.appendingPathComponent(name)
    try FinanceFile.write(document(prices,2),to:file,backup:true)
    try fm.setAttributes([.modificationDate:Date(timeIntervalSince1970:Double(now-30))],ofItemAtPath:file.path)
    return file
  }

  private func masked(_ bytes:Data) {
    let text = String(decoding:bytes,as:UTF8.self)
    for marker in ["private-",".json","finance-backups",home.path,"\"cents\"","monthlyCents","accounts","kWhByMonth"] {
      XCTAssertFalse(text.contains(marker),marker)
    }
  }
  private func request(_ kind:FleetRequest.Kind,_ change:FleetChange? = nil,id:String = FleetID.make()) throws -> FleetTicket {
    let packet = FleetRequest(kind:kind,id:id,actor:actor,target:target,at:now,change:change)
    let reply = try FleetOperator.receive(packet,boundActor:actor,now:now)
    XCTAssertTrue(reply.matches(packet,now:now))
    try masked(JSONEncoder().encode(reply))
    return try XCTUnwrap(reply.ticket)
  }
  private func list() throws -> [ObjectMap] {
    let query = FleetToolQuery(name:.financeBackups)
    let packet = FleetRequest(kind:.inspect,id:FleetID.make(),actor:actor,target:target,at:now,tool:query)
    let response = try XCTUnwrap(FleetOperator.receive(packet,boundActor:actor,now:now).inspection)
    masked(response.data)
    let raw = try XCTUnwrap(JSONSerialization.jsonObject(with:response.data) as? ObjectMap)
    return try XCTUnwrap(FleetToolReports.checked(query,raw,at:now)["backups"] as? [ObjectMap])
  }
  private func fixture(_ prices:Bool,_ body:(FinanceStore,URL,URL,FleetChange) throws -> Void) throws {
    try FleetFixtures.isolated {
      var policy = FleetPolicy(machineID:target)
      policy.grants[actor] = FleetGrant(role:.administrator,allow:scopes,revision:FleetID.make(),expires:now+3600)
      try policy.save()
      let source = try seed(prices)
      let store = FinanceStore()
      let id = try XCTUnwrap(list().first?["id"] as? String)
      try body(store,source,prices ? store.history : store.preferences,.init(operation:.restoreFinance,value:id))
    }
  }

  func testSettingsAndPriceHistoryRequireReviewedRecoveryAndRemainPrivate() throws {
    for prices in [false,true] {
      try fixture(prices) { store,source,destination,change in
        let untouched = prices ? store.preferences : store.history
        let original = try Data(contentsOf:destination)
        let other = try Data(contentsOf:untouched)
        let candidate = try Data(contentsOf:source)
        let proposed = try request(.preview,change)
        let facts = try XCTUnwrap(proposed.effect.financeRestore)
        XCTAssertEqual(facts.json["restart"] as? Bool,prices)
        XCTAssertEqual(facts.backupID,change.value)
        XCTAssertEqual(facts.before.bytes,original.count)
        XCTAssertEqual(facts.after.bytes,candidate.count)
        if prices {
          XCTAssertEqual(facts.after.revisions,1)
          XCTAssertEqual(facts.after.changes,2)
          XCTAssertEqual(facts.after.lastEffective,now-2)
          XCTAssertNil(facts.after.allocations)
        } else {
          XCTAssertEqual(facts.before,facts.after) // Only one private bill differs.
          XCTAssertEqual(facts.after.bills,1)
          XCTAssertEqual(facts.after.apiBudgetCents,15678)
          XCTAssertEqual(facts.after.warnPct,82.75)
          XCTAssertEqual(facts.after.usdPerKWh,0.00000001)
          XCTAssertEqual(facts.after.purchaseCents,12345)
          XCTAssertEqual(facts.after.allocationPct,35.125)
        }
        XCTAssertEqual(try store.backups().count,1)
        XCTAssertEqual(try Data(contentsOf:destination),original)
        let applied = try request(.apply,id:proposed.id)
        let receipt = try XCTUnwrap(applied.financeReceipt)
        XCTAssertTrue(receipt.matches(facts))
        XCTAssertEqual(try request(.status,id:proposed.id),applied)
        XCTAssertNil(applied.recovery)
        XCTAssertEqual(try Data(contentsOf:destination),candidate)
        XCTAssertEqual(try Data(contentsOf:untouched),other)
        XCTAssertEqual(try store.backups().count,2)
        XCTAssertTrue(try list().contains { $0["id"] as? String == receipt.recoveryID })
        XCTAssertThrowsError(try request(.apply,id:proposed.id))
        var invalid = applied
        invalid.financeReceipt = nil
        XCTAssertFalse(invalid.valid)
        invalid = proposed
        invalid.financeReceipt = receipt
        XCTAssertFalse(invalid.valid)
        let undo = try request(.preview,.init(operation:.restoreFinance,value:receipt.recoveryID))
        XCTAssertEqual(try request(.apply,id:undo.id).phase,.verified)
        XCTAssertEqual(try Data(contentsOf:destination),original)
        XCTAssertEqual(try Data(contentsOf:untouched),other)
        XCTAssertEqual(try store.backups().count,3)
      }
    }
  }

  func testSameSizeUnchangedMetadataAndReplacedDestinationRequireFreshApproval() throws {
    for prices in [false,true] {
      try fixture(prices) { store,source,destination,change in
        let proposed = try request(.preview,change)
        let original = try Data(contentsOf:destination)
        let candidate = try Data(contentsOf:source)
        let stamp = try XCTUnwrap(fm.attributesOfItem(atPath:source.path)[.modificationDate] as? Date)
        for data in [try document(prices,3),candidate] {
          try data.write(to:source)
          try fm.setAttributes([.modificationDate:stamp],ofItemAtPath:source.path)
          XCTAssertEqual(try list().first?["id"] as? String,change.value)
          if data != candidate { XCTAssertThrowsError(try request(.apply,id:proposed.id)) }
        }
        let review = try request(.preview,change)
        // Keep the old file alive so the replacement necessarily has a new file identity.
        try fm.moveItem(at:destination,to:store.directory.appendingPathComponent("other"))
        try FinanceFile.write(original,to:destination)
        XCTAssertThrowsError(try request(.apply,id:review.id))
        let changed = try request(.preview,change)
        try document(prices,4).write(to:destination)
        XCTAssertThrowsError(try request(.apply,id:changed.id))
        XCTAssertEqual(try store.backups().count,1)
        XCTAssertEqual(try Data(contentsOf:destination),try document(prices,4))
      }
    }
  }

  func testMissingMalformedOrOversizedDocumentsRefuseWithoutChangingAnything() throws {
    for prices in [false,true] {
      try fixture(prices) { store,source,destination,change in
        let original = try Data(contentsOf:destination)
        let valid = try Data(contentsOf:source)
        let malformed = Data(#"{"schema":1,"unexpected":"private-credential"}"#.utf8)
        try malformed.write(to:source)
        let badID = try XCTUnwrap(list().first?["id"] as? String)
        XCTAssertThrowsError(try request(.preview,.init(operation:.restoreFinance,value:badID)))
        try Data(repeating:32,count:FinanceFile.maxBytes+1).write(to:source)
        XCTAssertThrowsError(try request(.preview,change))
        XCTAssertTrue(try list().isEmpty)
        try valid.write(to:source)
        let active = FleetChange(operation:.restoreFinance,value:try XCTUnwrap(list().first?["id"] as? String))
        try malformed.write(to:destination)
        XCTAssertThrowsError(try request(.preview,active))
        try fm.removeItem(at:destination)
        XCTAssertThrowsError(try request(.preview,active))
        try FinanceFile.write(original,to:destination)
        let ticket = try request(.preview,active)
        try fm.removeItem(at:source)
        XCTAssertThrowsError(try request(.apply,id:ticket.id))
        XCTAssertEqual(try Data(contentsOf:destination),original)
        XCTAssertTrue(try store.backups().isEmpty)
      }
    }
  }

  func testNoClobberAndExpiredLeaseLeaveVerifiedRecoveryAndOriginalIntact() throws {
    try fixture(false) { store,source,destination,change in
      let original = try Data(contentsOf:destination)
      let selected = try Data(contentsOf:source)
      XCTAssertThrowsError(try FinanceFile.write(original,to:source,backup:true))
      XCTAssertEqual(try Data(contentsOf:source),selected)
      var approval = try request(.preview,change)
      approval.phase = .executing
      let policy = try XCTUnwrap(FleetPolicy.load())
      XCTAssertThrowsError(try FleetFinanceRestore.commit(approval,policy:policy,current:{
        ((try? store.backups().count) ?? 0) > 1 ? approval.expires : self.now
      }))
      let name = try XCTUnwrap(store.backups().first { $0 != source.lastPathComponent })
      XCTAssertEqual(try Data(contentsOf:store.archive.appendingPathComponent(name)),original)
      XCTAssertEqual(try Data(contentsOf:destination),original)
      XCTAssertEqual(try Data(contentsOf:source),selected)
    }
  }

  func testControllerRequiresFreshScopedIDAndSeparateAdministratorConsent() throws {
    for role in [FleetRole.observer,.operations] {
      XCTAssertFalse(FleetGrant(role:role,allow:scopes,revision:FleetID.make(),expires:now+1).valid)
    }
    for missing in [FleetCapability.costs,.costControl] {
      XCTAssertFalse(FleetGrant(role:.administrator,allow:scopes.subtracting([missing]),revision:FleetID.make(),expires:now+1).valid)
    }
    for raw in ["all","../finance.json","private.json","--apply",FleetID.make().uppercased()+"Z"] {
      XCTAssertFalse(FleetChange(operation:.restoreFinance,value:raw).valid)
    }
    try FleetDetailFixture.paired(now:now) { remote,owner,machine,send in
      func grant(_ admin:Bool) throws {
        try EngineContext.$active.withValue(remote) {
          let rights = admin ? "costs,costs-control,finance-restore" : "costs,costs-control"
          _ = try FleetControlCommand.run(["grant",owner,"--role",admin ? "administrator":"operator",
                                           "--allow",rights,"--apply"],now:now)
        }
      }
      try EngineContext.$active.withValue(remote) { _ = try seed(false) }
      _ = try FleetControlCommand.run(["enroll","studio","--id",machine,"--channel","restricted",
                                      "--role","administrator","--apply"],now:now)
      func selected() throws -> String {
        let query = FleetToolQuery(name:.financeBackups)
        let packet = FleetRequest(kind:.inspect,id:FleetID.make(),actor:owner,target:machine,at:now,tool:query)
        let page = try XCTUnwrap(send("restricted",packet).inspection)
        masked(page.data)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with:page.data) as? ObjectMap)
        let report = try FleetToolReports.checked(query,raw,at:now)
        return try XCTUnwrap((report["backups"] as? [ObjectMap])?.first?["id"] as? String)
      }
      func call(_ args:[String]) throws -> ObjectMap {
        try FleetExchange.execute(FleetControlCommand.Options(args),now:now,transport:send)
      }
      let command = ["preview","studio","restore-finance"]
      try grant(false)
      let old = try selected()
      XCTAssertThrowsError(try call(command+[old]))
      try grant(true)
      XCTAssertThrowsError(try call(command+[old]))
      let initial = try XCTUnwrap(call(command+[selected()])["request"] as? String)
      try grant(false)
      XCTAssertThrowsError(try call(["apply","studio",initial,"--apply"]))
      try EngineContext.$active.withValue(remote) {
        XCTAssertEqual(try FinanceStore().backups().count,1)
        XCTAssertEqual(try Data(contentsOf:FinanceSettings.file),try document(false,1))
      }
      try grant(true)
      let id = try XCTUnwrap(call(command+[selected()])["request"] as? String)
      XCTAssertThrowsError(try call(["apply","studio",id]))
      let result = try call(["apply","studio",id,"--apply"])
      XCTAssertEqual(result["phase"] as? String,"verified")
      let receipt = try XCTUnwrap(result["financeReceipt"] as? ObjectMap)
      XCTAssertEqual(try selected(),receipt["recoveryID"] as? String)
      XCTAssertThrowsError(try call(["apply","studio",id,"--apply"]))
      XCTAssertThrowsError(try call(["recover","studio",id]))
      try EngineContext.$active.withValue(remote) {
        XCTAssertEqual(try FinanceStore().backups().count,2)
        XCTAssertEqual(try Data(contentsOf:FinanceSettings.file),try document(false,2))
      }
      XCTAssertFalse(fm.fileExists(atPath:FinanceSettings.file.path))
    }
  }

  #if !os(Windows)
  func testRedirectedFoldersFilesAndHardLinksAreRejected() throws {
    for stage in 0..<5 {
      try fixture(false) { store,source,destination,change in
        let proposed = try request(.preview,change)
        let path = [source,destination,store.archive,store.directory,destination][stage]
        let outside = home.appendingPathComponent("redirected")
        try fm.moveItem(at:path,to:outside)
        if stage == 4 { try fm.linkItem(at:outside,to:path) }
        else { try fm.createSymbolicLink(at:path,withDestinationURL:outside) }
        XCTAssertThrowsError(try request(.preview,change))
        XCTAssertThrowsError(try request(.apply,id:proposed.id))
        XCTAssertEqual(try Data(contentsOf:destination),try document(false,1))
        XCTAssertEqual(try Data(contentsOf:source),try document(false,2))
      }
    }
  }
  #endif
}
