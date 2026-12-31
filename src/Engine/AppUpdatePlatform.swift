import Foundation
#if os(macOS)
import CoreServices
#elseif os(Windows)
import WinSDK
#endif

extension AppUpdate {
  static let macTeam = "GLJ8P67KD7"
  static let bundleID = "io.github.kit3713.AgentMeter"

  static func verifiedInstallerLeaf(_ signature:String) -> Bool {
    // The first entry in pkgutil's verified chain is the actual signer.
    guard signature.utf8.count <= 65536, let leaf = signature.split(whereSeparator:\.isNewline)
      .map({ $0.trimmingCharacters(in:.whitespaces) }).first(where:{ $0.hasPrefix("1. ") })
    else { return false }
    return leaf.hasPrefix("1. Developer ID Installer: ") && leaf.hasSuffix("(\(macTeam))")
  }

  /// The signed release archive is produced with ditto --keepParent. Bound
  /// the expansion and reject links, alternate roots and ambiguous paths
  /// before extracting into the new, private directory.
  static func checkedArchive(_ listing:String) -> Bool {
    guard listing.utf8.count <= 65_536 else { return false }
    let lines = listing.split(whereSeparator:\.isNewline)
    guard (4...131).contains(lines.count), lines[0].hasPrefix("Archive:"),
          lines[1].hasPrefix("Zip file size:"),
          lines[1].split(separator:" ").last.flatMap({ Int($0) }) == lines.count-3,
          lines.last?.hasPrefix("\(lines.count-3) files,") == true else { return false }
    var paths = Set<String>(), bytes = 0
    for item in lines.dropFirst(2).dropLast() {
      let fields = item.split(whereSeparator:\.isWhitespace)
      guard fields.count == 10, fields[2] == "unx", fields[0].first == "-" || fields[0].first == "d",
            let size = Int(fields[3]), (0...maximum).contains(size) else { return false }
      let name = String(fields[9])
      guard name.hasPrefix("AgentMeter.app/"), name.utf8.count <= 255,
            name.hasSuffix("/") == (fields[0].first == "d"), !name.contains("//"),
            !name.split(separator:"/").contains(where:{ $0 == "." || $0 == ".." }),
            name.range(of:#"\A[A-Za-z0-9._/-]+\z"#,options:.regularExpression) != nil,
            paths.insert(name.lowercased()).inserted else { return false }
      bytes += size
      if bytes > maximum*2 { return false }
    }
    return ["contents/info.plist","contents/macos/agentmeter","contents/helpers/agentmeter"]
      .allSatisfy { paths.contains("agentmeter.app/"+$0) }
  }

  static func verifyPlatform(_ plan:Plan,_ package:URL) throws -> URL {
    try validate(plan,package,resume:false)
  }

  static func verifySaved(_ plan:Plan,_ package:URL) throws -> URL {
    try validate(plan,package,resume:true)
  }

  private static func validate(_ plan:Plan,_ package:URL,resume:Bool) throws -> URL {
    #if os(macOS)
    do {
      try quarantine(package,plan:plan)
      if plan.target == .macInstaller {
        let signature = try utility("/usr/sbin/pkgutil",["--check-signature",package.path],capture:true)
        guard verifiedInstallerLeaf(signature) else { throw integrity }
        try assess("install",package)
        return package
      }
      guard [.macUser,.macCustom,.macCLI].contains(plan.target) else { throw invalid }
      try preflightZip(package)
      let folder = package.deletingLastPathComponent()
      // Keep the checked archive for future digest verification. A later
      // review must never extract over an existing or moved application.
      if !resume { try utility("/usr/bin/ditto",["-x","-k","--qtn","--noacl",package.path,folder.path]) }
      let app = folder.appendingPathComponent("AgentMeter.app",isDirectory:true)
      try checkBundle(app,version:plan.version)
      try quarantine(app,plan:plan)
      let team = #"anchor apple generic and certificate leaf[subject.OU] = "\#(macTeam)" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"#
      try utility("/usr/bin/codesign",["--verify","--strict","--deep",app.path])
      try utility("/usr/bin/codesign",["--verify","--strict","-R","=\(team) and identifier \"\(bundleID)\"",app.path])
      let cli = app.appendingPathComponent("Contents/Helpers/agentmeter")
      try utility("/usr/bin/codesign",["--verify","--strict","-R","="+team,cli.path])
      try assess("execute",app)
      return app
    } catch {
      throw EngineFailure("The package failed the AgentMeter Developer ID, app bundle or Gatekeeper check. Nothing was opened.",2)
    }
    #elseif os(Windows)
    try markInternetSource(package,resume:resume)
    return package
    #elseif os(Linux)
    return package
    #else
    throw invalid
    #endif
  }

  static func present(_ target:Target,_ file:URL) throws -> String {
    #if os(macOS)
    if target == .macInstaller {
      try utility("/usr/bin/open",["-b","com.apple.installer",file.path])
      return "installer-opened"
    }
    if target == .macUser || target == .macCustom {
      try utility("/usr/bin/open",["-R",file.path])
      return "revealed"
    }
    #elseif os(Windows)
    if target == .windowsInstaller {
      var folder = [WCHAR](repeating:0,count:32768)
      let capacity = UINT(folder.count)
      let length = Int(GetWindowsDirectoryW(&folder,capacity))
      guard length > 0 && length < folder.count else { throw staging }
      let root = URL(fileURLWithPath:String(decoding:folder.prefix(length),as:UTF16.self),isDirectory:true)
      let task = Process()
      task.executableURL = root.appendingPathComponent("explorer.exe")
      task.arguments = ["/select,",file.path]
      try task.run()
      return "revealed"
    }
    #elseif os(Linux)
    let environment = ProcessInfo.processInfo.environment
    if target == .linuxImage, environment["DISPLAY"] != nil || environment["WAYLAND_DISPLAY"] != nil {
      let task = Process()
      task.executableURL = URL(fileURLWithPath:"/usr/bin/xdg-open")
      task.arguments = [file.deletingLastPathComponent().path]
      task.standardInput = FileHandle.nullDevice
      task.standardOutput = FileHandle.nullDevice
      task.standardError = FileHandle.nullDevice
      try task.run()
      return "revealed"
    }
    #endif
    return "downloaded"
  }

  #if os(macOS)
  static func preflightZip(_ package:URL) throws {
    let manifest = try utility("/usr/bin/zipinfo",["-l",package.path],capture:true)
    guard checkedArchive(manifest) else { throw integrity }
  }

  private static func quarantine(_ file:URL,plan:Plan) throws {
    var info = URLResourceValues()
    info.quarantineProperties = [
      kLSQuarantineTypeKey as String:kLSQuarantineTypeWebDownload,
      kLSQuarantineAgentNameKey as String:"AgentMeter",
      kLSQuarantineDataURLKey as String:URL(string:"https://github.com/Kit3713/AgentMeter/releases/download/v\(plan.version)/\(plan.asset)")!
    ]
    var item = file
    try item.setResourceValues(info)
    item.removeAllCachedResourceValues()
    guard try item.resourceValues(forKeys:[.quarantinePropertiesKey]).quarantineProperties != nil else { throw integrity }
  }

  private static func checkBundle(_ app:URL,version:String) throws {
    guard IndexMetadata(app.path)?.kind == .directory else { throw integrity }
    var count = 0, bytes = 0
    var directories = [app]
    while let directory = directories.popLast() {
      for child in try fm.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil) {
        count += 1
        guard count <= 128, let info = IndexMetadata(child.path) else { throw integrity }
        switch info.kind {
        case .directory: directories.append(child)
        case .file:
          guard (0...maximum).contains(info.length) else { throw integrity }
          bytes += info.length
          guard bytes <= maximum*2 else { throw integrity }
        case .ignored: throw integrity
        }
      }
    }
    let manifest = app.appendingPathComponent("Contents/Info.plist")
    guard let info = IndexMetadata(manifest.path), (1...262144).contains(info.length),
          let details = try PropertyListSerialization.propertyList(from:Data(contentsOf:manifest),format:nil) as? ObjectMap,
          details["CFBundleIdentifier"] as? String == bundleID, details["CFBundleExecutable"] as? String == "AgentMeter",
          details["CFBundleShortVersionString"] as? String == version else { throw integrity }
  }

