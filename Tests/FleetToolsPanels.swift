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
      let now = epoch()
      let id = String(repeating:"a",count:32)
      let other = String(repeating:"b",count:32)
      func request(_ args:[String]) throws -> ObjectMap {
        queries.append(args)
        precondition(args.first == "manage" && args.last == "--json")
        precondition(Set(args).isDisjoint(with:["--labels","--apply","--start","--refresh","--scan","--path"]))
        if args[1] == "list" {
          return ["rows":[["host":"demo","machineID":id,"state":"fresh"],
                          ["host":"spare","machineID":other,"state":"stale"]]]
        }
        let host = args[2], identity = host == "demo" ? id : other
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
        precondition(args[1]=="inspect")
        let options = try FleetControlCommand.Options(Array(args.dropFirst()))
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
        return ["tool":query.name.rawValue,"fleet":info,"from":now-86400,"until":now,"display":["rows":[]]]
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
