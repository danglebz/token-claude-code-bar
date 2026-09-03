import Foundation

/// Claude Code's own `/usage` view is backed by `GET /api/oauth/usage`, so
/// TokenBar calls the same endpoint with the same OAuth token. That gives every
/// window the CLI shows — session, weekly, and the per-model weeklies — and it
/// stays current whether or not Claude Code is running.
///
/// Falls back to the statusLine snapshot (see hooks/tokenbar-statusline.sh) and
/// then to the last response on disk, so a denied keychain prompt or an expired
/// token degrades instead of blanking the bar.
enum ClaudeProvider: UsageSource {
    static let id = "claude"
    static let symbol = "✳"

    private static let endpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    private static let refreshInterval: TimeInterval = 60
    private static let maxBackoff: TimeInterval = 15 * 60

    static let cacheDirectory = FileManager.default
        .homeDirectoryForCurrentUser.appendingPathComponent(".cache/tokenbar", isDirectory: true)
    static let cacheURL = cacheDirectory.appendingPathComponent("claude-usage.json")
    static let statuslineURL = cacheDirectory.appendingPathComponent("claude.json")

    /// Only ever touched from UsageStore's serial queue.
    private static var cached: Snapshot?
    private static var nextAttempt: Date?
    private static var backoff: TimeInterval = refreshInterval
    private(set) static var lastError: String?

    /// Windows in the order Claude Code lists them.
    private static let windows: [(key: String, label: String)] = [
        ("five_hour", "5h"),
        ("seven_day", "7d"),
        ("seven_day_opus", "Opus"),
        ("seven_day_sonnet", "Sonnet"),
        ("seven_day_oauth_apps", "Apps"),
    ]

    static func read() -> Snapshot? {
        if let nextAttempt, Date() < nextAttempt {
            return cached ?? fallback()
        }

        switch fetch() {
        case .success(let gauges):
            lastError = nil
            backoff = refreshInterval
            nextAttempt = Date().addingTimeInterval(refreshInterval)

            let snapshot = Snapshot(providerID: id, symbol: symbol, gauges: gauges,
                                    capturedAt: Date(), detail: nil)
            cached = snapshot
            persist(gauges)
            return snapshot

        case .failure(let error):
            lastError = String(describing: error)
            // Retrying a rate limit or a dead token on the normal cadence just
            // digs the hole deeper, so ease off until something changes.
            backoff = min(backoff * 2, maxBackoff)
            nextAttempt = Date().addingTimeInterval(max(error.retryAfter ?? 0, backoff))
            return cached ?? fallback()
        }
    }

    private static func persist(_ gauges: [Gauge]) {
        do {
            try FileManager.default.createDirectory(at: cacheDirectory,
                                                    withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: encode(gauges), options: [])
                .write(to: cacheURL, options: .atomic)
        } catch {
            // The cache is only a nicety; losing it must not break the refresh.
            lastError = "cache write failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Network

    enum FetchError: Error, CustomStringConvertible {
        case keychain(String)
        case transport(String)
        case http(Int, String, retryAfter: TimeInterval?)
        case unparsable(String)

        /// How long the server asked us to wait, when it said so.
        var retryAfter: TimeInterval? {
            if case .http(_, _, let seconds) = self { return seconds }
            return nil
        }

        var description: String {
            switch self {
            case .keychain(let m): return m
            case .transport(let m): return "request failed: \(m)"
            case .http(let code, let body, _):
                return "HTTP \(code): \(body.prefix(200))"
            case .unparsable(let body):
                return "no usage windows in response: \(body.prefix(200))"
            }
        }
    }

    /// Raw exchange, for `--probe-usage --raw`: the server adds windows over
    /// time and this is how you find the key for a new one.
    static func rawResponse() -> String {
        switch perform() {
        case .success(let body): return body
        case .failure(let error): return String(describing: error)
        }
    }

    static func fetch() -> Result<[Gauge], FetchError> {
        switch perform() {
        case .failure(let error):
            return .failure(error)
        case .success(let body):
            guard let data = body.data(using: .utf8), let gauges = parse(data), !gauges.isEmpty else {
                return .failure(.unparsable(body))
            }
            return .success(gauges)
        }
    }

    private static func perform() -> Result<String, FetchError> {
        let credentials: Keychain.Credentials
        do {
            credentials = try Keychain.claudeCredentials()
        } catch {
            return .failure(.keychain(String(describing: error)))
        }

        var request = URLRequest(url: endpoint, timeoutInterval: 10)
        request.httpMethod = "GET"
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")

        var payload: Data?
        var status = 0
        var retryAfter: TimeInterval?
        var transportError: String?
        let done = DispatchSemaphore(value: 0)

        URLSession.shared.dataTask(with: request) { data, response, error in
            payload = data
            transportError = error?.localizedDescription
            if let http = response as? HTTPURLResponse {
                status = http.statusCode
                retryAfter = (http.value(forHTTPHeaderField: "Retry-After")).flatMap(TimeInterval.init)
            }
            done.signal()
        }.resume()

        guard done.wait(timeout: .now() + 12) == .success else {
            return .failure(.transport("timed out"))
        }
        if let transportError { return .failure(.transport(transportError)) }

        let body = payload.map { String(decoding: $0, as: UTF8.self) } ?? ""
        guard (200..<300).contains(status) else {
            return .failure(.http(status, body, retryAfter: retryAfter))
        }
        return .success(body)
    }

    // MARK: - Parsing

    /// The response carries a self-describing `limits` array — the same list
    /// Claude Code's own /usage screen renders, already in display order and
    /// including scoped per-model windows. Prefer it; the flat `five_hour` /
    /// `seven_day` keys are the older shape and only a fallback now.
    static func parse(_ data: Data) -> [Gauge]? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }

        if let limits = root["limits"] as? [[String: Any]] {
            let gauges = limits.compactMap(gauge(fromLimit:))
            if !gauges.isEmpty { return gauges }
        }

        let container = (root["rate_limits"] as? [String: Any]) ?? root
        return windows.compactMap { window in
            guard let entry = container[window.key] as? [String: Any],
                  let percent = percent(in: entry) else { return nil }
            return Gauge(label: window.label, percent: percent, resetsAt: reset(in: entry))
        }
    }

