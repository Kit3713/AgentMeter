import Foundation
import AgentMeterCore

/// Only an explicitly confirmed local update can call handoff. A review
/// chooses a package for this installation without opening a network or UI.
enum AppUpdate {
  static let invalid = EngineFailure("No verified newer stable package matches this installation. Check releases again.",2)
  static let integrity = EngineFailure("The downloaded package failed verification. Nothing was opened.",2)
  static let staging = EngineFailure("Could not create a private folder for this update. Check local storage and permissions.",2)
  static let maximum = 192 * 1024 * 1024

  enum Target:CaseIterable {
    case macInstaller, macUser, macCustom, macCLI, windowsInstaller, windowsCLI, linuxImage, linuxCLI

    var suffix:String {
      switch self {
      case .macInstaller: return "macOS-arm64.pkg"
      case .macUser,.macCustom,.macCLI: return "macOS-arm64.zip"
      case .windowsInstaller: return "Windows-x64-Setup.exe"
      case .windowsCLI: return "Windows-x64-CLI.zip"
      case .linuxImage: return "Linux-x86_64.AppImage"
      case .linuxCLI: return "Linux-x86_64-CLI.tar.gz"
      }
    }

    var button:String {
      switch self {
      case .macInstaller: return "Download and open Installer"
      case .macUser,.macCustom: return "Download and show in Finder"
      case .windowsInstaller: return "Download and show in Explorer"
      case .linuxImage: return "Download AppImage"
      case .macCLI,.linuxCLI,.windowsCLI: return "Download CLI package"
      }
    }

    var instruction:String {
      switch self {
      case .macInstaller:
        return "Installer asks before updating /Applications/AgentMeter.app. Quit AgentMeter before completing installation, then reopen it."
      case .macUser:
        return "Quit AgentMeter, move the verified app into ~/Applications to replace your copy, then reopen it."
      case .macCustom:
        return "Quit AgentMeter, replace the app in its current folder with the verified copy, then reopen it."
      case .macCLI:
        return "The Mac CLI ships in AgentMeter.app. Review the verified app, then point your launcher at Contents/Helpers/agentmeter inside it."
      case .windowsInstaller:
        return "Windows Setup is unsigned. Review the Windows warning. Quit AgentMeter before running Setup and restart it afterward."
      case .windowsCLI:
        return "The Windows CLI is unsigned. Review Windows warnings, extract the entire ZIP to a separate folder, then switch your launcher."
      case .linuxImage:
        return "Review the downloaded AppImage, mark it executable and open it after quitting your current copy."
      case .linuxCLI:
        return "Extract the whole CLI package to a separate folder and select its launcher. Managed Linux slots require local manage approve-update and a separate reviewed activate action."
      }
    }
  }

  /// The release installer has a fixed /Applications target. An app kept in
  /// the user's Applications folder must stay a drag-and-drop installation.
  static func macTarget(executable:URL,home:URL,cli:Bool) -> Target {
    let parent = executable.deletingLastPathComponent()
    let contents = parent.deletingLastPathComponent()
    let app = contents.deletingLastPathComponent()
    guard contents.lastPathComponent == "Contents", app.pathExtension == "app",
          ["Helpers","MacOS"].contains(parent.lastPathComponent) else { return cli ? .macCLI : .macCustom }
    if app.path == "/Applications/AgentMeter.app" { return .macInstaller }
    if app.deletingLastPathComponent().path == home.appendingPathComponent("Applications").path { return .macUser }
    return .macCustom
  }

  private static func target(cli:Bool) -> Target? {
    #if os(macOS) && arch(arm64)
    guard let path = Bundle.main.executableURL ?? CommandLine.arguments.first.map({ URL(fileURLWithPath:$0) })
      else { return nil }
    return macTarget(executable:path.standardizedFileURL.resolvingSymlinksInPath(),
                     home:home.standardizedFileURL.resolvingSymlinksInPath(),cli:cli)
    #elseif os(Windows) && arch(x86_64)
    return cli ? .windowsCLI : .windowsInstaller
    #elseif os(Linux) && arch(x86_64)
    return cli ? .linuxCLI : .linuxImage
    #else
    return nil
    #endif
  }

  static func asset(version:String,cli:Bool) -> String? {
    guard let selected = target(cli:cli) else { return nil }
    let name = "AgentMeter-\(version)-\(selected.suffix)"
    return ReleaseHTTP.allowed(version:version,asset:name) ? name : nil
  }

  struct Plan {
    let version:String, asset:String, sha256:String
    let target:Target

    init(version:String,asset:String,sha256:String,target:Target,installed:String = AM_VERSION) throws {
      guard ReleaseHTTP.allowed(version:version,asset:asset), asset == "AgentMeter-\(version)-\(target.suffix)",
            ReleaseVersion.compare(version,installed) == 1, ReleaseCatalog.digest(sha256) else { throw invalid }
      self.version = version
      self.asset = asset
      self.sha256 = sha256
      self.target = target
    }

