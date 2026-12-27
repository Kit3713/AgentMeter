import Foundation

extension FleetControlCommand {
  /// Enrollment is explicit and local to each endpoint. Only the operator
  /// on the managed host can grant an authenticated controller a capability.
  static func administer(_ options: Options, now: Int) throws -> [String:Any] {
    try ensureSupport()
    return try IndexLease.withLock(FleetPolicy.file) {
      guard var policy = try FleetPolicy.load() else {
        throw EngineFailure("Enable this profile with manage identity --apply first.", 2)
      }
      let before = policy
      var actor = policy.machineID
      var target = policy.machineID
      var preview: [String:Any] = [:]
      let id = FleetID.make()
      let flags = options.values
      let action = options.action
      guard let key = options.positional.first else { throw EngineFailure(help) }
      let alias = key.lowercased()

      switch action {
      case "enroll", "label":
        var allowed: Set<String> = ["--group", "--tags"]
        if action == "enroll" { allowed.formUnion(["--id", "--role", "--channel", "--sync"]) }
        try options.check(1, allowed, change: true)
        let old = policy.devices[alias]
        let group = flags["--group"].map { $0 == "-" ? nil : $0 } ?? old?.group
        let tags = flags["--tags"].map { value in
          value == "-" ? [] : value.split(separator:",", omittingEmptySubsequences:false).map(String.init)
        } ?? old?.tags ?? []
        guard group.map(MachineReport.validName) ?? true, tags.count <= 16,
              tags.allSatisfy(MachineReport.validName), Set(tags).count == tags.count else {
          throw EngineFailure("Use one group and up to 16 unique comma-separated tags. Use - to clear.")
        }
        var device: FleetDevice
        if action == "enroll" {
          guard let pin = flags["--id"], FleetID.valid(pin), pin != policy.machineID,
                let role = FleetRole(rawValue: flags["--role"] ?? "observer"),
                let channel = flags["--channel"], FleetPeer(host:channel, windows:false, models:false).valid,
                let sync = FleetDevice.Sync(rawValue: flags["--sync"] ?? "off") else { throw EngineFailure(help) }
          guard let peer = FleetHub.list().first(where: { $0.id == alias && $0.hub != true }),
                !FleetHub.paused(peer), let recent = MachineReport.read(FleetHub.file(peer)),
                recent.fresh(now), recent.machineID == pin, recent.id == peer.id,
                (recent.platform == "Windows") == peer.windows else {
            throw EngineFailure("Enrollment requires a fresh direct SSH report with this installation ID.", 2)
          }
          guard !policy.devices.contains(where: { $0.key != alias && $0.value.machineID == pin }) else {
            throw EngineFailure("This installation is already bound to another alias.", 2)
          }
          device = FleetDevice(machineID:pin, role:role, channel:channel, revision:FleetID.make(),
                               group:group, tags:tags, revoked:false, sync:sync)
        } else {
          guard let prior = old, !prior.revoked, !flags.isEmpty else { throw EngineFailure(help) }
          device = prior
          device.group = group
          device.tags = tags
        }
        guard device.valid else { throw EngineFailure(help) }
        policy.devices[alias] = device
        target = device.machineID
        preview = ["host":alias, "role":device.role.rawValue, "group":group as Any? ?? NSNull(),
                   "tags":tags, "channel":device.channel, "sync":device.synchronization.rawValue,
                   "priorID":old?.machineID as Any? ?? NSNull(), "approvedOnTarget":false]
      case "revoke":
        try options.check(1, change:true)
        guard var device = policy.devices[alias], !device.revoked else {
          throw EngineFailure("No active enrollment for this host.", 2)
        }
        target = device.machineID
        device.revoked = true
        policy.devices[alias] = device
        preview = ["host":alias, "effect":"Stop this controller's synchronization, polling and management of the device."]
      case "grant", "deny":
        actor = alias == "self" ? policy.machineID : alias
        guard FleetID.valid(actor) else { throw EngineFailure(help) }
        if action == "grant" {
          try options.check(1, ["--role","--allow","--hours"], change:true)
          guard let role = FleetRole(rawValue: flags["--role"] ?? ""),
                let allow = flags["--allow"],
                let hours = Int(flags["--hours"] ?? "24"), (1...720).contains(hours) else {
            throw EngineFailure(help)
          }
          let names = allow.split(separator:",", omittingEmptySubsequences:false)
          let scopes = Set(names.compactMap { FleetCapability(rawValue:String($0)) })
          let grant = FleetGrant(role:role, allow:scopes, revision:FleetID.make(), expires:now + hours * 3600)
          guard scopes.count == names.count, grant.valid else {
            throw EngineFailure("Requested operations exceed the role or include an unknown or duplicate permission.")
          }
          policy.grants[actor] = grant
          preview = ["role":role.rawValue, "allow":scopes.map(\.rawValue).sorted(), "expires":grant.expires,
                     "binding": actor == policy.machineID ? "local profile" : "restricted SSH key on this host"]
        } else {
          try options.check(1, change:true)
          guard policy.grants.removeValue(forKey: actor) != nil else {
            throw EngineFailure("No matching grant.", 2)
          }
          preview = ["effect":"Immediately reject new requests and invalidate pending previews from this controller."]
        }
        preview["controller"] = actor
        target = actor
      case "approve-update":
        try options.check(1, change:true)
        let approval = try FleetUpdate.approval(key)
        policy.approvedSlots[key] = approval
        preview = ["version":key, "manifest":approval, "effect":"Approve this staged CLI package. No process will be restarted."]
      default: throw EngineFailure(help)
      }
      guard policy.valid else { throw EngineFailure("Fleet policy capacity reached or settings invalid.", 2) }
      preview["target"] = target
      preview["applied"] = false
      guard options.apply else { return preview }
      let journal = try FleetJournal()
      try journal.audit(action, "started", actor:before.machineID, target:target, request:id, now:now)
      do {
        policy.revision = FleetID.make()
        try policy.save()
        if action == "revoke" {
          FleetRetry.clear(FleetPeer(host:alias,windows:false,models:false))
        }
        try journal.audit(action, "verified", actor:before.machineID, target:target, request:id, now:now)
      } catch {
        try? journal.audit(action, "unknown", actor:before.machineID, target:target, request:id, now:now)
        throw EngineFailure("Could not verify fleet settings. Inspect local grants and audit before retrying.", 2)
      }
      preview["request"] = id
      preview["applied"] = true
      return preview
    }
  }
}
