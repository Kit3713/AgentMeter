import Foundation

extension StorageWork {
  /// Never let malformed or repeated detail invent bytes absent from the
  /// separately measured direct/child totals. Hold back the whole detail set.
  static func checked(_ load:Load) -> [StorageWork]? {
    guard let entries = load.storage?.work, entries.count <= limit else { return nil }
    var combined = load.written ?? 0, children = load.children ?? 0, direct = load.direct ?? 0
    var paths = Set<Identity>(), reads = load.read
    for item in entries {
      guard item.write <= combined, item.valid(at:load.t), paths.insert(item.id).inserted else { return nil }
      if let remaining = reads, let n = item.read {
        guard n <= remaining else { return nil }
        reads = remaining-n
      }
      if item.id.child {
        guard load.storage?.directOnly != true, item.write <= children else { return nil }
        children -= item.write
      } else {
        guard item.write <= direct else { return nil }
        direct -= item.write
      }
      combined -= item.write
    }
    return entries
  }
}

enum StorageGroup:String,CaseIterable {
  case chain, run, category, tool, provider, folder, session, job

  func parts(_ id:StorageWork.Identity) -> [String] {
    switch self {
    case .chain: return [id.provider] + id.chain
    case .provider: return [id.provider]
    case .tool: return [id.chain.last ?? "Unknown"]
    case .category: return [id.child ? StorageTool.category(id.chain.last ?? "") : "AI clients"]
    case .folder: return [id.folder ?? ""]
    case .session: return [id.session ?? ""]
    case .job: return [id.job ?? ""]
    case .run: return [id.run]
    }
  }

  func token(_ fields:[String]) throws -> String {
    let text = ([rawValue]+fields).joined(separator:"\u{0}")
    if let key = StorageDisclosure.fleetKey {
      guard key.count == 32 else { throw FleetPrivacy.unavailable }
      let digest = try FleetPrivacy.mac(key:key,input:Array(text.utf8))
      let alphabet = Array("0123456789abcdef".utf8)
      return String(decoding:digest.prefix(8).flatMap { [alphabet[Int($0>>4)],alphabet[Int($0&15)]] },as:UTF8.self)
    }
    // A stable local selection key, never an authorization decision.
    let number = UInt64(truncatingIfNeeded:LogReader.fingerprint(text.utf8))
    let hex = String(number,radix:16)
    return String(repeating:"0",count:16-hex.count) + hex
  }
}

struct StorageWriterLabels {
  let show:Bool
  private var providers = [String:String](), tools = [String:String]()
  private var folders:[String:String]?
  private var runs = [String:String](), sessions = [String:String](), jobs = [String:String]()

  init(_ show:Bool) { self.show = show && !StorageDisclosure.remote }
  private static func alias(_ value:String, _ label:String, _ table:inout [String:String]) -> String {
    if let name = table[value] { return name }
    let name = "\(label) \(table.count+1)"
    table[value] = name
    return name
  }
  mutating func provider(_ id:StorageWork.Identity) -> String {
    if show { return id.provider }
    if StorageDisclosure.remote, let first = id.chain.first,
       let canonical = ProcessTracker.brand(first), canonical == id.provider { return canonical }
    return Self.alias(id.provider,"Source",&providers)
  }
  mutating func tool(_ name:String) -> String {
    if show { return name }
    if StorageDisclosure.remote, StorageTool.known(name) { return StorageTool.base(name) }
    return Self.alias(name,"Tool",&tools)
  }
  mutating func title(_ group:StorageGroup, _ id:StorageWork.Identity) -> String {
    switch group {
    case .chain: return id.chain.map { tool($0) }.joined(separator:" → ")
    case .provider: return provider(id)
    case .tool: return tool(id.chain.last ?? "Unknown")
    case .category: return group.parts(id)[0]
    case .run:
      let name = Self.alias(id.run,id.child ? "Run" : "Client",&runs)
      return tool(id.chain[id.anchor]) + " · " + name
    case .folder:
      guard let token = id.folder else { return "No folder match" }
      if show {
        if folders == nil { folders = StorageWorkFolder.labels() }
        return folders?[token] ?? "Former folder"
      }
      return Self.alias("f:"+token,"Folder",&foldersByID)
    case .session: return id.session.map { Self.alias($0,"Session",&sessions) } ?? "No session match"
    case .job: return id.job.map { Self.alias($0,"Job",&jobs) } ?? "No job match"
    }
  }
  private var foldersByID = [String:String]()
}

/// A finding describes repeated observed launch lifetimes or the largest
/// child chain. A high byte count alone is not proof of wasted work.
struct StorageWorkFindings {
  private struct Amount {
    var bytes = 0
    var runs = Set<String>()
    var capped = false
    var example:StorageWork.Identity
    mutating func add(_ row:StorageWork) {
      // Parent totals were checked before the detail reached this accumulator.
      let sum = bytes.addingReportingOverflow(row.write)
      guard !sum.overflow else { return }
      bytes = sum.partialValue
      if runs.count < 256 { runs.insert(row.id.run) }
      else if !runs.contains(row.id.run) { capped = true }
    }
  }
  private var children = [[String]:Amount]()
  mutating func add(_ row:StorageWork) {
    guard row.id.child else { return }
    let key = StorageGroup.chain.parts(row.id)
    guard children.count < 1024 || children[key] != nil else { return }
    children[key,default:Amount(example:row.id)].add(row)
  }

  func render(labels:Bool,total:Int?) throws -> [ObjectMap] {
    guard let total, total > 0 else { return [] }
    let ranked = children.sorted {
      if $0.value.bytes != $1.value.bytes { return $0.value.bytes > $1.value.bytes }
      return $0.key.lexicographicallyPrecedes($1.key)
    }
    var names = StorageWriterLabels(labels)
    var findings = [ObjectMap]()
    for (i,pair) in ranked.enumerated() where findings.count < 3 {
      let item = pair.value
      let anchor = item.example.chain[item.example.anchor]
      let repeats = item.runs.count >= 2 && StorageTool.category(anchor) == "Build tools"
      if i != 0 && !repeats { continue }
      let name = names.tool(item.example.chain.last ?? "Unknown")
      let origin = names.provider(item.example)
      let amount = String(format:"%.1f%%",100 * Double(item.bytes)/Double(total))
      let label = StorageEvidence.kind == "transfer" ? "AI transfers" : "AI process writes"
      let count = "\(item.runs.count)" + (item.capped ? "+" : "")
      let detail = repeats ? "\(count) observed \(names.tool(anchor)) runs · \(amount) of \(label)" :
        "Largest child chain · \(amount) of \(label)"
      findings.append(["by":"chain","key":try StorageGroup.chain.token(pair.key),"writeBytes":item.bytes,
                       "title":"\(origin) → \(name)","detail":detail])
    }
    return findings
  }
}
