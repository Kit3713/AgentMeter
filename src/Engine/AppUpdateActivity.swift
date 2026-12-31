import Foundation
import AgentMeterCore

/// A local receipt describes one verified download, never a completed
/// installation. Paths, catalog URLs and executable names are not inputs.
struct AppUpdateActivity {
  typealias Plan = AppUpdate.Plan
  typealias Target = AppUpdate.Target
  typealias Presenter = (Target,URL) throws -> String
  static let limit = 10
  static let damaged = EngineFailure("The saved download history could not be verified. No package was opened or removed.",2)
  static let unavailable = EngineFailure("This download is no longer available for the selected action. Review the download history again.",2)
  static let full = EngineFailure("Ten downloads are still saved for this installation. Review the history and remove an older download before saving another.",2)

  let root:URL, target:Target, installed:String
  var file:URL { root.appendingPathComponent("update-downloads.json") }
  init(root:URL,target:Target,installed:String = AM_VERSION) {
    self.root = root
    self.target = target
    self.installed = installed
  }

  struct Receipt:Codable {
    let id:String, version:String, asset:String, sha256:String, target:Target
    let stamp:AppUpdateFiles.Stamp
    let downloadedAt:Int
    var at:Int
    var discarded = false

    var valid:Bool {
      UUID(uuidString:id)?.uuidString == id && ReleaseHTTP.allowed(version:version,asset:asset)
        && asset == "AgentMeter-\(version)-\(target.suffix)" && ReleaseCatalog.digest(sha256)
        && (1...4_102_444_800).contains(downloadedAt) && (downloadedAt...4_102_444_800).contains(at)
        && (1...AppUpdate.maximum).contains(stamp.length)
        && !stamp.folder.isEmpty && !stamp.package.isEmpty
        && (target.unpacked == (stamp.application != nil)) && (target.unpacked == (stamp.inventory != nil))
        && (stamp.inventory.map(ReleaseCatalog.digest) ?? true)
    }
    func matches(_ plan:Plan) -> Bool {
      version == plan.version && target == plan.target && asset == plan.asset && sha256 == plan.sha256
    }
    var basic:ObjectMap {
      ["id":id,"version":version,"asset":asset,"sha256":sha256,"at":at,"downloadedAt":downloadedAt,
       "source":"GitHub","schema":1]
    }
  }
  private struct Ledger:Codable {
    var schema = 1
    var entries:[Receipt] = []
    var valid:Bool {
      schema == 1 && entries.count <= AppUpdateActivity.limit * Target.allCases.count
        && Set(entries.map(\.id)).count == entries.count && entries.allSatisfy(\.valid)
        && Dictionary(grouping:entries,by:\.target).values.allSatisfy { $0.count <= AppUpdateActivity.limit }
    }
  }
  private func read() throws -> Ledger {
    guard IndexMetadata(file.path) != nil else { return Ledger() }
    guard (try? AppUpdateFiles.identity(root,directory:true)) != nil, (try? AppUpdateFiles.identity(file)) != nil,
          let bytes = HubRole.limited(file,131_072), let ledger = try? JSONDecoder().decode(Ledger.self,from:bytes),
          ledger.valid else { throw Self.damaged }
    return ledger
  }

  private func write(_ receipt:Receipt,into original:Ledger) throws {
    var ledger = original
    ledger.entries.removeAll { $0.id == receipt.id }
    if ledger.entries.filter({$0.target == target}).count >= Self.limit {
      guard let oldest = ledger.entries.lastIndex(where:{ $0.target == target && ($0.discarded || missing($0)) }) else {
        throw Self.full
      }
      ledger.entries.remove(at:oldest)
    }
    ledger.entries.insert(receipt,at:0)
    guard ledger.valid else { throw Self.damaged }
    let data = try JSONEncoder().encode(ledger)
    guard data.count <= 131_072 else { throw Self.damaged }
    try HubRole.write(data,file)
  }

