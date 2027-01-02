import Foundation
import AgentMeterCore
import XCTest
@testable import AgentMeterEngine

final class GuardReviewTests:XCTestCase {
  let actor = FleetFixtures.north, target = FleetFixtures.south
  let now = 1_800_000_000
  let pin = String(repeating:"a",count:64)

  func testAggregationAndFixedVocabulary() throws {
    var sample = GuardObservation(at:now,platform:.windows)
    sample.record(AMLiveNotice(active:2047,changed:0,lost:0),at:now)
    XCTAssertFalse(sample.pending)
    sample.record(AMLiveNotice(active:2047,changed:513,lost:0),at:now+1)
    sample.record(AMLiveNotice(active:2046,changed:1,lost:1024),at:now+2)
    XCTAssertEqual(sample.last[0],now+2)
    XCTAssertEqual(sample.last[9],now+1)
    XCTAssertEqual(sample.lost,1025)
    let review = sample.review(host:"studio",expires:now+45)
    let rows = try XCTUnwrap(review["rows"] as? [ObjectMap])
    XCTAssertEqual(rows.count,11)
    XCTAssertEqual(rows[0]["state"] as? String,"review")
    XCTAssertEqual(rows[0]["at"] as? Int,now+2)
    XCTAssertTrue((rows[0]["note"] as? String)?.contains("intentional edit") == true)
    XCTAssertFalse((rows[2]["note"] as? String)?.contains("intentional edit") == true)
    XCTAssertEqual(rows[1]["at"] as? Int,now+1)
    XCTAssertTrue((rows[1]["note"] as? String)?.contains("non-proxy") == true)
    XCTAssertEqual(rows[10]["state"] as? String,"unknown")
    sample.record(AMLiveNotice(active:2047,changed:0,lost:0),at:now+902)
    XCTAssertFalse(sample.pending)
    XCTAssertEqual(sample.lost,2047)
    XCTAssertNil(GuardObservation(platform:.mac,began:now,asOf:now,active:2048,lost:0,last:sample.last))
    XCTAssertNil(GuardObservation(platform:.mac,began:now,asOf:now,active:0,lost:0,last:Array(repeating:now-1,count:11)))
  }

  func testFrameBindsEveryIdentifierTimeAndPlatform() throws {
    for platform in [GuardObservation.Platform.windows,.mac,.linux] {
      let sample = try XCTUnwrap(GuardObservation(platform:platform,began:4_102_444_790,asOf:4_102_444_800,
                                    active:2047,lost:2047,last:Array(repeating:4_102_444_799,count:11)+Array(repeating:0,count:6)))
      let revision = FleetID.make(), id = FleetID.make()
      let bytes = try GuardFrame.encode(sample,actor:actor,target:target,permit:revision,id:id)
      XCTAssertEqual(bytes.count,193)
      let envelope = GuardEnvelope(actor:actor,target:target,pin:pin,permit:revision,id:id,
                                  observed:sample.asOf,expires:sample.asOf,sealed:Data())
      XCTAssertEqual(try GuardFrame.decode(bytes,envelope:envelope,platform:platform.name),sample)
      XCTAssertThrowsError(try GuardFrame.decode(bytes,envelope:envelope,platform:"other"))
      XCTAssertThrowsError(try GuardFrame.decode(bytes.dropLast(),envelope:envelope,platform:platform.name))
      XCTAssertThrowsError(try GuardFrame.decode(bytes + Data([1]),envelope:envelope,platform:platform.name))
      for offset in [0,4,36,68,100,132,137,141,145,149] {
        var wrong = bytes
        wrong[offset] ^= 128
        XCTAssertThrowsError(try GuardFrame.decode(wrong,envelope:envelope,platform:platform.name))
      }
    }
  }

