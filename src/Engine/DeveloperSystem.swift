import Foundation
import AgentMeterCore

/// Driver and system metadata from one explicit developer check. No device
/// names, identifiers, host labels, kernel suffixes or paths cross the wire.
struct DeveloperSystem:Codable,Equatable,Sendable {
  var platform:String
  var architecture:String = "unknown"
  var release:String?
  var distribution:String?
  var build:String?
  var drivers:[Driver] = []
  var driversPartial = false
  var cuda:String?
  var rocm:String?
  var metalPlugin:Bool?
  var rebootRequired:Bool?
  var displayRestart:Bool?
  var updates:Updates?
  var fileLimit:Int?
  var swapTotalBytes:Int?
  var swapFreeBytes:Int?

  static let distributions = ["ubuntu":"Ubuntu","debian":"Debian","fedora":"Fedora","arch":"Arch Linux",
    "rhel":"Red Hat Enterprise Linux","rocky":"Rocky Linux","almalinux":"AlmaLinux","centos":"CentOS",
    "opensuse-leap":"openSUSE Leap","opensuse-tumbleweed":"openSUSE Tumbleweed","sles":"SUSE Linux Enterprise",
    "linuxmint":"Linux Mint","pop":"Pop!_OS","nixos":"NixOS","alpine":"Alpine Linux","amzn":"Amazon Linux",
    "raspbian":"Raspberry Pi OS","gentoo":"Gentoo","manjaro":"Manjaro","kali":"Kali Linux"]
  static let architectures = ["arm64","x86_64","arm","x86","riscv64","ppc64le","s390x","unknown"]

