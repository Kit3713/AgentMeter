import Foundation

/// A Fleet read has a controller-scoped key. Local aliases and arbitrary
/// executable names must never appear on that channel, even with --labels.
enum StorageDisclosure {
  @TaskLocal static var fleetKey: [UInt8]?
  static var remote:Bool { fleetKey != nil }
}
