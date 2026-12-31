import Foundation
#if os(macOS)
import Darwin
import Security
#endif

/// Installed version evidence for a fixed list of app bundles. A bundle
/// identifier alone cannot distinguish every product. Never use a plist
/// value to choose an arbitrary path, URL or program to run.
enum AppleToolInventory {
  private struct Product {
    let id:String
    let path:String
    let identifiers:[String]
    let executables:[String]

    init(_ id:String,_ name:String,_ identifiers:[String],_ executables:[String]? = nil) {
      self.id = id
      path = name + ".app"
      self.identifiers = identifiers
      self.executables = executables ?? [name]
    }
  }

  private static let products = [
    Product("antigravity","Antigravity",["com.google.antigravity"],["Antigravity","Electron"]),
    Product("antigravity-ide","Antigravity IDE",["com.google.antigravity-ide"],["Electron","Antigravity IDE"]),
    Product("gemini-desktop","Gemini",["com.google.GeminiMacOS"]),
    Product("claude-desktop","Claude",["com.anthropic.claudefordesktop"]),
    Product("codex-desktop","Codex",["com.openai.codex"]),
    Product("chatgpt","ChatGPT",["com.openai.chat","com.openai.codex"]),
    Product("cursor","Cursor",["com.todesktop.230313mzl4w4u92"],["Cursor","Electron"]),
    Product("windsurf","Windsurf",["com.exafunction.windsurf"],["Windsurf","Electron"]),
    Product("zed","Zed",["dev.zed.Zed"],["zed","Zed"]),
    Product("vscode","Visual Studio Code",["com.microsoft.VSCode"],["Code","Electron"]),
    Product("ollama","Ollama",["com.electron.ollama","com.ollama.ollama"],["Ollama","ollama"]),
    Product("lmstudio","LM Studio",["ai.elementlabs.lmstudio"]),
    Product("gpt4all","GPT4All",["gpt4all","com.nomic-ai.gpt4all"],["gpt4all","GPT4All"]),
    Product("gpt4all","gpt4all/bin/gpt4all",["gpt4all","com.nomic-ai.gpt4all"],["gpt4all"])
  ]

  private static func version(_ info:ObjectMap,product:Product) -> String? {
    guard let raw = info["CFBundleShortVersionString"] as? String, raw.utf8.count <= 40 else { return nil }
    if product.id == "lmstudio", let plus = raw.firstIndex(of:"+") {
      let build = raw[raw.index(after:plus)...]
      guard (1...9).contains(build.utf8.count), build.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
      return DeveloperTools.version(String(raw[..<plus]))
    }
    guard let release = DeveloperTools.version(raw) else { return nil }
    // GPT4All's CMake configuration puts major.minor in the short field
    // and the complete project version in CFBundleVersion.
    // https://github.com/nomic-ai/gpt4all/blob/main/gpt4all-chat/CMakeLists.txt
    if product.id == "gpt4all", release.split(separator:".").count == 2,
       let rawBuild = info["CFBundleVersion"] as? String, let build = DeveloperTools.version(rawBuild),
       build.hasPrefix(release+"."), build.split(separator:".").count == 3 { return build }
    return release
  }

  private static func validRoot(_ root:URL) -> Bool {
    root.isFileURL && root.host?.isEmpty != false && root.user == nil && root.password == nil &&
      root.port == nil && root.query == nil && root.fragment == nil && root.path.utf8.count < 3800 &&
      !root.path.utf8.contains(0) && !root.pathComponents.contains(".") && !root.pathComponents.contains("..")
  }

