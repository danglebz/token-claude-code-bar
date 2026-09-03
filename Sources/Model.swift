import AppKit

/// One usage window for a provider, e.g. "5h at 42%, resets in 1h12m".
struct Gauge: Equatable {
    let label: String       // "5h", "7d", "wk"
    let percent: Double     // 0…100
    let resetsAt: Date?

    var resetText: String? {
        guard let resetsAt else { return nil }
        let secs = resetsAt.timeIntervalSinceNow
        guard secs > 0 else { return "now" }
        return Format.duration(secs)
    }

    /// Coarser form for pills too narrow for the full countdown.
    var shortResetText: String? {
        guard let resetsAt else { return nil }
        let secs = resetsAt.timeIntervalSinceNow
        guard secs > 0 else { return "now" }
        return Format.duration(secs, coarse: true)
    }
}

/// Everything TokenBar knows about one provider at a moment in time.
struct Snapshot: Equatable {
    let providerID: String
    let symbol: String
    let gauges: [Gauge]
    let capturedAt: Date
    let detail: String?     // model name, plan, whatever the source offers

    var age: TimeInterval { max(0, Date().timeIntervalSince(capturedAt)) }

    /// Providers only write usage while their CLI is running, so anything
    /// older than this is shown dimmed rather than presented as current.
    var isStale: Bool { age > 20 * 60 }
}

enum Format {
    /// Compact countdown: 3d, 4h12m, 47m, 30s. `coarse` keeps only the leading
    /// unit, for pills where the full form does not fit.
    static func duration(_ seconds: TimeInterval, coarse: Bool = false) -> String {
        let s = Int(seconds.rounded())
        if s >= 86_400 {
            let d = s / 86_400, h = (s % 86_400) / 3600
            return h > 0 && !coarse ? "\(d)d\(h)h" : "\(d)d"
        }
        if s >= 3600 {
            let h = s / 3600, m = (s % 3600) / 60
            return m > 0 && !coarse ? "\(h)h\(m)m" : "\(h)h"
        }
        if s >= 60 { return "\(s / 60)m" }
        return "\(s)s"
    }

    /// Turns a rate-limit window length into the label the CLIs use for it.
    static func window(minutes: Int) -> String {
        switch minutes {
        case 300: return "5h"
        case 10_080: return "7d"
        case 1_440: return "1d"
        case 60: return "1h"
        default:
            if minutes % 1_440 == 0 { return "\(minutes / 1_440)d" }
            if minutes % 60 == 0 { return "\(minutes / 60)h" }
            return "\(minutes)m"
        }
    }
}

enum ISO8601 {
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain = ISO8601DateFormatter()

    static func parse(_ text: String) -> Date? {
        if let date = fractional.date(from: text) ?? plain.date(from: text) { return date }

        // The usage API sends microseconds ("…:00.302407+00:00"), which
        // ISO8601DateFormatter rejects — it only accepts milliseconds.
        guard let dot = text.firstIndex(of: ".") else { return nil }
        let afterFraction = text[text.index(after: dot)...]
        guard let end = afterFraction.firstIndex(where: { !$0.isNumber }) else { return nil }
        let digits = afterFraction[..<end].prefix(3)
        let normalized = text[..<dot] + "." + digits + afterFraction[end...]
        return fractional.date(from: String(normalized))
    }
}

enum Palette {
    /// Each provider rests in its own brand colour, so a bar reads as whose it
    /// is rather than as a status light. Escalation is held back until it means
    /// something, and then it overrides the brand — a warning that stayed
    /// on-brand would not be a warning.
    static func fill(for percent: Double, base: NSColor) -> NSColor {
        switch percent {
        case ..<75: return base
        case ..<90: return NSColor.systemYellow
        default: return NSColor.systemRed
        }
    }

    static let track = NSColor.white.withAlphaComponent(0.14)
    static let label = NSColor.white
    static let dimLabel = NSColor.white.withAlphaComponent(0.45)
}
