import Foundation
import XCTest
@testable import AgentMeterEngine

/// Compare the *local* registries with what a controller can ask a reporter to
/// do. A test derived only from FleetToolQuery.Name misses a new local command.
final class FleetCoverageTests: XCTestCase {
  private let now = 1_798_761_900
  private let testKey = [UInt8](repeating:0x42,count:32)

  private func canonical(_ document:ObjectMap) throws -> Data {
    try JSONSerialization.data(withJSONObject:document,options:[.sortedKeys])
  }

  private func catalog() throws -> [String:ObjectMap] {
    let catalog = try EngineRouter.query(["manage","tools","--json"],now:now)
    let rows = try XCTUnwrap(catalog["tools"] as? [ObjectMap])
    var index = [String:ObjectMap]()
    for row in rows {
      let name = try XCTUnwrap(row["name"] as? String)
      XCTAssertNil(index.updateValue(row,forKey:name),"Duplicate report \(name)")
    }
    return index
  }

  func testDirectControllerRequestsSkipLocalFeedAndArchiveDiscovery() throws {
    for folder in [true,false] {
      for name in ["tools","inspect","wait","timer-wait","views","save-view","open-view","remove-view"] {
        XCTAssertTrue(EngineBridge.fleetMetadataOnly(["manage","--json",name],payload:[:],folder:folder),name)
      }
      for name in ["serve","sync","preview","apply","recover","status","panel"] {
        XCTAssertFalse(EngineBridge.fleetMetadataOnly(["manage",name],payload:[:],folder:folder),name)
      }
      for name in ["preview","apply","status","recover","inspect","wait","timer-wait"] {
        XCTAssertFalse(EngineBridge.fleetMetadataOnly(["manage",name,"@local"],payload:[:],folder:folder),name)
      }
      XCTAssertFalse(EngineBridge.fleetMetadataOnly(["quotas","--latest"],payload:[:],folder:folder))
    }
    try FleetDetailFixture.paired(now:now) { _,_,target,_ in
      // A valid direct enrollment must still work if a separate shared
      // reports folder is misconfigured. A full desktop context rejects it.
      let spec:ObjectMap = ["home":home.path,"storage":support.path,"accounts":[],"fleetFolder":"not-absolute"]
      XCTAssertThrowsError(try EngineContext(desktop:spec))
      func call(_ arguments:[String]) throws -> ObjectMap {
        let request:ObjectMap = ["schema":1,"args":["manage"] + arguments + ["--json"],"context":spec]
        return try EngineBridge.reply(JSONSerialization.data(withJSONObject:request))
      }
      let catalog = try call(["tools","studio"])
      XCTAssertEqual(catalog["machineID"] as? String,target)
      let created = try call(["save-view","usage","studio","quotas","--latest","--apply"])
      XCTAssertEqual(created["machineID"] as? String,target)
      XCTAssertEqual(try call(["views","--host","studio"])["count"] as? Int,1)
      XCTAssertThrowsError(try call(["open-view","usage"])) { error in
        XCTAssertEqual((error as? EngineFailure)?.message,FleetTools.cacheMiss.message)
      }
      XCTAssertEqual(try call(["remove-view","usage","--apply"])["applied"] as? Bool,true)
      XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
      XCTAssertFalse(fm.fileExists(atPath:FleetToolCache.file.path))
    }
  }

