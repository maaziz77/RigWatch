import Foundation
import Observation

/// The paired PCs (at most two) and their live connections. Saved in UserDefaults; tokens in the Keychain.
@MainActor @Observable
final class PCStore {
    static let maxPCs = 2
    private static let defaultsKey = "savedPCs"
    private static let focusKey = "focusedPC"

    private(set) var connections: [PCConnection] = []
    /// With two PCs, the one shown full screen while the other is hidden. Nil shows both.
    private(set) var focusedID: UUID?
    @ObservationIgnored private var active = false
    @ObservationIgnored private let persist: Bool

    var canAdd: Bool { connections.count < Self.maxPCs }

    /// The PCs on screen: both, or only the focused one.
    var visible: [PCConnection] {
        guard let focusedID, connections.count > 1, let c = connections.first(where: { $0.id == focusedID }) else {
            return connections
        }
        return [c]
    }

    /// Shows only this PC, full screen. The hidden one stays connected, so switching back is instant.
    func focus(_ c: PCConnection?) {
        focusedID = c?.id
        guard persist else { return }
        UserDefaults.standard.set(focusedID?.uuidString, forKey: Self.focusKey)
    }

    init(demo: Bool = false) {
        persist = !demo
        if demo {
            connections = DemoFeed.profiles.map { profile in
                let c = PCConnection(pc: profile.pc, token: "")
                c.demo = DemoFeed(profile: profile)
                return c
            }
            return
        }
        let saved = UserDefaults.standard.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode([SavedPC].self, from: $0) } ?? []
        connections = saved.prefix(Self.maxPCs).compactMap { pc in
            Keychain.get(pc.id.uuidString).map { PCConnection(pc: pc, token: $0) }
        }
        focusedID = UserDefaults.standard.string(forKey: Self.focusKey).flatMap(UUID.init(uuidString:))
    }

    static func resetSaved() {
        if let saved = UserDefaults.standard.data(forKey: defaultsKey),
           let pcs = try? JSONDecoder().decode([SavedPC].self, from: saved) {
            pcs.forEach { Keychain.delete($0.id.uuidString) }
        }
        UserDefaults.standard.removeObject(forKey: defaultsKey)
        UserDefaults.standard.removeObject(forKey: focusKey)
    }

    func connection(host: String, port: Int) -> PCConnection? {
        connections.first { $0.pc.host.caseInsensitiveCompare(host) == .orderedSame && $0.pc.port == port }
    }

    /// Adds a newly paired PC, or gives an existing one its new token.
    @discardableResult
    func add(host: String, port: Int, name: String, deviceID: String, token: String) -> PCConnection? {
        if let existing = connection(host: host, port: port) {
            Keychain.set(token, for: existing.pc.id.uuidString)
            existing.pc.deviceID = deviceID
            existing.updateToken(token)
            save()
            return existing
        }
        guard canAdd else { return nil }
        let pc = SavedPC(id: UUID(), host: host, port: port, name: name, deviceID: deviceID)
        Keychain.set(token, for: pc.id.uuidString)
        let c = PCConnection(pc: pc, token: token)
        connections.append(c)
        save()
        if active { c.start() }
        return c
    }

    func remove(_ c: PCConnection) {
        c.stop()
        Keychain.delete(c.pc.id.uuidString)
        connections.removeAll { $0.id == c.id }
        if focusedID == c.id { focus(nil) }
        save()
    }

    func rename(_ c: PCConnection, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        c.pc.name = String(trimmed.prefix(40))
        save()
    }

    func swapSides() {
        guard connections.count == 2 else { return }
        connections.swapAt(0, 1)
        save()
    }

    /// Connect while the app is in front; disconnect in the background (no network or battery use there).
    func setActive(_ active: Bool) {
        guard active != self.active else { return }
        self.active = active
        connections.forEach { active ? $0.start() : $0.stop() }
    }

    private func save() {
        guard persist else { return }
        let data = try? JSONEncoder().encode(connections.map(\.pc))
        UserDefaults.standard.set(data, forKey: Self.defaultsKey)
    }
}