  /// Supplied roots take precedence, followed by the per-user Applications
  /// folder. Look only in each root and its immediate Utilities directory.
  static func versions(home:URL,applications:[URL]) -> [String:String] {
    var found = [String:String]()
    let user = home.appendingPathComponent("Applications",isDirectory:true)
    for base in Array(applications.prefix(4)) + [user] where validRoot(base) {
      for root in [base,base.appendingPathComponent("Utilities",isDirectory:true)] {
        #if os(macOS)
        guard root.path.hasPrefix("/") else { continue }
        var parts = root.path.split(separator:"/").map(String.init)
        if parts.first == "tmp" || parts.first == "var" { parts.insert("private",at:0) }
        let flags = O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY
        let directory = open("/" + parts.joined(separator:"/"),flags)
        guard directory >= 0 else { continue }
        defer { _ = close(directory) }
        var volume = statfs()
        guard fstatfs(directory,&volume) == 0,volume.f_flags & UInt32(MNT_LOCAL) != 0 else { continue }
        #else
        guard DeveloperTools.directory(root,under:base) else { continue }
        #endif
        for product in products where found[product.id] == nil {
          #if os(macOS)
          let data = AppleAppPrivacy.manifest(directory,product.path)
          #else
          let contents = root.appendingPathComponent(product.path + "/Contents",isDirectory:true)
          let data = DeveloperTools.read(contents.appendingPathComponent("Info.plist"),under:root,limit:256*1024)
          #endif
          var format = PropertyListSerialization.PropertyListFormat.binary
          guard let data,
                let info = try? PropertyListSerialization.propertyList(from:data,format:&format) as? ObjectMap,
                format == .binary || format == .xml,
                info["CFBundlePackageType"] as? String == "APPL",
                let identifier = info["CFBundleIdentifier"] as? String, product.identifiers.contains(identifier),
                let leaf = info["CFBundleExecutable"] as? String, product.executables.contains(leaf),
                let version = version(info,product:product) else { continue }
          #if os(macOS)
          let bins = openat(directory,product.path + "/Contents/MacOS",flags)
          guard bins >= 0 else { continue }
          defer { _ = close(bins) }
          var executable = stat()
          guard fstatat(bins,leaf,&executable,AT_SYMLINK_NOFOLLOW) == 0,
                executable.st_mode & S_IFMT == S_IFREG, executable.st_mode & 0o111 != 0,
                executable.st_size > 0, executable.st_flags & UInt32(SF_DATALESS) == 0 else { continue }
          #elseif os(Windows)
          // Apple executable markers in portable fixtures have no .exe suffix.
          guard DeveloperTools.file(contents.appendingPathComponent("MacOS/"+leaf),under:root) != nil else { continue }
          #else
          guard DeveloperTools.executable(contents.appendingPathComponent("MacOS/"+leaf),under:root) else { continue }
          #endif
          found[product.id] = version
        }
      }
    }
    return found
  }

  /// Probe only the two native launchers that lack a package receipt.
  /// The existing Claude inventory also covers its other installers.
  static func standalone(home:URL) -> [String:String] {
    #if os(macOS)
    var found = [String:String]()
    for id in ["agy","grok"] { found[id] = signedCandidate(id,home:home)?.release }
    if found["grok"] == nil {
      found["grok"] = signedCandidate("grok-unified",home:home)?.release
    }
    return found
    #else
    return [:]
    #endif
  }

  /// Called immediately before an approved native update. Return the
  /// executable itself, never a mutable launcher link or a search path.
  static func verifiedUpdater(_ id:String,home:URL,installed:String) -> URL? {
    #if os(macOS)
    guard ["agy","grok","claude"].contains(id) else { return nil }
    return signedTool(id,home:home,installed:installed)?.executable
    #else
    return nil
    #endif
  }

  #if os(macOS)
  struct NativeTool:Equatable {
    let executable:URL, release:String, identifier:String, team:String
  }

  /// Discoverability requires the same publisher and product identity as
  /// dispatch. Only verifiedUpdater validates the complete executable.
  static func signedCandidate(_ id:String,home:URL) -> NativeTool? {
    signedTool(id,home:home,installed:nil)
  }

