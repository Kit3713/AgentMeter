import Foundation

/// Installation metadata for the explicit developer check. Only validated
/// tool IDs and release numbers leave the reporter. Never run a launcher,
/// use the shell search path, or read application state and model files.
enum LinuxToolInventory {
  static func versions(home:URL,roots:[URL]) -> [String:String] {
    #if os(Linux)
    return scan(home:home,roots:roots)
    #else
    return [:]
    #endif
  }

  private typealias Tool = DeveloperTools

  /// A supplied usr prefix selects its sibling system directories. An
  /// isolated profile with no system prefixes cannot probe the real host.
  static func scan(home:URL,roots:[URL]) -> [String:String] {
    guard Tool.isRoot(home) else { return [:] }
    var evidence = [String:Set<String>]()
    func record(_ name:String,_ value:String?) {
      if let value { evidence[name,default:[]].insert(value) }
    }
    var recognized = Set<String>()
    for id in ["agy","grok"] {
      guard let installation = installation(id,home:home) else { continue }
      recognized.insert(id)
      record(id,installation.version ?? buildVersion(id,installation.file))
    }
    record("vscode",flatpak(base:home,folder:".local/share/flatpak"))
    appImages(home,record:record)
    var seen = Set<String>()
    for root in roots.prefix(22) where seen.insert(root.path).inserted && Tool.isRoot(root) {
      if root.pathComponents.starts(with:home.pathComponents), !Tool.directory(root,under:home) { continue }
      for sub in ["lib/node_modules","node_modules"] {
        let dir = root.appendingPathComponent(sub)
        guard Tool.directory(dir,under:root) else { continue }
        for (id,package,allowed) in Tool.npmPackages {
          record(id,node(root,dir.appendingPathComponent(package),package,id,allowed))
        }
      }
      if root.lastPathComponent == "usr", !root.pathComponents.starts(with:home.pathComponents) {
        let base = root.deletingLastPathComponent()
        record("vscode",flatpak(base:base,folder:"var/lib/flatpak"))
        for sub in ["snap","var/lib/snapd/snap"] { record("vscode",snap(base:base,folder:sub)) }
        debian(base,record:record)
      }
      for path in ["share/code","code","visual-studio-code"] {
        record("vscode",code(root,root.appendingPathComponent(path)))
      }
    }
    var result = evidence.compactMapValues { $0.count == 1 ? $0.first : nil }
    for id in recognized where evidence[id] == nil { result[id] = "Unknown" }
    return result
  }

  private static func match(_ value:String,_ pattern:String) -> Bool {
    value.range(of:pattern,options:.regularExpression) != nil
  }

