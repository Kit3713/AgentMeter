import Foundation
import AgentMeterCore
#if os(Linux)
import Glibc
#elseif os(macOS)
import Darwin
#endif

/// Only aliases are displayable. No record in this catalog conveys permission
/// to resolve, connect, enroll a target or include it in a fleet total.
struct DiscoveryCatalog {
  enum State: String { case available, partial, unavailable, denied }
  static let service = "_agentmeter._tcp."
  static let domain = "local."
  static let maximum = 64
  var state:State = .available
  private var aliases = [String:[String:String]]()
  private(set) var ignored = 0

  var names:[String] {
    guard state == .available || state == .partial else { return [] }
    return aliases.keys.sorted().compactMap { aliases[$0]?.values.min() }
  }

  private static func qualified(_ name:String) -> String {
    name.lowercased() + (name.hasSuffix(".") ? "" : ".")
  }

  mutating func observe(_ name:String, added:Bool, channel:String = "", type:String = service,
                        scope:String = domain) {
    guard state != .unavailable && state != .denied else { return }
    guard name.utf8.count <= 32, MachineReport.validName(name),
          type.utf8.count <= 64, scope.utf8.count <= 64, channel.utf8.count <= 64,
          Self.qualified(type) == Self.service, Self.qualified(scope) == Self.domain else {
      ignored += 1
      return
    }
    let key = name.lowercased()
    if !added {
      aliases[key]?[channel] = nil
      if aliases[key]?.isEmpty == true { aliases[key] = nil }
      return
    }
    guard aliases.count < Self.maximum || aliases[key] != nil,
          (aliases[key]?.count ?? 0) < 8 || aliases[key]?[channel] != nil else {
      state = .partial
      return
    }
    aliases[key,default:[:]][channel] = name
  }

  /// Windows reports PTR targets. The optional trailing dot denotes the DNS root.
  mutating func pointer(_ target:String, added:Bool) {
    let suffix = "." + Self.service + Self.domain
    guard target.utf8.count <= 80, Self.qualified(target).hasSuffix(suffix) else { ignored += 1; return }
    let qualified = target.hasSuffix(".") ? target : target + "."
    observe(String(qualified.dropLast(suffix.count)),added:added)
  }

  /// Avahi --parsable emits add/remove, interface, address family, label,
  /// service type and domain. A removal on one interface does not conceal a
  /// still-present announcement on another. Never request resolution.
  mutating func avahi(_ line:Substring) {
    guard line.utf8.count <= 512 else { ignored += 1; return }
    let fields = line.split(separator:";",omittingEmptySubsequences:false)
    guard fields.count == 6, fields[0] == "+" || fields[0] == "-", !fields[1].isEmpty,
          fields[2] == "IPv4" || fields[2] == "IPv6",
          let alias = Self.decodeLabel(fields[3]) else { ignored += 1; return }
    observe(alias,added:fields[0] == "+",channel:String(fields[1])+";"+String(fields[2]),
            type:String(fields[4]),scope:String(fields[5]))
  }

  private static func decodeLabel(_ text:Substring) -> String? {
    guard text.utf8.count <= 128 else { return nil }
    var bytes = [UInt8](), it = text.utf8.makeIterator()
    while let n = it.next() {
      if n == 92 {
        var value = 0
        for _ in 0..<3 {
          guard let c = it.next(), (48...57).contains(c) else { return nil }
          value = value*10 + Int(c-48)
        }
        guard value < 128 else { return nil }
        bytes.append(UInt8(value))
      } else { bytes.append(n) }
    }
    return String(bytes:bytes,encoding:.ascii)
  }

  static func errorState(_ codes:[Int]) -> State {
    // DNSServiceErrorType PolicyDenied and NoAuth.
    codes.contains(where:{ $0 == -65570 || $0 == -65555 }) ? .denied : .unavailable
  }

  static func failed(_ state:State) -> Self {
    var catalog = Self()
    catalog.state = state
    return catalog
  }
}

