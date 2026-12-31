#if os(macOS)
import Darwin
import Foundation

/// Google distributes a signed, unversioned executable. Its Go build may
/// say "(devel)" and the embedded changelog can lag behind the release.
/// Only an explicit inventory recheck may ask it for its version. A managed
/// check also requires administrator, Insights and tool-update grants.
/// https://antigravity.google/docs/cli/reference/
enum AppleAgyVersion {
  struct Identity:Codable,Equatable {
    let device:dev_t, inode:ino_t, size:off_t, changed:Int, nanoseconds:Int

    init(_ info:stat) {
      device = info.st_dev
      inode = info.st_ino
      size = info.st_size
      changed = info.st_ctimespec.tv_sec
      nanoseconds = info.st_ctimespec.tv_nsec
    }
  }

  struct Receipt:Codable {
    let file:Identity, version:String, checked:Int

    func value(for identity:Identity,at now:Int) -> String? {
      guard file == identity, (1...4_102_444_800).contains(now),
            checked > now-86400, checked <= now+5,
            AppleAgyVersion.parse(Data(version.utf8)) == version else { return nil }
      return version
    }
  }

  static func parse(_ data:Data) -> String? {
    guard (5...24).contains(data.count), var value = String(data:data,encoding:.utf8) else { return nil }
    if value.last == "\n" || value.last == "\r\n" { value.removeLast() }
    guard DeveloperTools.version(value) == value, value.split(separator:".").count == 3 else { return nil }
    return value
  }

  private static var file:URL { support.appendingPathComponent("agy-version.json") }

  /// This receipt is display evidence only. Inventory and update approval
  /// must still check the pinned file and the developer's signing identity.
  static func cached(_ info:stat,at now:Int) -> String? {
    guard let data = HubRole.limited(file,1024), let item = try? JSONDecoder().decode(Receipt.self,from:data)
    else { return nil }
    return item.value(for:Identity(info),at:now)
  }

  static func requested(_ query:DeveloperCheckOptions) -> Bool {
    query.machine == nil && query.inspectAgy
  }

  static func recheck() {
    guard !StorageDevices.isolated, home.standardizedFileURL == EngineContext.defaultHome.standardizedFileURL,
          getuid() != 0, getuid() == geteuid(),
          let tool = AppleToolInventory.signedCandidate("agy",home:home) else { return }
    let path = tool.executable.path
    let descriptor = open(path,O_EVTONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { return }
    defer { _ = close(descriptor) }
    var initial = stat(), after = stat(), current = stat()
    guard fstat(descriptor,&initial) == 0,
          AppleToolInventory.verifiedUpdater("agy",home:home,installed:tool.release) == tool.executable,
          lstat(path,&current) == 0, Identity(current) == Identity(initial),
          let version = restrictedVersion(path),
          fstat(descriptor,&after) == 0, Identity(after) == Identity(initial),
          lstat(path,&current) == 0, Identity(current) == Identity(initial) else { return }
    let item = Receipt(file:Identity(initial),version:version,checked:epoch())
    if let data = try? JSONEncoder().encode(item) { try? HubRole.write(data,file) }
  }

  // No fallback to an unrestricted invocation. The signed CLI gets an
  // empty working directory and no writable files, network or child tools.
  private static let profile = """
    (version 1)
    (deny default)
    (import "dyld-support.sb")
    (allow mach-bootstrap)
    (allow file-read-metadata (literal "/") (literal "/private") (literal "/private/tmp"))
    (allow file-read* (subpath "/usr/share") (subpath "/private/var/db/timezone"))
    (allow file-read* file-map-executable (literal (param "TOOL")) (subpath "/System/Library")
           (subpath "/usr/lib") (subpath "/private/var/db/dyld"))
    (allow file-read* (literal "/dev/null") (literal "/dev/random") (literal "/dev/urandom") (subpath (param "TMP")))
    (allow process-exec (literal (param "TOOL")))
    (allow sysctl-read)
    (allow signal (target self))
    """

  private static func restrictedVersion(_ tool:String) -> String? {
    let temporary = "/private/tmp/agentmeter-version-" + UUID().uuidString
    guard mkdir(temporary,0o700) == 0 else { return nil }
    defer { _ = rmdir(temporary) }
    let runner = "/usr/bin/sandbox-exec"
    let arguments = [runner,"-D","TOOL="+tool,"-D","TMP="+temporary,"-p",profile,tool,"--version"]
    let environment = ["HOME="+temporary,"TMPDIR="+temporary,"PATH=/usr/bin:/bin","LANG=C","AGY_CLI_DISABLE_AUTO_UPDATE=true"]

    var ends:[Int32] = [-1,-1]
    guard pipe(&ends) == 0 else { return nil }
    defer { _ = close(ends[0]); _ = close(ends[1]) }
    let devnull = open("/dev/null",O_RDWR | O_CLOEXEC)
    guard devnull >= 0 else { return nil }
    defer { _ = close(devnull) }
    var actions:posix_spawn_file_actions_t?, attrs:posix_spawnattr_t?
    guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
    defer { posix_spawn_file_actions_destroy(&actions) }
    guard posix_spawnattr_init(&attrs) == 0 else { return nil }
    defer { posix_spawnattr_destroy(&attrs) }
    guard ends[0] > 2, ends[1] > 2, devnull > 2,
          fcntl(ends[0],F_SETFL,O_NONBLOCK) == 0,
          posix_spawnattr_setflags(&attrs,Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0,
          posix_spawn_file_actions_adddup2(&actions,devnull,STDIN_FILENO) == 0,
          posix_spawn_file_actions_adddup2(&actions,ends[1],STDOUT_FILENO) == 0,
          posix_spawn_file_actions_adddup2(&actions,devnull,STDERR_FILENO) == 0 else { return nil }
    #if compiler(>=6.2)
    if #available(macOS 26.0,*) {
      guard posix_spawn_file_actions_addchdir(&actions,temporary) == 0 else { return nil }
    } else {
      guard posix_spawn_file_actions_addchdir_np(&actions,temporary) == 0 else { return nil }
    }
    #else
    guard posix_spawn_file_actions_addchdir_np(&actions,temporary) == 0 else { return nil }
    #endif

    var argv = arguments.map { strdup($0) }, envp = environment.map { strdup($0) }
    defer { for item in argv + envp { free(item) } }
    guard !argv.contains(nil), !envp.contains(nil) else { return nil }
    argv.append(nil)
    envp.append(nil)
    var pid:pid_t = -1
    guard posix_spawn(&pid,runner,&actions,&attrs,&argv,&envp) == 0, pid > 1 else { return nil }
    // Wait only on this child. An unreaped child owns its PID even when it
    // exits between the nonblocking wait and the timeout signal.
    var status:Int32 = 0
    let end = ProcessInfo.processInfo.systemUptime + 2
    while true {
      let observed = waitpid(pid,&status,WNOHANG)
      if observed == pid { break }
      if observed < 0 {
        if errno == EINTR { continue }
        return nil
      }
      if ProcessInfo.processInfo.systemUptime >= end {
        if kill(pid,SIGKILL) == 0 {
          while waitpid(pid,&status,0) < 0 && errno == EINTR {}
        }
        return nil
      }
      usleep(10_000)
    }
    guard status == 0 else { return nil }
    var output = [UInt8](repeating:0,count:128)
    let count = read(ends[0],&output,128)
    guard count > 0, count < 128 else { return nil }
    return parse(Data(output.prefix(count)))
  }
}
#endif
