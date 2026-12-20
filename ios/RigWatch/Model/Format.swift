import Foundation

/// Text for numbers. Missing values show as a dash, never 0.
enum Fmt {
    static let dash = "–"

    static func percent(_ v: Double?) -> String {
        guard let v else { return dash }
        return "\(Int(v.rounded()))%"
    }

    static func temp(_ v: Double?) -> String {
        guard let v else { return dash }
        return "\(Int(v.rounded()))°"
    }

    static func watts(_ v: Double?) -> String {
        guard let v else { return dash }
        return "\(Int(v.rounded())) W"
    }

    static func mhz(_ v: Double?) -> String {
        guard let v, v > 0 else { return dash }
        return v >= 1000 ? String(format: "%.2f GHz", v / 1000) : "\(Int(v)) MHz"
    }

    static func bytes(_ v: Int64?) -> String {
        guard let v else { return dash }
        return bytes(Double(v))
    }

    static func bytes(_ v: Double) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = v
        var i = 0
        while value >= 1000, i < units.count - 1 {
            value /= 1024
            i += 1
        }
        return i == 0 ? "\(Int(value)) B" : String(format: value < 10 ? "%.1f %@" : "%.0f %@", value, units[i])
    }

    /// "24.5": memory in GB, counted the way Windows does. The unit is written next to it.
    static func gb(_ v: Double?) -> String {
        guard let v else { return dash }
        return String(format: "%.1f", v / 1_073_741_824)
    }

    static func rate(_ v: Double?) -> String {
        guard let v else { return dash }
        return bytes(v) + "/s"
    }

    static func uptime(_ seconds: Int) -> String {
        let d = seconds / 86_400, h = (seconds % 86_400) / 3600, m = (seconds % 3600) / 60
        if d > 0 { return "\(d)d \(h)h" }
        if h > 0 { return "\(h)h \(m)m" }
        return "\(m)m"
    }

    /// "12s", "3m", "2h 5m": how long something has been quiet.
    static func duration(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return "\(seconds / 60)m" }
        return "\(seconds / 3600)h \(seconds % 3600 / 60)m"
    }

    static func ago(_ date: Date?, now: Date = .now) -> String {
        guard let date else { return "never" }
        let s = Int(now.timeIntervalSince(date))
        if s < 60 { return "just now" }
        if s < 3600 { return "\(s / 60) min ago" }
        if s < 86_400 { return "\(s / 3600) h ago" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}