enum DiscoveryCommand {
  static let help = """
    agentmeter discover [--seconds 1..5] [--json]
    Browse only AgentMeter names advertised on this local link for up to three
    seconds by default. Use on a trusted private network. Names are unverified.
    No address lookup, report retrieval, SSH connection or enrollment follows.
    An empty available result means no matching names were observed. A denied,
    unavailable or partial result cannot establish whether reporters are present.
    """

  static func run(_ args:[String], now:Int) throws -> [String:Any] {
    try run(args,now:now) { seconds in
      // The isolated test profile never starts an OS browse, including in GUI tests.
      guard ProcessInfo.processInfo.environment["AGENTMETER_TEST_HOME"] == nil else {
        return ("isolated", .failed(.unavailable))
      }
      #if os(macOS)
      return ("Bonjour", BonjourDiscovery().browse(seconds))
      #elseif os(Linux)
      return ("Avahi", avahi(seconds))
      #elseif os(Windows)
      return ("Windows DNS-SD", windows(seconds))
      #else
      return ("unsupported", .failed(.unavailable))
      #endif
    }
  }

  static func run(_ args:[String], now:Int, using browse:(Int) -> (String,DiscoveryCatalog)) throws -> [String:Any] {
    var options = args
    if let i = options.firstIndex(of:"--json") { options.remove(at:i) }
    let seconds:Int
    if options.isEmpty { seconds = 3 }
    else if options.count == 2, options[0] == "--seconds", let value = Int(options[1]),
            (1...5).contains(value) { seconds = value }
    else { throw EngineFailure(help) }
    let (backend, result) = browse(seconds)
    let names = result.names
    let note:String
    switch result.state {
    case .available: note = names.isEmpty ? "No nearby reporter names observed." : "Unverified aliases. Confirm each computer independently."
    case .partial: note = "Some results may be missing. Verify names independently."
    case .denied: note = "Local network access was denied. Review system permissions."
    case .unavailable:
      note = backend == "Avahi" ? "Local discovery unavailable. Check Avahi and avahi-browse."
        : "Local discovery unavailable. You can still use a shared folder."
    }
    return ["schema":1,"state":result.state.rawValue,"backend":backend,
            "service":DiscoveryCatalog.service+DiscoveryCatalog.domain,
            "at":now,"seconds":seconds,"count":names.count,"names":names,"ignored":result.ignored,
            "trusted":false,"note":note]
  }

  static func text(_ result:[String:Any]) -> String {
    let backend = result["backend"] as? String ?? "DNS-SD"
    let note = result["note"] as? String ?? "Local discovery unavailable."
    let names = result["names"] as? [String] ?? []
    return ([backend + " · " + note] + names).joined(separator:"\n")
  }

  #if os(Windows)
  private static func windows(_ seconds:Int) -> DiscoveryCatalog {
    var events = [AMDiscoveryRecord](repeating:AMDiscoveryRecord(),count:256)
    var count:Int32 = 0
    let status = am_discovery_windows(Int32(seconds),&events,256,&count)
    guard status == 0 || status == 1, (0...256).contains(count) else {
      return .failed(status == 3 ? .denied : .unavailable)
    }
    var catalog = DiscoveryCatalog()
    for event in events.prefix(Int(count)) {
      let target = withUnsafeBytes(of:event.target) { String(decoding:$0.prefix { $0 != 0 },as:UTF8.self) }
      catalog.pointer(target,added:event.added != 0)
    }
    if status == 1 { catalog.state = .partial }
    return catalog
  }
  #endif

