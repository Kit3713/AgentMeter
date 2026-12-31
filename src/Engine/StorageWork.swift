import Foundation
import AgentMeterCore

/// The local archive contains executable basenames and anonymous launch tokens.
/// PID, start identity, provider session strings and terminal IDs stay in memory.
struct StorageWork: Codable {
  struct Identity: Codable, Hashable {
    var provider:String
    var chain:[String]
    var run:String
    var anchor:Int
    var session:String?
    var job:String?
    var folder:String?
    var child:Bool { chain.count > 1 }
    enum CodingKeys:String,CodingKey {
      case provider="p",chain="c",run="r",anchor="a",session="s",job="j",folder="f"
    }

    static func token(_ text:String) -> Bool {
      text.utf8.count == 16 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    static func safe(_ text:String) -> Bool {
      guard !text.isEmpty, text.utf8.count <= 96 else { return false }
      // Most process basenames are printable ASCII. Validate these directly
      // without looking up Unicode properties for every character of each row.
      if text.utf8.allSatisfy({ (32...126).contains($0) && $0 != 47 && $0 != 92 }) { return true }
      return !text.unicodeScalars.contains {
        $0 == "/" || $0 == "\\" || CharacterSet.controlCharacters.contains($0) ||
          $0.properties.generalCategory == .format || $0.properties.generalCategory == .lineSeparator ||
          $0.properties.generalCategory == .paragraphSeparator
      }
    }
    var valid:Bool {
      (1...49).contains(chain.count) && chain.indices.contains(anchor) &&
      chain.reduce(0,{ $0+$1.utf8.count }) <= 512 && chain.allSatisfy(Self.safe) && Self.safe(provider) &&
      Self.token(run) && (session.map(Self.token) ?? true) && (job.map(Self.token) ?? true) &&
      (folder.map { UUID(uuidString:$0) != nil } ?? true)
    }
  }
  var id:Identity
  var first:Int
  var last:Int
  var write:Int
  var read:Int?
  var count:Int
  var peak:Double
  var peakAt:Int
  enum CodingKeys:String,CodingKey { case id="k",first="f",last="l",write="w",read="r",count="n",peak="p",peakAt="t" }

  func valid(at stamp:Int) -> Bool {
    first > 0 && first <= last && last <= stamp && stamp-first <= 240 &&
      (first...last).contains(peakAt) && peak.isFinite && peak >= 0 &&
      peak <= Double(write)*10.1 && write > 0 && (read ?? 0) >= 0 && (1...1_000_000).contains(count) && id.valid
  }

  /// Preserve the heaviest distinct launch paths. The untrimmed, separate
  /// machine total is authoritative even if this detail limit is reached.
  static let limit = 16
  struct Batch {
    private var paths = [Identity:StorageWork]()
    private(set) var limited = false
    var departed = 0
    var departedChildren:Int?
    var endpointsChecked = false
    var incompleteInventory = false
    var priorIncomplete = false

