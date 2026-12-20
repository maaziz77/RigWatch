import Foundation

/// Made-up PCs for screenshots, UI tests and trying the app without an agent (launch argument `-demo`).
final class DemoFeed: Sendable {
    struct Profile: Sendable {
        let pc: SavedPC
        let cpu: String
        let cores: Int
        let gpu: String
        let gpuVendor: String
        let vram: Double
        let ram: Double
        let load: Double
    }

    static let profiles: [Profile] = [
        Profile(pc: SavedPC(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, host: "100.64.0.1",
                            port: 8766, name: "Gaming PC"),
                cpu: "13th Gen Intel(R) Core(TM) i5-13400F", cores: 16, gpu: "NVIDIA GeForce RTX 5060 Ti",
                gpuVendor: "nvidia", vram: 16, ram: 32, load: 0.62),
        Profile(pc: SavedPC(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, host: "100.64.0.2",
                            port: 8766, name: "Workstation"),
                cpu: "AMD Ryzen 5 5500", cores: 12, gpu: "AMD Radeon RX 7800 XT", gpuVendor: "amd", vram: 16, ram: 32,
                load: 0.18),
    ]

    let profile: Profile
    init(profile: Profile) { self.profile = profile }

    @MainActor
    func run(_ deliver: @escaping @MainActor (Data) -> Void) async {
        deliver(json(hello()))
        let now = Date.now.timeIntervalSince1970
        deliver(json(["type": "history", "id": 1, "fields": ["ts", "cpu", "gpu", "ram", "vram", "cpu_temp", "gpu_temp",
                                                             "net_up", "net_down", "disk_read", "disk_write",
                                                             "gpu_power", "cpu_power"],
                      "rows": (0..<720).map { i in row(t: now - Double(720 - i) * 5) }]))
        var seq = 0
        // `-demoFreeze N` stops the stats after N seconds, to see what a hung agent looks like.
        let args = ProcessInfo.processInfo.arguments
        let freezeAfter = args.firstIndex(of: "-demoFreeze").flatMap { $0 + 1 < args.count ? Int(args[$0 + 1]) : nil }
        while !Task.isCancelled, seq < freezeAfter ?? .max {
            seq += 1
            deliver(json(sample(seq: seq, t: Date.now.timeIntervalSince1970)))
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func wave(_ t: Double, _ period: Double, _ phase: Double = 0) -> Double {
        (sin(t / period + phase) + 1) / 2
    }

    private func level(_ t: Double) -> Double {
        min(1, max(0.02, profile.load * (0.55 + 0.6 * wave(t, 37) + 0.25 * wave(t, 7, 1)) + 0.04 * sin(t * 1.7)))
    }

    private func row(t: Double) -> [Any] {
        let l = level(t)
        return [t, l * 100, l * 92, 45 + 20 * wave(t, 300), 30 + 40 * l, 42 + 38 * l, 38 + 34 * l,
                2e5 + 4e6 * wave(t, 23), 1e6 + 3.5e7 * wave(t, 41, 2), 1e6 * wave(t, 13), 4e6 * wave(t, 17, 1),
                20 + 190 * l, 25 + 90 * l]
    }

    private func hello() -> [String: Any] {
        ["type": "hello", "protocol": 1, "agent_version": "demo", "interval_ms": 1000, "history_minutes": 60,
         "host": ["name": profile.pc.name, "hostname": profile.pc.name, "os": "Windows 11", "os_version": "10.0",
                  "cpu_model": profile.cpu, "cpu_cores": profile.cores / 2, "cpu_threads": profile.cores,
                  "memory_total": Int64(profile.ram * 1_073_741_824), "gpus": [profile.gpu]],
         "capabilities": ["nvml": profile.gpuVendor == "nvidia", "lhm": true, "lhm_reason": NSNull()],
         "device": NSNull()]
    }

    private func sample(seq: Int, t: Double) -> [String: Any] {
        let r = row(t: t)
        let l = level(t)
        let gb = 1_073_741_824.0
        return [
            "type": "sample", "seq": seq, "ts": t,
            "cpu": ["usage": r[1], "per_core": (0..<profile.cores).map { i in min(100, max(0, (r[1] as! Double) + 25 * sin(t / 3 + Double(i)))) },
                    "freq_mhz": 3200 + 1400 * l, "temp_c": r[5], "power_w": 25 + 90 * l],
            "gpus": [["index": 0, "name": profile.gpu, "vendor": profile.gpuVendor, "usage": r[2],
                      "mem_used": Int64(profile.vram * gb * (r[4] as! Double) / 100), "mem_total": Int64(profile.vram * gb),
                      "temp_c": r[6], "hotspot_c": (r[6] as! Double) + 11, "power_w": 20 + 190 * l,
                      "power_limit_w": 250, "clock_mhz": 300 + 2300 * l, "mem_clock_mhz": 10_500, "fan_pct": 30 * l]],
            "memory": ["total": Int64(profile.ram * gb), "used": Int64(profile.ram * gb * (r[3] as! Double) / 100),
                       "available": Int64(profile.ram * gb * (1 - (r[3] as! Double) / 100)), "percent": r[3],
                       "swap_total": Int64(16 * gb), "swap_used": Int64(0.4 * gb), "swap_percent": 2.5],
            "storage": [
                "volumes": [["mount": "C:\\", "fs": "NTFS", "total": Int64(1000 * gb), "used": Int64(640 * gb), "free": Int64(360 * gb), "percent": 64.0],
                            ["mount": "D:\\", "fs": "NTFS", "total": Int64(2000 * gb), "used": Int64(1720 * gb), "free": Int64(280 * gb), "percent": 86.0]],
                "drives": [["id": "PhysicalDrive0", "name": "Samsung SSD 990 PRO 1TB", "read_bps": r[9], "write_bps": r[10], "temp_c": 41.0],
                           ["id": "PhysicalDrive1", "name": "WD_BLACK SN770 2TB", "read_bps": 0.0, "write_bps": 2.1e5, "temp_c": 36.0]],
            ],
            "network": ["up_bps": r[7], "down_bps": r[8], "sent_total": 0, "recv_total": 0],
            "uptime_s": 93_784 + seq,
        ]
    }

    private func json(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }
}