  private static func assess(_ type:String,_ url:URL) throws {
    try utility("/usr/sbin/spctl",["--assess","--type",type,"--ignore-cache","--no-cache",url.path])
  }

  /// Only fixed OS tools are called, with separate arguments. Capture the
  /// small signature and archive inventories privately, never in CLI logs.
  private final class Output:@unchecked Sendable {
    let pipe = Pipe()
    let done = DispatchSemaphore(value:0)
    var text:String?

    func start() {
      DispatchQueue.global(qos:.utility).async { [self] in
        let handle = pipe.fileHandleForReading
        defer { try? handle.close(); done.signal() }
        var data = Data()
        do {
          while let chunk = try handle.read(upToCount:8192), !chunk.isEmpty {
            guard data.count + chunk.count <= 65536 else { return }
            data.append(chunk)
          }
          text = String(data:data,encoding:.utf8)
        } catch { return }
      }
    }
  }

  @discardableResult
  private static func utility(_ executable:String,_ args:[String],capture:Bool = false) throws -> String {
    let task = Process()
    task.executableURL = URL(fileURLWithPath:executable)
    task.arguments = args
    task.environment = ["PATH":"/usr/bin:/bin:/usr/sbin:/sbin","LC_ALL":"C","HOME":home.path]
    task.standardInput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    let output = capture ? Output() : nil
    if let output { task.standardOutput = output.pipe }
    else { task.standardOutput = FileHandle.nullDevice }
    let done = DispatchSemaphore(value:0)
    task.terminationHandler = { _ in done.signal() }
    let deadline = DispatchTime.now()+45
    try task.run()
    output?.start()
    guard done.wait(timeout:deadline) == .success else {
      if task.isRunning { task.terminate() }
      throw integrity
    }
    guard task.terminationStatus == 0 else { throw integrity }
    guard let output else { return "" }
    guard output.done.wait(timeout:deadline) == .success, let text = output.text else { throw integrity }
    return text
  }
  #elseif os(Windows)
  private static func markInternetSource(_ file:URL,resume:Bool) throws {
    // A direct HTTPS download must retain Windows' normal internet-file
    // checks. Never execute the unsigned installer from this process.
    let failure = EngineFailure("Windows could not mark this file as an internet download. Use your browser to download the release.",2)
    let stream = file.path + ":Zone.Identifier"
    let zone = Data("[ZoneTransfer]\r\nZoneId=3\r\n".utf8)
    if !resume {
      let handle = stream.withCString(encodedAs:UTF16.self) {
        CreateFileW($0,DWORD(GENERIC_WRITE),0,nil,DWORD(CREATE_NEW),DWORD(FILE_ATTRIBUTE_NORMAL),nil)
      }
      guard let handle, handle != INVALID_HANDLE_VALUE else { throw failure }
      var written:DWORD = 0
      let ok = zone.withUnsafeBytes { ptr in
        WriteFile(handle,ptr.baseAddress,DWORD(ptr.count),&written,nil)
      }
      let complete = ok && written == DWORD(zone.count) && FlushFileBuffers(handle)
      CloseHandle(handle)
      guard complete else { throw failure }
    }
    let reader = stream.withCString(encodedAs:UTF16.self) {
      CreateFileW($0,DWORD(GENERIC_READ),DWORD(FILE_SHARE_READ),nil,DWORD(OPEN_EXISTING),DWORD(FILE_ATTRIBUTE_NORMAL),nil)
    }
    guard let reader, reader != INVALID_HANDLE_VALUE else { throw failure }
    defer { CloseHandle(reader) }
    var check = Data(count:zone.count+1), count:DWORD = 0
    let valid = check.withUnsafeMutableBytes { ptr in
      ReadFile(reader,ptr.baseAddress,DWORD(ptr.count),&count,nil)
    }
    guard valid, count == DWORD(zone.count), check.prefix(zone.count) == zone else { throw failure }
  }
  #endif
}
