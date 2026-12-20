import SwiftUI

/// Inside a PC's panel when there's nothing live to show: connecting, offline, or unpaired on the PC.
struct ProblemView: View {
    enum Kind { case connecting, offline, unpaired }
    let kind: Kind
    let connection: PCConnection
    var action: () -> Void = {}

    var body: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 20)
            ZStack {
                if kind == .connecting {
                    Radar(size: 150)
                } else {
                    SpinningDashedRing().frame(width: 128, height: 128)
                }
                Image(systemName: icon)
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(kind == .connecting ? Theme.bg : Theme.orange)
                    .frame(width: 72, height: 72)
                    .background(kind == .connecting ? Theme.text : Theme.surface2, in: Circle())
            }
            Text(title).font(Theme.display(34)).multilineTextAlignment(.center)
            Text(message)
                .font(Theme.body(14, 600))
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            if kind == .offline { checklist }
            switch kind {
            case .connecting:
                EmptyView()
            case .offline:
                Button("Try again") { connection.retryNow() }
                    .buttonStyle(PillButtonStyle())
                    .frame(maxWidth: 260)
                    .accessibilityIdentifier("tryAgain")
            case .unpaired:
                Button("Pair again", action: action)
                    .buttonStyle(PillButtonStyle())
                    .frame(maxWidth: 260)
            }
            Spacer(minLength: 20)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("problem-\(kind)")
    }

    private var icon: String {
        switch kind {
        case .connecting: "desktopcomputer"
        case .offline: "wifi.exclamationmark"
        case .unpaired: "link.badge.plus"
        }
    }

    private var title: String {
        switch kind {
        case .connecting: "Connecting to \(connection.pc.name)"
        case .offline: "Can't reach \(connection.pc.name)"
        case .unpaired: "\(connection.pc.name) forgot this device"
        }
    }

    private var message: String {
        switch kind {
        case .connecting: connection.pc.baseURL
        case .offline where connection.lastSeen != nil:
            "No stats for \(Fmt.duration(connection.quietFor)). Retrying by itself."
        case .offline: "Retrying by itself every few seconds."
        case .unpaired: "It was unpaired on the PC. Pair again to keep watching it."
        }
    }

    private var checklist: some View {
        let reason: String = if case let .offline(r) = connection.state { r } else { "" }
        return VStack(alignment: .leading, spacing: 10) {
            row(ok: true, "This device is online")
            row(ok: false, "\(connection.pc.name) isn't answering at \(connection.pc.baseURL) (\(reason))")
            row(ok: nil, "Is the PC on and awake, with Tailscale connected?")
            row(ok: nil, "Is the RigWatch Agent task running on it?")
        }
        .padding(18)
        .frame(maxWidth: 420, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.tileRadius, style: .continuous))
    }

    private func row(ok: Bool?, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: ok == true ? "checkmark.circle.fill" : ok == false ? "xmark.circle.fill" : "questionmark.circle")
                .foregroundStyle(ok == true ? Theme.lime : ok == false ? Theme.orange : Theme.muted)
            Text(text).font(Theme.body(13, 700)).foregroundStyle(ok == nil ? Theme.muted : Theme.text)
        }
    }
}

/// The design's slowly turning dashed orange ring.
struct SpinningDashedRing: View {
    @State private var turn = false
    var body: some View {
        Circle()
            .stroke(Theme.orange, style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [6, 9]))
            .rotationEffect(.degrees(turn ? 360 : 0))
            .animation(.linear(duration: 12).repeatForever(autoreverses: false), value: turn)
            .onAppear { turn = true }
    }
}

/// Lime rings growing out from the middle, as on the design's pairing screen.
struct Radar: View {
    var size: CGFloat = 220
    var body: some View {
        // 30 fps is plenty for slow rings and halves the work of a 60/120 Hz redraw.
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            Canvas { ctx, canvasSize in
                let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
                for i in 0..<3 {
                    let phase = (t / 2.4 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
                    let r = size * (0.14 + 0.35 * phase)
                    let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                    ctx.stroke(Path(ellipseIn: rect), with: .color(Theme.lime.opacity(0.7 * (1 - phase))), lineWidth: 2)
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