  private func locked<T>(_ operation:(Ledger) throws -> T) throws -> T {
    do {
      _ = try AppUpdateFiles.identity(root,directory:true)
      let lock = file.appendingPathExtension("lock")
      if IndexMetadata(lock.path) != nil { _ = try AppUpdateFiles.identity(lock) }
      return try IndexLease.withLock(file,waitMilliseconds:500) { try operation(read()) }
    } catch let failure as EngineFailure { throw failure }
    catch { throw EngineFailure("Download history is busy or unavailable. Close any other update review and try again.",2) }
  }
  private func files(_ item:Receipt) -> AppUpdateFiles {
    AppUpdateFiles(root:root,id:item.id,asset:item.asset,target:item.target)
  }
  private func missing(_ item:Receipt) -> Bool {
    let saved = files(item)
    return IndexMetadata(saved.folder.path) == nil ||
      (IndexMetadata(saved.package.path) == nil && saved.app.flatMap({IndexMetadata($0.path)}) == nil)
  }
  private func intact(_ item:Receipt) -> Bool {
    let saved = files(item)
    return (try? saved.inspect(item.stamp)) != nil &&
      (saved.app.map({ IndexMetadata($0.path)?.kind == .directory }) ?? true)
  }

  /// Only a current matching package can be resumed. Check release identity
  /// again on apply even when the most recent public check has aged out.
  private func rows(_ ledger:Ledger,now:Int,catalog:ReleaseCatalog?) -> [(Receipt,ObjectMap)] {
    let local = ledger.entries.filter { $0.target == target }
    let latest = local.filter { !$0.discarded }.max { ReleaseVersion.compare($0.version,$1.version) == -1 }
    let accepted = catalog?.appReceipt(at:now)
    var offered = false
    return local.map { item in
      var row = item.basic
      let title = "AgentMeter \(item.version)"
      let owned = files(item)
      var state:String, detail:String, canDiscard = false, resume = false
      if item.discarded {
        state = "discarded"
        detail = "Removed the saved download. Your installation was left in place."
      } else if item.at > now+5 {
        state = "unavailable"
        detail = "Check the clock before reviewing this download."
      } else if missing(item) {
        state = "missing"
        detail = "The saved package was moved or removed."
      } else if (try? owned.inspect(item.stamp)) == nil {
        state = "changed"
        detail = "The saved files changed or are unavailable. Download a new copy after reviewing the release."
      } else if owned.inUse {
        state = "in-use"
        detail = "This copy is running from the download folder. Switch to an installed copy before removing it."
      } else {
        canDiscard = true
        let current = accepted.map { $0.versions["agentmeter"] == item.version && $0.assets[item.asset] == item.sha256 } ?? true
        if !intact(item) {
          state = "missing"
          detail = "The extracted app was moved. You can remove its saved ZIP."
        } else if ReleaseVersion.compare(item.version,installed) != 1 {
          state = "superseded"
          detail = "The running version is already this release or newer."
        } else if !current || offered || latest?.version != item.version || latest?.sha256 != item.sha256 {
          state = "superseded"
          detail = "This download no longer matches the latest package. Review the current release."
        } else {
          state = "verified"
          detail = "Verified download. Installation still requires your action. \(target.instruction)"
          offered = true
          resume = true
        }
      }
      row["title"] = title
      row["detail"] = detail
      row["state"] = state
      row["canResume"] = resume
      row["canDiscard"] = canDiscard
      return (item,row)
    }
  }
  func list(now:Int,catalog:ReleaseCatalog?) throws -> [ObjectMap] {
    try rows(read(),now:now,catalog:catalog).map { $0.1 }
  }