  func testEveryLocalCommandHasADestinationOrSpecificBoundary() throws {
    try FleetFixtures.isolated {
      let tools = try catalog()
      let document = try FleetControlCommand.run(["tools"],now:now)
      let constraints = try XCTUnwrap(document["unsupported"] as? [ObjectMap])
      let limits = Set(constraints.compactMap { $0["name"] as? String })
      XCTAssertEqual(limits.count,constraints.count)
      for item in constraints {
        for key in ["name","area","page","reason"] {
          XCTAssertFalse((item[key] as? String ?? "").isEmpty,"Missing \(key) on a local requirement")
        }
      }
      // Controller operations never fan out via a second reporter. CLI
      // aliases, profile setup and terminal integration still need a route.
      let controller = Set(["fleet","machines","report","manage","days","mcp","glance"])
      // Glance reads already-approved summaries on the controller. It must
      // offer both selected and aggregate forms, never another remote hop.
      for (args,scope) in [(["--machine","studio"],"machine"),(["--fleet"],"fleet")] {
        let result = try EngineRouter.query(["glance","--json"] + args,now:now)
        XCTAssertEqual(result["scope"] as? String,scope)
        XCTAssertEqual(result["source"] as? String,"cached")
      }
      let aliases = ["--json":"summary","-q":"summary","index":"index status","wait":"quotas",
                     "timer":"timers","watchdog":"timers","privacy":"doctor","power":"impact"]
      let boundaries = ["discover":"Discovery","phone":"Phone pairing and status line",
                        "statusline":"Phone pairing and status line","update":"Software installation"]
      let admin = Set(["Working directory consent","Finance files",
                       "Live provider check","Edit account folders","Version catalog refresh","Software installation",
                       "Display accessibility"])
      XCTAssertTrue(admin.isSubset(of:limits),"Unexplained actions \(admin.subtracting(limits).sorted())")
      XCTAssertTrue(FleetControlCommand.help.contains("manage wait HOST"))
      XCTAssertFalse(limits.contains("Quota wait"))
      XCTAssertFalse(limits.contains("Hardware cost inputs"))
      for name in controller {
        XCTAssertNil(tools[name])
        XCTAssertThrowsError(try FleetToolQuery(FleetControlCommand.Options(["inspect","studio",name]),now:now),name)
      }
      for desktop in [false,true] {
        let schema = Report.commandSchema(compact:false,desktop:desktop)
        let exposed = try XCTUnwrap(schema["commands"] as? [String])
        let engine = try XCTUnwrap(schema["engine"] as? [String:String])
        XCTAssertEqual(Set(engine.keys),Set(EngineRouter.help.keys))
        XCTAssertEqual(Set(exposed),Set(Report.commands.filter { !desktop || $0 != "phone" }).union(EngineRouter.help.keys))
        XCTAssertTrue(controller.isSubset(of:Set(exposed)))
        for command in exposed {
          if let constraint = boundaries[command] {
            XCTAssertTrue(limits.contains(constraint),"\(command) needs a visible local requirement")
            if aliases[command] == nil { continue }
          }
          if controller.contains(command) { continue }
          let route = aliases[command] ?? command
          XCTAssertNotNil(tools[route],"Local \(command) has no managed destination")
        }
      }
      // A top-level report cannot stand in for a different mode of a tool.
      for name in ["storage writers","storage health","storage footprint","storage folders","storage budget",
                   "impact live","disk live","settings","index preview","index verify",
                   "lab devices","lab compare","finance settings","finance validate","finance backups",
                   "analytics costs","query costs","incidents costs"] {
        XCTAssertNotNil(tools[name],"Missing managed capability \(name)")
      }
    }
  }

  func testAccessibilityFollowsTheViewerWithoutExportingPreferences() throws {
    try FleetFixtures.isolated {
      let catalog = try FleetControlCommand.run(["tools"],now:now)
      let rows = try XCTUnwrap(catalog["unsupported"] as? [ObjectMap])
      let boundary = try XCTUnwrap(rows.first { $0["name"] as? String == "Display accessibility" })
      XCTAssertEqual(boundary["area"] as? String,"Settings")
      let reason = try XCTUnwrap(boundary["reason"] as? String)
      XCTAssertTrue(reason.contains("local and selected-machine views"))
      XCTAssertTrue(reason.contains("never sent"))
      let query = FleetToolQuery(name:.settings)
      let settings:ObjectMap = ["textScale":130,"increaseContrast":true,"reduceMotion":true,
                                "showChartValues":true,"quietLiveUpdates":true]
      var privateFields = settings
      privateFields["accessibility"] = settings
      for (key,value) in settings { privateFields["accessibility/"+key] = value }
      var raw = privateFields
      raw["pollSeconds"] = 60
      let sent = try FleetProjection(query:query,key:testKey).project(raw)
      XCTAssertEqual(sent["pollSeconds"] as? Int,60)
      XCTAssertNoThrow(try FleetToolReports.checked(query,sent,at:now))
      for field in privateFields.keys {
        XCTAssertNil(sent[field],field)
        var altered = sent
        altered[field] = privateFields[field]
        XCTAssertThrowsError(try FleetToolReports.checked(query,altered,at:now),field)
      }
    }
  }

