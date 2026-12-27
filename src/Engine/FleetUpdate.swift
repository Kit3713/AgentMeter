import Foundation
#if os(Linux)
import Glibc
#endif

/// A deliberately narrow maintenance adapter. A local administrator installs
/// and reviews both complete CLI packages first. The remote operator can only
/// switch one existing launcher between those two pinned installations.
enum FleetUpdate {
  static let unsupported = EngineFailure("Requires a staged Linux x86-64 headless installation with both release slots approved locally.", 2)
  static let modified = EngineFailure("Release slot changed. Inspect the complete local package before granting approval.", 2)

  private struct Receipt: Decodable {
    let schema: Int, product: String, version: String, platform: String, control: Int
  }

  static func slot(_ version: String, root: URL) -> URL {
    root.appendingPathComponent(".local/opt/agentmeter-" + version, isDirectory:true)
  }

  static func selected(root: URL) throws -> String {
    let link = root.appendingPathComponent(".local/bin/agentmeter")
    let destination = try fm.destinationOfSymbolicLink(atPath:link.path)
    let name = URL(fileURLWithPath:destination).deletingLastPathComponent().lastPathComponent
    let version = String(name.dropFirst("agentmeter-".count))
    guard FleetID.validVersion(version),
          destination == slot(version,root:root).appendingPathComponent("agentmeter").path else { throw unsupported }
    return version
  }

  static func files(version: String, root: URL) throws -> [String] {
    guard FleetID.validVersion(version) else { throw unsupported }
    let dir = slot(version,root:root)
    func checked(_ url: URL) throws -> FileAttributeType {
      let attrs = try fm.attributesOfItem(atPath:url.path)
      guard let type = attrs[.type] as? FileAttributeType, type == .typeDirectory || type == .typeRegular else {
        throw modified
      }
      #if os(Linux)
      guard let owner = attrs[.ownerAccountID] as? NSNumber, owner.uint32Value == getuid(),
            let mode = attrs[.posixPermissions] as? NSNumber, mode.uint32Value & 0o022 == 0 else { throw modified }
      #endif
      return type
    }
    for parent in [root.appendingPathComponent(".local"), root.appendingPathComponent(".local/bin"),
                   root.appendingPathComponent(".local/opt"), dir] {
      guard try checked(parent) == .typeDirectory else { throw modified }
    }
    guard let bytes = HubRole.limited(dir.appendingPathComponent("release.json"), 1024),
          let receipt = try? JSONDecoder().decode(Receipt.self,from:bytes),
          receipt.schema == 1, receipt.product == "AgentMeter", receipt.version == version,
          receipt.platform == "linux-x86_64", receipt.control == 1 else { throw unsupported }
    var list = [String](), pending = [(dir,"")], count = 0
    while let (parent,prefix) = pending.popLast() {
      for name in try fm.contentsOfDirectory(atPath:parent.path) {
        count += 1
        let relative = prefix + name
        guard count <= 512, relative.utf8.count <= 200, !relative.contains("\\"),
              relative.rangeOfCharacter(from:.controlCharacters) == nil else { throw modified }
        let child = parent.appendingPathComponent(name)
        if try checked(child) == .typeDirectory { pending.append((child,relative + "/")) }
        else { list.append(relative) }
      }
    }
    for executable in ["agentmeter", "lib/agentmeter"] {
      guard list.contains(executable), fm.isExecutableFile(atPath:dir.appendingPathComponent(executable).path)
        else { throw unsupported }
    }
    return list.sorted()
  }

  static func approval(_ version: String) throws -> String {
    #if os(Linux) && arch(x86_64)
    let list = try files(version:version,root:home)
    let directory = slot(version,root:home)
    func sha256(_ args: [String], data: Data? = nil) throws -> Data {
      let task = Process()
      task.executableURL = URL(fileURLWithPath:"/usr/bin/sha256sum")
      task.currentDirectoryURL = directory
      task.arguments = args
      let output = Pipe(), input = Pipe()
      if data != nil { task.standardInput = input } else { task.standardInput = FileHandle.nullDevice }
      task.standardOutput = output
      task.standardError = FileHandle.nullDevice
      try task.run()
      let cancel = DispatchWorkItem { if task.isRunning { task.terminate() } }
      DispatchQueue.global().asyncAfter(deadline:.now()+12, execute:cancel)
      defer { cancel.cancel() }
      if let data {
        try input.fileHandleForWriting.write(contentsOf:data)
        try input.fileHandleForWriting.close()
      }
      guard let result = try output.fileHandleForReading.readToEnd(), result.count < 150_000 else { throw modified }
      task.waitUntilExit()
      guard task.terminationReason == .exit, task.terminationStatus == 0 else { throw modified }
      return result
    }
    let manifest = try sha256(["--binary","--"] + list)
    guard manifest.split(separator:10).count == list.count else { throw modified }
    let sum = try sha256([],data:manifest)
    let digest = String(decoding:sum.prefix(64),as:UTF8.self)
    guard digest.count == 64, digest.allSatisfy(\.isHexDigit) else { throw modified }
    return digest
    #else
    throw unsupported
    #endif
  }

  static func preview(_ change: FleetChange, policy: FleetPolicy) throws -> FleetEffect {
    guard let next = change.value, let nextDigest = policy.approvedSlots[next] else { throw unsupported }
    let current = try selected(root:home)
    guard let currentDigest = policy.approvedSlots[current],
          try approval(current) == currentDigest, try approval(next) == nextDigest else { throw modified }
    return FleetEffect(before:current, after:next, recovery:.init(operation:.activate,value:current))
  }

  static func activate(_ ticket: FleetTicket, policy: FleetPolicy, current: () -> Int) throws {
    #if os(Linux) && arch(x86_64)
    let old = ticket.effect.before, next = ticket.effect.after
    guard policy.approvedSlots[old] != nil, policy.approvedSlots[next] != nil, try selected(root:home) == old else {
      throw modified
    }
    let bin = home.appendingPathComponent(".local/bin", isDirectory:true)
    let target = slot(next,root:home).appendingPathComponent("agentmeter")
    let temp = bin.appendingPathComponent(".agentmeter-" + FleetID.make())
    let command = bin.appendingPathComponent("agentmeter")
    try fm.createSymbolicLink(atPath:temp.path,withDestinationPath:target.path)
    defer { try? fm.removeItem(at:temp) }
    guard try selected(root:home) == old, current() < ticket.expires,
          rename(temp.path,command.path) == 0, try selected(root:home) == next else {
      throw modified
    }
    #else
    throw unsupported
    #endif
  }
}
