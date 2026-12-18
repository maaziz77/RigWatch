import Foundation
import Observation

/// A PC the app has paired with. The token is kept in the Keychain under `id`.
struct SavedPC: Codable, Identifiable, Equatable {
    let id: UUID
    var host: String
    var port: Int
    var name: String
    var deviceID: String?

    var baseURL: String { "\(host.contains(":") ? "[\(host)]" : host):\(port)" }
    var streamURL: URL { URL(string: "ws://\(baseURL)/v1/stream")! }
}

/// The live link to one PC's agent: connects, decodes the stream, keeps history, and reconnects with backoff.
@MainActor @Observable
final class PCConnection: Identifiable {
    enum State: Equatable {
        case connecting
        case live
        case offline(String)
        /// The PC refused this device's token: it was unpaired on the PC.
        case unauthorized
    }

    nonisolated let id: UUID
    var pc: SavedPC
    private(set) var state: State = .connecting
    private(set) var hello: Hello?
    private(set) var sample: Sample?
    private(set) var lastSeen: Date?
    let history = HistoryStore()

    @ObservationIgnored private var token: String
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored var demo: DemoFeed?

    init(pc: SavedPC, token: String) {
        id = pc.id
        self.pc = pc
        self.token = token
    }

    // MARK: Hardware labels

    var cpuVendor: Vendor { Vendor.of(cpuModel: hello?.host.cpuModel ?? "") }

    func gpuVendor(_ gpu: Sample.GPU) -> Vendor { Vendor.of(gpuVendor: gpu.vendor, name: gpu.name) }

    var primaryGPUVendor: Vendor {
        if let g = sample?.gpus.first { return gpuVendor(g) }
        return Vendor.of(gpuVendor: "", name: hello?.host.gpus.first ?? "")
    }

    /// The stream is down but the last data is recent: show it with a "Reconnecting" pill rather than the offline page.
    var isStale: Bool {
        if case .offline = state, sample != nil, let lastSeen, Date.now.timeIntervalSince(lastSeen) < 20 { return true }
        return false
    }

    // MARK: Lifecycle

    func start() {
        guard loop == nil else { return }
        if let demo {
            loop = Task { [weak self] in await demo.run { self?.receive($0) } }
            return
        }
        loop = Task { [weak self] in await self?.run() }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }

    func retryNow() {
        stop()
        failures = 0
        state = .connecting
        start()
    }

    func updateToken(_ token: String) {
        self.token = token
        retryNow()
    }

    private func run() async {
        while !Task.isCancelled {
            if state != .live { state = sample == nil ? .connecting : state }
            do {
                try await session()
            } catch is CancellationError {
                return
            } catch {
                if state == .unauthorized { return }
                failures += 1
                state = .offline(Self.describe(error))
            }
            if state == .unauthorized || Task.isCancelled { return }
            let delays: [Double] = [1, 2, 3, 5, 10]
            try? await Task.sleep(for: .seconds(delays[max(0, min(failures, delays.count) - 1)]))
        }
    }

    private func session() async throws {
        var request = URLRequest(url: pc.streamURL, timeoutInterval: 8)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let task = URLSession.shared.webSocketTask(with: request)
        task.maximumMessageSize = 4 << 20
        socket = task
        task.resume()
        defer { task.cancel(with: .goingAway, reason: nil) }
        while !Task.isCancelled {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await task.receive()
            } catch {
                if (task.response as? HTTPURLResponse)?.statusCode == 401
                    || task.closeReason.flatMap({ String(data: $0, encoding: .utf8) }) == "revoked" {
                    state = .unauthorized
                }
                throw error
            }
            guard case let .string(text) = message else { continue }
            if receive(Data(text.utf8)) == "hello" {
                send(["type": "history", "seconds": 3600, "max_points": 900, "id": 1])
            }
        }
        throw CancellationError()
    }

    private func send(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return }
        socket?.send(.string(text)) { _ in }
    }

    /// Handles one message from the agent (or the demo feed) and returns its type.
    @discardableResult
    func receive(_ data: Data) -> String? {
        guard let type = try? Wire.decoder.decode(Envelope.self, from: data).type else { return nil }
        switch type {
        case "sample":
            guard let s = try? Wire.decoder.decode(Sample.self, from: data) else { return type }
            sample = s
            lastSeen = .now
            history.append(s)
            if state != .live { state = .live }
            failures = 0
        case "hello":
            guard let h = try? Wire.decoder.decode(Hello.self, from: data) else { return type }
            if hello != h { hello = h }
            if state != .live { state = .live }
            failures = 0
        case "history":
            if let reply = try? Wire.decoder.decode(HistoryReply.self, from: data) { history.replace(with: reply) }
        default:
            break
        }
        return type
    }

    private static func describe(_ error: Error) -> String {
        let ns = error as NSError
        switch ns.code {
        case NSURLErrorTimedOut: return "Timed out"
        case NSURLErrorCannotConnectToHost: return "Connection refused"
        case NSURLErrorNotConnectedToInternet: return "This device is offline"
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return "Address not found"
        case NSURLErrorNetworkConnectionLost: return "Connection lost"
        default: return ns.localizedDescription
        }
    }
}
