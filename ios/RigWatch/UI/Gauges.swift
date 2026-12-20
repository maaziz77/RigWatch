import SwiftUI

/// How close a value is to its limit: 0 is comfortable, 1 is the top. Colours shift towards red by this much.
enum Heat {
    static func load(_ percent: Double?) -> Double { ramp(percent, from: 50, to: 95) }
    static func cpuTemp(_ celsius: Double?) -> Double { ramp(celsius, from: 50, to: 90) }
    static func gpuTemp(_ celsius: Double?) -> Double { ramp(celsius, from: 50, to: 85) }

    private static func ramp(_ v: Double?, from: Double, to: Double) -> Double {
        guard let v else { return 0 }
        return min(1, max(0, (v - from) / (to - from)))
    }
}

/// A ring that fills with the value, which is written inside it.
struct Ring: View {
    let fraction: Double? // 0–1
    let value: String
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let line = max(5, side * 0.09)
            ZStack {
                Circle().stroke(Theme.surface3, lineWidth: line)
                Circle()
                    .trim(from: 0, to: min(1, max(0, fraction ?? 0)))
                    .stroke(color, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(value)
                    .font(Theme.display(side * 0.36))
                    .foregroundStyle(color)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.horizontal, line * 1.5)
                    .offset(y: side * 0.02) // Bebas sits a little high
            }
            .padding(line / 2)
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
