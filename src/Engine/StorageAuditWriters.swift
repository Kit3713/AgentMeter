import Foundation
import AgentMeterCore

/// This breakdown belongs only to one foreground sample. It is never
/// persisted. Paths, command lines and process identities are not inputs.
final class StorageAuditWriters {
  private struct Key: Hashable {
    let provider:String
    let chain:[String]
    let child:Bool
  }
  private struct Amount {
    var bytes = 0
    var count = 0
  }
  private var rows = [Key:Amount]()
  private var overflow = false
  static let limit = 12

  func add(provider:String, chain:[String], child:Bool, bytes:Int, count:Int) {
    func safe(_ text:String) -> Bool {
      text != "." && text != ".." && text != "Unknown" && !text.contains(":") &&
        !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
        StorageEvidence.Key.label(text) == text
    }
    guard !overflow, bytes > 0, count > 0, safe(provider),
          (1...Int(AM_PROCESS_MAX_ANCESTORS)+1).contains(chain.count),
          child == (chain.count > 1), chain.allSatisfy(safe) else { return }
    let key = Key(provider:provider,chain:chain,child:child)
    guard rows[key] != nil || rows.count < Int(AM_DISK_AUDIT_MAX_THREADS) else { return }
    let old = rows[key] ?? Amount()
    guard bytes <= Int.max - old.bytes, count <= Int.max - old.count else {
      overflow = true
      return
    }
    rows[key] = Amount(bytes:old.bytes+bytes,count:old.count+count)
  }

  /// Never turn transfers, elapsed time or unmatched writes into a share of
  /// disk activity. The independent direct/child totals bound the ranking.
  func render(into result:inout ObjectMap, direct:Int, children:Int, countKey:String, labels:Bool) {
    result["writers"] = [ObjectMap]()
    result["otherWriterBytes"] = NSNull()
    result["writersTruncated"] = false
    guard direct >= 0, children >= 0, direct <= Int.max - children else { return }
    let linked = direct + children
    result["otherWriterBytes"] = linked
    result["writersTruncated"] = linked > 0
    guard !overflow, ["samples","completedWrites"].contains(countKey) else { return }
    var directLeft = direct, childLeft = children
    for (key,amount) in rows {
      if key.child {
        guard amount.bytes <= childLeft else { return }
        childLeft -= amount.bytes
      } else {
        guard amount.bytes <= directLeft else { return }
        directLeft -= amount.bytes
      }
    }
    let sorted = rows.sorted {
      if $0.value.bytes != $1.value.bytes { return $0.value.bytes > $1.value.bytes }
      if $0.key.provider != $1.key.provider { return $0.key.provider < $1.key.provider }
      return $0.key.chain.lexicographicallyPrecedes($1.key.chain)
    }
    var providers = [String:String](), tools = [String:String]()
    func label(_ value:String, _ prefix:String, _ aliases:inout [String:String]) -> String {
      if labels { return value }
      if let prior = aliases[value] { return prior }
      let name = "\(prefix) \(aliases.count+1)"
      aliases[value] = name
      return name
    }
    var other = linked
    var top = [ObjectMap]()
    for (key,amount) in sorted.prefix(Self.limit) {
      let chain = key.chain.map { label($0,"Tool",&tools) }
      guard let name = chain.last else { continue }
      top.append(["provider":label(key.provider,"Provider",&providers),"role":key.child ? "child" : "direct",
                  "chain":chain,"name":name,"writeBytes":amount.bytes,countKey:amount.count])
      other -= amount.bytes
    }
    result["writers"] = top
    result["otherWriterBytes"] = other
    result["writersTruncated"] = other > 0
  }
}
