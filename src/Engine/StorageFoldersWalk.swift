import Foundation
import AgentMeterCore

/// Paths are parsed lexically. Foundation's automatic path resolution would
/// visit the filesystem even when the user only wants to edit the selection.
enum StorageFolderPath {
  static func normalized(_ input:String) throws -> String {
    try checked(input,fixture:ProcessInfo.processInfo.environment["AGENTMETER_TEST_HOME"])
  }

  static func checked(_ input:String, fixture:String?) throws -> String {
    let path = try absolute(input)
    if let fixture {
      let root = try absolute(fixture)
      // Compare whole components using their actual spelling. Do not resolve
      // links to test membership. The descriptor walk rejects them in place.
      guard path.utf8.elementsEqual(root.utf8) || path.utf8.starts(with:(root+"/").utf8) else {
        throw EngineFailure("Test profiles can measure only folders in the isolated profile.")
      }
    }
    return path
  }

  private static func absolute(_ input:String) throws -> String {
    let invalid = EngineFailure("Choose an absolute local folder without parent references.")
    guard !input.isEmpty, input.utf8.count <= 32_752, !input.utf8.contains(0),
          !input.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else { throw invalid }
    var path = input
    #if os(Windows)
    path = path.replacingOccurrences(of:"\\",with:"/")
    if path.hasPrefix("/"), path.utf8.dropFirst(2).first == 58 { path.removeFirst() }
    let data = Array(path.utf8)
    guard data.count > 3, (65...90).contains(data[0]) || (97...122).contains(data[0]),
          data[1] == 58, data[2] == 47,
          path.dropFirst(2).rangeOfCharacter(from:CharacterSet(charactersIn:":?*\"<>|")) == nil else { throw invalid }
    let prefix = path.prefix(2).uppercased() + "/"
    path = String(path.dropFirst(3))
    #else
    guard path.utf8.count <= 4096, path.hasPrefix("/"), !path.hasPrefix("//") else { throw invalid }
    #if os(macOS)
    // Darwin returns these system aliases for temporary directories. Use
    // their fixed native location without following any user-created link.
    if path.hasPrefix("/var/") || path.hasPrefix("/tmp/") { path = "/private" + path }
    #endif
    let prefix = "/"
    path.removeFirst()
    #endif
    let parts = path.split(separator:"/")
    guard !parts.isEmpty, parts.count <= 128,
          !parts.contains(where:{ $0 == "." || $0 == ".." }) else { throw invalid }
    #if os(Windows)
    guard !parts.contains(where:{ $0.last == " " || $0.last == "." }) else { throw invalid }
    #endif
    return prefix + parts.joined(separator:"/")
  }

  static func overlaps(_ left:String, _ right:String) -> Bool {
    func key(_ path:String) -> String {
      path.precomposedStringWithCanonicalMapping.lowercased() + "/"
    }
    let a = key(left), b = key(right)
    return a.hasPrefix(b) || b.hasPrefix(a)
  }

  static func safeName(_ raw:String) -> String? {
    guard !raw.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else { return nil }
    let name = raw.trimmingCharacters(in:.whitespacesAndNewlines)
    guard !name.isEmpty, name.count <= 48, name.utf8.count <= 120, name != ".", name != "..",
          name.rangeOfCharacter(from:CharacterSet(charactersIn:"/\\:")) == nil,
          !name.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0) || $0.properties.generalCategory == .format ||
            $0.properties.generalCategory == .lineSeparator || $0.properties.generalCategory == .paragraphSeparator
          }) else { return nil }
    return name
  }
}

struct StorageFolderIdentity:Hashable,Codable {
  let volume:UInt64
  let high:UInt64
  let low:UInt64
  init(volume:UInt64, high:UInt64 = 0, low:UInt64) {
    self.volume = volume
    self.high = high
    self.low = low
  }
  init(_ item:AMStorageEntry) {
    volume = item.volume
    high = item.high
    low = item.low
  }
  var valid:Bool { high != 0 || low != 0 }
}

/// Local, synchronous correlation only. This record contains no filename,
/// path, directory label, timestamp or file content. Do not serialize it.
struct StorageFolderFile {
  let identity:StorageFolderIdentity
  let logicalBytes:Int
  let allocatedBytes:Int?
  let linkCount:Int?
  let unique:Bool
}

