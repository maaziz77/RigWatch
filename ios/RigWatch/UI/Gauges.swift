import SwiftUI

/// A ring with the value in the middle, drawn in the part's vendor tint.
struct RingGauge: View {
    let value: Double? // 0–100
    let tint: Color
    var size: CGFloat = 116
    var lineWidth: CGFloat = 11
    var caption: String? = nil

    var body: some View {
        ZStack {
            Circle().stroke(Theme.surface3, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.001, min(1, (value ?? 0) / 100)))
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .opacity(value == nil ? 0 : 1)
            VStack(spacing: -2) {
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text(value.map { "\(Int($0.rounded()))" } ?? Fmt.dash)
                        .font(Theme.display(size * 0.36))
                        .monospacedDigit()
                    Text("%").font(Theme.display(size * 0.18)).foregroundStyle(Theme.muted)
                }
                if let caption {
                    Text(caption).font(Theme.body(10, 700)).tracking(1).foregroundStyle(Theme.muted)
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(caption ?? "") \(Fmt.percent(value))")
    }
}

/// A label over a big number, e.g. TEMP / 55°.
struct Stat: View {
    let label: String
    let value: String
    var tint: Color = Theme.text
    var size: CGFloat = 26
    var detail: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label.uppercased()).font(Theme.body(10, 700)).tracking(1).foregroundStyle(Theme.muted)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value).font(Theme.display(size)).foregroundStyle(tint).monospacedDigit().lineLimit(1)
                if let detail {
                    Text(detail).font(Theme.body(11, 700)).foregroundStyle(Theme.muted).lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A thin bar, e.g. VRAM or a volume's space. Turns orange near full.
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

/// One bar per thread. Drawn in a single Canvas: 16–32 bars every second without a view each.
struct CoreBars: View {
    let values: [Double?]
    let tint: Color

    var body: some View {
        Canvas { ctx, size in
            guard !values.isEmpty else { return }
            let gap: CGFloat = values.count > 24 ? 2 : 3
            let w = (size.width - gap * CGFloat(values.count - 1)) / CGFloat(values.count)
            for (i, v) in values.enumerated() {
                let x = CGFloat(i) * (w + gap)
                let track = CGRect(x: x, y: 0, width: w, height: size.height)
                ctx.fill(Path(roundedRect: track, cornerRadius: min(3, w / 2)), with: .color(Theme.surface3))
                let h = size.height * CGFloat(min(100, max(0, v ?? 0)) / 100)
                if h > 0 {
                    let bar = CGRect(x: x, y: size.height - h, width: w, height: h)
                    ctx.fill(Path(roundedRect: bar, cornerRadius: min(3, w / 2)), with: .color(tint))
                }
            }
        }
        .accessibilityLabel("Load per thread")
    }
}

struct VendorChip: View {
    let vendor: Vendor
    var body: some View {
        if !vendor.label.isEmpty {
            Text(vendor.label)
                .font(Theme.body(11, 800))
                .foregroundStyle(vendor.tint)
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(vendor.tint.opacity(0.14), in: Capsule())
        }
    }
}