  func testPrivateScopeAndProofDoNotInferTheReader() throws {
    var evidence = AIPrivacyEvidence()
    evidence.networkAt = now
    evidence.observedAt = now-10
    var use = AIPrivacyEvidence.Use()
    use.processes = 2
    use.children = 1
    use.tcp = Int(AM_AI_LISTEN_OTHER) | Int(AM_AI_TCP_OTHER)
    use.tcpChecked = 2
    use.childTCP = Int(AM_AI_TCP_OTHER)
    evidence.activity["ollama"] = use
    let network = GuardConnections(at:now,evidence:evidence)
    XCTAssertEqual(network.active,3)
    XCTAssertEqual(network.seen,3)
    XCTAssertEqual(GuardConnections(at:now+1,evidence:evidence).seen,0)
    var basic = GuardObservation(at:now)
    basic.record(network:network)
    basic.record(access:AMLiveNotice(active:15,changed:15,lost:0))
    XCTAssertFalse(basic.pending)
    XCTAssertEqual(basic.total,11)
    for platform in [GuardObservation.Platform.linux,.windows,.mac] {
      for scope in [GuardOptions.access,.network,.all] {
        var report = GuardObservation(at:now,platform:platform,options:scope)
        report.record(network:network)
        report.record(access:AMLiveNotice(active:15,changed:3,lost:4))
        let id = FleetID.make(), revision = FleetID.make()
        if platform == .mac && scope.contains(.access) {
          XCTAssertThrowsError(try GuardFrame.encode(report,actor:actor,target:target,permit:revision,id:id))
          continue
        }
        let data = try GuardFrame.encode(report,actor:actor,target:target,permit:revision,id:id)
        XCTAssertEqual(data.count,225)
        let packet = GuardEnvelope(actor:actor,target:target,pin:pin,permit:revision,id:id,
                                   observed:now,expires:now+90,sealed:Data())
        let copy = try GuardFrame.decode(data,envelope:packet,platform:platform.name)
        XCTAssertEqual(copy,report)
        var malformed = data
        malformed[149] = 255
        XCTAssertThrowsError(try GuardFrame.decode(malformed,envelope:packet,platform:platform.name))
        let view = copy.review(host:"fixture",expires:now+45)
        let rows = try XCTUnwrap(view["rows"] as? [ObjectMap])
        XCTAssertEqual(rows.count,scope.mask.nonzeroBitCount)
        XCTAssertEqual(rows.filter { $0["value"] as? String == "Access notice" }.count,scope.contains(.access) ? 2 : 0)
        XCTAssertEqual(rows.filter { $0["value"] as? String == "Observed in snapshot" }.count,scope.contains(.network) ? 2 : 0)
        XCTAssertFalse(String(describing:view).contains("ollama"))
      }
    }
    var host = GuardObservation(at:now,platform:.linux,options:.network)
    host.record(network:GuardConnections(at:now,evidence:evidence,source:.headless))
    let id = FleetID.make(), revision = FleetID.make()
    let frame = try GuardFrame.encode(host,actor:actor,target:target,permit:revision,id:id)
    let packet = GuardEnvelope(actor:actor,target:target,pin:pin,permit:revision,id:id,
                               observed:now,expires:now+90,sealed:Data())
    XCTAssertEqual(frame.count,241)
    let full = try GuardFrame.decode(frame,envelope:packet,platform:"Linux")
    XCTAssertEqual(full,host)
    let detail = full.review(host:"fixture",expires:now+45)
    let rows = try XCTUnwrap(detail["rows"] as? [ObjectMap])
    let basis = try XCTUnwrap(rows.first?["note"] as? String)
    XCTAssertTrue(basis.contains("Headless collector") && basis.contains("10 s") && basis.contains("2 of 2"))
    let earlier = try GuardFrame.encode(host,actor:actor,target:target,permit:revision,id:id,includeBasis:false)
    XCTAssertEqual(earlier.count,225)
    XCTAssertNil(try GuardFrame.decode(earlier,envelope:packet,platform:"Linux").basis)
    for offset in [225,229,233,237] {
      var bad = frame
      bad[offset] = 255
      XCTAssertThrowsError(try GuardFrame.decode(bad,envelope:packet,platform:"Linux"))
    }
    use.tcp = Int(AM_AI_TCP_LOCAL)
    use.childTCP = Int(AM_AI_TCP_LOCAL)
    evidence.activity["ollama"] = use
    XCTAssertEqual(GuardConnections(at:now,evidence:evidence).seen,0)
    evidence.observedAt = now-100
    XCTAssertEqual(GuardConnections(at:now,evidence:evidence).active,0)
  }

