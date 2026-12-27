import AgentMeterCore
import Foundation

#if !SWIFT_PACKAGE
@main
#endif
public struct Command {
  public static func main() throws {
    let arg = CommandLine.arguments.dropFirst().first ?? ""
    let supplied = Array(CommandLine.arguments.dropFirst())
    let args = supplied.isEmpty ? ["summary"] : supplied == ["--json"] ? ["summary","--json"] : supplied
    if arg == "--version" {
      if args.contains("--json") { Report.json(["version":AM_VERSION,"client":"native","schema":1]) }
      else { print("AgentMeter",AM_VERSION) }
      return
    }
    if EngineRouter.handles(args) {
      do {
        let (output, status) = try EngineContext.$active.withValue(EngineContext.fixture()) {
          try EngineRouter.command(args)
        }
        if !output.isEmpty { print(output, terminator:output.utf8.last == 10 ? "" : "\n") }
        if status != 0 { exit(status) }
      } catch let failure as EngineFailure { Report.fail(failure.message, failure.code) }
      catch { Report.fail("Unable to read local engine data.", 2) }
      return
    }
    if arg == "help" || args.contains("--help") || args.contains("-h") {
      let topic = arg == "help" ? args.dropFirst().first ?? "" : arg
      if topic=="fleet" {
        if args.contains("--json") { Report.json(["fleet":FleetHub.guide,"groups":FleetHub.groups]) }
        else { print(FleetHub.guide) }
        return
      }
      if topic=="phone" {
        if args.contains("--json") { Report.json(["phone":PhoneFeed.guide]) } else { print(PhoneFeed.guide) }
        return
      }
      if !args.contains("--json") && ["machines","report"].contains(topic) { print(MachineCommand.guide); return }
      Report.help(args)
      return
    }
    switch arg {
    case "fleet": FleetHub.run(Array(args.dropFirst()))
    case "phone": PhoneFeed.run(Array(args.dropFirst()))
    case "machines","report": MachineCommand.run(args)
    case "statusline","--statusline":
      do {
        let summary = try EngineContext.$active.withValue(EngineContext.fixture()) {
          try ClaudeFeed.accept(Array(args.dropFirst()), input:.standardInput,
                                config:ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], now:epoch())
        }
        if let summary { print(summary) }
      } catch let failure as EngineFailure { Report.fail(failure.message, failure.code) }
      catch { Report.fail("Unable to save local quota counters.", 2) }
    default: Report.fail("Try agentmeter --help")
    }
  }
}