struct StorageFolderSize:Codable,Equatable {
  private(set) var logicalBytes = 0
  private(set) var allocatedBytes:Int? = 0
  private(set) var files = 0

  // Rank the same number displayed by the dashboards. A sparse or
  // compressed file's logical length can dwarf its actual allocation.
  func ranksBefore(_ other:Self) -> Bool {
    if allocatedBytes != other.allocatedBytes { return (allocatedBytes ?? -1) > (other.allocatedBytes ?? -1) }
    return logicalBytes > other.logicalBytes
  }

  mutating func add(_ logical:Int, _ allocated:Int, removing:Bool = false) -> Bool {
    let sign = removing ? -1 : 1
    let (value,overflow) = logicalBytes.addingReportingOverflow(logical * sign)
    guard !overflow, value >= 0 else { return false }
    logicalBytes = value
    files += sign
    if let prior = allocatedBytes, allocated >= 0 {
      let (sum,invalid) = prior.addingReportingOverflow(allocated * sign)
      allocatedBytes = invalid || sum < 0 ? nil : sum
    } else { allocatedBytes = nil }
    return true
  }
}

struct StorageFolderChild:Codable {
  var identity:StorageFolderIdentity
  var name:String?
  var size = StorageFolderSize()
}

struct StorageFolderMeasurement {
  var state = "unavailable"
  var issues = [String]()
  var partial:Bool { state != "ready" }
  var identity:StorageFolderIdentity?
  var volume:UInt64? { identity?.volume }
  var files = 0, directories = 0, entries = 0, durationMs = 0
  var hardLinks = 0, sharedWithEarlier = 0, placeholders = 0, symlinks = 0, mounts = 0
  var special = 0, denied = 0, errors = 0, depthLimit = 0
  var truncated = false
  var observedLogicalBytes:Int?
  var observedAllocatedBytes:Int?
  var observedUniqueLogicalBytes:Int?
  var observedUniqueAllocatedBytes:Int?
  var logicalBytes:Int? { partial ? nil : observedLogicalBytes }
  var allocatedBytes:Int? { partial ? nil : observedAllocatedBytes }
  var uniqueLogicalBytes:Int? { partial ? nil : observedUniqueLogicalBytes }
  var uniqueAllocatedBytes:Int? { partial ? nil : observedUniqueAllocatedBytes }
  var categories = [String:StorageFolderSize]()
  var largest = [StorageFolderChild]()
  var largestComplete = true
  var analysis:StorageBuildEvidence?
  var retained:StorageRetained?
  var progress:[StorageFolderProgress.Page]?
}

private enum FolderKind:String,CaseIterable {
  case swift = ".build", xcode = "DerivedData", rust = "target", git = ".git", packages = "node_modules"
  case build, dist, pods = "Pods", gradle = ".gradle", virtual = ".venv", python = "__pycache__"
  case shared = "Shared links", other = "Other"

  init(name:String) {
    switch name.lowercased() {
    case ".build": self = .swift
    case "deriveddata": self = .xcode
    case "target": self = .rust
    case ".git": self = .git
    case "node_modules": self = .packages
    case "build": self = .build
    case "dist": self = .dist
    case "pods": self = .pods
    case ".gradle": self = .gradle
    case ".venv": self = .virtual
    case "__pycache__": self = .python
    default: self = .other
    }
  }
}

/// One instance per explicit action. Never attach it to a timer. The deadline,
/// entry count and identity table are shared across all roots in this action.
final class StorageFolderWalk {
  struct Diagnostic {
    let folder:String
    let now:Int
    let window:StorageBuildEvidence.Window
    let earlier:StorageBuildEvidence?
    let pages:[StorageFolderProgress.Page]
  }
  private struct Credit {
    let root:Int
    var kind:FolderKind
    var child:Int
    var retained:StorageRetained.Group?
    let logical:Int
    let allocated:Int
  }

