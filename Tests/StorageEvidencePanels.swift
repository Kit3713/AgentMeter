import Foundation

// Display-only fixtures. No filesystem probe, real controller or scan.
enum StorageEvidencePanels {
  // Keep the older fixture intact. Both previews get the same amounts and
  // periods, with the managed version restricted to an opaque folder ID.
  static func fixture(_ base: ObjectMap, managed: Bool) -> ObjectMap? {
    guard let until = base["until"] as? Int, var summary = base["summary"] as? ObjectMap,
          var devices = base["devices"] as? ObjectMap, var drive = (devices["devices"] as? [ObjectMap])?.first,
          var delta = drive["change"] as? ObjectMap, var footprint = base["footprint"] as? ObjectMap else { return nil }
    var result = base
    let end = until-120, start = end-172_800, peak = end-86_400
    summary["lastSample"] = end
    summary["missingProcessSamples"] = 7
    summary["lostProcessEndpoints"] = 5
    summary["lostChildEndpoints"] = 3
    summary["endpointCoveragePartial"] = false
    result["summary"] = summary
    drive["source"] = "IOKit NVMe SMART"
    drive["sampledAt"] = end
    drive["percentUsed"] = 10
    drive["spareMarginPoints"] = 90
    drive["hostWriteCommands"] = 14_820_001
    drive["powerCycles"] = 76
    drive["enduranceWindow"] = StorageDeviceHistory.enduranceWindow(from:start,until:end,samples:5,first:10,last:10)
    drive["writeTrend"] = StorageDeviceHistory.writeTrend(from:start,until:end,samples:5,
                                                          bytes:736_000_000_000,fresh:true)
    delta["hostBytesWrittenLower"] = 367_999_488_512
    delta["hostBytesWrittenUpper"] = 368_000_511_488
    delta["previousAt"] = peak
    delta["seconds"] = 86_400
    drive["change"] = delta
    devices["devices"] = [drive]
    result["devices"] = devices
    let history: [ObjectMap] = [
      ["at":start, "usedBytes":1_584_200_000_000, "allocatedBytes":390_600_000_000],
      ["at":peak, "usedBytes":1_688_200_000_000, "allocatedBytes":394_600_000_000, "sameScope":true],
      ["at":end, "usedBytes":1_577_200_000_000, "allocatedBytes":393_600_000_000, "sameScope":true]
    ]
    footprint["history"] = history
    footprint["balance"] = StorageBalance.report(history,period:nil,now:until,partial:false)
    footprint["at"] = end
    footprint["baselineAt"] = peak
    footprint["growthBytes"] = -1_000_000_000
    footprint["homeUsedChangeBytes"] = StorageFootprint.usedChange(footprint)
    if var entries = footprint["rows"] as? [ObjectMap], entries.count == 4 {
      entries[1]["growthBytes"] = -19_000_000_000
      entries[2]["growthBytes"] = 0
      entries[3]["growthBytes"] = 0
      footprint["rows"] = entries
    }
    footprint["largestIncrease"] = StorageFootprint.largestIncrease(footprint)
    result["footprint"] = footprint
    let rows: [ObjectMap] = [
      ["name":"Swift intermediates", "files":8_500, "allocatedBytes":90_000_000_000, "createdBytes":64_000_000_000,
       "unchangedBytes":58_000_000_000, "changedBytes":3_000_000_000, "privateBytes":72_000_000_000],
      ["name":"Module cache", "files":2_090, "allocatedBytes":10_000_000_000, "createdBytes":8_000_000_000,
       "unchangedBytes":5_000_000_000, "changedBytes":1_000_000_000, "privateBytes":6_000_000_000]
    ]
    let analysis: ObjectMap = ["state":"in-progress", "from":start, "until":peak, "basis":"footprint",
                               "startedAt":end, "sampledAt":end+90, "passes":2, "entries":12_480, "resumable":true,
                               "allocatedBytes":100_000_000_000, "createdBytes":72_000_000_000, "unchangedBytes":63_000_000_000,
                               "changedBytes":4_000_000_000, "privateBytes":78_000_000_000, "createdPrivateBytes":60_000_000_000,
                               "coveragePct":96, "privateCoveragePct":89, "unknownCreatedBytes":4_000_000_000, "rows":rows]
    var folder: ObjectMap = ["state":"partial", "partial":true, "lastScan":end+90, "analysis":analysis,
                             "observedAllocatedBytes":100_000_000_000, "id":String(repeating:"a",count:32)]
    if !managed {
      folder["id"] = "5d10eea1-7024-4123-a000-000000000001"
      folder["alias"] = "Build workspace"
    }
    result["folders"] = ["folders":[folder]]
    return result
  }

