import Foundation

/// One explicitly requested, bounded comparison. No model, session, account,
/// event or helper identity leaves the local aggregation.
enum QuotaExplanation {
  static let limit = 20_000
  static let maxTokens = 1_000_000_000_000_000
  private static let requestLimit = 60_000
  private static let groupLimit = 1024
  private static let rankLimit = 3

  private static func integer(_ row:ObjectMap,_ key:String) -> Int? {
    QuotaPolicy.number(row[key]) as? Int
  }
  private static func bool(_ row:ObjectMap,_ key:String) -> Bool? {
    guard let value = row[key] as? NSNumber, isBoolean(value) else { return nil }
    return value.boolValue
  }

  private struct Sum {
    var responses = 0, input = 0, cached = 0, output = 0, cacheKnown = 0
    var total:Int { input + cached + output }
    var fields:ObjectMap {
      ["responses":responses,"input":input,"cached":cached,"output":output,"cacheKnown":cacheKnown,"total":total]
    }
    mutating func add(_ c:Counts) throws {
      guard c.total <= maxTokens-total else { throw Archive.Failure.database }
      responses += 1
      input += c.fresh
      cached += c.cached
      output += c.output
      if c.cacheObserved { cacheKnown += 1 }
    }
    mutating func include(_ other:Sum,within bound:Sum) -> Bool {
      responses += other.responses
      input += other.input
      cached += other.cached
      output += other.output
      cacheKnown += other.cacheKnown
      return responses <= bound.responses && input <= bound.input && cached <= bound.cached &&
        output <= bound.output && cacheKnown <= bound.cacheKnown &&
        responses-cacheKnown <= bound.responses-bound.cacheKnown
    }
    static func checked(_ row:ObjectMap) -> Self? {
      guard let responses = integer(row,"responses"), (0...limit).contains(responses),
            let input = integer(row,"input"), (0...maxTokens).contains(input),
            let cached = integer(row,"cached"), (0...maxTokens).contains(cached),
            let output = integer(row,"output"), (0...maxTokens).contains(output),
            let known = integer(row,"cacheKnown"), (0...responses).contains(known) else { return nil }
      let sum = Self(responses:responses,input:input,cached:cached,output:output,cacheKnown:known)
      guard sum.total <= maxTokens, integer(row,"total") == sum.total,
            responses > 0 || sum.total == 0 else { return nil }
      return sum
    }
    var text:String {
      let reads = CacheReading(cached,known:cacheKnown,records:responses)
      let cache = reads.value == nil ? "cache unknown" : reads.label + " cache reads"
      return "\(total.formatted()) tokens · \(input.formatted()) input · \(cache) · \(output.formatted()) output"
    }
  }

  private struct Group:Hashable {
    let name:String
    let helper:String
    let kind:Int
  }

  private struct Ranking {
    var counts = [Group:Sum]()
    var omitted = false
    var crowded = false

    mutating func add(_ key:Group, _ c:Counts) throws {
      guard !key.name.isEmpty, key.kind != 1 || !key.helper.isEmpty else { omitted = true; return }
      if counts.count == groupLimit && counts[key] == nil { crowded = true; return }
      try counts[key,default:Sum()].add(c)
    }
    var rows:[ObjectMap] {
      // Never infer the leading group from an arbitrary subset of identities.
      guard !crowded else { return [] }
      let top = counts.sorted { a,b in
        if a.value.total != b.value.total { return a.value.total > b.value.total }
        if a.value.responses != b.value.responses { return a.value.responses > b.value.responses }
        if a.key.kind != b.key.kind { return a.key.kind < b.key.kind }
        if a.key.name != b.key.name { return a.key.name < b.key.name }
        return a.key.helper < b.key.helper
      }
      return top.prefix(rankLimit).enumerated().map { offset, pair in
        var row = pair.value.fields
        row["rank"] = offset+1
        if pair.key.kind >= 0 { row["kind"] = pair.key.kind }
        return row
      }
    }
  }

  private struct Interval:Hashable {
    let provider:Int
    let from:Int
    let asOf:Int
  }

  private struct Reading {
    var partial = true
    var truncated = false
    var totals:Sum?
    var models = [ObjectMap]()
    var sessions = [ObjectMap]()

    func result(_ pace:QuotaPace) -> ObjectMap {
      let change = QuotaPolicy.points(from:pace.startUsedPct,to:pace.usedPct)
      var row:ObjectMap = ["from":pace.from,"asOf":pace.asOf,"changePoints":change,
                           "partial":partial,"truncated":truncated]
      if let totals {
        row["state"] = totals.responses > 0 ? "observed" : (change > 0 ? "unexplained":"empty")
        row["totals"] = totals.fields
        row["models"] = models
        row["sessions"] = sessions
      } else {
        row["state"] = pace.canExplain ? "unavailable":"insufficient"
      }
      return row
    }
  }

  private struct Reader {
    var archive:Archive?
    var metadata:[String:Int] = [:]
    var budget = requestLimit
    var readings = [Interval:Reading]()