    var review:ObjectMap {
      let checks:String
      switch target {
      case .macInstaller,.macUser,.macCustom,.macCLI: checks = "Checks SHA-256, the AgentMeter Developer ID and Gatekeeper approval."
      default: checks = "Checks SHA-256 against the official GitHub release."
      }
      return ["title":"Update AgentMeter to \(version)", "version":version, "asset":asset,
              "action":target.button,"detail":"\(checks) \(target.instruction) Your current copy stays open."]
    }
  }

  private static func selected(_ version:String,_ asset:String,_ sha256:String) throws -> Plan {
    let executable = Bundle.main.executableURL?.lastPathComponent
    let command = executable == "agentmeter" || executable?.lowercased() == "agentmeter.exe"
    for cli in [command,!command] {
      if let destination = target(cli:cli), asset == "AgentMeter-\(version)-\(destination.suffix)" {
        return try Plan(version:version,asset:asset,sha256:sha256,target:destination)
      }
    }
    throw invalid
  }

  static func review(version:String,asset:String,sha256:String) throws -> ObjectMap {
    try selected(version,asset,sha256).review
  }

  static func handoff(version:String,asset:String,sha256:String) throws -> ObjectMap {
    let plan = try selected(version,asset,sha256)
    guard !StorageDevices.isolated else { throw invalid }
    return try stage(plan,root:support,download:{ file in
      try ReleaseHTTP.download(version:version,asset:asset,to:file)
    },verify:verifyPlatform,present:present)
  }

  static func checksum(_ file:URL) throws -> String {
    guard let info = IndexMetadata(file.path), info.kind == .file, (1...maximum).contains(info.length),
          let attrs = try? fm.attributesOfItem(atPath:file.path), ((attrs[.referenceCount] as? NSNumber)?.intValue ?? 1) == 1,
          let data = try? Data(contentsOf:file,options:.mappedIfSafe), data.count == info.length else { throw integrity }
    var output = [UInt8](repeating:0,count:32)
    let ok = data.withUnsafeBytes { ptr in
      am_update_sha256(ptr.bindMemory(to:UInt8.self).baseAddress,ptr.count,&output,32)
    }
    guard ok == 1, IndexMetadata(file.path) == info else { throw integrity }
    return output.map { String(format:"%02x",$0) }.joined()
  }

  /// Test seams are local closures. No caller can pass a URL, executable,
  /// script or save destination through the CLI or the Fleet protocol.
  static func stage(_ plan:Plan,root:URL,download:(URL) throws -> Void,
                    verify:(Plan,URL) throws -> URL,present:(Target,URL) throws -> String) throws -> ObjectMap {
    let directory = root.appendingPathComponent("updates",isDirectory:true)
    let folder = directory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    do {
      try IndexDatabase.ensureDirectory(root)
      try IndexDatabase.ensureDirectory(directory)
      guard IndexMetadata(root.path)?.kind == .directory, IndexMetadata(directory.path)?.kind == .directory else { throw staging }
      #if os(Windows)
      try fm.createDirectory(at:folder,withIntermediateDirectories:false)
      #else
      try fm.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
      #endif
    } catch { throw staging }
    var keep = false
    defer { if !keep { try? fm.removeItem(at:folder) } }
    let partial = folder.appendingPathComponent("package.download")
    let file = folder.appendingPathComponent(plan.asset)
    do { try download(partial) }
    catch { throw ReleaseHTTP.unavailable }
    guard try checksum(partial) == plan.sha256 else { throw integrity }
    do {
      #if !os(Windows)
      try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:partial.path)
      #endif
      try fm.moveItem(at:partial,to:file)
    } catch { throw staging }
    guard let downloaded = IndexMetadata(file.path), downloaded.kind == .file else { throw integrity }
    let verified = try verify(plan,file)
    let app = [.macUser,.macCustom,.macCLI].contains(plan.target)
    guard verified.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path,
          let info = IndexMetadata(verified.path) else { throw integrity }
    if app {
      guard verified.lastPathComponent == "AgentMeter.app", info.kind == .directory else { throw integrity }
    } else {
      guard verified == file, info.kind == .file, info.inode == downloaded.inode,
            info.length == downloaded.length else { throw integrity }
      // Windows updates the file timestamp when the Internet zone is
      // attached. Revalidate the actual contents after a metadata change.
      if info.mtime != downloaded.mtime, try checksum(verified) != plan.sha256 { throw integrity }
    }
    // Once verified, keep the package available even if Finder, Explorer
    // or Installer is unavailable in the current login session.
    keep = true
    let result = (try? present(plan.target,verified)) ?? "downloaded"
    let title = result == "installer-opened" ? "Installer opened" : "AgentMeter \(plan.version) verified"
    return ["title":title,"detail":plan.target.instruction,"version":plan.version,"asset":plan.asset,
            "action":result,"path":verified.path,"verified":true]
  }
}