  /// This check saves repeat downloads after the caller has refreshed and
  /// matched the public version and digest. The actual handoff checks bytes.
  func match(_ plan:Plan,now:Int) throws -> Receipt? {
    let local = try read().entries.filter { $0.target == target && !$0.discarded }
    if let existing = local.first(where:{ $0.matches(plan) && $0.at <= now+5 && intact($0) }) { return existing }
    if local.count >= Self.limit && !local.contains(where:missing) { throw Self.full }
    return nil
  }
  private func select(_ id:String,discard:Bool,ledger:Ledger,now:Int,catalog:ReleaseCatalog?) throws -> Receipt {
    guard let selected = rows(ledger,now:now,catalog:catalog).first(where:{ $0.0.id == id }),
          selected.1[discard ? "canDiscard" : "canResume"] as? Bool == true else { throw Self.unavailable }
    return selected.0
  }
  func preview(_ id:String,discard:Bool,now:Int,catalog:ReleaseCatalog?) throws -> ObjectMap {
    let item = try select(id,discard:discard,ledger:read(),now:now,catalog:catalog)
    var result = item.basic
    result["operation"] = discard ? "discard":"resume"
    result["state"] = "preview"
    result["title"] = discard ? "Remove the AgentMeter \(item.version) download?" : "Resume the AgentMeter \(item.version) update?"
    result["detail"] = discard
      ? "Remove the verified download and any matching extracted copy in its private folder. This leaves your installation and data in place."
      : "Check GitHub for the same release and verify the saved package again. \(target.instruction)"
    result["action"] = discard ? "Remove download":target.resumeButton
    return result
  }

  private func handoff(_ item:Receipt,using present:Presenter) -> ObjectMap {
    let destination = files(item).destination
    let action = (try? present(item.target,destination)) ?? "downloaded"
    var result = item.basic
    result["title"] = action == "installer-opened" ? "Installer opened" : "AgentMeter \(item.version) verified"
    result["detail"] = item.target.instruction
    result["state"] = "verified"
    result["verified"] = true
    result["path"] = destination.path
    result["action"] = action
    return result
  }

  func record(_ plan:Plan,folder:URL,at now:Int,present:Presenter) throws -> ObjectMap {
    let id = folder.lastPathComponent
    guard UUID(uuidString:id)?.uuidString == id, plan.target == target else { throw AppUpdate.invalid }
    let saved = AppUpdateFiles(root:root,id:id,asset:plan.asset,target:target)
    guard saved.folder.standardizedFileURL == folder.standardizedFileURL else { throw AppUpdate.integrity }
    let stamp = try saved.snapshot(digest:plan.sha256)
    let item = Receipt(id:id,version:plan.version,asset:plan.asset,sha256:plan.sha256,target:target,
                       stamp:stamp,downloadedAt:now,at:now)
    return try locked { ledger in
      guard !ledger.entries.contains(where:{ !$0.discarded && $0.matches(plan) && intact($0) }) else {
        throw EngineFailure("This download is already saved. Review the existing download to continue.",2)
      }
      try saved.inspect(stamp)
      try write(item,into:ledger)
      return handoff(item,using:present)
    }
  }

  func resume(_ id:String,plan:Plan,now:Int,verify:(Plan,URL) throws -> URL,present:Presenter) throws -> ObjectMap {
    try locked { ledger in
      var item = try select(id,discard:false,ledger:ledger,now:now,catalog:nil)
      guard item.matches(plan), plan.target == target else { throw Self.unavailable }
      let saved = files(item)
      guard try saved.snapshot(digest:item.sha256) == item.stamp else { throw AppUpdate.integrity }
      let ready = try verify(plan,saved.package)
      guard ready.standardizedFileURL == saved.destination.standardizedFileURL,
            try saved.snapshot(digest:item.sha256) == item.stamp else { throw AppUpdate.integrity }
      item.at = max(item.at,now)
      try write(item,into:ledger)
      return handoff(item,using:present)
    }
  }

  func discard(_ id:String,now:Int) throws -> ObjectMap {
    try locked { ledger in
      var item = try select(id,discard:true,ledger:ledger,now:now,catalog:nil)
      try files(item).remove(item.stamp,digest:item.sha256)
      item.discarded = true
      item.at = max(item.at,now)
      try write(item,into:ledger)
      var result = item.basic
      result["state"] = "discarded"
      result["title"] = "Removed the AgentMeter \(item.version) download"
      result["detail"] = "Your installation and data were left in place."
      return result
    }
  }
}