  private let deadline:TimeInterval
  private let levels:Int
  private var remaining:Int
  private var order = 0
  private var seen = [StorageFolderIdentity:Credit]()
  private var excluded = Set<StorageFolderIdentity>()
  private var layers = [FolderKind]()
  private var retainedLayers = [StorageRetained.Layer]()
  private var currentChild = -1
  private var children = [StorageFolderChild]()
  private var categories = [FolderKind:StorageFolderSize]()
  private var total = StorageFolderSize(), unique = StorageFolderSize()
  private var measurement = StorageFolderMeasurement()
  private var stopped:String?
  private var observing:((StorageFolderFile) -> Void)?
  private var measuring = false
  private var cursor = StorageFolderCursor()
  private var buildLayers = [StorageBuildEvidence.Kind]()
  private var priorEntries = 0, priorTime = 0
  private var linkEdits = Data()
  private var recordedLinks = 0
  private var hasRoom = true
  private var resumed = false
  private var invalidProgress = false
  private var changedPrefix = false
  private var resumedChild = 0

  init(budgetMS:Int = 5_000, entryLimit:Int = 250_000, depthLimit:Int = 64) {
    deadline = ProcessInfo.processInfo.systemUptime + Double(min(30_000,max(0,budgetMS))) / 1000
    remaining = min(2_000_000,max(0,entryLimit))
    levels = min(256,max(0,depthLimit))
  }

  func measure(_ path:String, excluding roots:Set<StorageFolderIdentity> = [], diagnostic:Diagnostic? = nil,
               retained:StorageRetained.Scope? = nil,
               observe:((StorageFolderFile) -> Void)? = nil) throws -> StorageFolderMeasurement {
    guard !measuring else { throw EngineFailure("A folder measurement is already in progress.",2) }
    measuring = true
    observing = observe
    defer { observing = nil; measuring = false }
    let folder = try StorageFolderPath.normalized(path)
    measurement = StorageFolderMeasurement()
    total = StorageFolderSize()
    unique = StorageFolderSize()
    stopped = nil
    layers = [FolderKind(name:String(folder.split(separator:"/").last ?? ""))]
    if let retained {
      measurement.retained = StorageRetained(scope:retained)
      retainedLayers = [.root(retained,path:folder)]
    }
    currentChild = -1
    children.removeAll(keepingCapacity:true)
    categories.removeAll(keepingCapacity:true)
    excluded = roots
    order += 1
    if let diagnostic {
      cursor = StorageFolderCursor()
      buildLayers = [StorageBuildEvidence.Kind.other.descend(String(folder.split(separator:"/").last ?? ""))]
      linkEdits = Data()
      recordedLinks = 0
      hasRoom = true
      priorEntries = 0
      priorTime = 0
      resumed = false
      invalidProgress = false
      changedPrefix = false
      resumedChild = 0
      measurement.analysis = StorageBuildEvidence(window:diagnostic.window,now:diagnostic.now)
      if let earlier = diagnostic.earlier, earlier.resumable, !diagnostic.pages.isEmpty,
         diagnostic.now >= earlier.sampledAt, diagnostic.now-earlier.startedAt <= StorageFolderProgress.lifetime {
        guard restore(diagnostic,earlier:earlier) else {
          return Self.restart("Saved progress is incomplete. Scan again to start a new measurement.")
        }
      }
    }
    let left = Int(((deadline - ProcessInfo.processInfo.systemUptime) * 1000).rounded(.up))
    guard remaining > 0, left > 0, levels > 0 else {
      if let diagnostic, resumed {
        measurement.analysis = diagnostic.earlier
        measurement.progress = diagnostic.pages
      } else {
        // No entry was observed. An empty analysis would look like a
        // completed scan with zero bytes and could replace a baseline.
        measurement.analysis = nil
      }
      measurement.state = "budget"
      measurement.truncated = true
      measurement.issues.append("Scan budget exhausted before this folder.")
      return measurement
    }
    let opaque = Unmanaged.passUnretained(self).toOpaque()
    var stats = AMStorageScan()
    let callback:AMStorageVisitor = { context,item in
      guard let context, let item else { return -1 }
      let scan = Unmanaged<StorageFolderWalk>.fromOpaque(context).takeUnretainedValue()
      return scan.receive(item.pointee)
    }
    folder.withCString { raw in
      if diagnostic != nil {
        am_storage_walk_evidence(raw,UInt32(min(left,30_000)),UInt32(remaining),UInt32(levels),opaque,callback,&stats)
      } else {
        am_storage_walk(raw,UInt32(min(left,30_000)),UInt32(min(250_000,remaining)),UInt32(min(levels,64)),opaque,callback,&stats)
      }
    }
    remaining -= Int(stats.examined)
    changedPrefix = diagnostic != nil && (changedPrefix || cursor.deferred > 0)
    finish(stats)
    if let diagnostic {
      let interrupted = stats.status == AM_FOLDER_WALK_LIMIT || stats.status == AM_FOLDER_WALK_TIMEOUT
      if invalidProgress || (cursor.pending && !interrupted) {
        return Self.restart("A folder changed during this scan. Scan again to start a new measurement.")
      }
      if resumed && interrupted && (cursor.pending || measurement.entries <= cursor.replayed + cursor.deferred) {
        // Insufficient time to replay even the saved prefix. Never replace
        // that progress with a shorter prefix or duplicate its amounts.
        measurement.progress = diagnostic.pages
        measurement.analysis = diagnostic.earlier
        measurement.issues.append("Increase the scan budget to continue this folder.")
        return measurement
      }
      if measurement.identity == nil { measurement.analysis = nil; return measurement }
      measurement.durationMs += priorTime
      let entries = priorEntries + max(0,measurement.entries-cursor.replayed)
      measurement.entries = entries
      measurement.analysis?.entries = entries
      let partial = measurement.partial
      measurement.analysis?.partial = partial
      if interrupted && hasRoom && cursor.canSave,
          let analysis = measurement.analysis, analysis.passes < StorageFolderProgress.maxPasses,
          analysis.valid {
        let page = try save(diagnostic.folder,pass:analysis.passes)
        measurement.progress = (resumed ? diagnostic.pages : []) + [page]
        measurement.analysis?.resumable = true
        measurement.issues.append("Scan again to continue the remaining build files.")
      }
    }
    return measurement
  }

