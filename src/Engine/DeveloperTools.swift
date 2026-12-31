import Foundation
import AgentMeterCore

/// Installation evidence only. No process launch, shell search, user
/// preferences, model files, server requests or executable output.
enum DeveloperTools {
  static let npmPackages:[(String,String,[String])] = [
    ("claude","@anthropic-ai/claude-code",["bin/claude.exe","cli.js"]),
    ("codex","@openai/codex",["bin/codex.js"]),
    ("gemini","@google/gemini-cli",["bundle/gemini.js","dist/index.js"]),
    ("opencode","opencode-ai",["bin/opencode.exe","bin/opencode"]),
    ("opencode","@opencode/cli",["bin/opencode","bin/opencode.exe"]),
    ("copilot","@github/copilot",["npm-loader.js"])
  ]
  private static let packages = npmPackages.flatMap { tool,name,paths in
    paths.map { (tool,name,$0) }
  }

  static func installed() -> [String:String] {
    let user = home.standardizedFileURL
    let isolated = user != EngineContext.defaultHome.standardizedFileURL ||
      ProcessInfo.processInfo.environment["AGENTMETER_TEST_HOME"] != nil
    var prefixes = [URL](), apps = [URL](), windows = [URL]()
    var debian:URL?
    if !isolated {
      #if os(macOS)
      prefixes = ["/opt/homebrew","/usr/local","/usr"].map { URL(fileURLWithPath:$0,isDirectory:true) }
      apps = [URL(fileURLWithPath:"/Applications",isDirectory:true)]
      #elseif os(Linux)
      prefixes = ["/home/linuxbrew/.linuxbrew","/usr/local","/usr","/opt"].map { URL(fileURLWithPath:$0,isDirectory:true) }
      debian = URL(fileURLWithPath:"/var/lib/dpkg",isDirectory:true)
      #elseif os(Windows)
      windows = ["C:/Program Files","C:/Program Files (x86)"].map { URL(fileURLWithPath:$0,isDirectory:true) }
      #endif
    }
    return installed(home:user,prefixes:prefixes,applications:apps,windows:windows,debian:debian)
  }

