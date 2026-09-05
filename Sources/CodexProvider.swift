import Foundation

/// Codex's usage comes from `GET /backend-api/wham/usage` — the same endpoint
/// the CLI polls for itself — using the OAuth token Codex already stored. It
/// answers whether or not Codex is running, and names the signed-in account.
///
/// The session logs are kept as a fallback. They carry the same numbers, but
/// only as of the last turn, so they go stale the moment you stop using Codex.
enum CodexProvider: UsageSource {
    static let id = "codex"
    static let symbol = "⬡"

    private static let endpoint = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
    private static let refreshInterval: TimeInterval = 60
    private static let maxBackoff: TimeInterval = 15 * 60

    static let cacheURL = ClaudeProvider.cacheDirectory
        .appendingPathComponent("codex-usage.json")

    /// Only ever touched from UsageStore's serial queue.
    private static var cached: Snapshot?
    private static var nextAttempt: Date?
    private static var backoff: TimeInterval = refreshInterval
    private(set) static var lastError: String?

    /// The account the live response reported, which beats decoding the token.
    private(set) static var liveEmail: String?

    /// Codex keeps one account per home directory; `CODEX_HOME` is how you point
    /// it at a second one. Honour the same variable so whichever account the
    /// user has configured is the one reported here.
    static var home: URL {
        if let override = ProcessInfo.processInfo.environment["CODEX_HOME"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }

    private static var sessionsDirectory: URL { home.appendingPathComponent("sessions") }

    /// Session logs reach a few MB; the tail always holds a recent token_count,
    /// so a whole file is never read.
    private static let tailBytes = 512 * 1024

    static func read() -> Snapshot? {
        if let nextAttempt, Date() < nextAttempt {
            return cached ?? fallback()
        }

        switch fetch() {
        case .success(let snapshot):
            lastError = nil
            backoff = refreshInterval
            nextAttempt = Date().addingTimeInterval(refreshInterval)
            cached = snapshot
            persist(snapshot)
            return snapshot

        case .failure(let error):
            lastError = error.description
            backoff = min(backoff * 2, maxBackoff)
            nextAttempt = Date().addingTimeInterval(backoff)
            return cached ?? fallback()
        }
    }

    private static func fallback() -> Snapshot? {
        snapshot(fromCache: cacheURL) ?? readSessionLog()
    }

    // MARK: - Live usage

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private struct Credentials {
        let accessToken: String
        let accountID: String
    }

    private static func credentials() -> Credentials? {
        guard let data = try? Data(contentsOf: home.appendingPathComponent("auth.json")),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tokens = root["tokens"] as? [String: Any],
              let token = tokens["access_token"] as? String,
              let account = tokens["account_id"] as? String
        else { return nil }
        return Credentials(accessToken: token, accountID: account)
    }

    static func rawResponse() -> String {
        guard let credentials = credentials() else { return "no ~/.codex/auth.json — not signed in" }
        let (status, body) = request(credentials)
        return "HTTP \(status)\n\(body)"
    }

    private static func request(_ credentials: Credentials) -> (Int, String) {
        var request = URLRequest(url: endpoint, timeoutInterval: 10)
        request.httpMethod = "GET"
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(credentials.accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        var body = ""
        var status = 0
        var transport: String?
        let done = DispatchSemaphore(value: 0)

        URLSession.shared.dataTask(with: request) { data, response, error in
            transport = error?.localizedDescription
            status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if let data { body = String(decoding: data, as: UTF8.self) }
            done.signal()
        }.resume()

        guard done.wait(timeout: .now() + 12) == .success else { return (0, "timed out") }
        if let transport { return (0, transport) }
        return (status, body)
    }

    private static func fetch() -> Result<Snapshot, Failure> {
        guard let credentials = credentials() else {
            return .failure(Failure("no ~/.codex/auth.json — not signed in"))
        }
        let (status, body) = request(credentials)
        guard (200..<300).contains(status) else {
            return .failure(Failure(status == 0 ? body : "HTTP \(status): \(body.prefix(160))"))
        }
        guard let data = body.data(using: .utf8),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let limits = root["rate_limit"] as? [String: Any]
        else { return .failure(Failure("unexpected response: \(body.prefix(160))")) }

        let gauges = ["primary_window", "secondary_window"].compactMap { key -> Gauge? in
            guard let window = limits[key] as? [String: Any],
                  let percent = numeric(window["used_percent"]) else { return nil }
            let minutes = Int((numeric(window["limit_window_seconds"]) ?? 0) / 60)
            let resets = numeric(window["reset_at"]).map { Date(timeIntervalSince1970: $0) }
            return Gauge(label: Format.window(minutes: minutes), percent: percent, resetsAt: resets)
        }
        guard !gauges.isEmpty else { return .failure(Failure("no rate_limit windows: \(body.prefix(160))")) }

        liveEmail = root["email"] as? String
        return .success(Snapshot(providerID: id, symbol: symbol, gauges: gauges,
                                 capturedAt: Date(), detail: root["plan_type"] as? String))
    }

    /// The API sends integers where the logs send doubles.
    private static func numeric(_ value: Any?) -> Double? {
        (value as? Double) ?? (value as? Int).map(Double.init)
    }

    private static func persist(_ snapshot: Snapshot) {
        let payload: [String: Any] = [
            "ts": snapshot.capturedAt.timeIntervalSince1970,
            "plan": snapshot.detail as Any,
            "gauges": snapshot.gauges.map { gauge -> [String: Any] in
                var out: [String: Any] = ["label": gauge.label, "pct": gauge.percent]
                if let resetsAt = gauge.resetsAt { out["resets"] = resetsAt.timeIntervalSince1970 }
                return out
            },
        ]
        do {
            try FileManager.default.createDirectory(at: ClaudeProvider.cacheDirectory,
                                                    withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: payload, options: [])
                .write(to: cacheURL, options: .atomic)
        } catch {
            lastError = "cache write failed: \(error.localizedDescription)"
        }
    }

    private static func snapshot(fromCache url: URL) -> Snapshot? {
        guard let data = try? Data(contentsOf: url),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        let gauges = ((root["gauges"] as? [[String: Any]]) ?? []).compactMap { entry -> Gauge? in
            guard let label = entry["label"] as? String,
                  let percent = entry["pct"] as? Double else { return nil }
            return Gauge(label: label, percent: percent,
                         resetsAt: (entry["resets"] as? Double).map { Date(timeIntervalSince1970: $0) })
        }
        guard !gauges.isEmpty else { return nil }
        let captured = (root["ts"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? Date()
        return Snapshot(providerID: id, symbol: symbol, gauges: gauges,
                        capturedAt: captured, detail: root["plan"] as? String)
    }

    // MARK: - Session-log fallback

    private static func readSessionLog() -> Snapshot? {
        guard let file = newestRollout(), let text = FileTail.read(file, bytes: tailBytes) else {
            return nil
        }

        for line in text.split(separator: "\n", omittingEmptySubsequences: true).reversed() {
            guard line.contains("\"rate_limits\"") else { continue }
            guard let data = line.data(using: .utf8),
                  let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let payload = root["payload"] as? [String: Any],
                  let limits = payload["rate_limits"] as? [String: Any]
            else { continue }

            let gauges = ["primary", "secondary"].compactMap { key -> Gauge? in
                guard let window = limits[key] as? [String: Any],
                      let percent = window["used_percent"] as? Double else { return nil }
                let minutes = (window["window_minutes"] as? Int) ?? 0
                let resets = (window["resets_at"] as? Double).map { Date(timeIntervalSince1970: $0) }
                return Gauge(label: Format.window(minutes: minutes), percent: percent, resetsAt: resets)
            }
            guard !gauges.isEmpty else { continue }

            // The event's own timestamp beats the file's mtime — the file is
            // touched by writes that carry no rate-limit update.
            // Session logs carry no account id, so a log left behind by a
            // previous login is indistinguishable from a current one — except
            // for the plan it recorded. When that disagrees with the signed-in
            // account, the numbers belong to somebody else and showing them
            // under this account's name would be worse than showing nothing.
            let loggedPlan = limits["plan_type"] as? String
            if let loggedPlan, let currentPlan = account()?.plan, loggedPlan != currentPlan {
                lastSkipReason = "newest log is from a \(loggedPlan) account, "
                    + "but \(account()?.email ?? "the current account") is on \(currentPlan)"
                return nil
            }
            lastSkipReason = nil

            let captured = (root["timestamp"] as? String).flatMap(ISO8601.parse) ?? modified(file)
            return Snapshot(providerID: id, symbol: symbol, gauges: gauges,
                            capturedAt: captured, detail: loggedPlan)
        }
        return nil
    }

    /// Logs are filed under sessions/YYYY/MM/DD/, so descending the
    /// highest-numbered directory at each level beats walking the whole tree.
    private static func newestRollout() -> URL? {
        var directory = sessionsDirectory
        for _ in 0..<3 {
            guard let next = highestNumberedChild(of: directory) else { break }
            directory = next
        }
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return nil }

        return files
            .filter { $0.lastPathComponent.hasPrefix("rollout-") && $0.pathExtension == "jsonl" }
            .max { modified($0) < modified($1) }
    }

    private static func highestNumberedChild(of directory: URL) -> URL? {
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey]) else { return nil }
        return children
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .filter { Int($0.lastPathComponent) != nil }
            .max { (Int($0.lastPathComponent) ?? 0) < (Int($1.lastPathComponent) ?? 0) }
    }

    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            ?? .distantPast
    }

