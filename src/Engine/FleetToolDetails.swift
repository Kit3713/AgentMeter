import Foundation
import AgentMeterCore

extension FleetProjection {
  /// Model histograms use only the shared accumulator's dimension names,
  /// units and bucket edges. Partial and absent observations stay distinct.
  private static let dimensions:[ModelDistribution] = {
    var profile = AMModelProfile()
    return ModelDistribution.titles.indices.map { ModelDistribution(&profile,$0) }
  }()

  func detail(_ input:ObjectMap) throws -> ObjectMap {
    var row = fields(input,"spanSeconds thinkingEligibleOutput writeEligibleInput " + Self.model + " " +
      Report.extras.flatMap { [$0,$0+"Known"] }.joined(separator:" "))
    if query.permission == .costs { row.merge(fields(input,"estimatedUSD pricedRecords")) { _,new in new } }
    if let rates = input["observedOutput"] as? ObjectMap {
      row["observedOutput"] = fields(rates,"from until lastMinuteTPS peakMinuteTPS averageTPS peakAt")
    }
    guard let data = input["distributions"] as? ObjectMap else { return row }
    var distributions = ObjectMap()
    for dimension in Self.dimensions {
      guard let source = data[dimension.key] as? ObjectMap else { continue }
      var item = fields(source,"samples min max p50Bin p90Bin p95Bin p99Bin")
      guard let bins = source["counts"] as? [Int], bins.count == dimension.bins.count,
            bins.allSatisfy({ (0...1_000_000_000_000).contains($0) }),
            let sum = item["samples"] as? Int, sum > 0, sum == bins.reduce(0,+),
            ["p50Bin","p90Bin","p95Bin","p99Bin"].allSatisfy({
              guard let index = item[$0] as? Int else { return false }
              return bins.indices.contains(index)
            }) else { throw FleetTools.corrupt }
      item["counts"] = bins
      item["unit"] = dimension.unit
      item["upperInclusive"] = dimension.bounds
      if !dimension.volume.isEmpty {
        guard let volume = source["tokensByBin"] as? [Int], volume.count == bins.count,
              volume.allSatisfy({ $0 >= 0 }) else { throw FleetTools.corrupt }
        item["tokensByBin"] = volume
      }
      distributions[dimension.key] = item
    }
    row["distributions"] = distributions
    return row
  }

  func labDetail(_ input:ObjectMap) throws -> ObjectMap {
    var row = fields(input,"multipleStreams beforeLastAt afterFirstAt concurrency queueDepth inputBand outputBand cachedBand")
    let privateFields = [("selectionKey","cohortID"),("hostID","hardwareID"),
                         ("backend","backendID"),("quantization","quantizationID")]
    for (raw,masked) in privateFields {
      row[masked] = try secret(input[key == nil ? masked : raw],section:"lab-"+masked)
    }
    row["platform"] = allowed(input["platform"],["macos","linux","windows"])
    row["confidence"] = state(input,"confidence")
    row["severity"] = state(input,"severity")
    if let values = input["slower"] as? [String] {
      row["slower"] = Array(Set(values).intersection(LabStatistics.timingKeys + LabStatistics.speeds)).sorted()
    }
    for key in ["beforeMedianTokens","afterMedianTokens"] {
      if let sizes = input[key] as? ObjectMap { row[key] = fields(sizes,"input output fresh") }
    }
    if let samples = input["timeline"] as? [ObjectMap] {
      guard samples.count <= 48 else { throw FleetTools.corrupt }
      let counters = ["decode-tps","prefill-tps","reported-tps","ttft-ms","queue-ms","load-ms"]
      let names = "from completed failures restarts " + counters.flatMap { [$0,$0+"Known"] }.joined(separator:" ")
      row["timeline"] = samples.map { fields($0,names) }
    }
    return row
  }
}

extension FleetProjection {
  func incidentEvidence(_ source:ObjectMap) throws -> ObjectMap {
    let metrics = """
      minimum minimumSeconds lastActivity cpuCores sampleSeconds readBytes writtenBytes minimumJobSeconds
      minimumQuietSeconds lastAt baselineCores atMost atLeast minimumIncrease minimumFactor medianAbsoluteDeviation
      minimumRecordsPerWindow freshInput baselineFreshInput context concurrency inputBand outputBand cachedBand
      """.replacingOccurrences(of:"\n",with:" ")
    var item = fields(source,metrics)
    if query.name == .incidentCosts { item.merge(fields(source,"assumedRecords")) { _,new in new } }
    item["method"] = allowed(source["method"],["runtime-reported generation","timed decode"])
    item["basis"] = allowed(source["basis"],["median per 15 min","median per request"])
    item["state"] = allowed(source["state"],["cold","warm"])
    item["model"] = try secret(source["model"],section:"model")
    item["account"] = try secret(source["account"],section:"account")
    item["modelRevision"] = try secret(source["modelRevision"],section:"revision")
    return item
  }

  func processID(_ raw:ObjectMap) throws -> String? {
    guard key != nil else { return try secret(raw["processID"],section:"process") }
    guard let pid = raw["pid"] as? Int, pid > 0,
          let rawBorn = raw["born"] as? NSNumber, let born = UInt64(rawBorn.stringValue), born > 0 else { return nil }
    return try secret("\(pid)/\(born)",section:"process")
  }

  /// Account models and process-overlap traffic use dictionaries keyed by
  /// local display names. Expose ranked opaque keys with bounded numeric data.
  func models(_ source:Any?,dimension:String,counts:Bool) throws -> [ObjectMap]? {
    guard let source else { return nil }
    if key == nil {
      guard let rows = source as? [ObjectMap], rows.count <= query.limit else { throw FleetTools.corrupt }
      return try rows.map { raw in
        var item = fields(raw,counts ? "total input cached output" : "tokens")
        item["key"] = try secret(raw["key"],section:dimension)
        return item
      }
    }
    guard let data = source as? ObjectMap else { return nil }
    let amounts = data.mapValues { value in
      if let row = value as? ObjectMap { return row["total"] as? Int ?? 0 }
      return value as? Int ?? 0
    }
    let sorted = amounts.keys.sorted {
      let a = amounts[$0] ?? 0, b = amounts[$1] ?? 0
      return a == b ? $0 < $1 : a > b
    }
    return try sorted.prefix(query.limit).map { name in
      var row = counts ? fields(data[name] as? ObjectMap ?? [:],"total input cached output") :
        ["tokens":amounts[name] ?? 0]
      row["key"] = try secret(name,section:dimension)
      return row
    }
  }
}
