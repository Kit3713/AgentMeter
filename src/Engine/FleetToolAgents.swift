import Foundation

extension FleetToolFilters {
  var sessionSelection:MonitorCommand.SessionSelection {
    MonitorCommand.SessionSelection(include:{ agent in
      if let id = self.values["--session"], try self.identifier("session",agent.id) != id { return false }
      if let id = self.values["--account"], try self.identifier("account",keys[agent.provider]) != id { return false }
      if let id = self.values["--model"], try self.identifier("model",agent.model) != id { return false }
      return true
    }, evidence:projection.query.details ? self.agent : nil)
  }

  /// Extract only numeric counters and the local keys required for projection.
  /// A terminal job can be listed from a provider without a verified process.
  /// Only an unambiguous same-sample lifetime can supply a process selector.
  private func agent(_ agent:Agent,_ snapshot:ExecutionSnapshot) -> ObjectMap {
    func counts(_ raw:Counts) -> ObjectMap {
      ["input":raw.fresh,"cached":raw.cached,"output":raw.output,"total":raw.total,
       "uncached":raw.uncached,"write":raw.write as Any? ?? NSNull(),
       "thinking":raw.reasoning as Any? ?? NSNull()]
    }
    func attach(_ row:ImpactRow?,to result:inout ObjectMap) {
      guard let row, let born = row.born, born > 0,
            let load = snapshot.impact?.load, (0.1...95).contains(load.seconds) else { return }
      result["processID"] = "\(row.id)/\(born)"
      result["sampleSeconds"] = load.seconds
      result["sampleAt"] = load.t
      result["cpuPercent"] = load.share(row.cpu) as Any? ?? NSNull()
      result["memoryBytes"] = row.memory as Any? ?? NSNull()
      result["readBytes"] = row.read as Any? ?? NSNull()
      result["writtenBytes"] = row.written as Any? ?? NSNull()
      result["partial"] = row.taskIOPartial == true
    }
    var result:ObjectMap = ["counts":counts(agent.counts),"root":agent.id,"running":agent.running,
                            "resourceState":snapshot.impactState]
    if sources[agent.provider].kind != 5 { result["provider"] = Report.family(agent.provider) }
    result["busySince"] = agent.busySince
    result["reportedWait"] = agent.reportedWait
    result["contextCapacity"] = agent.contextCapacity
    result["records15m"] = agent.records15m
    result["jobsPartial"] = agent.jobsPartial
    result["last15m"] = agent.last15m.map(counts)
    result["previous15m"] = agent.previous15m.map(counts)
    result["models15m"] = agent.models15m?.mapValues(counts)
    result["signal"] = agent.signal
    attach(snapshot.process(for:agent),to:&result)
    if let review = agent.review {
      var item:ObjectMap = ["failed":review.failed,"blocked":review.blocked,"limited":review.limited,
                            "reported":review.reported,"longRun":review.longRun,"flagged":review.flagged]
      item["cacheBeforePct"] = review.cacheBeforePct
      item["cacheAfterPct"] = review.cacheAfterPct
      result["review"] = item
    }
    let limit = min(16,projection.query.limit)
    if let jobs = agent.jobs {
      result["jobCount"] = jobs.count
      result["jobs"] = jobs.prefix(limit).map { job -> ObjectMap in
        var row:ObjectMap = ["root":agent.id+"/job-"+job.id,"start":job.start,"tools":job.tools]
        attach(snapshot.process(for:job,owner:agent),to:&row)
        return row
      }
    }
    if let helpers = agent.children {
      result["helperCount"] = helpers.count
      result["children"] = helpers.prefix(limit).map { helper -> ObjectMap in
        ["key":agent.id+"/"+helper.id,"root":agent.id+"/helper-"+helper.id,
         "time":helper.time,"model":helper.model]
      }
    }
    return result
  }
}

