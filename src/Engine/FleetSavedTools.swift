import Foundation

/// A view saves a typed report selection on its controller. No response,
/// destination address, transport option or executable string is persisted.
/// Revisiting one uses exactly the same grant and freshness checks as inspect.
enum FleetSavedTools {
  typealias Options = FleetControlCommand.Options
  typealias Binding = FleetTools.Binding
  private static let capacity = 64
  private static let invalid = EngineFailure("Use a view name starting with a lowercase letter and up to 48 lowercase letters, digits, hyphens or underscores. See manage --help.")
  private static let unavailable = EngineFailure("The saved view or its enrollment is unavailable. Check manage views and the current installation ID.",2)
  private static let corrupt = EngineFailure("The local Fleet views file could not be verified. The saved selection was not used.",2)

  private static func validName(_ name:String) -> Bool {
    guard (1...48).contains(name.utf8.count), let first = name.utf8.first, (97...122).contains(first) else { return false }
    return name.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }
  }

  private struct View:Codable,Equatable {
    let name:String
    let host:String
    let target:String
    let enrollment:String
    let createdAt:Int
    let revision:String
    let query:FleetToolQuery

    var valid:Bool {
      validName(name) && host == host.lowercased() && MachineReport.validName(host) &&
        FleetID.valid(target) && FleetID.valid(enrollment) && FleetID.valid(revision) &&
        (1...4_102_444_800).contains(createdAt) && query.quotaWait == nil && query.valid(at:createdAt)
    }

    func matches(_ binding:Binding, owner:String) -> Bool {
      owner == binding.actor && host == binding.alias && target == binding.target &&
        enrollment == binding.revision && query.allowed(for:binding.device.role)
    }

    func row(active:Bool) throws -> ObjectMap {
      // An invalidated view is visible only in the owner's unfiltered list,
      // with enough information to delete it, never its prior selector.
      var item:ObjectMap = ["name":name,"createdAt":createdAt,"revision":revision,
                            "state":active ? "ready" : "unavailable"]
      if active {
        item["host"] = host
        item["machineID"] = target
        item["tool"] = query.name.rawValue
        item["permission"] = query.permission.rawValue
        item["permissions"] = query.combinedScopes
        item["liveOnly"] = query.liveOnly
        item["arguments"] = query.arguments
        item["query"] = try JSONSerialization.jsonObject(with:JSONEncoder().encode(query))
      }
      return item
    }
  }

  private struct Store:Codable,Equatable {
    var schema = 1
    let owner:String
    var entries:[View] = []
    var valid:Bool {
      schema == 1 && FleetID.valid(owner) && entries.count <= capacity &&
        Set(entries.map(\.name)).count == entries.count && entries.allSatisfy(\.valid)
    }
  }

  static func file(for owner:String) -> URL {
    support.appendingPathComponent("fleet-views-" + owner + ".json")
  }
  private static func read(_ owner:String) throws -> Store {
    guard FleetID.valid(owner) else { throw unavailable }
    let url = file(for:owner)
    do {
      guard fm.fileExists(atPath:url.path) else { return Store(owner:owner) }
      #if !os(Windows)
      let attributes = try fm.attributesOfItem(atPath:url.path)
      guard let mode = attributes[.posixPermissions] as? NSNumber, mode.intValue & 0o077 == 0,
            let user = attributes[.ownerAccountID] as? NSNumber, user.uint32Value == getuid() else { throw corrupt }
      #endif
      guard let contents = HubRole.limited(url,131_072) else { throw corrupt }
      let store = try FinanceFile.decode(Store.self,from:contents)
      guard store.valid, store.owner == owner else { throw corrupt }
      return store
    } catch { throw corrupt }
  }

  private static func list(_ options:Options,now:Int) throws -> ObjectMap {
    try options.check(0,["--host","--expected-id"])
    let key = options.values["--host"]?.lowercased()
    let expected = options.values["--expected-id"]
    guard key.map(MachineReport.validName) != false, expected == nil || key != nil,
          expected.map(FleetID.valid) != false else { throw unavailable }
    var rows = [ObjectMap]()
    if let policy = try FleetPolicy.load(), let owner = policy.publicID {
      let store = try read(owner)
      var bindings = [String:Binding]()
      var visited = Set<String>()
      for entry in store.entries.sorted(by:{ $0.name < $1.name }) {
        guard key == nil || key == entry.host else { continue }
        if visited.insert(entry.host).inserted {
          bindings[entry.host] = try? Binding(entry.host,expected:expected)
        }
        let active = bindings[entry.host].map { entry.matches($0,owner:owner) } == true &&
          entry.query.valid(at:now)
        if active || key == nil { rows.append(try entry.row(active:active)) }
      }
      guard try FleetPolicy.load() == policy else { throw unavailable }
    }
    return ["asOf":now,"rows":rows,"count":rows.count]
  }

  private static func lookup(_ options:Options,_ store:Store) throws -> View {
    guard let name = options.positional.first, validName(name) else { throw invalid }
    guard let item = store.entries.first(where: { $0.name == name }),
          options.values["--revision"].map({ $0 == item.revision }) != false,
          options.values["--expected-id"].map({ $0 == item.target }) != false else { throw unavailable }
    return item
  }

  private static func save(_ options:Options, owner:String, now:Int) throws -> View {
    guard let name = options.positional.first, validName(name) else { throw invalid }
    guard options.positional.count >= 3, options.values["--source"] == nil else {
      throw EngineFailure("Save only a report selection. Choose cached or live when opening the view.")
    }
    var request = try Options(["inspect"])
    request.positional = Array(options.positional.dropFirst())
    request.values = options.values
    let pinned = request.values.removeValue(forKey:"--enrollment-revision")
    let query = try FleetToolQuery(request,now:now)
    let binding = try Binding(request.positional[0],expected:request.values["--expected-id"])
    guard owner == binding.actor, pinned.map({ $0 == binding.revision }) != false,
          query.allowed(for:binding.device.role) else { throw unavailable }
    if query.nativeSample && binding.peer.windows { throw EngineFailure(FleetTools.sampleRequirement,2) }
    return View(name:name,host:binding.alias,target:binding.target,enrollment:binding.revision,
                createdAt:now,revision:FleetID.make(),query:query)
  }

  private static func edit(_ options:Options,now:Int) throws -> ObjectMap {
    let adding = options.action == "save-view"
    if !adding { try options.check(1,["--expected-id","--revision"],change:true) }
    guard let owner = try FleetPolicy.load()?.publicID else { throw unavailable }
    func update() throws -> ObjectMap {
      guard try FleetPolicy.load()?.publicID == owner else { throw unavailable }
      var store = try read(owner)
      let item:View
      if adding {
        item = try save(options,owner:owner,now:now)
        guard !store.entries.contains(where:{ $0.name == item.name }) else {
          throw EngineFailure("That view name is already in use. Remove the existing view or choose another name.")
        }
        guard store.entries.count < capacity else { throw EngineFailure("This controller already has 64 views.") }
        store.entries.append(item)
      } else {
        item = try lookup(options,store)
        store.entries.removeAll { $0.name == item.name }
      }
      guard store.valid else { throw corrupt }
      var result:ObjectMap = ["name":item.name,"applied":false,"count":store.entries.count]
      if adding {
        result["host"] = item.host
        result["tool"] = item.query.name.rawValue
        result["machineID"] = item.target
        result["enrollmentRevision"] = item.enrollment
        result["liveOnly"] = item.query.liveOnly
        result["permissions"] = item.query.combinedScopes
        result["arguments"] = item.query.arguments
      }
      if !adding || options.apply { result["revision"] = item.revision }
      guard options.apply else { return result }
      let journal = try FleetJournal(), request = FleetID.make()
      try journal.audit(options.action,"started",actor:owner,target:item.target,request:request,now:now)
      do {
        let data = try JSONEncoder().encode(store)
        guard data.count <= 131_072 else { throw corrupt }
        try HubRole.write(data,file(for:owner))
        guard try read(owner) == store else { throw corrupt }
        try journal.audit(options.action,"verified",actor:owner,target:item.target,request:request,now:now)
      } catch {
        try? journal.audit(options.action,"unknown",actor:owner,target:item.target,request:request,now:now)
        throw EngineFailure("Could not verify the local change. Check manage views and manage audit before retrying.",2)
      }
      result["request"] = request
      result["applied"] = true
      return result
    }
    return try options.apply ? IndexLease.withLock(FleetPolicy.file,update) : update()
  }

  static func run(_ options:Options,now:Int,transport:FleetExchange.Transport = FleetExchange.send) throws -> ObjectMap {
    switch options.action {
    case "views": return try list(options,now:now)
    case "save-view","remove-view": return try edit(options,now:now)
    case "open-view":
      try options.check(1,["--source","--expected-id","--revision"])
      let source = options.values["--source"] ?? "cached"
      guard source == "cached" || source == "live" else { throw FleetTools.invalid }
      guard let owner = try FleetPolicy.load()?.publicID else { throw unavailable }
      let selection = try lookup(options,read(owner))
      let binding = try Binding(selection.host,expected:selection.target)
      guard selection.matches(binding,owner:owner), selection.query.valid(at:now) else { throw unavailable }
      // The same inspection path refuses a one-shot switch in cached mode
      // and checks the selected platform before attempting live contact.
      return try FleetToolCSV.response(options,query:selection.query) {
        var report = try FleetTools.inspect(binding,query:selection.query,source:source,now:now,transport:transport)
        report["view"] = selection.name
        report["revision"] = selection.revision
        return report
      }
    default: throw invalid
    }
  }
}