  /// Fixed roots supplied by the host. Tests use an isolated filesystem.
  static func installed(home:URL,prefixes:[URL],applications:[URL],windows:[URL] = [],debian:URL? = nil) -> [String:String] {
    var found = [String:String]()
    func use(_ id:String,_ value:@autoclosure () -> String?) {
      if found[id] == nil, let version = value() { found[id] = version }
    }
    let local = home.appendingPathComponent(".local",isDirectory:true)
    let npm = home.appendingPathComponent(".npm-global",isDirectory:true)
    var roots = ([local,npm].filter { directory($0,under:home) } + prefixes.prefix(8)).filter(isRoot)
    // Include a selected nvm prefix even if a GUI has no shell environment.
    let nodes = home.appendingPathComponent(".nvm/versions/node")
    if directory(nodes,under:home) {
      var candidates = [URL]()
      if let linked = link(home.appendingPathComponent(".nvm/current"),under:home) { candidates.append(linked) }
      if let bytes = read(home.appendingPathComponent(".nvm/alias/default"),under:home,limit:64),
         let release = version(String(decoding:bytes,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)) {
        candidates.append(nodes.appendingPathComponent("v"+release))
      }
      for root in roots {
        for (tool,_,_) in npmPackages {
          guard let target = link(root.appendingPathComponent("bin/"+tool),under:root),
                target.pathComponents.starts(with:nodes.pathComponents),
                let component = target.pathComponents.dropFirst(nodes.pathComponents.count).first else { continue }
          candidates.append(nodes.appendingPathComponent(component))
        }
      }
      for prefix in candidates.prefix(12) where prefix.deletingLastPathComponent().path == nodes.path &&
          version(prefix.lastPathComponent) != nil && directory(prefix,under:home) && !roots.contains(prefix) {
        roots.append(prefix)
      }
    }
    use("claude",nativeClaude(home))
    use("codex",nativeCodex(home))
    #if os(Windows)
    for (id,v) in WindowsToolInventory.versions(home:home,roots:windows) { use(id,v) }
    #elseif os(macOS)
    for (id,v) in AppleToolInventory.versions(home:home,applications:applications) { use(id,v) }
    for (id,v) in AppleToolInventory.standalone(home:home) { use(id,v) }
    #elseif os(Linux)
    for (id,v) in LinuxToolInventory.versions(home:home,roots:roots) { use(id,v) }
    #endif
    #if os(macOS) || os(Linux)
    // Only consider fixed Homebrew prefixes after the owning native
    // launchers. Never borrow another installation's version for Unknown.
    for root in prefixes.prefix(8) {
      use("agy",linkedCask("agy",under:root))
      use("grok",linkedCask("grok",under:root))
    }
    #endif
    #if !os(macOS)
    for root in Array(applications.prefix(4)) + [home.appendingPathComponent("Applications",isDirectory:true)] where isRoot(root) {
      use("ollama",bundle(root,"Ollama",identifiers:["com.electron.ollama","com.ollama.ollama"]))
      use("lmstudio",bundle(root,"LM Studio",identifiers:["ai.elementlabs.lmstudio"]))
    }
    #endif
    #if os(Windows)
    let userApps = home.appendingPathComponent("AppData/Local/Programs",isDirectory:true)
    for root in [userApps] + Array(windows.prefix(4)) where isRoot(root) {
      use("ollama",windowsVersion(root.appendingPathComponent("Ollama/ollama app.exe")))
      use("ollama",windowsVersion(root.appendingPathComponent("Ollama/ollama.exe")))
      use("lmstudio",windowsVersion(root.appendingPathComponent("LM Studio/LM Studio.exe")))
      use("lmstudio",windowsVersion(root.appendingPathComponent("lm-studio/LM Studio.exe")))
    }
    use("claude",windowsVersion(local.appendingPathComponent("bin/claude.exe")))
    use("codex",windowsVersion(local.appendingPathComponent("bin/codex.exe")))
    #endif
    for root in roots {
      for (tool,binary) in [("claude","claude"),("codex","codex"),("gemini","gemini"),("ollama","ollama"),
                            ("copilot","copilot"),("opencode","opencode"),
                            ("llama.cpp","llama-cli"),("llama.cpp","llama-server"),("llama.cpp","llama-completion")] {
        guard found[tool] == nil else { continue }
        let command = root.appendingPathComponent("bin/"+binary)
        if let target = link(command,under:root) {
          use(tool,brew(target,tool:tool,binary:binary,roots:roots))
          for package in packages where package.0 == tool {
            for base in roots where found[tool] == nil {
              let folder = base.appendingPathComponent("lib/node_modules/"+package.1)
              if target.path == folder.appendingPathComponent(package.2).path {
                use(tool,node(base,folder:folder,package:package))
              }
            }
          }
        }
      }
    }
    // A GUI launched by the OS often has no shell initialization. Check
    // global package roots independently of any shell's command lookup.
    for root in roots + [home.appendingPathComponent("AppData/Roaming/npm")] where isRoot(root) {
      for package in packages where found[package.0] == nil {
        for sub in ["lib/node_modules/","node_modules/"] {
          use(package.0,node(root,folder:root.appendingPathComponent(sub+package.1),package:package))
        }
      }
    }
    for (name,folder) in [("vllm","vllm"),("mlx-lm","mlx_lm")] {
      use(name,python(name,folder:folder,home:home,roots:roots))
    }
    #if os(Linux)
    for root in roots where found["ollama"] == nil {
      let binary = root.appendingPathComponent("bin/ollama")
      if executable(binary,under:root) { use("ollama",ollamaBuild(binary)) }
    }
    if let debian, isRoot(debian) {
      for (key,value) in debianVersions(debian,roots:roots,excluding:Set(found.keys)) { use(key,value) }
    }
    #endif
    return found
  }

  static func version(_ raw:String,build:Bool = false) -> String? {
    guard !raw.isEmpty, raw.utf8.count <= 32 else { return nil }
    let text = raw.first == "v" || (build && raw.first == "b") ? raw.dropFirst() : raw[...]
    let parts = text.split(separator:".",omittingEmptySubsequences:false)
    guard (build ? parts.count == 1 : (2...4).contains(parts.count)),
          parts.allSatisfy({ part in
            (1...6).contains(part.utf8.count) && (part.count == 1 || part.first != "0") &&
              part.utf8.allSatisfy({ (48...57).contains($0) })
          }), parts.contains(where:{ $0 != "0" }) else { return nil }
    return String(text)
  }

