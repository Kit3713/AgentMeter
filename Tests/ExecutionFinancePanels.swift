import AppKit
import SwiftUI

extension PanelPreviews {
  /// The installed CLI supplies the comparison document after checking its
  /// contents against independent expectations. Observe both real views.
  @MainActor static func executionFinance() throws {
    guard let profile = try EngineContext.fixture(), EngineContext.active == nil,
          profile.home.standardizedFileURL.path == home.standardizedFileURL.path,
          profile.home.lastPathComponent.hasPrefix("agentmeter-execution-") else { throw Failure.profile }
    let file = profile.home.appendingPathComponent("execution-parity.json")
    guard let expected = ExecutionSnapshot.read(PanelEvidence.self,file),
          expected.tree.rows.count == 13, expected.tree.overall.total == 204_200 else { throw Failure.records }
    let output = profile.home.appendingPathComponent(UUID().uuidString,isDirectory:true)
    try fm.createDirectory(at:output,withIntermediateDirectories:false)
    NSApplication.shared.setActivationPolicy(.accessory)
    for direct in [false,true] {
      var display: ExecutionPage?
      let page = EngineContext.$active.withValue(profile) {
        ExecutionView(direct:direct) { report, mode in
          if direct == mode { display = report }
        }
      }
      try capture(direct ? "direct" : "inclusive",AnyView(page),destination:output)
      guard let display, display.overall == expected.tree.overall,
            display.rows.count == expected.tree.rows.count else { throw Failure.bitmap("execution totals") }
      for (node, reference) in zip(display.rows, expected.tree.rows) {
        let visible = node.values(direct:direct)
        guard node.id == reference.id, node.parent == reference.parent, node.depth == reference.depth,
              node.label == reference.label, node.state == reference.state, node.kind == reference.kind,
              node.confidence == reference.confidence, visible == (direct ? reference.direct : reference.inclusive)
        else { throw Failure.bitmap("execution row") }
        if node.id == "CC-task" {
          guard visible.tokens == (direct ? 50_000 : 200_000).formatted(),
                visible.price == (direct ? "$0.22" : "$0.82*"),
                visible.writtenBytes == (direct ? nil : 50_000) else { throw Failure.bitmap("branch labels") }
        }
      }
    }

    var panel = ObjectMap()
    let view = FinanceView(group:"agent") { value in panel = value }
    try capture("mixed-finance",AnyView(view),destination:output)
    let shown = try JSONDecoder().decode(FinanceEvidence.self,from:JSONSerialization.data(withJSONObject:panel))
    guard shown.by == "agent", shown.coverage == expected.finance.coverage,
          shown.cards.count == 4, shown.sections.count == 4,
          shown.cards.prefix(3) == expected.finance.cards.prefix(3),
          shown.sections.prefix(3) == expected.finance.sections.prefix(3) else { throw Failure.bitmap("finance") }
    print("PASS • SwiftUI direct and inclusive execution rows, hierarchy, finance components, budgets and plan")
  }

  // Local hardware amortization changes with the elapsed second. Cost inputs
  // are tested against the CLI's exact time range in execution_parity.py.
  private struct PanelEvidence: Decodable {
    let tree: ExecutionPage
    let finance: FinanceEvidence
  }
  private struct FinanceEvidence: Decodable {
    struct Item: Decodable, Equatable {
      let title:String, note:String, value:String, detail:String
    }
    struct Section: Decodable, Equatable {
      let title:String, note:String, rows:[Item]
    }
    let by:String, coverage:String
    let cards:[Item], sections:[Section]
  }
}
