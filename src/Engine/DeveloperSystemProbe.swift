import Foundation
import AgentMeterCore
#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#endif

extension DeveloperSystem {
  static func capture(now:Int) -> Self {
    var result:Self
    #if os(macOS)
    let os = ProcessInfo.processInfo.operatingSystemVersion
    result = Self(platform:"macOS",release:"\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")
    var arm:Int32 = 0, count = MemoryLayout<Int32>.size
    if sysctlbyname("hw.optional.arm64",&arm,&count,nil,0) == 0, arm == 1 { result.architecture = "arm64" }
    #if arch(arm64)
    result.architecture = "arm64"
    #elseif arch(x86_64)
    if result.architecture == "unknown" { result.architecture = "x86_64" }
    #endif
    var buffer = [CChar](repeating:0,count:32)
    count = buffer.count
    if sysctlbyname("kern.osversion",&buffer,&count,nil,0) == 0,
       count > 1, count <= buffer.count, buffer[count-1] == 0,
       let raw = String(validatingUTF8:buffer), Self.matches(raw,#"\A[0-9]{1,3}[A-Z][0-9]{1,6}[a-z]?\z"#) {
      result.build = raw
    }
    if am_developer_metal_plugin() == 1 { result.metalPlugin = true }
    if let cache = systemFile("/Library/Preferences/com.apple.SoftwareUpdate.plist",131_072,noFollow:true) {
      result.updates = appleUpdates(cache.data,now:now)
    }
    #elseif os(Windows)
    var system = AMWindowsSystem()
    var devices = [AMDisplayDriver](repeating:AMDisplayDriver(),count:8)
    let count = am_developer_windows(&system,&devices,8)
    result = windows(system,devices:Array(devices.prefix(max(0,Int(count)))))
    #elseif os(Linux)
    var un = utsname()
    let present = uname(&un) == 0
    func string<T>(_ bytes:inout T) -> String? {
      withUnsafeBytes(of:&bytes) { String(bytes:$0.prefix { $0 != 0 },encoding:.utf8) }
    }
    let architecture = present ? string(&un.machine) : nil
    let kernel = present ? string(&un.release) : nil
    result = linux(architecture:architecture,kernel:kernel,read:systemText,
                   exists:{ fm.fileExists(atPath:$0) })
    if result.distribution == "ubuntu",
       let cache = systemFile("/var/lib/update-notifier/updates-available",8192,noFollow:true) {
      var status = stat()
      if lstat("/var/lib/dpkg/status",&status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_uid == 0 {
        result.updates = ubuntuUpdates(cache.data,checkedAt:cache.modified,installedAt:Int(status.st_mtim.tv_sec),now:now)
      }
    }
    #else
    result = Self(platform:FleetInspection.platformName)
    #endif
    if result.drivers.contains(where:{ $0.kind == "nvidia" && $0.problem == nil }) {
      result.cuda = cudaVersion(Int(am_developer_cuda()))
    }
    let files = am_developer_file_limit()
    if files >= 0 { result.fileLimit = Int(files) }
    return result
  }

  static func cudaVersion(_ value:Int) -> String? {
    guard (1000..<100_000).contains(value), value%10 == 0 else { return nil }
    return "\(value/1000).\((value%1000)/10)"
  }

  /// These OS caches can disappear, change schema or lag an installation.
  /// Accept recent, recognized summaries only. Never infer a clean system.
  static func appleUpdates(_ bytes:Data,now:Int) -> Updates? {
    guard bytes.count <= 131_072, (1...4_102_444_800).contains(now),
          let plist = try? PropertyListSerialization.propertyList(from:bytes,options:[],format:nil) as? ObjectMap,
          let stamp = (plist["LastSuccessfulDate"] as? Date)?.timeIntervalSince1970,
          (Double(now-86400)..<Double(now+1)).contains(stamp),
          let entries = plist["RecommendedUpdates"] as? [ObjectMap], entries.count <= 256,
          entries.allSatisfy({ entry in
            let id = entry["Identifier"] as? String ?? entry["Product Key"] as? String
            return id?.isEmpty == false
          }) else { return nil }
    if let count = plist["LastRecommendedUpdatesAvailable"],
       QuotaPolicy.number(count) as? Int != entries.count { return nil }
    var result = Updates(count:entries.count,checkedAt:Int(stamp))
    let system = entries.filter { ($0["Identifier"] as? String)?.hasPrefix("macOS") == true }
    if system.count == 1, let entry = system.first {
      if let release = entry["Display Version"] as? String, version(release) { result.release = release }
      if let build = entry["Build"] as? String, matches(build,#"\A[0-9]{1,3}[A-Z][0-9]{1,6}[a-z]?\z"#) {
        result.build = build
      }
    }
    return result
  }

  static func ubuntuUpdates(_ bytes:Data,checkedAt:Int,installedAt:Int,now:Int) -> Updates? {
    guard bytes.count <= 8192, (1...4_102_444_800).contains(now), installedAt > 0,
          checkedAt >= installedAt, (now-86400...now).contains(checkedAt),
          let raw = String(data:bytes,encoding:.utf8) else { return nil }
    let counts = raw.split(separator:"\n").compactMap { line -> Int? in
      guard let token = line.split(separator:" ").first, let n = Int(token),
            (0...100_000).contains(n), String(token) == String(n) else { return nil }
      let unit = n == 1 ? "update" : "updates"
      guard line == "\(n) \(unit) can be applied immediately." else { return nil }
      return n
    }
    guard counts.count == 1, let count = counts.first else { return nil }
    return Updates(count:count,checkedAt:checkedAt)
  }

  static func windows(_ system:AMWindowsSystem,devices:[AMDisplayDriver]) -> Self {
    var result = Self(platform:"Windows")
    result.architecture = [1:"x86_64",2:"arm64",3:"x86",4:"arm"][Int(system.architecture)] ?? "unknown"
    if (1...99).contains(system.major), (0...99).contains(system.minor), (1...99999999).contains(system.build) {
      result.release = "\(system.major).\(system.minor)"
      result.build = String(system.build)
    }
    result.driversPartial = system.partial == 1 || devices.count > 8
    if system.rebootRequired == 1 { result.rebootRequired = true }
    if system.displayRestart == 1, !devices.isEmpty { result.displayRestart = true }
    for device in devices.prefix(8) {
      let kind = [1:"nvidia",2:"amd",3:"intel"][Int(device.vendor)] ?? "display"
      var row = Driver(kind:kind)
      let fields = [device.major,device.minor,device.patch,device.revision]
      if device.hasVersion == 1, fields.allSatisfy({ (0...65535).contains($0) }) {
        row.version = fields.map { String($0) }.joined(separator:".")
      }
      if (1...255).contains(device.problem) { row.problem = Int(device.problem) }
      if !result.drivers.contains(row) { result.drivers.append(row) }
    }
    return result
  }

  #if os(Linux) || os(macOS)
  private static func systemFile(_ path:String,_ limit:Int,noFollow:Bool) -> (data:Data,modified:Int)? {
    let descriptor = open(path,O_RDONLY|O_CLOEXEC|O_NONBLOCK|(noFollow ? O_NOFOLLOW : 0))
    guard descriptor >= 0 else { return nil }
    defer { _ = close(descriptor) }
    var info = stat()
    guard fstat(descriptor,&info) == 0, info.st_mode & S_IFMT == S_IFREG,
          info.st_uid == 0, info.st_mode & 0o002 == 0 else { return nil }
    var data = [UInt8](repeating:0,count:limit+1)
    let count = data.withUnsafeMutableBytes { bytes -> Int in
      guard let ptr = bytes.baseAddress else { return -1 }
      var filled = 0
      while filled < bytes.count {
        #if os(macOS)
        let n = Darwin.read(descriptor,ptr+filled,bytes.count-filled)
        #else
        let n = Glibc.read(descriptor,ptr+filled,bytes.count-filled)
        #endif
        guard n >= 0 else { return -1 }
        if n == 0 { break }
        filled += n
      }
      return filled
    }
    guard (1...limit).contains(count) else { return nil }
    #if os(macOS)
    let modified = Int(info.st_mtimespec.tv_sec)
    #else
    let modified = Int(info.st_mtim.tv_sec)
    #endif
    return (Data(data.prefix(count)),modified)
  }
  private static func systemText(_ path:String,_ limit:Int) -> String? {
    guard let file = systemFile(path,limit,noFollow:path != "/etc/os-release" && path != "/usr/lib/os-release")
    else { return nil }
    return String(data:file.data,encoding:.utf8)
  }
  #endif

  /// Synthetic fixtures inject these fixed files, with the same normalized
  /// values as the host. No directory enumeration or shell expansion.
  static func linux(architecture:String?,kernel:String?,read:(String,Int)->String?,exists:(String)->Bool) -> Self {
    var result = Self(platform:"Linux")
    if let architecture {
      let known = ["aarch64":"arm64","i686":"x86","armv7l":"arm"][architecture] ?? architecture
      if architectures.contains(known) { result.architecture = known }
    }
    if let kernel {
      let digits = String(kernel.prefix { ("0"..."9").contains($0) || $0 == "." })
      if version(digits), digits.contains(".") { result.build = digits }
    }
    if let system = read("/etc/os-release",16384) ?? read("/usr/lib/os-release",16384) {
      func field(_ key:String) -> String? {
        let values = system.split(separator:"\n").filter { $0.hasPrefix(key + "=") }
        guard values.count == 1, let field = values.first else { return nil }
        var value = field.dropFirst(key.count+1)
        if value.count > 1, value.first == value.last, value.first == "\"" || value.first == "'" {
          value = value.dropFirst().dropLast()
        }
        return String(value)
      }
      if let id = field("ID"), distributions[id] != nil {
        result.distribution = id
        if let release = field("VERSION_ID"), version(release) { result.release = release }
      }
    }
    for module in Driver.modules where exists("/sys/module/" + module) {
      let raw = read("/sys/module/" + module + "/version",64)?.trimmingCharacters(in:.whitespacesAndNewlines)
      result.drivers.append(Driver(kind:module,version:raw.flatMap { version($0) ? $0:nil }))
    }
    if let value = read("/opt/rocm/.info/version",128)?.trimmingCharacters(in:.whitespacesAndNewlines),
       let numeric = value.split(separator:"-",maxSplits:1,omittingEmptySubsequences:false).first,
       numeric.contains("."), version(String(numeric)) {
      result.rocm = String(numeric)
    }
    if exists("/run/reboot-required") { result.rebootRequired = true }
    if let memory = read("/proc/meminfo",16384) {
      func amount(_ key:String) -> Int? {
        let lines = memory.split(separator:"\n").filter { $0.hasPrefix(key + ":") }
        guard lines.count == 1, let line = lines.first else { return nil }
        let fields = line.split { $0 == " " || $0 == "\t" }
        guard fields.count == 3, fields[2] == "kB", let n = Int(fields[1]), n >= 0,
              n <= 1_000_000_000_000_000/1024 else { return nil }
        return n*1024
      }
      if let total = amount("SwapTotal"), let free = amount("SwapFree"), free <= total {
        result.swapTotalBytes = total
        result.swapFreeBytes = free
      }
    }
    return result
  }
}