  func testEveryAdvertisedOptionIsAcceptedByTheTypedWire() throws {
    try FleetFixtures.isolated {
      for (name,entry) in try catalog() {
        let args = try XCTUnwrap(entry["arguments"] as? [String])
        XCTAssertEqual(args.joined(separator:" "),name)
        let pairs = entry["pairs"] as? Bool == true
        let groups = try XCTUnwrap(entry["groups"] as? [String])
        let metrics = try XCTUnwrap(entry["metrics"] as? [String])
        let filters = try XCTUnwrap(entry["filters"] as? [String:[String]])
        let switches = try XCTUnwrap(entry["switches"] as? [String])
        let bounds = try XCTUnwrap(entry["bounds"] as? [String:[Int]])
        let timeZone = try XCTUnwrap(entry["timeZone"] as? Bool)
        let range = try XCTUnwrap(entry["range"] as? Bool)
        var base = ["inspect","studio"] + args + ["--source","cached","--expected-id",FleetID.make()]
        if name == "finance" { base += ["--month","2025-01"] }
        var variants = [[]] + groups.map { ["--by",$0] } + metrics.map { ["--metric",$0] }
        variants += switches.map { [$0] }
        if timeZone { variants.append(["--timezone","UTC"]) }
        if entry["limited"] as? Bool == true { variants.append(["--limit","100"]) }
        for (flag,limits) in bounds {
          XCTAssertEqual(limits.count,2)
          switch flag {
          case "--at": variants.append(["--at",String(now-35)])
          case "--offset":
            for value in limits { variants.append([flag,String(value)]) }
          case "--compare-since","--compare-until":
            XCTAssertNotNil(bounds["--compare-since"])
            XCTAssertNotNil(bounds["--compare-until"])
            if flag == "--compare-since" {
              variants.append(["--compare-since",String(now-14_400),"--compare-until",String(now-7_200)])
            }
          default: XCTFail("Missing fixture for \(name) \(flag)")
          }
        }
        for (flag,choices) in filters {
          XCTAssertEqual(choices.count,Set(choices).count)
          if flag == "--left" || flag == "--right" {
            XCTAssertEqual(Set(filters.keys).intersection(["--left","--right"]),["--left","--right"])
            if flag == "--left" {
              for group in ["model","provider-model","account-model"] {
                variants.append(["--by",group,"--left",FleetID.make(),"--right",FleetID.make()])
              }
            }
          } else {
            for value in choices.isEmpty ? [FleetID.make()] : choices {
              variants.append([flag,value])
            }
          }
        }
        if name == "storage writers" {
          variants += groups.map { ["--filter-by",$0,"--filter","1234567890abcdef"] }
        }
        for variant in variants {
          var args = base + variant
          let hasRange = range && !variant.contains("--at")
          if hasRange { args += ["--since","2h","--until",String(now)] }
          if pairs {
            if variant == ["--vary","model"] {
              args += ["--before",FleetID.make(),"--after",FleetID.make()]
            } else { args += ["--before","1.2","--after","1.3"] }
          }
          let q = try FleetToolQuery(FleetControlCommand.Options(args),now:now)
          XCTAssertEqual(q.name.rawValue,name)
          XCTAssertTrue(q.valid(at:now),"\(name) \(variant)")
          XCTAssertEqual(q.permission.rawValue,entry["permission"] as? String)
          XCTAssertTrue(FleetRole.observer.maximum.contains(q.permission),name)
          XCTAssertEqual(q.interval(at:now),hasRange ? (now-7200)..<now : nil)
          let data = try JSONEncoder().encode(q)
          XCTAssertEqual(try JSONDecoder().decode(FleetToolQuery.self,from:data),q)
          XCTAssertTrue(Set(q.arguments).isDisjoint(with:["--source","--expected-id","--apply"]))
          let saved = try FleetControlCommand.Options(["inspect","studio"] + q.arguments)
          XCTAssertEqual(try FleetToolQuery(saved,now:now),q,"\(name) \(variant)")
        }
        if pairs { base += ["--before","1.2","--after","1.3"] }
        for mutation in ["--apply","--scan","--start","--refresh","--labels"] {
          XCTAssertThrowsError(try FleetToolQuery(FleetControlCommand.Options(base+[mutation]),now:now),name)
        }
      }
    }
  }

