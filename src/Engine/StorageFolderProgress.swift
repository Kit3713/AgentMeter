import Foundation
import AgentMeterCore

/// Resume a depth-first pass without writing a file manifest. Replay only
/// prefixes of directories on the active path. Require the same identity,
/// enumeration order and entry count at each boundary. This checks
/// the cursor, not the contents of subtrees that have already been measured.
struct StorageFolderCursor {
  struct Frame:Codable {
    let directory:StorageFolderIdentity
    let seconds:Int64
    let nanos:Int32
    let born:Int64
    var entries = 0
    var newest:Int64 = -1
    var mark:UInt64 = 0xcbf29ce484222325

    init(_ entry:AMStorageEntry) {
      directory = StorageFolderIdentity(entry)
      seconds = entry.changeSeconds
      nanos = entry.changeNanos
      born = entry.createdAt
    }
    var valid:Bool {
      directory.valid && seconds >= 0 && (0..<1_000_000_000).contains(nanos) &&
        (0...2_000_000).contains(entries)
    }
    func matches(_ current:Frame) -> Bool {
      guard directory == current.directory, born == current.born else { return false }
      // Builders can append new directories during a long inventory. Accept
      // a changed membership stamp only for the same known birth, and only
      // if the entire previously visited prefix is reproduced below.
      return born > 0 || (seconds == current.seconds && nanos == current.nanos)
    }
    mutating func visit(_ item:AMStorageEntry) {
      entries += 1
      newest = max(newest,item.createdAt)
      // A bounded check on enumeration order. File contents and names never
      // take part, and a matching stamp and folder identity are also required.
      mark = (mark ^ item.high) &* 1_099_511_628_211
      mark = (mark ^ item.low) &* 1_099_511_628_211
      mark = (mark ^ UInt64(item.directory)) &* 1_099_511_628_211
      mark = (mark ^ UInt64(bitPattern:item.createdAt)) &* 1_099_511_628_211
      if item.directory == 0 {
        mark = (mark ^ UInt64(bitPattern:item.logical)) &* 1_099_511_628_211
        mark = (mark ^ UInt64(bitPattern:item.allocated)) &* 1_099_511_628_211
      }
    }
  }
  enum Decision { case count, skip, descend, deferred, invalid }
  private var target = [Frame]()
  private(set) var frames = [Frame]()
  private(set) var replayed = 0
  private(set) var deferred = 0
  var pending:Bool { !target.isEmpty }
  var canSave:Bool { !pending && !frames.isEmpty && frames.count <= 257 && frames.allSatisfy(\.valid) }

  init(_ target:[Frame] = []) { self.target = target }

  mutating func record(_ entry:AMStorageEntry) -> Decision {
    let depth = Int(entry.depth)
    if depth < 0 { return .count }
    if depth == 0 {
      let item = Frame(entry)
      guard entry.directory == 1, frames.isEmpty else { return .invalid }
      frames.append(item)
      if let old = target.first {
        guard old.matches(item) else { return .invalid }
        if target.count == 1 && old.entries == 0 { target = [] }
      }
      return .count
    }
    guard depth <= frames.count else { return .invalid }
    if pending {
      guard depth == frames.count, depth <= target.count else { return .invalid }
      let expected = target[depth-1]
      // An insertion before the saved boundary is provably outside the old
      // prefix when its creation stamp exceeds every recorded child's. Do
      // not count or enter it. Keep the resulting inventory explicitly partial.
      if entry.createdAt > 0 && entry.createdAt > expected.newest {
        deferred += 1
        return .deferred
      }
      frames[depth-1].visit(entry)
      replayed += 1
      guard frames[depth-1].entries <= expected.entries else { return .invalid }
      if frames[depth-1].entries < expected.entries { return .skip }
      guard frames[depth-1].mark == expected.mark else { return .invalid }
      if depth == target.count {
        target = []
        return .skip
      }
      let child = Frame(entry)
      guard entry.directory == 1, target[depth].matches(child) else { return .invalid }
      frames.append(child)
      if depth+1 == target.count && target[depth].entries == 0 { target = [] }
      return .descend
    }
    if frames.count > depth { frames.removeSubrange(depth...) }
    frames[depth-1].visit(entry)
    if entry.directory == 1 { frames.append(Frame(entry)) }
    return .count
  }
}

