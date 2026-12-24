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
    struct Brand: Decodable { let midnight, cyan, ocean, blue, ice: String }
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
            line: "#D1D1D6", accent: "#0F5DB4", tint: "#DCF3F7", warn: "#944A13", warnbg: "#FFF2DF", violet: "#5B4FC7"),
        dark: Palette(bg: "#000000", surface: "#1C1C1E", lift: "#2C2C2E", ink: "#FFFFFF", muted: "#ADADB0",
            line: "#38383A", accent: "#14CFC4", tint: "#0F3A4E", warn: "#FFC586", warnbg: "#412E24", violet: "#A9A2FF"),
        brand: Brand(midnight: "#111D32", cyan: "#14CFC4", ocean: "#0A9CC8", blue: "#1267C5", ice: "#F1F6F8"), space: [4, 8, 12, 16, 20, 24, 32, 40],
        radius: Radius(control: 12, card: 20, hero: 24), touch: 44,
        sections: ["Today", "Journal", "Tasks", "Memory", "Settings"])
}

extension Color {
    /// sRGB hex such as "#1267C5". Invalid input yields clear, never a crash.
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
    static let blue = Color(hex: t.brand.blue)
    /// Briefing card, matching the web hero.
    static let tide = LinearGradient(
        colors: [Color(hex: "#05687A"), Color(hex: "#0A6AA2"), Color(hex: "#1257AD")],
        startPoint: .topLeading, endPoint: .bottomTrailing)
    /// Main buttons. Starts darker than brand ocean so white labels keep 4.5:1.
    static let action = LinearGradient(colors: [Color(hex: "#0B7DAB"), blue], startPoint: .leading, endPoint: .trailing)
    /// Speaker colors only help tell voices apart. The name is always shown.
    static let voices = [accent, violet, ink, muted]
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

/// Decorative only. The logo's wave along the bottom of the briefing card; never represents audio.
struct Waves: Shape {
    var phase = 0.0
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        for step in 0...48 {
            let x = Double(step) / 48
            p.addLine(to: CGPoint(x: r.minX + r.width * x, y: r.minY + r.height * (0.4 + 0.4 * sin(x * 1.7 * .pi + phase))))
        }
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}
/// Decorative background of the briefing card: brand gradient, two waves and the logo's bars.
struct Tide: View {
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Pal.tide
            HStack(spacing: 6) {
                ForEach(Array([22, 44, 74, 56, 36, 24, 38, 52, 20].enumerated()), id: \.offset) { bar in
                    Capsule().frame(width: 4, height: CGFloat(bar.element))
                }
            }.foregroundStyle(.white.opacity(0.14)).padding(.trailing, 22).padding(.bottom, 16)
            Waves(phase: 3.6).fill(.white.opacity(0.07)).frame(height: 84)
            Waves(phase: 2.2).fill(.white.opacity(0.07)).frame(height: 54)
        }.accessibilityHidden(true)
    }
}
/// Mark and name. Shown where a screen would otherwise only repeat its tab title.
struct Lockup: View {
    var body: some View {
        HStack(spacing: 6) {
            Image("PocketMark").resizable().scaledToFit().frame(width: 30, height: 30)
            (Text("OpenPocket").foregroundStyle(Pal.ink) + Text("Pro").foregroundStyle(Pal.accent))
                .font(.headline).lineLimit(1).minimumScaleFactor(0.7)
        }.accessibilityElement(children: .ignore).accessibilityLabel("OpenPocketPro").accessibilityAddTraits(.isHeader)
    }
}
struct BrandButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.padding(.horizontal, 14).padding(.vertical, 7).frame(minHeight: Pal.touch)
            .foregroundStyle(.white).background(Pal.action, in: Capsule()).contentShape(Capsule())
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.8 : 1)
    }
}
extension ButtonStyle where Self == BrandButton { static var brand: BrandButton { BrandButton() } }
/// Icon and text at their natural distance. Lists otherwise stretch every label into two columns.
struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon
            configuration.title
        }
    }
}
extension LabelStyle where Self == TightLabel { static var tight: TightLabel { TightLabel() } }
/// List action: plain readable text beside an accent icon.
struct RowLabel: View {
    let title: String
    let icon: String
    init(_ title: String, _ icon: String) {
        self.title = title
        self.icon = icon
    }
    var body: some View {
        Label { Text(title).foregroundStyle(Pal.ink) } icon: { Image(systemName: icon).foregroundStyle(Pal.accent) }
    }
}
/// Section heading in reading size and color.
struct Heading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.headline).foregroundStyle(Pal.ink).textCase(nil) }
}
extension Section where Parent == Heading, Content: View, Footer == EmptyView {
    init(heading: String, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { Heading(heading) })
    }
}
/// Filter pills with counts. Scrolls sideways when text is large.
struct Pills<Value: Hashable>: View {
    let options: [(value: Value, title: String, count: Int)]
    @Binding var selection: Value
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(options, id: \.value) { option in
                    let on = option.value == selection
                    Button { selection = option.value } label: {
                        HStack(spacing: 6) {
                            Text(option.title)
                            if option.count > 0 { Text(String(option.count)).monospacedDigit().opacity(0.7) }
                        }.font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(minHeight: Pal.touch)
                            .foregroundStyle(on ? Pal.surface : Pal.ink).background(on ? Pal.accent : Pal.surface, in: Capsule())
                    }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                }
            }.padding(.horizontal, 4)
        }.listRowBackground(Color.clear).listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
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