  func testCostIsolationAndEverySharedDimension() throws {
    try FleetFixtures.isolated {
      let index = try catalog()
      func values(_ name:String,_ key:String = "groups") throws -> Set<String> {
        let list = try XCTUnwrap(index[name]?[key] as? [String],name)
        XCTAssertEqual(Set(list).count,list.count,name)
        return Set(list)
      }
      XCTAssertEqual(try values("storage writers"),Set(StorageGroup.allCases.map(\.rawValue)))
      XCTAssertEqual(try values("history"),Set(Timeline.labels))
      XCTAssertEqual(try values("agents"),["recent","running","waiting","attention"])
      XCTAssertEqual(try values("quotas"),["all","5h","7d"])
      XCTAssertEqual(try values("impact live"),["process","provider","tree"])
      XCTAssertEqual(try values("disk live"),try values("impact live"))
      let timers = try XCTUnwrap(index["timers"])
      XCTAssertEqual(timers["permission"] as? String,"timers")
      XCTAssertEqual((timers["switchPermissions"] as? [String:[String]])?["--details"],["timers","insights"])
      XCTAssertEqual((timers["filters"] as? [String:[String]])?["--timer"],[])
      XCTAssertEqual((timers["bounds"] as? [String:[Int]])?["--offset"],[0,255])
      let doctor = try XCTUnwrap(index["doctor"])
      XCTAssertEqual(doctor["permission"] as? String,"insights")
      XCTAssertEqual(doctor["area"] as? String,"Diagnostics")
      XCTAssertEqual(doctor["switches"] as? [String],[])
      XCTAssertTrue((doctor["filters"] as? [String:[String]])?.isEmpty == true)
      let backup = try XCTUnwrap(index["finance backups"])
      XCTAssertEqual(backup["permission"] as? String,"costs")
      XCTAssertEqual(backup["limited"] as? Bool,true)
      XCTAssertEqual((backup["bounds"] as? [String:[Int]])?["--offset"],[0,1_000_000])
      let issues = try XCTUnwrap(index["incidents"]?["filters"] as? [String:[String]])
      let costs = try XCTUnwrap(index["incidents costs"]?["filters"] as? [String:[String]])
      XCTAssertEqual(index["incidents"]?["permission"] as? String,"insights")
      XCTAssertEqual(index["incidents costs"]?["permission"] as? String,"costs")
      XCTAssertEqual(costs["--rule"],[IncidentObservation.Rule.cost.rawValue])
      XCTAssertEqual(issues["--severity"],costs["--severity"])
      // Report coverage is measured by this controller across peers.
      let reportRules = IncidentObservation.Rule.allCases.filter { $0 != .coverage && $0 != .cost }
      XCTAssertEqual(Set(try XCTUnwrap(issues["--rule"])),Set(reportRules.map(\.rawValue)))
      for name in ["query","analytics"] {
        let money = name+" costs"
        let publicMetrics = try values(name,"metrics")
        let sensitive = try values(money,"metrics")
        XCTAssertEqual(sensitive,["api-microusd"])
        XCTAssertTrue(publicMetrics.isDisjoint(with:sensitive))
        XCTAssertEqual(index[name]?["permission"] as? String,"insights")
        XCTAssertEqual(index[money]?["permission"] as? String,"costs")
        let all = Set(Report.metrics + (name == "analytics" ? ["span-seconds"] : []))
        XCTAssertEqual(publicMetrics.union(sensitive),all)
        let groups = name == "analytics" ? Set(AnalyticsQuery.groups).subtracting(["machine"]) : Set(Report.groups)
        XCTAssertEqual(try values(name),groups)
        XCTAssertEqual(try values(money),groups)
        let filters = try XCTUnwrap(index[name]?["filters"] as? [String:[String]])
        XCTAssertEqual(filters,index[money]?["filters"] as? [String:[String]])
        var expected:Set<String> = ["--provider","--account","--session","--helper","--model"]
        if name == "analytics" { expected.formUnion(["--agent","--task","--project","--hour","--weekday"]) }
        else { expected.formUnion(["--left","--right"]) }
        XCTAssertEqual(Set(filters.keys),expected)
      }
    }
  }