  private func stop(_ message:String) -> Int32 {
    stopped = message
    return -1
  }

  private func receive(_ item:AMStorageEntry) -> Int32 {
    let id = StorageFolderIdentity(item)
    let depth = Int(item.depth)
    guard id.valid else { return stop("Stable file identities are unavailable.") }
    let diagnostic = measurement.analysis != nil
    var descending = false
    if diagnostic {
      let decision = cursor.record(item)
      if decision == .deferred { return 0 }
      if decision == .invalid {
        invalidProgress = true
        return stop("The folder changed while restoring the scan.")
      }
      if depth == 1, item.directory == 1, decision == .skip || decision == .descend {
        if resumedChild < children.count {
          guard children[resumedChild].identity == id else { invalidProgress = true; return -1 }
          let name = item.directoryName.flatMap { String(validatingCString:$0) } ?? ""
          children[resumedChild].name = StorageFolderPath.safeName(name)
        }
        resumedChild += 1
      }
      if decision == .skip { return 0 }
      descending = decision == .descend
    }
    if item.directory != 0 {
      if excluded.contains(id) { return stop("An overlapping selection was excluded.") }
      if depth < 0 { return 1 }
      if depth == 0 {
        measurement.identity = id
        measurement.retained?.identity = id
        return 1
      }
      guard depth <= layers.count else { return stop("The directory changed during this scan.") }
      if !descending { measurement.directories += 1 }
      let name = item.directoryName.flatMap { String(validatingCString:$0) } ?? ""
      let parent = layers[depth-1]
      if layers.count > depth { layers.removeSubrange(depth...) }
      layers.append(parent == .other ? FolderKind(name:name) : parent)
      if measurement.retained != nil {
        if retainedLayers.count > depth { retainedLayers.removeSubrange(depth...) }
        retainedLayers.append(retainedLayers[depth-1].enter(name))
      }
      if diagnostic {
        if buildLayers.count > depth { buildLayers.removeSubrange(depth...) }
        buildLayers.append(buildLayers[depth-1].descend(name))
      }
      if descending { return 1 }
      if depth == 1 {
        currentChild = -1
        if children.count < 8_192 {
          currentChild = children.count
          children.append(StorageFolderChild(identity:id,name:StorageFolderPath.safeName(name)))
        } else { measurement.largestComplete = false }
      }
      return 1
    }

    guard depth > 0, depth <= layers.count, item.logical >= 0,
          let logical = Int(exactly:item.logical), let allocated = Int(exactly:item.allocated) else {
      return stop("A file size or identity could not be measured.")
    }
    let kind = layers[depth-1], child = depth > 1 ? currentChild : -1
    // Verified single-link files need no identity table entry for a large
    // single-root diagnostic. Missing link counts always take the safe path.
    let track = !diagnostic || item.links != 1
    let prior = track ? seen[id] : nil
    let group:StorageRetained.Group?
    if let scope = measurement.retained?.scope {
      group = retainedLayers[depth-1].group(item.fileClass,scope:scope,category:kind.rawValue)
    } else { group = nil }
    if let previous = prior, previous.logical != logical || previous.allocated != allocated {
      return stop("A linked file changed during the scan.")
    }
    if var previous = prior, previous.root == order {
      measurement.hardLinks += 1
      let oldKind = previous.kind, oldChild = previous.child, oldRetained = previous.retained
      // A hard link seen under distinct groups belongs to neither alone.
      // Resolve it once, independent of directory enumeration order.
      if previous.kind != kind && previous.kind != .shared {
        _ = categories[previous.kind]?.add(logical,allocated,removing:true)
        _ = categories[.shared,default:StorageFolderSize()].add(logical,allocated)
        previous.kind = .shared
      }
      if previous.child >= 0 && previous.child != child {
        _ = children[previous.child].size.add(logical,allocated,removing:true)
        previous.child = -1
      }
      if let source = previous.retained, source != group, source != .shared {
        guard measurement.retained?.add(source,logical:logical,allocated:allocated,removing:true) == true,
              measurement.retained?.add(.shared,logical:logical,allocated:allocated) == true else {
          return stop("A shared file could not be reconciled.")
        }
        previous.retained = .shared
      }
      seen[id] = previous
      if diagnostic, previous.kind != oldKind || previous.child != oldChild || previous.retained != oldRetained {
        recordLink(id,credit:previous)
      }
      return 1
    }
    if diagnostic {
      guard measurement.analysis?.observe(item,kind:buildLayers[depth-1]) == true else {
        return stop("The build analysis exceeds the supported range.")
      }
      if track && seen.count >= StorageFolderProgress.maxLinks { return stop("Shared file limit reached.") }
    }
    guard total.add(logical,allocated) else { return stop("The measured total exceeds the supported range.") }
    if prior == nil { _ = unique.add(logical,allocated) }
    else { measurement.sharedWithEarlier += 1 }
    // Known-tool rows credit the first location once across all roots. A
    // selected project's detail follows its own standalone folder total.
    let credited = prior == nil || measurement.retained?.scope == .project ? group : nil
    if let credited, credited != .outside,
       measurement.retained?.add(credited,logical:logical,allocated:allocated) != true {
      return stop("A retained storage subtotal exceeds the supported range.")
    }
    if track {
      let credit = Credit(root:order,kind:kind,child:child,retained:credited,logical:logical,allocated:allocated)
      seen[id] = credit
      if diagnostic { recordLink(id,credit:credit) }
    }
    _ = categories[kind,default:StorageFolderSize()].add(logical,allocated)
    if child >= 0 { _ = children[child].size.add(logical,allocated) }
    observing?(StorageFolderFile(identity:id,logicalBytes:logical,allocatedBytes:allocated < 0 ? nil : allocated,
      linkCount:item.links == 0 ? nil : Int(item.links),unique:prior == nil))
    return 1
  }