    private static func gauge(fromLimit limit: [String: Any]) -> Gauge? {
        guard let percent = limit["percent"] as? Double ?? (limit["percent"] as? Int).map(Double.init)
        else { return nil }

        let kind = limit["kind"] as? String ?? ""
        let label: String
        switch kind {
        case "session": label = "5h"
        case "weekly_all": label = "7d"
        case "weekly_scoped":
            // Scoped weeklies are per-model, e.g. "Fable" — name them so two
            // weekly pills stay distinguishable.
            let scope = limit["scope"] as? [String: Any]
            let model = scope?["model"] as? [String: Any]
            label = (model?["display_name"] as? String) ?? "scoped"
        default: label = kind.isEmpty ? "?" : kind
        }

        return Gauge(label: label, percent: percent, resetsAt: reset(in: limit))
    }

    private static func percent(in entry: [String: Any]) -> Double? {
        for key in ["utilization", "used_percentage", "used_percent", "percent_used"] {
            guard let raw = entry[key] as? Double else { continue }
            // Some fields are fractions, some are already percentages.
            return raw <= 1.0 && key == "utilization" ? raw * 100 : raw
        }
        return nil
    }

    private static func reset(in entry: [String: Any]) -> Date? {
        for key in ["resets_at", "resetsAt", "reset_at"] {
            if let seconds = entry[key] as? Double { return Date(timeIntervalSince1970: seconds) }
            if let text = entry[key] as? String, let date = ISO8601.parse(text) { return date }
        }
        return nil
    }

    // MARK: - Fallbacks

    private static func encode(_ gauges: [Gauge]) -> [String: Any] {
        ["ts": Date().timeIntervalSince1970,
         "gauges": gauges.map { gauge -> [String: Any] in
             var out: [String: Any] = ["label": gauge.label, "pct": gauge.percent]
             if let resetsAt = gauge.resetsAt { out["resets"] = resetsAt.timeIntervalSince1970 }
             return out
         }]
    }

    private static func fallback() -> Snapshot? {
        snapshot(from: statuslineURL) ?? snapshot(from: cacheURL)
    }

    private static func snapshot(from url: URL) -> Snapshot? {
        guard let data = try? Data(contentsOf: url),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let gauges = ((root["gauges"] as? [[String: Any]]) ?? []).compactMap { entry -> Gauge? in
            guard let label = entry["label"] as? String,
                  let percent = entry["pct"] as? Double else { return nil }
            let resets = (entry["resets"] as? Double).map { Date(timeIntervalSince1970: $0) }
            return Gauge(label: label, percent: percent, resetsAt: resets)
        }
        guard !gauges.isEmpty else { return nil }

        let captured = (root["ts"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? Date()
        return Snapshot(providerID: id, symbol: symbol, gauges: gauges,
                        capturedAt: captured, detail: root["model"] as? String)
    }
}

protocol UsageSource {
    static var id: String { get }
    static var symbol: String { get }
    static func read() -> Snapshot?
}

/// Polls every source on a background queue and publishes to the main thread.
final class UsageStore {
    private(set) var snapshots: [Snapshot] = []
    var onChange: (([Snapshot]) -> Void)?

    private let queue = DispatchQueue(label: "com.dabz.tokenbar.usage", qos: .utility)
    private var timer: DispatchSourceTimer?

    private let sources: [UsageSource.Type] = [ClaudeProvider.self, CodexProvider.self]

    func start(interval: TimeInterval = 5) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: interval, leeway: .seconds(1))
        timer.setEventHandler { [weak self] in self?.poll() }
        timer.resume()
        self.timer = timer
    }

    func refreshNow() { queue.async { [weak self] in self?.poll() } }

    private func poll() {
        let fresh = sources.compactMap { $0.read() }
        DispatchQueue.main.async { [weak self] in
            guard let self, fresh != self.snapshots else { return }
            self.snapshots = fresh
            self.onChange?(fresh)
        }
    }
}