  static func isRoot(_ root:URL) -> Bool {
    guard root.isFileURL, root.path.utf8.count <= 4096, !root.path.utf8.contains(0) else { return false }
    #if os(Windows)
    guard localWindowsPath(root) else { return false }
    #endif
    return IndexMetadata(root.path)?.kind == .directory
  }

  // Reject redirects inside a package, including a redirected manifest.
  // Launcher and package-manager links are resolved separately and must
  // match an exact, known installation layout before reading their targets.
  static func directory(_ url:URL,under root:URL) -> Bool {
    let base = root.pathComponents, parts = url.pathComponents
    guard parts.starts(with:base), parts.count <= base.count+16, isRoot(root) else { return false }
    var dir = root
    for part in parts.dropFirst(base.count) {
      guard !part.isEmpty, part != ".", part != ".." else { return false }
      dir.appendPathComponent(part,isDirectory:true)
      if !isRoot(dir) { return false }
    }
    return true
  }

  static func file(_ url:URL,under root:URL) -> IndexMetadata? {
    guard directory(url.deletingLastPathComponent(),under:root) else { return nil }
    #if os(Windows)
    guard localWindowsPath(url) else { return nil }
    #endif
    guard let info = IndexMetadata(url.path), info.kind == .file, info.length > 0 else { return nil }
    return info
  }

  static func executable(_ url:URL,under root:URL) -> Bool {
    guard file(url,under:root) != nil else { return false }
    #if os(Windows)
    return url.pathExtension.lowercased() == "exe"
    #else
    return fm.isExecutableFile(atPath:url.path)
    #endif
  }