extension FleetProjection {
  /// The tree uses stable local node keys. Expose additional selectors only
  /// when the node carries the complete identity required by that report.
  func treeDetail(_ raw:ObjectMap) throws -> ObjectMap {
    var row = ObjectMap()
    row["evidence"] = allowed(raw["evidence"],Set(ExecutionCommand.evidence.keys))
    row["outcome"] = allowed(raw["outcome"],["aborted"])
    guard let kind = raw["kind"] as? String, let id = raw["id"] as? String else { return row }
    switch kind {
    case "session":
      row["session"] = try secret(key == nil ? raw["session"] : id,section:"session")
    case "helper":
      if key == nil {
        row["helper"] = try secret(raw["helper"],section:"helper")
      } else {
        let parts = id.components(separatedBy:"/helper-")
        if parts.count == 2 { row["helper"] = try secret(parts.joined(separator:"/"),section:"helper") }
      }
    case "process":
      var label:String?
      if key == nil {
        row["processID"] = try secret(raw["processID"],section:"process")
        label = raw["tool"] as? String
      } else if let pid = raw["pid"] as? Int, pid > 0 {
        let prefix = "pid-\(pid)@"
        if id.hasPrefix(prefix), let born = UInt64(id.dropFirst(prefix.count)), born > 0 {
          row["processID"] = try secret("\(pid)/\(born)",section:"process")
        }
        let suffix = " · \(pid)"
        if let title = raw["label"] as? String, title.hasSuffix(suffix) { label = String(title.dropLast(suffix.count)) }
      }
      if let label, StorageTool.known(label) { row["tool"] = StorageTool.base(label) }
    default: break
    }
    return row
  }

  func agentDetail(_ raw:ObjectMap) throws -> ObjectMap {
    func attach(_ raw:ObjectMap,to target:inout ObjectMap) throws {
      guard let identity = try secret(raw["processID"],section:"process") else { return }
      target["processID"] = identity
      let metrics = fields(raw,"sampleSeconds sampleAt cpuPercent memoryBytes readBytes writtenBytes partial")
      target.merge(metrics) { old,_ in old }
    }
    var item = fields(raw,"busySince running reportedWait contextCapacity records15m jobsPartial jobCount helperCount truncated")
    item["provider"] = allowed(raw["provider"],Self.providers)
    item["resourceState"] = state(raw,"resourceState")
    item["signal"] = allowed(raw["signal"],["Codex turn started","Codex turn ended","Resumed Codex turn",
      "Live Claude terminal jobs","Claude busy status + live PID","Waiting","Waiting for input","Waiting for permission"])
    item["root"] = try secret(raw["root"],section:"tree")
    try attach(raw,to:&item)
    for key in ["counts","last15m","previous15m"] {
      if let value = raw[key] as? ObjectMap { item[key] = fields(value,"input cached output total uncached write thinking") }
    }
    if let review = raw["review"] as? ObjectMap {
      item["review"] = fields(review,"failed blocked limited reported longRun flagged cacheBeforePct cacheAfterPct")
    }
    item["models15m"] = try models(raw["models15m"],dimension:"model",counts:true)
    let limit = min(query.limit,16)
    if let jobs = raw["jobs"] as? [ObjectMap] {
      item["jobs"] = try jobs.prefix(limit).map { job -> ObjectMap in
        var row = fields(job,"start")
        row["root"] = try secret(job["root"],section:"tree")
        try attach(job,to:&row)
        if let tools = job["tools"] as? [String] {
          row["tools"] = Array(Set(tools).intersection(["Codex","Antigravity","Claude","Other AI"])).sorted()
        }
        return row
      }
    }
    if let children = raw["children"] as? [ObjectMap] {
      item["children"] = try children.prefix(limit).map { child -> ObjectMap in
        var row = fields(child,"time")
        row["root"] = try secret(child["root"],section:"tree")
        row["key"] = try secret(child["key"],section:"helper")
        row["model"] = try secret(child["model"],section:"model")
        return row
      }
    }
    if (item["jobCount"] as? Int ?? 0) > limit || (item["helperCount"] as? Int ?? 0) > limit ||
      (raw["models15m"] as? ObjectMap)?.count ?? 0 > query.limit { item["truncated"] = true }
    return item
  }

  /// History columns reference the report's ordered account array. Never infer
  /// an account from a numeric index in the controller's own configuration.
  func history(_ input:ObjectMap) throws -> ObjectMap {
    var result = ObjectMap()
    let rows = input["rows"] as? [ObjectMap] ?? []
    let keys = input["keys"] as? [String] ?? []
    guard keys.count <= 128 else { throw FleetTools.corrupt }
    result["keys"] = try keys.map { value -> String in
      guard let id = try secret(value,section:"account") else { throw FleetTools.corrupt }
      return id
    }
    result["rows"] = try rows.prefix(query.limit).map { raw -> ObjectMap in
      var row = fields(raw,"start total")
      guard let list = raw["counts"] as? [Int], list.count == keys.count,
            list.allSatisfy({ $0 >= 0 }) else { throw FleetTools.corrupt }
      row["counts"] = list
      return row
    }
    if rows.count > query.limit { result["truncated"] = true }
    return result
  }
}