/// One small state record per interrupted scan. Multi-link identities use
/// immutable pages of fixed-width records. A new pass writes only new links
/// and category corrections. Ordinary single-link files leave no entry.
struct StorageFolderProgress:Codable {
  static let maxLinks = 786_432
  static let maxPasses = 256
  static let lifetime = 24*3600
  static let stride = 40
  static let maxHeader = 2*1024*1024

  struct Page:Codable,Equatable {
    let key:String
    let links:Int
    var valid:Bool { UUID(uuidString:key)?.uuidString == key && (0...maxLinks).contains(links) }
    var url:URL { support.appendingPathComponent("scan-"+key+".amprogress") }
    func discard() {
      guard valid, let attributes = try? fm.attributesOfItem(atPath:url.path),
            attributes[.type] as? FileAttributeType == .typeRegular else { return }
      try? fm.removeItem(at:url)
    }
  }

  let folder:String
  let sequence:Int
  let frames:[StorageFolderCursor.Frame]
  let groups:[String:StorageFolderSize]
  let children:[StorageFolderChild]
  let largestComplete:Bool
  let currentChild:Int
  let total:StorageFolderSize
  let directories:Int
  let hardLinks:Int
  let elapsedMs:Int
  let skippedLinks:Int
  let special:Int
  let denied:Int
  let errors:Int
  let depthLimit:Int
  let placeholders:Int
  let mounts:Int
  let changedPrefix:Bool
  var retained:StorageRetained?

  var valid:Bool {
    if let retained {
      guard retained.valid, retained.scope == .project, retained.previous == nil,
            retained.identity == frames.first?.directory else { return false }
    }
    guard UUID(uuidString:folder) != nil, (1...Self.maxPasses).contains(sequence),
          (1...257).contains(frames.count), frames.allSatisfy(\.valid),
          children.count <= 8192, groups.count <= 20, currentChild >= -1, currentChild < children.count,
          [directories,hardLinks,elapsedMs,skippedLinks,special,denied,errors,depthLimit,placeholders,mounts]
            .allSatisfy({ (0...500_000_000).contains($0) }),
          children.allSatisfy({ $0.identity.valid && $0.name == nil }) else { return false }
    return ([total]+children.map(\.size)+Array(groups.values)).allSatisfy {
      $0.logicalBytes >= 0 && ($0.allocatedBytes ?? 0) >= 0 && (0...100_000_000).contains($0.files)
    }
  }

  static func validPages(_ pages:[Page]) -> Bool {
    pages.count <= maxPasses && pages.allSatisfy(\.valid) &&
      Set(pages.map(\.key)).count == pages.count && pages.map(\.links).reduce(0,+) <= maxLinks
  }

  static func read(_ page:Page,folder:String,sequence:Int,restore:(Data,Self) -> Bool) -> Self? {
    guard page.valid else { return nil }
    let count = page.links * stride
    guard let data = HubRole.limited(page.url,maxHeader+count), data.count > count,
          let header = try? JSONDecoder().decode(Self.self,from:data.dropFirst(count)), header.valid,
          header.folder == folder, header.sequence == sequence, restore(data.prefix(count),header) else { return nil }
    return header
  }

  func save(links:Data) throws -> Page {
    let page = Page(key:UUID().uuidString,links:links.count/Self.stride)
    let encoded = try JSONEncoder().encode(self)
    guard valid, page.valid, links.count % Self.stride == 0, encoded.count <= Self.maxHeader else {
      throw EngineFailure("The folder progress limit was reached.",2)
    }
    try HubRole.write(links + encoded,page.url)
    return page
  }
}