  static func read(_ file:URL,under root:URL,limit:Int = 131072,whole:Bool = true) -> Data? {
    guard let info = self.file(file,under:root), !whole || info.length <= limit,
          let handle = try? FileHandle(forReadingFrom:file) else { return nil }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount:limit+1), !data.isEmpty,
          !whole || data.count == info.length else { return nil }
    return data.prefix(limit)
  }

  static func link(_ file:URL,under root:URL) -> URL? {
    let parent = file.deletingLastPathComponent()
    guard directory(parent,under:root), let destination = try? fm.destinationOfSymbolicLink(atPath:file.path),
          !destination.isEmpty, destination.utf8.count < 4096, !destination.utf8.contains(0) else { return nil }
    #if os(Windows)
    guard !destination.hasPrefix("\\"), !destination.hasPrefix("/") else { return nil }
    #endif
    return URL(fileURLWithPath:destination,isDirectory:false,relativeTo:parent).standardizedFileURL
  }

  static func nativeClaude(_ home:URL) -> String? {
    let versions = home.appendingPathComponent(".local/share/claude/versions")
    guard let target = link(home.appendingPathComponent(".local/bin/claude"),under:home),
          target.deletingLastPathComponent().path == versions.path, let release = version(target.lastPathComponent),
          executable(target,under:home) else { return nil }
    return release
  }

  private static func nativeCodex(_ home:URL) -> String? {
    let folder = home.appendingPathComponent(".codex/packages/standalone")
    guard let target = link(folder.appendingPathComponent("current"),under:home),
          target.deletingLastPathComponent().path == folder.appendingPathComponent("releases").path else { return nil }
    let release = target.lastPathComponent
    let systems = ["x86_64-apple-darwin","aarch64-apple-darwin","x86_64-unknown-linux-musl","aarch64-unknown-linux-musl",
                   "x86_64-unknown-linux-gnu","aarch64-unknown-linux-gnu","aarch64-pc-windows-msvc","x86_64-pc-windows-msvc"]
    guard let suffix = systems.first(where:{ release.hasSuffix("-"+$0) }),
          let value = version(String(release.dropLast(suffix.count+1))),
          ["bin/codex","codex","bin/codex.exe","codex.exe"].contains(where:{ executable(target.appendingPathComponent($0),under:home) }) else { return nil }
    return value
  }

  /// https://github.com/Homebrew/homebrew-cask/blob/main/Casks/a/antigravity-cli.rb
  /// https://github.com/Homebrew/homebrew-cask/blob/main/Casks/g/grok-build.rb
  /// The active command, staged executable and installation receipt must
  /// identify the same release. Discovery never authorizes a native updater.
  static func linkedCask(_ id:String,under root:URL) -> String? {
    guard id == "agy" || id == "grok",
          let target = link(root.appendingPathComponent("bin/"+id),under:root) else { return nil }
    let base = root.appendingPathComponent("Caskroom/"+(id == "agy" ? "antigravity-cli" : "grok-build"))
    guard target.pathComponents.starts(with:base.pathComponents) else { return nil }
    let path = Array(target.pathComponents.dropFirst(base.pathComponents.count))
    guard (2...3).contains(path.count),path[0].utf8.count <= 48,
          executable(target,under:root), let data = read(base.appendingPathComponent(".metadata/INSTALL_RECEIPT.json"),under:root),
          let metadata = try? JSONSerialization.jsonObject(with:data) as? ObjectMap,
          let source = metadata["source"] as? ObjectMap,source["tap"] as? String == "homebrew/cask",
          source["version"] as? String == path[0] else { return nil }
    let parts = path[0].split(separator:",",omittingEmptySubsequences:false)
    guard let raw = parts.first,let release = version(String(raw)), release == raw,
          release.split(separator:".").count == 3 else { return nil }
    if id == "agy" {
      guard parts.count == 2,(1...20).contains(parts[1].utf8.count),
            parts[1].utf8.allSatisfy({ (48...57).contains($0) }),
            path.dropFirst().elementsEqual([".homebrew-command-wrappers","agy"]),
            executable(base.appendingPathComponent(path[0]+"/antigravity"),under:root) else { return nil }
    } else {
      #if os(macOS)
      let os = "macos"
      #else
      let os = "linux"
      #endif
      guard parts.count == 1, path.count == 2, release.hasPrefix("2."),
            ["aarch64","x86_64"].contains(where:{ path[1] == "agent-host-\(release)-\(os)-\($0)" }) else { return nil }
    }
    return release
  }

  static func brew(_ target:URL,tool:String,binary:String,roots:[URL]) -> String? {
    let names = ["claude":["claude-code","claude-code@latest"],"codex":["codex"],"gemini":["gemini-cli"],
                 "llama.cpp":["llama.cpp"],"ollama":["ollama","ollama-binary"]]
    for root in roots where target.pathComponents.starts(with:root.pathComponents) {
      let parts = Array(target.pathComponents.dropFirst(root.pathComponents.count))
      guard (4...5).contains(parts.count), ["Cellar","Caskroom"].contains(parts[0]),
            names[tool]?.contains(parts[1]) == true, parts.count != 5 || parts[3] == "bin",
            let name = parts.last, name == binary || (tool == "codex" && name.hasPrefix("codex-")),
            executable(target,under:root) else { continue }
      let segments = parts[2].split(separator:"_",omittingEmptySubsequences:false)
      guard segments.count == 1 || (segments.count == 2 && Int(segments[1]) != nil) else { return nil }
      return version(String(segments[0]),build:tool == "llama.cpp")
    }
    return nil
  }

  private static func node(_ root:URL,folder:URL,package:(String,String,String)) -> String? {
    guard let data = read(folder.appendingPathComponent("package.json"),under:root),
          let row = try? JSONSerialization.jsonObject(with:data) as? ObjectMap,
          row["name"] as? String == package.1, let raw = row["version"] as? String,
          let release = version(raw), file(folder.appendingPathComponent(package.2),under:root) != nil else { return nil }
    guard row["bin"] != nil || ["codex","gemini","claude"].contains(package.0) else { return nil }
    if let bin = row["bin"] {
      let declared = (bin as? ObjectMap)?[package.0] as? String ?? bin as? String
      guard declared == package.2 || declared == "./"+package.2 else { return nil }
    }
    return release
  }

  static func bundle(_ root:URL,_ name:String,identifiers:Set<String>) -> String? {
    let contents = root.appendingPathComponent(name+".app/Contents")
    guard let data = read(contents.appendingPathComponent("Info.plist"),under:root),
          let info = try? PropertyListSerialization.propertyList(from:data,format:nil) as? ObjectMap,
          let id = info["CFBundleIdentifier"] as? String, identifiers.contains(id),
          info["CFBundlePackageType"] as? String == "APPL",
          let executableName = info["CFBundleExecutable"] as? String,
          executableName.caseInsensitiveCompare(name) == .orderedSame,
          executable(contents.appendingPathComponent("MacOS/"+executableName),under:root),
          let label = info["CFBundleShortVersionString"] as? String else { return nil }
    return version(label)
  }

  private static func python(_ name:String,folder:String,home:URL,roots:[URL]) -> String? {
    var locations = [URL]()
    for root in roots + [home.appendingPathComponent(".local/share/uv/tools/"+name),
                         home.appendingPathComponent(".local/share/pipx/venvs/"+name)] where isRoot(root) {
      locations.append(root.appendingPathComponent("lib/python3/dist-packages"))
      locations.append(root.appendingPathComponent("Lib/site-packages"))
      for minor in 8...16 { locations.append(root.appendingPathComponent("lib/python3.\(minor)/site-packages")) }
    }
    for minor in 8...16 {
      #if os(Windows)
      locations.append(home.appendingPathComponent("AppData/Local/Programs/Python/Python3\(minor)/Lib/site-packages"))
      locations.append(home.appendingPathComponent("AppData/Roaming/Python/Python3\(minor)/site-packages"))
      #else
      locations.append(home.appendingPathComponent("Library/Python/3.\(minor)/lib/python/site-packages"))
      #endif
    }
    for site in locations {
      let bases = [home]+roots
      guard let root = bases.first(where:{ site.pathComponents.starts(with:$0.pathComponents) }),
            file(site.appendingPathComponent(folder+"/__init__.py"),under:root) != nil,
            let entries = fm.enumerator(at:site,includingPropertiesForKeys:[],options:[.skipsSubdirectoryDescendants,.skipsHiddenFiles])
      else { continue }
      var releases = Set<String>()
      var manifests = 0
      for case let entry as URL in entries.prefix(2048) {
        let stem = entry.lastPathComponent
        guard stem.hasPrefix(folder+"-"), stem.hasSuffix(".dist-info"),
              let release = version(String(stem.dropFirst(folder.count+1).dropLast(10))) else { continue }
        manifests += 1
        guard manifests <= 8 else { return nil }
        guard let data = read(site.appendingPathComponent(stem+"/METADATA"),under:root,limit:8192,whole:false) else { continue }
        let headers = String(decoding:data,as:UTF8.self).replacingOccurrences(of:"\r\n",with:"\n")
          .components(separatedBy:.newlines).prefix(while:{ !$0.isEmpty })
        guard headers.contains("Name: "+name) || headers.contains("Name: "+folder),
              headers.contains("Version: "+release) else { continue }
        releases.insert(release)
      }
      if releases.count == 1 { return releases.first }
    }
    return nil
  }

  // Debian registrations are only considered alongside an installed
  // executable. Skip the database entirely on hosts without candidates.
  static func debianVersions(_ root:URL,roots:[URL],excluding:Set<String> = []) -> [String:String] {
    let packages = [("claude-code","claude","claude"),("openai-codex","codex","codex"),
                    ("ollama","ollama","ollama"),("llama.cpp","llama.cpp","llama-cli"),
                    ("lm-studio","lmstudio","lm-studio"),("lmstudio","lmstudio","lmstudio"),
                    ("gemini-cli","gemini","gemini")]
    let installed = packages.filter { item in
      !excluding.contains(item.1) && roots.contains {
        executable($0.appendingPathComponent("bin/"+item.2),under:$0) ||
          (item.1 == "lmstudio" && executable($0.appendingPathComponent("LM Studio/lm-studio"),under:$0))
      }
    }
    guard !installed.isEmpty, let bytes = read(root.appendingPathComponent("status"),under:root,limit:16*1024*1024) else { return [:] }
    let names = Dictionary(uniqueKeysWithValues:installed.map { ($0.0,$0.1) })
    var id:String?, release:String?, active = false
    var result = [String:String]()
    func finish() {
      if let id, let release, active { result[id] = release }
      id = nil
      release = nil
      active = false
    }
    for line in bytes.split(separator:10,omittingEmptySubsequences:false) {
      if line.isEmpty { finish(); continue }
      guard line.count <= 160, line.first != 32 else { continue }
      if line.starts(with:"Package: ".utf8) { id = names[String(decoding:line.dropFirst(9),as:UTF8.self)] }
      else if id != nil, line.elementsEqual("Status: install ok installed".utf8) { active = true }
      else if let id, line.starts(with:"Version: ".utf8) {
        let value = String(decoding:line.dropFirst(9),as:UTF8.self)
        let pieces = value.split(separator:"-",maxSplits:1)
        guard let number = pieces.first, pieces.count == 1 || pieces.last?.first?.isNumber == true else { continue }
        release = version(String(number),build:id == "llama.cpp")
      }
    }
    finish()
    return result
  }

  // Linux's standalone Ollama binary has no package receipt. Its published
  // Go build settings carry the release. The version command can contact a
  // server, so read only the bounded ELF section table and build metadata.
  static func ollamaBuild(_ file:URL) -> String? {
    guard let body = goBuildInfo(file), body.contains("path\tgithub.com/ollama/ollama\n"),
          let setting = body.range(of:"github.com/ollama/ollama/version.Version=") else { return nil }
    let token = body[setting.upperBound...].prefix { !$0.isWhitespace && !"\\\"'".contains($0) }
    return version(String(token))
  }

  /// Bounded, local-only Go build data. Callers must identify the main
  /// program before interpreting its release and never export this text.
  static func goBuildInfo(_ file:URL) -> String? {
    guard let info = IndexMetadata(file.path), info.kind == .file, info.length >= 64,
          let handle = try? FileHandle(forReadingFrom:file) else { return nil }
    defer { try? handle.close() }
    func bytes(_ offset:Int,_ count:Int,limit:Int) -> [UInt8]? {
      guard offset >= 0, count > 0, count <= limit, offset <= info.length-count else { return nil }
      do {
        try handle.seek(toOffset:UInt64(offset))
        guard let data = try handle.read(upToCount:count), data.count == count else { return nil }
        return Array(data)
      } catch { return nil }
    }
    func integer(_ data:[UInt8],_ offset:Int,_ length:Int) -> Int? {
      guard offset >= 0, offset <= data.count-length else { return nil }
      return Int(exactly:data[offset..<offset+length].reversed().reduce(UInt64(0)) { $0<<8 | UInt64($1) })
    }
    guard let header = bytes(0,64,limit:64), header.starts(with:[0x7f,69,76,70,2,1,1]),
          let offset = integer(header,40,8), offset >= 64, integer(header,58,2) == 64,
          let count = integer(header,60,2), count <= 512,
          let names = integer(header,62,2), names < count,
          let table = bytes(offset,count*64,limit:32768) else { return nil }
    func section(_ index:Int,_ maximum:Int) -> [UInt8]? {
      guard let at = integer(table,index*64+24,8), let size = integer(table,index*64+32,8) else { return nil }
      return bytes(at,size,limit:maximum)
    }
    guard let labels = section(names,65536) else { return nil }
    for i in 0..<count {
      guard let start = integer(table,i*64,4), start < labels.count,
            labels[start...].starts(with:".go.buildinfo\u{0}".utf8) else { continue }
      guard let contents = section(i,262144), contents.count >= 32,
            contents.first == 255, contents.dropFirst().starts(with:" Go buildinf:".utf8),
            contents[15] & 2 != 0 else { return nil }
      return String(decoding:contents.dropFirst(32),as:UTF8.self)
    }
    return nil
  }

  #if os(Windows)
  private static func localWindowsPath(_ url:URL) -> Bool {
    let path = url.path.replacingOccurrences(of:"/",with:"\\")
    let clean = path.hasPrefix("\\") && path.dropFirst().dropFirst().first == ":" ? String(path.dropFirst()):path
    return clean.withCString(encodedAs:UTF16.self) { am_developer_local_path($0) }
  }
  private static func windowsVersion(_ url:URL) -> String? {
    let path = url.path.replacingOccurrences(of:"/",with:"\\")
    let clean = path.hasPrefix("\\") && path.dropFirst().dropFirst().first == ":" ? String(path.dropFirst()):path
    var parts = [UInt16](repeating:0,count:4)
    let present = clean.withCString(encodedAs:UTF16.self) { text in
      parts.withUnsafeMutableBufferPointer { am_developer_version(text,$0.baseAddress) }
    }
    guard present else { return nil }
    if parts[3] == 0 { parts.removeLast() }
    return version(parts.map(String.init).joined(separator:"."))
  }
  #endif
}
