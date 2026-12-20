import Testing
import Foundation
@testable import RigWatch

/// Messages copied from a real agent (docs/PROTOCOL.md), including nulls the PC couldn't measure.
@MainActor
struct ProtocolTests {
    static let hello = #"""
    {"type": "hello", "protocol": 1, "agent_version": "0.2.0", "interval_ms": 1000,
     "host": {"os": "Windows 11", "os_version": "10.0.26300", "cpu_model": "AMD Ryzen 5 5500", "cpu_cores": 6,
              "cpu_threads": 12, "memory_total": 34247860224, "hostname": "WORKSTATION", "name": "Workstation",
              "gpus": ["NVIDIA GeForce RTX 3060"]},
     "capabilities": {"nvml": true, "lhm": true, "lhm_reason": null}, "history_minutes": 60, "device": null}
    """#

    static let sample = #"""
    {"type": "sample", "seq": 2, "ts": 1797552596.302,
     "cpu": {"usage": 7.7, "per_core": [9.5, 5.4, null], "freq_mhz": 4041.0, "temp_c": 49.3, "power_w": 15.8},
     "gpus": [{"index": 0, "name": "NVIDIA GeForce RTX 3060", "vendor": "nvidia", "usage": 11.0,
               "mem_used": 2188517376, "mem_total": 12884901888, "temp_c": 43.0, "hotspot_c": 53.1,
               "power_w": 14.5, "power_limit_w": 170.0, "clock_mhz": 210, "mem_clock_mhz": 405, "fan_pct": 0}],
     "memory": {"total": 34247860224, "used": 16573587456, "available": 17674272768, "percent": 48.4,
                "swap_total": 2147483648, "swap_used": 105537536, "swap_percent": 4.9},
     "storage": {"volumes": [{"mount": "C:\\", "fs": "NTFS", "total": 510860980224, "used": 316912144384,
                              "free": 193948835840, "percent": 62.0}],
                 "drives": [{"id": "PhysicalDrive0", "name": "WDC WDS240G2G0A", "read_bps": null,
                             "write_bps": 3959183.0, "temp_c": 32.0}]},
     "network": {"up_bps": 8241.0, "down_bps": 5584.0, "sent_total": 1, "recv_total": 2}, "uptime_s": 57982}
    """#

    @Test func decodesHelloAndSample() throws {
        let h = try Wire.decoder.decode(Hello.self, from: Data(Self.hello.utf8))
        #expect(h.host.cpuModel == "AMD Ryzen 5 5500")
        #expect(h.capabilities.lhm)
        #expect(h.historyMinutes == 60)
        let s = try Wire.decoder.decode(Sample.self, from: Data(Self.sample.utf8))
        #expect(s.cpu.perCore.count == 3 && s.cpu.perCore[2] == nil)
        #expect(s.gpus[0].hotspotC == 53.1)
        #expect(s.storage.drives[0].readBps == nil)
    }

    @Test func connectionHandlesMessagesAndHistory() throws {
        let c = PCConnection(pc: SavedPC(id: UUID(), host: "h", port: 8766, name: "Workstation"), token: "t")
        #expect(c.receive(Data(Self.hello.utf8)) == "hello")
        #expect(c.cpuVendor == .amd)
        c.receive(Data(Self.sample.utf8))
        #expect(c.state == .connecting) // the agent's cached sample proves nothing yet
        #expect(c.primaryGPUVendor == .nvidia)
        #expect(c.history.points.count == 1)
        let reply = #"{"type":"history","id":1,"fields":["ts","cpu","gpu","ram"],"rows":[[1.0,10,null,50],[2.0,20,5,51]]}"#
        c.receive(Data(reply.utf8))
        // History rows come first, then the live sample that is newer.
        #expect(c.history.points.map(\.ts) == [1.0, 2.0, 1797552596.302])
        #expect(c.history.points[1].values[HistoryStore.column("cpu")] == 20)
        #expect(c.history.points[0].values[HistoryStore.column("gpu")] == nil)
        c.receive(Data(Self.sample.utf8)) // the same one again is still not live
        #expect(c.state == .connecting)
        c.receive(Data(Self.sample.replacingOccurrences(of: #""seq": 2, "ts": 1797552596.302"#,
                                                        with: #""seq": 3, "ts": 1797552597.302"#).utf8))
        #expect(c.state == .live)
        c.stop()
        #expect(c.state == .connecting) // not receiving: no longer live
    }

    @Test func linkHealth() {
        let t0 = ContinuousClock.now
        func at(_ s: Double) -> ContinuousClock.Instant { t0 + .milliseconds(Int(s * 1000)) }
        var h = LinkHealth(now: t0)
        #expect(h.verdict(now: at(5)) == .waiting)
        #expect(h.verdict(now: at(11)) == .dead) // never answered
        h.heard(now: at(1))
        h.sample(seq: 1, ts: 100, now: at(1))
        #expect(h.verdict(now: at(1)) == .waiting)
        h.sample(seq: 2, ts: 101, now: at(2))
        #expect(h.verdict(now: at(2)) == .live)
        // The agent keeps answering but repeats itself: stalled, not live
        h.heard(now: at(8))
        h.sample(seq: 2, ts: 101, now: at(8))
        #expect(h.verdict(now: at(8)) == .stalled)
        h.sample(seq: 3, ts: 108, now: at(9))
        #expect(h.verdict(now: at(9)) == .live)
        // No pong: dead, even though the socket is open
        #expect(h.verdict(now: at(15)) == .dead)
        // Slower agents get more patience
        h.interval = .seconds(5)
        h.heard(now: at(20))
        #expect(h.verdict(now: at(21)) == .live)
    }

    @Test func heat() {
        #expect(Heat.load(nil) == 0 && Heat.load(30) == 0 && Heat.load(100) == 1)
        #expect(Heat.cpuTemp(70) == 0.5)
        // Smooth: no single percent moves the colour by more than a few points
        for p in 0..<100 { #expect((0...0.03).contains(Heat.load(Double(p + 1)) - Heat.load(Double(p)))) }
        #expect(Heat.gpuTemp(90) == 1)
    }

    @Test(arguments: [
        ("100.101.102.103", "100.101.102.103", 8766),
        ("gaming-pc:9000", "gaming-pc", 9000),
        (" ws://gaming-pc:8766/v1/stream ", "gaming-pc", 8766),
        ("my-pc.tailnet.ts.net", "my-pc.tailnet.ts.net", 8766),
    ])
    func parsesAddresses(input: String, host: String, port: Int) {
        let parsed = Pairing.parse(input)
        #expect(parsed?.host == host && parsed?.port == port)
    }

    @Test func rejectsBadAddresses() {
        #expect(Pairing.parse("") == nil)
        #expect(Pairing.parse("pc:99999") == nil)
        #expect(Pairing.parse("bad host!") == nil)
    }

    @Test func vendors() {
        #expect(Vendor.of(cpuModel: "13th Gen Intel(R) Core(TM) i5-13400F") == .intel)
        #expect(Vendor.of(cpuModel: "AMD Ryzen 5 5500") == .amd)
        #expect(Vendor.of(gpuVendor: "nvidia") == .nvidia)
        #expect(Vendor.of(gpuVendor: "", name: "AMD Radeon RX 7800 XT") == .amd)
    }

    @Test func formats() {
        #expect(Fmt.percent(nil) == "–")
        #expect(Fmt.temp(49.6) == "50°")
        #expect(Fmt.bytes(Int64(34_247_860_224)) == "32 GB")
        #expect(Fmt.gb(24.5 * 1_073_741_824) == "24.5" && Fmt.gb(nil) == Fmt.dash)
        #expect(Fmt.mhz(4041) == "4.04 GHz")
        #expect(Fmt.uptime(57_982) == "16h 6m")
    }
}