  func testForegroundWatchNeedsTheOpenedReportAndSuppressesDuplicateObservations() throws {
    let begin = FleetID.make(),revision = FleetID.make(),ledger = GuardAttentionBook()
    var sample = GuardObservation(at:now,platform:.linux,options:.all)
    func record(at t:Int,flags:Int) {
      var evidence = AIPrivacyEvidence()
      evidence.observedAt = t
      evidence.networkAt = t
      var use = AIPrivacyEvidence.Use()
      use.processes = 1
      use.children = 0
      use.tcp = flags
      use.tcpChecked = 1
      evidence.activity["codex"] = use
      sample.record(AMLiveNotice(active:2047,changed:0,lost:0),at:t)
      sample.record(network:GuardConnections(at:t,evidence:evidence,source:.dashboard))
      ledger.observe(sample)
    }
    let listener = Int(AM_AI_LISTEN_OTHER)
    record(at:now,flags:listener)
    let material = try ledger.begin(id:begin,now:now,limit:now+1800)
    let frame = try GuardFrame.encode(sample,actor:actor,target:target,permit:revision,id:begin)
    var clear = try material.wrapping(frame)
    XCTAssertEqual(clear.count,281)
    var original = GuardEnvelope(actor:actor,target:target,pin:pin,permit:revision,id:begin,
                                 observed:now,expires:now+90,sealed:Data(repeating:1,count:384))
    original.attention = try material.tag(original,changed:false)
    var wrong = clear
    wrong[10] ^= 1
    XCTAssertThrowsError(try GuardAttention(opening:&wrong,for:original,now:now))
    let opened = try GuardAttention(opening:&clear,for:original,now:now)
    XCTAssertEqual(clear,frame)
    XCTAssertEqual(opened.expires,now+300)
    func tick(_ t:Int) throws -> GuardEnvelope {
      var value = GuardEnvelope(actor:actor,target:target,pin:pin,permit:revision,id:FleetID.make(),
                                observed:t,expires:t+90,sealed:Data())
      value.attention = try ledger.code(value,following:begin)
      return value
    }
    XCTAssertThrowsError(try tick(now))
    ledger.confirm(original)
    record(at:now+30,flags:listener)
    let quiet = try tick(now+30)
    XCTAssertFalse(try opened.pending(quiet))
    XCTAssertTrue(quiet.sealed.isEmpty)
    XCTAssertEqual(quiet.attention?.count,32)
    record(at:now+60,flags:0)
    XCTAssertFalse(try opened.pending(tick(now+60)))
    record(at:now+90,flags:listener)
    var changed = try tick(now+90)
    XCTAssertTrue(try opened.pending(changed))
    changed.attention = quiet.attention
    XCTAssertThrowsError(try opened.pending(changed))
    let second = GuardAttention(id:FleetID.make(),now:now,limit:now+1800)
    XCTAssertThrowsError(try second.pending(quiet))
    XCTAssertThrowsError(try tick(now+300))
    record(at:now+301,flags:0)
    XCTAssertThrowsError(try tick(now+301))
  }

  func testFollowDistinguishesTwoAreasInOneSecond() throws {
    var sample = GuardObservation(at:now,platform:.linux,options:.access)
    let book = GuardAttentionBook()
    sample.record(AMLiveNotice(active:2047,changed:1,lost:0),at:now)
    book.observe(sample)
    let id = FleetID.make()
    let initial = try book.begin(id:id,now:now,limit:now+1800)
    var packet = GuardEnvelope(actor:actor,target:target,pin:pin,permit:FleetID.make(),id:id,
                               observed:now,expires:now+90,sealed:Data(repeating:2,count:384))
    packet.attention = try initial.tag(packet,changed:false)
    book.confirm(packet)
    func needsReview() throws -> Bool {
      var next = GuardEnvelope(actor:actor,target:target,pin:pin,permit:packet.permit,id:FleetID.make(),
                               observed:now+1,expires:now+91,sealed:Data())
      next.attention = try book.code(next,following:id)
      return try initial.pending(next)
    }
    book.observe(sample)
    XCTAssertFalse(try needsReview())
    sample.record(access:AMLiveNotice(active:4,changed:4,lost:0))
    book.observe(sample)
    XCTAssertTrue(try needsReview())
    let rows = try XCTUnwrap(sample.review(host:"studio",expires:now+45)["rows"] as? [ObjectMap])
    XCTAssertEqual(rows[1]["title"] as? String,"Home environment file")
    XCTAssertTrue((rows[1]["note"] as? String)?.contains("developer tool") == true)
  }

