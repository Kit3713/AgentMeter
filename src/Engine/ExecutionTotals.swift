import Foundation

/// One additive partition. Responses belong to a single session, turn or helper.
/// Process counters belong to exactly one process lifetime. Each optional counter
/// carries its own coverage so an observed zero survives a partial rollup.
struct ExecutionTotals {
  private struct Reading<Value: AdditiveArithmetic> {
    var value = Value.zero
    var known = 0
    mutating func record(_ measurement: Value?) {
      guard let measurement else { return }
      known += 1
      value += measurement
    }
    mutating func combine(_ other: Self) {
      value += other.value
      known += other.known
    }
    var json: Any { known > 0 ? value as Any : NSNull() }
  }

  private var counts = Counts()
  private var price = APICost()
  private var writes = 0, thoughts = 0
  private var tools = Reading<Int>(), failed = Reading<Int>(), blocked = Reading<Int>(), limited = Reading<Int>()
  private var cpu = Reading<Double>(), gpu = Reading<Double>()
  private var memory = Reading<Int>(), read = Reading<Int>(), written = Reading<Int>()
  private(set) var processes = 0
  var records: Int { price.records }

  mutating func add(_ fact: Fact) {
    let c = fact.counts
    counts += c
    price += fact.cost
    if c.write != nil { writes += 1 }
    if c.reasoning != nil { thoughts += 1 }
    if let n = c.telemetry?["tool-calls"], n >= 0 { tools.record(n) }
    if let outcome = c.telemetry?["finish-code"], (1...Report.outcomes.count).contains(outcome) {
      let stop = Report.outcomes[outcome - 1]
      failed.record(stop == "failed" ? 1 : 0)
      blocked.record(stop == "blocked" ? 1 : 0)
      limited.record(stop == "limited" ? 1 : 0)
    }
  }

  mutating func add(_ row: ImpactRow, validInterval: Bool) {
    processes += 1
    if let n = row.memory, n >= 0 { memory.record(n) }
    guard validInterval else { return }
    if let n = row.read, n >= 0 { read.record(n) }
    if let n = row.written, n >= 0 { written.record(n) }
    if let n = row.cpu, n.isFinite, n >= 0 { cpu.record(n) }
    if let n = row.gpuMsPerSecond, n.isFinite, n >= 0 { gpu.record(n) }
  }

  mutating func combine(_ other: Self) {
    counts += other.counts
    price += other.price
    writes += other.writes
    thoughts += other.thoughts
    tools.combine(other.tools)
    failed.combine(other.failed)
    blocked.combine(other.blocked)
    limited.combine(other.limited)
    processes += other.processes
    memory.combine(other.memory)
    cpu.combine(other.cpu)
    read.combine(other.read)
    written.combine(other.written)
    gpu.combine(other.gpu)
  }

  func json(_ load: Load?, details: Bool) -> [String: Any] {
    var result: [String: Any] = ["records": records, "processes": processes]
    if records > 0 {
      result["total"] = counts.total
      result["pricedRecords"] = price.priced
      result["estimatedUSD"] = price.details["estimatedUSD"]
      if details || tools.known > 0 { result["toolCalls"] = tools.json }
      if details || failed.known > 0 {
        result["failed"] = failed.json
        result["blocked"] = blocked.json
        result["limited"] = limited.json
      }
      if details {
        result["input"] = counts.fresh
        result["cached"] = counts.cached
        result["output"] = counts.output
        result["write"] = counts.write as Any? ?? NSNull()
        result["thinking"] = counts.reasoning as Any? ?? NSNull()
        result["writeKnown"] = writes
        result["thinkingKnown"] = thoughts
        result["toolCallsKnown"] = tools.known
        result["stopKnown"] = failed.known
        result.merge(price.details) { old, _ in old }
      }
    }
    if processes > 0 {
      let measured = cpu.known == 0 ? nil : cpu.value
      result["cpuPercent"] = load?.share(measured) as Any? ?? NSNull()
      result["cpuCores"] = measured.map { $0 / 100 } as Any? ?? NSNull()
      result["memoryBytes"] = memory.json
      result["readBytes"] = read.json
      result["writtenBytes"] = written.json
      if details || gpu.known > 0 { result["gpuMsPerSecond"] = gpu.json }
      if details {
        result["cpuKnown"] = cpu.known
        result["memoryKnown"] = memory.known
        result["readKnown"] = read.known
        result["writtenKnown"] = written.known
        result["gpuKnown"] = gpu.known
      }
    }
    return result
  }
}
