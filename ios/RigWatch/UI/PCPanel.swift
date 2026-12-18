import SwiftUI

/// Everything about one PC. In split view there are two, each with its number and name in the header.
struct PCPanel: View {
    let connection: PCConnection
    let number: Int
    let showNumber: Bool
    var onRepair: () -> Void = {}
    @Environment(PCStore.self) private var store
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmRemove = false

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 12)
            content
        }
        .background(Theme.bg)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pcPanel-\(number)")
        .alert("Rename \(connection.pc.name)", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { store.rename(connection, to: newName) }
        }
        .confirmationDialog("Remove \(connection.pc.name)?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { withAnimation(Theme.settle) { store.remove(connection) } }
        } message: {
            Text("This device stops watching it. To add it again you'll pair again.")
        }
    }

    @ViewBuilder private var content: some View {
        let state = connection.state
        if state == .unauthorized {
            ProblemView(kind: .unpaired, connection: connection, action: onRepair)
        } else if let sample = connection.sample, state == .live || state == .connecting || connection.isStale {
            ZStack(alignment: .bottom) {
                PCMetrics(connection: connection, sample: sample)
                if connection.isStale { ReconnectingPill(name: connection.pc.name) }
            }
        } else if case .offline = state {
            ProblemView(kind: .offline, connection: connection)
        } else {
            ProblemView(kind: .connecting, connection: connection)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            if showNumber {
                Text("\(number)")
                    .font(Theme.display(22))
                    .foregroundStyle(Theme.bg)
                    .frame(width: 34, height: 34)
                    .background(Theme.lime, in: Circle())
                    .accessibilityLabel("PC \(number)")
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 10) {
                    Text(connection.pc.name)
                        .font(Theme.display(34))
                        .lineLimit(1)
                        .accessibilityIdentifier("pcName-\(number)")
                    StatusDot(connection: connection)
                }
                HardwareLine(connection: connection)
            }
            Spacer(minLength: 8)
            Menu {
                Button("Rename…", systemImage: "pencil") {
                    newName = connection.pc.name
                    renaming = true
                }
                if store.connections.count == 2 {
                    Button("Swap sides", systemImage: "arrow.left.arrow.right") {
                        withAnimation(Theme.pop) { store.swapSides() }
                    }
                }
                Button("Reconnect", systemImage: "arrow.clockwise") { connection.retryNow() }
                Button("Pair again…", systemImage: "link") { onRepair() }
                Divider()
                Button("Remove", systemImage: "trash", role: .destructive) { confirmRemove = true }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .frame(width: 40, height: 40)
                    .background(Theme.surface2, in: Circle())
            }
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .accessibilityLabel("\(connection.pc.name) options")
        }
    }
}

private struct StatusDot: View {
    let connection: PCConnection
    var body: some View {
        let (color, text): (Color, String) = switch connection.state {
        case .live: (Theme.lime, "Live")
        case .connecting: (Theme.muted, "Connecting")
        case .offline: (Theme.orange, connection.isStale ? "Reconnecting" : "Offline")
        case .unauthorized: (Theme.orange, "Not paired")
        }
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(Theme.body(12, 800)).foregroundStyle(color)
        }
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(color.opacity(0.12), in: Capsule())
        .accessibilityIdentifier("status")
    }
}

/// "Intel Core i5-13400F · NVIDIA RTX 5060 Ti · Windows 11", each part in its vendor tint.
private struct HardwareLine: View {
    let connection: PCConnection
    var body: some View {
        if let host = connection.hello?.host {
            let gpu = host.gpus.first
            let cpu = Text(Self.shortCPU(host.cpuModel)).foregroundStyle(connection.cpuVendor.tint)
            let sep = Text(gpu == nil ? "" : "  ·  ").foregroundStyle(Theme.muted)
            let gpuText = Text(gpu.map(Self.shortGPU) ?? "").foregroundStyle(connection.primaryGPUVendor.tint)
            let os = Text("  ·  \(host.os)").foregroundStyle(Theme.muted)
            Text("\(cpu)\(sep)\(gpuText)\(os)")
                .font(Theme.body(13, 700))
                .lineLimit(1)
                .truncationMode(.tail)
        } else {
            Text(connection.pc.host).font(Theme.body(13, 700)).foregroundStyle(Theme.muted)
        }
    }

    static func shortCPU(_ s: String) -> String {
        var t = s
        for junk in ["(R)", "(TM)", "(tm)", " CPU", " Processor", "13th Gen ", "12th Gen ", "14th Gen ", "11th Gen "] {
            t = t.replacingOccurrences(of: junk, with: "")
        }
        if let r = t.range(of: " with Radeon") { t = String(t[..<r.lowerBound]) }
        if let r = t.range(of: #" \d+-Core"#, options: .regularExpression) { t = String(t[..<r.lowerBound]) }
        return t.replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespaces)
    }

    static func shortGPU(_ s: String) -> String {
        s.replacingOccurrences(of: "NVIDIA GeForce ", with: "NVIDIA ")
            .replacingOccurrences(of: "AMD Radeon ", with: "Radeon ")
    }
}