  func testNoScopeConfusionOrOrdinaryTransport() throws {
    var request = FleetRequest(kind:.privateReview,id:FleetID.make(),actor:actor,target:target,at:now,alertPin:pin)
    XCTAssertEqual(try FleetRequest.read(request.command(),actor:actor),request)
    XCTAssertThrowsError(try FleetRequest.read(request.command(),actor:target))
    var reply = FleetResponse(request,now:now)
    XCTAssertFalse(reply.matches(request,now:now))
    reply.alertEnvelope = GuardEnvelope(actor:actor,target:target,pin:pin,permit:FleetID.make(),id:request.id,
                                      observed:now,expires:now+90,sealed:Data(repeating:1,count:384))
    XCTAssertTrue(reply.matches(request,now:now))
    XCTAssertFalse(reply.matches(request,now:now+90))
    request.alertCheck = pin
    XCTAssertFalse(reply.matches(request,now:now))
    request.alertCheck = nil
    request.alertFollow = "begin"
    XCTAssertFalse(request.valid)
    request.alertBasis = true
    XCTAssertTrue(request.valid)
    XCTAssertFalse(reply.matches(request,now:now))
    request.alertFollow = "unexpected"
    XCTAssertFalse(request.valid)
    request.alertFollow = request.id
    XCTAssertFalse(request.valid)
    request.alertFollow = nil
    request.aiPrivacy = true
    XCTAssertFalse(request.valid)
    request.aiPrivacy = nil
    request.details = false
    XCTAssertFalse(request.valid)
    request.details = nil
    request.tool = FleetToolQuery(name:.doctor)
    XCTAssertFalse(request.valid)
    let normal = FleetRequest(kind:.inspect,id:request.id,actor:actor,target:target,at:now,tool:request.tool)
    reply.toolDenied = true
    XCTAssertFalse(reply.refusedTool(normal,now:now))
    XCTAssertFalse(reply.matches(normal,now:now))
    for operation in ["fetch","open","review","status","recipient","private-review","private-alerts"] {
      XCTAssertNil(EngineRouter.help[operation])
      XCTAssertThrowsError(try FleetControlCommand.run([operation],now:now))
    }
    for params in [["--sensitive-access"],["--ai-connections"],["--private-alerts",pin,"--ai-connections"],
                   ["--private-alerts",pin,"--sensitive-access","--sensitive-access"],["--private-alerts"],["--private-alerts","bad"],["--private-alerts",pin,"--once"],
                   ["--private-alerts",pin,"--private-alerts",pin],["--private-alerts",pin]] {
      XCTAssertThrowsError(try FleetHub.response(["watch"]+params,now:now))
    }
    XCTAssertThrowsError(try GuardPublicKey(Data(repeating:0,count:384)))
    XCTAssertThrowsError(try GuardPublicKey(encoded:"am1_bad"))
    XCTAssertThrowsError(try GuardDesktop.request("review",session:FleetID.make()))
    XCTAssertThrowsError(try GuardDesktop.request("open",session:FleetID.make(),bytes:Data([1])))
    XCTAssertThrowsError(try GuardDesktop.request("start",host:"studio",identity:target))
  }

  #if os(Linux) || os(macOS)
  private func openssl(_ args:[String], _ input:Data = Data()) throws -> Data {
    let binary = try XCTUnwrap(["/opt/homebrew/opt/openssl@3/bin/openssl","/usr/local/opt/openssl@3/bin/openssl",
                               "/usr/bin/openssl"].first(where:fm.isExecutableFile(atPath:)))
    let worker = Process()
    worker.executableURL = URL(fileURLWithPath:binary)
    worker.arguments = args
    let read = Pipe(), write = Pipe()
    worker.standardOutput = read
    worker.standardInput = write
    worker.standardError = FileHandle.nullDevice
    try worker.run()
    try write.fileHandleForWriting.write(contentsOf:input)
    try write.fileHandleForWriting.close()
    let output = read.fileHandleForReading.readDataToEndOfFile()
    worker.waitUntilExit()
    XCTAssertEqual(worker.terminationStatus,0)
    return output
  }
  // An independent test-only recipient. No signing identity, installed
  // account, system keychain, SSH or reusable fixture private key.
  private func ephemeral() throws -> (GuardPublicKey,Data) {
    let key = try openssl(["genpkey","-algorithm","RSA","-pkeyopt","rsa_keygen_bits:3072"])
    let text = String(decoding:try openssl(["rsa","-noout","-modulus"],key),as:UTF8.self)
      .trimmingCharacters(in:.whitespacesAndNewlines)
    XCTAssertTrue(text.hasPrefix("Modulus="))
    let hex = Array(text.dropFirst(8))
    guard hex.count == 768 else { throw GuardPublicKey.invalid }
    let bytes = try stride(from:0,to:hex.count,by:2).map { try XCTUnwrap(UInt8(String(hex[$0...$0+1]),radix:16)) }
    return (try GuardPublicKey(Data(bytes)),key)
  }
  private func decrypt(_ packet:GuardEnvelope,_ key:Data) throws -> Data {
    let file = support.appendingPathComponent("temporary-test-packet")
    try packet.sealed.write(to:file)
    defer { try? fm.removeItem(at:file) }
    return try openssl(["pkeyutl","-decrypt","-inkey","/dev/stdin","-in",file.path,
      "-pkeyopt","rsa_padding_mode:oaep","-pkeyopt","rsa_oaep_md:sha256","-pkeyopt","rsa_mgf1_md:sha256"],key)
  }

