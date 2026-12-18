import SwiftUI

/// Everything about one PC. In split view there are two, each with its number and name in the header.
struct PCPanel: View {
    let connection: PCConnection
    let number: Int
    let showNumber: Bool
    /// Alone on screen: a graph per part instead of the tile collage.
    var fullScreen = false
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
                if fullScreen {
                    PCGraphs(connection: connection, sample: sample)
                } else {
                    PCMetrics(connection: connection, sample: sample)
                }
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
            if store.connections.count > 1 {
                let alone = store.visible.count == 1
                Button {
                    withAnimation(Theme.settle) { store.focus(alone ? nil : connection) }
                } label: {
                    Image(systemName: alone ? "rectangle.split.2x1" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Theme.text)
                        .frame(width: 40, height: 40)
                        .background(Theme.surface2, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(alone ? "Show both PCs" : "Show only \(connection.pc.name)")
                .accessibilityIdentifier("focusButton-\(number)")
            }
            Menu {
                Button("Rename…", systemImage: "pencil") {
                    newName = connection.pc.name
                    renaming = true
                }
                if store.connections.count == 2 {
                    if store.visible.count == 1 {
                        Button("Show both PCs", systemImage: "rectangle.split.2x1") {
                            withAnimation(Theme.settle) { store.focus(nil) }
                        }
                    } else {
                        Button("Full screen, hide the other", systemImage: "arrow.up.left.and.arrow.down.right") {
                            withAnimation(Theme.settle) { store.focus(connection) }
                        }
                    }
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

/// A collage of square tiles, one number each, then the history graph and the drives.
struct PCMetrics: View {
    let connection: PCConnection
    let sample: Sample
    @State private var metric: HistoryMetric = .cpu
    @State private var range: HistoryRange = .m5
    @State private var width: CGFloat = 0

    /// 6 tiles: 6, 3 or 2 per row, so rows always come out even.
    private var columns: [GridItem] {
        let count = width >= 6 * 130 + 5 * 12 ? 6 : width >= 3 * 120 + 2 * 12 ? 3 : 2
        return Array(repeating: GridItem(.flexible(), spacing: 12), count: count)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                LazyVGrid(columns: columns, spacing: 12) {
                    tiles
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                HistoryCard(connection: connection, metric: $metric, range: $range)
                StorageCard(storage: sample.storage)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder private var tiles: some View {
        let cpu = sample.cpu, cpuTint = connection.cpuVendor.tint
        let gpu = sample.gpus.first, gpuTint = connection.primaryGPUVendor.tint
        let noSensors = connection.hello.map { !$0.capabilities.lhm } ?? false
        let mem = sample.memory
        Tile(label: "CPU", value: Fmt.percent(cpu.usage), detail: Fmt.mhz(cpu.freqMhz), tint: cpuTint,
             fraction: cpu.usage.map { $0 / 100 },
             second: Fmt.temp(cpu.tempC),
             secondDetail: cpu.tempC == nil && noSensors ? "needs admin" : Fmt.watts(cpu.powerW),
             secondTint: hot(cpu.tempC, 90) ? Theme.orange : cpuTint)
        if let gpu {
            Tile(label: "GPU", value: Fmt.percent(gpu.usage), detail: Fmt.mhz(gpu.clockMhz), tint: gpuTint,
                 fraction: gpu.usage.map { $0 / 100 },
                 second: Fmt.temp(gpu.tempC),
                 secondDetail: gpu.hotspotC.map { "hot spot \(Fmt.temp($0))" } ?? Fmt.watts(gpu.powerW),
                 secondTint: hot(gpu.tempC, 85) ? Theme.orange : gpuTint)
        }
        Tile(label: "RAM", value: Fmt.percent(mem.percent),
             detail: "\(Fmt.bytes(mem.used)) of \(Fmt.bytes(mem.total))", tint: Theme.lime, fraction: mem.percent / 100)
        if let gpu, let used = gpu.memUsed, let total = gpu.memTotal, total > 0 {
            Tile(label: "VRAM", value: Fmt.bytes(used), detail: "of \(Fmt.bytes(total))", tint: gpuTint,
                 fraction: Double(used) / Double(total))
        }
        Tile(label: "Network", value: Fmt.rate(sample.network.downBps), detail: "up \(Fmt.rate(sample.network.upBps))",
             tint: Theme.lime, fraction: nil, valueSize: 30)
        if let fullest = sample.storage.volumes.max(by: { $0.percent < $1.percent }) {
            Tile(label: "Storage", value: Fmt.percent(fullest.percent),
                 detail: "\(fullest.mount.replacingOccurrences(of: "\\", with: "")) \(Fmt.bytes(fullest.free)) free",
                 tint: fullest.percent >= 90 ? Theme.orange : Theme.lime, fraction: fullest.percent / 100)
        }
    }
}

func hot(_ t: Double?, _ limit: Double) -> Bool { (t ?? 0) >= limit }

/// One square in the collage: label, a big number, one line of detail, and a thin bar.
struct Tile: View {
    let label: String
    let value: String
    let detail: String
    let tint: Color
    let fraction: Double?
    var valueSize: CGFloat = 46
    /// CPU and GPU tiles also show their temperature, under the load.
    var second: String? = nil
    var secondDetail: String = ""
    var secondTint: Color = Theme.text

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label.uppercased()).font(Theme.body(10, 800)).tracking(1).foregroundStyle(Theme.muted)
            Spacer(minLength: 4)
            Text(value)
                .font(Theme.display(second == nil ? valueSize : valueSize - 6))
                .foregroundStyle(tint)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(detail).font(Theme.body(11, 700)).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.8)
            if let second {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(second).font(Theme.display(28)).foregroundStyle(secondTint).monospacedDigit()
                    Text(secondDetail).font(Theme.body(11, 700)).foregroundStyle(Theme.muted)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.top, 4)
            }
            Spacer(minLength: 6)
            Bar(fraction: fraction, tint: tint, height: 5, warnAt: 2)
                .opacity(fraction == nil ? 0 : 1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .aspectRatio(1, contentMode: .fit)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.tileRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.tileRadius, style: .continuous).strokeBorder(Theme.stroke))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("tile-\(label)")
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
                        metricPicker
                    }
                }
                .padding(.bottom, 6)
                HistoryChart(points: connection.history.points, series: series, unit: metric.unit, range: range)
                    .frame(height: 165)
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

/// Space per volume and each drive's temperature, kept short.
struct StorageCard: View {
    let storage: Sample.Storage

    var body: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                SectionLabel(text: "Storage")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 16)], spacing: 10) {
                    ForEach(storage.volumes) { v in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(v.mount.replacingOccurrences(of: "\\", with: "")).font(Theme.display(20))
                                Text("\(Fmt.bytes(v.free)) free").font(Theme.body(11, 700)).foregroundStyle(Theme.muted)
                                Spacer()
                                Text(Fmt.percent(v.percent)).font(Theme.body(12, 800)).monospacedDigit()
                                    .foregroundStyle(v.percent >= 90 ? Theme.orange : Theme.text)
                            }
                            Bar(fraction: v.percent / 100, tint: Theme.lime, height: 5)
                        }
                    }
                }
                let temps = storage.drives.filter { $0.tempC != nil }
                if !temps.isEmpty {
                    HStack(spacing: 14) {
                        ForEach(temps) { d in
                            HStack(spacing: 5) {
                                Image(systemName: "internaldrive").font(.system(size: 11)).foregroundStyle(Theme.muted)
                                Text(d.name).font(Theme.body(11, 700)).foregroundStyle(Theme.muted).lineLimit(1)
                                Text(Fmt.temp(d.tempC)).font(Theme.body(12, 800))
                                    .foregroundStyle(hot(d.tempC, 65) ? Theme.orange : Theme.text)
                            }
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("storageCard")
    }
}
