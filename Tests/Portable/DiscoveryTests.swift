import Foundation
import XCTest
@testable import AgentMeterEngine

final class DiscoveryTests: XCTestCase {
  /// Transport is injected. No test starts an OS browse or resolves an address.
  func testOnlyExpectedServiceAndValidAliasAreAccepted() throws {
    var browser = DiscoveryCatalog()
    browser.observe("workstation",added:true,type:"_AGENTMETER._TCP",scope:"LOCAL")
    browser.observe("workstation",added:true)
    browser.observe("other",added:true,type:"_other._tcp.")
    browser.observe("wan",added:true,scope:"example.test.")
    browser.observe("wrong",added:true,type:"_agentmeter._udp.")
    for name in ["", "-flag", "demo.local", "demo/other", "user@host", "test\n", "a;b", "<alias>",
                 String(repeating:"a",count:33)] { browser.observe(name,added:true) }
    XCTAssertEqual(browser.names,["workstation"])
    let output = try DiscoveryCommand.run(["--json"],now:123) { seconds in
      XCTAssertEqual(seconds,3)
      return ("fixture",browser)
    }
    XCTAssertEqual(output["count"] as? Int,1)
    XCTAssertEqual(output["trusted"] as? Bool,false)
    XCTAssertEqual(output["state"] as? String,"available")
    XCTAssertEqual(output["service"] as? String,"_agentmeter._tcp.local.")
    XCTAssertTrue(DiscoveryCommand.text(output).contains("workstation"))
    let encoded = String(decoding:try JSONSerialization.data(withJSONObject:output),as:UTF8.self)
    for excluded in ["example.test","user@host","_other","other","<alias>"] {
      XCTAssertFalse(encoded.contains(excluded))
    }
  }

  func testAvahiPerInterfaceAddAndWithdrawal() {
    var browser = DiscoveryCatalog()
    browser.avahi("+;en0;IPv4;lab-1;_agentmeter._tcp;local")
    browser.avahi("+;en0;IPv6;lab-1;_agentmeter._tcp;local")
    browser.avahi("+;en1;IPv4;lab-1;_agentmeter._tcp;local")
    browser.avahi(#"+;en0;IPv4;lab\0452;_agentmeter._tcp;local"#)
    browser.avahi("+;en0;IPv4;external;_agentmeter._tcp;example.com")
    browser.avahi(#"+;en0;IPv4;lab\0593;_agentmeter._tcp;local"#)
    browser.avahi(#"+;en0;IPv4;lab\999;_agentmeter._tcp;local"#)
    browser.avahi("=;en0;IPv4;ignored;_agentmeter._tcp;local;example;10.0.0.1;9;txt")
    XCTAssertEqual(browser.names,["lab-1","lab-2"])
    browser.avahi("-;en0;IPv4;lab-1;_agentmeter._tcp;local")
    browser.avahi("-;en1;IPv4;LAB-1;_agentmeter._tcp;local")
    XCTAssertEqual(browser.names,["lab-1","lab-2"])
    browser.avahi("-;en0;IPv6;lab-1;_agentmeter._tcp;local")
    XCTAssertEqual(browser.names,["lab-2"])
  }

  func testWindowsPointerAndGoodbye() {
    var browser = DiscoveryCatalog()
    browser.pointer("Desk_2._agentmeter._tcp.local.",added:true)
    browser.pointer("studio._AGENTMETER._TCP.LOCAL",added:true)
    browser.pointer("not.a.label._agentmeter._tcp.local.",added:true)
    browser.pointer("studio._other._tcp.local.",added:false)
    browser.pointer("spoof._agentmeter._tcp.local.example.",added:true)
    XCTAssertEqual(browser.names,["Desk_2","studio"])
    browser.pointer("desk_2._agentmeter._tcp.local",added:false)
    XCTAssertEqual(browser.names,["studio"])
  }

  func testBoundedResultsAndUnavailableStates() throws {
    var browser = DiscoveryCatalog()
    for i in 0...DiscoveryCatalog.maximum { browser.observe("host-\(i)",added:true) }
    let output = try DiscoveryCommand.run(["--seconds","5","--json"],now:1000) { seconds in
      XCTAssertEqual(seconds,5)
      return ("fixture",browser)
    }
    XCTAssertEqual(output["count"] as? Int,64)
    XCTAssertEqual(output["state"] as? String,"partial")
    for error in [DiscoveryCatalog.State.unavailable,.denied] {
      browser.state = error
      let stopped = try DiscoveryCommand.run(["--seconds","1"],now:0) { _ in ("fixture",browser) }
      XCTAssertEqual(stopped["count"] as? Int,0)
      XCTAssertEqual(stopped["state"] as? String,error.rawValue)
    }
    let empty = try DiscoveryCommand.run([],now:0) { _ in ("fixture",DiscoveryCatalog()) }
    XCTAssertEqual(empty["count"] as? Int,0)
    XCTAssertEqual(empty["state"] as? String,"available")
  }

  func testRejectInvalidArgumentsBeforeAnyTransportAccess() throws {
    for args in [["--seconds","0"],["--seconds","6"],["--seconds"],["--json","--json"],
                 ["--seconds","1.5"],["--host","lab"],["--connect"],["--seconds","1","--seconds","2"]] {
      XCTAssertThrowsError(try DiscoveryCommand.run(args,now:1) { _ in
        XCTFail("No platform access on invalid arguments")
        return ("fixture",DiscoveryCatalog())
      }) { error in
        XCTAssertEqual((error as? EngineFailure)?.code,1)
      }
    }
  }
}

extension DiscoveryTests {
  func testPermissionErrorsHideStaleNames() throws {
    XCTAssertEqual(DiscoveryCatalog.errorState([-65570]),.denied)
    XCTAssertEqual(DiscoveryCatalog.errorState([-65555]),.denied)
    XCTAssertEqual(DiscoveryCatalog.errorState([-72000]),.unavailable)
    var catalog = DiscoveryCatalog()
    catalog.observe("before",added:true)
    catalog.state = .denied
    for n in 0...128 { catalog.observe("after-\(n)",added:true) }
    XCTAssertEqual(catalog.state,.denied)
    XCTAssertTrue(catalog.names.isEmpty)
  }

  #if os(macOS) || os(Linux)
  func testAvahiPipeReadAndTimeoutStayOffline() throws {
    let pipe = Pipe()
    let record = "+;en0;IPv4;demo;_agentmeter._tcp;local\n"
    try pipe.fileHandleForWriting.write(contentsOf:Data((record + record.dropLast()).utf8))
    try pipe.fileHandleForWriting.close()
    let partial = DiscoveryCommand.readAvahi(pipe.fileHandleForReading,until:ProcessInfo.processInfo.systemUptime + 1)
    XCTAssertEqual(partial.state,.partial)
    XCTAssertEqual(partial.names,["demo"])
    let stalled = Pipe()
    let timeout = DiscoveryCommand.readAvahi(stalled.fileHandleForReading,until:ProcessInfo.processInfo.systemUptime + 0.010)
    XCTAssertEqual(timeout.state,.partial)
    XCTAssertTrue(timeout.names.isEmpty)
    let normal = Pipe()
    try normal.fileHandleForWriting.write(contentsOf:Data(record.utf8))
    try normal.fileHandleForWriting.close()
    let result = DiscoveryCommand.readAvahi(normal.fileHandleForReading,until:ProcessInfo.processInfo.systemUptime + 1)
    XCTAssertEqual(result.state,.available)
    XCTAssertEqual(result.names,["demo"])
  }
  #endif
}
