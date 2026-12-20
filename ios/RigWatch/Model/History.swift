import Foundation
import Observation

/// What the history graph can show. Each case is one or two series from the agent's history fields.
enum HistoryMetric: String, CaseIterable, Identifiable {
    case cpu, gpu, ram, temps, network, disk
    var id: String { rawValue }

    var title: String {
        switch self {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .ram: "RAM"
        case .temps: "Temps"
        case .network: "Network"
        case .disk: "Disk"
        }
    }

    enum Unit { case percent, celsius, rate, watts }

    var unit: Unit {
        switch self {
        case .cpu, .gpu, .ram: .percent
        case .temps: .celsius
        case .network, .disk: .rate
        }
    }
}

enum HistoryRange: Int, CaseIterable, Identifiable {
    case m1 = 60, m5 = 300, m15 = 900, h1 = 3600
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .m1: "1m"
        case .m5: "5m"
        case .m15: "15m"
        case .h1: "1h"
        }
    }
}

/// One point per sample. Column order follows the agent's history `fields`.
struct HistoryPoint {
    var ts: Double
    var values: [Float?] // one per `HistoryStore.columns`
}

/// The last hour for one PC: filled from the agent's history when the app connects, then one point per live sample.
/// Capped, so memory stays flat however long the app runs.
@MainActor @Observable
final class HistoryStore {
    static let columns = ["cpu", "gpu", "ram", "vram", "cpu_temp", "gpu_temp", "net_up", "net_down", "disk_read",
                          "disk_write", "gpu_power", "cpu_power"]
    static let capacity = 3600
    private static let index = Dictionary(uniqueKeysWithValues: columns.enumerated().map { ($1, $0) })

    private(set) var points: [HistoryPoint] = []

    static func column(_ name: String) -> Int { index[name]! }

    func replace(with reply: HistoryReply) {
        let map = reply.fields.enumerated().compactMap { i, f in f == "ts" ? nil : Self.index[f].map { (i, $0) } }
        guard let tsIndex = reply.fields.firstIndex(of: "ts") else { return }
        var result: [HistoryPoint] = []
        result.reserveCapacity(reply.rows.count)
        for row in reply.rows {
            guard tsIndex < row.count, let ts = row[tsIndex] else { continue }
            var values = [Float?](repeating: nil, count: Self.columns.count)
            for (from, to) in map where from < row.count {
                values[to] = row[from].map(Float.init)
            }
            result.append(HistoryPoint(ts: ts, values: values))
        }
        // Keep live points that arrived after the reply was made.
        if let last = result.last?.ts {
            result += points.filter { $0.ts > last }
        }
        points = Array(result.suffix(Self.capacity))
    }

    func append(_ s: Sample) {
        if let last = points.last, s.ts <= last.ts { return }
        let gpu = s.gpus.first
        var vram: Float?
        if let used = gpu?.memUsed, let total = gpu?.memTotal, total > 0 { vram = Float(Double(used) / Double(total) * 100) }
        // From the bytes, not the agent's rounded percentage, so the graph reads the same GB as the tile
        let ram = s.memory.total > 0 ? Float(Double(s.memory.used) / Double(s.memory.total) * 100) : nil
        let reads = s.storage.drives.compactMap(\.readBps)
        let writes = s.storage.drives.compactMap(\.writeBps)
        let values: [Float?] = [
            s.cpu.usage.map(Float.init), gpu?.usage.map(Float.init), ram, vram,
            s.cpu.tempC.map(Float.init), gpu?.tempC.map(Float.init),
            s.network.upBps.map(Float.init), s.network.downBps.map(Float.init),
            reads.isEmpty ? nil : Float(reads.reduce(0, +)), writes.isEmpty ? nil : Float(writes.reduce(0, +)),
            gpu?.powerW.map(Float.init), s.cpu.powerW.map(Float.init),
        ]
        points.append(HistoryPoint(ts: s.ts, values: values))
        if points.count > Self.capacity + 120 { // trim in batches, not on every sample
            points.removeFirst(points.count - Self.capacity)
        }
    }

    func clear() { points = [] }
}
