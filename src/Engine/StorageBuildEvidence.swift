import Foundation
import AgentMeterCore

/// Metadata from a selected development folder. A time on a surviving file
/// is circumstantial evidence. It never promotes the file to an AI write.
struct StorageBuildEvidence:Codable {
  enum Kind:String,CaseIterable,Codable {
    case rust = "Cargo build", rustIncremental = "Rust incremental", rustDeps = "Rust dependencies"
    case rustRelease = "Rust release", rustLink = "Rust link output"
    case swift = ".build", xcode = "DerivedData", intermediate = "Swift intermediates"
    case products = "Swift products", checkouts = "Package checkouts", modules = "Module cache"
    case git = ".git", packages = "node_modules", build = "Build output", dist = "Distribution"
    case pods = "Pods", gradle = ".gradle", virtual = ".venv", python = "__pycache__", other = "Other"

    /// Refine the outer build bucket at known subdirectories. No file or
    /// project names are required to find repeated compiler artifacts.
    func descend(_ component:String) -> Self {
      let name = component.lowercased()
      switch self {
      case .rust:
        switch name {
        case "incremental": return .rustIncremental
        case "deps": return .rustDeps
        case "release": return .rustRelease
        case "swift-link": return .rustLink
        default: return self
        }
      case .swift,.xcode:
        switch name {
        case "intermediates.noindex","intermediates": return .intermediate
        case "products": return .products
        case "checkouts","sourcepackages": return .checkouts
        case "modulecache","modulecache.noindex": return .modules
        default: return self
        }
      case .other,.build,.dist:
        switch name {
        case "target": return .rust
        case ".build": return .swift
        case "deriveddata": return .xcode
        case ".git": return .git
        case "node_modules": return .packages
        case "build": return .build
        case "dist": return .dist
        case "pods": return .pods
        case ".gradle": return .gradle
        case ".venv": return .virtual
        case "__pycache__": return .python
        case "modulecache","modulecache.noindex": return .modules
        default: return self
        }
      default: return self
      }
    }
  }
  static let categories = Set(Kind.allCases.map(\.rawValue))
  enum Basis:String,Codable { case footprint, previous = "previous-scan", day = "last-day" }
  struct Window:Codable {
    let from:Int
    let until:Int
    let basis:Basis

    static func choose(now:Int,previous:Int?,peak:ObjectMap?) -> Window {
      if let peak, let a = peak["from"] as? Int, let b = peak["until"] as? Int,
         (peak["gapBytes"] as? Int ?? 0) > 0, b <= now, b > a, a >= max(1,now-604_800),
         previous == nil || b > (previous ?? now) {
        return .init(from:a,until:b,basis:.footprint)
      }
      if let previous, previous > 0, previous < now {
        return .init(from:previous,until:now,basis:.previous)
      }
      return .init(from:max(0,now-86_400),until:now,basis:.day)
    }
  }

  /// Keep known subtotals separate from unavailable observations. For
  /// example a missing birth stamp is not evidence that a file is old.
  struct Amount:Codable {
    var files = 0, unknownAllocation = 0
    var allocated = 0, privateSize = 0, unknownPrivate = 0
    var created = 0, createdPrivate = 0, unknownCreatedPrivate = 0, unknownBirth = 0
    var unchanged = 0, changed = 0, unknownModified = 0, cloned = 0
    var knownPrivateFiles = 0, knownBirthFiles = 0, knownModifiedFiles = 0
    // A birth date on one file and an mtime or private size on another
    // cannot establish even a measured zero. Older scans lack these flags.
    var pairedTimes:Bool?
    var pairedPrivate:Bool?
    var cloneCountKnown:Bool?
    // Nil means there were no candidates in the category or the scan
    // predates the distinction. False means every candidate lacked mtime.
    var newFileTime:Bool?
    var olderFileTime:Bool?

    var valid:Bool {
      guard (0...100_000_000).contains(files),
            [unknownAllocation,knownPrivateFiles,knownBirthFiles,knownModifiedFiles].allSatisfy({ (0...files).contains($0) }),
            max(knownPrivateFiles,knownBirthFiles,knownModifiedFiles) <= files-unknownAllocation,
            pairedTimes != true || min(knownBirthFiles,knownModifiedFiles) > 0,
            pairedPrivate != true || min(knownBirthFiles,knownPrivateFiles) > 0,
            allocated >= 0, [privateSize,unknownPrivate,created,unknownBirth,changed,unknownModified,cloned].allSatisfy({
              $0 >= 0 && $0 <= allocated
            }) else { return false }
      return privateSize <= allocated-unknownPrivate && created <= allocated-unknownBirth &&
        changed <= allocated-created && (0...created).contains(unchanged) &&
        (0...created).contains(unknownCreatedPrivate) && (0...created-unknownCreatedPrivate).contains(createdPrivate)
    }

    mutating func add(_ entry:AMStorageEntry, window:Window) -> Bool {
      guard files < 100_000_000 else { return false }
      files += 1
      guard let bytes = Int(exactly:entry.allocated), bytes >= 0 else { unknownAllocation += 1; return true }
      guard allocated <= Int.max-bytes else { return false }
      allocated += bytes
      let privateBytes = Int(exactly:entry.privateBytes).flatMap { (0...bytes).contains($0) ? $0 : nil }
      if let n = privateBytes { privateSize += n; knownPrivateFiles += 1 }
      else { unknownPrivate += bytes }
      if entry.cloneReferences > 0 { cloneCountKnown = true }
      if entry.cloneReferences > 1 { cloned += bytes }
      let born = Int(clamping:entry.createdAt), modified = Int(clamping:entry.modifiedAt)
      if modified > 0 { knownModifiedFiles += 1 } else { unknownModified += bytes }
      guard born > 0 else { unknownBirth += bytes; return true }
      knownBirthFiles += 1
      if modified > 0 { pairedTimes = true }
      if privateBytes != nil { pairedPrivate = true }
      if born >= window.from && born < window.until {
        created += bytes
        newFileTime = newFileTime == true || modified > 0
        if let n = privateBytes { createdPrivate += n } else { unknownCreatedPrivate += bytes }
        if modified > 0, modified < window.until { unchanged += bytes }
      } else if born < window.from {
        olderFileTime = olderFileTime == true || modified > 0
        if modified >= window.from && modified < window.until { changed += bytes }
      }
      return true
    }

