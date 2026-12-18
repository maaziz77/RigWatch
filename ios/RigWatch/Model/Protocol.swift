import Foundation

// The agent's messages (docs/PROTOCOL.md). Every metric is optional: null means the PC can't measure it.

struct Envelope: Decodable {
    let type: String
}

struct Hello: Decodable, Equatable {
    struct Host: Decodable, Equatable {
        let name: String
        let hostname: String
        let os: String
        let cpuModel: String
        let cpuCores: Int?
        let cpuThreads: Int?
        let memoryTotal: Int64
        let gpus: [String]
    }
    struct Capabilities: Decodable, Equatable {
        let nvml: Bool
        let lhm: Bool
        let lhmReason: String?
    }
    struct DeviceInfo: Decodable, Equatable {
        let id: String
        let name: String
    }
    let protocolVersion: Int
    let agentVersion: String
    let intervalMs: Int
    let historyMinutes: Int?
    let host: Host
    let capabilities: Capabilities
    let device: DeviceInfo?

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol", agentVersion, intervalMs, historyMinutes, host, capabilities, device
    }
}

struct Sample: Decodable, Equatable {
    struct CPU: Decodable, Equatable {
        let usage: Double?
        let perCore: [Double?]
        let freqMhz: Double?
        let tempC: Double?
        let powerW: Double?
    }
    struct GPU: Decodable, Equatable, Identifiable {
        let index: Int
        let name: String
        let vendor: String
        let usage: Double?
        let memUsed: Int64?
        let memTotal: Int64?
        let tempC: Double?
        let hotspotC: Double?
        let powerW: Double?
        let powerLimitW: Double?
        let clockMhz: Double?
        let memClockMhz: Double?
        let fanPct: Double?
        var id: Int { index }
    }
    struct Memory: Decodable, Equatable {
        let total: Int64
        let used: Int64
        let available: Int64
        let percent: Double
        let swapTotal: Int64
        let swapUsed: Int64
        let swapPercent: Double
    }
    struct Volume: Decodable, Equatable, Identifiable {
        let mount: String
        let fs: String
        let total: Int64
        let used: Int64
        let free: Int64
        let percent: Double
        var id: String { mount }
    }
    struct Drive: Decodable, Equatable, Identifiable {
        let id: String
        let name: String
        let readBps: Double?
        let writeBps: Double?
        let tempC: Double?
    }
    struct Storage: Decodable, Equatable {
        let volumes: [Volume]
        let drives: [Drive]
    }
    struct Network: Decodable, Equatable {
        let upBps: Double?
        let downBps: Double?
    }
    let seq: Int
    let ts: Double
    let cpu: CPU
    let gpus: [GPU]
    let memory: Memory
    let storage: Storage
    let network: Network
    let uptimeS: Int
}

struct HistoryReply: Decodable {
    let id: Int?
    let fields: [String]
    let rows: [[Double?]]
}

struct PairCode: Decodable {
    let code: String
    let expiresIn: Int
    let pcName: String
    let popup: Bool
}

struct Paired: Decodable {
    let token: String
    let device: Hello.DeviceInfo
    let pcName: String
}

struct AgentError: Decodable {
    let error: String
}

enum Wire {
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()
}