  @MainActor static func run(_ base: ObjectMap) {
    for managed in [false, true] {
      guard let report = fixture(base,managed:managed),
            let drive = ((report["devices"] as? ObjectMap)?["devices"] as? [ObjectMap])?.first,
            let balance = (report["footprint"] as? ObjectMap)?["balance"] as? ObjectMap,
            let folder = ((report["folders"] as? ObjectMap)?["folders"] as? [ObjectMap])?.first,
            let build = StorageBuildDisplay(folder:folder)
      else { fatalError("Incomplete evidence panel") }
      precondition(StorageDriveDisplay(item:drive).dailyAverage != nil)
      precondition(StorageBalanceDisplay(item:balance).peak?["gapBytes"] as? Int == 100_000_000_000)
      precondition(balance["gapBytes"] as? Int == -10_000_000_000)
      precondition((folder["alias"] == nil) == managed && build.resumable && build.rows.count == 2)
      precondition(build.topCategory?.contains("Swift intermediates") == true)
    }
    drive()
    space()
    review()
    print("PASS • lifetime endurance, rounded writes, retained space and scoped Fleet scan review")
  }

  static func drive() {
    let from = 1_798_416_000, until = 1_798_588_800
    let trend: ObjectMap = ["state":"measured", "from":from, "until":until, "seconds":172_800,
                            "samples":5, "hostBytesWritten":2_048_000_000, "averageHostWriteBytesPerDay":1_024_000_000]
    let wear: ObjectMap = ["from":from, "until":until, "samples":5, "firstPercentUsed":10,
                           "lastPercentUsed":10, "changePoints":0]
    let large = "18446744073709551616"
    var change: ObjectMap = ["state":"measured", "hostBytesWritten":0, "hostBytesWrittenLower":0,
                             "hostBytesWrittenUpper":511_488, "powerCycles":0, "seconds":120]
    var device: ObjectMap = ["state":"fresh", "protocol":"NVMe", "percentUsed":10, "sampledAt":until,
                             "writeTrend":trend, "enduranceWindow":wear, "change":change, "spareMarginPoints":-2,
                             "hostWriteCommandsExact":large, "hostBytesWrittenLowerExact":large,
                             "hostBytesWrittenUpperExact":"18446744073710063104",
                             "criticalWarningReasons":["Available spare below threshold", "/fixture/name"]]
    let display = StorageDriveDisplay(item:device)
    precondition(display.warnings == ["Available spare below threshold"])
    precondition(display.hasLifetimeEstimate && display.status.contains("rated endurance"))
    let ten = DiskFormat.percent(10)
    precondition(display.enduranceHistory == ten + " at earliest check shown · " + ten + " at last check")
    precondition(display.enduranceWindow?["changePoints"] as? Int == 0)
    precondition(display.spareMargin == "−2 percentage points")
    precondition(display.intervalBounds == "0 to " + 511_488.formatted() + " B")
    precondition(display.interval?.contains(511_488.formatted()) == true)
    precondition(display.lifetimeBounds?.hasPrefix(large) == true)
    precondition(display.counters(interval:false).first?.1 == large)
    precondition(display.counters(interval:true).first?.1 == "0")
    precondition(display.dailyAverage?.contains(DiskFormat.bytes(1_024_000_000) + "/day") == true)
    precondition(display.trendSpan?.contains("5 checks") == true)
    let cache = StorageDriveDisplay(item:device,historicalReport:true)
    precondition(cache.historical && cache.healthLabel.contains("At last check") &&
                 cache.dailyAverage?.contains("Historical") == true)
    change["hostBytesWritten"] = 512_000
    change["hostBytesWrittenLower"] = 512
    change["hostBytesWrittenUpper"] = 1_023_488
    change["state"] = "historical"
    device["state"] = "stale"
    device["change"] = change
    let historical = StorageDriveDisplay(item:device)
    precondition(historical.dailyAverage?.contains("Historical") == true)
    precondition(historical.intervalBounds == "512 to " + 1_023_488.formatted() + " B")
    precondition(historical.enduranceHistory?.contains("now") == false)
    let old = StorageDriveDisplay(item:["percentUsed":NSNull(), "change":["state":"baseline"]])
    precondition(old.dailyAverage == nil && old.intervalBounds == nil && old.enduranceHistory == nil)
    precondition(DiskFormat.processCoverage(["partial":true,"missingProcessSamples":3])?.contains("3 missing") == true)
    precondition(DiskFormat.processCoverage(["missingProcessSamples":0]) == nil)
    precondition(DiskFormat.processCoverage(["partial":true]) == "Partial coverage")
    let endpoints = DiskFormat.lostEndpoints(["lostProcessEndpoints":5, "lostChildEndpoints":3, "endpointCoveragePartial":true])
    precondition(endpoints?.contains("5 observed") == true && endpoints?.contains("including 3 children") == true)
    precondition(DiskFormat.lostEndpoints(["lostProcessEndpoints":0, "lostChildEndpoints":0]) == nil)
    precondition(DiskFormat.lostEndpoints(["endpointCoveragePartial":true]) != nil)
  }

