import SwiftUI

/// Presentation preferences belong to the viewer, including when a Fleet
/// report is open. None of these keys are part of a reporter's settings.
enum ViewerAccessibility {
  static let text = "accessibility/textScale"
  static let contrast = "accessibility/increaseContrast"
  static let motion = "accessibility/reduceMotion"
  static let values = "accessibility/showChartValues"
  static let quiet = "accessibility/quietLiveUpdates"
  static let sizes = [100,115,130]

  static func percent(_ value:Int) -> Int { sizes.contains(value) ? value : 100 }

  static func row(_ title:String,columns:[String],values:[String],note:String = "") -> String {
    var text = [title]
    for (i,key) in columns.enumerated() {
      let value = values.indices.contains(i) ? values[i] : ""
      text.append(key + " " + (value == "—" || value.isEmpty ? "unavailable" : value))
    }
    if !note.isEmpty { text.append(note) }
    return text.filter { !$0.isEmpty }.joined(separator:", ")
  }

  static func redraw(quiet:Bool,previous:Int?,next:Int) -> Bool {
    guard quiet, let previous, previous > 0, next >= previous else { return true }
    return next-previous >= 30
  }

  /// Scale the *rendered* controls too, including custom fixed-point text,
  /// with scrollable overflow when the minimum layout exceeds the window.
  struct Viewport {
    let scale:CGFloat
    let layout:CGSize
    var rendered:CGSize { CGSize(width:layout.width*scale,height:layout.height*scale) }
    var axes:Axis.Set
    init(size:CGSize,minimum:CGSize,percent:Int) {
      let scale = CGFloat(ViewerAccessibility.percent(percent))/100
      self.scale = scale
      layout = CGSize(width:max(minimum.width,size.width/scale),height:max(minimum.height,size.height/scale))
      axes = []
      if minimum.width*scale > size.width { axes.insert(.horizontal) }
      if minimum.height*scale > size.height { axes.insert(.vertical) }
    }
    func scaled<V:View>(_ content:V) -> some View {
      content.frame(width:layout.width,height:layout.height)
        .scaleEffect(scale,anchor:.topLeading)
        .frame(width:rendered.width,height:rendered.height,alignment:.topLeading)
    }
  }
}

private struct QuietUpdatesKey:EnvironmentKey { static let defaultValue = false }
private struct ChartValuesKey:EnvironmentKey { static let defaultValue = false }
private struct ReducedMotionKey:EnvironmentKey { static let defaultValue = false }
private struct ViewerScaleKey:EnvironmentKey { static let defaultValue = 100 }
extension EnvironmentValues {
  var agentMeterQuietUpdates:Bool {
    get { self[QuietUpdatesKey.self] }
    set { self[QuietUpdatesKey.self] = newValue }
  }
  var agentMeterChartValues:Bool {
    get { self[ChartValuesKey.self] }
    set { self[ChartValuesKey.self] = newValue }
  }
  var agentMeterReducedMotion:Bool {
    get { self[ReducedMotionKey.self] }
    set { self[ReducedMotionKey.self] = newValue }
  }
  var agentMeterTextScale:Int {
    get { self[ViewerScaleKey.self] }
    set { self[ViewerScaleKey.self] = newValue }
  }
}

private struct ViewerOptions:DynamicProperty {
  @AppStorage(ViewerAccessibility.text) var text = 100
  @AppStorage(ViewerAccessibility.contrast) var contrast = false
  @AppStorage(ViewerAccessibility.motion) var motion = false
  @AppStorage(ViewerAccessibility.values) var values = false
  @AppStorage(ViewerAccessibility.quiet) var quiet = false
}

struct ViewerAccessibilityModifier:ViewModifier {
  private var options = ViewerOptions()
  @Environment(\.accessibilityReduceMotion) private var osMotion
  @Environment(\.accessibilityDifferentiateWithoutColor) private var osLabels
  @Environment(\.colorSchemeContrast) private var osContrast
  let minimum:CGSize
  init(minimum:CGSize = CGSize(width:890,height:610)) { self.minimum = minimum }

  func body(content:Content) -> some View {
    let reduced = osMotion || options.motion
    GeometryReader { proxy in
      let view = ViewerAccessibility.Viewport(size:proxy.size,minimum:minimum,percent:options.text)
      ScrollView(view.axes) {
        view.scaled(content)
      }
      .frame(width:proxy.size.width,height:proxy.size.height,alignment:.topLeading)
    }
    .environment(\.agentMeterQuietUpdates,options.quiet)
    .environment(\.agentMeterChartValues,options.values || osLabels)
    .environment(\.agentMeterReducedMotion,reduced)
    .environment(\.agentMeterTextScale,ViewerAccessibility.percent(options.text))
    .contrast(options.contrast || osContrast == .increased ? 1.18 : 1)
    .transaction { transaction in
      if reduced { transaction.animation = nil; transaction.disablesAnimations = true }
    }
  }
}

struct ViewerAccessibilitySettings:View {
  private var options = ViewerOptions()
  var body:some View {
    VStack(alignment:.leading,spacing:11) {
      Label("Accessibility",systemImage:"accessibility").font(.headline).accessibilityAddTraits(.isHeader)
      Text("On this computer, for local and managed views. These settings leave other computers unchanged.")
        .font(.callout).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
      Picker("Text size",selection:Binding(get:{ ViewerAccessibility.percent(options.text) },set:{ options.text = $0 })) {
        Text("Default").tag(100)
        Text("115%").tag(115)
        Text("130%").tag(130)
      }.pickerStyle(.segmented).frame(maxWidth:400)
      Toggle("Increase contrast",isOn:options.$contrast)
      Toggle("Reduce motion",isOn:options.$motion)
      Toggle("Show chart values",isOn:options.$values)
        .accessibilityHint("Keep recent chart values visible without hovering.")
      Toggle("Quiet live updates",isOn:options.$quiet)
        .accessibilityHint("Space out routine updates by 30 seconds. Monitoring and alerts continue.")
      Text("Quiet mode spaces out routine dashboard updates by 30 seconds. Collection, alerts and expiry checks continue.")
        .font(.callout).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
      Button("Restore accessibility defaults") {
        options.text = 100
        options.contrast = false
        options.motion = false
        options.values = false
        options.quiet = false
      }
    }.toggleStyle(.switch).frame(maxWidth:.infinity,alignment:.leading)
  }
}

struct ViewerAccessibilitySheet:View {
  @Environment(\.dismiss) private var dismiss
  var body:some View {
    VStack(alignment:.trailing,spacing:16) {
      ViewerAccessibilitySettings()
      Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
    }.padding(20)
      .modifier(ViewerAccessibilityModifier(minimum:CGSize(width:475,height:395)))
      .frame(width:630,height:530)
      .preferredColorScheme(.dark)
  }
}
