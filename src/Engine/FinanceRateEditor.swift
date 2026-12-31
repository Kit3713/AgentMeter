import Foundation

/// Edit the original, undated override file on both desktops. A dated revision
/// has higher priority and can only be changed through its own explicit import.
extension PriceBook {
  static let newRate: [Double] = [0,0,0,0,0,0,1,1]
  private static func revision(_ saved: [String:[Double]]) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return String(UInt(bitPattern: LogReader.fingerprint(try encoder.encode(saved))), radix: 16)
  }

  static func save(_ id: String, values: [Double]?, expected: [String:[Double]]) throws -> [String:[Double]] {
    guard validModel(id), values.map({ valid(id, $0) }) ?? true else {
      throw EngineFailure("Enter a model ID, nonnegative prices, an integer tier and positive multipliers.")
    }
    let directory = file.deletingLastPathComponent()
    try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard try fm.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
      throw EngineFailure("Choose a regular local settings directory.", 2)
    }
    return try IndexLease.withLock(file) {
      var all = try load()
      guard all == expected else { throw EngineFailure("Prices changed elsewhere. Reopen the editor.", 2) }
      all[id] = values
      guard all.count <= 512 else { throw EngineFailure("Keep at most 512 custom model prices.") }
      if all != expected {
        try FinanceFile.write(JSONEncoder().encode(all), to: file)
        guard try load() == all else { throw EngineFailure("Check the saved price file.", 2) }
      }
      return all
    }
  }

  /// Internal, non-CLI GUI request using the same settings and save path.
  static func editor(_ payload: ObjectMap, at now: Int) throws -> ObjectMap {
    do {
      let saved = try load()
      let rev = try revision(saved)
      if payload["action"] as? String == "read" {
        guard payload.count == 1 else { throw EngineFailure("Invalid price editor request.") }
        var rates = saved
        for model in defaults.keys where rates[model] == nil {
          rates[model] = builtIn(model,at:now)
        }
        return ["fields":fields, "rates":rates, "revision":rev, "asOf":now, "newRate":newRate]
      }
      guard let action = payload["action"] as? String, ["save", "reset"].contains(action),
            let model = payload["model"] as? String, payload["revision"] as? String == rev,
            payload.count == (action == "reset" ? 3 : 4) else {
        throw EngineFailure("Invalid or stale price revision. Reopen the editor.", 2)
      }
      var values: [Double]?
      if action == "save" {
        guard let fields = payload["values"] as? [Any], fields.count == PriceBook.fields.count,
              JSONSerialization.isValidJSONObject(fields),
              let numbers = try? JSONDecoder().decode([Double].self, from: JSONSerialization.data(withJSONObject: fields))
        else { throw EngineFailure("Enter a number in every field.") }
        values = numbers
      }
      let updated = try save(model, values: values, expected: saved)
      return ["saved":true, "revision":try revision(updated)]
    } catch let failure as EngineFailure { throw failure }
    catch { throw EngineFailure("Check ~/.agentmeter/prices.json and its permissions.", 2) }
  }
}
