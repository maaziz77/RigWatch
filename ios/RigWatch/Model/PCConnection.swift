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
        /// New stats are arriving and the agent answers pings.
        case live
        /// The agent answers pings, but its stats stopped moving.
        case stalled
        case offline(String)
        /// The PC refused this device's token: it was unpaired on the PC.
        case unauthorized
    }

    nonisolated let id: UUID
    var pc: SavedPC
    private(set) var state: State = .connecting
    private(set) var hello: Hello?
    private(set) var sample: Sample?
    /// When the numbers on screen last changed.
    private(set) var lastSeen: Date?
    /// Whole seconds since then, kept current by the watchdog so views can show it.
    private(set) var quietFor = 0
    let history = HistoryStore()

    @ObservationIgnored private var token: String
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var health = LinkHealth()
    @ObservationIgnored private var closedByWatchdog = false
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
        if case .offline = state, sample != nil, quietFor < 20 { return true }
        return false
    }

    // MARK: Lifecycle

    func start() {
        guard loop == nil else { return }
        health = LinkHealth()
        closedByWatchdog = false
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                self.checkHealth()
            }
        }
        if let demo {
            loop = Task { [weak self] in await demo.run { self?.receive($0) } }
            return
        }
        loop = Task { [weak self] in await self?.run() }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        watchdog?.cancel()
        watchdog = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        // Nothing is being received any more, so don't keep claiming to be live.
        if state != .unauthorized { state = .connecting }
    }

    /// Once a second: is the link really alive, and are the stats still moving?
    private func checkHealth() {
        if let lastSeen {
            let quiet = Int(Date.now.timeIntervalSince(lastSeen))
            let shown = quiet < 3 ? 0 : quiet // normal jitter: no need to redraw for it
            if shown != quietFor { quietFor = shown }
        }
        guard socket != nil || demo != nil else { return } // between attempts
        if demo != nil { health.heard() } // made-up PCs have nobody to ping
        switch health.verdict() {
        case .dead:
            // Ends the session straight away (a close handshake would wait for a PC that's gone); run() reconnects.
            closedByWatchdog = true
            socket?.cancel()
            socket = nil
            state = .offline("No answer")
        case .stalled:
            if state != .stalled { state = .stalled }
        case .waiting, .live:
            break // becoming live is decided by the sample itself
        }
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
                if Task.isCancelled { return }
                failures += 1
                // After the watchdog closed a silent socket the error only says "cancelled"; its own reason is better.
                if !closedByWatchdog { state = .offline(Self.describe(error)) }
                closedByWatchdog = false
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
        health = LinkHealth()
        socket = task
        task.resume()
        let pinger = Task { [weak self] in
            var n = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: LinkHealth.pingEvery)
                guard let self, !Task.isCancelled else { return }
                n += 1
                self.send(["type": "ping", "ts": n])
            }
        }
        defer {
            pinger.cancel()
            task.cancel(with: .goingAway, reason: nil)
            if socket === task { socket = nil }
        }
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
            let fresh = health.sample(seq: s.seq, ts: s.ts)
            sample = s
            history.append(s)
            guard fresh else { return type }
            lastSeen = .now
            if quietFor != 0 { quietFor = 0 }
            if state != .live { state = .live }
            failures = 0
        case "hello":
            guard let h = try? Wire.decoder.decode(Hello.self, from: data) else { return type }
            if hello != h { hello = h }
            health.interval = .milliseconds(h.intervalMs)
            health.heard()
        case "pong":
            health.heard()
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
