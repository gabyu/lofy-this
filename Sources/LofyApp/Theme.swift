import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
                  blue: Double(hex & 255) / 255, opacity: 1)
    }
}

/// THE ONLY PLACE where the look lives (the layout is fixed, the look is a theme).
/// Change colours, fonts, cell shape or line widths here; views contain no hard-coded style values.
struct Theme {
    var name: String
    var bg: Color, text: Color, dim: Color, dimmer: Color, border: Color
    var accent: Color, accent2: Color, warn: Color
    var cellTodo: Color, cellDone: Color, cellHeavy: Color, cellNow: Color
    var uppercaseLabels: Bool
    var cellRadius: CGFloat
    var lineWidth: CGFloat
    var design: Font.Design
    var scrollWidth: CGFloat = 3        // custom scroll indicator
    var scrollThumb: Color

    func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: design)
    }
    func label(_ s: String) -> String { uppercaseLabels ? s.uppercased() : s }

    /// Amber lab: the current mockup direction (square cells, uppercase labels). System mono, no pixel font.
    static let lab = Theme(name: "lab", bg: Color(hex: 0x13100D), text: Color(hex: 0xE9DCC0), dim: Color(hex: 0xA39577),
                           dimmer: Color(hex: 0x6B5E48), border: Color(hex: 0x3A3226), accent: Color(hex: 0xFFB000),
                           accent2: Color(hex: 0x9C8CFF), warn: Color(hex: 0xFF6A3D), cellTodo: Color(hex: 0x2F281E),
                           cellDone: Color(hex: 0x8A6A1E), cellHeavy: Color(hex: 0xFFB000), cellNow: .white,
                           uppercaseLabels: true, cellRadius: 0, lineWidth: 1.4, design: .monospaced, scrollThumb: Color(hex: 0x6B5E48))
    /// Clean: cool dark, lowercase labels, slightly rounded cells, no pixel feel.
    static let clean = Theme(name: "clean", bg: Color(hex: 0x0F1114), text: Color(hex: 0xE6E8EB), dim: Color(hex: 0x8A919A),
                             dimmer: Color(hex: 0x5A616B), border: Color(hex: 0x242830), accent: Color(hex: 0x4FD1C5),
                             accent2: Color(hex: 0x8AA4FF), warn: Color(hex: 0xFF8A65), cellTodo: Color(hex: 0x1B1F25),
                             cellDone: Color(hex: 0x2D6F68), cellHeavy: Color(hex: 0x4FD1C5), cellNow: .white,
                             uppercaseLabels: false, cellRadius: 2, lineWidth: 1.5, design: .default, scrollThumb: Color(hex: 0x3B424D))
    /// Paper: light variant.
    static let paper = Theme(name: "paper", bg: Color(hex: 0xF4F2EE), text: Color(hex: 0x1D1B18), dim: Color(hex: 0x6F6A62),
                             dimmer: Color(hex: 0xA19B90), border: Color(hex: 0xD9D4CA), accent: Color(hex: 0xD9480F),
                             accent2: Color(hex: 0x3B5BDB), warn: Color(hex: 0xC92A2A), cellTodo: Color(hex: 0xE6E2D9),
                             cellDone: Color(hex: 0xE8A27C), cellHeavy: Color(hex: 0xD9480F), cellNow: Color(hex: 0x1D1B18),
                             uppercaseLabels: false, cellRadius: 2, lineWidth: 1.5, design: .rounded, scrollThumb: Color(hex: 0xB8B1A4))
}

final class ThemeStore: ObservableObject {
    let all: [Theme] = [.lab, .clean, .paper]
    @Published var index = 0
    var theme: Theme { all[index] }
    func next() { index = (index + 1) % all.count }
}
