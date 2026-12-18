import SwiftUI

struct RootView: View {
    @Environment(PCStore.self) private var store
    @Environment(\.scenePhase) private var phase
    @State private var adding = false
    @State private var repairAddress = ""
    @State private var autoPairings: [Pairing] = []

    var body: some View {
        Group {
            if store.connections.isEmpty {
                WelcomeView { open() }
            } else {
                DashboardView(add: { open() }, repair: { open($0) })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg.ignoresSafeArea())
        .foregroundStyle(Theme.text)
        .tint(Theme.lime)
        .sheet(isPresented: $adding) {
            AddPCView(prefill: repairAddress)
                .presentationBackground(Theme.bg)
                .presentationCornerRadius(Theme.sheetRadius)
        }
        .overlay(alignment: .bottom) {
            if !autoPairings.isEmpty {
                VStack(spacing: 10) {
                    ForEach(autoPairings, id: \.self) { pairing in
                        AutoPairRow(pairing: pairing)
                            .task(id: pairing.step) {
                                // A paired banner fades away; failures stay until the next launch.
                                guard case .paired = pairing.step else { return }
                                try? await Task.sleep(for: .seconds(4))
                                withAnimation(Theme.settle) { autoPairings.removeAll { $0 === pairing } }
                            }
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(20)
                .frame(maxWidth: 560)
            }
        }
        .onChange(of: phase, initial: true) { _, phase in
            // The Mac keeps watching while another app is in front; the iPad stops in the background.
            store.setActive(phase != .background)
            #if os(iOS)
            // A monitor is for glancing at: keep the iPad screen on while RigWatch is in front.
            // iPadOS restores its normal sleep as soon as the app leaves the screen.
            UIApplication.shared.isIdleTimerDisabled = phase == .active
            #endif
        }
        .onAppear(perform: startAutoPairing)
    }

    /// Launch argument `-pairWith ADDRESS[,ADDRESS]` pairs with those PCs straight away (each PC still has to allow it).
    /// Handy when the device is driven from a Mac, e.g. `xcrun devicectl device process launch … -pairWith 100.x.y.z`.
    private func startAutoPairing() {
        let args = ProcessInfo.processInfo.arguments
        guard autoPairings.isEmpty, let i = args.firstIndex(of: "-pairWith"), i + 1 < args.count else { return }
        for address in args[i + 1].split(separator: ",").prefix(PCStore.maxPCs) {
            let pairing = Pairing()
            pairing.start(address: String(address), store: store)
            autoPairings.append(pairing)
        }
    }

    private func open(_ address: String = "") {
        repairAddress = address
        adding = true
    }
}

struct WelcomeView: View {
    let add: () -> Void

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            ZStack {
                Radar(size: 260)
                Circle().fill(Theme.text).frame(width: 78, height: 78)
                Text("R").font(Theme.display(54)).foregroundStyle(Theme.bg).offset(y: 3)
            }
            Text("RigWatch").font(Theme.display(64))
            Text("Watch up to two PCs live, side by side: CPU, GPU, temperatures, memory, storage and network.")
                .font(Theme.body(16, 600))
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            Button("Add a PC", action: add)
                .buttonStyle(PillButtonStyle())
                .frame(maxWidth: 300)
                .padding(.top, 8)
                .accessibilityIdentifier("addPCButton")
            Text("Needs the RigWatch agent on the PC, and Tailscale on both.")
                .font(Theme.body(12, 600))
                .foregroundStyle(Theme.muted)
            Spacer()
        }
        .padding(32)
    }
}

/// One PC full width, or two side by side (stacked when the window is tall and narrow), each clearly labelled.
/// With two PCs either can be shown alone, full screen, with a graph per part instead of tiles.
struct DashboardView: View {
    let add: () -> Void
    let repair: (String) -> Void
    @Environment(PCStore.self) private var store

