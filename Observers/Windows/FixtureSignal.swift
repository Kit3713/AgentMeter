// Only for ScopedReadTest. Never use aggregate process I/O as a live secret-read signal.
@main
struct WindowsFixtureSignal {
  static func main() {
    var positive = 0, controls = 0
    while let line = readLine() {
      let fields = line.split(separator:" ")
      guard fields.count == 4, let pid = Int(fields[1]), let birth = UInt64(fields[2]),
            let at = Int(fields[3]), pid > 0, birth > 0, at > 0 else {
        fatalError("Missing fixture identity")
      }
      let tree = AIBehavior.Tree(pid:pid,birth:birth)
      var behavior = AIBehavior()
      var events = [AIBehavior.Event]()
      switch fields[0] {
      case "fixtureRead":
        // The disposable object models a synthetic environment file. No inference
        // about the name or contents of any real document can be made here.
        events.append(.init(at:at,signal:.environmentRead,source:.os,tree:tree))
      case "partial","noWitness": break
      default: fatalError("Unrecognized fixture observation")
      }
      let report = behavior.ingest(events,at:at,coverage:.partial)
      precondition(report.coverage == .partial && report.observed == events.count && report.dropped == 0)
      if events.isEmpty {
        precondition(report.findings.isEmpty)
        controls += 1
      } else {
        precondition(report.findings.count == 1 && report.findings[0].rule == .secretAccess &&
          report.findings[0].signals == [.environmentRead] && report.findings[0].severity == .high)
        positive += 1
      }
    }
    precondition(positive == 1 && controls == 3)
    print("PASS Windows fixture reached shared rule under partial coverage, three negative controls")
  }
}
