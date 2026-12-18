import SwiftUI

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
