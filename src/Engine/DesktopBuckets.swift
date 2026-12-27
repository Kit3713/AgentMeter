import Foundation
import AgentMeterCore

/// Stream one closed minute at a time. A whole history never crosses the ABI
/// as an array of events. Qt keeps display buckets keyed by minute, so a late
/// event can replace just the affected suffix.
struct DesktopBuckets {
  private struct Key: Hashable {
    let source: Int
    let model: String
    let session: String
    let helper: String
  }

  let owner: UnsafeMutableRawPointer?
  let visit: AMVisitBucketV1
  private var pending = [Key:Report.Values]()
  private var minute: Int?
  private(set) var emitted = 0
  private(set) var truncated = false
  // The interactive renderer is bounded. Archive and CLI totals remain intact.
  static let maximum = 100_000

  init(owner:UnsafeMutableRawPointer?, visit:@escaping AMVisitBucketV1) {
    self.owner = owner
    self.visit = visit
  }

  mutating func add(_ fact:Fact) {
    guard !truncated else { return }
    let time = fact.time / 60
    if minute != time { flush(); minute = time }
    let kind = sources[fact.source].kind
    let local = String(fact.session.dropFirst(keys[fact.source].count+1))
    let key = Key(source:fact.source, model:fact.model.isEmpty ? "Unknown" : fact.model,
                  session:local, helper:kind == 1 ? (fact.helper ?? "unattributed") : "")
    if emitted + pending.count >= Self.maximum && pending[key] == nil {
      truncated = true
      return
    }
    pending[key,default:Report.Values()].add(fact.counts, at:fact.time, price:fact.cost, profile:true)
  }

  mutating func flush() {
    guard let minute else { return }
    for (key, value) in pending {
      emit(key, minute:minute, value:value)
      emitted += 1
    }
    pending.removeAll(keepingCapacity:true)
  }

  private func emit(_ key:Key, minute:Int, value:Report.Values) {
    var b = AMBucketV1()
    b.minute = Int64(minute)
    b.records = Int64(value.requests)
    b.fresh = Int64(value.counts.fresh)
    b.cached = Int64(value.counts.cached)
    b.output = Int64(value.counts.output)
    b.write = Int64(value.counts.write ?? 0)
    b.thinking = Int64(value.counts.reasoning ?? 0)
    b.writesKnown = Int64(value.writesKnown)
    b.thinkingKnown = Int64(value.thinkingKnown)
    b.peak = Int64(value.peakUncached)
    b.longInput = Int64(value.longInput)
    b.last = Int64(value.lastEvent ?? 0)
    b.priced = Int64(value.cost.priced)
    b.assumed = Int64(value.cost.assumed)
    b.inputUSD = value.cost.input
    b.cachedUSD = value.cost.cached
    b.outputUSD = value.cost.output
    b.writeUSD = value.cost.writes
    // UTF-8 strings stay valid only inside these closures. All keys are from
    // Report's fixed metric vocabulary, not data supplied by the producer.
    var fields = Array(value.sums)
    // A rejected or clamped cache counter can leave a positive subtotal.
    // Distinguish that case from an old bucket with no coverage metadata.
    if value.cacheKnown > 0 || value.counts.cached > 0 { fields.append(("cache-known",value.cacheKnown)) }
    var details = [AMDetailV1]()
    details.reserveCapacity(fields.count)
    func attach(_ i:Int) {
      if i < fields.count {
        let (name, amount) = fields[i]
        name.withCString { cName in
          details.append(AMDetailV1(key:cName, sum:Int64(amount), samples:Int64(value.samples[name] ?? 0)))
          attach(i+1)
          details.removeLast()
        }
        return
      }
      details.withUnsafeBufferPointer { counters in
        b.details = counters.baseAddress
        b.detailCount = Int32(counters.count)
        value.shape.withUnsafeBufferPointer { profiles in
          b.shape = profiles.baseAddress
          visit(owner,&b)
        }
      }
    }
    sources[key.source].desktopName.withCString { provider in
      key.model.withCString { model in
        key.session.withCString { id in
          key.helper.withCString { helper in
            b.provider = provider
            b.model = model
            b.session = id
            b.helper = helper
            attach(0)
          }
        }
      }
    }
  }
}

extension Source {
  var desktopName:String {
    guard key.hasPrefix("P") && (kind == 0 || kind == 1) else { return label }
    return (kind == 0 ? "Codex / " : "Claude Code / ") + label
  }
}
