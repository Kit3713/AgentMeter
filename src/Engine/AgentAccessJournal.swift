import Foundation

/// UTC-hour ring. Neither policy nor a slot contains client identities, command
/// lines, arguments, names, paths, prompts, readings, alerts or free-form fields.
/// Indices are append-incompatible. Change the schema before changing ordering.
enum AgentAccessJournal {
  static let hours = 24, saturation:UInt8 = 60
  static let operations = ["plans","activity","resources","power","diagnostics","watchdogs",
                           "glance","storage","fleet","privacy","other"]
  static let sources = ["cli","mcp"], scopes = ["local","machine","fleet"]
  static let size = operations.count * scopes.count * sources.count * 2

  struct Bucket: Codable {
    let version:Int
    let hour:Int
    var counts:[UInt8]
    init(hour:Int) {
      version = 1
      self.hour = hour
      counts = Array(repeating:0,count:size)
    }
  }

  static func path(_ slot:Int, in directory:URL) -> URL {
    directory.appendingPathComponent("hour-\(slot).bin")
  }

  // Only these two operations handle serialized counts. Keep any protected
  // envelope below 8 KiB, bound to this bucket, and independent of policy.json.
  static func read(_ slot:Int, in directory:URL) throws -> Bucket? {
    let file = path(slot,in:directory)
    guard try AgentAccessFiles.exists(file) else { return nil }
    let sealed = try AgentAccessFiles.read(file,limit:8192)
    let bytes = try AgentAccessProtection.open(sealed,slot:slot,directory:directory)
    let bucket = try JSONDecoder().decode(Bucket.self,from:bytes)
    guard bucket.version == 1, bucket.hour >= 0, bucket.hour <= 253_402_300_799,
          bucket.hour % 3600 == 0, bucket.hour / 3600 % hours == slot,
          bucket.counts.count == size, bucket.counts.allSatisfy({ $0 <= saturation }) else {
      throw AgentAccess.unavailable
    }
    return bucket
  }

  static func write(_ bucket:Bucket, in directory:URL) throws {
    let slot = bucket.hour / 3600 % hours
    let bytes = try JSONEncoder().encode(bucket)
    let sealed = try AgentAccessProtection.seal(bytes,slot:slot,directory:directory)
    try AgentAccessFiles.replace(sealed,at:path(slot,in:directory))
  }

  static func clear(in directory:URL) throws {
    for slot in 0..<hours {
      let file = path(slot,in:directory)
      if try AgentAccessFiles.exists(file) { try FileManager.default.removeItem(at:file) }
    }
  }

  static func record(_ request:AgentAccess.Request,allowed:Bool,now:Int,in directory:URL) throws {
    guard let source = sources.firstIndex(of:request.source),
          let scope = scopes.firstIndex(of:request.scope),
          let operation = operations.firstIndex(of:request.operation), now >= 0 else {
      throw AgentAccess.unavailable
    }
    let index = ((source * scopes.count + scope) * operations.count + operation) * 2 + (allowed ? 1 : 0)
    let hour = now / 3600 * 3600, slot = now / 3600 % hours
    var bucket = try read(slot,in:directory) ?? Bucket(hour:hour)
    if bucket.hour != hour { bucket = Bucket(hour:hour) }
    guard bucket.counts[index] < saturation else { return }
    bucket.counts[index] += 1
    try write(bucket,in:directory)
  }

  static func events(now:Int,in directory:URL) throws -> [ObjectMap] {
    var rows = [ObjectMap]()
    let newest = now / 3600
    for offset in 0..<hours where newest >= offset {
      let stamp = newest - offset
      guard let bucket = try read(stamp % hours,in:directory), bucket.hour == stamp * 3600 else { continue }
      for (index,count) in bucket.counts.enumerated() where count > 0 {
        let category = index / 2, origin = category / operations.count
        rows.append(["hour":bucket.hour,"source":sources[origin / scopes.count],
                     "scope":scopes[origin % scopes.count],"operation":operations[category % operations.count],
                     "allowed":index % 2 == 1,"count":Int(count)])
      }
    }
    return rows
  }
}