  func testEveryManagedChangeIsSeparateFromInspectionAndRequiresPreview() throws {
    try FleetFixtures.isolated {
      let docs = try EngineRouter.query(["manage","tools","--json"],now:now)
      let list = try XCTUnwrap(docs["actions"] as? [ObjectMap])
      let names = Set(list.compactMap { $0["name"] as? String })
      let reports = try catalog()
      XCTAssertEqual(names.count,list.count)
      XCTAssertEqual(names,Set(FleetChange.Operation.allCases.map(\.rawValue)))
      XCTAssertTrue(names.isDisjoint(with:Set(reports.keys)))
      let grants:[FleetCapability:FleetCapability] = [
        .storageControl:.storage, .costControl:.costs, .indexControl:.insights, .incidentControl:.insights,
        .timerControl:.timers
      ]
      let administrative:[FleetCapability:Set<FleetCapability>] = [
        .storagePurge:[.storage,.storageControl], .archiveControl:[.insights,.indexControl],
        .financeRestore:[.costs,.costControl], .toolUpdates:[.insights]
      ]
      for operation in FleetChange.Operation.allCases {
        let name = operation.rawValue
        let row = try XCTUnwrap(list.first { $0["name"] as? String == name },name)
        XCTAssertEqual(row["required"] as? String,operation.scope.rawValue,name)
        var required = [operation.scope.rawValue]
        if let read = grants[operation.scope] { required.append(read.rawValue) }
        if let extra = administrative[operation.scope] { required += extra.map(\.rawValue) }
        let costs = operation.scope == .incidentControl ? ["costs","costs-control"] : []
        XCTAssertEqual(row["requiresAll"] as? [String],required.sorted(),name)
        XCTAssertEqual(row["requiresForCosts"] as? [String],costs,name)
        if operation.scope == .timerControl {
          XCTAssertEqual(row["requiresForConditions"] as? [String],["insights"],name)
        }
        XCTAssertEqual(row["requiresPreview"] as? Bool,true,name)
        XCTAssertEqual(row["eligibleRole"] as? Bool,false,name)
        XCTAssertFalse((row["description"] as? String ?? "").isEmpty,name)
        XCTAssertFalse(FleetRole.observer.maximum.contains(operation.scope),name)
        XCTAssertThrowsError(try FleetToolQuery(FleetControlCommand.Options(["inspect","studio",name]),now:now))
      }
      func grant(_ role:FleetRole,_ allow:Set<FleetCapability>) -> FleetGrant {
        FleetGrant(role:role,allow:allow,revision:FleetID.make(),expires:now+120)
      }
      for (control,read) in grants {
        XCTAssertFalse(grant(.observer,[read,control]).valid)
        XCTAssertFalse(grant(.operations,[control]).valid)
        XCTAssertFalse(grant(.operations,[read]).permits(control,now:now))
        let full = grant(.operations,[read,control])
        XCTAssertTrue(full.permits(control,now:now))
        XCTAssertFalse(full.permits(control,now:now+120))
      }
      for (control,requirements) in administrative {
        let scopes = requirements.union([control])
        XCTAssertFalse(grant(.operations,scopes).valid)
        for missing in scopes {
          let incomplete = grant(.administrator,scopes.subtracting([missing]))
          XCTAssertFalse(incomplete.permits(control,now:now))
        }
        let admin = grant(.administrator,scopes)
        XCTAssertTrue(admin.permits(control,now:now))
        XCTAssertFalse(admin.permits(control,now:now+120))
      }
      XCTAssertEqual(FleetChange.Operation(rawValue:"index-retention")?.scope,.archiveControl)
      XCTAssertEqual(FleetChange.Operation(rawValue:"restore-index")?.scope,.archiveControl)
      XCTAssertEqual(FleetChange.Operation(rawValue:"restore-finance")?.scope,.financeRestore)
      XCTAssertEqual(FleetChange.Operation(rawValue:"update-tool")?.scope,.toolUpdates)
      XCTAssertEqual(FleetChange.Operation(rawValue:"health-clear")?.scope,.storagePurge)
      XCTAssertEqual(FleetChange.Operation(rawValue:"folder-scan")?.scope,.storageControl)
      XCTAssertNil(try FleetPolicy.load(),"Inventory may not enroll the controller")
    }
  }

