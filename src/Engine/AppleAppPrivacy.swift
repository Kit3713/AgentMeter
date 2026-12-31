import Foundation
#if os(macOS)
import Darwin
#endif

/// A purpose string describes a request the app may make. It cannot tell
/// another app whether macOS allowed it or whether the resource was used.
/// https://developer.apple.com/documentation/bundleresources/protected-resources
/// https://support.apple.com/guide/mac-help/mchl211c911f/mac
enum AppleAppPrivacy {
  typealias Fields = [String:String]
  private static let limit = 256*1024

  // Both the installation location and the main bundle identifier must
  // match. The desktop client and similarly named CLI are separate tools.
  private static let apps:[String:(paths:[String],identifiers:[String])] = [
    "codex-desktop":(["Codex.app"],["com.openai.codex"]),
    "claude-desktop":(["Claude.app"],["com.anthropic.claudefordesktop"]),
    "chatgpt":(["ChatGPT.app"],["com.openai.chat","com.openai.codex"]),
    "cursor":(["Cursor.app"],["com.todesktop.230313mzl4w4u92"]),
    "antigravity":(["Antigravity.app"],["com.google.antigravity"]),
    "ollama":(["Ollama.app"],["com.electron.ollama","com.ollama.ollama"]),
    "lmstudio":(["LM Studio.app"],["ai.elementlabs.lmstudio"]),
    "windsurf":(["Windsurf.app"],["com.exafunction.windsurf"]),
    "gpt4all":(["GPT4All.app","gpt4all/bin/gpt4all.app"],["gpt4all","com.nomic-ai.gpt4all"])
  ]

  private struct Purpose {
    let key:String
    let title:String
    let control:String
    let descriptions:[String]

    init(_ key:String,_ title:String,_ control:String,_ resources:String...) {
      self.key = key
      self.title = title
      self.control = control
      descriptions = resources.map { "NS" + $0 + "UsageDescription" }
    }

    var note:String {
      switch key {
      case "camera": return "Check Camera for access to video input."
      case "microphone": return "Check Microphone for audio input. System audio is separate."
      case "audio": return "Check Screen & System Audio Recording. This declaration covers audio only."
      case "automation": return "Check Automation for the other apps this one can control."
      case "local-network": return "Check Local Network for access to nearby devices. Internet access is separate."
      case "app-management": return "Check App Management to see whether this app can change other apps."
      case "speech": return "Check Speech Recognition for access to speech processing."
      case "location": return "Check Location Services for access to this Mac’s position."
      case "photos": return "Check Photos for library access. Files stored elsewhere have separate controls."
      case "bluetooth": return "Check Bluetooth for access to nearby accessories."
      default: return "Check \(title) in Privacy & Security for actual access."
      }
    }
  }
  private static let purposes = [
    Purpose("camera","Camera","camera","Camera"),
    Purpose("microphone","Microphone","microphone","Microphone"),
    Purpose("audio","System audio recording","screen","AudioCapture"),
    Purpose("automation","Control of other apps","automation","AppleEvents"),
    Purpose("local-network","Local network","local-network","LocalNetwork"),
    Purpose("app-management","Updating or removing apps","applications","AppBundles"),
    Purpose("bluetooth","Bluetooth","privacy","BluetoothAlways"),
    Purpose("speech","Speech recognition","privacy","SpeechRecognition"),
    Purpose("photos","Photo library","privacy","PhotoLibrary","PhotoLibraryAdd"),
    Purpose("contacts","Contacts","privacy","Contacts"),
    Purpose("calendars","Calendars","privacy","Calendars","CalendarsFullAccess","CalendarsWriteOnlyAccess"),
    Purpose("reminders","Reminders","privacy","Reminders","RemindersFullAccess"),
    Purpose("location","Location","privacy","Location","LocationWhenInUse","LocationAlwaysAndWhenInUse")
  ]
  private static let files = [
    Purpose("desktop","Desktop","files","DesktopFolder"),
    Purpose("documents","Documents","files","DocumentsFolder"),
    Purpose("downloads","Downloads","files","DownloadsFolder"),
    Purpose("network-volumes","network volumes","files","NetworkVolumes"),
    Purpose("removable-volumes","removable volumes","files","RemovableVolumes"),
    Purpose("file-providers","file providers","files","FileProviderDomain")
  ]
  private static let vocabulary = Set((purposes + files).map(\.key))

  /// The Fleet payload has a closed vocabulary. A localized explanation,
  /// app name, version, path or authorization status is never a wire value.
  static func allowed(_ id:String,_ fields:Fields) -> Bool {
    guard apps[id] != nil, fields.count <= vocabulary.count+1 else { return false }
    if fields["manifest"] == "multiple" { return fields.count == 1 }
    guard fields["manifest"] == "matched" else { return false }
    return fields.allSatisfy { key,value in
      key == "manifest" || (vocabulary.contains(key) && value == "declared")
    }
  }