  #if os(Linux)
  private static func avahi(_ seconds:Int) -> DiscoveryCatalog {
    let path = "/usr/bin/avahi-browse"
    guard fm.isExecutableFile(atPath:path) else { return .failed(.unavailable) }
    let browser = Process(), output = Pipe()
    browser.executableURL = URL(fileURLWithPath:path)
    browser.arguments = ["--parsable","--no-db-lookup","--terminate","--domain=local","_agentmeter._tcp"]
    browser.standardOutput = output
    browser.standardError = FileHandle.nullDevice
    browser.standardInput = FileHandle.nullDevice
    browser.environment = ["LANG":"C","PATH":"/usr/bin:/bin"]
    do { try browser.run() } catch { return .failed(.unavailable) }
    let pipe = output.fileHandleForReading
    defer {
      if browser.isRunning { browser.terminate() }
      try? pipe.close()
    }
    let deadline = ProcessInfo.processInfo.systemUptime + Double(seconds)
    let result = readAvahi(pipe,until:deadline)
    if result.state != .partial {
      while browser.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
        Thread.sleep(forTimeInterval:0.005)
      }
      if browser.isRunning || browser.terminationStatus != 0 { return .failed(.unavailable) }
    }
    return result
  }
  #endif

  #if os(Linux) || os(macOS)
  // Also exercised on Mac with a synthetic pipe. No Avahi installation or
  // active network is necessary to test a truncated or stalled response.
  static func readAvahi(_ pipe:FileHandle, until deadline:TimeInterval) -> DiscoveryCatalog {
    var check = pollfd(fd:pipe.fileDescriptor,events:Int16(POLLIN),revents:0)
    var data = Data(), bytes = [UInt8](repeating:0,count:4096)
    var complete = false
    while data.count < 65536 {
      let ms = Int32(max(0,(deadline - ProcessInfo.processInfo.systemUptime)*1000))
      guard ms > 0 else { break }
      let ready = poll(&check,1,ms)
      if ready == 0 { break }
      if ready < 0 {
        if errno == EINTR { continue }
        return .failed(.unavailable)
      }
      let size = read(pipe.fileDescriptor,&bytes,min(bytes.count,65536-data.count))
      if size == 0 { complete = true; break }
      guard size > 0 else { return .failed(.unavailable) }
      data.append(contentsOf:bytes.prefix(size))
    }
    var result = DiscoveryCatalog()
    if !complete { result.state = .partial }
    // Ignore an incomplete last line if the time or byte budget expired.
    if !data.isEmpty && data.last != 10 { result.state = .partial }
    if let end = data.lastIndex(of:10) {
      let text = String(decoding:data[..<end],as:UTF8.self)
      for line in text.split(separator:"\n") { result.avahi(line) }
    }
    return result
  }
  #endif
}

#if os(macOS)
private final class BonjourDiscovery: NSObject, NetServiceBrowserDelegate {
  private var catalog = DiscoveryCatalog()
  private var failed = false
  private var started = false

  func browse(_ seconds:Int) -> DiscoveryCatalog {
    let browser = NetServiceBrowser()
    browser.delegate = self
    defer {
      browser.delegate = nil
      browser.stop()
    }
    browser.searchForServices(ofType:DiscoveryCatalog.service,inDomain:DiscoveryCatalog.domain)
    let until = ProcessInfo.processInfo.systemUptime + Double(seconds)
    while !failed && ProcessInfo.processInfo.systemUptime < until {
      let remaining = until - ProcessInfo.processInfo.systemUptime
      if !RunLoop.current.run(mode:.default,before:Date(timeIntervalSinceNow:min(0.1,remaining))) {
        Thread.sleep(forTimeInterval:0.01)
      }
    }
    if !failed && !started { catalog.state = .unavailable }
    return catalog
  }

  func netServiceBrowserWillSearch(_ browser:NetServiceBrowser) {
    started = true
  }
  func netServiceBrowser(_ browser:NetServiceBrowser, didFind service:NetService, moreComing:Bool) {
    started = true
    catalog.observe(service.name,added:true,type:service.type,scope:service.domain)
  }
  func netServiceBrowser(_ browser:NetServiceBrowser, didRemove service:NetService, moreComing:Bool) {
    catalog.observe(service.name,added:false,type:service.type,scope:service.domain)
  }
  func netServiceBrowser(_ browser:NetServiceBrowser, didNotSearch errorDict:[String:NSNumber]) {
    failed = true
    catalog.state = DiscoveryCatalog.errorState(errorDict.values.map(\.intValue))
  }
}
#endif