    mutating func read(_ provider:Int,_ pace:QuotaPace,now:Int) -> ObjectMap {
      let key = Interval(provider:provider,from:pace.from,asOf:pace.asOf)
      if let prior = readings[key] { return prior.result(pace) }
      guard pace.canExplain, let archive, archive.profileID(provider) != nil else { return Reading().result(pace) }
      guard budget > 0 else { return Reading(truncated:true).result(pace) }
      var totals = Sum(), models = Ranking(), sessions = Ranking()
      let maximum = min(limit,budget)
      let value:Reading
      do {
        let limited = try archive.quotaActivity(provider,from:pace.from,through:pace.asOf,limit:maximum) {
          model,session,helper,kind,c in
          try totals.add(c)
          try models.add(Group(name:model,helper:"",kind:-1),c)
          try sessions.add(Group(name:session,helper:kind == 1 ? helper:"",kind:kind),c)
        }
        budget -= totals.responses
        let truncated = limited || models.crowded || sessions.crowded
        let through = max(metadata["lastIndexed"] ?? 0,metadata["lastSampledIndex"] ?? 0)
        let partial = truncated || models.omitted || sessions.omitted ||
          metadata["partial"] != 0 || through < pace.asOf || through > now+5 ||
          (metadata["retentionCutoff"] ?? 0) > pace.from+1
        value = Reading(partial:partial,truncated:truncated,totals:totals,
                        models:models.rows,sessions:sessions.rows)
      } catch {
        budget -= maximum
        value = Reading()
      }
      readings[key] = value
      return value.result(pace)
    }
  }

  /// Keep one read-only archive snapshot for the explicit request. Identical
  /// intervals on overlapping allowances reuse the same response counts.
  static func attach(_ windows:inout [ObjectMap],at now:Int,readings:QuotaReadings) {
    var requests = [(Int,Int,QuotaPace)]()
    for (index,row) in windows.enumerated() {
      guard let account = row["account"] as? String, let p = keys.firstIndex(of:account),
            QuotaPolicy.supported(p), let raw = row["pace"] as? ObjectMap,
            let pace = QuotaPace.checked(raw,window:row,at:now) else { continue }
      requests.append((index,p,pace))
    }
    func run(_ archive:Archive?,_ metadata:[String:Int]) {
      var reader = Reader(archive:archive,metadata:metadata)
      for (index,provider,pace) in requests {
        var raw = reader.read(provider,pace,now:now)
        raw["day"] = readings.dayChange(provider,pace:pace,at:now)
        windows[index]["explanation"] = raw
        windows[index]["explanationDisplay"] = display(raw,window:windows[index],at:now)
      }
    }
    guard requests.contains(where:{ $0.2.canExplain }), let archive = try? Archive(resolveSessions:false)
      else { run(nil,[:]); return }
    do { try archive.withSnapshot { run(archive,try archive.settings()) } }
    catch { run(nil,[:]) }
  }

  static func display(for provider:Int,pace:QuotaPace,at now:Int) -> ObjectMap? {
    guard QuotaPolicy.supported(provider) else { return nil }
    var rows:[ObjectMap] = [["account":keys[provider],"state":"fresh","minutes":pace.minutes,
                             "usedPct":pace.usedPct,"observed":pace.asOf,"reset":pace.reset,"pace":pace.json]]
    let readings = QuotaReadings([provider],now:now,latest:false,explaining:true)
    attach(&rows,at:now,readings:readings)
    guard var result = rows.first?["explanationDisplay"] as? ObjectMap else { return nil }
    result["days"] = QuotaDays.history(for:provider,pace:pace,at:now,readings:readings)
    return result
  }

  private static func ranks(_ raw:Any?,sessions:Bool,within totals:Sum) -> [ObjectMap]? {
    guard let rows = raw as? [ObjectMap], rows.count <= rankLimit else { return nil }
    var aggregate = Sum(), previous = totals.total, output = [ObjectMap]()
    for (index,row) in rows.enumerated() {
      guard let value = Sum.checked(row), value.responses > 0,
            integer(row,"rank") == index+1, value.total <= previous,
            aggregate.include(value,within:totals) else { return nil }
      var canonical = value.fields
      canonical["rank"] = index+1
      if sessions {
        guard let kind = integer(row,"kind"), (0...2).contains(kind) else { return nil }
        canonical["kind"] = kind
      }
      guard Set(canonical.keys) == Set(row.keys) else { return nil }
      output.append(canonical)
      previous = value.total
    }
    return output
  }

