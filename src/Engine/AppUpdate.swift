import Foundation
import AgentMeterCore

/// Only an explicitly confirmed local update can call handoff. A review
/// chooses a package for this installation without opening a network or UI.
enum AppUpdate {
  static let invalid = EngineFailure("No verified newer stable package matches this installation. Check releases again.",2)
  static let integrity = EngineFailure("The downloaded package failed verification. Nothing was opened.",2)
  static let staging = EngineFailure("Could not create a private folder for this update. Check local storage and permissions.",2)
  static let maximum = 192 * 1024 * 1024

  enum Target:String,CaseIterable,Codable,Sendable {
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
    var unpacked:Bool { self == .macUser || self == .macCustom || self == .macCLI }
    var resumeButton:String {
      switch self {
      case .macInstaller: return "Verify and open Installer"
      case .macUser,.macCustom: return "Verify and show in Finder"
      case .windowsInstaller: return "Verify and show in Explorer"
      case .linuxImage: return "Verify and show AppImage"
      default: return "Verify saved package"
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

  static func target(cli:Bool) -> Target? {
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
              "action":target.button,"detail":"\(checks) The download leaves AgentMeter open. \(target.instruction)"]
    }
  }

  static func selected(_ version:String,_ asset:String,_ sha256:String,asCLI:Bool) throws -> Plan {
    guard let destination = target(cli:asCLI) else { throw invalid }
    return try Plan(version:version,asset:asset,sha256:sha256,target:destination)
  }

  static func review(version:String,asset:String,sha256:String) throws -> ObjectMap {
    // Compatibility for the read-only asset preview. A handoff always uses
    // the actual invocation context, including the CLI inside a Mac app.
    if let preview = try? selected(version,asset,sha256,asCLI:true) { return preview.review }
    return try selected(version,asset,sha256,asCLI:false).review
  }

  static func handoff(version:String,asset:String,sha256:String,now:Int = epoch()) throws -> ObjectMap {
    let plan = try selected(version,asset,sha256,asCLI:UpdateCommand.cli)
    guard !StorageDevices.isolated else { throw invalid }
    let history = AppUpdateActivity(root:support,target:plan.target)
    if let existing = try history.match(plan,now:now) {
      return try history.resume(existing.id,plan:plan,now:now,verify:verifySaved,present:present)
    }
    return try stage(plan,root:support,now:now,download:{ file in
      try ReleaseHTTP.download(version:version,asset:asset,to:file)
    },verify:verifyPlatform,present:present)
  }

  static func checksum(_ file:URL) throws -> String {
    guard let info = IndexMetadata(file.path), info.kind == .file, (1...maximum).contains(info.length),
          let attrs = try? fm.attributesOfItem(atPath:file.path), ((attrs[.referenceCount] as? NSNumber)?.intValue ?? 1) == 1,
          let data = try? Data(contentsOf:file,options:.mappedIfSafe), data.count == info.length else { throw integrity }
    let digest = try checksum(data)
    guard IndexMetadata(file.path) == info else { throw integrity }
    return digest
  }

  static func checksum(_ data:Data) throws -> String {
    var output = [UInt8](repeating:0,count:32)
    let ok = data.withUnsafeBytes { ptr in
      am_update_sha256(ptr.bindMemory(to:UInt8.self).baseAddress,ptr.count,&output,32)
    }
    guard ok == 1 else { throw integrity }
    return output.map { String(format:"%02x",$0) }.joined()
  }

  /// Test seams are local closures. No caller can pass a URL, executable,
  /// script or save destination through the CLI or the Fleet protocol.
  static func stage(_ plan:Plan,root:URL,now:Int = epoch(),download:(URL) throws -> Void,
                    verify:(Plan,URL) throws -> URL,present:(Target,URL) throws -> String) throws -> ObjectMap {
    let directory = root.appendingPathComponent("updates",isDirectory:true)
    let folder = directory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    let original:String
    do {
      try IndexDatabase.ensureDirectory(root)
      _ = try AppUpdateFiles.identity(root,directory:true)
      try IndexDatabase.ensureDirectory(directory)
      _ = try AppUpdateFiles.identity(directory,directory:true)
      #if os(Windows)
      try fm.createDirectory(at:folder,withIntermediateDirectories:false)
      #else
      try fm.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
      #endif
      original = try AppUpdateFiles.identity(folder,directory:true)
    } catch { throw staging }
    func sameFolder() -> Bool {
      (try? AppUpdateFiles.identity(root,directory:true)) != nil &&
        (try? AppUpdateFiles.identity(directory,directory:true)) != nil &&
        (try? AppUpdateFiles.identity(folder,directory:true)) == original
    }
    var keep = false
    defer { if !keep && sameFolder() { try? fm.removeItem(at:folder) } }
    let partial = folder.appendingPathComponent("package.download")
    let file = folder.appendingPathComponent(plan.asset)
    do { try download(partial) }
    catch { throw ReleaseHTTP.unavailable }
    guard sameFolder(), try checksum(partial) == plan.sha256 else { throw integrity }
    do {
      #if !os(Windows)
      try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:partial.path)
      #endif
      try fm.moveItem(at:partial,to:file)
    } catch { throw staging }
    guard sameFolder(), let downloaded = IndexMetadata(file.path), downloaded.kind == .file else { throw integrity }
    let originalFile = try AppUpdateFiles.identity(file)
    let verified = try verify(plan,file)
    let app = plan.target.unpacked
    guard sameFolder(), try AppUpdateFiles.identity(file) == originalFile,
          verified.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path,
          let info = IndexMetadata(verified.path) else { throw integrity }
    if app {
      guard verified.lastPathComponent == "AgentMeter.app", info.kind == .directory else { throw integrity }
    } else {
      guard verified == file, info.kind == .file, info.inode == downloaded.inode,
            info.length == downloaded.length else { throw integrity }
      // Windows can update the timestamp when its Internet zone is attached.
      // Recording the receipt always checks the bytes again after this step.
    }
    let history = AppUpdateActivity(root:root,target:plan.target)
    let result = try history.record(plan,folder:folder,at:now,present:present)
    keep = true
    return result
  }
}
