import Foundation

/// Preserve the two matched sums. An overall Wh total can include failures
/// and cannot establish which output tokens correspond to measured energy.
struct LabOutputEnergy: Codable, Equatable {
  enum Scope:String,Codable { case request, incompatible }
  var scope = Scope.request
  var eligible = 0
  var outputTokens = 0
  var eligibleWh = 0.0

  mutating func add(_ counts:Counts, evidence:LabEvidence?) {
    guard let evidence, evidence.kind == .request, evidence.multipleStreams != true, evidence.incompleteOutput != true,
          counts.output > 0 || evidence.reportedZeroOutput == true,
          (counts.telemetry?["finish-code"] ?? 1) == 1, counts.telemetry?["timing-conflict"] != 1,
          counts.telemetry?["remote-execution"] != 1, (0...2_000_000_000).contains(counts.output)
    else { return }
    if evidence.energyScopeConflict == true { scope = .incompatible; return }
    guard let wh = evidence.energyWh, wh > 0, wh <= 1_000_000 else { return }
    eligible += 1
    outputTokens += counts.output
    eligibleWh += wh
  }

  var tokensPerJoule:Double? {
    guard scope == .request, eligible > 0, eligibleWh > 0 else { return nil }
    let ratio = Double(outputTokens) / (3_600 * eligibleWh)
    return ratio.isFinite ? ratio : nil
  }

  func valid(completed:Int) -> Bool {
    guard (0...100_000).contains(completed), (0...completed).contains(eligible),
          (0...eligible*2_000_000_000).contains(outputTokens),
          (0...(Double(eligible)*1_000_000)).contains(eligibleWh) else { return false }
    return eligible == 0 ? eligibleWh == 0 : eligibleWh > 0
  }

  func report(requests:Int,failures:Int,suppress:Bool = false) -> ObjectMap {
    let value = suppress ? nil : tokensPerJoule
    let label = value.map { n in
      String(format:(n > 0 && n < 0.01) || n >= 1_000_000 ? "%.3g" : "%.2f",locale:Locale(identifier:"en_US_POSIX"),n)
    } ?? "Unavailable"
    var detail = "\(eligible) of \(requests) " + (requests == 1 ? "request" : "requests")
    if failures > 0 { detail += " · \(failures) failed" }
    if eligible > 0 {
      let wh = String(format:"%.6g",locale:Locale(identifier:"en_US_POSIX"),eligibleWh)
      let joules = String(format:"%.6g",locale:Locale(identifier:"en_US_POSIX"),eligibleWh * 3_600)
      detail += " · \(outputTokens) output tokens / \(joules) J (\(wh) Wh attributed)"
    } else { detail += " · No eligible output and energy pairs" }
    if scope == .incompatible { detail += " · Incompatible energy scope" }
    return ["scope":scope.rawValue,"requests":requests,"failures":failures,"eligible":eligible,
            "outputTokens":outputTokens,"eligibleWh":eligibleWh,"joules":eligibleWh * 3_600,
            "tokensPerJoule":value as Any? ?? NSNull(),"value":label,"detail":detail]
  }

  static func comparison(_ old:Self,_ new:Self,counts:(Int,Int),blocked:Bool) -> ObjectMap {
    let show = !blocked && old.tokensPerJoule != nil && new.tokensPerJoule != nil
    let a = old.report(requests:counts.0,failures:0,suppress:!show)
    let b = new.report(requests:counts.1,failures:0,suppress:!show)
    let value = show ? (a["value"] as? String ?? "—") + " → " + (b["value"] as? String ?? "—") : "Unavailable"
    let reason = blocked ? "Workload or period mismatch" : "Matched completions only"
    return ["before":a,"after":b,"blocked":blocked,"value":value,
            "detail":reason + " · Before " + (a["detail"] as? String ?? "") + " · After " + (b["detail"] as? String ?? "")]
  }
}

/// Older controllers require an exact embedded report. Keep this small
/// numeric extension beside it and rebuild the text and ratios on receipt.
struct LabEnergyReceipt: Codable {
  let rowID:String?
  let before:LabOutputEnergy?
  let current:LabOutputEnergy
  let blocked:Bool

  private static func identity(_ row:ObjectMap) -> String? {
    (row["cohortID"] ?? row["model"]) as? String
  }

  static func extract(_ local:ObjectMap,projected:ObjectMap,query:FleetToolQuery) throws -> [Self]? {
    let raw = local["rows"] as? [ObjectMap] ?? []
    let rows = projected["rows"] as? [ObjectMap] ?? []
    guard rows.count == min(query.limit,raw.count) else { throw FleetTools.corrupt }
    func reading(_ value:Any?) throws -> LabOutputEnergy {
      guard let source = value as? ObjectMap else { throw FleetTools.corrupt }
      return try JSONDecoder().decode(LabOutputEnergy.self,from:JSONSerialization.data(withJSONObject:source))
    }
    let values = try zip(raw,rows).map { item,row -> Self in
      guard let energy = item["efficiency"] as? ObjectMap else { throw FleetTools.corrupt }
      let pair = query.name == .compare
      return try Self(rowID:identity(row),before:pair ? reading(energy["before"]) : nil,
                      current:reading(pair ? energy["after"] : energy),blocked:energy["blocked"] as? Bool == true)
    }
    return values.isEmpty ? nil : values
  }

  static func restore(_ evidence:[Self]?,in result:inout ObjectMap,query:FleetToolQuery) throws {
    guard var rows = result["rows"] as? [ObjectMap], evidence == nil || evidence?.count == rows.count
    else { throw FleetTools.corrupt }
    for i in rows.indices {
      guard let item = evidence?[i] else {
        rows[i]["efficiency"] = ["value":"Unavailable","detail":"Reporter did not provide paired request energy."]
        continue
      }
      let row = rows[i]
      guard item.rowID == identity(row) else { throw FleetTools.corrupt }
      if query.name == .compare {
        guard let old = item.before, let a = row["beforeRequests"] as? Int, let b = row["afterRequests"] as? Int,
              old.valid(completed:a), item.current.valid(completed:b) else { throw FleetTools.corrupt }
        let mismatch = ["partial-index","overlapping-versions","workload-shift"].contains(row["assessment"] as? String ?? "")
        rows[i]["efficiency"] = LabOutputEnergy.comparison(old,item.current,counts:(a,b),
          blocked:item.blocked || mismatch || result["partial"] as? Bool == true)
      } else {
        let energy = (row["metrics"] as? [String:ObjectMap])?["energy-wh"]
        let measured = energy?["samples"] as? Int ?? 0
        guard item.before == nil, !item.blocked, let n = row["requests"] as? Int, (0...100_000).contains(n),
              let failures = row["failures"] as? Int, (0...n).contains(failures),
              item.current.valid(completed:n-failures), row["completed"] as? Int == n-failures,
              (item.current.eligible...n).contains(measured),
              item.current.eligibleWh <= ((row["energyWh"] as? NSNumber)?.doubleValue ?? 0)
        else { throw FleetTools.corrupt }
        rows[i]["efficiency"] = item.current.report(requests:n,failures:failures)
      }
    }
    result["rows"] = rows
  }
}