  private func finish(_ result:AMStorageScan) {
    measurement.entries = Int(result.examined)
    measurement.files = total.files
    measurement.durationMs = Int(clamping:result.microseconds / 1000)
    measurement.placeholders += Int(result.placeholders)
    measurement.symlinks += Int(result.symlinks)
    measurement.mounts += Int(result.mounts)
    measurement.special += Int(result.special)
    measurement.denied += Int(result.denied)
    measurement.errors += Int(result.errors)
    measurement.depthLimit += Int(result.depthLimit)
    var issues = [String]()
    var state = "ready"
    switch result.status {
    case AM_FOLDER_WALK_OK: break
    case AM_FOLDER_WALK_MISSING: state = "missing"; issues.append("Folder is missing or offline.")
    case AM_FOLDER_WALK_DENIED: state = "denied"; issues.append("Permission denied for this folder.")
    case AM_FOLDER_WALK_LINK: state = "blocked"; issues.append("Links and junctions are excluded.")
    case AM_FOLDER_WALK_VOLUME: state = "blocked"; issues.append("A supported local volume is required.")
    case AM_FOLDER_WALK_PLACEHOLDER: state = "blocked"; issues.append("Cloud placeholders are excluded.")
    case AM_FOLDER_WALK_NOT_DIRECTORY: state = "blocked"; issues.append("Selection is not a regular directory.")
    case AM_FOLDER_WALK_LIMIT, AM_FOLDER_WALK_TIMEOUT:
      state = measurement.identity == nil ? "budget" : "partial"
      measurement.truncated = true
      issues.append(result.status == AM_FOLDER_WALK_LIMIT ? "Entry limit reached." : "Time budget reached.")
    case AM_FOLDER_WALK_STOPPED:
      state = measurement.identity == nil ? "blocked" : "partial"
      issues.append(stopped ?? "Measurement stopped.")
    default: state = "unavailable"; issues.append("Folder metadata is unavailable.")
    }
    if measurement.denied > 0 { issues.append("Some entries were inaccessible.") }
    if measurement.errors > 0 { issues.append("Some metadata changed or could not be read.") }
    if changedPrefix { issues.append("New entries appeared in a previously measured directory.") }
    if measurement.depthLimit > 0 {
      issues.append("Directory depth limit reached.")
      measurement.truncated = true
    }
    if measurement.placeholders > 0 { issues.append("Cloud placeholders were skipped.") }
    if measurement.mounts > 0 { issues.append("Nested volumes were skipped.") }
    if state == "ready" && !issues.isEmpty { state = "partial" }
    measurement.state = state
    if state == "ready" || (state == "partial" && total.files > 0) {
      measurement.observedLogicalBytes = total.logicalBytes
      measurement.observedAllocatedBytes = total.allocatedBytes
      measurement.observedUniqueLogicalBytes = unique.logicalBytes
      measurement.observedUniqueAllocatedBytes = unique.allocatedBytes
      for (kind,size) in categories where size.files > 0 { measurement.categories[kind.rawValue] = size }
      if measurement.largestComplete {
        measurement.largest = Array(children.sorted {
          if $0.size.ranksBefore($1.size) { return true }
          if $1.size.ranksBefore($0.size) { return false }
          return ($0.name ?? "") < ($1.name ?? "")
        }.prefix(12))
      }
      if total.allocatedBytes == nil { issues.append("Allocated size is unavailable for some files.") }
      if !measurement.largestComplete { issues.append("Too many immediate subdirectories to rank.") }
    }
    measurement.issues = issues
  }
}

