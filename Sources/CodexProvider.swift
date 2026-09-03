import Foundation

/// Codex records a `token_count` event on every turn, and each one carries the
/// server's current rate-limit state. Reading the newest session log gives real
/// quota numbers with no network call and no credentials.
///
///   {"timestamp":"2026-08-11T14:50:40.878Z","type":"event_msg","payload":{
///     "type":"token_count","rate_limits":{"primary":{"used_percent":30.0,
///     "window_minutes":10080,"resets_at":1787017102},"secondary":null,…}}}
///
/// The numbers only move while Codex is running, so a stale snapshot is dimmed
/// rather than shown as current.
enum CodexProvider: UsageSource {
    static let id = "codex"
    static let symbol = "⬡"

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

    static func accountEmail() -> String? { account()?.email }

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
