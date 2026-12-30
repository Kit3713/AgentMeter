import Foundation
import XCTest
import AgentMeterCore
@testable import AgentMeterEngine

/// No hardware, real accounts or installed software are queried.
final class DeveloperSystemTests:XCTestCase {
  private typealias System = DeveloperSystem

  func testOptionalSystemSignalsRequirePositivePlatformEvidence() {
    for platform in ["macOS","Windows","Linux"] {
      var sample = System(platform:platform)
      XCTAssertTrue(sample.valid)
      sample.rebootRequired = false
      XCTAssertFalse(sample.valid)
      sample.rebootRequired = true
      XCTAssertEqual(sample.valid,platform != "macOS")
      sample.rebootRequired = nil
      sample.metalPlugin = false
      XCTAssertFalse(sample.valid)
      sample.metalPlugin = true
      XCTAssertEqual(sample.valid,platform == "macOS")
      sample.metalPlugin = nil
      sample.displayRestart = true
      XCTAssertFalse(sample.valid)
      sample.drivers = [.init(kind:"nvidia")]
      XCTAssertEqual(sample.valid,platform == "Windows")
      sample.displayRestart = false
      XCTAssertFalse(sample.valid)
    }
  }

  private func linux(_ files:[String:String]) -> System {
    System.linux(architecture:"aarch64",kernel:"6.8.0-47-private-name",read:{ path,limit in
      guard let text = files[path], text.utf8.count <= limit else { return nil }
      return text
    },exists:{ files[$0] != nil })
  }

  func testFixedLinuxMetadataRetainsOnlyCheckedMeasurements() throws {
    let system = linux([
      "/etc/os-release":"ID=ubuntu\nVERSION_ID=\"24.04\"\nPRETTY_NAME=private-label\n",
      "/sys/module/nvidia":"","/sys/module/nvidia/version":"550.107.02\n",
      "/sys/module/amdgpu":"","/sys/module/i915":"","/sys/module/i915/version":"private-label",
      "/opt/rocm/.info/version":"6.3.1-60700\n",
      "/run/reboot-required":"private package name",
      "/proc/meminfo":"SwapTotal: 10000 kB\nSwapFree: 499 kB\n"
    ])
    XCTAssertTrue(system.valid)
    XCTAssertEqual(system.architecture,"arm64")
    XCTAssertEqual(system.distribution,"ubuntu")
    XCTAssertEqual(system.build,"6.8.0")
    XCTAssertEqual(system.release,"24.04")
    XCTAssertEqual(system.drivers,[.init(kind:"nvidia",version:"550.107.02"),.init(kind:"amdgpu"),.init(kind:"i915")])
    XCTAssertEqual(system.rocm,"6.3.1")
    XCTAssertEqual(system.rebootRequired,true)
    XCTAssertEqual(system.swapFreeBytes,499*1024)
    XCTAssertEqual(System.checked(system.json),system)
    let warnings = system.rows.filter { $0["state"] as? String == "warning" }
    XCTAssertEqual(warnings.compactMap { $0["title"] as? String },["System restart","Free swap"])
    let wire = String(decoding:try JSONSerialization.data(withJSONObject:system.json),as:UTF8.self)
    XCTAssertFalse(wire.contains("private"))
    XCTAssertFalse(wire.contains("/"))
  }

  func testUnsupportedDistributionAndMalformedFilesStayUnknown() {
    let system = linux([
      "/etc/os-release":"ID=private-name\nVERSION_ID=22.04",
      "/usr/lib/os-release":"ID=ubuntu\nVERSION_ID=20.04",
      "/sys/module/nvidia/version":"123.4",
      "/opt/rocm/.info/version":"private\n",
      "/proc/meminfo":"SwapTotal: 1000 kB\nSwapFree: 1001 kB\n"
    ])
    XCTAssertNil(system.distribution)
    XCTAssertNil(system.release)
    XCTAssertTrue(system.drivers.isEmpty)
    XCTAssertNil(system.cuda)
    XCTAssertNil(system.rocm)
    XCTAssertNil(system.rebootRequired)
    XCTAssertNil(system.swapFreeBytes)
    XCTAssertTrue(system.valid)
    XCTAssertFalse(system.rows.contains { $0["state"] as? String == "warning" })
    let off = linux(["/proc/meminfo":"SwapTotal: 0 kB\nSwapFree: 0 kB\n",
                     "/usr/lib/os-release":"ID='debian'\nVERSION_ID='12'\n"])
    XCTAssertEqual(off.release,"12")
    XCTAssertEqual(off.swapTotalBytes,0)
    XCTAssertTrue(off.rows.contains { $0["value"] as? String == "None reported" })
    let duplicate = linux(["/etc/os-release":"ID=ubuntu\nID=fedora\nVERSION_ID=24.04",
                           "/proc/meminfo":"SwapTotal: 8 kB\nSwapFree: 4 kB\nSwapFree: 3 kB\n"])
    XCTAssertNil(duplicate.distribution)
    XCTAssertNil(duplicate.swapFreeBytes)
  }