  /// The controller checks the interval against its independently verified
  /// quota window. Emit only recomputed fields, ordinals and bounded counts.
  static func checked(_ raw:ObjectMap,window:ObjectMap,at now:Int) -> ObjectMap? {
    guard let input = window["pace"] as? ObjectMap,
          let pace = QuotaPace.checked(input,window:window,at:now),
          integer(raw,"from") == pace.from, integer(raw,"asOf") == pace.asOf,
          let change = QuotaPolicy.number(raw["changePoints"])?.doubleValue,
          change >= 0, abs(change-(pace.usedPct-pace.startUsedPct)) < 1e-9,
          let partial = bool(raw,"partial"), let truncated = bool(raw,"truncated"),
          !truncated || partial else { return nil }
    var reading = Reading(partial:partial,truncated:truncated)
    if let totals = raw["totals"] as? ObjectMap {
      guard pace.canExplain, let sum = Sum.checked(totals), Set(sum.fields.keys) == Set(totals.keys),
            let models = ranks(raw["models"],sessions:false,within:sum),
            let sessions = ranks(raw["sessions"],sessions:true,within:sum),
            partial || sum.responses == 0 || (!models.isEmpty && !sessions.isEmpty) else { return nil }
      reading.totals = sum
      reading.models = models
      reading.sessions = sessions
    } else if !partial || (!pace.canExplain && truncated) { return nil }
    var canonical = reading.result(pace)
    if let extra = raw["day"] {
      guard pace.canExplain, let day = extra as? ObjectMap,
            Set(day.keys) == ["midnight","from","startUsedPct","changePoints"],
            let midnight = integer(day,"midnight"), midnight > 0, midnight < pace.from,
            pace.reset-midnight <= pace.minutes*60+90, pace.asOf-midnight <= 93_600,
            let from = integer(day,"from"), (midnight...midnight+900).contains(from), from < pace.from,
            let start = QuotaPolicy.number(day["startUsedPct"])?.doubleValue, (0...pace.startUsedPct).contains(start),
            let difference = QuotaPolicy.number(day["changePoints"])?.doubleValue,
            difference >= 0, abs(difference-(pace.usedPct-start)) < 1e-9 else { return nil }
      canonical["day"] = ["midnight":midnight,"from":from,"startUsedPct":start,
                          "changePoints":QuotaPolicy.points(from:start,to:pace.usedPct)] as ObjectMap
    }
    guard Set(canonical.keys) == Set(raw.keys), raw["state"] as? String == canonical["state"] as? String else { return nil }
    return canonical
  }

  private static func points(_ change:Double) -> String {
    if change > 0 && change < 0.0001 { return "<0.0001 percentage points" }
    let value = change.formatted(.number.precision(.fractionLength(0...4)))
    return value + (value == 1.formatted() ? " percentage point" : " percentage points")
  }

  static func display(_ raw:ObjectMap,window:ObjectMap,at now:Int) -> ObjectMap? {
    guard let valid = checked(raw,window:window,at:now), let state = valid["state"] as? String,
          let from = integer(valid,"from"), let end = integer(valid,"asOf"),
          let change = valid["changePoints"] as? Double, let pace = window["pace"] as? ObjectMap,
          let deadline = integer(pace,"validUntil") else { return nil }
    let validUntil = min(deadline,integer(window,"paceValidUntil") ?? deadline,integer(window,"validUntil") ?? deadline)
    guard now < validUntil else { return nil }
    let title = state == "insufficient" ? "Need a second reading" : points(change) + " used in " + duration(end-from)
    var notes = [String](), rows = [String]()
    switch state {
    case "observed":
      guard let data = valid["totals"] as? ObjectMap, let totals = Sum.checked(data) else { return nil }
      rows.append("\(totals.responses.formatted()) " + (totals.responses == 1 ? "response" : "responses") + " · " + totals.text)
      for dimension in ["models","sessions"] {
        for item in valid[dimension] as? [ObjectMap] ?? [] {
          guard let count = Sum.checked(item), let rank = integer(item,"rank") else { return nil }
          let label:String
          switch integer(item,"kind") {
          case 0: label = "Session"
          case 1: label = "Helper session"
          case 2: label = "Session of unknown type"
          default: label = "Model"
          }
          rows.append("\(label) \(rank) · " + count.text)
        }
      }
      if totals.cacheKnown < totals.responses {
        notes.append("Cache reads reported for \(totals.cacheKnown) of \(totals.responses) responses.")
      }
      notes.append("Model and session ranks show the same recorded responses. These counts cannot establish a quota charge.")
    case "unexplained": notes.append("Unexplained change. No matching local responses were recorded.")
    case "empty": notes.append("No matching local responses were recorded.")
    case "unavailable": notes.append("Local activity history unavailable. The change remains unexplained.")
    default: notes.append("Two comparable readings from this reset cycle are needed.")
    }
    if state != "insufficient" {
      let dates = [from,end].map { dateAt($0).formatted(date:.abbreviated,time:.standard) }
      rows.insert("After \(dates[0]) through \(dates[1])",at:0)
      if let day = valid["day"] as? ObjectMap, let time = integer(day,"from"), let value = day["changePoints"] as? Double {
        let since = dateAt(time).formatted(date:.abbreviated,time:.standard)
        rows.insert("Since the first reading near local midnight (\(since)) · " + points(value),at:1)
      }
      if bool(valid,"truncated") == true { notes.append("Read limit reached. Counts or ranks may be incomplete.") }
      else if bool(valid,"partial") == true && state != "unavailable" { notes.append("Local history may be incomplete.") }
      notes.append("Other clients may contribute usage outside this computer.")
    }
    return ["title":title,"detail":notes.joined(separator:" "),"rows":rows,"asOf":end,"validUntil":validUntil]
  }
}
