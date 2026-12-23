import Foundation
import IOKit

final class Drive {
  private var prior: (Int, Int)?
  var series =
    (try? JSONDecoder().decode([DiskSample].self, from: Data(contentsOf: DiskSample.file))) ?? []
  // Read cumulative host writes on the internal disk. Never request raw disk access.
  private func writes() -> Int? {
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
    return stats?["Bytes (Write)"] as? Int
  }
  func sample(_ time: Int, _ active: Bool) {
    if let (t, _) = prior, time - t < 60 { return }
    guard let v = writes() else { return }
    defer { prior = (time, v) }
    if let (t, b) = prior, time - t <= 95, v >= b {
      series.append(DiskSample(t: time, bytes: v - b, active: active))
      series = series.filter { $0.t >= time - 86400 }
      if series.count % 5 == 1 || series.count > 1400 {
        try? JSONEncoder().encode(series).write(to: DiskSample.file, options: .atomic)
      }
    }
  }
}
