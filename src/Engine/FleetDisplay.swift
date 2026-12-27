import Foundation
import AgentMeterCore

/// One read-only, cached view model for SwiftUI and Qt. Display strings and
/// action forms are created locally. A peer cannot send executable controls.
enum FleetDisplay {
  typealias Fields = [String: Any]

  static func panel(now: Int) throws -> Fields {
    let list = try FleetControlCommand.run(["list"], now: now)
    let hosts = list["rows"] as? [Fields] ?? []
    let policy = try FleetPolicy.load()
    let label = policy?.machineID ?? "Identity sharing is off"
    let summary = policy.map { $0.suspended ? "Automatic polling suspended" : "Automatic polling every \($0.pollSeconds)s" }
      ?? "Observation only"
    var machines = [Fields]()
    let owner = policy?.grants[policy?.machineID ?? ""]
    let role = owner.flatMap { $0.expires > now ? $0.role.rawValue : nil } ?? "observer"
    machines.append([
      "id": "@local", "cells": ["This computer", "Local", "Here", AM_VERSION, role],
      "detail": label + "  ·  " + summary + "\nAccess grants apply only to this profile.",
      "actions": localActions(policy, now: now)
    ])
    for host in hosts {
      guard let alias = host["host"] as? String else { continue }
      let state = host["state"] as? String ?? "missing"
      let path = host["connection"] as? String ?? "—"
      let seen = (host["timestamp"] as? Int).map { duration(max(0, now - $0)) + " ago" } ?? "No sample"
      let installed = host["version"] as? String ?? "—"
      let group = host["group"] as? String ?? "No group"
      let tags = (host["tags"] as? [String] ?? []).joined(separator: ", ")
      let origin = [host["platform"] as? String ?? "Unknown platform", seen, group, tags]
        .filter { !$0.isEmpty }.joined(separator:"  ·  ")
      let identity = host["machineID"] as? String ?? "No installation ID"
      let access = host["controlRoute"] as? Bool == true ? "Live review required" : "Read only"
      machines.append([
        "id":alias, "cells":[alias, state, path, installed, host["role"] as? String ?? "observer"],
        "detail":origin + "\n" + identity + "  ·  " + access, "actions":hostActions(host, policy:policy)
      ])
    }
    let sections: [Fields] = [
      ["title":"Machines", "headers":["Machine","Status","Route","Version","Role"], "rows":machines]
    ]
    return ["summary":summary, "identity":label, "sections":sections,
            "note":"Cached reports only. Direct SSH changes require a fresh review and permission on the target."]
  }

  static func localActions(_ policy: FleetPolicy?, now: Int) -> [Fields] {
    if policy == nil {
      return [["title":"Enable identity…", "arguments":["identity"], "fields":[],
               "effect":"Include one random installation ID in this profile’s future Fleet reports. No control permissions are granted."]]
    }
    return []
  }

  static func hostActions(_ host: Fields, policy: FleetPolicy?) -> [Fields] {
    guard let alias = host["host"] as? String else { return [] }
    return [["title":"Show history", "arguments":["history",alias], "fields":[], "readOnly":true]]
  }
}