private extension StorageFolderWalk {
  static func restart(_ issue:String) -> StorageFolderMeasurement {
    var measurement = StorageFolderMeasurement()
    measurement.state = "partial"
    measurement.issues = [issue]
    return measurement
  }

  private func recordLink(_ id:StorageFolderIdentity,credit:Credit) {
    guard hasRoom, recordedLinks < StorageFolderProgress.maxLinks,
          let kind = FolderKind.allCases.firstIndex(of:credit.kind) else { hasRoom = false; return }
    // Keep the 40-byte record. Older pages used only the low category byte.
    let retained = credit.retained.flatMap { StorageRetained.Group.allCases.firstIndex(of:$0) } ?? 0
    let metadata = UInt64(retained) << 40 | UInt64(kind) << 32 | UInt64(credit.child+1)
    var words = (id.high.littleEndian,id.low.littleEndian,UInt64(credit.logical).littleEndian,
                 UInt64(bitPattern:Int64(credit.allocated)).littleEndian,metadata.littleEndian)
    withUnsafeBytes(of:&words) { linkEdits.append(contentsOf:$0) }
    recordedLinks += 1
  }

  func loadLinks(_ data:Data,_ state:StorageFolderProgress) -> Bool {
    guard let volume = state.frames.first?.directory.volume else { return false }
    let kinds = FolderKind.allCases
    let retained = StorageRetained.Group.allCases
    return data.withUnsafeBytes { raw -> Bool in
      for index in stride(from:0,to:raw.count,by:StorageFolderProgress.stride) {
        func word(_ at:Int) -> UInt64 {
          UInt64(littleEndian:raw.loadUnaligned(fromByteOffset:index+at*8,as:UInt64.self))
        }
        let id = StorageFolderIdentity(volume:volume,high:word(0),low:word(1))
        let metadata = word(4), kind = Int((metadata >> 32) & 0xff), child = Int(metadata & 0xffff_ffff)-1
        let group = Int(metadata >> 40)
        guard id.valid, let logical = Int(exactly:word(2)),
              let allocated = Int(exactly:Int64(bitPattern:word(3))), allocated >= -1,
              kinds.indices.contains(kind), child < state.children.count, retained.indices.contains(group),
              group == 0 || state.retained?.scope.permits(retained[group]) == true else { return false }
        if let before = seen[id], before.root == order,
           before.logical != logical || before.allocated != allocated { return false }
        seen[id] = Credit(root:order,kind:kinds[kind],child:child,
                          retained:state.retained == nil ? nil : retained[group],logical:logical,allocated:allocated)
        recordedLinks += 1
      }
      return true
    }
  }

