import Foundation
#if os(Linux)
import Glibc
#endif

/// Flatpak declarations at the default per-user and system locations.
/// Explicitly distinguish the package's requested scope from effective
/// access. Overrides, portals and sandbox extensions can change the latter.
/// https://docs.flatpak.org/en/latest/sandbox-permissions.html
enum LinuxAppPrivacy {
  typealias Fields = [String:String]
  static let packages = ["gpt4all":"io.gpt4all.gpt4all","alpaca":"com.jeffser.Alpaca"]
  private static let labels = ["network":"Network","home":"Home folder","host":"Host files",
    "shared":"Selected folders","devices":"Device access","sound":"Audio socket",
    "display":"X11 display","bus":"Session bus"]
  private static let maximum = 64*1024

  static func project(_ id:String,_ data:Data) -> Fields? {
    guard let package = packages[id],(1...maximum).contains(data.count),
          let text = String(data:data,encoding:.utf8),!text.utf8.contains(0) else { return nil }
    var group = "", parsed = Set<String>(), matched = false
    var result = ["metadata":"flatpak"]
    for raw in text.split(whereSeparator:\.isNewline) {
      let line = raw.trimmingCharacters(in:.whitespaces)
      if line.isEmpty || line.hasPrefix("#") { continue }
      if line.hasPrefix("[") {
        guard line.hasSuffix("]"),parsed.insert(line).inserted else { return nil }
        group = line
        continue
      }
      guard let p = line.firstIndex(of:"=") else { return nil }
      let name = line[..<p].trimmingCharacters(in:.whitespaces)
      guard !group.isEmpty,!name.isEmpty,parsed.insert(group+name).inserted else { return nil }
      let value = String(line[line.index(after:p)...]).trimmingCharacters(in:.whitespaces)
      if group == "[Application]",name == "name" { matched = value == package }
      guard group == "[Context]" else { continue }
      let items = value.split(separator:";").filter { !$0.hasPrefix("!") }
      switch name {
      case "shared":
        if items.contains("network") { result["network"] = "requested" }
      case "sockets":
        if items.contains("pulseaudio") { result["sound"] = "requested" }
        if items.contains("x11") || items.contains("fallback-x11") { result["display"] = "requested" }
        if items.contains("session-bus") { result["bus"] = "requested" }
      case "devices":
        if items.contains("all") { result["devices"] = "requested" }
      case "filesystems":
        for item in items {
          let base = item.split(separator:":",maxSplits:1).first
          let key = base == "home" ? "home" : base == "host" ? "host":"shared"
          if result[key] != "writable" { result[key] = item.hasSuffix(":ro") ? "read":"writable" }
        }
      default: continue
      }
    }
    return matched && parsed.contains("[Context]") ? result:nil
  }

  static func allowed(_ id:String,_ fields:Fields) -> Bool {
    guard packages[id] != nil else { return false }
    if fields["metadata"] == "multiple" { return fields.count == 1 }
    guard fields["metadata"] == "flatpak" else { return false }
    return fields.allSatisfy { key,value in
      if key == "metadata" { return true }
      guard labels[key] != nil else { return false }
      return ["home","host","shared"].contains(key) ? ["read","writable"].contains(value) : value == "requested"
    }
  }

  static func rows(_ id:String,_ fields:Fields) -> [ObjectMap] {
    guard allowed(id,fields) else { return [] }
    if fields["metadata"] == "multiple" {
      return [["title":"Flatpak","value":"Different copies","state":"unknown","control":"applications",
               "note":"User and system packages differ. Check the copy that is running."]]
    }
    var entries = [ObjectMap]()
    for key in ["host","home","shared","network","sound","display","devices","bus"] {
      guard let value = fields[key],let title = labels[key] else { continue }
      let access = value == "read" ? "Read requested" : value == "writable" ? "Write requested" : "Requested"
      let broad = ["host","home","devices","bus"].contains(key)
      entries.append(["title":title,"value":access,"state":broad ? "review":"info","control":"applications",
        "note":"Declared in Flatpak metadata. Check app overrides and desktop portal grants for actual access."])
    }
    if entries.isEmpty {
      entries.append(["title":"Flatpak","value":"Review overrides","state":"unknown","control":"applications",
        "note":"No matching requests in package metadata. Desktop portal grants can still allow access."])
    }
    return entries
  }

  #if os(Linux)
  private static func child(_ base:Int32,_ component:String) -> Int32 {
    guard !component.isEmpty,component != ".",component != "..",!component.contains("/") else { return -1 }
    return openat(base,component,O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW | O_RDONLY | O_NONBLOCK)
  }
  private static func readLink(_ fd:Int32,_ key:String) -> String? {
    var target = [CChar](repeating:0,count:256)
    let n = readlinkat(fd,key,&target,255)
    guard n > 0,n < 255 else { return nil }
    return String(validatingUTF8:target)
  }
  private static func inspect(_ root:URL,_ id:String) -> Fields? {
    guard let package = packages[id],root.isFileURL,root.host?.isEmpty != false,
          root.path.hasPrefix("/"),root.path.utf8.count < 4096 else { return nil }
    var fd = open("/",O_DIRECTORY | O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { if fd >= 0 { close(fd) } }
    func step(_ next:String) -> Bool {
      let previously = fd
      fd = child(previously,next)
      close(previously)
      return fd >= 0
    }
    for part in root.path.split(separator:"/") where !step(String(part)) { return nil }
    // Only follow Flatpak's two constrained relative selectors. Arbitrary
    // links, separators and alternate roots are never resolved.
    guard step("app"),step(package),let ref = readLink(fd,"current"),
          ref.range(of:#"\A[a-zA-Z0-9_+-]{1,32}/[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}\z"#,options:.regularExpression) != nil else { return nil }
    for part in ref.split(separator:"/") where !step(String(part)) { return nil }
    guard let active = readLink(fd,"active"),
          active.range(of:#"\A[0-9a-f]{64}(?:-[a-zA-Z0-9._-]{1,40})?\z"#,options:.regularExpression) != nil,
          step(active) else { return nil }
    let file = openat(fd,"metadata",O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard file >= 0 else { return nil }
    defer { close(file) }
    var statline = stat()
    guard fstat(file,&statline) == 0,(statline.st_mode & S_IFMT) == S_IFREG,
          (1...maximum).contains(Int(statline.st_size)) else { return nil }
    var content = [UInt8](repeating:0,count:Int(statline.st_size)+1)
    let count = content.withUnsafeMutableBytes { Glibc.read(file,$0.baseAddress,$0.count) }
    guard count == Int(statline.st_size) else { return nil }
    return project(id,Data(content.prefix(count)))
  }

  static func capture(home:URL) -> [String:Fields] {
    var roots = [home.appendingPathComponent(".local/share/flatpak")]
    if !StorageDevices.isolated,home.standardizedFileURL == EngineContext.defaultHome.standardizedFileURL {
      roots.append(URL(fileURLWithPath:"/var/lib/flatpak",isDirectory:true))
    }
    var found = [String:Fields]()
    for root in roots {
      for id in packages.keys {
        guard let request = inspect(root,id) else { continue }
        found[id] = found[id].map { $0 == request ? request : ["metadata":"multiple"] } ?? request
      }
    }
    return found
  }
  #endif
}