  /// A recognized path establishes a candidate only. Never use this value
  /// to run a program without verifying its signature in verifiedUpdater.
  static func nativeCandidate(_ id:String,home:URL) -> NativeTool? {
    guard validRoot(home),home.path.hasPrefix("/") else { return nil }
    let file:URL, release:String, identifier:String, team:String
    switch id {
    case "agy":
      file = home.appendingPathComponent(".local/bin/agy")
      // The native Go executable has no bound release field. Neither its
      // SDK nor the signing runtime version describes the CLI release.
      release = "Unknown"
      identifier = "cli"
      team = "EQHXZ8M8AV"
    case "grok-unified":
      // This separate install chains two fixed links. The signed identifier
      // includes the exact platform and release. This identifies an installed
      // agent-host only and does not authorize running it as a Grok updater.
      // https://x.ai/cli/unified/install.sh
      let base = home.appendingPathComponent(".grok")
      let agent = base.appendingPathComponent("bin/agent-host")
      guard DeveloperTools.link(base.appendingPathComponent("bin/grok"),under:home)?.path == agent.path,
            let target = DeveloperTools.link(agent,under:home),
            target.deletingLastPathComponent().path == base.appendingPathComponent("downloads").path else { return nil }
      let name = target.lastPathComponent, prefix = "agent-host-"
      guard name.hasPrefix(prefix),
            let suffix = ["-macos-aarch64","-macos-x86_64"].first(where:name.hasSuffix) else { return nil }
      let value = String(name.dropFirst(prefix.count).dropLast(suffix.count))
      guard ReleaseCatalog.GrokChannel.unified.accepts(value) else { return nil }
      file = target
      release = value
      identifier = name
      team = "5Y6N3AJ54S"
    case "grok":
      let link = home.appendingPathComponent(".grok/bin/grok")
      guard let target = DeveloperTools.link(link,under:home),
            target.deletingLastPathComponent().path == home.appendingPathComponent(".grok/downloads").path else { return nil }
      let name = target.lastPathComponent
      guard name.hasPrefix("grok-"),
            let suffix = ["-macos-aarch64","-macos-x86_64"].first(where:name.hasSuffix) else { return nil }
      file = target
      // The public installer also uses an unversioned download filename.
      // https://x.ai/cli/install.sh
      if name == "grok"+suffix { release = "Unknown" }
      else {
        guard let value = DeveloperTools.version(String(name.dropFirst(5).dropLast(suffix.count))) else { return nil }
        release = value
      }
      identifier = "xai-grok-pager"
      team = "5Y6N3AJ54S"
    case "claude":
      let link = home.appendingPathComponent(".local/bin/claude")
      guard let target = DeveloperTools.link(link,under:home),
            target.deletingLastPathComponent().path == home.appendingPathComponent(".local/share/claude/versions").path,
            let value = DeveloperTools.version(target.lastPathComponent) else { return nil }
      file = target
      release = value
      identifier = "com.anthropic.claude-code"
      team = "Q6L2SF6YDW"
    default: return nil
    }
    guard DeveloperTools.executable(file,under:home) else { return nil }
    return NativeTool(executable:file,release:release,identifier:identifier,team:team)
  }

  private static func signedTool(_ id:String,home:URL,installed:String?) -> NativeTool? {
    guard let tool = nativeCandidate(id,home:home) else { return nil }
    // /tmp and /var are macOS aliases for directories under /private.
    var parts = tool.executable.path.split(separator:"/").map(String.init)
    if parts.first == "tmp" || parts.first == "var" { parts.insert("private",at:0) }
    let path = "/" + parts.joined(separator:"/")
    let flags = O_EVTONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY
    let fd = open(path,flags)
    guard fd >= 0 else { return nil }
    defer { _ = close(fd) }
    var before = stat(), volume = statfs()
    guard fstatfs(fd,&volume) == 0,volume.f_flags & UInt32(MNT_LOCAL) != 0,
          fstat(fd,&before) == 0,before.st_mode & S_IFMT == S_IFREG,
          before.st_mode & 0o6022 == 0,before.st_uid == geteuid(),before.st_nlink == 1,
          before.st_flags & UInt32(SF_DATALESS) == 0,(1...1_073_741_824).contains(before.st_size) else { return nil }

    // These constants come only from the fixed table above. The metadata
    // check avoids hashing entire binaries during ordinary inspection.
    // The action path always uses a new object and validates all code.
    let rule = #"anchor apple generic and identifier "\#(tool.identifier)" and certificate leaf[subject.OU] = "\#(tool.team)" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate 1[field.1.2.840.113635.100.6.2.6] exists"#
    var code:SecStaticCode?, requirement:SecRequirement?
    let file = URL(fileURLWithPath:path,isDirectory:false)
    guard SecStaticCodeCreateWithPath(file as CFURL,[],&code) == errSecSuccess,let code,
          SecRequirementCreateWithString(rule as CFString,[],&requirement) == errSecSuccess,let requirement else { return nil }
    let options = installed == nil ? kSecCSBasicValidateOnly : kSecCSCheckAllArchitectures | kSecCSStrictValidate
    let checks = SecCSFlags(rawValue:options).union(.noNetworkAccess)
    guard SecStaticCodeCheckValidity(code,checks,requirement) == errSecSuccess,
          nativeCandidate(id,home:home) == tool else { return nil }
    let current = open(path,flags)
    guard current >= 0 else { return nil }
    defer { _ = close(current) }
    var after = stat()
    guard fstat(current,&after) == 0,after.st_dev == before.st_dev,after.st_ino == before.st_ino,
          after.st_size == before.st_size,after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec,
          after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec else { return nil }
    // Evidence may refine the displayed release. It never selects the
    // executable, developer identity, arguments or verification policy.
    let release = id == "agy" ? (AppleAgyVersion.cached(after,at:epoch()) ?? tool.release) : tool.release
    guard installed == nil || installed == release else { return nil }
    return NativeTool(executable:tool.executable,release:release,identifier:tool.identifier,team:tool.team)
  }
  #endif
}