  private func temporary<T>(_ action:() throws -> T) throws -> T {
    try FleetFixtures.isolated {
      // Foundation can abbreviate /private/var to /var even after
      // resolvingSymlinksInPath. The watcher deliberately refuses links.
      let physical = try XCTUnwrap(realpath(home.path,nil))
      defer { free(physical) }
      let root = URL(fileURLWithPath:String(cString:physical),isDirectory:true)
      let local = EngineContext(home:root,support:EngineContext.location(root),sources:[],quotasOnly:true)
      return try EngineContext.$active.withValue(local,operation:action)
    }
  }
  private func createSettings() throws -> URL {
    let dir = home.appendingPathComponent(".codex")
    try fm.createDirectory(at:dir,withIntermediateDirectories:true)
    let file = dir.appendingPathComponent("config.toml")
    try Data("synthetic-only".utf8).write(to:file)
    return file
  }

  func testLocalLiveWatchAndDesktopBoundary() throws {
    if getuid() == 0 { throw XCTSkip("Production monitors do not run as root") }
    try temporary {
      let file = try createSettings()
      let start = try GuardDesktop.request("start")
      let id = try XCTUnwrap(start["session"] as? String)
      defer { _ = try? GuardDesktop.request("stop",session:id) }
      XCTAssertEqual(start["pending"] as? Bool,false)
      XCTAssertGreaterThan(try XCTUnwrap(start["active"] as? Int),0)
      try Data("fixture-ignored".utf8).write(to:home.appendingPathComponent(".codex/unrelated"))
      XCTAssertEqual(try GuardDesktop.request("status",session:id)["pending"] as? Bool,false)
      try Data("synthetic-new-content".utf8).write(to:file,options:.atomic)
      var status = try GuardDesktop.request("status",session:id)
      for _ in 0..<20 where status["pending"] as? Bool != true {
        Thread.sleep(forTimeInterval:0.05)
        status = try GuardDesktop.request("status",session:id)
      }
      XCTAssertEqual(status["pending"] as? Bool,true)
      XCTAssertNil(status["rows"])
      let detail = try GuardDesktop.request("review",session:id)
      let rows = try XCTUnwrap(detail["rows"] as? [ObjectMap])
      XCTAssertEqual(rows.first?["state"] as? String,"review")
      XCTAssertFalse(String(describing:detail).contains("synthetic-new-content"))
      XCTAssertFalse(String(describing:detail).contains(home.path))
      XCTAssertThrowsError(try GuardDesktop.request("status",host:"studio",identity:target,session:id))
      _ = try GuardDesktop.request("stop",session:id)
      XCTAssertThrowsError(try GuardDesktop.request("review",session:id))
    }
  }

  #if os(Linux)
  func testOptionalFileAccessReachesOnlyThePrivateReview() throws {
    if getuid() == 0 { throw XCTSkip("Production monitors do not run as root") }
    try temporary {
      let file = home.appendingPathComponent(".env")
      try Data("harmless".utf8).write(to:file)
      let start = try GuardDesktop.request("start-access")
      let id = try XCTUnwrap(start["session"] as? String)
      defer { _ = try? GuardDesktop.request("stop",session:id) }
      XCTAssertEqual(start["total"] as? Int,15)
      XCTAssertEqual(start["pending"] as? Bool,false)
      let reader = Process()
      reader.executableURL = URL(fileURLWithPath:"/bin/cat")
      reader.arguments = [file.path]
      reader.standardOutput = FileHandle.nullDevice
      try reader.run()
      reader.waitUntilExit()
      XCTAssertEqual(reader.terminationStatus,0)
      let status = try GuardDesktop.request("status",session:id)
      XCTAssertTrue(status["pending"] as? Bool == true)
      XCTAssertNil(status["rows"])
      let privateReport = try GuardDesktop.request("review",session:id)
      let rows = try XCTUnwrap(privateReport["rows"] as? [ObjectMap])
      XCTAssertEqual(rows.first?["title"] as? String,"Home environment file")
      XCTAssertEqual(rows.first?["state"] as? String,"review")
      XCTAssertEqual(rows.first?["value"] as? String,"Access notice")
      XCTAssertFalse(String(describing:rows).contains(file.lastPathComponent))
      XCTAssertFalse(String(describing:rows).contains("harmless"))
    }
  }
  #endif