  static func matches(_ value:String,_ expression:String) -> Bool {
    value.utf8.count <= 40 && value.range(of:expression,options:.regularExpression) != nil
  }
  static func version(_ value:String) -> Bool {
    matches(value,#"\A[0-9]{1,9}(?:\.[0-9]{1,9}){0,3}\z"#)
  }

  struct Updates:Codable,Equatable,Sendable {
    let count:Int
    let checkedAt:Int
    var release:String?
    var build:String?
    func valid(on platform:String,distribution:String?) -> Bool {
      guard (1...4_102_444_800).contains(checkedAt), (0...100_000).contains(count) else { return false }
      if platform == "macOS" {
        return count <= 256 && (count > 0 || (release == nil && build == nil)) &&
          release.map(DeveloperSystem.version) != false &&
          build.map { DeveloperSystem.matches($0,#"\A[0-9]{1,3}[A-Z][0-9]{1,6}[a-z]?\z"#) } != false
      }
      return platform == "Linux" && distribution == "ubuntu" && release == nil && build == nil
    }
  }

  func valid(at now:Int) -> Bool {
    guard (1...4_102_444_800).contains(now), valid else { return false }
    return updates.map { (now-86400...now).contains($0.checkedAt) } != false
  }

  struct Driver:Codable,Equatable,Hashable,Sendable {
    static let modules = ["nvidia","amdgpu","i915","xe","nouveau","radeon"]
    static let windows = ["nvidia","amd","intel","display"]
    static let titles = ["nvidia":"NVIDIA","amd":"AMD","intel":"Intel","display":"Other display",
      "amdgpu":"AMD amdgpu","i915":"Intel i915","xe":"Intel Xe","nouveau":"Nouveau","radeon":"AMD Radeon"]
    let kind:String
    var version:String?
    var problem:Int?

    func valid(on platform:String) -> Bool {
      guard version.map(DeveloperSystem.version) != false else { return false }
      if platform == "Linux" { return Self.modules.contains(kind) && problem == nil }
      guard platform == "Windows", Self.windows.contains(kind),
            problem.map({ (1...255).contains($0) }) != false else { return false }
      if let version {
        let components = version.split(separator:".")
        return components.count == 4 && components.allSatisfy { UInt16($0) != nil }
      }
      return true
    }
  }

  var valid:Bool {
    guard Self.architectures.contains(architecture),
          drivers.count <= 8, Set(drivers).count == drivers.count,
          drivers.allSatisfy({ $0.valid(on:platform) }) else { return false }
    if let release, !Self.version(release) { return false }
    if let fileLimit, !(0...1_000_000_000).contains(fileLimit) { return false }
    if let cuda {
      guard drivers.contains(where:{ $0.kind == "nvidia" }),
            Self.matches(cuda,#"\A[1-9][0-9]?\.[0-9]{1,2}\z"#) else { return false }
    }
    if platform != "Linux" {
      guard distribution == nil, rocm == nil, swapTotalBytes == nil, swapFreeBytes == nil else { return false }
    }
    if let displayRestart {
      guard platform == "Windows", displayRestart, !drivers.isEmpty else { return false }
    }
    if let metalPlugin {
      guard platform == "macOS", metalPlugin else { return false }
    }
    if let rebootRequired {
      guard platform != "macOS", rebootRequired else { return false }
    }
    if let updates, !updates.valid(on:platform,distribution:distribution) { return false }
    switch platform {
    case "macOS": return validMac()
    case "Windows": return validWindows()
    case "Linux": return validLinux()
    default: return false
    }
  }

  // Keep the platform clauses separate from optional flag checks. Combining
  // them triggers a SimplifyCFG assertion in the Windows Swift 6.4.4 compiler.
  @inline(never) private func validMac() -> Bool {
    guard ["arm64","x86_64","unknown"].contains(architecture), drivers.isEmpty, !driversPartial else { return false }
    guard let build else { return true }
    return Self.matches(build,#"\A[0-9]{1,3}[A-Z][0-9]{1,6}[a-z]?\z"#)
  }

  @inline(never) private func validWindows() -> Bool {
    guard ["arm64","arm","x86","x86_64","unknown"].contains(architecture), fileLimit == nil else { return false }
    guard let build else { return true }
    return Self.matches(build,#"\A[0-9]{1,8}\z"#)
  }

  @inline(never) private func validLinux() -> Bool {
    guard !driversPartial, Set(drivers.map(\.kind)).count == drivers.count else { return false }
    if let build, !Self.version(build) { return false }
    if let rocm, !Self.version(rocm) { return false }
    if let distribution {
      guard Self.distributions[distribution] != nil else { return false }
    } else if release != nil { return false }
    switch (swapTotalBytes,swapFreeBytes) {
    case (nil,nil): return true
    case let (total?,free?): return (0...1_000_000_000_000_000).contains(total) && (0...total).contains(free)
    default: return false
    }
  }

  var json:ObjectMap {
    guard valid, let data = try? JSONEncoder().encode(self),
          let object = try? JSONSerialization.jsonObject(with:data) as? ObjectMap else { return [:] }
    return object
  }

  static func checked(_ raw:Any?) -> Self? {
    guard let row = raw as? ObjectMap, row.count <= 16, let drivers = row["drivers"] as? [ObjectMap],
          drivers.count <= 8, drivers.allSatisfy({ $0.count <= 3 }), JSONSerialization.isValidJSONObject(row),
          let data = try? JSONSerialization.data(withJSONObject:row,options:.sortedKeys), data.count <= 4096,
          let result = try? JSONDecoder().decode(Self.self,from:data), result.valid else { return nil }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    guard let clean = try? encoder.encode(result), data == clean else { return nil }
    return result
  }

  static func read(now:Int) -> Self {
    let empty = Self(platform:FleetInspection.platformName)
    guard (1...4_102_444_800).contains(now), !StorageDevices.isolated,
          home.standardizedFileURL == EngineContext.defaultHome.standardizedFileURL else { return empty }
    let info = capture(now:now)
    return info.valid(at:now) ? info : empty
  }

  var rows:[ObjectMap] {
    guard valid else { return [] }
    var rows = [ObjectMap]()
    var section = "System"
    func add(_ title:String,_ value:String,_ note:String,_ state:String = "info") {
      rows.append(["section":section,"title":title,"value":value,"note":note,"state":state])
    }
    let name = distribution.flatMap { Self.distributions[$0] } ?? (platform == "Windows" ? "Windows NT" : platform)
    let os = [name,release].compactMap { $0 }.joined(separator:" ")
    let suffix = build.map { (platform == "Linux" ? "Kernel " : "Build ") + $0 }
    let note = [suffix,architecture == "unknown" ? nil : architecture].compactMap { $0 }.joined(separator:" · ")
    add("Operating system",os,note.isEmpty ? "Build and architecture unavailable" : note,
        release == nil && build == nil ? "unknown":"info")
    if let updates {
      let source = platform == "macOS" ? "Software Update" : "Ubuntu update-notifier"
      let offered = [updates.release,updates.build].compactMap { $0 }.joined(separator:" · ")
      let detail = offered.isEmpty ? "" : " · macOS " + offered
      let checked = dateAt(updates.checkedAt).formatted(date:.abbreviated,time:.shortened)
      let action = platform == "macOS" ? "Review in Software Update." : "Review available packages on the host."
      add("Cached updates","\(updates.count) reported" + detail,source + " · " + checked + ". " + action,
          updates.count > 0 ? "warning":"info")
    } else {
      let guide = platform == "Windows" ? "Open Windows Update to check available updates." :
        platform == "macOS" ? "Open Software Update to review available updates." :
        "Check your distribution’s update manager for available packages."
      add("OS updates","Unverified",guide,"unknown")
    }
    section = "Drivers"
    if platform == "macOS" {
      add("Graphics driver",build.map { "macOS build " + $0 } ?? "Managed by macOS",
          "Check System Settings → General → Software Update for graphics driver updates.",
          build == nil ? "unknown" : "info")
      let major = release?.split(separator:".").first.flatMap { Int($0) } ?? 0
      var support = metalPlugin == true ? "Driver plug-in reported" : "Unverified"
      if metalPlugin == true, architecture == "arm64", major >= 13 {
        support = major >= 26 ? "Metal 4 eligible" : "Metal 3 eligible"
      }
      add("Metal",support,
          "Check support in System Information → Graphics/Displays. Eligibility uses OS and architecture. No GPU test ran.",
          metalPlugin == true ? "info":"unknown")
    } else {
      let windows = platform == "Windows"
      let update = windows ? "Check Windows Update → Advanced options → Optional updates or the GPU vendor."
        : "Check your distribution’s supported kernel and driver updates."
      if drivers.isEmpty { add("Graphics driver","Unverified",update,"unknown") }
      for driver in drivers {
        let label = (Driver.titles[driver.kind] ?? "GPU") + (windows ? " display driver":" module")
        let value = driver.version ?? (windows ? "Version unavailable":"Loaded")
        if let code = driver.problem {
          let action = code == 14 ? "Save your work and restart to finish device setup."
            : "Review the display adapter in Device Manager."
          add(label,value,"Device Manager code \(code). " + action,"warning")
        } else {
          let detail = windows ? "Installed driver package. " : "Loaded kernel module. "
          add(label,value,detail + update,driver.version == nil && windows ? "unknown":"info")
        }
      }
      if driversPartial { add("Driver coverage","Partial","Check all display adapters in Device Manager.","unknown") }
      if displayRestart == true, !drivers.contains(where:{ $0.problem == 14 }) {
        add("Display adapter","Restart requested","Save work and review the adapter in Device Manager.","warning")
      }
      if drivers.contains(where:{ $0.kind == "nvidia" }) {
        add("CUDA driver API",cuda ?? "Unverified",
            "This version describes driver support. Check the toolkit and GPU requirements for your workload.",
            cuda == nil ? "unknown":"info")
      }
      if !windows, rocm != nil || drivers.contains(where:{ $0.kind == "amdgpu" }) {
        add("ROCm",rocm ?? "Unverified","Default installation metadata only. Check AMD’s GPU and OS compatibility matrix.",
            rocm == nil ? "unknown":"info")
      }
    }
    section = "System"
    if rebootRequired == true {
      let source = platform == "Windows" ? "Windows servicing or Windows Update" : "An installed package"
      add("System restart","Requested",source + " requested a restart. Save work and review pending updates.","warning")
    }
    if let limit = fileLimit {
      let low = limit < 1024
      add("Open files",String(limit),"AgentMeter process soft limit. " +
          (low ? "Below 1,024. For open-file errors, check the failing process’s own limit."
               : "Build tools and services can have different limits."),low ? "warning":"info")
    }
    if let total = swapTotalBytes, let free = swapFreeBytes {
      let low = total > 0 && free*20 < total
      if total > 0 {
        add("Free swap",bytes(free),"Of " + bytes(total) + (low ?
          ". Below 5%. Review available memory before a large build." : ". Swap occupancy alone cannot establish memory pressure."),
          low ? "warning":"info")
      } else {
        add("Swap","None reported","Some systems intentionally run without swap. Check available memory before a large build.")
      }
    }
    return rows
  }
}