  func testWindowsDriverPackagesProblemCodesAndPartialCoverage() throws {
    var os = AMWindowsSystem()
    os.major = 10
    os.minor = 0
    os.build = 26100
    os.architecture = 1
    os.partial = 1
    os.rebootRequired = 1
    os.displayRestart = 1
    var nvidia = AMDisplayDriver()
    nvidia.vendor = 1
    nvidia.hasVersion = 1
    nvidia.major = 32
    nvidia.minor = 0
    nvidia.patch = 15
    nvidia.revision = 7000
    var amd = AMDisplayDriver()
    amd.vendor = 2
    amd.problem = 14
    var intel = AMDisplayDriver()
    intel.vendor = 3
    intel.problem = 43
    var system = System.windows(os,devices:[nvidia,nvidia,amd,intel])
    system.cuda = System.cudaVersion(12040)
    XCTAssertTrue(system.valid)
    XCTAssertEqual(system.release,"10.0")
    XCTAssertEqual(system.build,"26100")
    XCTAssertEqual(system.architecture,"x86_64")
    XCTAssertEqual(system.drivers.count,3)
    XCTAssertEqual(system.drivers.first?.version,"32.0.15.7000")
    XCTAssertEqual(system.cuda,"12.4")
    XCTAssertEqual(System.checked(system.json),system)
    let warnings = system.rows.filter { $0["state"] as? String == "warning" }
    XCTAssertEqual(warnings.count,3)
    XCTAssertEqual(system.rebootRequired,true)
    XCTAssertEqual(system.displayRestart,true)
    XCTAssertTrue(warnings.contains { $0["title"] as? String == "System restart" })
    XCTAssertFalse(warnings.contains { $0["title"] as? String == "Display adapter" })
    let restart = System.windows(os,devices:[nvidia])
    XCTAssertTrue(restart.rows.contains { $0["title"] as? String == "Display adapter" })
    XCTAssertTrue(warnings.contains { ($0["note"] as? String)?.contains("restart") == true })
    XCTAssertTrue(system.rows.contains { $0["value"] as? String == "Partial" })
    for value in [-1,0,50,12041,100_000,Int.max] { XCTAssertNil(System.cudaVersion(value)) }
  }

  func testRecentAppleRecommendationIsBoundedAndSeparateFromInstalledBuild() throws {
    let now = 1_800_000_000
    func plist(_ time:Int,count:Int = 2,version:String = "15.4") throws -> Data {
      let properties:ObjectMap = [
        "LastSuccessfulDate":Date(timeIntervalSince1970:Double(time)),
        "LastRecommendedUpdatesAvailable":count,
        "RecommendedUpdates":[["Identifier":"macOS Synthetic","Display Version":version,"Build":"24E12"],
                              ["Identifier":"private-tool","Display Name":"private-name","Display Version":"4.5"]]
      ]
      return try PropertyListSerialization.data(fromPropertyList:properties,format:.binary,options:0)
    }
    let recent = try XCTUnwrap(System.appleUpdates(plist(now-300),now:now))
    XCTAssertEqual(recent.count,2)
    XCTAssertEqual(recent.checkedAt,now-300)
    XCTAssertEqual(recent.release,"15.4")
    XCTAssertEqual(recent.build,"24E12")
    XCTAssertNil(try System.appleUpdates(plist(now-86401),now:now))
    XCTAssertNil(try System.appleUpdates(plist(now+2),now:now))
    XCTAssertNil(try System.appleUpdates(plist(now,count:1),now:now))
    XCTAssertNil(try System.appleUpdates(plist(now,version:"private-name"),now:now)?.release)
    XCTAssertNil(System.appleUpdates(Data(repeating:0,count:131_073),now:now))
    let system = System(platform:"macOS",release:"15.3",build:"24D70",updates:recent)
    XCTAssertEqual(system.build,"24D70")
    XCTAssertTrue(system.valid(at:now))
    XCTAssertFalse(system.valid(at:now+86400))
    XCTAssertEqual(System.checked(system.json),system)
    XCTAssertTrue(system.rows.contains { $0["title"] as? String == "Cached updates" &&
      $0["state"] as? String == "warning" && $0["section"] as? String == "System" })
    let wire = String(decoding:try JSONSerialization.data(withJSONObject:system.json),as:UTF8.self)
    XCTAssertFalse(wire.contains("private"))
    XCTAssertFalse(wire.contains("Synthetic"))
  }

