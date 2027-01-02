import AgentMeterCore
import Foundation

#if !SWIFT_PACKAGE
@main
#endif
public struct Command {
  public static func main() throws {
    let supplied = Array(CommandLine.arguments.dropFirst())
    let args = supplied.isEmpty ? ["summary"] : supplied == ["--json"] ? ["summary","--json"] : supplied
    // Validate once before *any* host dispatch. In particular, fleet, phone
    // and report commands do not go through the shared query router.
    let fixture: EngineContext?
    do { fixture = try EngineContext.fixture() }
    catch { Report.fail("Invalid isolated test profile.", 2) }
    if fixture != nil && !allowsFixture(args) {
      Report.fail("This action is disabled in an isolated test profile.", 2)
    }
    do { try AgentAccess.cli(args) }
    catch let error as EngineFailure { Report.fail(error.message,error.code) }
    catch { Report.fail(AgentAccess.unavailable.message,2) }
    EngineContext.$active.withValue(fixture) { dispatch(args, isolated:fixture != nil) }
  }

  // Keep the offline fixture surface in sync with Desktop/testprofile.cpp.
  // Only query verbs and the bounded stdin callback may access a fixture.
  private static func allowsFixture(_ args:[String]) -> Bool {
    guard let name = args.first else { return false }
    if name == "--version" || name == "help" || args.contains("--help") || args.contains("-h") { return true }
    if name == "statusline" || name == "--statusline" { return true }
    guard EngineRouter.handles(args), name != "local" else { return false }
    let flags = args.dropFirst().filter { $0 != "--json" }
    if flags.contains(where: { ["--folder","--file"].contains(String($0.prefix { $0 != "=" })) }) { return false }
    if name == "accounts", let action = flags.first, ["add","remove","link","unlink"].contains(action) {
      return false
    }
    if name == "manage" {
      guard let options = try? FleetControlCommand.Options(flags) else { return false }
      switch options.action {
      case "sync", "serve", "approve-update": return false
      case "preview", "status", "apply", "recover":
        guard options.positional.first == "@local" else { return false }
        if options.action == "preview" {
          guard let change = options.positional.dropFirst().first else { return false }
          return ["interval","suspend","resume"].contains(change)
        }
      default: break
      }
    }
    return true
  }

  private static func dispatch(_ args:[String], isolated:Bool) {
    let arg = args.first ?? ""
    if arg == "--version" {
      if args.contains("--json") { Report.json(["version":AM_VERSION,"client":"native","schema":1]) }
      else { print("AgentMeter",AM_VERSION) }
      return
    }
    if EngineRouter.handles(args) {
      do {
        let (output, status) = try EngineRouter.command(args)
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
        let config = isolated ? nil : ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
        let profile = EngineContext.active ?? EngineContext.nativeCatalog(metadataOnly:true)
        let summary = try EngineContext.$active.withValue(profile) {
          try ClaudeFeed.accept(Array(args.dropFirst()), input:.standardInput, config:config, now:epoch())
        }
        if let summary { print(summary) }
      } catch let failure as EngineFailure { Report.fail(failure.message, failure.code) }
      catch { Report.fail("Unable to save local quota counters.", 2) }
    default: Report.fail("Try agentmeter --help")
    }
  }
}
