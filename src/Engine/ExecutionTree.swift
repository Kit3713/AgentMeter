import Foundation
import AgentMeterCore

/// Each node has at most one parent. Usage IDs are local to a source and
/// session. Process IDs include the OS birth counter, which can be boot-relative.
private final class ExecutionNode {
  enum Kind: String { case session, turn, helper, job, process, unassigned }
  let id: String, kind: Kind, label: String
  var parent: String?, source: Int?
  var first: Int?, last: Int?, started: Int?, ended: Int?, idleSince: Int?
  var model: String?, provider: String?, pid: Int?
  var state = "unknown", confidence = "high", evidence: String
  var aborted = false
  var direct = ExecutionTotals(), inclusive = ExecutionTotals()
  var depth = 0

  init(_ id: String, _ kind: Kind, _ label: String, source: Int?, parent: String?, evidence: String) {
    self.id = id
    self.kind = kind
    self.label = label
    self.source = source
    self.parent = parent
    self.evidence = evidence
  }

  func observe(_ t: Int) {
    first = min(first ?? t, t)
    last = max(last ?? t, t)
  }

  func json(at: Int, load: Load?, details: Bool) -> [String: Any] {
    var row: [String: Any] = [
      "id": id, "depth": depth, "kind": kind.rawValue, "label": label, "state": state,
      "confidence": confidence, "evidence": evidence,
      "direct": direct.json(load, details: details), "inclusive": inclusive.json(load, details: details)
    ]
    row["parent"] = parent
    row["last"] = last
    row["pid"] = pid
    if let source { row["account"] = keys[source] }
    row["provider"] = provider ?? source.map(Report.family)
    if let started, let end = ended ?? (state == "busy" ? at : nil), end >= started {
      row["elapsedSeconds"] = end - started
    }
    // Silence between two measured responses isn't verified idle time.
    if let idleSince, idleSince <= at { row["idleSeconds"] = at - idleSince }
    if aborted { row["outcome"] = "aborted" }
    if details {
      row["explanation"] = ExecutionCommand.evidence[evidence]
      row["first"] = first
      row["started"] = started
      row["ended"] = ended
      row["model"] = model
      if let last, at >= last { row["sinceActivitySeconds"] = at - last }
    }
    return row
  }
}

final class ExecutionTree {
  private let query: ExecutionOptions
  private let snapshot: ExecutionSnapshot
  private let archiveAvailable: Bool
  private var nodes = [String: ExecutionNode]()
  private var overflow = false
  private var incompleteJobs = false
  private var unboundSessions = 0
  private var jobRoots = [Int: String]()
  private var ownerRoots = [Int: String]()
  private var sessionEnds = [String:Int]()
  private var conflicts = 0
  private var indexCoverage = [String: Any]()
  // Bound peak memory even on a request that spans an entire large archive.
  private static let nodeLimit = 50_000

  init(_ query: ExecutionOptions, archive: Archive?, snapshot: ExecutionSnapshot) throws {
    self.query = query
    self.snapshot = query.live ? snapshot : ExecutionSnapshot(now: query.until - 1)
    archiveAvailable = archive != nil
    if let db = archive {
      try db.withSnapshot {
        indexCoverage = try db.coverage()
        try db.visitTurns(query.from, query.until) { turn in
          if !overflow { add(turn) }
        }
        try db.visit(query.from, query.until, helpers: true) { _, fact in
          if !overflow { add(fact) }
        }
      }
    }
    if query.live && !overflow {
      addAgents()
      addProcesses()
    }
    guard !overflow else {
      throw EngineFailure("Too many tree nodes. Select a shorter period with --since and --until.", 2)
    }
  }

  private func node(_ id: String, _ kind: ExecutionNode.Kind, _ label: String,
                    source: Int?, parent: String? = nil, evidence: String) -> ExecutionNode {
    if let row = nodes[id] { return row }
    let row = ExecutionNode(id, kind, label, source: source, parent: parent, evidence: evidence)
    if nodes.count == Self.nodeLimit { overflow = true }
    else { nodes[id] = row }
    return row
  }

  private static func safeKey(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.count <= 64 && value.utf8.allSatisfy {
      (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) ||
        $0 == 45 || $0 == 95 || $0 == 46
    }
  }

  private func session(_ source: Int, _ key: String) -> ExecutionNode {
    let prefix = keys[source] + "-"
    let valid = key.hasPrefix(prefix) && key != prefix && Self.safeKey(key)
    let id = valid ? key : prefix + "/unassigned"
    let row = node(id, valid ? .session : .unassigned, valid ? id : "Unassigned session",
                   source: source, evidence: valid ? "session-log" : "invalid-session")
    if !valid { row.confidence = "unknown" }
    return row
  }