  func testHeadlessPrivateReviewWithAnIndependentRecipient() throws {
    if getuid() == 0 { throw XCTSkip("Production monitors do not run as root") }
    let (key,privateKey) = try ephemeral()
    XCTAssertEqual(try GuardPublicKey(encoded:key.encoded),key)
    let registration = try GuardDesktop.request("recipient",recipient:key.modulus)
    XCTAssertEqual(registration["pin"] as? String,key.pin)
    XCTAssertEqual(registration["key"] as? String,key.encoded)
    let now = epoch()
    try temporary {
      let controller = try XCTUnwrap(FleetControlCommand.run(["identity","--apply"],now:now)["machineID"] as? String)
      let folder = home.appendingPathComponent("headless",isDirectory:true)
      let context = EngineContext(home:folder,support:EngineContext.location(folder),sources:[],quotasOnly:true)
      let (machine,file,worker) = try EngineContext.$active.withValue(context) { () -> (String,URL,GuardReporter) in
        let machine = try XCTUnwrap(FleetControlCommand.run(["identity","--apply"],now:now)["machineID"] as? String)
        let file = try createSettings()
        func grant(_ role:String,_ scopes:String) throws {
          _ = try FleetControlCommand.run(["grant",controller,"--role",role,"--allow",scopes,
                                           "--hours","1","--apply"],now:now)
        }
        let approval = ["approve-alerts",controller,"--recipient",key.encoded,"--hours","24"]
        XCTAssertThrowsError(try FleetControlCommand.run(approval,now:now))
        try grant("observer","insights,ai-privacy")
        XCTAssertThrowsError(try FleetControlCommand.run(approval,now:now))
        try grant("administrator","insights")
        XCTAssertThrowsError(try FleetControlCommand.run(approval,now:now))
        try grant("administrator","insights,ai-privacy")
        let old = try XCTUnwrap(FleetPolicy.load())
        XCTAssertNil(old.privateReview)
        XCTAssertThrowsError(try GuardReporter(pin:key.pin))
        let preview = try FleetControlCommand.run(approval,now:now)
        XCTAssertEqual(preview["expires"] as? Int,now+3600)
        XCTAssertEqual(preview["pin"] as? String,key.pin)
        XCTAssertEqual(try FleetPolicy.load(),old)
        let proposal = try XCTUnwrap(preview["revision"] as? String)
        XCTAssertEqual(preview["reviewUntil"] as? Int,now+300)
        let apply = approval+["--expected",proposal,"--apply"]
        XCTAssertThrowsError(try FleetControlCommand.run(approval+["--expected",old.revision,"--pin",key.pin,"--apply"],now:now))
        XCTAssertThrowsError(try FleetControlCommand.run(apply+["--pin",key.pin,"--ai-connections"],now:now))
        XCTAssertThrowsError(try FleetControlCommand.run(apply+["--pin",key.pin],now:now+300))
        var changedHours = apply
        changedHours[5] = "2"
        XCTAssertThrowsError(try FleetControlCommand.run(changedHours+["--pin",key.pin],now:now))
        XCTAssertEqual(try FleetPolicy.load(),old)
        XCTAssertThrowsError(try FleetControlCommand.run(apply,now:now))
        XCTAssertThrowsError(try FleetControlCommand.run(apply+["--pin",pin],now:now))
        _ = try FleetControlCommand.run(apply+["--pin",key.pin],now:now)
        XCTAssertThrowsError(try FleetControlCommand.run(apply+["--pin",key.pin],now:now))
        let policy = try XCTUnwrap(FleetPolicy.load())
        XCTAssertFalse(try XCTUnwrap(policy.privateReview).current(in:policy,at:now+3600))
        XCTAssertThrowsError(try GuardReporter(pin:pin))
        XCTAssertThrowsError(try GuardReporter(pin:key.pin,options:.network))
        XCTAssertThrowsError(try GuardReporter(pin:key.pin,options:.access))
        let watch = try GuardReporter(pin:key.pin)
        XCTAssertFalse(fm.fileExists(atPath:GuardMailbox.outbox.path))
        return (machine,file,watch)
      }
      defer { worker.stop() }

      let peer = FleetPeer(host:"studio",windows:false,models:false)
      try FleetHub.add(peer)
      var reading = MachineReport(name:peer.id,platform:FleetInspection.platformName,sample:FleetFixtures.impact(now))
      reading.machineID = machine
      try FleetHub.save(reading,for:peer)
      let enrollment = ["enroll",peer.id,"--id",machine,"--channel","restricted","--role","administrator","--apply"]
      _ = try FleetControlCommand.run(enrollment,now:now)

      // The desktop creates a copyable, preview-only command using this
      // direct enrollment. It never forwards the alias or an approval.
      let bound = try GuardDesktop.request("recipient",host:peer.id,identity:machine,recipient:key.modulus)
      XCTAssertEqual(bound["controller"] as? String,controller)
      XCTAssertEqual(bound["reporter"] as? String,machine)
      let proposal = try XCTUnwrap(bound["preview"] as? String)
      let parts = proposal.components(separatedBy:" ")
      XCTAssertEqual(parts,["agentmeter","manage","approve-alerts",controller,"--expected-id",machine,
                            "--recipient",key.encoded,"--hours","1","--notifications"])
      XCTAssertThrowsError(try GuardDesktop.request("recipient",host:peer.id,identity:controller,recipient:key.modulus))
      XCTAssertThrowsError(try key.preview(controller:machine,reporter:machine))
      XCTAssertThrowsError(try key.preview(controller:controller+" ",reporter:machine))
      XCTAssertThrowsError(try FleetControlCommand.run(Array(parts.dropFirst(2)),now:now))
      try EngineContext.$active.withValue(context) {
        let before = try FleetPolicy.load()
        let plan = try FleetControlCommand.run(Array(parts.dropFirst(2)),now:now)
        XCTAssertEqual(plan["applied"] as? Bool,false)
        XCTAssertEqual(plan["target"] as? String,machine)
        XCTAssertEqual(plan["controller"] as? String,controller)
        XCTAssertEqual(try FleetPolicy.load(),before)
      }

      // Exercise both production encoders, the restricted key parser, the
      // target policy lease, the real watcher and the independent recipient.
      let send:FleetExchange.Transport = { channel,request in
        XCTAssertEqual(channel,"restricted")
        XCTAssertEqual(request.kind,.privateReview)
        let wire = try request.command()
        let input = try FleetRequest.read(wire,actor:controller)
        XCTAssertFalse(wire.contains("config.toml"))
        return try EngineContext.$active.withValue(context) {
          let reply = try FleetExchange.answer(input,boundActor:controller,now:epoch())
          let data = try JSONEncoder().encode(reply)
          let raw = String(decoding:data,as:UTF8.self)
          for forbidden in ["synthetic-new-content","config.toml","Codex","\"changed\"","\"lost\"","\"pending\"","\"rows\"",
                            "\"Linux\"","\"macOS\"",key.encoded,folder.path] {
            XCTAssertFalse(raw.contains(forbidden))
          }
          XCTAssertNil(reply.inspection)
          if let reference = request.alertFollow, reference != "begin" {
            XCTAssertTrue(reply.alertEnvelope?.sealed.isEmpty == true)
            XCTAssertEqual(reply.alertEnvelope?.attention?.count,32)
          }
          XCTAssertFalse(fm.fileExists(atPath:GuardMailbox.inbox.path))
          XCTAssertFalse(fm.fileExists(atPath:GuardMailbox.outbox.path))
          return try JSONDecoder().decode(FleetResponse.self,from:data)
        }
      }
      let never:FleetExchange.Transport = { _,_ in XCTFail("An ineligible viewer contacted the reporter"); throw FleetOperator.denied }
      XCTAssertThrowsError(try GuardRemote(host:peer.id,identity:controller,key:key,transport:never))
      try FleetHub.pause(peer,true)
      XCTAssertThrowsError(try GuardRemote(host:peer.id,identity:machine,key:key,transport:never))
      try FleetHub.pause(peer,false)
      reading.agentMeterVersion = "0.9.4"
      try FleetHub.save(reading,for:peer)
      XCTAssertThrowsError(try GuardRemote(host:peer.id,identity:machine,key:key,transport:never))
      reading.agentMeterVersion = "0.9.5"
      try FleetHub.save(reading,for:peer)
      let stale = MachineReport(name:peer.id,platform:FleetInspection.platformName,sample:FleetFixtures.impact(now-151))
      var expired = stale
      expired.machineID = machine
      try HubRole.write(JSONEncoder().encode(expired),FleetHub.file(peer))
      XCTAssertThrowsError(try GuardRemote(host:peer.id,identity:machine,key:key,transport:never))
      try FleetHub.save(reading,for:peer)
      try Data("synthetic-new-content".utf8).write(to:file,options:.atomic)
      let first = try GuardRemote(host:peer.id,identity:machine,key:key,transport:send)
      let clear = try decrypt(first.packet,privateKey)
      XCTAssertEqual(clear.count,193)
      XCTAssertThrowsError(try first.review(host:"other",identity:machine,key:key,bytes:clear,transport:never))
      XCTAssertThrowsError(try first.review(host:peer.id,identity:machine,key:key,bytes:Data(),transport:never))
      let report = try first.review(host:peer.id,identity:machine,key:key,bytes:clear,transport:send)
      let rows = try XCTUnwrap(report["rows"] as? [ObjectMap])
      XCTAssertEqual(rows.first?["state"] as? String,"review")
      XCTAssertEqual(report["host"] as? String,peer.id)
      XCTAssertLessThanOrEqual(try XCTUnwrap(report["expiresAt"] as? Int),epoch()+45)
      XCTAssertThrowsError(try first.review(host:peer.id,identity:machine,key:key,bytes:clear,transport:send))

      let listen = try GuardRemote(host:peer.id,identity:machine,key:key,follow:true,transport:send)
      let start = try decrypt(listen.packet,privateKey)
      let opened = try listen.open(host:peer.id,identity:machine,key:key,bytes:start,transport:send)
      let follow = try XCTUnwrap(opened.follow)
      XCTAssertFalse(try follow.check(host:peer.id,identity:machine,key:key,transport:send).pending)
      try Data("new harmless notice".utf8).write(to:file,options:.atomic)
      XCTAssertTrue(try follow.check(host:peer.id,identity:machine,key:key,transport:send).pending)
      XCTAssertThrowsError(try follow.check(host:peer.id,identity:controller,key:key,transport:never))
      let second = try GuardRemote(host:peer.id,identity:machine,key:key,transport:send)
      XCTAssertNotEqual(first.packet.sealed,second.packet.sealed)
      let next = try decrypt(second.packet,privateKey)
      XCTAssertThrowsError(try second.review(host:peer.id,identity:machine,key:key,bytes:clear,transport:never))
      try EngineContext.$active.withValue(context) {
        let prior = try XCTUnwrap(FleetPolicy.load())
        let withdraw = ["withdraw-alerts",controller]
        XCTAssertThrowsError(try FleetControlCommand.run(withdraw+["--apply"],now:epoch()))
        _ = try FleetControlCommand.run(withdraw+["--expected",prior.revision,"--apply"],now:epoch())
        let current = try XCTUnwrap(FleetPolicy.load())
        XCTAssertNil(current.privateReview)
        XCTAssertEqual(prior.grants,current.grants)
        let audit = try FleetJournal().entries(limit:20)
        XCTAssertTrue(audit.contains { $0["operation"] as? String == "private-review" })
        XCTAssertFalse(String(describing:audit).contains(key.encoded))
        XCTAssertFalse(String(describing:audit).contains("config.toml"))
      }
      XCTAssertThrowsError(try second.review(host:peer.id,identity:machine,key:key,bytes:next,transport:send))
      XCTAssertThrowsError(try follow.check(host:peer.id,identity:machine,key:key,transport:send))
      XCTAssertThrowsError(try GuardRemote(host:peer.id,identity:machine,key:key,transport:send))
      // No implicit expansion of the running collector. A new launch
      // needs an exact match of all optional scopes with this second permit.
      worker.stop()
      let nextWorker = try EngineContext.$active.withValue(context) { () -> GuardReporter in
        let flags = ["approve-alerts",controller,"--recipient",key.encoded,"--ai-connections"]
        let preview = try FleetControlCommand.run(flags,now:epoch())
        let revision = try XCTUnwrap(preview["revision"] as? String)
        XCTAssertEqual(preview["launchOptions"] as? [String],["--ai-connections"])
        _ = try FleetControlCommand.run(flags+["--expected",revision,"--pin",key.pin,"--apply"],now:epoch())
        XCTAssertThrowsError(try GuardReporter(pin:key.pin))
        XCTAssertThrowsError(try GuardReporter(pin:key.pin,options:.all))
        return try GuardReporter(pin:key.pin,options:.network)
      }
      defer { nextWorker.stop() }
      let expanded = try GuardRemote(host:peer.id,identity:machine,key:key,transport:send)
      let expandedClear = try decrypt(expanded.packet,privateKey)
      XCTAssertEqual(expandedClear.count,225)
      let extra = try expanded.review(host:peer.id,identity:machine,key:key,bytes:expandedClear,transport:send)
      let evidence = try XCTUnwrap(extra["rows"] as? [ObjectMap])
      XCTAssertEqual(evidence.count,13)
      XCTAssertEqual(evidence.last?["state"] as? String,"unknown")
      try EngineContext.$active.withValue(context) {
        let replaced = try FleetControlCommand.run(["grant",controller,"--role","administrator",
          "--allow","insights,ai-privacy","--hours","1","--apply"],now:epoch())
        XCTAssertEqual(replaced["withdrawsPrivateReview"] as? Bool,true)
        XCTAssertNil(try FleetPolicy.load()?.privateReview)
      }
      XCTAssertThrowsError(try GuardRemote(host:peer.id,identity:machine,key:key,transport:send))
      _ = try FleetControlCommand.run(["revoke",peer.id,"--apply"],now:epoch())
      XCTAssertThrowsError(try GuardRemote(host:peer.id,identity:machine,key:key,transport:never))
    }
  }
  #endif
}
