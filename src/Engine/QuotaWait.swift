import Foundation

/// A bounded, read-only check. Expiration never implies a reset to zero.
/// Keep the caller's profile selection stable for the duration of the wait.
enum QuotaWait {
  static let interval:TimeInterval = 15
  static let timedOut = EngineFailure("Timeout waiting for a fresh reading below the threshold.",3)
  struct Threshold {
    let window:String
    let below:Double
    let timeout:Int
    var minutes:Int { window == "5h" ? 300 : 10080 }

    init?(_ options:[String:String]) {
      guard let window = options["--window"], window == "5h" || window == "7d",
            let below = Double(options["--below"] ?? ""), below.isFinite, below > 0, below <= 100,
            let timeout = Int(options["--timeout"] ?? ""), (0...604800).contains(timeout) else { return nil }
      self.window = window
      self.below = below
      self.timeout = timeout
    }
    func satisfied(_ used:Double) -> Bool { used >= 0 && used < below }
  }

  /// The managed reporter checks this once and exits. Both wait modes need
  /// a fresh producer heartbeat before trusting any indexed quota sample.
  static func current(_ index:Int, minutes:Int, now:Int) -> Sample? {
    let observation = QuotaReadings([index],now:now,latest:true,waiting:true)
    guard let sample = observation.values[QuotaBridge.key(index,minutes)], sample.valid(now) else { return nil }
    return sample
  }

  static func run(_ args:[String], now:Int,
                  uptime:() -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                  pause:(TimeInterval) -> Void = { Thread.sleep(forTimeInterval:$0) }) throws -> ObjectMap {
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
    if options["--timeout"] == nil { options["--timeout"] = "86400" }
    guard let threshold = Threshold(options) else { throw invalid }
    let deadline = uptime() + Double(threshold.timeout)
    let key = QuotaBridge.key(index,threshold.minutes)
    var date = now
    while true {
      if let sample = current(index,minutes:threshold.minutes,now:date), threshold.satisfied(sample.used),
         var row = QuotaBridge.windows([sample],now:date)[key] as? ObjectMap {
        guard threshold.timeout == 0 || uptime() < deadline else { throw timedOut }
        row["account"] = keys[index]
        row["schema"] = 1
        return row
      }
      let remaining = deadline - uptime()
      guard remaining > 0 else { throw timedOut }
      pause(min(interval,remaining))
      guard uptime() < deadline else { throw timedOut }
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