    struct Account {
        let email: String?
        let plan: String?
    }

    /// Who is signed in, from the id token's payload. It is a JWT; only the
    /// identifying claims are read, never the signature or the token itself.
    static func account() -> Account? {
        guard let data = try? Data(contentsOf: home.appendingPathComponent("auth.json")),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tokens = root["tokens"] as? [String: Any],
              let idToken = tokens["id_token"] as? String
        else { return nil }

        let parts = idToken.split(separator: ".")
        guard parts.count > 1 else { return nil }
        var payload = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)

        guard let decoded = Data(base64Encoded: payload),
              let claims = (try? JSONSerialization.jsonObject(with: decoded)) as? [String: Any]
        else { return nil }

        let auth = claims["https://api.openai.com/auth"] as? [String: Any]
        return Account(email: claims["email"] as? String,
                       plan: auth?["chatgpt_plan_type"] as? String)
    }

    /// The live response names the account; fall back to the stored token only
    /// when the request has not succeeded yet.
    static func accountEmail() -> String? { liveEmail ?? account()?.email }

    /// Why the newest log was rejected, for `--dump`.
    private(set) static var lastSkipReason: String?
}

enum FileTail {
    /// Last `bytes` of a file, with the leading partial line dropped.
    static func read(_ url: URL, bytes: Int) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        let size = (try? handle.seekToEnd()) ?? 0
        let truncated = size > UInt64(bytes)
        try? handle.seek(toOffset: truncated ? size - UInt64(bytes) : 0)

        guard let data = try? handle.readToEnd(), !data.isEmpty else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        guard truncated, let firstBreak = text.firstIndex(of: "\n") else { return text }
        return String(text[text.index(after: firstBreak)...])
    }
}