    mutating func add(_ next:StorageWork) {
      if var old = paths[next.id] {
        guard let total = measuredSum([old.write,next.write]),
              let observations = measuredSum([old.count,next.count]) else { limited = true; return }
        old.write = total
        old.read = measuredSum([old.read,next.read])
        old.count = observations
        old.first = min(old.first,next.first)
        old.last = max(old.last,next.last)
        if next.peak > old.peak { old.peak = next.peak; old.peakAt = next.peakAt }
        paths[next.id] = old
      } else if paths.count < 4096 {
        paths[next.id] = next
      } else { limited = true }
    }
    var leading:[StorageWork] {
      Array(paths.values.sorted {
        if $0.write != $1.write { return $0.write > $1.write }
        if $0.id.chain != $1.id.chain { return $0.id.chain.lexicographicallyPrecedes($1.id.chain) }
        return $0.id.run < $1.id.run
      }.prefix(StorageWork.limit))
    }
    var truncated:Bool { limited || paths.count > StorageWork.limit }
  }
}

/// Classify by executable only. A shell, Python or Node process is never
/// described as a build or test solely because it ran beneath an AI client.
enum StorageTool {
  private static let categories:[String:String] = {
    var table = [String:String]()
    let groups = [
      ("Build tools","cargo xcodebuild xcbuild swift-build swift-package make gmake mingw32-make cmake ninja bazel bazelisk msbuild nmake gradle gradlew mvn mvnw ant antbuild scons meson"),
      ("IDEs","devenv devenv.com"),
      ("Compilers","rustc clang clang++ clang-cl gcc g++ cc c++ cc1 cc1plus cl csc vbc swiftc swift-frontend swift-driver javac kotlinc nvcc tsc compile fsc metal"),
      ("Linkers","ld ld64 ld.lld lld lld-link link collect2 ar llvm-ar ranlib libtool wasm-ld dsymutil"),
      ("Test tools","xctest swift-test pytest junit ctest vstest.console testhost nextest cargo-nextest jest vitest"),
      ("Package tools","npm pnpm yarn bunx pip pip3 uv conda gem bundle cocoapods pod nuget brew apt apt-get dnf pacman"),
      ("Version control","git git-remote-http git-remote-https git-lfs git-pack-objects hg svn"),
      ("Language services","sourcekit-lsp sourcekitservice sourcekitservice.xpc rust-analyzer clangd tsserver omnisharp gopls"),
      ("Shells","sh bash dash zsh fish pwsh powershell cmd conhost env xcrun"),
      ("Runtimes","python python3 node nodejs bun java ruby perl deno go swift dotnet dotnet-script php"),
      ("File tools","cp mv rsync tar zip unzip 7z gzip xz ditto robocopy curl wget"),
      ("Bundlers","esbuild webpack vite rollup parcel")
    ]
    for (category,tools) in groups {
      for tool in tools.split(separator:" ") { table[String(tool)] = category }
    }
    return table
  }()
  static func base(_ name:String) -> String {
    let n = name.lowercased()
    return n.hasSuffix(".exe") ? String(n.dropLast(4)) : n
  }
  static func category(_ name:String) -> String { categories[base(name)] ?? "Other tools" }
  static func known(_ name:String) -> Bool { categories[base(name)] != nil || ProcessTracker.brand(name) != nil }
  static func anchor(_ chain:[String]) -> Int {
    guard chain.count > 1 else { return 0 }
    let indices = chain.indices.dropFirst()
    // Attribute compiler and linker siblings to the same build-tool lifetime.
    return indices.first { category(chain[$0]) == "Build tools" } ??
      indices.first { category(chain[$0]) != "Shells" } ?? 1
  }
}

/// Build an ownership path from consecutive, already policy-filtered process
/// snapshots. The OS samplers decide which processes belong to AI. This step
/// requires the entire chain for the more specific build-level attribution.
struct StorageWorkTracker {
  static let processLimit = 8192
  private struct Life:Equatable {
    let born:UInt64
    let name:String
    let parent:Int
    let owner:Int
    let provider:String
    let child:Bool
    init?(_ row:ImpactRow) {
      guard let born = row.born, born > 0, row.id > 0, row.root > 0,
            row.id != row.parent, StorageWork.Identity.safe(row.name),
            StorageWork.Identity.safe(row.provider), !am_process_monitor(row.name) else { return nil }
      self.born = born
      name = row.name
      parent = row.parent
      owner = row.root
      provider = row.provider
      child = row.child
    }
  }
  private struct State {
    let pid:Int
    let life:Life
    let token:String
    var session:String?
    var job:String?
    var folder:String?
  }
  /// A process can be visible for just one poll, without a usable birth
  /// stamp or launch path. Its absence at the next poll still leaves a gap.
  /// Only two known, different births prove that a PID was reused.
  private struct Endpoint {
    let pid:Int
    let born:UInt64
    let child:Bool
    func lost(in rows:[Int:ImpactRow]) -> Bool {
      guard let next = rows[pid] else { return true }
      guard born > 0, let later = next.born, later > 0 else { return false }
      return born != later
    }
  }
  private var prior = [Int:State]()
  private var endpoints:[Endpoint]?
  private var incompleteSurvey = false
  private var includedChildren = false
  private var last = 0
  private var sessions = [String:String]()
  private var jobs = [String:String]()
  private var folders = StorageWorkFolder()
  private static func token() -> String {
    let uuid = UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()
    return String(uuid.prefix(16))
  }
  private func path(_ pid:Int, _ current:[Int:State]) -> [State]? {
    guard let leaf = current[pid] else { return nil }
    var key = pid, newest = UInt64.max
    var route = [State]()
    for _ in 0..<49 {
      guard let node = current[key], prior[key]?.life == node.life, node.life.born <= newest,
            node.life.owner == leaf.life.owner, node.life.provider == leaf.life.provider else { return nil }
      route.append(node)
      if !node.life.child {
        guard key == leaf.life.owner else { return nil }
        return route.reversed()
      }
      newest = node.life.born
      key = node.life.parent
    }
    return nil
  }

