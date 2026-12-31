import Foundation
import AgentMeterCore

// Both desktop variants and command-line tools read the same user-owned override file.
enum PriceBook {
  static var file: URL { home.appendingPathComponent(".agentmeter/prices.json") }
  static var historyFile: URL { home.appendingPathComponent(".agentmeter/price-history.json") }
  static let fields = ["Input","Cache read","Output","Short write","Long write","Tier above","Input ×","Output ×"]
  private static func values(_ r: AMRate) -> [Double] {
    [r.input,r.read,r.output,r.write,r.extended,Double(r.threshold),r.longInput,r.longOutput]
  }
  static let defaults:[String:[Double]] = {
    var rates = [String:[Double]]()
    for index in 0..<am_rate_count() {
      let r = am_rate_at(index)
      rates[String(cString:r.model)] = values(r)
    }
    return rates
  }()
  /// The undated editor starts from today's built-in price. User overrides
  /// and dated revisions remain separate and keep their existing precedence.
  static func builtIn(_ model:String,at time:Int) -> [Double]? {
    guard model.utf8.count <= 95, !model.utf8.contains(0) else { return nil }
    let rate = am_rate_for_time(model,Int64(time))
    return rate.model == nil ? nil : values(rate)
  }
  static func validModel(_ key: String) -> Bool {
    key.range(of:#"\A[a-z0-9][a-z0-9._:/+@ -]{0,94}\z"#,options:.regularExpression) != nil
  }
  static func valid(_ key:String,_ values:[Double]) -> Bool {
    guard validModel(key), values.count == 8, values[5].rounded() == values[5],
          (-1...1e9).contains(values[5]) else { return false }
    return values.prefix(5).allSatisfy { (0...100000).contains($0) }
      && values.suffix(2).allSatisfy { (0...100).contains($0) && $0>0 }
  }
  static func load(url: URL = file) throws -> [String:[Double]] {
    guard let data = try FinanceFile.data(url) else { return [:] }
    let prices = try JSONDecoder().decode([String:[Double]].self,from:data)
    guard prices.count <= 512, prices.allSatisfy({ valid($0.key,$0.value) }) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return prices
  }

  /// A revision changes only listed IDs, including an explicit way to mark an ID
  /// unpriced or to return to the legacy override / built-in rate.
  struct History: Codable, Equatable {
    let schema: Int
    let revisions: [Revision]
  }
  struct Revision: Codable, Equatable {
    let id: String
    let effective: Int
    var rates: [String: [Double]]?
    var unpriced: [String]?
    var reset: [String]?
  }
  struct Catalog {
    private enum Change {
      case rate(AMRate), unpriced, reset
    }
    private struct Entry {
      let time: Int
      let id: String
      let change: Change
    }
    private var timeline = [String: [Entry]]()
    private let overrides: [String: AMRate]
    let versions: [String]
    static func load(prices: URL = PriceBook.file, history: URL = PriceBook.historyFile) throws -> Catalog {
      do {
        let ledger = try FinanceFile.data(history).map { try FinanceFile.decode(History.self, from: $0) }
        return try Catalog(overrides: PriceBook.load(url: prices), history: ledger)
      } catch let failure as EngineFailure { throw failure }
      catch { throw EngineFailure("Check prices.json and price-history.json in ~/.agentmeter.", 2) }
    }

    init(overrides: [String: [Double]] = [:], history: History? = nil) throws {
      func rate(_ a: [Double]) -> AMRate {
        AMRate(model:nil,input:a[0],read:a[1],output:a[2],write:a[3],extended:a[4],
               threshold:Int32(a[5]),longInput:a[6],longOutput:a[7])
      }
      let revisions = history?.revisions ?? []
      guard (history?.schema ?? 1) == 1, overrides.count <= 512, revisions.count <= 512,
            overrides.allSatisfy({ valid($0.key, $0.value) }) else {
        throw EngineFailure("Use price history schema 1 with up to 512 dated revisions.", 2)
      }
      self.overrides = overrides.mapValues(rate)
      versions = revisions.map(\.id)
      var ids = Set<String>(), last = -1
      for rev in revisions {
        let rates = rev.rates ?? [:], unpriced = rev.unpriced ?? [], reset = rev.reset ?? []
        let models = Array(rates.keys) + unpriced + reset
        guard last < rev.effective, rev.effective <= 32_503_680_000,
              FinanceFile.label(rev.id), ids.insert(rev.id.lowercased()).inserted,
              !["built-in", "legacy"].contains(rev.id.lowercased()),
              (1...512).contains(models.count), Set(models).count == models.count,
              models.allSatisfy(validModel), rates.allSatisfy({ valid($0.key, $0.value) }) else {
          throw EngineFailure("Use increasing Unix times, unique price revision IDs and one valid action per model.", 2)
        }
        last = rev.effective
        for key in models {
          let change: Change
          if let values = rates[key] { change = .rate(rate(values)) }
          else { change = unpriced.contains(key) ? .unpriced : .reset }
          timeline[key, default: []].append(Entry(time: rev.effective, id: rev.id, change: change))
        }
      }
    }

    private func change(for key: String, at time: Int) -> Entry? {
      guard let rows = timeline[key] else { return nil }
      var low = 0, high = rows.count
      while low < high {
        let mid = low + (high - low) / 2
        if rows[mid].time <= time { low = mid + 1 } else { high = mid }
      }
      return low > 0 ? rows[low - 1] : nil
    }

    private func resolved(_ model: String, at t: Int) -> (rate: AMRate?, version: String) {
      guard model.utf8.count <= 95, !model.utf8.contains(0) else { return (nil, "built-in") }
      let standard = am_rate_for_time(model, Int64(t))
      if !overrides.isEmpty || !timeline.isEmpty {
        let key = model.lowercased()
        let base = standard.model.map { String(cString: $0) }
        // An explicit versioned snapshot takes priority over its family. Reset
        // erases just that override, exposing a family rate again if supplied.
        if !timeline.isEmpty {
          for match in [key, base].compactMap({ $0 }) {
            guard let entry = change(for: match, at: t) else { continue }
            switch entry.change {
            case .rate(let rate): return (rate, entry.id)
            case .unpriced: return (nil, entry.id)
            case .reset: continue
            }
          }
        }
        if let rate = overrides[key] ?? base.flatMap({ overrides[$0] }) {
          return (rate, "legacy")
        }
      }
      return (standard.model == nil ? nil : standard, "built-in")
    }

    func rates(at t: Int) -> ObjectMap {
      var rows = [String:[Double]](), unpriced = [String](), versionsByModel = [String:String]()
      let models = Set(PriceBook.defaults.keys).union(overrides.keys).union(timeline.keys)
      for model in models {
        let result = resolved(model, at: t)
        if let rate = result.rate { rows[model] = PriceBook.values(rate) }
        else if result.version != "built-in" { unpriced.append(model) }
        if result.version != "built-in" { versionsByModel[model] = result.version }
      }
      return ["schema":1, "currency":"USD", "perTokens":1000000, "fields":PriceBook.fields,
              "rates":rows, "overrides":overrides.keys.sorted(), "unpriced":unpriced.sorted(),
              "catalogAt":t, "revisions":versions, "versionByModel":versionsByModel]
    }

    /// Quote each record before aggregation. A cache-free counterfactual uses the
    /// same timestamp and tier, replacing reads and writes with standard input.
    func quote(_ model: String, at t: Int, counts c: Counts) -> (cost: AMCost, version: String) {
      let result = resolved(model, at: t)
      let fields = c.telemetry
      // An absent counter is allowed on legacy records. A contradictory
      // counter has no reliable split between fresh, read and write tokens.
      guard let rate = result.rate, fields?["cache-observed"] != 0,
            fields?["cache-write-invalid"] != 1 else { return (AMCost(), result.version) }
      let openAI = fields?["cache-30m"] != nil || fields?["cache-12h"] != nil
      if openAI && (fields?["cache-5m"] != nil || fields?["cache-1h"] != nil) {
        return (AMCost(), result.version)
      }
      let short = fields?[openAI ? "cache-30m" : "cache-5m"] ?? 0
      let extended = fields?[openAI ? "cache-12h" : "cache-1h"] ?? 0
      let cost = am_quote(rate, Int64(t), Int64(c.fresh), Int64(c.cached), Int64(c.output),
                          Int64(c.write ?? 0), Int64(short), Int64(extended))
      return (cost, result.version)
    }
  }

  static func pricesJSON(at t: Int) throws -> ObjectMap {
    try installed.get().rates(at: t)
  }

  /// All fields are immutable. AMRate is imported from C and only stores numbers
  /// and a nil model pointer here. The table is never shared across user homes.
  final class Snapshot: @unchecked Sendable {
    let overrides: [String: [Double]]
    let installed: Result<Catalog, Error>
    private let ledger: History?

    /// A label alone cannot tell whether a user corrected a rate in place.
    /// Profiles must be repriced after a correction or an unreadable catalog.
    func matches(_ other: Snapshot) -> Bool {
      switch (installed, other.installed) {
      case (.success, .success): return overrides == other.overrides && ledger == other.ledger
      case (.failure, .failure): return true
      default: return false
      }
    }

    init(home: URL) {
      let flat = home.appendingPathComponent(".agentmeter/prices.json")
      let dated = home.appendingPathComponent(".agentmeter/price-history.json")
      let current = Result { try PriceBook.load(url: flat) }
      overrides = (try? current.get()) ?? [:]
      let history = Result { try FinanceFile.data(dated).map { try FinanceFile.decode(History.self, from: $0) } }
      ledger = try? history.get()
      installed = Result {
        do {
          return try Catalog(overrides: current.get(), history: history.get())
        } catch let failure as EngineFailure { throw failure }
        catch { throw EngineFailure("Check prices.json and price-history.json in ~/.agentmeter.", 2) }
      }
    }
  }
  private static var snapshot: Snapshot { (EngineContext.active ?? EngineContext.native).pricing }
  static var overrides: [String: [Double]] { snapshot.overrides }
  static var installed: Result<Catalog, Error> { snapshot.installed }
  static func quote(_ model:String, at:Int, counts c:Counts) -> AMCost {
    guard case .success(let catalog) = installed else { return AMCost() }
    return catalog.quote(model, at: at, counts: c).cost
  }
}