  func testArchiveStatusShowsOnlyMaskedBackupSelectorsAndGrantsNoRestore() throws {
    try checkBackup("index status",grant:"insights",kind:"manual",action:"backup",operation:"restore-index") {
      try Archive(write:true).save([],changes:[:],samples:[FleetFixtures.impact(now-60).load])
      return try IndexBackup.capture(IndexDatabase(url:Archive.file),kind:"manual")
    }
  }

  func testFinanceBackupSelectorsAreDistinctFromArchiveRestoreAndRequireApproval() throws {
    try checkBackup("finance backups",grant:"costs",kind:"finance",
                    action:"finance-backup",operation:"restore-finance") {
      let change = try FinanceStore().adjust(["--api-budget":"42"],apply:true,revision:nil,now:now)
      return try XCTUnwrap(change["backup"] as? String)
    }
  }

  private func checkBackup(_ tool:String,grant:String,kind:String,action:String,operation:String,
                           capture:() throws -> String) throws {
    try FleetDetailFixture.paired(now:now) { remote,owner,target,send in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      let filename = try EngineContext.$active.withValue(remote) {
        _ = try FleetControlCommand.run(["grant",owner,"--role","observer","--allow",grant,"--apply"],now:now)
        return try capture()
      }
      let base = ["inspect","studio"] + tool.split(separator:" ").map(String.init) + ["--expected-id",target]
      let noContact:FleetExchange.Transport = { _,_ in
        XCTFail("Cache read or observer action attempted a live request")
        throw FleetOperator.denied
      }
      let live = try FleetTools.inspect(FleetControlCommand.Options(base+["--source","live"]),now:now,transport:send)
      let cached = try FleetTools.inspect(FleetControlCommand.Options(base),now:now+5,transport:noContact)
      var ids = Set<String>()
      for result in [live,cached] {
        let backups = try XCTUnwrap(result["backups"] as? [ObjectMap])
        XCTAssertEqual(result["backupCount"] as? Int,backups.count)
        XCTAssertEqual(result["backupsTruncated"] as? Bool,false)
        let entry = try XCTUnwrap(backups.first { $0["kind"] as? String == kind })
        let id = try XCTUnwrap(entry["id"] as? String)
        XCTAssertTrue(FleetID.valid(id))
        ids.insert(id)
        let display = try XCTUnwrap(result["display"] as? ObjectMap)
        let rows = try XCTUnwrap(display["rows"] as? [ObjectMap])
        let selected = try XCTUnwrap(rows.first { $0["actionID"] as? String == id })
        XCTAssertEqual(selected["actionKind"] as? String,action)
        XCTAssertTrue((selected["note"] as? String ?? "").contains(id))
        let json = String(decoding:try canonical(result),as:UTF8.self)
        XCTAssertFalse(json.contains(filename))
        XCTAssertFalse(json.contains(remote.home.path))
      }
      XCTAssertEqual(ids.count,1)
      let id = try XCTUnwrap(ids.first)
      let history = try FleetTools.inspect(FleetControlCommand.Options(base),now:now+300,transport:noContact)
      XCTAssertEqual((history["fleet"] as? ObjectMap)?["stale"] as? Bool,true)
      XCTAssertTrue((history["backups"] as? [ObjectMap])?.contains { $0["id"] as? String == id } == true)
      let historical = try XCTUnwrap((history["display"] as? ObjectMap)?["rows"] as? [ObjectMap])
      XCTAssertFalse(historical.contains { $0["actionKind"] != nil || $0["actionID"] != nil })
      let preview = try FleetControlCommand.Options(["preview","studio",operation,id])
      XCTAssertThrowsError(try FleetExchange.execute(preview,now:now,transport:noContact))
    }
  }