  func restore(_ request:Diagnostic,earlier:StorageBuildEvidence) -> Bool {
    guard StorageFolderProgress.validPages(request.pages), earlier.valid, earlier.passes == request.pages.count,
          request.pages.count < StorageFolderProgress.maxPasses else { return false }
    var saved:StorageFolderProgress?
    for (index,page) in request.pages.enumerated() {
      guard let header = StorageFolderProgress.read(page,folder:request.folder,sequence:index+1,restore:loadLinks),
            saved == nil || saved?.frames.first?.directory == header.frames.first?.directory,
            (saved?.children.count ?? 0) <= header.children.count else { return false }
      saved = header
    }
    guard let header = saved, header.retained == nil || measurement.retained?.scope == header.retained?.scope,
          header.total.files == earlier.total.files,
          header.total.allocatedBytes == earlier.total.completeAllocation else { return false }
    for (key,size) in header.groups {
      guard let kind = FolderKind(rawValue:key) else { return false }
      categories[kind] = size
    }
    cursor = StorageFolderCursor(header.frames)
    total = header.total
    unique = total
    priorTime = header.elapsedMs
    priorEntries = earlier.entries
    children = header.children
    currentChild = header.currentChild
    measurement.largestComplete = header.largestComplete
    measurement.directories = header.directories
    measurement.hardLinks = header.hardLinks
    measurement.symlinks = header.skippedLinks
    measurement.special = header.special
    measurement.errors = header.errors
    measurement.denied = header.denied
    measurement.depthLimit = header.depthLimit
    measurement.placeholders = header.placeholders
    measurement.mounts = header.mounts
    changedPrefix = header.changedPrefix
    measurement.analysis = earlier
    // A pre-upgrade prefix has no object-store split. Finish it without
    // inventing values for the earlier files. The next new scan can split it.
    measurement.retained = header.retained
    measurement.analysis?.resumable = false
    measurement.analysis?.passes += 1
    measurement.analysis?.sampledAt = request.now
    resumed = true
    return true
  }

  func save(_ folder:String,pass:Int) throws -> StorageFolderProgress.Page {
    // Directory labels can be obtained again while replaying the prefix.
    let children = children.map { StorageFolderChild(identity:$0.identity,name:nil,size:$0.size) }
    let header = StorageFolderProgress(folder:folder,sequence:pass,frames:cursor.frames,
      groups:Dictionary(uniqueKeysWithValues:categories.map { ($0.key.rawValue,$0.value) }),
      children:children,largestComplete:measurement.largestComplete,currentChild:currentChild,
      total:total,directories:measurement.directories,hardLinks:measurement.hardLinks,
      elapsedMs:measurement.durationMs,skippedLinks:measurement.symlinks,special:measurement.special,
      denied:measurement.denied,errors:measurement.errors,depthLimit:measurement.depthLimit,
      placeholders:measurement.placeholders,mounts:measurement.mounts,changedPrefix:changedPrefix,
      retained:measurement.retained)
    return try header.save(links:linkEdits)
  }
}
