import Foundation
import AgentMeterCore

/// Stable order of the original dashboard columns. The local UI stores
/// selections by position. Accounting, rates and rounding stay in Report.
enum DashboardMetric {
  static let base = ["total","input","cached","output","uncached","responses","write","thinking",
                     "peak-uncached","long-input","cache-rate","average-output"]
  static let keys = base + Report.extras + ["api-microusd"]
}

@_cdecl("am_engine_v1_detail_name")
public func desktopDetailName(_ offset:Int32, _ output:UnsafeMutablePointer<CChar>?, _ capacity:Int32) -> Int32 {
  guard let output, Report.extras.indices.contains(Int(offset)) else { return 0 }
  let name = Report.extras[Int(offset)]
  let size = name.utf8.count + 1
  guard size <= capacity else { return 0 }
  name.withCString { output.update(from:$0,count:size) }
  return Report.outcomes.contains(name) ? 2 : 1
}

@_cdecl("am_engine_v1_cache_evidence")
public func cacheEvidence(_ cached:Int64, _ known:Int64, _ records:Int64) -> Int32 {
  guard known >= -1, records >= -1 else { return 0 }
  let reading = CacheReading(Int(cached),known:known == -1 ? nil : Int(known),records:records == -1 ? nil : Int(records))
  return reading.value == nil ? 0 : reading.partial ? 1 : 2
}

@_cdecl("am_engine_v1_cache_rate")
public func measuredCacheRate(_ fresh:Int64, _ cached:Int64, _ known:Int64, _ records:Int64) -> Double {
  guard fresh >= 0, cacheEvidence(cached,known,records) != 0 else { return -1 }
  return am_cache_percent(fresh,cached)
}

@_cdecl("am_engine_v1_bucket_metric")
public func desktopBucketMetric(_ bucket:UnsafePointer<AMBucketV1>?, _ slot:Int32,
                                _ cacheKnown:Int64, _ sum:Int64, _ samples:Int64, _ duration:Int64) -> Int64 {
  let index = Int(slot)
  guard let bucket, DashboardMetric.keys.indices.contains(index) else { return -1 }
  let metric = DashboardMetric.keys[index]
  if Report.extras.indices.contains(index-DashboardMetric.base.count) {
    return Int64(Report.Values.detail(metric,sum:Int(sum),samples:Int(samples),duration:Int(duration)) ?? -1)
  }
  let b = bucket.pointee
  guard b.fresh >= 0, b.cached >= 0, b.output >= 0, b.records >= 0,
        b.fresh <= Int64.max-b.cached, b.fresh+b.cached <= Int64.max-b.output else { return -1 }
  if metric == "cached" {
    return cacheEvidence(b.cached,cacheKnown,b.records) == 0 ? -1 : b.cached
  }
  var row = Report.Values()
  row.counts = Counts(fresh:Int(b.fresh),cached:Int(b.cached),output:Int(b.output),
                      write:b.writesKnown > 0 ? Int(b.write) : nil,
                      reasoning:b.thinkingKnown > 0 ? Int(b.thinking) : nil)
  row.requests = Int(b.records)
  row.cacheKnown = Int(cacheKnown)
  row.peakUncached = Int(b.peak)
  row.longInput = Int(b.longInput)
  row.cost = APICost(input:b.inputUSD,cached:b.cachedUSD,output:b.outputUSD,writes:b.writeUSD,
                     priced:Int(b.priced),records:row.requests,assumed:Int(b.assumed))
  return Int64(row.value(metric) ?? -1)
}