  static func space() {
    let peak: ObjectMap = ["gapBytes":9_000_000_000, "scopeVerified":true]
    var item: ObjectMap = ["state":"reported", "homeUsedChangeBytes":-1200, "toolChangeBytes":0,
                           "gapBytes":-1200, "stale":true, "scopeVerified":false, "peak":peak]
    let balance = StorageBalanceDisplay(item:item)
    precondition(balance.stale && !balance.verified && balance.peak != nil)
    precondition(balance.rows.map(\.1) == ["−" + DiskFormat.bytes(1200), "0 B", "−" + DiskFormat.bytes(1200)])
    item["gapBytes"] = 9_000_000_000
    precondition(StorageBalanceDisplay(item:item).peak == nil)
    precondition(DiskFormat.signedBytes(NSNull()) == "—" && DiskFormat.signedBytes(1) == "+1 B")
    precondition(!StorageBalanceDisplay(item:["state":"unavailable"]).reported)

    let groups: [ObjectMap] = [["name":".build", "createdBytes":4_096], ["name":"Other", "createdBytes":0],
                               ["name":"/fixture/private", "createdBytes":9_999]]
    var analysis: ObjectMap = ["state":"in-progress", "entries":14, "passes":2, "resumable":true,
                               "createdBytes":4_096, "privateBytes":NSNull(), "basis":"footprint", "rows":groups]
    var folder: ObjectMap = ["id":String(repeating:"a",count:32), "alias":"Fixture folder", "analysis":analysis]
    precondition(StorageBuildDisplay.label(folder,managed:true) == "Folder AAAAAAAA")
    precondition(StorageBuildDisplay.label(folder,managed:false) == "Fixture folder")
    precondition(StorageBuildDisplay.label(["id":"/fixture/name"],managed:true) == "Folder")
    guard let display = StorageBuildDisplay(folder:folder) else { fatalError("Missing build analysis") }
    precondition(display.resumable && display.status != nil && display.progress.contains("2 passes"))
    precondition(display.rows.count == 2 && display.topCategory == ".build · " + DiskFormat.bytes(4096))
    precondition(display.created == DiskFormat.bytes(4096))
    analysis["state"] = "partial"
    analysis["createdBytes"] = NSNull()
    folder["analysis"] = analysis
    precondition(StorageBuildDisplay(folder:folder)?.resumable == false)
    precondition(StorageBuildDisplay(folder:folder)?.created == "—")
    precondition(StorageBuildDisplay(folder:[:]) == nil)
  }

