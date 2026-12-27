import Foundation

/// A bounded, read-only check. Expiration never implies a reset to zero.
/// Keep the caller's profile selection stable for the duration of the wait.
enum QuotaWait {
  static func run(_ args:[String], now:Int) throws -> ObjectMap {
    let values = args.first == "--account" ? args.dropFirst() : args[...]
    let invalid = EngineFailure(Report.waitGuide)
    guard let name = values.first, !name.hasPrefix("--"), let index = QuotaPolicy.index(name),
          QuotaPolicy.supported(index) else { throw invalid }
    var options = [String:String](), it = values.dropFirst().makeIterator()
    while let flag = it.next() {
      guard options[flag] == nil else { throw invalid }
      if flag == "--json" { options[flag] = ""; continue }
      guard ["--window","--below","--timeout"].contains(flag),
            let value = it.next(), !value.hasPrefix("--") else { throw invalid }
      options[flag] = value
    }
    guard let window = options["--window"], window == "5h" || window == "7d",
          let below = Double(options["--below"] ?? ""), below.isFinite, below > 0, below <= 100,
          let timeout = Int(options["--timeout"] ?? "86400"), (0...604800).contains(timeout)
    else { throw invalid }
    let minutes = window == "5h" ? 300 : 10080
    let deadline = ProcessInfo.processInfo.systemUptime + Double(timeout)
    var date = now
    while true {
      let observation = QuotaReadings([index], now:date, latest:true, waiting:true)
      let key = QuotaBridge.key(index,minutes)
      if let sample = observation.values[key], sample.valid(date), sample.used < below,
         var row = QuotaBridge.windows([sample],now:date)[key] as? ObjectMap {
        row["account"] = keys[index]
        row["schema"] = 1
        return row
      }
      let remaining = deadline - ProcessInfo.processInfo.systemUptime
      guard remaining > 0 else { throw EngineFailure("Timeout waiting for a fresh reading below the threshold.",3) }
      Thread.sleep(forTimeInterval:min(15,remaining))
      date = epoch()
    }
  }

  static func table(_ row:ObjectMap) -> String {
    guard let id = row["account"] as? String, let minutes = row["minutes"] as? Int,
          let used = row["usedPct"] as? Double, let left = row["remainingPct"] as? Double else { return "" }
    let window = minutes == 300 ? "5h" : "7d"
    let values = used.formatted(.number.precision(.fractionLength(0...4))) + "% used · " +
      left.formatted(.number.precision(.fractionLength(0...4))) + "% left"
    return [id,window,values].joined(separator:" ")
  }
}
