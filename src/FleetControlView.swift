#if os(macOS) && !SWIFT_PACKAGE
import SwiftUI

private final class FleetPanelModel: ObservableObject {
  @Published var summary = ""
  @Published var note = ""
  @Published var sections = [ObjectMap]()
  @Published var message = ""
  @Published var busy = false
  private let queue = DispatchQueue(label:"AgentMeter.FleetControl", qos:.userInitiated)

  func request(_ args: [String], reply: @escaping (ObjectMap) -> Void) {
    guard !busy else { return }
    busy = true
    let current = EngineContext.active
    queue.async { [weak self] in
      let result = Result {
        let context = try current ?? EngineContext.fixture()
        return try EngineContext.$active.withValue(context) { try EngineRouter.query(["manage"] + args) }
      }
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.busy = false
        switch result {
        case .success(let value): reply(value)
        case .failure(let error):
          self.message = (error as? EngineFailure)?.message ?? "Fleet request failed. Check the local audit."
        }
      }
    }
  }

  func reload() {
    request(["panel"]) { [weak self] panel in
      self?.summary = panel["summary"] as? String ?? ""
      self?.note = panel["note"] as? String ?? ""
      self?.sections = panel["sections"] as? [ObjectMap] ?? []
    }
  }
}

/// Opening this page only reads cached data. Local enrollment and actions
/// against a selected target each require a separate deliberate confirmation.
struct FleetControlView: View {
  @StateObject private var model = FleetPanelModel()
  @State private var tab = 0
  @State private var selection = ""
  @State private var action = 0
  @State private var confirming = false

  private var section: ObjectMap { model.sections.indices.contains(tab) ? model.sections[tab] : [:] }
  private var rows: [ObjectMap] { section["rows"] as? [ObjectMap] ?? [] }
  private var selected: ObjectMap {
    rows.first { $0["id"] as? String == selection } ?? rows.first ?? [:]
  }
  private var forms: [ObjectMap] { selected["actions"] as? [ObjectMap] ?? [] }
  private var form: ObjectMap { forms.indices.contains(action) ? forms[action] : [:] }

  private func review() {
    guard let args = form["arguments"] as? [String] else { return }
    if form["readOnly"] as? Bool == true {
      model.request(args) { result in
        let count = (result["rows"] as? [ObjectMap])?.count ?? 0
        model.message = "\(count) sampled minutes on this page. Open Analytics for comparisons."
      }
    } else if args == ["identity"] { confirming = true }
  }

  private func cells(_ items: [String]) -> some View {
    HStack(spacing:10) {
      ForEach(items.indices, id:\.self) { index in
        Text(items[index])
          .lineLimit(1)
          .truncationMode(.middle)
          .frame(maxWidth:.infinity, alignment:.leading)
          .help(items[index])
      }
    }.padding(.horizontal,12).padding(.vertical,8)
  }

  var body: some View {
    VStack(alignment:.leading, spacing:12) {
      HStack {
        Text(model.summary).font(.title3.bold()).foregroundStyle(accent)
        Spacer()
        if model.busy { ProgressView().controlSize(.small) }
        Button("Refresh", systemImage:"arrow.clockwise") { model.message = ""; model.reload() }
          .disabled(model.busy)
      }
      Text(model.note).foregroundStyle(.secondary)
      if model.sections.count > 1 {
        Picker("View", selection:$tab) {
          ForEach(model.sections.indices,id:\.self) { i in
            Text(model.sections[i]["title"] as? String ?? "").tag(i)
          }
        }.pickerStyle(.segmented).labelsHidden()
      }
      cells(section["headers"] as? [String] ?? []).font(.caption.bold()).foregroundStyle(.secondary)
      ScrollView {
        LazyVStack(alignment:.leading,spacing:3) {
          ForEach(rows.indices,id:\.self) { index in
            let row = rows[index]
            let id = row["id"] as? String ?? ""
            let active = id == selected["id"] as? String
            Button {
              selection = id
              action = 0
              model.message = ""
            } label: {
              cells(row["cells"] as? [String] ?? [])
                .background(active ? accent.opacity(0.2) : Color.primary.opacity(index.isMultiple(of:2) ? 0.035 : 0),
                            in:RoundedRectangle(cornerRadius:6))
            }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
          }
        }
      }
      Text(selected["detail"] as? String ?? "No entries here yet.")
        .font(.callout.monospacedDigit()).textSelection(.enabled)
        .padding(12).frame(maxWidth:.infinity,alignment:.leading)
        .background(Color.primary.opacity(0.055),in:RoundedRectangle(cornerRadius:9))
      if !forms.isEmpty {
        HStack {
          Picker("Action", selection:$action) {
            ForEach(forms.indices,id:\.self) { i in Text(forms[i]["title"] as? String ?? "").tag(i) }
          }
          Button("Review…") { review() }
        }.disabled(model.busy)
      }
      if !model.message.isEmpty { Text(model.message).font(.callout).textSelection(.enabled) }
    }
    .padding(14)
    .onAppear { model.reload() }
    .onChange(of:tab) { _,_ in selection = ""; action = 0; model.message = "" }
    .alert("Enable identity?", isPresented:$confirming) {
      Button("Enable") { model.request(["identity","--apply"]) { _ in model.reload() } }
      Button("Cancel",role:.cancel) {}
    } message: { Text(form["effect"] as? String ?? "") }
  }
}
#endif