private struct ReconnectingPill: View {
    let name: String
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).tint(Theme.bg)
            Text("Reconnecting to \(name)…").font(Theme.body(14, 800))
        }
        .foregroundStyle(Theme.bg)
        .padding(.horizontal, 18)
        .frame(height: 44)
        .background(Theme.orange, in: Capsule())
        .padding(.bottom, 20)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

// MARK: - Metrics

/// The cards. Each one reads only its own part of the sample.
struct PCMetrics: View {
    let connection: PCConnection
    let sample: Sample
    @State private var metric: HistoryMetric = .cpu
    @State private var range: HistoryRange = .m5

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 280, maximum: 600), spacing: 14)], spacing: 14) {
                    CPUCard(cpu: sample.cpu, vendor: connection.cpuVendor, threads: connection.hello?.host.cpuThreads)
                    ForEach(sample.gpus) { gpu in
                        GPUCard(gpu: gpu, vendor: connection.gpuVendor(gpu))
                    }
                    MemoryCard(memory: sample.memory)
                    NetworkCard(network: sample.network, uptime: sample.uptimeS, hello: connection.hello)
                }
                HistoryCard(connection: connection, metric: $metric, range: $range)
                StorageCard(storage: sample.storage)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
    }
}

private func hot(_ t: Double?, _ limit: Double) -> Bool { (t ?? 0) >= limit }

struct CPUCard: View {
    let cpu: Sample.CPU
    let vendor: Vendor
    let threads: Int?

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    SectionLabel(text: "CPU")
                    Spacer()
                    VendorChip(vendor: vendor)
                }
                HStack(spacing: 18) {
                    RingGauge(value: cpu.usage, tint: vendor.tint, caption: "LOAD")
                    VStack(alignment: .leading, spacing: 10) {
                        Stat(label: "Temp", value: Fmt.temp(cpu.tempC), tint: hot(cpu.tempC, 90) ? Theme.orange : vendor.tint, size: 34)
                        HStack(spacing: 18) {
                            Stat(label: "Clock", value: Fmt.mhz(cpu.freqMhz), size: 20)
                            Stat(label: "Power", value: Fmt.watts(cpu.powerW), size: 20)
                        }
                    }
                    Spacer(minLength: 0)
                }
                CoreBars(values: cpu.perCore, tint: vendor.tint)
                    .frame(height: 30)
                Text("\(cpu.perCore.count) threads").font(Theme.body(11, 700)).foregroundStyle(Theme.muted)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cpuCard")
    }
}

struct GPUCard: View {
    let gpu: Sample.GPU
    let vendor: Vendor

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    SectionLabel(text: "GPU")
                    Spacer()
                    VendorChip(vendor: vendor)
                }
                HStack(spacing: 18) {
                    RingGauge(value: gpu.usage, tint: vendor.tint, caption: "LOAD")
                    VStack(alignment: .leading, spacing: 10) {
                        Stat(label: "Temp", value: Fmt.temp(gpu.tempC), tint: hot(gpu.tempC, 85) ? Theme.orange : vendor.tint,
                             size: 34, detail: gpu.hotspotC.map { "hot spot \(Fmt.temp($0))" })
                        HStack(spacing: 18) {
                            Stat(label: "Power", value: Fmt.watts(gpu.powerW), size: 20)
                            Stat(label: "Clock", value: Fmt.mhz(gpu.clockMhz), size: 20)
                        }
                    }
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("VRAM").font(Theme.body(11, 700)).foregroundStyle(Theme.muted)
                        Spacer()
                        Text("\(Fmt.bytes(gpu.memUsed)) / \(Fmt.bytes(gpu.memTotal))")
                            .font(Theme.body(12, 800)).monospacedDigit()
                    }
                    Bar(fraction: vramFraction, tint: vendor.tint, warnAt: 0.95)
                }
                Text(gpu.name + (gpu.fanPct.map { " · fan \(Fmt.percent($0))" } ?? ""))
                    .font(Theme.body(11, 700)).foregroundStyle(Theme.muted).lineLimit(1)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("gpuCard")
    }

    private var vramFraction: Double? {
        guard let u = gpu.memUsed, let t = gpu.memTotal, t > 0 else { return nil }
        return Double(u) / Double(t)
    }
}

struct MemoryCard: View {
    let memory: Sample.Memory

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                SectionLabel(text: "Memory")
                HStack(spacing: 18) {
                    RingGauge(value: memory.percent, tint: Theme.lime, caption: "USED")
                    VStack(alignment: .leading, spacing: 10) {
                        Stat(label: "In use", value: Fmt.bytes(memory.used), size: 34, detail: "of \(Fmt.bytes(memory.total))")
                        HStack(spacing: 18) {
                            Stat(label: "Free", value: Fmt.bytes(memory.available), size: 20)
                            Stat(label: "Swap", value: Fmt.percent(memory.swapPercent), size: 20)
                        }
                    }
                    Spacer(minLength: 0)
                }
                Bar(fraction: memory.percent / 100, tint: Theme.lime)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("memoryCard")
    }
}

