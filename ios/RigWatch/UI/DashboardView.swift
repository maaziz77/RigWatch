import SwiftUI

struct RootView: View {
    @Environment(PCStore.self) private var store
    @Environment(\.scenePhase) private var phase
    @State private var adding = false
    @State private var repairAddress = ""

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
        .onChange(of: phase, initial: true) { _, phase in
            // The Mac keeps watching while another app is in front; the iPad stops in the background.
            store.setActive(phase != .background)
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
struct DashboardView: View {
    let add: () -> Void
    let repair: (String) -> Void
    @Environment(PCStore.self) private var store

    var body: some View {
        VStack(spacing: 0) {
            topBar
            GeometryReader { geo in
                let pcs = store.connections
                let sideBySide = geo.size.width >= 900 || geo.size.width > geo.size.height
                let layout = sideBySide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                layout {
                    ForEach(Array(pcs.enumerated()), id: \.element.id) { i, c in
                        if i > 0 { divider(vertical: sideBySide) }
                        PCPanel(connection: c, number: i + 1, showNumber: pcs.count > 1,
                                onRepair: { repair(c.pc.baseURL) })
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

    private func divider(vertical: Bool) -> some View {
        Rectangle()
            .fill(Theme.stroke)
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}