  func testManagedUsageValuesAndMissingMeasurementsMatchLocalArchive() throws {
    try FleetFixtures.isolated {
      let start = now - 600
      func event(_ t:Int,_ fresh:Int,_ timing:Int?) -> Fact {
        let costs = Counts(fresh:fresh,cached:2,output:3,reasoning:1,telemetry:timing.map { ["ttft-ms":$0] })
        return Fact(time:t,source:0,model:"gpt-4.1",session:"CX-private-test",counts:costs)
      }
      let db = try Archive(write:true)
      try db.save([("before",event(start-1,777,100)),("first",event(start,10,0)),
                   ("last",event(now-1,20,nil)),("after",event(now,888,300))],changes:[:],samples:[])
      let iso = ISO8601DateFormatter()
      let options = ["--since",iso.string(from:Date(timeIntervalSince1970:Double(start))),
                     "--until",iso.string(from:Date(timeIntervalSince1970:Double(now))),"--by","provider"]
      for metric in Report.metrics+["span-seconds"] {
        var q = FleetToolQuery(name:metric == "api-microusd" ? .analyticsCosts : .analytics)
        q.metric = metric
        q.since = String(start)
        q.until = now
        q.by = "provider"
        let local = try AnalyticsCommand.run(options+["--metric",metric,"--compact","--compare","--json"],now:now)
        let exported = try FleetToolReports.export(q,now:now,key:testKey)
        let received = try FleetToolReports.checked(q,exported,at:now)
        let own = try XCTUnwrap(local["overall"] as? ObjectMap,metric)
        let remote = try XCTUnwrap(received["overall"] as? ObjectMap,metric)
        XCTAssertEqual(own["records"] as? Int,2)
        XCTAssertEqual(own["total"] as? Int,40)
        let fields:Set<String> = ["value","records","known","state","delta","total"]
        XCTAssertEqual(try canonical(own.filter { fields.contains($0.key) }),
                       try canonical(remote.filter { fields.contains($0.key) }),metric)
        let prior = try XCTUnwrap(own["previous"] as? ObjectMap,metric)
        let old = try XCTUnwrap(remote["previous"] as? ObjectMap,metric)
        XCTAssertEqual(try canonical(prior.filter { fields.contains($0.key) }),
                       try canonical(old.filter { fields.contains($0.key) }),"previous \(metric)")
        if metric == "ttft-ms" {
          XCTAssertEqual(remote["value"] as? Int,0)
          XCTAssertEqual(remote["known"] as? Int,1)
          XCTAssertEqual(remote["state"] as? String,"partial")
        }
        if metric == "decode-tps" { XCTAssertTrue(remote["value"] is NSNull) }
        XCTAssertFalse(String(decoding:try JSONSerialization.data(withJSONObject:received),as:UTF8.self).contains("CX-private-test"))
        if metric == "span-seconds" { continue } // Analytics-only observation window.
        var rank = FleetToolQuery(name:metric == "api-microusd" ? .queryCosts : .query)
        rank.metric = metric
        rank.since = String(start)
        rank.until = now
        rank.by = "provider"
        let localRows = try EngineRouter.query(["query"] + options + ["--metric",metric,"--json"],now:now)
        let ranked = try FleetToolReports.export(rank,now:now,key:testKey)
        let remoteRows = try FleetToolReports.checked(rank,ranked,at:now)
        let original = try XCTUnwrap((localRows["rows"] as? [ObjectMap])?.first,metric)
        let projected = try XCTUnwrap((remoteRows["rows"] as? [ObjectMap])?.first,metric)
        XCTAssertEqual(try canonical(original.filter { $0.key == "value" }),
                       try canonical(projected.filter { $0.key == "value" }),metric)
        if let known = original["known"] as? Int {
          XCTAssertEqual(projected["known"] as? Int,original["value"] is NSNull ? 0 : known,metric)
        }
        if metric != "api-microusd" { XCTAssertNil(projected["estimatedUSD"],metric) }
      }
    }
  }

