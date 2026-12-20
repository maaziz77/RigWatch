import SwiftUI

/// How close a value is to its limit: 0 is comfortable, 1 is the top. Colours shift towards red by this much.
/// The curve eases in and out, so no single degree or percent visibly flips a tile's colour.
enum Heat {
    static func load(_ percent: Double?) -> Double { ramp(percent, from: 40, to: 100) }
    static func cpuTemp(_ celsius: Double?) -> Double { ramp(celsius, from: 45, to: 95) }
    static func gpuTemp(_ celsius: Double?) -> Double { ramp(celsius, from: 45, to: 85) }

    private static func ramp(_ v: Double?, from: Double, to: Double) -> Double {
        guard let v else { return 0 }
        let x = min(1, max(0, (v - from) / (to - from)))
        return x * x * (3 - 2 * x)
    }
}

/// A ring that fills with the value, which is written inside it. Colour and fill glide; the digits switch at once.
struct Ring: View {
    let fraction: Double? // 0–1
    let value: String
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let line = max(5, side * 0.09)
            ZStack {
                Circle().inset(by: line / 2).stroke(Theme.surface3, lineWidth: line)
                GlideArc(fraction: fraction, color: color, lineWidth: line)
                GlideColor(color: color).mask {
                    Text(value)
                        .font(Theme.display(side * 0.36))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.horizontal, line * 2)
                        .offset(y: side * 0.02) // Bebas sits a little high
                }
            }
            .frame(width: side, height: side)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// A thin bar, e.g. load in a tile or a volume's space. Turns orange from `warnAt` (0–1).
struct Bar: View {
    let fraction: Double? // 0–1
    let tint: Color
    var height: CGFloat = 8
    var warnAt: Double = 0.9

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.surface3)
                Capsule()
                    .fill((fraction ?? 0) >= warnAt ? Theme.orange : tint)
                    .frame(width: max(height, geo.size.width * min(1, max(0, fraction ?? 0))))
                    .opacity(fraction == nil ? 0 : 1)
            }
        }
        .frame(height: height)
    }
}