  mutating func observe(_ impact:Impact, meter:Meter? = nil, matchFolders:Bool = true,
                        subsecondAudit:Bool = false) -> StorageWork.Batch {
    let t = impact.load.t, seconds = impact.load.seconds
    // A foreground audit has a monotonic interval even when two polls
    // share the same whole-second timestamp. Archives still reject repeats.
    let advanced = t > last || (subsecondAudit && t == last && seconds < 1)
    let validPair = last > 0 && advanced && am_process_seconds(seconds) && abs(Double(t-last)-seconds) <= 2
    if !validPair { prior.removeAll(keepingCapacity:true); sessions.removeAll(); jobs.removeAll() }
    var batch = StorageWork.Batch()
    batch.priorIncomplete = validPair && incompleteSurvey
    guard t > 0, impact.rows.count <= Self.processLimit else {
      batch.incompleteInventory = true
      last = 0
      prior.removeAll()
      endpoints = nil
      return batch
    }
    if matchFolders { folders.refresh(now:t) }
    let snapshot = ExecutionSnapshot(now:t,meter:meter,impact:impact)
    let children = impact.includeChildren != false
    // Discard an ambiguous inventory at both boundaries. A dropped row
    // already counts as missing and cannot also establish a disappearance.
    batch.incompleteInventory = impact.load.processScopeComplete == false ||
      snapshot.processes.count != impact.rows.count ||
      (impact.load.linked ?? 0) > impact.rows.count
    incompleteSurvey = batch.incompleteInventory
    if validPair, !batch.incompleteInventory, let endpoints {
      batch.endpointsChecked = true
      if includedChildren && children { batch.departedChildren = 0 }
      for item in endpoints where (children || !item.child) && item.lost(in:snapshot.processes) {
        batch.departed += 1
        if item.child { batch.departedChildren? += 1 }
      }
    }
    if batch.incompleteInventory { endpoints = nil }
    else if endpoints == nil { endpoints = [] }
    else { endpoints?.removeAll(keepingCapacity:true) }
    endpoints?.reserveCapacity(impact.rows.count)
    includedChildren = children
    var current = [Int:State](), activeSessions = [String:String](), activeJobs = [String:String]()
    for row in impact.rows {
      guard children || !row.child else { continue }
      endpoints?.append(Endpoint(pid:row.id,born:row.born ?? 0,child:row.child))
      guard !snapshot.duplicatedProcesses.contains(row.id), let life = Life(row) else { continue }
      let earlier = prior[row.id]
      let id = earlier?.life == life ? earlier!.token : Self.token()
      var node = State(pid:row.id,life:life,token:id)
      if let claim = snapshot.owners[row.id] {
        let key = id + "_" + claim
        let value = sessions[key] ?? Self.token()
        activeSessions[key] = value
        node.session = value
      }
      if let claim = snapshot.jobOwners[row.id] {
        let key = id + "_" + claim
        let value = jobs[key] ?? Self.token()
        activeJobs[key] = value
        node.job = value
      }
      current[row.id] = node
    }
    if matchFolders {
      // Under load, prioritize build descendants and new processes over
      // long-lived idle helpers before the bounded directory budget runs out.
      for priority in [true,false] {
        for row in impact.rows where current[row.id] != nil {
          let preferred = row.child && (row.written ?? 1) > 0
          if priority == preferred { current[row.id]?.folder = folders.match(row) }
        }
      }
    }
    if validPair {
      for row in impact.rows {
        guard let bytes = row.written, bytes > 0, let trail = path(row.id,current),
              let root = trail.first, let leaf = trail.last else { continue }
        let names = trail.map { $0.life.name }
        let anchor = StorageTool.anchor(names)
        let session = root.session == prior[row.root]?.session ? root.session : nil
        let job = trail.count > 1 && session != nil && trail[1].job == prior[trail[1].pid]?.job
          ? trail[1].job : nil
        let folder = leaf.folder == prior[row.id]?.folder ? leaf.folder : nil
        let identity = StorageWork.Identity(provider:row.provider,chain:names,run:trail[anchor].token,
                                            anchor:anchor,session:session,job:job,folder:folder)
        guard identity.valid else { continue }
        batch.add(StorageWork(id:identity,first:t,last:t,write:bytes,read:row.read,count:1,
                              peak:Double(bytes)/seconds,peakAt:t))
      }
    }
    sessions = activeSessions
    jobs = activeJobs
    last = t
    prior = current
    return batch
  }
}

/// Headless hosts have no dashboard collector. Serialize only in-memory pairing,
/// and reset at a profile boundary. No process identity crosses the Fleet wire.
final class StorageWatch: @unchecked Sendable {
  static let shared = StorageWatch()
  private let lock = NSLock()
  private var tracker = StorageWorkTracker()
  private var profile:String?
  private var catalog = [Source]()
  func reading(_ impact:Impact, meter:Meter?, now:Int) -> Load {
    lock.lock()
    defer { lock.unlock() }
    // Foundation may append a directory slash on the second Qt request
    // after the first sample creates the archive. Keep the same profile.
    let path = support.standardizedFileURL.path
    if profile != path || catalog != sources {
      tracker = StorageWorkTracker()
      profile = path
      catalog = sources
    }
    let evidence = meter.flatMap {
      $0.updated == impact.load.t && MonitorCommand.valid($0) &&
        ExecutionSnapshot.state($0.updated,now:now) == "fresh" ? $0 : nil
    }
    let batch = tracker.observe(impact,meter:evidence)
    return impact.storageReading(capacity:true,batch:batch)
  }
}