  func testHourlyCompilerWritesKeepUnlinkedBytesAndMachineEvidenceSeparate() throws {
    try FleetFixtures.isolated {
      let end = now / 3600 * 3600
      let run = "1234567890abcde0"
      let path = StorageWork.Identity(provider:"Codex",chain:["codex","private-wrapper","cargo","rustc"],
                                      run:run,anchor:2,session:nil,job:nil,folder:nil)
      func sample(_ time:Int,_ compiler:Int,_ disk:Int) -> Load {
        var state = FleetFixtures.impact(time)
        state.load.written = compiler + 10
        state.load.direct = 10
        state.load.children = compiler
        state.load.diskWrite = disk
        state.includeChildren = true
        var saved = state.storageReading()
        saved.storage?.linuxTaskIO = true
        saved.storage?.work = [StorageWork(id:path,first:time-5,last:time,write:compiler,read:0,
                                           count:1,peak:Double(compiler)/5,peakAt:time)]
        return saved
      }
      let db = try Archive(write:true)
      try db.save([],changes:[:],samples:[sample(end-4_200,120,90),sample(end-600,40,300),
                                          sample(end,4_000,6_000)])
      let options = ["--since",String(end-7_200),"--until",String(end),"--by","chain",
                     "--bucket","hour","--timezone","UTC"]
      let local = try StorageCommand.run(["writers"]+options,now:now)
      let parsed = try FleetControlCommand.Options(["inspect","studio","storage","writers"]+options)
      let query = try FleetToolQuery(parsed,now:now)
      let data = try FleetToolReports.export(query,now:now,key:testKey)
      let remote = try FleetToolReports.checked(query,data,at:now)
      XCTAssertEqual(local["ioKind"] as? String,remote["ioKind"] as? String)
      XCTAssertEqual((remote["selections"] as? [String:String])?["--timezone"],"UTC")
      for result in [local,remote] {
        let summary = try XCTUnwrap(result["summary"] as? ObjectMap)
        XCTAssertEqual(summary["hostWriteBytes"] as? Int,390)
        XCTAssertEqual(summary["aiWriteBytes"] as? Int,180)
        XCTAssertEqual(summary["selectedChildWriteBytes"] as? Int,160)
        XCTAssertEqual(summary["unlinkedWriteBytes"] as? Int,20)
        XCTAssertEqual(summary["breakdownPartial"] as? Bool,true)
        XCTAssertEqual(summary["runs"] as? Int,1)
        let series = try XCTUnwrap(result["series"] as? [ObjectMap])
        XCTAssertEqual(series.compactMap { $0["from"] as? Int },[end-7_200,end-3_600])
        XCTAssertEqual(series.compactMap { $0["hostWriteBytes"] as? Int },[90,300])
        XCTAssertEqual(series.compactMap { $0["childWriteBytes"] as? Int },[120,40])
        let row = try XCTUnwrap((result["rows"] as? [ObjectMap])?.first)
        XCTAssertEqual(row["writeBytes"] as? Int,160)
        XCTAssertEqual(row["category"] as? String,"Compilers")
      }
      let json = String(decoding:try canonical(remote),as:UTF8.self)
      XCTAssertFalse(json.contains(run))
      XCTAssertFalse(json.contains("private-wrapper"))
    }
  }

  func testLabInspectorAndComparisonKeepEveryMeasurement() throws {
    let metrics = LabStatistics.guide.compactMap { $0["key"] }
    let sample:ObjectMap = ["samples":3,"p25":0,"p50":2,"p75":3,"p90":7,"p95":9,"p99":10]
    for kind in [FleetToolQuery.Name.lab,.compare] {
      var q = FleetToolQuery(name:kind)
      if kind == .compare { q.before = "1.2"; q.after = "1.3" }
      let range = try XCTUnwrap(q.interval(at:now))
      let pair:ObjectMap = ["before":sample,"after":sample,"medianChangePct":0]
      let values = Dictionary(uniqueKeysWithValues:metrics.map{ ($0,kind == .lab ? sample : pair) })
      let raw:ObjectMap = ["from":range.lowerBound,"until":range.upperBound,
                           "rows":[["metrics":values,"completed":3,"runtime":"ollama"] as ObjectMap]]
      let exported = try FleetProjection(query:q,key:testKey).project(raw)
      let inspected = try FleetToolReports.checked(q,exported,at:now)
      let row = try XCTUnwrap((inspected["rows"] as? [ObjectMap])?.first)
      let measured = try XCTUnwrap(row["metrics"] as? [String:ObjectMap])
      XCTAssertEqual(Set(measured.keys),Set(metrics),kind.rawValue)
      for name in metrics {
        let value = try XCTUnwrap(measured[name],name)
        if kind == .lab { XCTAssertEqual(try canonical(sample),try canonical(value),name) }
        else {
          XCTAssertEqual(value["medianChangePct"] as? Int,0)
          for side in ["before","after"] {
            XCTAssertEqual(try canonical(sample),try canonical(XCTUnwrap(value[side] as? ObjectMap)),name)
          }
        }
      }
    }
  }
}