  private func turn(_ parent: ExecutionNode, _ key: String) -> ExecutionNode {
    node(parent.id + "/turn-" + key, .turn, "Turn " + key.prefix(8), source: parent.source,
         parent: parent.id, evidence: "response-turn")
  }

  private func add(_ observation: ExecutionTurn) {
    guard sources.indices.contains(observation.source), Self.safeKey(observation.key) else { return }
    let owner = session(observation.source, observation.session)
    if observation.providerKey == nil {
      if let at = observation.ended ?? observation.started { owner.observe(at) }
      if let end = observation.ended { sessionEnds[owner.id] = max(sessionEnds[owner.id] ?? 0,end) }
      return
    }
    let row = turn(owner, observation.key)
    row.started = observation.started
    row.ended = observation.ended
    row.aborted = observation.aborted
    if let start = observation.started { row.observe(start); owner.observe(start) }
    if let end = observation.ended {
      row.observe(end)
      owner.observe(end)
      row.state = "finished"
      row.evidence = observation.aborted ? "turn-aborted" : "turn-completed"
    } else {
      row.evidence = "turn-started"
    }
    if let start = row.started, let end = row.ended, start > end {
      row.state = "unknown"
      row.confidence = "unknown"
      row.evidence = "conflicting-times"
    }
  }

  private func helper(_ owner: ExecutionNode, _ key: String) -> ExecutionNode {
    node(owner.id + "/helper-" + key, .helper, "Helper " + key, source: owner.source,
         parent: owner.id, evidence: "helper-log")
  }

  private func unassigned(_ owner: ExecutionNode, _ reason: String) -> ExecutionNode {
    let row = node(owner.id + "/unassigned-" + reason, .unassigned, "Unassigned usage",
                   source: owner.source, parent: owner.id, evidence: reason)
    row.confidence = "unknown"
    conflicts += 1
    return row
  }

