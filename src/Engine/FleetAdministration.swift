import Foundation

extension FleetControlCommand {
  /// Enrollment is explicit and local to each endpoint. Only the operator
  /// on the managed host can grant an authenticated controller a capability.
  static func administer(_ original: Options, now: Int) throws -> [String:Any] {
    var options = original
    let expected = options.values.removeValue(forKey:"--expected")
    guard expected == nil || options.apply else { throw EngineFailure(help) }
    try ensureSupport()
    return try IndexLease.withLock(FleetPolicy.file) {
      guard var policy = try FleetPolicy.load() else {
        throw EngineFailure("Enable this profile with manage identity --apply first.", 2)
      }
      // Alert enrollment checks a proposal revision that also includes
      // the public key, controller, duration and chosen collection scopes.
      if let expected, options.action != "approve-alerts", policy.revision != expected { throw FleetOperator.changed }
      let before = policy
      var actor = policy.machineID
      var target = policy.machineID
      var preview: [String:Any] = [:]
      let id = FleetID.make()
      let flags = options.values
      let action = options.action
      guard policy.enabled != false || action == "forget" || action == "withdraw-update" else {
        throw EngineFailure("Identity sharing is disabled. Use manage identity --apply before granting access.",2)
      }
      let key = options.positional.first ?? ""
      let alias = key.lowercased()

      switch action {
      case "disable":
        try options.check(0,change:true)
        policy.enabled = false
        policy.grants.removeAll()
        policy.privateReview = nil
        for id in policy.devices.keys { policy.devices[id]?.revoked = true }
        preview = ["effect":"Stop sharing this ID in future reports, remove all local grants and revoke every enrolled device. Existing phone or SSH exports stay configured."]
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
          guard old?.revoked != true else {
            throw EngineFailure("Remove this registration and clear its block before re-enrolling.",2)
          }
          guard let pin = flags["--id"], FleetID.valid(pin), pin != policy.machineID,
                let role = FleetRole(rawValue: flags["--role"] ?? "observer"),
                let channel = flags["--channel"], FleetPeer(host:channel, windows:false, models:false).valid,
                let sync = FleetDevice.Sync(rawValue: flags["--sync"] ?? "off") else { throw EngineFailure(help) }
          guard let peer = FleetHub.list().first(where: { $0.id == alias && $0.hub != true }),
                peer.host.caseInsensitiveCompare(channel) != .orderedSame, !FleetHub.paused(peer), let recent = MachineReport.read(FleetHub.file(peer)),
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
      case "forget":
        try options.check(1,change:true)
        guard let device = policy.devices[alias], device.revoked,
              !FleetHub.list().contains(where: { $0.id == alias }) else {
          throw EngineFailure("Revoke this enrollment and remove its Fleet connection before clearing the block.",2)
        }
        target = device.machineID
        policy.devices.removeValue(forKey:alias)
        preview = ["host":alias,"effect":"Remove this block. Folder and linked observations can appear again. A new direct registration and enrollment are still required for control."]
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
          if scopes.contains(.aiPrivacy) && !scopes.contains(.insights) {
            throw EngineFailure("AI privacy reports require insights and ai-privacy access.")
          }
          if scopes.contains(.toolUpdates) && (actor == policy.machineID || role != .administrator || !scopes.contains(.insights)) {
            throw EngineFailure("Reviewed tool updates require a separate administrator controller with insights and tool-updates access.")
          }
          if scopes.contains(.usage) && !scopes.contains(.history) {
            throw EngineFailure("Usage sync also requires history. Use --allow history,usage.")
          }
          if scopes.contains(.details) && !scopes.isSuperset(of:[.history,.usage]) {
            throw EngineFailure("Detail sync requires --allow history,usage,details.")
          }
          let grant = FleetGrant(role:role, allow:scopes, revision:FleetID.make(), expires:now + hours * 3600)
          guard scopes.count == names.count, grant.valid else {
            throw EngineFailure("Requested operations exceed the role or include an unknown or duplicate permission.")
          }
          policy.grants[actor] = grant
          preview = ["role":role.rawValue, "allow":scopes.map(\.rawValue).sorted(), "expires":grant.expires,
                     "binding": actor == policy.machineID ? "local profile" : "restricted SSH key on this host"]
          if scopes.contains(.toolUpdates) {
            preview["effect"] = "A reviewed request can start an installed tool's supported updater on this machine. It may download and install software."
          }
        } else {
          try options.check(1, change:true)
          guard policy.grants.removeValue(forKey: actor) != nil else {
            throw EngineFailure("No matching grant.", 2)
          }
          preview = ["effect":"Immediately reject new requests and invalidate pending previews from this controller."]
        }
        preview["controller"] = actor
        if policy.privateReview?.actor == actor {
          policy.privateReview = nil
          preview["withdrawsPrivateReview"] = true
        }
      case "approve-alerts", "withdraw-alerts":
        actor = alias
        preview = try GuardReviewPermit.change(options,expected:expected,policy:&policy,actor:actor,now:now)
      case "withdraw-update":
        try options.check(1,change:true)
        guard policy.approvedSlots.removeValue(forKey:key) != nil else {
          throw EngineFailure("No such approved version.",2)
        }
        preview = ["version":key,"effect":"Remove this version from the approval list. The current launcher stays unchanged."]
      case "approve-update":
        try options.check(1, ["--manifest"], change:true)
        let approval = try FleetUpdate.approval(key)
        guard !options.apply || flags["--manifest"] == approval else {
          throw EngineFailure("The staged package must match the reviewed --manifest digest.",2)
        }
        policy.approvedSlots[key] = approval
        preview = ["version":key, "manifest":approval, "effect":"Approve this staged CLI package. No process will be restarted."]
      default: throw EngineFailure(help)
      }
      guard policy.valid else { throw EngineFailure("Fleet policy capacity reached or settings invalid.", 2) }
      preview["target"] = target
      preview["applied"] = false
      if action != "approve-alerts" { preview["revision"] = before.revision }
      guard options.apply else { return preview }
      let journal = try FleetJournal()
      let subject = ["grant","deny","approve-alerts","withdraw-alerts"].contains(action) ? actor : nil
      try journal.audit(action, "started", actor:before.machineID, target:target, request:id, now:now, subject:subject)
      do {
        policy.revision = FleetID.make()
        try policy.save()
        ActivityReceipts.revoke(before.devices.filter { name,prior in
          !prior.revoked && policy.devices[name]?.revoked == true
        })
        // A new enrollment revision (even for the same channel) requires a
        // fresh grant receipt. Reads recheck policy even if cleanup is busy.
        for (name, prior) in before.devices where prior.synchronization.permitsDetails && !prior.revoked {
          if policy.devices[name]?.revision != prior.revision || policy.devices[name]?.revoked != false {
            do { try FleetDetailReceipt.discard(key:prior.machineID,binding:prior.revision) }
            catch { preview["detailCleanupPending"] = true }
          }
        }
        for (name, prior) in before.devices where !prior.revoked {
          if policy.devices[name]?.revision != prior.revision || policy.devices[name]?.revoked != false {
            do { try FleetToolCache.discard(target:prior.machineID) }
            catch { preview["toolCleanupPending"] = true }
          }
        }
        if action == "revoke" || action == "enroll" || action == "forget" {
          FleetRetry.clear(FleetPeer(host:alias,windows:false,models:false))
        }
        try journal.audit(action, "verified", actor:before.machineID, target:target, request:id, now:now, subject:subject)
      } catch {
        try? journal.audit(action, "unknown", actor:before.machineID, target:target, request:id, now:now, subject:subject)
        throw EngineFailure("Could not verify fleet settings. Inspect local grants and audit before retrying.", 2)
      }
      preview["request"] = id
      preview["applied"] = true
      return preview
    }
  }
}
