import Foundation

/// Decides whether a PC's link can be trusted. An open socket proves nothing: when a PC sleeps or the network drops,
/// the socket stays open and simply goes quiet. So two things are checked: the agent answers pings, and the stats
/// themselves keep moving (an agent can answer while its sensors hang).
struct LinkHealth {
    enum Verdict: Equatable {
        /// Connected, but no new stats have been seen on this connection yet.
        case waiting
        case live
        /// The agent answers, but its stats stopped moving.
        case stalled
        /// No pong in time: the socket is dead even if it looks open.
        case dead
    }

    static let pingEvery: Duration = .seconds(2)
    static let pongTimeout: Duration = .seconds(6)
    static let connectTimeout: Duration = .seconds(10)

    /// How often the agent sends a sample.
    var interval: Duration = .seconds(1)
    private let opened: ContinuousClock.Instant
    private var connected: ContinuousClock.Instant?
    private var lastPong: ContinuousClock.Instant?
    private var lastFresh: ContinuousClock.Instant?
    private var newest: (seq: Int, ts: Double)?

    init(now: ContinuousClock.Instant = .now) { opened = now }

    /// A pong, or the hello that opens the stream.
    mutating func heard(now: ContinuousClock.Instant = .now) {
        if connected == nil { connected = now }
        lastPong = now
    }

    /// Returns true when the sample is newer than the one before it. The first one after connecting only sets the
    /// baseline: it's the agent's cached sample, which can be old.
    @discardableResult
    mutating func sample(seq: Int, ts: Double, now: ContinuousClock.Instant = .now) -> Bool {
        defer { newest = (seq, ts) }
        guard let newest, newest.seq != seq || newest.ts != ts else { return false }
        lastFresh = now
        return true
    }

    func verdict(now: ContinuousClock.Instant = .now) -> Verdict {
        guard let connected, let lastPong else { return now - opened > Self.connectTimeout ? .dead : .waiting }
        if now - lastPong > Self.pongTimeout { return .dead }
        let patience = max(.seconds(4), interval * 3)
        if now - (lastFresh ?? connected) > patience { return .stalled }
        return lastFresh == nil ? .waiting : .live
    }
}