  func testUbuntuNotificationRequiresRecentExactUnambiguousPackageSummary() throws {
    let now = 1_800_000_000
    let sample = Data("7 updates can be applied immediately.\n3 of these updates are standard security updates.\n".utf8)
    let summary = try XCTUnwrap(System.ubuntuUpdates(sample,checkedAt:now-4,installedAt:now-40,now:now))
    XCTAssertEqual(summary.count,7)
    XCTAssertEqual(summary.checkedAt,now-4)
    XCTAssertNil(System.ubuntuUpdates(sample,checkedAt:now-4,installedAt:now-1,now:now))
    XCTAssertNil(System.ubuntuUpdates(sample,checkedAt:now-86401,installedAt:now-90000,now:now))
    XCTAssertNil(System.ubuntuUpdates(sample+sample,checkedAt:now,installedAt:now-600,now:now))
    XCTAssertNil(System.ubuntuUpdates(Data("7 updates pending".utf8),checkedAt:now,installedAt:now-1,now:now))
    XCTAssertFalse(System(platform:"Linux",distribution:"debian",updates:summary).valid)
    let system = System(platform:"Linux",distribution:"ubuntu",updates:summary)
    XCTAssertTrue(system.valid(at:now))
    XCTAssertEqual(System.checked(system.json),system)
  }

  func testMacDriverAndLimitsAvoidUnsupportedHardwareClaims() throws {
    let system = System(platform:"macOS",architecture:"arm64",release:"15.3.1",build:"24D70",
                        metalPlugin:true,fileLimit:256)
    XCTAssertEqual(System.checked(system.json),system)
    XCTAssertTrue(system.rows.contains { $0["title"] as? String == "Metal" && $0["value"] as? String == "Metal 3 eligible" })
    var modern = system
    modern.release = "26.1"
    XCTAssertTrue(modern.rows.contains { $0["value"] as? String == "Metal 4 eligible" })
    modern.metalPlugin = nil
    XCTAssertTrue(modern.rows.contains { $0["title"] as? String == "Metal" && $0["state"] as? String == "unknown" })
    XCTAssertTrue(system.rows.contains { ($0["note"] as? String)?.contains("Software Update") == true })
    XCTAssertTrue(system.rows.contains { $0["title"] as? String == "Open files" && $0["state"] as? String == "warning" })
    try FleetFixtures.isolated {
      let empty = System.read(now:1_800_000_000)
      XCTAssertEqual(empty,System(platform:FleetInspection.platformName))
      XCTAssertEqual(System.checked(empty.json),empty)
      XCTAssertFalse(empty.rows.contains { $0["state"] as? String == "ok" || $0["state"] as? String == "warning" })
    }
  }

  func testWireRejectsAdditionalFieldsImpossibleValuesAndPlatformMixes() throws {
    let clean = System(platform:"Linux",architecture:"x86_64",build:"6.7.0",
                       drivers:[.init(kind:"nvidia",version:"550.107")],cuda:"12.4")
    XCTAssertTrue(clean.valid)
    let invalid:[(String,Any)] = [
      ("release","private"),("architecture","private-name"),("distribution","private-label"),
      ("serial","12.4"),("build","6.7.0-private"),("fileLimit",true),("fileLimit",-1),
      ("swapTotalBytes",3),("swapFreeBytes",2),("cuda","12.4.0"),("metalPlugin",true),
      ("drivers",[["kind":"nvidia","name":"private-name"]]),
      ("drivers",[["kind":"nvidia","version":"1.2/secret"]]),
      ("drivers",[["kind":"nvidia","problem":2]]),
      ("drivers",[["kind":"nvidia"],["kind":"nvidia"]]),
      ("drivers",Array(repeating:["kind":"nvidia"],count:9)),("drivers",[]),
      ("driversPartial",true),("driversPartial",0),("rocm",NSNull()),("platform","Linux/Ubuntu")
    ]
    for (key,value) in invalid {
      var wire = clean.json
      wire[key] = value
      XCTAssertNil(System.checked(wire),key)
    }
    for platform in ["macOS","Windows","Linux"] {
      for row in System(platform:platform).rows {
        XCTAssertEqual(Set(row.keys),["section","title","value","note","state"])
        XCTAssertTrue(["System","Drivers"].contains(try XCTUnwrap(row["section"] as? String)))
        XCTAssertTrue(["ok","warning","unknown","info"].contains(try XCTUnwrap(row["state"] as? String)))
      }
    }
  }
}
