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
    var lineWidth: CGFloat
    var scrollWidth: CGFloat = 3        // custom scroll indicator
    var scrollThumb: Color

    func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)   // one typeface for all themes
    }
    func label(_ s: String) -> String { uppercaseLabels ? s.uppercased() : s }

    static let dark = Theme(name: "dark", bg: Color(hex: 0x13100D), text: Color(hex: 0xE9DCC0), dim: Color(hex: 0xA39577),
                            dimmer: Color(hex: 0x6B5E48), border: Color(hex: 0x3A3226), accent: Color(hex: 0xFFB000),
                            accent2: Color(hex: 0x9C8CFF), warn: Color(hex: 0xFF6A3D), cellTodo: Color(hex: 0x2F281E),
                            cellDone: Color(hex: 0x8A6A1E), cellHeavy: Color(hex: 0xFFB000), cellNow: .white,
                            uppercaseLabels: true, lineWidth: 1.4, scrollThumb: Color(hex: 0x6B5E48))
    /// Light: neutral near-white, neutral greys, no beige and no blue or violet text.
    static let light = Theme(name: "light", bg: Color(hex: 0xFAFAFA), text: Color(hex: 0x1C1C1E), dim: Color(hex: 0x66666B),
                             dimmer: Color(hex: 0x98989E), border: Color(hex: 0xDCDCE0), accent: Color(hex: 0xD9480F),
                             accent2: Color(hex: 0x48484D), warn: Color(hex: 0xC92A2A), cellTodo: Color(hex: 0xEAEAEC),
                             cellDone: Color(hex: 0xE8A27C), cellHeavy: Color(hex: 0xD9480F), cellNow: Color(hex: 0x1C1C1E),
                             uppercaseLabels: true, lineWidth: 1.5, scrollThumb: Color(hex: 0xB8B8BE))
}

final class ThemeStore: ObservableObject {
    let all: [Theme] = [.dark, .light]
    /// The choice is remembered between launches.
    @Published var index = min(1, max(0, UserDefaults.standard.integer(forKey: "theme")))
    var theme: Theme { all[index] }
    func next() { index = (index + 1) % all.count; UserDefaults.standard.set(index, forKey: "theme") }
}