  private func add(_ fact: Fact) {
    guard sources.indices.contains(fact.source) else { return }
    let owner = session(fact.source, fact.session)
    owner.observe(fact.time)
    let row: ExecutionNode
    if fact.helperAmbiguous == true || (fact.helper != nil && fact.turnKey != nil) {
      row = unassigned(owner, "conflicting-links")
    } else if let key = fact.helper {
      row = Self.safeKey(key) ? helper(owner, key) : unassigned(owner, "invalid-helper")
    } else if let key = fact.turnKey, Self.safeKey(key) {
      let candidate = turn(owner, key)
      if (candidate.started ?? 0) > fact.time || (candidate.ended ?? Int.max) < fact.time {
        row = unassigned(owner, "outside-turn")
      } else {
        row = candidate
      }
    } else {
      row = owner
    }
    row.observe(fact.time)
    if query.details, row.last == fact.time, fact.model.utf8.count <= 120,
       !fact.model.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) {
      row.model = fact.model
    }
    row.direct.add(fact)
  }

  private func addAgents() {
    let waits = Set((snapshot.meter?.waiting ?? []).map(\.id))
    for agent in snapshot.agents where !overflow {
      guard sources.indices.contains(agent.provider), sources[agent.provider].enabled,
            agent.last > 0, agent.last <= snapshot.now + 5 else { continue }
      let owner = session(agent.provider, agent.id)
      guard !snapshot.duplicatedSessions.contains(agent.id), owner.kind == .session else {
        owner.confidence = "unknown"
        owner.evidence = "conflicting-sessions"
        continue
      }
      let process = snapshot.process(for: agent)
      if let process { ownerRoots[process.id] = owner.id }
      else if agent.processID != nil { unboundSessions += 1 }
      let codex = sources[agent.provider].kind == 0
      if agent.last >= query.from { owner.observe(agent.last) }
      if waits.contains(agent.id), process != nil, !agent.running,
         agent.last <= (snapshot.meter?.updated ?? 0), sources[agent.provider].kind == 1,
         ["Waiting","Waiting for input","Waiting for permission"].contains(agent.signal ?? "") {
        owner.state = "waiting"
        owner.evidence = "provider-wait"
        owner.idleSince = agent.last
      } else if agent.running && (!codex || agent.last >= snapshot.now - 900) {
        owner.state = "busy"
        owner.evidence = codex ? "live-turn" : (process == nil ? "busy-signal" : "busy-process")
        owner.started = agent.busySince
        if !codex && process == nil { owner.confidence = "medium" }
        if codex, let key = agent.turnKey, Self.safeKey(key) {
          let child = turn(owner, key)
          if child.ended == nil {
            child.state = "busy"
            child.evidence = "live-turn"
            child.started = child.started ?? agent.busySince
            child.observe(agent.last)
          } else {
            // The index can commit a completion just before the cache is replaced.
            owner.state = "unknown"
            owner.evidence = "conflicting-turn-signals"
            owner.confidence = "unknown"
          }
        }
      } else if agent.signal == "Codex turn ended", agent.last >= query.from {
        owner.state = "finished"
        owner.evidence = "turn-ended"
      }
      for child in agent.children ?? [] where Self.safeKey(child.id) && child.time >= query.from &&
          child.time <= snapshot.now {
        helper(owner, child.id).observe(child.time)
      }
      if agent.jobsPartial == true { incompleteJobs = true }
      for job in agent.jobs ?? [] where Self.safeKey(job.id) && job.pid > 0 {
        let verified = snapshot.process(for: job, owner: agent)
        let parent = verified == nil ? owner.id : process.map(processID) ?? owner.id
        let task = node(owner.id + "/job-" + job.id, .job, "Job " + job.id, source: agent.provider,
                        parent: parent, evidence: verified == nil ? "terminal-job" : "terminal-process")
        task.pid = job.pid
        if job.start > 0 && job.start <= snapshot.now { task.started = job.start; task.observe(job.start) }
        task.state = "busy"
        if let verified { jobRoots[verified.id] = task.id }
        else { task.confidence = "medium" }
      }
    }
  }

  private func processID(_ row: ImpactRow) -> String {
    "pid-\(row.id)@" + (row.born.map(String.init) ?? "unknown")
  }

  private func addProcesses() {
    guard let load = snapshot.impact?.load, load.t >= query.from else { return }
    for row in snapshot.processes.values where !overflow {
      let id = processID(row)
      let basename = Self.safeKey(row.name) ? row.name : "Process"
      let proc = node(id, .process, "\(basename) · \(row.id)", source: nil, evidence: "unbound-process")
      proc.pid = row.id
      proc.provider = ProcessTracker.brand(row.name) ?? (Self.safeKey(row.provider) ? row.provider : nil)
      proc.direct.add(row, validInterval: am_process_seconds(load.seconds))
      var parent: String?
      if let p = snapshot.processes[row.parent] {
        if let pBorn = p.born, let born = row.born, pBorn > 0, born >= pBorn, p.id != row.id {
          parent = processID(p)
          proc.evidence = "os-parent"
        } else {
          proc.evidence = "parent-identity-mismatch"
          proc.confidence = "unknown"
        }
      } else if row.child {
        proc.evidence = "parent-unavailable"
        proc.confidence = "unknown"
      }
      // Insert a verified session or job on its existing process edge. A nested
      // provider keeps its OS ancestors and contributes to exactly one branch.
      if let job = jobRoots[row.id] { parent = job }
      if let session = ownerRoots[row.id], let owner = nodes[session] {
        owner.parent = parent
        parent = owner.id
        proc.evidence = "session-process"
        proc.confidence = "high"
      }
      proc.parent = parent
      if parent == nil { proc.confidence = "unknown" }
    }
  }

  // Walk iteratively, including malformed cycles, without unbounded recursion or
  // an arbitrary ancestry-depth cutoff. A conflicting edge never owns counters.
  private func detachCycles() {
    var done = Set<String>()
    for root in nodes.keys where !done.contains(root) {
      var chain = [String](), positions = [String: Int]()
      var next: String? = root
      while let key = next, let row = nodes[key], !done.contains(key) {
        if let start = positions[key] {
          for id in chain[start...] {
            nodes[id]?.parent = nil
            nodes[id]?.confidence = "unknown"
            nodes[id]?.evidence = "conflicting-ancestry"
          }
          break
        }
        positions[key] = chain.count
        chain.append(key)
        next = row.parent
      }
      done.formUnion(chain)
    }
  }

  private func ordered(selectionKey: Report.SelectionKey) rethrows -> [ExecutionNode] {
    detachCycles()
    var children = [String: [ExecutionNode]]()
    for row in nodes.values {
      if row.state == "unknown" && row.confidence != "unknown" {
        if row.kind == .session, let end = sessionEnds[row.id], row.last == end {
          row.state = "finished"
          row.evidence = "turn-ended"
        } else if query.live, let last = row.last, AgentActivity.isRecent(last,now:snapshot.now) {
          row.state = "recent"
        }
      }
      if let parent = row.parent, nodes[parent] == nil { row.parent = nil }
      children[row.parent ?? "", default: []].append(row)
    }
    func orderedBefore(_ a: ExecutionNode, _ b: ExecutionNode) -> Bool {
      let activeA = a.state == "busy" || a.state == "waiting"
      let activeB = b.state == "busy" || b.state == "waiting"
      if activeA != activeB { return activeA }
      if a.last != b.last { return (a.last ?? 0) > (b.last ?? 0) }
      return a.id < b.id
    }
    var stack = (children[""] ?? []).sorted(by: orderedBefore).reversed().map { $0 }
    var selected = [ExecutionNode](), included = Set<String>(), underRoot = Set<String>()
    while let row = stack.popLast() {
      if let descendants = children[row.id] {
        stack.append(contentsOf: descendants.sorted(by: orderedBefore).reversed())
      }
      if row.source == nil, let parent = row.parent { row.source = nodes[parent]?.source }
      if let root = query.root {
        if !underRoot.contains(row.parent ?? ""), try selectionKey("tree",row.id) != root { continue }
        underRoot.insert(row.id)
      }
      if let account = query.account, row.source != account { continue }
      let linked = row.parent.flatMap { included.contains($0) ? nodes[$0] : nil }
      if let state = query.state, linked == nil && row.state != state { continue }
      row.parent = linked?.id
      row.depth = (linked?.depth ?? -1) + 1
      row.inclusive = row.direct
      selected.append(row)
      included.insert(row.id)
    }
    return selected
  }

  func report() -> [String: Any] {
    report { _,id in id }
  }

  func report(selectionKey: Report.SelectionKey) rethrows -> [String: Any] {
    let selected = try ordered(selectionKey:selectionKey)
    var overall = ExecutionTotals(), roots = 0, unbound = 0
    for row in selected.reversed() {
      if let id = row.parent, let parent = nodes[id] {
        parent.inclusive.combine(row.inclusive)
      } else {
        roots += 1
        overall.combine(row.inclusive)
      }
      if row.kind == .process && row.source == nil { unbound += 1 }
    }
    let load = snapshot.impact?.load
    let page = selected.dropFirst(query.offset).prefix(query.limit)
    let entries = page.map { $0.json(at: query.until - 1, load: load, details: query.details) }
    var coverage: [String: Any] = [
      "archive": archiveAvailable ? "indexed" : "unavailable",
      "sessions": query.live ? snapshot.meterState : "historical",
      "resources": query.live ? snapshot.impactState : "historical",
      "conflictingRecords": conflicts, "unboundSessions": unboundSessions,
      "unboundProcesses": unbound, "jobsPartial": incompleteJobs,
      "duplicatePIDs": snapshot.duplicatedProcesses.count,
      "duplicateSessions": snapshot.duplicatedSessions.count
    ]
    coverage["partial"] = !archiveAvailable || (indexCoverage["partial"] as? Bool == true) ||
      (indexCoverage["retentionCutoff"] as? Int ?? 0) > query.from || incompleteJobs ||
      !snapshot.duplicatedProcesses.isEmpty || !snapshot.duplicatedSessions.isEmpty ||
      snapshot.meter?.problems.isEmpty == false
    coverage["lastIndexed"] = indexCoverage["lastIndexed"]
    coverage["retentionCutoff"] = indexCoverage["retentionCutoff"]
    if let load {
      coverage["sampleAt"] = load.t
      coverage["sampleSeconds"] = load.seconds
      coverage["cores"] = load.cores
    }
    let more = query.offset + page.count < selected.count
    var result: [String: Any] = [
      "schema": 1, "from": query.from, "until": query.until, "matches": selected.count, "roots": roots,
      "overall": overall.json(load, details: query.details), "coverage": coverage, "rows": entries,
      "offset": query.offset, "truncated": more
    ]
    if more { result["nextOffset"] = query.offset + page.count }
    if query.details {
      result["accounts"] = sources.indices.filter { sources[$0].enabled }.map { keys[$0] }
      // A page may begin deep in one branch and then return to several
      // earlier parents. Carry only the absent direct parents needed by
      // this page, with no measurements, extra rows or offset changes.
      if query.offset > 0 {
        let visible = Set(page.map(\.id))
        var parents = [String:[String:Any]]()
        for item in page {
          guard let id = item.parent, !visible.contains(id), parents[id] == nil,
                let parent = nodes[id] else { continue }
          parents[id] = ["label":parent.label, "depth":parent.depth]
        }
        if !parents.isEmpty { result["continuationParents"] = parents }
      }
    }
    return result
  }
}