    var body: some View {
        VStack(spacing: 0) {
            topBar
            GeometryReader { geo in
                let pcs = store.visible
                // Wide windows (landscape, the Mac) put the PCs side by side; tall ones stack them.
                let sideBySide = geo.size.width > geo.size.height
                let layout = sideBySide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                layout {
                    ForEach(Array(pcs.enumerated()), id: \.element.id) { i, c in
                        if i > 0 { divider(vertical: sideBySide) }
                        PCPanel(connection: c, number: number(of: c), showNumber: store.connections.count > 1,
                                fullScreen: pcs.count == 1, onRepair: { repair(c.pc.baseURL) })
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .transition(.opacity.combined(with: .scale(scale: 0.98)))
                    }
                }
                .animation(Theme.pop, value: pcs.map(\.id))
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Circle().fill(Theme.lime).frame(width: 8, height: 8)
                Text("RIGWATCH").font(Theme.display(22)).tracking(1.5)
            }
            Spacer()
            if store.connections.count > 1 {
                ViewSwitcher()
            }
            if store.canAdd {
                Button(action: add) {
                    Label("Add PC", systemImage: "plus")
                        .font(Theme.body(14, 800))
                        .padding(.horizontal, 16)
                        .frame(height: 36)
                        .background(Theme.surface2, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("addPCButton")
            } else {
                Text("2 of 2 PCs").font(Theme.body(12, 700)).foregroundStyle(Theme.muted)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private func number(of c: PCConnection) -> Int {
        (store.connections.firstIndex { $0.id == c.id } ?? 0) + 1
    }

    private func divider(vertical: Bool) -> some View {
        Rectangle()
            .fill(Theme.stroke)
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

/// "1 · THE-RIG | 2 · AMD-PC | Both": pick one PC to fill the screen, or show both.
private struct ViewSwitcher: View {
    @Environment(PCStore.self) private var store

    enum Choice: Hashable { case both, only(UUID) }

    var body: some View {
        let options = store.connections.map { Choice.only($0.id) } + [.both]
        let selection = Binding<Choice>(
            get: { store.visible.count == 1 ? .only(store.visible[0].id) : .both },
            set: { choice in
                withAnimation(Theme.settle) {
                    if case let .only(id) = choice {
                        store.focus(store.connections.first { $0.id == id })
                    } else {
                        store.focus(nil)
                    }
                }
            })
        PillPicker(options: options, selection: selection, label: label, compact: true)
            .accessibilityIdentifier("viewSwitcher")
    }

    private func label(_ choice: Choice) -> String {
        guard case let .only(id) = choice, let i = store.connections.firstIndex(where: { $0.id == id }) else {
            return "Both"
        }
        let name = store.connections[i].pc.name
        return "\(i + 1) · \(name.count > 14 ? String(name.prefix(13)) + "…" : name)"
    }
}

/// One pairing started from the launch arguments: its code while the PC decides, then the result.
private struct AutoPairRow: View {
    let pairing: Pairing

    var body: some View {
        HStack(spacing: 14) {
            switch pairing.step {
            case .enterAddress, .checking:
                ProgressView().tint(Theme.lime)
                Text("Looking for the PC…").font(Theme.body(14, 700))
            case let .waiting(code, pcName, _):
                ProgressView().tint(Theme.lime)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Allow this iPad on \(pcName) with code").font(Theme.body(13, 700)).foregroundStyle(Theme.muted)
                    Text("\(code.prefix(3)) \(code.suffix(3))").font(Theme.display(34)).tracking(4)
                }
            case let .paired(pcName):
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.lime)
                Text("Paired with \(pcName)").font(Theme.body(14, 800))
            case let .failed(message):
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.orange)
                Text(message).font(Theme.body(13, 700)).foregroundStyle(Theme.orange)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.tileRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.tileRadius, style: .continuous).strokeBorder(Theme.stroke))
        .animation(Theme.pop, value: pairing.step)
    }
}