struct HistoryCard: View {
    let connection: PCConnection
    @Binding var metric: HistoryMetric
    @Binding var range: HistoryRange

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        SectionLabel(text: "History")
                        Spacer(minLength: 8)
                        metricPicker
                        rangePicker
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            SectionLabel(text: "History")
                            Spacer()
                            rangePicker
                        }
                        ScrollView(.horizontal) { metricPicker }.scrollIndicators(.hidden)
                    }
                }
                HistoryChart(points: connection.history.points, series: series, unit: metric.unit, range: range)
                    .frame(height: 190)
                    .id(metric) // fresh scrub state per metric
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("historyCard")
    }

    private var metricPicker: some View {
        PillPicker(options: HistoryMetric.allCases, selection: $metric, label: \.title, compact: true)
            .accessibilityIdentifier("historyMetric")
    }

    private var rangePicker: some View {
        PillPicker(options: HistoryRange.allCases, selection: $range, label: \.title, compact: true)
            .accessibilityIdentifier("historyRange")
    }

    private var series: [HistoryChart.Series] {
        let cpu = connection.cpuVendor.tint, gpu = connection.primaryGPUVendor.tint
        let c = HistoryStore.column
        switch metric {
        case .cpu: return [.init(label: "CPU", column: c("cpu"), color: cpu)]
        case .gpu: return [.init(label: "GPU", column: c("gpu"), color: gpu),
                           .init(label: "VRAM", column: c("vram"), color: gpu.opacity(0.45))]
        case .ram: return [.init(label: "RAM", column: c("ram"), color: Theme.lime)]
        case .temps: return [.init(label: "CPU", column: c("cpu_temp"), color: cpu),
                             .init(label: "GPU", column: c("gpu_temp"), color: gpu)]
        case .network: return [.init(label: "Down", column: c("net_down"), color: Theme.lime),
                               .init(label: "Up", column: c("net_up"), color: Theme.text.opacity(0.75))]
        case .disk: return [.init(label: "Read", column: c("disk_read"), color: Theme.lime),
                            .init(label: "Write", column: c("disk_write"), color: Theme.text.opacity(0.75))]
        }
    }
}

struct StorageCard: View {
    let storage: Sample.Storage

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                SectionLabel(text: "Storage")
                ForEach(storage.volumes) { v in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(v.mount.replacingOccurrences(of: "\\", with: "")).font(Theme.display(22))
                            Text("\(Fmt.bytes(v.free)) free of \(Fmt.bytes(v.total))")
                                .font(Theme.body(12, 700)).foregroundStyle(Theme.muted)
                            Spacer()
                            Text(Fmt.percent(v.percent)).font(Theme.body(13, 800)).monospacedDigit()
                                .foregroundStyle(v.percent >= 90 ? Theme.orange : Theme.text)
                        }
                        Bar(fraction: v.percent / 100, tint: Theme.lime)
                    }
                }
                if !storage.drives.isEmpty {
                    Divider().overlay(Theme.stroke)
                    ForEach(storage.drives) { d in
                        HStack(spacing: 10) {
                            Image(systemName: "internaldrive").foregroundStyle(Theme.muted)
                            Text(d.name).font(Theme.body(13, 700)).lineLimit(1)
                            Spacer(minLength: 6)
                            Label(Fmt.rate(d.readBps), systemImage: "arrow.down").labelStyle(RateLabel())
                            Label(Fmt.rate(d.writeBps), systemImage: "arrow.up").labelStyle(RateLabel())
                            Text(Fmt.temp(d.tempC))
                                .font(Theme.body(13, 800)).monospacedDigit()
                                .foregroundStyle(hot(d.tempC, 65) ? Theme.orange : Theme.text)
                                .frame(minWidth: 34, alignment: .trailing)
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("storageCard")
    }
}

private struct RateLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.muted)
            configuration.title.font(Theme.body(12, 700)).monospacedDigit()
        }
        .frame(minWidth: 78, alignment: .trailing)
    }
}

struct NetworkCard: View {
    let network: Sample.Network
    let uptime: Int
    let hello: Hello?

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                SectionLabel(text: "Network")
                HStack(spacing: 24) {
                    Stat(label: "Down", value: Fmt.rate(network.downBps), tint: Theme.lime, size: 30)
                    Stat(label: "Up", value: Fmt.rate(network.upBps), size: 30)
                }
                Divider().overlay(Theme.stroke)
                SectionLabel(text: "System")
                HStack(spacing: 24) {
                    Stat(label: "Uptime", value: Fmt.uptime(uptime), size: 22)
                    if let host = hello?.host {
                        Stat(label: "Cores", value: "\(host.cpuCores ?? 0) / \(host.cpuThreads ?? 0)", size: 22)
                        Stat(label: "Agent", value: hello?.agentVersion ?? Fmt.dash, size: 22)
                    }
                }
                if let caps = hello?.capabilities, !caps.lhm {
                    Text("No CPU or drive temperatures: \(caps.lhmReason ?? "sensors unavailable").")
                        .font(Theme.body(11, 700)).foregroundStyle(Theme.muted)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("networkCard")
    }
}