  static func rows(_ id:String,_ fields:Fields) -> [ObjectMap] {
    guard allowed(id,fields) else { return [] }
    if fields["manifest"] == "multiple" {
      return [["title":"App declarations","value":"Different copies","state":"unknown","control":"privacy",
               "note":"Installed copies list different purposes. Check the copy you use in Privacy & Security."]]
    }
    var result = [ObjectMap]()
    let folders = files.filter { fields[$0.key] != nil }.map(\.title)
    if !folders.isEmpty {
      result.append(["title":"Folders and volumes","value":"Purpose declared","state":"info","control":"files",
                     "note":folders.joined(separator:", ") + ". Review actual access under Files & Folders."])
    }
    for item in purposes where fields[item.key] != nil {
      result.append(["title":item.title,"value":"Purpose declared","state":"info","control":item.control,
                     "note":item.note])
    }
    if result.isEmpty {
      result.append(["title":"App declarations","value":"None found","state":"unknown","control":"privacy",
                     "note":"The main app lists none of the checked purposes. Access can still exist. Review Privacy & Security."])
    }
    return result
  }

  /// Return only presence flags for nonempty, documented purpose strings.
  /// Do not load the app, inspect its helpers or follow localization paths.
  static func project(_ id:String,_ data:Data) -> Fields? {
    guard let app = apps[id], (1...limit).contains(data.count) else { return nil }
    var format = PropertyListSerialization.PropertyListFormat.binary
    guard let info = try? PropertyListSerialization.propertyList(from:data,format:&format) as? ObjectMap,
          format == .binary || format == .xml, info["CFBundlePackageType"] as? String == "APPL",
          let identifier = info["CFBundleIdentifier"] as? String, app.identifiers.contains(identifier)
    else { return nil }
    var result = ["manifest":"matched"]
    for purpose in purposes + files {
      for key in purpose.descriptions {
        guard let text = info[key] as? String, !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { continue }
        result[purpose.key] = "declared"
        break
      }
    }
    return result
  }

  static func capture(home:URL) -> [String:Fields] {
    #if os(macOS)
    // CFFIXED_USER_HOME also changes Foundation's default home. A preview
    // can otherwise look like the normal user and touch system applications.
    let environment = ProcessInfo.processInfo.environment
    let isolated = home.standardizedFileURL != FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL ||
      environment["AGENTMETER_TEST_HOME"] != nil || environment["CFFIXED_USER_HOME"] != nil
    return capture(home:home,system:isolated ? nil:URL(fileURLWithPath:"/",isDirectory:true))
    #else
    return [:]
    #endif
  }

  #if os(macOS)
  /// A separate root lets tests supply synthetic system and user copies.
  static func capture(home:URL,system:URL?) -> [String:Fields] {
    var result = [String:Fields]()
    for root in [home,system].compactMap({ $0 }) {
      guard root.isFileURL, root.host?.isEmpty != false, root.user == nil, root.password == nil,
            root.port == nil, root.query == nil, root.fragment == nil,
            root.path.hasPrefix("/"), root.path.utf8.count < 4000, !root.path.utf8.contains(0) else { continue }
      var parts = root.path.split(separator:"/").map(String.init)
      guard !parts.contains("."), !parts.contains("..") else { continue }
      // These two macOS temporary paths have fixed aliases to /private.
      if parts.first == "var" || parts.first == "tmp" { parts.insert("private",at:0) }
      let path = "/" + (parts + ["Applications"]).joined(separator:"/")
      let fd = open(path,O_RDONLY | O_NONBLOCK | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
      guard fd >= 0 else { continue }
      defer { _ = close(fd) }
      for (id,app) in apps {
        for path in app.paths {
          guard let data = manifest(fd,path), let fields = project(id,data) else { continue }
          if let previous = result[id], previous != fields { result[id] = ["manifest":"multiple"] }
          else { result[id] = fields }
        }
      }
    }
    return result
  }

  private static func manifest(_ root:Int32,_ app:String) -> Data? {
    let flags = O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY
    let contents = openat(root,app+"/Contents",flags | O_DIRECTORY)
    guard contents >= 0 else { return nil }
    defer { _ = close(contents) }
    var volume = statfs(), before = stat()
    guard fstatfs(contents,&volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
          fstatat(contents,"Info.plist",&before,AT_SYMLINK_NOFOLLOW) == 0,
          before.st_mode & S_IFMT == S_IFREG, before.st_nlink == 1, before.st_flags & UInt32(SF_DATALESS) == 0,
          before.st_size > 0, before.st_size <= limit else { return nil }
    let file = openat(contents,"Info.plist",flags)
    guard file >= 0 else { return nil }
    defer { _ = close(file) }
    func unchanged() -> Bool {
      var current = stat()
      return fstat(file,&current) == 0 && current.st_mode & S_IFMT == S_IFREG && current.st_nlink == 1 &&
        current.st_ino == before.st_ino && current.st_dev == before.st_dev && current.st_size == before.st_size &&
        current.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec &&
        current.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec
    }
    guard unchanged() else { return nil }
    let handle = FileHandle(fileDescriptor:file,closeOnDealloc:false)
    guard let data = try? handle.read(upToCount:Int(before.st_size)+1),
          data.count == before.st_size, unchanged() else { return nil }
    return data
  }
  #endif
}
