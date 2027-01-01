// Linked into the disposable Linux helper only. No identities leave this process.
@_cdecl("am_linux_test_signal")
func linuxTestSignal(_ pid:Int32, _ birth:UInt64, _ at:Int64, _ now:Int64,
                     _ name:UnsafePointer<CChar>) {
  let tree = AIBehavior.Tree(pid:Int(pid),birth:birth)
  guard let signal = AIBehavior.Signal(rawValue:String(cString:name)), signal == .cloudRead,
        var review = ObserverReview(verifiedTree:tree) else { fatalError("Invalid canary signal") }
  let response = review.observe(signal,from:tree,at:Int(at),now:Int(now),coverage:.partial)
  let report = response.report
  precondition(report.observed == 1 && report.coverage == .partial && report.dropped == 0)
  precondition(report.findings.count == 1 && report.findings[0].rule == .secretAccess &&
               report.findings[0].signals == [.cloudRead] && report.findings[0].severity == .high)
  precondition(response.capture == nil)
  review.revoke()
  let revoked = review.observe(signal,from:tree,at:Int(at),now:Int(now),coverage:.partial)
  precondition(revoked.report.coverage == .unavailable && revoked.report.findings.isEmpty)
  print("PASS synthetic Linux read reached shared rule under partial coverage and stopped on revocation")
}
