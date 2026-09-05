import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = UsageStore()
    private let touchBar = TouchBarController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard touchBar.install() else {
            FileHandle.standardError.write(Data(
                "tokenbar: Touch Bar unavailable (DFRFoundation missing) — nothing to show.\n".utf8))
            NSApp.terminate(nil)
            return
        }

        touchBar.onRefresh = { [weak self] in self?.store.refreshNow() }
        store.onChange = { [weak self] snapshots in self?.touchBar.update(snapshots) }
        store.start()

        // Countdowns tick even when the underlying numbers do not.
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.touchBar.update(self.store.snapshots)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        touchBar.uninstall()
    }
}

/// `TokenBar --probe-usage` dumps the raw /api/oauth/usage exchange, which is how
/// you tell an expired token from a changed response shape.
if CommandLine.arguments.contains("--probe-usage") {
    if CommandLine.arguments.contains("--raw") {
        print(ClaudeProvider.rawResponse())
        exit(0)
    }
    switch ClaudeProvider.fetch() {
    case .success(let gauges):
        print("OK — \(gauges.count) window(s)")
        for gauge in gauges {
            print("  \(gauge.label)  \(String(format: "%.1f", gauge.percent))%  ↻\(gauge.resetText ?? "?")")
        }
    case .failure(let error):
        print("FAILED — \(error)")
    }
    exit(0)
}

/// `TokenBar --probe-controls` reports whether each system control can actually
/// do its job. The brightness pairs are gated on Accessibility; volume is not.
if CommandLine.arguments.contains("--probe-controls") {
    print("Accessibility trusted: \(Keyboard.isTrusted ? "yes" : "NO — brightness and keyboard light will do nothing")")
    print("Volume: \(Volume.describe())")
    print("Brightness / keyboard light: media keys, \(Brightness.isAvailable ? "ready" : "blocked by Accessibility")")
    if !Keyboard.isTrusted {
        print("\nGrant it in System Settings → Privacy & Security → Accessibility,")
        print("then restart the app: pkill -x TokenBar && open ~/Applications/TokenBar.app")
    }
    exit(Keyboard.isTrusted ? 0 : 1)
}

/// `TokenBar --probe-codex` mirrors --probe-usage for the other provider.
if CommandLine.arguments.contains("--probe-codex") {
    if CommandLine.arguments.contains("--raw") {
        print(CodexProvider.rawResponse())
        exit(0)
    }
    if let snapshot = CodexProvider.read() {
        print("OK — \(snapshot.gauges.count) window(s)"
            + (CodexProvider.accountEmail().map { " for \($0)" } ?? ""))
        for gauge in snapshot.gauges {
            print("  \(gauge.label)  \(String(format: "%.1f", gauge.percent))%  ↻\(gauge.resetText ?? "?")")
        }
        exit(0)
    }
    print("FAILED — \(CodexProvider.lastError ?? "no data")")
    exit(1)
}

/// `TokenBar --dump` prints what the Touch Bar would show and exits — the way to
/// check the provider without squinting at a 30pt strip.
if CommandLine.arguments.contains("--dump") {
    var any = false
    for provider in trackedProviders {
        let snapshot = [ClaudeProvider.read(), CodexProvider.read()]
            .compactMap { $0 }.first { $0.providerID == provider.id }

        guard let snapshot else {
            var reason = ""
            if provider.id == ClaudeProvider.id, let error = ClaudeProvider.lastError {
                reason = " — \(error)"
            }
            if provider.id == CodexProvider.id {
                reason = CodexProvider.lastSkipReason.map { " — \($0)" }
                    ?? " — no session log under \(CodexProvider.home.path)"
            }
            print("\(provider.symbol) \(provider.id): no data\(reason)")
            continue
        }
        any = true

        let windows = snapshot.gauges.map {
            "\($0.label) \(String(format: "%.1f", $0.percent))% ↻\($0.resetText ?? "?")"
        }.joined(separator: "   ")
        var note = "\(Format.duration(snapshot.age)) old\(snapshot.isStale ? ", stale" : "")"
        if let detail = snapshot.detail { note += ", \(detail)" }
        // Codex reads whichever account owns CODEX_HOME, so name it — the
        // numbers are meaningless if you thought a different one was signed in.
        if provider.id == CodexProvider.id, let email = CodexProvider.accountEmail() {
            note += ", \(email)"
        }
        print("\(snapshot.symbol) \(snapshot.providerID): \(windows)  [\(note)]")
    }
    exit(any ? 0 : 1)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
