#if os(macOS)
import Foundation
import IOKit

enum Drive {
  // Read cumulative host writes on the internal disk. Never request raw disk access.
  static func counters() -> (read:Int, write:Int, identity:UInt64)? {
    let disk = IOServiceGetMatchingService(
      kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, "disk0"))
    guard disk != 0 else { return nil }
    defer { IOObjectRelease(disk) }
    var parent: io_registry_entry_t = 0
    guard IORegistryEntryGetParentEntry(disk, kIOServicePlane, &parent) == KERN_SUCCESS else {
      return nil
    }
    defer { IOObjectRelease(parent) }
    let stats =
      IORegistryEntryCreateCFProperty(parent, "Statistics" as CFString, kCFAllocatorDefault, 0)?
      .takeRetainedValue() as? [String: Any]
    var identity:UInt64 = 0
    guard IORegistryEntryGetRegistryEntryID(parent,&identity) == KERN_SUCCESS, identity != 0,
          let r = stats?["Bytes (Read)"] as? Int, let w = stats?["Bytes (Write)"] as? Int else {
      return nil
    }
    return (r, w, identity)
  }
}
#endif
