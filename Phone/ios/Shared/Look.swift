import SwiftUI

extension Color {
  init(hex: UInt32) {
    self.init(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
  }
  static let page = Color(hex: 0x12151D), card = Color(hex: 0x1C2029), mint = Color(hex: 0x5CE1CA)
  static let amber = Color(hex: 0xFFA63D), alarm = Color(hex: 0xFF5A5A), live = Color(hex: 0x30D158), soft = Color(hex: 0x9AA0AA)
  static func left(_ n: Double) -> Color { n <= 5 ? .alarm : n <= 20 ? .amber : .mint }
}

struct Dot: View {
  let busy: Bool
  var body: some View {
    // A ring when idle, so the difference is not colour alone.
    Group { if busy { Circle().fill(Color.live) } else { Circle().strokeBorder(Color.soft, lineWidth: 1.5) } }.frame(width: 9, height: 9)
      .accessibilityLabel(busy ? "Working" : "Idle")
  }
}

struct LeftBar: View {
  let left: Double
  var body: some View {
    GeometryReader { g in
      ZStack(alignment: .leading) {
        Capsule().fill(.white.opacity(0.14))
        Capsule().fill(Color.left(left)).frame(width: g.size.width * max(0, min(1, left / 100)))
      }
    }.frame(height: 6).accessibilityHidden(true)
  }
}
