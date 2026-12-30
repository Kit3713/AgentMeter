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

    let reference = expected.finance
    let date = reference.month.split(separator:"-").compactMap { Int($0) }
    guard date.count == 2, (1...12).contains(date[1]),
          reference.cards.count == 4, reference.sections.count == 4,
          reference.cards[3].title == "Local costs", reference.sections[3].title == "Local AI",
          reference.sections[3].rows.map(\.title) == ["Energy","Recent energy use","example-main"] else { throw Failure.records }
    let month = date[0]*12 + date[1]-1
    var panel = ObjectMap()
    // Present Local AI in the real dashboard. Its period is already closed,
    // so values and formatted disclosures are stable across separate processes.
    let view = FinanceView(group:"agent",initialMonth:month,initialSection:3) { value in panel = value }
    try capture("mixed-finance",AnyView(view),destination:output)
    let shown = try JSONDecoder().decode(FinanceEvidence.self,from:JSONSerialization.data(withJSONObject:panel))
    guard shown.by == "agent", shown.month == reference.month, shown.coverage == reference.coverage,
          shown.notice == reference.notice else { throw Failure.bitmap("finance period and coverage") }
    guard shown.cards == reference.cards else { throw Failure.bitmap("finance summary cards") }
    guard shown.sections == reference.sections else { throw Failure.bitmap("finance sections and disclosures") }
    print("PASS • SwiftUI direct and inclusive execution rows, hierarchy, 4 cards, 4 sections, electricity, hardware and API difference")
  }

  private struct PanelEvidence: Decodable {
    let tree: ExecutionPage
    let finance: FinanceEvidence
  }
  private struct FinanceEvidence: Decodable {
    struct Item: Decodable, Equatable {
      let title:String, note:String, value:String, detail:String
      let fraction:Double?, percentage:Double?
    }
    struct Section: Decodable, Equatable {
      let title:String, note:String, rows:[Item]
    }
    let by:String, month:String, coverage:String, notice:String
    let cards:[Item], sections:[Section]
  }
}
