import SwiftUI
import AppKit
import CoreText

// MARK: - Shadow design tokens (from the Figma "Shadow tokens" collection, light + dark)

extension Color {
    /// A colour that switches between the Figma Light and Dark values automatically.
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: 1)
    }
}

enum Theme {
    static let bg = Color(light: 0xFFFFFF, dark: 0x0D1015)
    static let canvas = Color(light: 0xF7F8FA, dark: 0x141922)
    static let card = Color(light: 0xFFFFFF, dark: 0x181D26)
    static let soft = Color(light: 0xF4F5F7, dark: 0x12161D)
    static let soft2 = Color(light: 0xE9EBEF, dark: 0x1E242E)
    static let ink = Color(light: 0x111827, dark: 0xF3F4F6)
    static let gray = Color(light: 0x6B7280, dark: 0xA1A8B3)
    /// Quiet text. Meets 4.5:1 on cards in both modes (was 2.5:1 light / 3.5:1 dark).
    static let muted = Color(light: 0x6E7581, dark: 0x8A919D)
    static let line = Color(light: 0xE5E7EB, dark: 0x262C36)
    static let line2 = Color(light: 0xD1D5DB, dark: 0x363E4A)
    static let accent = Color(light: 0x22C55E, dark: 0x22C55E)
    static let accentSoft = Color(light: 0xF0FDF4, dark: 0x11291C)
    static let accentText = Color(light: 0x15803D, dark: 0x4ADE80)
    static let red = Color(light: 0xEF4444, dark: 0xF87171)
    static let redSoft = Color(light: 0xFEF2F2, dark: 0x2A1517)
    static let redText = Color(light: 0xDC2626, dark: 0xF87171)
    static let amber = Color(light: 0xC2410C, dark: 0xFDBA74)
    static let amberSoft = Color(light: 0xFFF7ED, dark: 0x2A1B10)
    static let orange = Color(light: 0xF97316, dark: 0xFB923C)
    static let blue = Color(light: 0x2563EB, dark: 0x60A5FA)
    static let blueSoft = Color(light: 0xEFF6FF, dark: 0x14223A)
    static let inv = Color(light: 0x111827, dark: 0x222A36)
    static let invFg = Color(light: 0xFFFFFF, dark: 0xFFFFFF)
    static let purple = Color(light: 0x7C3AED, dark: 0xA78BFA)

    // Older names used across the app
    static let warning = amber
    static let danger = redText

    enum Radius {
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 18
        static let xl: CGFloat = 24
    }
}

// MARK: - Typography (Figma text styles "Shadow/…")

enum FontLoader {
    static func registerBundledFonts() {
        var urls = Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? []
        urls += Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts") ?? []
        for url in urls {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}

extension Font {
    private static func instrument(_ weight: String, _ size: CGFloat) -> Font {
        Font.custom("InstrumentSans-\(weight)", size: size)
    }

    static let sHero = instrument("Medium", 34)
    /// Page title (22/28).
    static let sDisplay = instrument("SemiBold", 22)
    static let sTitleL = instrument("Medium", 19)
    static let sTitleM = instrument("Medium", 15)
    static let sBody = instrument("Regular", 14)
    static let sBodyStrong = instrument("Medium", 14)
    static let sBodyS = instrument("Regular", 13)
    static let sBodySStrong = instrument("Medium", 13)
    static let sCaption = instrument("Regular", 12)
    static let sCaptionStrong = instrument("Medium", 12)
    static let sMicro = instrument("Medium", 11)
    /// Section labels, shown uppercase (11/14).
    static let sLabel = instrument("SemiBold", 11)
    static let sBrand = instrument("SemiBold", 22)
    static let sMono = Font.custom("JetBrainsMono-Regular", size: 11.5)
}

extension View {
    /// Figma letter-spacing for Display / Title styles.
    func tightTracking(_ size: CGFloat, percent: CGFloat) -> some View {
        tracking(size * percent / 100)
    }
}

// MARK: - Buttons (Figma "Button" Primary / Secondary / Ghost, MD and SM)

struct ShadowButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, ghost, accent, danger }
    var kind: Kind = .primary
    var small = false
    @Environment(\.isEnabled) private var isEnabled

    init(kind: Kind = .primary, small: Bool = false) {
        self.kind = kind
        self.small = small
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(small ? .sBodySStrong : .sBodyStrong)
            .lineLimit(1)
            .padding(.leading, small ? 10 : 14)
            .padding(.trailing, small ? 12 : 16)
            .frame(height: small ? 30 : 38)
            .foregroundStyle(foreground)
            .background(
                RoundedRectangle(cornerRadius: small ? 10 : 12, style: .continuous)
                    .fill(background.opacity(configuration.isPressed ? 0.85 : 1))
            )
            .overlay(
                RoundedRectangle(cornerRadius: small ? 10 : 12, style: .continuous)
                    .stroke(kind == .secondary ? Theme.line : .clear, lineWidth: 1)
            )
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Rectangle())
    }

    private var foreground: Color {
        switch kind {
        case .primary: return Theme.bg
        case .accent, .danger: return .white
        case .secondary, .ghost: return Theme.ink
        }
    }

    private var background: Color {
        switch kind {
        case .primary: return Theme.ink
        case .accent: return Theme.accentText
        case .danger: return Theme.redText
        case .secondary: return Theme.card
        case .ghost: return .clear
        }
    }
}

