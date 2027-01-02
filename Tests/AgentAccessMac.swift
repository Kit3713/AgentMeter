#if os(macOS) && !SWIFT_PACKAGE
import Foundation

/// Presentation-only fixtures. No files, prompts, notification center,
/// application windows, Keychain or policy changes.
@MainActor enum AgentAccessMacTests {
  @MainActor private final class Demo {
    var now = 1_800_000_045
    var current = true,focused = true,denied = false,prompt = false
    var mode = AgentAccess.Mode.allow,recording = false
    var summaries = 0,changes = 0,verifications = 0,reads = 0,clears = 0
    var onVerify:(() -> Void)?
    var onRead:(() -> Void)?
    var row:ObjectMap {
      ["hour":now/3600*3600,"source":"mcp","scope":"local","operation":"activity",
       "allowed":true,"count":60,"extra":"never displayed"]
    }
    var report:ObjectMap {
      ["mode":mode.rawValue,"recording":recording,"asOf":now,"configured":true,"protection":"owner"]
    }
    func model() -> AccessPanelModel {
      let client = AccessPanelClient(send:{ [self] request in
        switch request {
        case .summary:
          summaries += 1
          return report
        case .history:
          reads += 1
          onRead?()
          let second = row.merging(["scope":"machine","allowed":false,"count":4]) { _,value in value }
          return report.merging(["historyAvailable":true,"events":[row,second]]) { _,value in value }
        case let .change(prior,next,record,clear):
          guard prior.mode == mode,prior.recording == recording else { throw EngineFailure("synthetic stale receipt") }
          mode = next
          recording = record
          changes += 1
          if clear { clears += 1 }
          return report
        }
      },verify:{ [self] in
        verifications += 1
        onVerify?()
        if denied { throw EngineFailure("synthetic authentication error") }
      },prompting:{ self.prompt },focused:{ _ in self.focused })
      return AccessPanelModel(client:client,current:{ self.current },clock:{ self.now })
    }
  }

  private static func finish(_ model:AccessPanelModel) {
    let end = Date(timeIntervalSinceNow:2)
    while model.busy,Date() < end { RunLoop.main.run(until:Date(timeIntervalSinceNow:0.01)) }
    precondition(!model.busy)
  }

  static func run() {
    let demo = Demo(),model = demo.model()
    demo.current = false
    model.refresh()
    model.change(mode:.noMCP)
    model.present()
    precondition(!model.presented && !model.busy && demo.summaries == 0)
    demo.current = true
    model.refresh()
    finish(model)
    precondition(model.summary?.mode == .allow && demo.verifications == 0 && demo.reads == 0)
    model.change(mode:.noMCP)
    finish(model)
    model.change(record:true)
    finish(model)
    model.change(mode:.noAutomation)
    finish(model)
    precondition(demo.changes == 3 && demo.verifications == 0 && demo.mode == .noAutomation && demo.recording)

    demo.denied = true
    model.change(mode:.allow)
    finish(model)
    model.change(record:false)
    finish(model)
    model.change(clear:true)
    finish(model)
    model.present()
    model.beginReview()
    finish(model)
    precondition(demo.verifications == 4 && demo.changes == 3 && demo.reads == 0 && demo.clears == 0)
    precondition(!model.message.contains("synthetic") && model.review == nil && !model.presented)

    demo.denied = false
    demo.onVerify = { demo.prompt = true; model.lostFocus(); demo.prompt = false }
    model.present()
    precondition(demo.reads == 0)
    model.beginReview()
    finish(model)
    precondition(demo.verifications == 5 && demo.reads == 1 && model.presented)
    precondition(model.review?.total(allowed:true) == "60+" && model.review?.total(allowed:false) == "4")
    precondition(model.review?.rows.count == 2 && model.review?.rows.first?.subject == "MCP · This computer · Activity")
    model.lostFocus()
    precondition(model.review == nil && !model.presented)
    demo.onVerify = nil
    model.present()
    model.beginReview()
    finish(model)
    precondition(demo.verifications == 6 && demo.reads == 2)
    demo.now += 45
    model.tick()
    precondition(model.review == nil && !model.presented)
    model.change(clear:true)
    finish(model)
    precondition(demo.verifications == 7 && demo.clears == 1)
    model.change(mode:.noMCP)
    finish(model)
    model.change(record:false)
    finish(model)
    precondition(demo.verifications == 9 && !demo.recording && demo.mode == .noMCP)

    // A mode change made elsewhere while the identity prompt was open
    // invalidates the old expected pair and never weakens the newer policy.
    demo.onVerify = { demo.mode = .noAutomation }
    model.change(mode:.allow)
    finish(model)
    precondition(model.summary == nil && demo.mode == .noAutomation && !model.message.contains("synthetic"))
    model.refresh()
    finish(model)
    demo.onVerify = { model.leave() }
    model.change(mode:.allow)
    finish(model)
    precondition(model.summary == nil && demo.mode == .noAutomation)
    demo.onVerify = nil
    model.refresh()
    finish(model)
    demo.onRead = { model.leave() }
    model.present()
    model.beginReview()
    finish(model)
    precondition(model.review == nil && model.summary == nil && !model.presented)

    let newest = demo.now/3600*3600
    for field in [["count":true],["count":61],["hour":newest-24*3600],["hour":demo.now],["hour":newest+3600],
                  ["operation":"unknown"],["allowed":1],["scope":"unrecognized"]] as [ObjectMap] {
      let row = demo.row.merging(field) { _,new in new }
      precondition(AccessReview.Row(row,asOf:demo.now) == nil)
    }
    precondition(AccessReview(["historyAvailable":false,"events":[]],asOf:demo.now) == nil)
    precondition(AccessReview(["historyAvailable":true,"events":[demo.row,demo.row]],asOf:demo.now) == nil)
  }
}
#endif