    var completeAllocation:Int? { unknownAllocation == 0 ? allocated : nil }
    func render() -> ObjectMap {
      func optional(_ ok:Bool,_ value:Int) -> Any { ok ? value as Any : NSNull() }
      // With old archives, infer a pair only if the counts force an
      // intersection or a recorded subtotal proves one.
      let noBirth = files-unknownAllocation-knownBirthFiles
      let times = files == 0 || pairedTimes == true || knownModifiedFiles > noBirth ||
        changed > 0 || unchanged > 0
      let privateBirth = pairedPrivate == true || knownPrivateFiles > noBirth ||
        created > unknownCreatedPrivate
      var data:ObjectMap = ["files":files,"unknownAllocationFiles":unknownAllocation,
        "allocatedBytes":optional(files == 0 || files > unknownAllocation,allocated),
        "privateBytes":optional(knownPrivateFiles > 0,privateSize),
        "fullCloneBytes":optional(cloneCountKnown == true || cloned > 0,cloned),
        "createdBytes":optional(knownBirthFiles > 0 || files == 0,created),
        "createdPrivateBytes":optional(privateBirth &&
            (created == 0 || unknownCreatedPrivate < created),createdPrivate),
        "unknownCreatedBytes":optional(files == 0 || files > unknownAllocation,unknownBirth),
        "unknownModifiedBytes":optional(files == 0 || files > unknownAllocation,unknownModified)]
      data["unchangedBytes"] = optional(unchanged > 0 || (times && newFileTime != false),unchanged)
      data["changedBytes"] = optional(changed > 0 || (times && olderFileTime != false),changed)
      if allocated > 0 {
        data["coveragePct"] = 100 * Double(allocated-unknownBirth) / Double(allocated)
        data["privateCoveragePct"] = 100 * Double(allocated-unknownPrivate) / Double(allocated)
      }
      return data
    }
  }

  let window:Window
  let startedAt:Int
  var sampledAt:Int
  var passes = 1
  var entries = 0
  var total = Amount()
  var groups = [Kind:Amount]()
  var resumable = false
  var partial = false
  var baselineAt:Int?
  var changes:[Kind:Int]?

  var valid:Bool {
    guard window.from >= 0, window.from < window.until, window.until <= startedAt,
          startedAt > 0, sampledAt >= startedAt, sampledAt < 253_402_300_800,
          (1...256).contains(passes), (0...500_000_000).contains(entries),
          total.valid, groups.values.allSatisfy(\.valid), !resumable || partial,
          changes?.values.allSatisfy({ $0 != Int.min }) != false,
          baselineAt.map({ $0 > 0 && $0 <= startedAt }) ?? true else { return false }
    return measuredSum(groups.values.map(\.allocated)) ?? 0 == total.allocated &&
      groups.values.map(\.files).reduce(0,+) == total.files
  }

  init(window:Window, now:Int) {
    self.window = window
    startedAt = now
    sampledAt = now
  }

  mutating func observe(_ entry:AMStorageEntry, kind:Kind) -> Bool {
    total.add(entry,window:window) && groups[kind,default:Amount()].add(entry,window:window)
  }

  var baseline:[String:Int]? {
    guard !partial, total.unknownAllocation == 0 else { return nil }
    return Dictionary(uniqueKeysWithValues:groups.map { ($0.key.rawValue,$0.value.allocated) })
  }

  mutating func compare(_ prior:[String:Int]?, at:Int?) {
    guard !partial, let at, at > 0, at <= startedAt, let prior, let current = baseline,
          prior.values.allSatisfy({ $0 >= 0 }) else { return }
    baselineAt = at
    var deltas = [Kind:Int]()
    for name in Set(prior.keys).union(current.keys) {
      if let kind = Kind(rawValue:name) { deltas[kind] = (current[name] ?? 0) - (prior[name] ?? 0) }
    }
    changes = deltas
  }

  func render() -> ObjectMap {
    var result = total.render()
    result["state"] = resumable ? "in-progress" : partial ? "partial" : "reported"
    result["resumable"] = resumable
    result["from"] = window.from
    result["until"] = window.until
    result["basis"] = window.basis.rawValue
    result["startedAt"] = startedAt
    result["sampledAt"] = sampledAt
    result["baselineAt"] = baselineAt as Any? ?? NSNull()
    result["passes"] = passes
    result["entries"] = entries
    let names = Set(groups.keys).union(changes?.keys.map { $0 } ?? [])
    let ordered = names.sorted { a,b in
      let left = groups[a] ?? Amount(), right = groups[b] ?? Amount()
      if left.created != right.created { return left.created > right.created }
      if left.allocated != right.allocated { return left.allocated > right.allocated }
      return a.rawValue < b.rawValue
    }
    result["rows"] = ordered.map { kind -> ObjectMap in
      var row = (groups[kind] ?? Amount()).render()
      row["name"] = kind.rawValue
      row["growthBytes"] = changes?[kind] as Any? ?? NSNull()
      return row
    }
    return result
  }
}
