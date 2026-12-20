import SwiftUI

#if canImport(UIKit)
    import UIKit
#else
    import AppKit
#endif

/// Mirrors lab/static/tokens.json (docs/DESIGN_SYSTEM.md). The bundled copy is checked
/// against the server's copy by ios/Tests, so a palette change cannot drift unnoticed.
struct Tokens: Decodable {
    struct Palette: Decodable {
        let bg, surface, lift, ink, muted, line, accent, tint, warn, warnbg, violet: String
    }
    struct Brand: Decodable { let midnight, mint: String }
    struct Radius: Decodable { let control, card, hero: Double }
    let version: Int
    let light, dark: Palette
    let brand: Brand
    let space: [Double]
    let radius: Radius
    let touch: Double
    let sections: [String]

    static let shared: Tokens = {
        guard let url = Bundle.main.url(forResource: "tokens", withExtension: "json"),
            let data = try? Data(contentsOf: url),
            let value = try? JSONDecoder().decode(Tokens.self, from: data)
        else { return fallback }
        return value
    }()
    // Only used if the bundled resource is missing. Neutral system-like values, never brand colors.
    static let fallback = Tokens(
        version: 0,
        light: Palette(bg: "#F2F2F7", surface: "#FFFFFF", lift: "#E5E5EA", ink: "#000000", muted: "#555555",
            line: "#D1D1D6", accent: "#006C60", tint: "#DCF6EF", warn: "#944A13", warnbg: "#FFF2DF", violet: "#6453AD"),
        dark: Palette(bg: "#000000", surface: "#1C1C1E", lift: "#2C2C2E", ink: "#FFFFFF", muted: "#ADADB0",
            line: "#38383A", accent: "#65E6C9", tint: "#133C40", warn: "#FFC586", warnbg: "#412E24", violet: "#BBB0FF"),
        brand: Brand(midnight: "#101C32", mint: "#65E6C9"), space: [4, 8, 12, 16, 20, 24, 32, 40],
        radius: Radius(control: 12, card: 20, hero: 24), touch: 44,
        sections: ["Today", "Journal", "Tasks", "Memory", "Settings"])
}

extension Color {
    /// sRGB hex such as "#006C60". Invalid input yields clear, never a crash.
    init(hex: String) {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else {
            self = .clear
            return
        }
        self.init(
            .sRGB, red: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255,
            blue: Double(value & 255) / 255, opacity: 1)
    }
    init(light: String, dark: String) {
        let (l, d) = (Color(hex: light), Color(hex: dark))
        #if canImport(UIKit)
            self.init(UIColor { $0.userInterfaceStyle == .dark ? UIColor(d) : UIColor(l) })
        #else
            self.init(
                NSColor(name: nil) {
                    $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(d) : NSColor(l)
                })
        #endif
    }
}

/// Adaptive palette. Names match the design system's roles.
enum Pal {
    private static let t = Tokens.shared
    static let bg = Color(light: t.light.bg, dark: t.dark.bg)
    static let surface = Color(light: t.light.surface, dark: t.dark.surface)
    static let lift = Color(light: t.light.lift, dark: t.dark.lift)
    static let ink = Color(light: t.light.ink, dark: t.dark.ink)
    static let muted = Color(light: t.light.muted, dark: t.dark.muted)
    static let line = Color(light: t.light.line, dark: t.dark.line)
    static let accent = Color(light: t.light.accent, dark: t.dark.accent)
    static let tint = Color(light: t.light.tint, dark: t.dark.tint)
    static let warn = Color(light: t.light.warn, dark: t.dark.warn)
    static let warnbg = Color(light: t.light.warnbg, dark: t.dark.warnbg)
    static let violet = Color(light: t.light.violet, dark: t.dark.violet)
    static let midnight = Color(hex: t.brand.midnight)
    static let mint = Color(hex: t.brand.mint)
    static let control = CGFloat(t.radius.control)
    static let card = CGFloat(t.radius.card)
    static let hero = CGFloat(t.radius.hero)
    static let touch = CGFloat(t.touch)
}

enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var scheme: ColorScheme? { self == .system ? nil : self == .light ? .light : .dark }
}

struct Surface: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(16).background(Pal.surface, in: RoundedRectangle(cornerRadius: Pal.card))
            .overlay(RoundedRectangle(cornerRadius: Pal.card).stroke(Pal.line))
    }
}
struct Screen: ViewModifier {
    func body(content: Content) -> some View {
        content.scrollContentBackground(.hidden).background(Pal.bg).tint(Pal.accent)
    }
}
extension View {
    /// Grouped card on the window background.
    func card() -> some View { modifier(Surface()) }
    /// Window background, native list behavior.
    func screen() -> some View { modifier(Screen()) }
    func row() -> some View { listRowBackground(Pal.surface).listRowSeparatorTint(Pal.line) }
}

/// Decorative only. Three waveform strokes on the briefing card; never represents audio.
struct Waves: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        for (i, h) in [0.35, 0.8, 0.5].enumerated() {
            let x = r.minX + r.width * (0.2 + 0.3 * Double(i))
            p.move(to: CGPoint(x: x, y: r.midY - r.height * h / 2))
            p.addLine(to: CGPoint(x: x, y: r.midY + r.height * h / 2))
        }
        return p
    }
}
struct Badge: View {
    let text: String
    var warn = false
    var body: some View {
        Text(text).font(.caption.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 3)
            .foregroundStyle(warn ? Pal.warn : Pal.accent)
            .background(warn ? Pal.warnbg : Pal.tint, in: Capsule())
    }
}

// Platform-neutral wrappers so the same sources type-check on macOS for the command-line suite.
extension View {
    @ViewBuilder func inlineTitle() -> some View {
        #if os(iOS)
            navigationBarTitleDisplayMode(.inline)
        #else
            self
        #endif
    }
}
extension ToolbarItemPlacement {
    static var leading: ToolbarItemPlacement {
        #if os(iOS)
            .topBarLeading
        #else
            .navigation
        #endif
    }
    static var trailing: ToolbarItemPlacement {
        #if os(iOS)
            .topBarTrailing
        #else
            .primaryAction
        #endif
    }
}
