import SwiftUI

/// One PC alone on screen: a live graph per part instead of the tile collage, then the drives and the network.
struct PCGraphs: View {
    let connection: PCConnection
    let sample: Sample
    @State private var range: HistoryRange = .m5
    @State private var size: CGSize = .zero

    /// Rows of graphs by part (CPU, GPU, memory) when there's room; two columns otherwise.
    private var wide: Bool { size.width >= 760 }

    /// Graphs grow to fill a tall screen, so on an iPad in landscape everything fits without scrolling.
    private var chartHeight: CGFloat {
        guard wide else { return 110 }
        let rows: CGFloat = 3, cardChrome: CGFloat = 66, bottomCard: CGFloat = 230, header: CGFloat = 44
        return min(240, max(90, (size.height - header - bottomCard - 4 * 12 - 24) / rows - cardChrome))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                HStack {
                    SectionLabel(text: "Live graphs")
                    Spacer()
                    PillPicker(options: HistoryRange.allCases, selection: $range, label: \.title, compact: true)
                        .accessibilityIdentifier("graphRange")
                }
                if wide {
                    ForEach(rows.indices, id: \.self) { i in
                        HStack(spacing: 12) {
                            ForEach(rows[i]) { graphCard($0) }
                        }
                    }
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                              spacing: 12) {
                        ForEach(rows.flatMap { $0 }) { graphCard($0) }
                    }
                }
                StorageNetworkCard(connection: connection, sample: sample, range: range, wide: wide)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
    }

    private func graphCard(_ g: Graph) -> some View {
        GraphCard(graph: g, points: connection.history.points, range: range, chartHeight: chartHeight)
    }

    // MARK: The graphs

    struct Graph: Identifiable {
        let id: String
        let detail: String
        let tint: Color
        let column: String
        let unit: HistoryMetric.Unit
        var ceiling: Double?
        /// Bytes behind 100 %, for memory: its graph then reads in GB.
        var capacity: Double?
    }

    private var rows: [[Graph]] {
        let cpu = sample.cpu, cpuTint = connection.cpuVendor.tint
        let gpu = sample.gpus.first, gpuTint = connection.primaryGPUVendor.tint
        let noSensors = connection.hello.map { !$0.capabilities.lhm } ?? false
        let mem = sample.memory
        var result: [[Graph]] = [[
            Graph(id: "CPU", detail: Fmt.mhz(cpu.freqMhz), tint: cpuTint, column: "cpu", unit: .percent),
            Graph(id: "CPU temp", detail: cpu.tempC == nil && noSensors ? "needs admin" : "package",
                  tint: hot(cpu.tempC, 90) ? Theme.orange : cpuTint, column: "cpu_temp", unit: .celsius),
            Graph(id: "CPU power", detail: cpu.powerW == nil && noSensors ? "needs admin" : "package",
                  tint: cpuTint, column: "cpu_power", unit: .watts),
        ]]
        if let gpu {
            result.append([
                Graph(id: "GPU", detail: Fmt.mhz(gpu.clockMhz), tint: gpuTint, column: "gpu", unit: .percent),
                Graph(id: "GPU temp", detail: gpu.hotspotC.map { "hot spot \(Fmt.temp($0))" } ?? "",
                      tint: hot(gpu.tempC, 85) ? Theme.orange : gpuTint, column: "gpu_temp", unit: .celsius),
                Graph(id: "GPU power", detail: gpu.powerLimitW.map { "limit \(Fmt.watts($0))" } ?? "",
                      tint: gpuTint, column: "gpu_power", unit: .watts, ceiling: gpu.powerLimitW),
            ])
        }
        var memory = [Graph(id: "RAM", detail: "of \(Fmt.bytes(mem.total))", tint: Theme.lime,
                            column: "ram", unit: .percent, capacity: Double(mem.total))]
        if gpu?.memUsed != nil, let total = gpu?.memTotal, total > 0 {
            memory.append(Graph(id: "VRAM", detail: "of \(Fmt.bytes(total))", tint: gpuTint,
                                column: "vram", unit: .percent, capacity: Double(total)))
        }
        result.append(memory)
        return result
    }
}

/// A part's name and one detail over its graph; the live value rides on the end of the line.
private struct GraphCard: View {
    let graph: PCGraphs.Graph
    let points: [HistoryPoint]
    let range: HistoryRange
    let chartHeight: CGFloat

    var body: some View {
        Card(padding: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(graph.id.uppercased()).font(Theme.display(22)).tracking(0.5).foregroundStyle(graph.tint)
                    Spacer(minLength: 8)
                    Text(graph.detail).font(Theme.body(11, 700)).foregroundStyle(Theme.muted).lineLimit(1)
                }
                HistoryChart(points: points,
                             series: [.init(label: graph.id, column: HistoryStore.column(graph.column), color: graph.tint,
                                      capacity: graph.capacity)],
                             unit: graph.unit, range: range, style: .tile.ceiling(graph.ceiling))
                    .frame(height: chartHeight)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("graph-\(graph.id)")
    }
}

/// Every volume and drive, beside two small graphs for download and upload.
private struct StorageNetworkCard: View {
    let connection: PCConnection
    let sample: Sample
    let range: HistoryRange
    let wide: Bool

    var body: some View {
        Card(padding: 16) {
            let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 24))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
            layout {
                storage.frame(maxWidth: .infinity, alignment: .leading)
                network.frame(maxWidth: wide ? 360 : .infinity)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("storageNetworkCard")
    }

    private var storage: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "Storage")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 16)], spacing: 10) {
                ForEach(sample.storage.volumes) { v in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(v.mount.replacingOccurrences(of: "\\", with: "")).font(Theme.display(20))
                            Text("\(Fmt.bytes(v.free)) free of \(Fmt.bytes(v.total))")
                                .font(Theme.body(11, 700)).foregroundStyle(Theme.muted).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(Fmt.percent(v.percent)).font(Theme.body(12, 800)).monospacedDigit()
                                .foregroundStyle(v.percent >= 90 ? Theme.orange : Theme.text)
                        }
                        Bar(fraction: v.percent / 100, tint: v.percent >= 90 ? Theme.orange : Theme.lime, height: 5)
                    }
                }
            }
            ForEach(sample.storage.drives) { d in
                HStack(spacing: 8) {
                    Image(systemName: "internaldrive").font(.system(size: 11)).foregroundStyle(Theme.muted)
                    Text(d.name).font(Theme.body(12, 700)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text("R \(Fmt.rate(d.readBps))  W \(Fmt.rate(d.writeBps))")
                        .font(Theme.body(11, 700)).foregroundStyle(Theme.muted).monospacedDigit().lineLimit(1)
                    if d.tempC != nil {
                        Text(Fmt.temp(d.tempC)).font(Theme.body(12, 800)).monospacedDigit()
                            .foregroundStyle(hot(d.tempC, 65) ? Theme.orange : Theme.text)
                            .frame(minWidth: 30, alignment: .trailing)
                    }
                }
            }
        }
    }

    private var network: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "Network")
            let layout = wide ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 16))
            layout {
                mini("Download", column: "net_down", color: Theme.lime)
                mini("Upload", column: "net_up", color: Theme.text.opacity(0.75))
            }
        }
    }

    private func mini(_ label: String, column: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label.uppercased()).font(Theme.body(10, 800)).tracking(1).foregroundStyle(Theme.muted)
            HistoryChart(points: connection.history.points,
                         series: [.init(label: label, column: HistoryStore.column(column), color: color)],
                         unit: .rate, range: range, style: .mini)
                .frame(height: 54)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("net-\(label)")
    }
}