extension ButtonStyle where Self == ShadowButtonStyle {
    static var shadowPrimary: ShadowButtonStyle { ShadowButtonStyle(kind: .primary) }
    static var shadowSecondary: ShadowButtonStyle { ShadowButtonStyle(kind: .secondary) }
    static var shadowGhost: ShadowButtonStyle { ShadowButtonStyle(kind: .ghost) }
    static var shadowPrimarySmall: ShadowButtonStyle { ShadowButtonStyle(kind: .primary, small: true) }
    static var shadowSecondarySmall: ShadowButtonStyle { ShadowButtonStyle(kind: .secondary, small: true) }
    static var shadowGhostSmall: ShadowButtonStyle { ShadowButtonStyle(kind: .ghost, small: true) }
}

/// Square icon button (Figma "Icon button", 38×38).
struct IconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .regular))
            .foregroundStyle(Theme.ink)
            .frame(width: 38, height: 38)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

// MARK: - Text fields

struct ShadowFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .textFieldStyle(.plain)
            .font(.sBody)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.bg))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }
}

extension TextFieldStyle where Self == ShadowFieldStyle {
    static var shadow: ShadowFieldStyle { ShadowFieldStyle() }
}

/// Multi-line editor box in the Shadow style.
struct EditorBox: ViewModifier {
    var minHeight: CGFloat
    func body(content: Content) -> some View {
        content
            .font(.sBody)
            .scrollContentBackground(.hidden)
            .padding(10)
            .frame(minHeight: minHeight)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.bg))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }
}

extension View {
    func editorBox(minHeight: CGFloat = 90) -> some View { modifier(EditorBox(minHeight: minHeight)) }
}

// MARK: - Pill tabs (Figma "View tab")

struct PillTabs<T: Hashable>: View {
    var options: [T]
    @Binding var selection: T
    var title: (T) -> String
    var count: ((T) -> Int?)? = nil

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.self) { option in
                let on = option == selection
                Button {
                    selection = option
                } label: {
                    HStack(spacing: 6) {
                        Text(title(option))
                            .font(on ? .sBodySStrong : .sBodyS)
                            .foregroundStyle(on ? Theme.ink : Theme.gray)
                        if let c = count?(option) {
                            Text("\(c)").font(.sCaption).foregroundStyle(Theme.muted)
                        }
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(Capsule().fill(on ? Theme.card : .clear))
                    .overlay(Capsule().stroke(on ? Theme.line : .clear, lineWidth: 1))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Small pieces

/// Count badge used in the sidebar (Figma "Count").
struct CountBadge: View {
    var value: Int
    var alert = false

    var body: some View {
        Text("\(value)")
            .font(.custom("InstrumentSans-Regular", size: 11.5))
            .foregroundStyle(alert ? Theme.amber : Theme.gray)
            .padding(.horizontal, 7)
            .frame(minHeight: 18)
            .background(Capsule().fill(alert ? Theme.amberSoft : Theme.soft2))
    }
}

/// Keyboard hint (Figma "Kbd").
struct Kbd: View {
    var text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 5)
            .frame(height: 20)
            .background(RoundedRectangle(cornerRadius: 5).fill(Theme.soft))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Theme.line, lineWidth: 1))
    }
}

/// Tag with a coloured dot (Figma "Label").
struct DotLabel: View {
    var text: String
    var color: Color = Theme.accent

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.sCaption).foregroundStyle(Theme.ink).lineLimit(1)
        }
        .padding(.leading, 8).padding(.trailing, 9)
        .frame(height: 24)
        .background(Capsule().fill(Theme.card))
        .overlay(Capsule().stroke(Theme.line, lineWidth: 1))
    }
}

/// Stable colour for a project name (like the coloured dots in the Figma sidebar).
func projectColor(_ name: String) -> Color {
    let palette: [Color] = [Theme.accent, Theme.blue, Color(light: 0xEC4899, dark: 0xF472B6),
                            Theme.orange, Theme.purple, Color(light: 0x0D9488, dark: 0x2DD4BF),
                            Color(light: 0xCA8A04, dark: 0xFACC15)]
    let sum = name.unicodeScalars.reduce(0) { $0 + Int($1.value) }
    return palette[sum % palette.count]
}
