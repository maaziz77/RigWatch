import SwiftUI

/// Add a PC: type its address, then allow this device on the PC with the code shown here.
struct AddPCView: View {
    var prefill: String = ""
    @Environment(PCStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var pairing = Pairing()
    @State private var address = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer()
                Button("Cancel") {
                    pairing.cancel()
                    dismiss()
                }
                .font(Theme.body(15, 700))
                .foregroundStyle(Theme.muted)
                .buttonStyle(.plain)
                .accessibilityIdentifier("cancelPairing")
            }
            Text("Add a PC").font(Theme.display(44))
            Text("This \(deviceWord) talks to the RigWatch agent on your PC. Both need to be on your Tailscale network.")
                .font(Theme.body(14, 600))
                .foregroundStyle(Theme.muted)
                .padding(.top, 6)

            ZStack {
                Radar(size: 220)
                Circle().fill(Theme.text).frame(width: 68, height: 68)
                Text("R").font(Theme.display(48)).foregroundStyle(Theme.bg).offset(y: 3)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)

            stepView
                .animation(Theme.pop, value: pairing.step)
            Spacer(minLength: 0)
        }
        .padding(28)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 700)
        #endif
        .onAppear {
            if address.isEmpty { address = prefill }
            focused = prefill.isEmpty
        }
        .onDisappear { pairing.cancel() }
    }

    private var deviceWord: String {
        #if os(macOS)
        "Mac"
        #else
        "iPad"
        #endif
    }

    @ViewBuilder private var stepView: some View {
        switch pairing.step {
        case .enterAddress:
            addressForm(error: nil)
        case let .failed(message):
            addressForm(error: message)
        case let .checking(host):
            HStack(spacing: 12) {
                ProgressView().tint(Theme.lime)
                Text("Looking for \(host)…").font(Theme.body(15, 700))
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 20)
        case let .waiting(code, pcName, popup):
            waiting(code: code, pcName: pcName, popup: popup)
        case let .paired(pcName):
            VStack(spacing: 18) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 54)).foregroundStyle(Theme.lime)
                Text("Paired with \(pcName)").font(Theme.display(34)).accessibilityIdentifier("pairedTitle")
                Button("Done") { dismiss() }
                    .buttonStyle(PillButtonStyle())
                    .accessibilityIdentifier("pairDone")
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 8)
        }
    }

    private func addressForm(error: String?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "The PC's address").padding(.leading, 4)
            HStack(spacing: 10) {
                TextField("100.x.y.z or the PC's name", text: $address)
                    .font(Theme.body(16, 600))
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                    .focused($focused)
                    .submitLabel(.go)
                    .onSubmit(connect)
                    .padding(.horizontal, 20)
                    .frame(height: 54)
                    .background(Theme.surface2, in: Capsule())
                    .accessibilityIdentifier("addressField")
                Button(action: connect) {
                    Text("Connect").padding(.horizontal, 6)
                }
                .buttonStyle(PillButtonStyle(height: 54))
                .fixedSize()
                .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
                .opacity(address.trimmingCharacters(in: .whitespaces).isEmpty ? 0.5 : 1)
                .accessibilityIdentifier("connectButton")
            }
            if let error {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.orange)
                    Text(error).font(Theme.body(13, 700)).foregroundStyle(Theme.orange)
                }
                .padding(.top, 4)
                .accessibilityIdentifier("pairError")
            }
            Text("Find the address in the Tailscale app, or run  tailscale ip -4  on the PC. The agent listens on port 8766.")
                .font(Theme.body(12, 600))
                .foregroundStyle(Theme.muted)
                .padding(.top, 6)
                .padding(.leading, 4)
        }
    }

    private func waiting(code: String, pcName: String, popup: Bool) -> some View {
        VStack(spacing: 14) {
            Text(popup ? "Check \(pcName). A window asks to allow this \(deviceWord) with this code:"
                       : "On \(pcName), allow this \(deviceWord) with this code:")
                .font(Theme.body(14, 600))
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
            Text("\(code.prefix(3)) \(code.suffix(3))")
                .font(Theme.display(64))
                .tracking(8)
                .accessibilityIdentifier("pairCode")
                .accessibilityValue(code)
            HStack(spacing: 10) {
                ProgressView().controlSize(.small).tint(Theme.lime)
                Text("Waiting for \(pcName)…").font(Theme.body(14, 700)).foregroundStyle(Theme.muted)
            }
            Text("Nobody at the PC? As administrator there, run:  rigwatch-agent approve \(code)")
                .font(Theme.body(11, 600))
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.stroke))
    }

    private func connect() {
        focused = false
        pairing.start(address: address, store: store)
    }
}
