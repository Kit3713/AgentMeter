import Foundation

extension DashboardTests {
  // The injected transport below is the only source of data. No peer, grant,
  // provider, real profile or network connection is required.
  @MainActor static func managedTools() throws {
    final class Mock {
      let started = DispatchSemaphore(value:0)
      let release = DispatchSemaphore(value:0)
      var queries = [[String]]()
      var approved = 0
      var revoked = false
      var hold = false
      var wrongMachine = false
      var wrongRevision = false
      var writes = 0
      var shortcut = false
      let pin = String(repeating:"d",count:32)
      let serial = String(repeating:"e",count:32)
      let now = epoch()
      let id = String(repeating:"a",count:32)
      let other = String(repeating:"b",count:32)
      func request(_ args:[String]) throws -> ObjectMap {
        queries.append(args)
        precondition(args.first == "manage" && ["--json","--csv"].contains(args.last ?? ""))
        let csv = args.last == "--csv"
        if csv { precondition(args.suffix(3).elementsEqual(["--source","cached","--csv"])) }
        if args[1] == "save-view" {
          let adding = args.contains("--apply")
          let base = ["manage","save-view","my-storage","demo","storage","--since","7d","--expected-id",id]
          let flags = adding ? ["--enrollment-revision",pin,"--apply"] : []
          precondition(!shortcut && args == base + flags + ["--json"])
          if adding { writes += 1; shortcut = true }
          return ["name":"my-storage","applied":adding,"host":"demo","machineID":id,
                  "tool":"storage","enrollmentRevision":pin,"arguments":["storage","--since","7d"]]
        }
        if args[1] == "remove-view" {
          let removing = args.contains("--apply")
          let base = ["manage","remove-view","my-storage","--expected-id",id,"--revision",serial]
          precondition(shortcut && args == base + (removing ? ["--apply"]:[]) + ["--json"])
          if removing { writes += 1; shortcut = false }
          return ["name":"my-storage","revision":serial,"applied":removing]
        }
        if args[1] == "views" {
          precondition(args==["manage","views","--host","demo","--expected-id",id,"--json"])
          var row:ObjectMap = ["host":"demo","name":"my-storage","revision":serial,"machineID":id,
                               "state":"ready","tool":"storage","arguments":["storage","--since","7d"]]
          let first = row
          row["machineID"] = other
          row["name"] = "unrelated"
          return ["rows":shortcut ? [first,row] : [row]]
        }
        precondition(Set(args).isDisjoint(with:["--labels","--apply","--start","--refresh","--scan","--path"]))
        if args[1] == "list" {
          return ["rows":[["host":"demo","machineID":id,"state":"fresh"],
                          ["host":"spare","machineID":other,"state":"stale"]]]
        }
        let opening = args[1]=="open-view"
        let host = opening ? "demo" : args[2], identity = host == "demo" ? id : other
        if args[1] == "tools" {
          let tools = FleetToolQuery.Name.allCases.map { name -> ObjectMap in
            var raw = name.catalog
            raw["access"] = revoked ? "denied":"authorized"
            raw["expiresAt"] = now+600
            return raw
          }
          return ["host":host,"machineID":identity,"tools":tools,"unsupported":FleetTools.unsupported,
                  "enrolled":!revoked,"controlRoute":host == "demo","reason":"Cached reports only."]
        }
        let values:[String]
        if opening {
          precondition(shortcut && args.prefix(5).elementsEqual(["manage","open-view","my-storage","--revision",serial]))
          values = ["inspect","demo","storage","--since","7d"] + args.dropFirst(5)
        } else { precondition(args[1]=="inspect"); values = Array(args.dropFirst()) }
        let options = try FleetControlCommand.Options(values)
        let query = try FleetToolQuery(options,now:now)
        precondition(options.values["--expected-id"] == identity)
        let source = options.values["--source"]!
        if source=="live" {
          approved += 1
          if hold { started.signal(); precondition(release.wait(timeout:.now()+5) == .success) }
        } else { precondition(source=="cached") }
        let info:ObjectMap = ["host":host,"machineID":wrongMachine ? other:identity,"source":source,
                              "sampledAt":now-150,"expiresAt":now+600,"permission":query.permission.rawValue,
                              "stale":true,"platform":"Linux","version":"0.8.0"]
        var report:ObjectMap = ["tool":query.name.rawValue,"fleet":info,"from":now-86400,"until":now,"display":["rows":[]]]
        if opening { report["view"] = "my-storage"; report["revision"] = wrongRevision ? pin:serial }
        if csv { report["csv"] = wrongRevision ? "changed\n" : "machine,source\ndemo,cached\n" }
        return report
      }
    }
    func settle(_ predicate: () -> Bool) {
      let end = Date().addingTimeInterval(6)
      while !predicate() && Date()<end { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
      precondition(predicate())
    }
    let mock = Mock()
    let model = FleetToolModel(.init(page:.storage),query:mock.request)
    model.start()
    settle { model.busy.isEmpty }
    precondition(model.host.isEmpty && mock.queries == [["manage","list","--json"]])
    model.selectHost("demo")
    settle { model.busy.isEmpty }
    precondition(model.chosen?.id == "storage" && model.evidence?["source"] as? String == "cached")
    precondition(mock.approved==0 && model.canContact)
    let saved = FleetSavedModel(model)
    saved.load()
    settle { !saved.busy }
    precondition(saved.rows.isEmpty)
    saved.previewSave("--source")
    precondition(saved.review==nil && mock.writes==0)
    saved.previewSave("my-storage")
    settle { !saved.busy }
    precondition(saved.review?.name=="my-storage" && mock.writes==0)
    saved.apply()
    settle { !saved.busy }
    precondition(saved.rows.count==1 && mock.writes==1)
    let shortcut = saved.rows[0]
    model.openSaved(shortcut)
    settle { model.busy.isEmpty }
    precondition(model.saved==shortcut && model.snapshot?["view"] as? String=="my-storage" && mock.approved==0)
    let calls = mock.queries.count
    model.select(.init(tool:"history"))
    precondition(mock.queries.count==calls && model.selection.tool=="storage")
    model.preview()
    precondition(model.review?.arguments==shortcut.read && model.review?.summary.contains("my-storage")==true)
    model.confirm(model.review!)
    settle { model.busy.isEmpty }
    precondition(mock.approved==1 && mock.queries.last?[1]=="open-view")
    let export = home.appendingPathComponent("fixture-managed-storage.csv")
    precondition(model.canExport && !fm.fileExists(atPath:export.path))
    model.exportCSV(to:export,generation:model.generation)
    settle { model.busy.isEmpty }
    let original = try String(contentsOf:export,encoding:.utf8)
    precondition(original=="machine,source\ndemo,cached\n" && mock.approved==1)
    mock.wrongRevision = true
    model.exportCSV(to:export,generation:model.generation)
    settle { model.busy.isEmpty }
    let unchanged = try String(contentsOf:export,encoding:.utf8)
    precondition(unchanged==original && model.message.contains("changed"))
    model.cached()
    settle { model.busy.isEmpty }
    precondition(model.snapshot==nil && model.saved==shortcut && mock.queries.last?[1]=="open-view")
    mock.wrongRevision = false
    model.exitSaved()
    settle { model.busy.isEmpty }
    saved.previewRemove(shortcut)
    settle { !saved.busy }
    precondition(mock.writes==1 && saved.review != nil)
    saved.cancel()
    precondition(mock.writes==1 && saved.review==nil)
    saved.previewRemove(shortcut)
    settle { !saved.busy }
    saved.apply()
    settle { !saved.busy }
    precondition(mock.writes==2 && saved.rows.isEmpty && model.saved==nil)
    mock.approved = 0
    let details = FleetSavedRoute.describe(["analytics","--details","--hour","9","--unassigned-task"])
    precondition(details.contains("Details") && details.contains("Hour 9") && details.contains("Unassigned Task"))
    let storage = model.chosen!
    var fixed = FleetToolSelection(tool:"storage",since:String(mock.now-7*86400),until:String(mock.now),
                                   filters:["--bucket":"hour","--timezone":"UTC"])
    precondition(fixed.arguments(for:storage)?.contains("UTC")==true)
    fixed.since = String(mock.now-32*86400)
    precondition(fixed.arguments(for:storage)==nil)
    fixed.filters = [:]
    precondition(fixed.arguments(for:storage) != nil)
    fixed.since = String(mock.now-91*86400)
    precondition(fixed.arguments(for:storage)==nil)
    let hardware = FleetToolAction(shortcut:"hardware-cost",host:"demo",target:mock.id)!
    let costForm:ObjectMap = ["arguments":["preview","demo","hardware-cost"],
       "fields":[["label":"USD"],["value":"36"],["label":"Start"],["value":"100"]]]
    let cost = hardware.prefill(["id":"demo","machineID":mock.id,"actions":[costForm]])
    precondition((cost?["fields"] as? [ObjectMap])?.count==4 && cost?["expectedTarget"] as? String==mock.id)
    precondition(FleetToolAction(shortcut:"--apply",host:"demo",target:mock.id)==nil)
    let record = String(repeating:"c",count:32)
    let report:ObjectMap = ["tool":"incidents","fleet":model.evidence!]
    for (state,verb) in [("open","incident-ack"),("acknowledged","incident-unack"),("recovered","incident-clear")] {
      let row:ObjectMap = ["actionKind":"incident","actionID":record,"state":state]
      guard let intent = FleetToolAction(item:row,report:report) else { fatalError("Expected incident action") }
      let form:ObjectMap = ["arguments":["preview","demo",verb],"fields":[["label":"Managed incident ID"]]]
      var machine:ObjectMap = ["id":"demo","machineID":mock.id,"actions":[form]]
      let planned = intent.prefill(machine)
      let fields = planned?["fields"] as? [ObjectMap]
      precondition(fields?.first?["value"] as? String == record && fields?.first?["locked"] as? Bool == true)
      precondition(planned?["expectedTarget"] as? String == mock.id)
      precondition(intent.prefill(machine,now:mock.now+600) == nil)
      if verb=="incident-ack" {
        let cost:ObjectMap = ["tool":"incidents costs","fleet":model.evidence!]
        let identified = FleetToolAction(item:row,report:cost)!
        var seconds = form
        seconds["fields"] = [["label":"Managed incident ID"],["label":"Seconds","value":"3600"]]
        machine["actions"] = [seconds]
        let values = identified.prefill(machine)
        precondition((values?["fields"] as? [ObjectMap])?.last?["value"] as? String == "3600")
        precondition((values?["effect"] as? String)?.contains("costs-control")==true)
      }
      machine["machineID"] = mock.other
      precondition(intent.prefill(machine) == nil)
      precondition(FleetToolAction(item:row,report:["tool":"storage folders","fleet":model.evidence!]) == nil)
    }
    let current = model.generation
    let start = String(mock.now-3600), end = String(mock.now)
    let scope = ["storage","writers","--since",start,"--until",end,"--by","run","--limit","100","--json"]
    for bad in [scope + ["--labels"],scope + ["--source","live"],scope + ["--filter-by","run","--filter","bad"],
                ["storage","footprint","scan"],["storage","--since","1","--until",end],
                ["storage","health","--refresh"]] {
      model.inspect(bad)
      precondition(model.generation == current && mock.approved==0)
    }
    let drill = scope + ["--filter-by","chain","--filter","0123456789abcdef"]
    model.inspect(drill)
    settle { model.busy.isEmpty }
    precondition(model.selection.tool=="storage writers" && model.path.count==1)
    precondition(mock.queries.last!.contains("0123456789abcdef") && mock.approved==0)
    model.preview(now:mock.now)
    let expired = model.review!
    model.confirm(expired,now:mock.now+121)
    precondition(mock.approved==0 && model.review==nil)
    model.preview()
    let obsolete = model.review!
    model.goBack()
    model.confirm(obsolete)
    settle { model.busy.isEmpty }
    precondition(model.selection.tool=="storage" && model.path.isEmpty && mock.approved==0)
    for tool in model.tools {
      model.select(FleetToolModel.initial(tool.id))
      settle { model.busy.isEmpty }
      if tool.pair {
        precondition(!model.canContact && !model.canRead)
        model.version(\.before,"1.0")
        model.version(\.after,"1.0")
        precondition(!model.canContact)
        model.version(\.after,"--source live")
        precondition(!model.canContact)
        model.version(\.after,"1.1.3")
        precondition(model.canContact)
        model.cached()
        settle { model.busy.isEmpty }
        precondition(mock.queries.last!.contains("1.0") && mock.queries.last!.contains("1.1.3"))
      }
      precondition(model.canContact == tool.available)
      if !tool.available {
        model.preview()
        precondition(model.review==nil && !tool.summary.isEmpty && model.snapshot==nil)
      }
    }
    precondition(FleetToolSelection.pairValid("6.2","6.2.1"))
    precondition(!FleetToolSelection.pairValid("1.0","1.0"))
    precondition(!FleetToolSelection.pairValid("0.4","4.7\n"))
    let query = model.tools.first { $0.id=="query" }!
    var selector = FleetToolSelection(tool:"query",group:"model",filters:["--left":mock.id,"--right":mock.other])
    precondition(selector.arguments(for:query)?.contains(mock.id)==true)
    selector.filters["--right"] = mock.id
    precondition(selector.arguments(for:query)==nil)
    selector.filters = ["--provider":"--source"]
    precondition(selector.arguments(for:query)==nil)
    selector.filters = ["--apply":"yes"]
    precondition(selector.arguments(for:query)==nil)
    selector.filters = ["--model":mock.other,"--provider":"claude"]
    model.select(selector)
    settle { model.busy.isEmpty }
    precondition(mock.queries.last!.contains(mock.other) && mock.queries.last!.contains("claude") && mock.approved==0)
    let prior = mock.queries.count
    model.select(.init(tool:"disk live",filters:["--sample":""]))
    precondition(model.liveOnly && model.canContact && !model.canExport && mock.queries.count==prior)
    model.cached()
    precondition(mock.queries.count==prior && model.snapshot==nil)
    model.preview()
    precondition(model.review?.summary.contains("one-time")==true)
    model.review = nil
    let analytics = model.tools.first { $0.id=="analytics" }!
    let byAccount = FleetToolSelection(tool:"analytics",group:"account",
      filters:["--details":"","--unassigned-task":"","--timezone":"UTC","--offset":"20"])
    precondition(byAccount.arguments(for:analytics)?.contains("")==false)
    model.select(byAccount)
    settle { model.busy.isEmpty }
    precondition(model.snapshot != nil && model.canExport && mock.queries.last!.contains("--details") && mock.approved==0)
    model.select(.init(tool:"impact",filters:["--at":String(mock.now-3600)]))
    settle { model.busy.isEmpty }
    precondition(model.snapshot != nil && mock.queries.last!.contains("--at") && !mock.queries.last!.contains("--since"))
    model.select(.init(tool:"finance",group:"project",month:"2026-01"))
    settle { model.busy.isEmpty }
    precondition(mock.queries.last!.contains("2026-01") && mock.queries.last!.contains("project"))
    model.preview()
    model.confirm(model.review!)
    settle { model.busy.isEmpty }
    precondition(mock.approved==1 && model.evidence?["source"] as? String == "live")
    mock.wrongMachine = true
    model.cached()
    settle { model.busy.isEmpty }
    precondition(model.snapshot==nil && !model.message.isEmpty)
    mock.wrongMachine = false
    mock.hold = true
    model.preview()
    model.confirm(model.review!)
    precondition(mock.started.wait(timeout:.now()+5) == .success)
    model.selectHost("spare")
    precondition(model.snapshot==nil)
    mock.release.signal()
    settle { model.busy.isEmpty }
    precondition(model.evidence?["host"] as? String == "spare" && !model.canContact)
    model.tick(now:mock.now+600)
    precondition(model.snapshot==nil && model.message.contains("expired"))
    model.selectHost("demo")
    settle { model.busy.isEmpty }
    mock.revoked = true
    model.tick(now:mock.now+200)
    settle { model.snapshot==nil }
    precondition(!model.canContact && mock.approved==2)
    model.stop()
    print("PASS • managed reports, private writer selection, live review, changed targets, late reply and grant expiry")
  }
}
