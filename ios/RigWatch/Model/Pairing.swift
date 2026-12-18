import Foundation
import Observation
#if os(iOS)
import UIKit
#endif

/// Pairing with a PC: the app shows a code, the PC asks "Allow this device?" with the same code, and on Yes the
/// agent hands this device its own token.
@MainActor @Observable
final class Pairing: Hashable {
    nonisolated static func == (a: Pairing, b: Pairing) -> Bool { a === b }
    nonisolated func hash(into h: inout Hasher) { h.combine(ObjectIdentifier(self)) }

    enum Step: Equatable {
        case enterAddress
        case checking(String)
        case waiting(code: String, pcName: String, popup: Bool)
        case paired(String)
        case failed(String)
    }

    private(set) var step: Step = .enterAddress
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var socket: URLSessionWebSocketTask?

    static var deviceName: String {
        #if os(iOS)
        let name = UIDevice.current.name
        let model = UIDevice.current.model
        return name == model ? "RigWatch on \(model)" : name
        #else
        return Host.current().localizedName.map { "\($0) (Mac)" } ?? "RigWatch on Mac"
        #endif
    }

    /// "100.101.102.103", "gaming-pc", "gaming-pc:8766" or "ws://gaming-pc:8766" → host and port.
    static func parse(_ address: String) -> (host: String, port: Int)? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        for scheme in ["ws://", "http://", "wss://", "https://"] where text.lowercased().hasPrefix(scheme) {
            text = String(text.dropFirst(scheme.count))
        }
        text = text.split(separator: "/").first.map(String.init) ?? ""
        guard !text.isEmpty else { return nil }
        var host = text
        var port = 8766
        if let colon = text.lastIndex(of: ":"), text.filter({ $0 == ":" }).count == 1 {
            host = String(text[..<colon])
            guard let p = Int(text[text.index(after: colon)...]), (1...65535).contains(p) else { return nil }
            port = p
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        guard !host.isEmpty, host.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return (host, port)
    }

    func start(address: String, store: PCStore) {
        cancel()
        guard let (host, port) = Self.parse(address) else {
            step = .failed("That doesn't look like an address. Use the PC's Tailscale IP (100.x.y.z) or its name.")
            return
        }
        step = .checking(host)
        task = Task { await run(host: host, port: port, store: store) }
    }

    func cancel() {
        task?.cancel()
        task = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }

    func reset() {
        cancel()
        step = .enterAddress
    }

    private struct Health: Decodable { let ok: Bool; let name: String; let pairing: Bool? }

    private func run(host: String, port: Int, store: PCStore) async {
        let base = "\(host.contains(":") ? "[\(host)]" : host):\(port)"
        // 1. Is there a RigWatch agent at that address?
        let health: Health
        do {
            var request = URLRequest(url: URL(string: "http://\(base)/v1/health")!, timeoutInterval: 6)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, _) = try await URLSession.shared.data(for: request)
            health = try Wire.decoder.decode(Health.self, from: data)
        } catch {
            if Task.isCancelled { return }
            step = .failed("Can't reach \(host). Check that the RigWatch agent runs on it and that Tailscale is on.")
            return
        }
        guard health.pairing ?? false else {
            step = .failed("\(health.name) runs an older RigWatch agent without pairing. Update the agent on it.")
            return
        }
        if store.connection(host: host, port: port) == nil, !store.canAdd {
            step = .failed("You can watch two PCs. Remove one first.")
            return
        }

        // 2. Ask to pair, show the code, wait for the answer from the PC.
        let ws = URLSession.shared.webSocketTask(with: URL(string: "ws://\(base)/v1/pair")!)
        socket = ws
        ws.resume()
        defer { ws.cancel(with: .normalClosure, reason: nil) }
        do {
            let request = try JSONSerialization.data(withJSONObject: ["type": "pair", "device_name": Self.deviceName])
            try await ws.send(.string(String(decoding: request, as: UTF8.self)))
            while !Task.isCancelled {
                guard case let .string(text) = try await ws.receive() else { continue }
                let data = Data(text.utf8)
                let type = try Wire.decoder.decode(Envelope.self, from: data).type
                switch type {
                case "pair_code":
                    let c = try Wire.decoder.decode(PairCode.self, from: data)
                    step = .waiting(code: c.code, pcName: c.pcName, popup: c.popup)
                case "paired":
                    let p = try Wire.decoder.decode(Paired.self, from: data)
                    store.add(host: host, port: port, name: p.pcName, deviceID: p.device.id, token: p.token)
                    step = .paired(p.pcName)
                    return
                case "pair_denied":
                    step = .failed("\(health.name) said no. Try again and choose Yes on the PC.")
                    return
                case "pair_expired":
                    step = .failed("The code expired before anyone answered on \(health.name).")
                    return
                case "error":
                    let e = try Wire.decoder.decode(AgentError.self, from: data)
                    step = .failed(e.error.prefix(1).uppercased() + e.error.dropFirst() + ".")
                    return
                default:
                    continue
                }
            }
        } catch {
            if Task.isCancelled { return }
            step = .failed("Lost the connection to \(health.name) while pairing. Try again.")
        }
    }
}