  @MainActor static func review() {
    final class Reporter {
      let now = epoch(), machine = String(repeating:"b",count:32), folder = String(repeating:"c",count:32)
      var role = "operator", revoked = false, stale = false, eligible = true, online = true
      func query(_ args:[String]) throws -> ObjectMap {
        if args == ["manage","list","--json"] {
          return ["rows":[["host":"demo", "machineID":machine, "state":"fresh", "role":role]]]
        }
        if args == ["manage","tools","demo","--json"] {
          var tool = FleetToolQuery.Name.storage.catalog
          tool["access"] = revoked ? "denied" : "authorized"
          tool["expiresAt"] = now+600
          let actions = [FleetChange.Operation.folderScan,.folderSchedule].map { operation -> ObjectMap in
            ["name":operation.rawValue, "required":operation.scope.rawValue,
             "requiresAll":operation.requiresAll, "requiresPreview":true, "eligibleRole":eligible]
          }
          return ["host":"demo", "machineID":machine, "tools":[tool], "actions":actions,
                  "enrolled":true, "controlRoute":online]
        }
        precondition(args == ["manage","inspect","demo","storage","--since","7d","--expected-id",machine,
                              "--source","cached","--json"])
        let meta: ObjectMap = ["host":"demo", "machineID":machine, "platform":"Linux", "permission":"storage",
                               "source":"cached", "sampledAt":now, "expiresAt":now+600, "freshUntil":now+90, "stale":stale]
        return ["tool":"storage", "fleet":meta, "folders":["folders":[["id":folder]]]]
      }
    }
    func settle(_ ready: () -> Bool) {
      let end = Date().addingTimeInterval(5)
      while !ready() && Date() < end { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
      precondition(ready())
    }
    let demo = Reporter()
    let model = FleetToolModel(.init(host:"demo",page:.storage),query:demo.query)
    func read() {
      model.start()
      settle { model.busy.isEmpty }
      precondition(model.snapshot != nil)
    }
    read()
    let ticket = model.generation
    guard let review = model.folderScanReview(demo.folder,generation:ticket) else { fatalError("Missing scan review") }
    let form: ObjectMap = ["arguments":["preview","demo","folder-scan"], "fields":[["label":"Managed folder ID"]]]
    var host: ObjectMap = ["id":"demo", "machineID":demo.machine, "actions":[form]]
    let fields = review.prefill(host)?["fields"] as? [ObjectMap]
    precondition(fields?.first?["locked"] as? Bool == true && fields?.first?["value"] as? String == demo.folder)
    guard let schedule = model.folderScheduleReview(demo.folder,generation:ticket) else { fatalError("Missing schedule review") }
    let cadence: ObjectMap = ["arguments":["preview","demo","folder-schedule"],
                             "fields":[["label":"Folder ID"] as ObjectMap,["label":"Interval","choices":["off","6","24"]]]]
    let scheduleForm = schedule.prefill(["id":"demo","machineID":demo.machine,"actions":[cadence]])
    let scheduled = scheduleForm?["fields"] as? [ObjectMap]
    precondition(scheduled?.first?["locked"] as? Bool == true && scheduled?.first?["value"] as? String == demo.folder)
    precondition(scheduled?.last?["choices"] as? [String] == ["off","6","24"])
    precondition(schedule.prefill(host) == nil)
    precondition(model.folderScheduleReview(String(repeating:"e",count:32),generation:ticket) == nil)
    precondition(model.folderScheduleReview(demo.folder,generation:ticket,now:demo.now+90) == nil)
    precondition(review.prefill(host,now:demo.now+90) == nil)
    host["machineID"] = String(repeating:"d",count:32)
    precondition(review.prefill(host) == nil)
    precondition(model.folderScanReview(String(repeating:"e",count:32),generation:ticket) == nil)
    precondition(model.folderScanReview("--apply",generation:ticket) == nil)
    precondition(model.folderScanReview(demo.folder,generation:ticket,now:demo.now+90) == nil)
    demo.role = "observer"
    read()
    precondition(!model.canReviewFolderScan && !model.canReviewFolderSchedule)
    demo.role = "operator"
    demo.eligible = false
    read()
    precondition(!model.canReviewFolderScan && !model.canReviewFolderSchedule)
    demo.eligible = true
    demo.online = false
    read()
    precondition(!model.canReviewFolderScan && !model.canReviewFolderSchedule)
    demo.online = true
    demo.stale = true
    read()
    precondition(!model.canReviewFolderScan && !model.canReviewFolderSchedule)
    demo.stale = false
    read()
    precondition(model.canReviewFolderScan && model.folderScanReview(demo.folder,generation:ticket) == nil)
    precondition(model.canReviewFolderSchedule && model.folderScheduleReview(demo.folder,generation:ticket) == nil)
    demo.revoked = true
    model.tick(now:demo.now+30)
    settle { model.snapshot == nil }
    precondition(!model.canReviewFolderScan && !model.canReviewFolderSchedule)
  }
}
