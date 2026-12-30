import AgentMeterCore
import Foundation

/// Subtotals of an existing metadata walk. A directory's role determines
/// which fixed file classes are meaningful. No paths or filenames are saved.
struct StorageRetained:Codable {
  enum Scope:String,Codable {
    case project, worktrees, cursor, models

    static func known(_ label:String) -> Self? {
      switch label {
      case "Codex worktrees": return .worktrees
      case "Cursor desktop": return .cursor
      case "Ollama","LM Studio","Hugging Face": return .models
      default: return nil
      }
    }

    func permits(_ group:Group) -> Bool {
      switch group {
      case .outside: return false
      case .pack,.objects: return self == .project || self == .worktrees
      case .checkout,.output,.dependencies: return self == .worktrees
      case .database,.wal,.shm,.user,.caches,.app: return self == .cursor
      case .gguf,.tensors,.blobs,.manifests,.snapshots,.modelOther: return self == .models
      case .shared: return true
      }
    }
  }

  // Append only. Interrupted walks encode these indexes in the link record.
  enum Group:String,CaseIterable,Codable {
    case outside = "Outside scope", pack = "Git object packs", objects = "Git objects outside packs"
    case checkout = "Other worktree files", output = "Worktree builds", dependencies = "Worktree dependencies"
    case database = "Cursor state.vscdb", wal = "Cursor state.vscdb-wal", shm = "Cursor state.vscdb-shm"
    case user = "Other Cursor user data", caches = "Cursor caches", app = "Other Cursor app data"
    case gguf = "GGUF weights", tensors = "Safetensors weights", blobs = "Model blobs"
    case manifests = "Model manifests", snapshots = "Model snapshots", modelOther = "Other model files"
    case shared = "Shared file links"
  }

  enum Layer {
    case project, git, objects, pack, objectFiles
    case cursor, app, user, caches
    case model, blobs, manifests, snapshots

    static func root(_ scope:Scope, path:String) -> Self {
      switch scope {
      case .project:
        // An explicitly selected object store is also a valid scan root.
        let names = path.split(separator:"/").suffix(3)
        return names.reduce(Self.project) { $0.enter(String($1)) }
      case .worktrees: return .project
      case .cursor: return .cursor
      case .models: return .model
      }
    }

    func enter(_ component:String) -> Self {
      #if os(Windows)
      let name = component.lowercased()
      #else
      let name = component
      #endif
      switch self {
      case .project,.git:
        if name == ".git" { return .git }
        return self == .git && name == "objects" ? .objects : .project
      case .objects: return name == "pack" ? .pack : .objectFiles
      case .cursor:
        switch name.lowercased() {
        case "user": return .user
        case "cache","code cache","gpucache","cacheddata","cachedextensions": return .caches
        default: return .app
        }
      case .model:
        switch name {
        case "blobs": return .blobs
        case "manifests": return .manifests
        case "snapshots": return .snapshots
        default: return .model
        }
      default: return self
      }
    }

    func group(_ file:UInt32, scope:Scope, category:String) -> Group {
      switch self {
      case .objects,.objectFiles: return .objects
      case .pack: return .pack
      case .user:
        switch Int32(clamping:file) {
        case AM_STORAGE_FILE_VSCDB: return .database
        case AM_STORAGE_FILE_VSCDB_WAL: return .wal
        case AM_STORAGE_FILE_VSCDB_SHM: return .shm
        default: return .user
        }
      case .cursor,.app: return .app
      case .caches: return .caches
      case .blobs: return .blobs
      case .manifests: return .manifests
      case .model,.snapshots:
        switch Int32(clamping:file) {
        case AM_STORAGE_FILE_GGUF: return .gguf
        case AM_STORAGE_FILE_SAFETENSORS: return .tensors
        default: return self == .snapshots ? .snapshots : .modelOther
        }
      case .project,.git:
        guard scope == .worktrees else { return .outside }
        switch category {
        case ".build","DerivedData","target","build","dist": return .output
        case "node_modules","Pods",".gradle",".venv","__pycache__": return .dependencies
        default: return .checkout
        }
      }
    }
  }

  let scope:Scope
  var identity:StorageFolderIdentity?
  var groups = [Group:StorageFolderSize]()
  var previous:[Group:StorageFolderSize]?
  var valid:Bool {
    identity?.valid == true && [groups,previous ?? [:]].allSatisfy { amounts in
      amounts.allSatisfy { group,size in
        scope.permits(group) && (0...100_000_000).contains(size.files) &&
          size.logicalBytes >= 0 && (size.allocatedBytes ?? 0) >= 0
      }
    }
  }

  mutating func add(_ group:Group, logical:Int, allocated:Int, removing:Bool = false) -> Bool {
    guard group != .outside else { return true }
    guard !removing || (groups[group]?.files ?? 0) > 0,
          groups[group,default:StorageFolderSize()].add(logical,allocated,removing:removing) else { return false }
    if removing && groups[group]?.files == 0 { groups[group] = nil }
    return true
  }

  func baseline() -> Self {
    var value = self
    value.previous = nil
    return value
  }

  mutating func compare(_ old:Self?) {
    guard let old, old.scope == scope, old.identity == identity, old.valid else { return }
    previous = old.groups
  }

  /// A scan compares (baseline, end]. The archive selects integer sample
  /// end times in [from, until), with overlapping samples excluded.
  static func writers(from:Int?,at:Int,now:Int) -> ObjectMap? {
    guard let from, from > 0, from < at, at <= now, at < Int.max, at-from <= 90*86400 else { return nil }
    return ["from":from+1,"until":at+1,"wholeSamples":true]
  }

  func render(at:Int, baselineAt:Int?, partial:Bool, now:Int) -> ObjectMap? {
    guard valid else { return nil }
    let before = !partial && previous != nil ? baselineAt.flatMap { $0 > 0 && $0 < at ? $0 : nil } : nil
    var names = Set(groups.keys)
    if before != nil { names.formUnion((previous ?? [:]).keys) }
    guard !names.isEmpty else { return nil }
    let rows = names.sorted { a,b in
      let left = groups[a] ?? StorageFolderSize(), right = groups[b] ?? StorageFolderSize()
      if left.ranksBefore(right) { return true }
      if right.ranksBefore(left) { return false }
      return a.rawValue < b.rawValue
    }.map { group -> ObjectMap in
      let size = groups[group] ?? StorageFolderSize()
      var row:ObjectMap = ["name":group.rawValue,"files":size.files,
        "logicalBytes":size.logicalBytes,"allocatedBytes":size.allocatedBytes as Any? ?? NSNull()]
      if before != nil {
        let old = previous?[group] ?? StorageFolderSize()
        row["logicalGrowthBytes"] = size.logicalBytes - old.logicalBytes
        if let current = size.allocatedBytes, let prior = old.allocatedBytes { row["growthBytes"] = current - prior }
      }
      return row
    }
    var result:ObjectMap = ["source":"file-metadata","scope":scope.rawValue,"at":at,"partial":partial,
                            "baselineAt":before as Any? ?? NSNull(),"rows":rows]
    result["writers"] = Self.writers(from:before,at:at,now:now)
    return result
  }
}
