import SwiftUI

/// The history graph, drawn in one Canvas: a few hundred points per second redraw cheaply, with no view per point.
struct HistoryChart: View {
    struct Series {
        let label: String
        let column: Int
        let color: Color
        /// Bytes behind 100 %. Set for memory, whose values then read in GB instead of percent.
        var capacity: Double?
    }

    let points: [HistoryPoint]
    let series: [Series]
    let unit: HistoryMetric.Unit
    let range: HistoryRange
    var style = Style()
    @State private var scrubX: CGFloat?

    /// The full chart has a legend, time axis and y labels; the small ones in the full-screen view drop some of them.
    struct Style {
        var legend = true
        var timeAxis = true
        var yLabels = true
        var tagSize: CGFloat = 12
        var minHeight: CGFloat = 150
        /// Fixed top of the scale (a GPU's power limit, say). Otherwise it follows the data.
        var ceiling: Double?

        static let tile = Style(legend: false, timeAxis: false, tagSize: 15, minHeight: 90)
        static let mini = Style(legend: false, timeAxis: false, yLabels: false, tagSize: 13, minHeight: 40)

        func ceiling(_ value: Double?) -> Style {
            var s = self
            s.ceiling = value
            return s
        }
    }

    var body: some View {
        let visible = slice()
        let yMax = style.ceiling ?? Self.yMax(visible, series: series, unit: unit)
        VStack(alignment: .leading, spacing: 10) {
            if style.legend { legend(visible) }
            Canvas { ctx, size in
                draw(&ctx, size: size, visible: visible, yMax: yMax)
            }
            .frame(minHeight: style.minHeight)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { scrubX = $0.location.x }
                .onEnded { _ in scrubX = nil })
            #if os(macOS)
            .onContinuousHover { phase in
                if case let .active(p) = phase { scrubX = p.x } else { scrubX = nil }
            }
            #endif
            if style.timeAxis {
                HStack {
                    Text("−\(range.title)")
                    Spacer()
                    Text("now")
                }
                .font(Theme.body(10, 700))
                .foregroundStyle(Theme.muted)
            }
        }
    }

    // MARK: Data

    /// Points inside the range. They are sorted by time, so a binary search finds the start.
    private func slice() -> ArraySlice<HistoryPoint> {
        guard let end = points.last?.ts else { return [] }
        let start = end - Double(range.rawValue)
        var lo = 0, hi = points.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if points[mid].ts < start { lo = mid + 1 } else { hi = mid }
        }
        return points[lo...]
    }

    private static func yMax(_ visible: ArraySlice<HistoryPoint>, series: [Series], unit: HistoryMetric.Unit) -> Double {
        if unit == .percent { return 100 }
        var top: Float = 0
        for p in visible { for s in series { if let v = p.values[s.column], v > top { top = v } } }
        if unit == .celsius { return max(60, (Double(top) / 10).rounded(.up) * 10 + 10) }
        if unit == .watts { return niceCeiling(max(Double(top) * 1.15, 50)) }
        return niceCeiling(max(Double(top) * 1.1, 100 * 1024))
    }

    private static func niceCeiling(_ v: Double) -> Double {
        let exp = pow(10, floor(log10(v)))
        for step in [1.0, 2, 2.5, 5, 10] where step * exp >= v { return step * exp }
        return 10 * exp
    }

    private func format(_ v: Double, of s: Series) -> String {
        if let capacity = s.capacity { return "\(Fmt.gb(v / 100 * capacity)) GB" }
        return format(v)
    }

    /// The scale reads in GB only when everything on it is the same memory.
    private func axisLabel(_ v: Double) -> String {
        guard series.count == 1, let capacity = series[0].capacity else { return format(v) }
        return v == 0 ? "0 GB" : Fmt.bytes(v / 100 * capacity)
    }

    private func format(_ v: Double) -> String {
        switch unit {
        case .percent: Fmt.percent(v)
        case .celsius: Fmt.temp(v)
        case .rate: Fmt.rate(v)
        case .watts: Fmt.watts(v)
        }
    }

    // MARK: Drawing

    private func draw(_ ctx: inout GraphicsContext, size: CGSize, visible: ArraySlice<HistoryPoint>, yMax: Double) {
        let inGB = series.contains { $0.capacity != nil }
        let labelWidth: CGFloat = !style.yLabels ? 0 : unit == .rate ? 62 : unit == .watts || inGB ? 44 : 36
        // Room on the right for the live values riding on the lines
        let tagWidth: CGFloat = (unit == .rate ? 6.2 : inGB ? 5 : unit == .watts ? 4.6 : 3.8) * style.tagSize
        let inset: CGFloat = style.yLabels ? 10 : 4
        let plot = CGRect(x: labelWidth, y: inset, width: max(1, size.width - labelWidth - tagWidth),
                          height: max(1, size.height - 2 * inset))
        // Grid and y labels
        for f in [0.0, 0.5, 1.0] {
            let y = plot.maxY - plot.height * f
            var line = Path()
            line.move(to: CGPoint(x: plot.minX, y: y))
            line.addLine(to: CGPoint(x: plot.maxX, y: y))
            ctx.stroke(line, with: .color(Theme.stroke), style: StrokeStyle(lineWidth: 1, dash: f == 0 ? [] : [3, 4]))
            guard style.yLabels else { continue }
            ctx.draw(Text(axisLabel(yMax * f)).font(Theme.body(10, 700)).foregroundStyle(Theme.muted),
                     at: CGPoint(x: labelWidth - 8, y: y), anchor: .trailing)
        }
        guard let last = visible.last?.ts else {
            ctx.draw(Text("Collecting data…").font(Theme.body(13, 700)).foregroundStyle(Theme.muted),
                     at: CGPoint(x: plot.midX, y: plot.midY))
            return
        }
        let start = last - Double(range.rawValue)
        let xOf = { (ts: Double) in plot.minX + plot.width * CGFloat((ts - start) / Double(range.rawValue)) }
        let yOf = { (v: Float) in plot.maxY - plot.height * CGFloat(min(1, Double(v) / yMax)) }

        // Average into about one point per 2 px, so a 1 h range costs the same to draw as 1 min.
        let buckets = max(2, Int(plot.width / 2))
        var tags: [(y: CGFloat, text: String, color: Color)] = []
        for (n, s) in series.enumerated() {
            var pts: [CGPoint] = []
            pts.reserveCapacity(buckets)
            var bucket = -1, sum: Float = 0, count: Float = 0, bucketTs = 0.0
            func flush() { if count > 0 { pts.append(CGPoint(x: xOf(bucketTs), y: yOf(sum / count))) } }
            for p in visible {
                guard let v = p.values[s.column] else { continue }
                let b = Int(Double(buckets) * (p.ts - start) / Double(range.rawValue))
                if b != bucket { flush(); bucket = b; sum = 0; count = 0 }
                sum += v; count += 1; bucketTs = p.ts
            }
            flush()
            guard pts.count > 1 else { continue }
            var line = Path()
            line.addLines(pts)
            if n == 0 {
                var area = line
                area.addLine(to: CGPoint(x: pts[pts.count - 1].x, y: plot.maxY))
                area.addLine(to: CGPoint(x: pts[0].x, y: plot.maxY))
                area.closeSubpath()
                ctx.fill(area, with: .linearGradient(Gradient(colors: [s.color.opacity(0.32), s.color.opacity(0.02)]),
                                                     startPoint: CGPoint(x: 0, y: plot.minY),
                                                     endPoint: CGPoint(x: 0, y: plot.maxY)))
            }
            ctx.stroke(line, with: .color(s.color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            // The newest value, drawn at the end of its line (like MSI Afterburner), not the bucket average
            if let v = visible.last(where: { $0.values[s.column] != nil })?.values[s.column] {
                let end = pts[pts.count - 1]
                ctx.fill(Path(ellipseIn: CGRect(x: end.x - 3.5, y: end.y - 3.5, width: 7, height: 7)), with: .color(s.color))
                tags.append((end.y, format(Double(v), of: s), s.color))
            }
        }
        // Keep the value tags from overlapping when lines are close, and inside the plot
        tags.sort { $0.y < $1.y }
        for i in tags.indices {
            let gap = style.tagSize + 4
            if i > 0, tags[i].y - tags[i - 1].y < gap { tags[i].y = tags[i - 1].y + gap }
        }
        if let lastTag = tags.last, lastTag.y > plot.maxY {
            let shift = lastTag.y - plot.maxY
            for i in tags.indices { tags[i].y -= shift }
        }
        for tag in tags {
            ctx.draw(Text(tag.text).font(Theme.body(style.tagSize, 800)).foregroundStyle(tag.color).monospacedDigit(),
                     at: CGPoint(x: plot.maxX + 8, y: min(max(style.tagSize / 2 + 1, tag.y), size.height - style.tagSize / 2 - 1)),
                     anchor: .leading)
        }

        // Scrub line with the values at that moment
        if let scrubX, scrubX >= plot.minX {
            let ts = start + Double((scrubX - plot.minX) / plot.width) * Double(range.rawValue)
            guard let p = nearest(visible, ts) else { return }
            let x = xOf(p.ts)
            var line = Path()
            line.move(to: CGPoint(x: x, y: plot.minY))
            line.addLine(to: CGPoint(x: x, y: plot.maxY))
            ctx.stroke(line, with: .color(Theme.text.opacity(0.5)), lineWidth: 1)
            var text = Text(Self.ago(last - p.ts)).foregroundStyle(Theme.muted)
            for s in series {
                let label = Text("   \(s.label) ").foregroundStyle(Theme.muted)
                let value = Text(p.values[s.column].map { format(Double($0), of: s) } ?? Fmt.dash).foregroundStyle(s.color)
                text = Text("\(text)\(label)\(value)")
                if let v = p.values[s.column] {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - 4, y: yOf(v) - 4, width: 8, height: 8)), with: .color(s.color))
                }
            }
            let resolved = ctx.resolve(text.font(Theme.body(11, 800)))
            let w = resolved.measure(in: size).width + 20
            let boxX = min(max(plot.minX, x - w / 2), plot.maxX - w)
            ctx.fill(Path(roundedRect: CGRect(x: boxX, y: plot.minY, width: w, height: 24), cornerRadius: 12),
                     with: .color(Theme.surface2))
            ctx.draw(resolved, at: CGPoint(x: boxX + w / 2, y: plot.minY + 12))
        }
    }

    private func nearest(_ visible: ArraySlice<HistoryPoint>, _ ts: Double) -> HistoryPoint? {
        var lo = visible.startIndex, hi = visible.endIndex - 1
        guard lo <= hi else { return nil }
        while lo < hi {
            let mid = (lo + hi) / 2
            if visible[mid].ts < ts { lo = mid + 1 } else { hi = mid }
        }
        if lo > visible.startIndex, abs(visible[lo - 1].ts - ts) < abs(visible[lo].ts - ts) { return visible[lo - 1] }
        return visible[lo]
    }

    private static func ago(_ s: Double) -> String {
        s < 1 ? "now" : s < 60 ? "\(Int(s))s ago" : "\(Int(s / 60))m \(Int(s) % 60)s ago"
    }

    // MARK: Legend

    private func legend(_ visible: ArraySlice<HistoryPoint>) -> some View {
        HStack(spacing: 16) {
            ForEach(Array(series.enumerated()), id: \.offset) { _, s in
                let values = visible.compactMap { $0.values[s.column] }
                HStack(spacing: 6) {
                    Circle().fill(s.color).frame(width: 8, height: 8)
                    Text(s.label).font(Theme.body(12, 700)).foregroundStyle(Theme.text)
                    if let peak = values.max() {
                        Text("peak \(format(Double(peak), of: s))").font(Theme.body(11, 600)).foregroundStyle(Theme.muted)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .lineLimit(1)
    }
}