  /// Ignore SemVer build metadata, never a prerelease or a channel label.
  private static func release(_ raw:String,build:Bool = false) -> String? {
    guard raw.utf8.count <= 96 else { return nil }
    let pair = raw.split(separator:"+",omittingEmptySubsequences:false)
    guard pair.count == 1 || (pair.count == 2 && match(String(pair[1]),#"\A[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\z"#))
    else { return nil }
    return Tool.version(String(pair[0]),build:build)
  }

  private static func manifest(_ file:URL,_ root:URL) -> ObjectMap? {
    guard let bytes = Tool.read(file,under:root,limit:512*1024) else { return nil }
    return try? JSONSerialization.jsonObject(with:bytes) as? ObjectMap
  }

  private static func text(_ file:URL,_ root:URL,limit:Int = 16_384) -> String? {
    guard let bytes = Tool.read(file,under:root,limit:limit), !bytes.contains(0) else { return nil }
    return String(data:bytes,encoding:.utf8)
  }

  private static func node(_ root:URL,_ package:URL,_ name:String,_ command:String,_ allowed:[String]) -> String? {
    guard let data = Tool.read(package.appendingPathComponent("package.json"),under:root),
          let row = try? JSONSerialization.jsonObject(with:data) as? ObjectMap,
          row["name"] as? String == name, let version = row["version"] as? String,
          let path = (row["bin"] as? ObjectMap)?[command] as? String ?? row["bin"] as? String,
          let entry = allowed.first(where:{ path == $0 || path == "./"+$0 }),
          Tool.executable(package.appendingPathComponent(entry),under:root) else { return nil }
    return release(version)
  }

  /// Read-only layout evidence. The returned URL is local to this process
  /// and cannot authorize execution or attest code signing.
  static func launcher(_ id:String,home:URL) -> URL? {
    #if os(Linux)
    return installation(id,home:home)?.command
    #else
    return nil
    #endif
  }

  /// Native, little-endian ELF64 executables at the published installer
  /// locations. Reject arbitrary shell shims and links to unrelated files.
  private static func elf(_ file:URL,under home:URL) -> String? {
    guard Tool.executable(file,under:home),
          let data = Tool.read(file,under:home,limit:64,whole:false), data.count == 64,
          data.starts(with:[0x7f,69,76,70,2,1,1]), data[16] == 2 || data[16] == 3,
          data[17] == 0, data[19] == 0 else { return nil }
    switch data[18] {
    case 62: return "linux-x86_64"
    case 183: return "linux-aarch64"
    default: return nil
    }
  }

  // The unified Grok installer links grok -> agent-host -> a versioned
  // platform binary. The legacy installer links to an unversioned binary.
  private static func installation(_ id:String,home:URL) -> (command:URL,file:URL,version:String?)? {
    if id == "agy" {
      let file = home.appendingPathComponent(".local/bin/agy")
      return elf(file,under:home) == nil ? nil : (file,file,nil)
    }
    guard id == "grok" else { return nil }
    let base = home.appendingPathComponent(".grok")
    let launcher = base.appendingPathComponent("bin/grok")
    let agent = base.appendingPathComponent("bin/agent-host")
    guard let target = Tool.link(launcher,under:home) else { return nil }
    let unified = target.path == agent.path
    guard let file = unified ? Tool.link(agent,under:home) : target,
          file.deletingLastPathComponent().path == base.appendingPathComponent("downloads").path,
          let platform = elf(file,under:home) else { return nil }
    let name = file.lastPathComponent
    if !unified, name == "grok-"+platform { return (launcher,file,nil) }
    let prefix = unified ? "agent-host-" : "grok-"
    guard name.hasPrefix(prefix), name.hasSuffix("-"+platform),
          let value = release(String(name.dropFirst(prefix.count).dropLast(platform.count+1)))
    else { return nil }
    return (launcher,file,value)
  }

  /// Accept only a matching main-module release. The Go compiler version,
  /// dependencies, updater caches and timestamps cannot identify this CLI.
  private static func buildVersion(_ id:String,_ file:URL) -> String? {
    guard let info = Tool.goBuildInfo(file) else { return nil }
    let module = id == "agy" ? "github.com/google-antigravity/antigravity-cli" : "github.com/xai-org/grok-build"
    guard let path = info.range(of:"path\t"), let line = info[path.upperBound...].split(separator:"\n").first,
          line == module || line == module+"/cmd/"+id else { return nil }
    let versions = info.split(separator:"\n").filter { $0.hasPrefix("mod\t") }
    guard versions.count == 1, let active = versions.first else { return nil }
    let columns = active.split(separator:"\t")
    guard columns.count >= 3, columns[1] == module else { return nil }
    return release(String(columns[2]))
  }

  /// A fork's embedded VS Code version does not identify the fork's release.
  private static func code(_ base:URL,_ folder:URL) -> String? {
    let app = folder.appendingPathComponent("resources/app")
    guard Tool.executable(folder.appendingPathComponent("code"),under:base),
          let product = manifest(app.appendingPathComponent("product.json"),base),
          product["applicationName"] as? String == "code",
          product["nameShort"] as? String == "Visual Studio Code",
          product["quality"] == nil || product["quality"] as? String == "stable",
          let package = manifest(app.appendingPathComponent("package.json"),base),
          let raw = package["version"] as? String else { return nil }
    return release(raw)
  }

  private static func snap(base:URL,folder:String) -> String? {
    let root = base.appendingPathComponent(folder+"/code")
    guard let current = Tool.link(root.appendingPathComponent("current"),under:base),
          current.deletingLastPathComponent().path == root.path,
          match(current.lastPathComponent,#"\A[1-9][0-9]{0,9}\z"#),
          let info = text(current.appendingPathComponent("meta/snap.yaml"),base,limit:65_536),
          info.split(separator:"\n").filter({ $0.hasPrefix("name:") }) == ["name: code"] else { return nil }
    // Snap revision numbers and its optional commit string are not releases.
    return code(base,current.appendingPathComponent("usr/share/code"))
  }

  private static func flatpak(base:URL,folder:String) -> String? {
    let root = base.appendingPathComponent(folder+"/app/com.visualstudio.code")
    guard let branch = Tool.link(root.appendingPathComponent("current"),under:base),
          ["x86_64/stable","aarch64/stable"].contains(where:{ branch.path == root.appendingPathComponent($0).path }),
          let current = Tool.link(branch.appendingPathComponent("active"),under:base),
          current.deletingLastPathComponent().path == branch.path,
          match(current.lastPathComponent,#"\A[0-9a-f]{64}\z"#),
          let info = text(current.appendingPathComponent("metadata"),base,limit:65_536),
          info.hasPrefix("[Application]\nname=com.visualstudio.code\n") else { return nil }
    return code(base,current.appendingPathComponent("files/extra/vscode"))
  }

  /// Match a distro receipt to an owned executable at a fixed path. Never
  /// follow arbitrary file names from the package database.
  private static let packages:[(name:String,id:String,paths:[String])] = [
    ("code","vscode",["usr/share/code/code"]),
    ("cursor","cursor",["usr/share/cursor/cursor","opt/Cursor/cursor","opt/cursor/cursor"]),
    ("windsurf","windsurf",["usr/share/windsurf/windsurf","opt/Windsurf/windsurf"]),
    ("antigravity-app","antigravity",["usr/bin/antigravity-app","usr/share/antigravity-app/antigravity-app",
                                      "opt/Antigravity/antigravity-app","opt/Antigravity App/antigravity-app"]),
    ("antigravity","antigravity-ide",["usr/share/antigravity/antigravity"]),
    ("antigravity-ide","antigravity-ide",["usr/share/antigravity-ide/antigravity-ide"]),
    ("antigravity-cli","agy",["usr/bin/agy"]),
    ("chatgpt","chatgpt",["usr/bin/chatgpt","opt/ChatGPT/chatgpt","opt/ChatGPT/ChatGPT","opt/chatgpt/chatgpt",
                          "usr/share/chatgpt/chatgpt","usr/lib/chatgpt/chatgpt"]),
    ("claude-desktop","claude-desktop",["usr/bin/claude-desktop","opt/Claude/claude-desktop",
                                         "opt/Claude/Claude","opt/Claude Desktop/claude-desktop",
                                         "usr/lib/claude-desktop/claude-desktop","usr/share/claude-desktop/claude-desktop"]),
    ("zed","zed",["usr/bin/zed","usr/libexec/zed-editor","usr/lib/zed/zed-editor"]),
    ("zed-editor","zed",["usr/bin/zed-editor","usr/libexec/zed-editor"]),
    ("lm-studio","lmstudio",["opt/LM Studio/lm-studio","opt/LM Studio/LM Studio","usr/bin/lm-studio"]),
    ("lmstudio","lmstudio",["opt/LM Studio/lmstudio","usr/bin/lmstudio"]),
    ("github-copilot-cli","copilot",["usr/bin/copilot"]),
    ("opencode","opencode",["usr/bin/opencode"]),
    ("openai-codex","codex",["usr/bin/codex"]),
    ("claude-code","claude",["usr/bin/claude"]),
    ("gemini-cli","gemini",["usr/bin/gemini"]),
    ("ollama","ollama",["usr/bin/ollama"]),
    ("llama.cpp","llama.cpp",["usr/bin/llama-cli","usr/bin/llama-server"])
  ]

  /// Community wrappers have also used these names. A distro package is
  /// only evidence of the official app when its maintainer agrees too.
  private static func publisher(_ id:String,_ value:String?) -> Bool {
    let name = value?.lowercased() ?? ""
    switch id {
    case "chatgpt":
      return ["openai","openai, l.l.c.","openai, inc."].contains(name) || name.hasSuffix("@openai.com>")
    case "claude-desktop":
      return ["anthropic","anthropic pbc"].contains(name) ||
        name.hasSuffix("@anthropic.com>") || name.hasSuffix("@claude.ai>")
    default: return true
    }
  }

  private static func debian(_ base:URL,record:(String,String?) -> Void) {
    let root = base.appendingPathComponent("var/lib/dpkg")
    guard Tool.directory(root,under:base) else { return }
    var candidates = [String:String]()
    for package in packages {
      let paths = package.paths.filter { Tool.executable(base.appendingPathComponent($0),under:base) }
      guard !paths.isEmpty else { continue }
      let list = root.appendingPathComponent("info/"+package.name+".list")
      guard let files = text(list,base,limit:1_048_576),
            paths.contains(where:{ ("\n"+files+"\n").contains("\n/"+$0+"\n") }) else { continue }
      candidates[package.name] = package.id
    }
    guard !candidates.isEmpty, let bytes = Tool.read(root.appendingPathComponent("status"),under:base,limit:16*1024*1024)
    else { return }
    var fields = [String:String](), invalid = false
    func finish() {
      defer { fields.removeAll(keepingCapacity:true); invalid = false }
      guard !invalid, let package = fields["Package"], let id = candidates[package], publisher(id,fields["Maintainer"]),
            let status = fields["Status"], ["install ok installed","hold ok installed"].contains(status),
            var raw = fields["Version"] else { return }
      if let colon = raw.firstIndex(of:":") {
        guard match(String(raw[..<colon]),#"\A[0-9]{1,9}\z"#) else { return }
        raw = String(raw[raw.index(after:colon)...])
      }
      if let dash = raw.lastIndex(of:"-") {
        let revision = raw[raw.index(after:dash)...]
        guard match(String(revision),#"\A[0-9][a-zA-Z0-9+.]*\z"#) else { return }
        raw = String(raw[..<dash])
      }
      record(id,release(raw,build:id == "llama.cpp"))
    }
    var start = bytes.startIndex
    while start < bytes.endIndex {
      let end = bytes[start...].firstIndex(of:10) ?? bytes.endIndex
      let line = bytes[start..<end]
      start = end+1
      if line.isEmpty { finish(); continue }
      let key:String
      switch line.first {
      case 80: key = "Package"
      case 83: key = "Status"
      case 86: key = "Version"
      case 77: key = "Maintainer"
      default: continue
      }
      if line.starts(with:(key+": ").utf8) {
        guard line.count <= 160, fields[key] == nil else { invalid = true; continue }
        fields[key] = String(decoding:line.dropFirst(key.count+2),as:UTF8.self)
      }
    }
    finish()
  }

  /// Require a registered application, its explicit publisher metadata
  /// and the same version on a runnable type-2 AppImage. Ignore Downloads
  /// and avoid arbitrary Exec destinations, shared launchers and wrappers.
  private static func appImages(_ home:URL,record:(String,String?) -> Void) {
    let registrations = home.appendingPathComponent(".local/share/applications")
    let apps = home.appendingPathComponent("Applications")
    guard Tool.directory(registrations,under:home), Tool.directory(apps,under:home),
          let entries = fm.enumerator(at:registrations,includingPropertiesForKeys:[],options:[.skipsSubdirectoryDescendants,.skipsHiddenFiles])
    else { return }
    var results = [(String,String)](), count = 0, inspected = 0
    for case let file as URL in entries.prefix(257) {
      count += 1
      guard count <= 256 else { return }
      let name = file.lastPathComponent
      guard name.utf8.count <= 120,
            match(name.lowercased(),#"\A(?:appimagekit_[a-f0-9]{32}-)?(?:cursor|lm-studio|lmstudio|lm studio)\.desktop\z"#)
      else { continue }
      inspected += 1
      guard inspected <= 16 else { return }
      guard let info = text(registrations.appendingPathComponent(name),home),
            let result = appImage(info,home:home,apps:apps) else { continue }
      results.append(result)
    }
    for (id,version) in results { record(id,version) }
  }

  private static func appImage(_ info:String,home:URL,apps:URL) -> (String,String)? {
    var fields = [String:String]()
    guard info.hasPrefix("[Desktop Entry]\n") else { return nil }
    for line in info.split(separator:"\n").dropFirst() {
      if line.first == "[" { break }
      guard let separator = line.firstIndex(of:"=") else { continue }
      let key = String(line[..<separator])
      if ["Type","Name","X-AppImage-Name","X-AppImage-Version","Exec","Hidden"].contains(key) {
        guard fields[key] == nil else { return nil }
        fields[key] = String(line[line.index(after:separator)...])
      }
    }
    guard fields["Type"] == "Application", fields["Hidden"] != "true",
          let name = fields["Name"], ["Cursor","LM Studio"].contains(name),
          fields["X-AppImage-Name"] == nil || fields["X-AppImage-Name"] == name,
          let raw = fields["X-AppImage-Version"], let value = release(raw), let exec = fields["Exec"] else { return nil }
    let path:String
    if exec.first == "\"", let quote = exec.dropFirst().firstIndex(of:"\"") {
      guard exec.index(after:quote) == exec.endIndex || exec[exec.index(after:quote)].isWhitespace else { return nil }
      path = String(exec.dropFirst()[..<quote])
    } else { path = String(exec.prefix(while:{ !$0.isWhitespace })) }
    guard path.hasPrefix(apps.path+"/") else { return nil }
    let filename = String(path.dropFirst(apps.path.count+1))
    let prefix = name == "Cursor" ? "Cursor" : "LM[-_ ]Studio"
    guard filename.utf8.count <= 180,
          match(filename,#"\A"# + prefix + #"[-_]v?"# + NSRegularExpression.escapedPattern(for:value) +
            #"(?:[-_][0-9]{1,8})?(?:[-_](?:x64|amd64|x86_64|arm64|aarch64))?(?:[-_][a-f0-9]{16,64})?\.AppImage\z"#) else { return nil }
    let executable = apps.appendingPathComponent(filename)
    guard Tool.executable(executable,under:home),
          let bytes = Tool.read(executable,under:home,limit:64,whole:false), bytes.count == 64,
          bytes.starts(with:[0x7f,0x45,0x4c,0x46]), bytes[8...10].elementsEqual([0x41,0x49,0x02]) else { return nil }
    return (name == "Cursor" ? "cursor" : "lmstudio",value)
  }
}
