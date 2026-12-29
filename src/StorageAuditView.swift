import SwiftUI
import AppKit

// A single foreground request. Never begin a sample merely by opening the
// sheet or browsing the report. No process, host or drive ratios are derived.
struct StorageAuditDisplay: Sendable {
  struct Reading: Sendable {
    let label: String
    let value: String
  }
  let status: String
  let readings: [Reading]
  let writers: [Reading]
  let notes: [String]

  init(_ report: [String: Any]) {
    let state = report["state"] as? String
    switch state {
    case "reported": status = "Disk check complete"
    case "partial": status = "Partial sample · see limitations below"
    case "denied": status = "Access denied. No elevation was requested."
    case "busy": status = "Another disk check is active."
    case "cancelled": status = "Disk check cancelled."
    case "no-targets": status = "No eligible AI processes were active."
    case "unavailable": status = "Disk counters are unavailable."
    default: status = "Could not complete the disk check."
    }
    notes = report["notes"] as? [String] ?? []
    guard state == "reported" || state == "partial" else { readings = []; writers = []; return }
    var result = [Reading]()
    if let elapsed = DiskFormat.value(report["elapsedMs"]) {
      result.append(.init(label: "Elapsed", value: DiskFormat.number(elapsed / 1000) + " s"))
    }
    for (key, label) in [("observedWriteBytes","Host writes · disk0"),
                         ("controllerWriteBytes","NVMe host writes · controller"),
                         ("aiWriteBytes","AI process writes"),
                         ("directWriteBytes","Direct apps"),
                         ("childWriteBytes","Child processes")] {
      result.append(.init(label: label, value: DiskFormat.bytes(report[key])))
    }
    if let count = report["sampledProcesses"] as? Int {
      let missing = (report["unpairedProcesses"] as? Int).map { $0.formatted() } ?? "—"
      result.append(.init(label: "Processes sampled", value: count.formatted() + " · " + missing + " unpaired"))
    }
    readings = result
    var grouped = [Reading]()
    for row in (report["writers"] as? [[String: Any]] ?? []).prefix(12) {
      let source = row["provider"] as? String ?? "Unknown"
      let chain = (row["chain"] as? [String] ?? []).joined(separator: " → ")
      let name = chain.isEmpty ? row["name"] as? String ?? "Unknown" : chain
      let label = source == name ? name : [source, name].joined(separator: " · ")
      let samples = (row["samples"] as? Int).map { " · " + $0.formatted() + " samples" } ?? ""
      grouped.append(.init(label: label, value: DiskFormat.bytes(row["writeBytes"]) + samples))
    }
    if report["writersTruncated"] as? Bool == true {
      grouped.append(.init(label: "Other verified writers", value: DiskFormat.bytes(report["otherWriterBytes"])))
    }
    writers = grouped
  }
}

@MainActor final class StorageAuditController: ObservableObject {
  @Published var seconds = 10
  @Published var allowed = false
  @Published var showNames = false
  @Published private(set) var started: Date?
  @Published private(set) var stopping = false
  @Published private(set) var result: StorageAuditDisplay?
  private var sample: Task<Void, Never>?

  func start(_ query: @escaping StorageView.Query) {
    guard allowed, sample == nil, (1...30).contains(seconds) else { return }
    let args = ["storage", "audit", "--seconds", String(seconds), "--start", "--json"] + (showNames ? ["--labels"] : [])
    let context = EngineContext.active
    allowed = false
    showNames = false
    result = nil
    started = Date()
    sample = Task.detached(priority: .userInitiated) { [weak self] in
      let display: StorageAuditDisplay
      do {
        try Task.checkCancellation()
        let profile = try context ?? EngineContext.fixture()
        let report = try EngineContext.$active.withValue(profile) { try query(args) }
        display = StorageAuditDisplay(report)
      } catch {
        display = StorageAuditDisplay(["state": "error"])
      }
      await self?.finish(display)
    }
  }

  private func finish(_ display: StorageAuditDisplay) {
    result = stopping ? StorageAuditDisplay(["state": "cancelled"]) : display
    sample = nil
    started = nil
    stopping = false
  }

  func stop() {
    guard let sample, !stopping else { return }
    stopping = true
    sample.cancel()
  }

  deinit { sample?.cancel() }
}

struct StorageAuditView: View {
  let query: StorageView.Query
  @Environment(\.dismiss) private var dismiss
  @StateObject private var audit = StorageAuditController()

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Check disk writes").font(.title2.weight(.semibold))
      Text("Compare AI process writes, system disk activity and any available NVMe host counter over the same interval.")
        .fixedSize(horizontal: false, vertical: true)
      Text("Cached writes can reach disk later. A controller covers all workloads. These readings cannot measure SSD wear by application.")
        .foregroundStyle(DiskFormat.faint).fixedSize(horizontal: false, vertical: true)
      HStack {
        Toggle("Allow this one-time check", isOn: $audit.allowed).toggleStyle(.checkbox)
        Spacer()
        Stepper("\(audit.seconds) s", value: $audit.seconds, in: 1...30).monospacedDigit()
          .accessibilityLabel("Sample duration in seconds")
      }.disabled(audit.started != nil)
      Toggle("Show local process names in this result", isOn: $audit.showNames)
        .toggleStyle(.checkbox).disabled(audit.started != nil)
      if let start = audit.started {
        Text(audit.stopping ? "Stopping the check…" : "Reading disk counters for \(audit.seconds) s…")
        ProgressView(timerInterval: start...start.addingTimeInterval(Double(audit.seconds)), countsDown: false)
          .accessibilityLabel("Elapsed time")
      } else if let result = audit.result {
        Divider()
        Text(result.status).font(.headline)
        ScrollView {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(result.readings, id: \.label) { reading in
              HStack {
                Text(reading.label).foregroundStyle(DiskFormat.faint)
                Spacer()
                Text(reading.value).monospacedDigit()
              }
            }
            if !result.writers.isEmpty {
              Divider()
              Text("Process chains").font(.headline)
              ForEach(result.writers.indices, id: \.self) { i in
                let entry = result.writers[i]
                HStack(alignment: .firstTextBaseline) {
                  Text(entry.label).fixedSize(horizontal: false, vertical: true)
                  Spacer()
                  Text(entry.value).font(.callout).monospacedDigit().foregroundStyle(DiskFormat.capacity)
                }
              }
            }
            ForEach(result.notes.indices, id: \.self) { i in
              Text(result.notes[i]).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }.frame(height: result.readings.isEmpty ? 68 : 220).textSelection(.enabled)
      }
      HStack {
        Button("Close") { audit.stop(); dismiss() }.keyboardShortcut(.cancelAction)
        Spacer()
        if audit.started != nil {
          Button("Cancel check") { audit.stop() }.disabled(audit.stopping)
        } else {
          Button("Start check") { audit.start(query) }.disabled(!audit.allowed)
        }
      }
    }.padding(20).frame(width: 460)
      .onDisappear { audit.stop() }
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in audit.stop() }
  }
}
