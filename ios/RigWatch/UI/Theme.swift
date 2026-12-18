import CoreText
import SwiftUI

/// Colours, fonts and shapes from the AIOMonitor design (mobile-design/README.md), plus soft vendor tints.
enum Theme {
    static let bg = Color(hex: 0x0B0B0C)
    static let surface = Color(hex: 0x161618)
    static let surface2 = Color(hex: 0x232326)
    static let surface3 = Color(hex: 0x2E2E33)
    static let stroke = Color(hex: 0x2C2C30)
    static let text = Color.white
    static let muted = Color(hex: 0x8B8B92)
    /// Primary accent: actions, selection, progress. Text on lime is `bg`.
    static let lime = Color(hex: 0xC6F36B)
    /// Problems and warnings only.
    static let orange = Color(hex: 0xFF9B2F)

    static let cardRadius: CGFloat = 28
    static let tileRadius: CGFloat = 22
    static let sheetRadius: CGFloat = 36

    static let pop = Animation.spring(response: 0.45, dampingFraction: 0.68)
    static let settle = Animation.easeOut(duration: 0.35)

    // MARK: Fonts

    /// Bebas Neue: display text and numbers.
    static func display(_ size: CGFloat) -> Font { .custom("BebasNeue-Regular", size: size) }

    /// Manrope at a weight from 200 to 800 (the design uses 600–800). Fonts are cached: views ask every second.
    static func body(_ size: CGFloat, _ weight: CGFloat = 600) -> Font {
        let key = FontKey(size: size, weight: weight)
        if let font = fontCache[key] { return font }
        let wght: UInt32 = 0x7767_6874 // 'wght'
        let attributes: [CFString: Any] = [
            kCTFontNameAttribute: "Manrope-ExtraLight" as CFString,
            kCTFontVariationAttribute: [wght: weight] as CFDictionary,
        ]
        let descriptor = CTFontDescriptorCreateWithAttributes(attributes as CFDictionary)
        let font = Font(CTFontCreateWithFontDescriptor(descriptor, size, nil))
        fontCache[key] = font
        return font
    }

    private struct FontKey: Hashable { let size: CGFloat; let weight: CGFloat }
    nonisolated(unsafe) private static var fontCache: [FontKey: Font] = [:]

    /// Registers the bundled fonts for this process. Call once at launch.
    static func registerFonts() {
        for name in ["BebasNeue-Regular", "Manrope-Variable"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "ttf") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }
}

/// Soft tints per hardware vendor, used for that part's numbers, rings and graphs. Lime stays the app's accent.
enum Vendor: String {
    case nvidia, amd, intel, apple, other

    var tint: Color {
        switch self {
        case .nvidia: Color(hex: 0x9DE7A6) // baby green
        case .amd: Color(hex: 0xFF9AA2) // baby red
        case .intel: Color(hex: 0x9CCBFF) // baby blue
        case .apple: Color(hex: 0xD9D9DE)
        case .other: Theme.lime
        }
    }

    var label: String {
        switch self {
        case .nvidia: "NVIDIA"
        case .amd: "AMD"
        case .intel: "Intel"
        case .apple: "Apple"
        case .other: ""
        }
    }

    static func of(cpuModel: String) -> Vendor {
        let m = cpuModel.lowercased()
        if m.contains("intel") { return .intel }
        if m.contains("amd") || m.contains("ryzen") || m.contains("threadripper") || m.contains("epyc") { return .amd }
        if m.contains("apple") { return .apple }
        return .other
    }

    static func of(gpuVendor: String, name: String = "") -> Vendor {
        switch gpuVendor.lowercased() {
        case "nvidia": return .nvidia
        case "amd": return .amd
        case "intel": return .intel
        default:
            let n = name.lowercased()
            if n.contains("nvidia") || n.contains("geforce") || n.contains("rtx") { return .nvidia }
            if n.contains("radeon") || n.contains("amd") { return .amd }
            if n.contains("intel") || n.contains("arc") { return .intel }
            return .other
        }
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

// MARK: - Shared pieces

struct Card<Content: View>: View {
    var padding: CGFloat = 20
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.stroke))
    }
}

struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(Theme.body(11, 700))
            .tracking(1.2)
            .foregroundStyle(Theme.muted)
    }
}

struct PillButtonStyle: ButtonStyle {
    var prominent = true
    var height: CGFloat = 52

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.body(16, 800))
            .foregroundStyle(prominent ? Theme.bg : Theme.text)
            .padding(.horizontal, 22)
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .background(prominent ? Theme.lime : Theme.surface2, in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Theme.pop, value: configuration.isPressed)
    }
}

/// Segmented control drawn as pills with a sliding lime selection, as in the design.
struct PillPicker<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String
    var compact = false
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                Button {
                    withAnimation(Theme.pop) { selection = option }
                } label: {
                    Text(label(option))
                        .font(Theme.body(compact ? 12 : 13, 800))
                        .foregroundStyle(selected ? Theme.bg : Theme.muted)
                        .padding(.horizontal, compact ? 10 : 14)
                        .frame(height: compact ? 28 : 34)
                        .background {
                            if selected {
                                Capsule().fill(Theme.lime).matchedGeometryEffect(id: "sel", in: ns)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Theme.surface2, in: Capsule())
    }
}
