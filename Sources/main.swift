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
/// do its job. Brightness and Escape are gated on Accessibility; volume is not.
if CommandLine.arguments.contains("--probe-controls") {
    print("Accessibility trusted: \(Keyboard.isTrusted ? "yes" : "NO — esc, brightness and keyboard light will do nothing")")
    print("Volume: \(Volume.describe())")
    print("Brightness / keyboard light: media keys, \(Brightness.isAvailable ? "ready" : "blocked by Accessibility")")
    if !Keyboard.isTrusted {
        print("\nGrant it in System Settings → Privacy & Security → Accessibility,")
        print("then restart the app: pkill -x TokenBar && open ~/Applications/TokenBar.app")
    }
    exit(Keyboard.isTrusted ? 0 : 1)
}

/// `TokenBar --dump` prints what the Touch Bar would show and exits — the way to
/// check the provider without squinting at a 30pt strip.
if CommandLine.arguments.contains("--dump") {
    guard let snapshot = ClaudeProvider.read() else {
        print("\(ClaudeProvider.symbol) \(ClaudeProvider.id): no data"
            + (ClaudeProvider.lastError.map { " — \($0)" } ?? ""))
        exit(1)
    }
    let windows = snapshot.gauges.map {
        "\($0.label) \(String(format: "%.1f", $0.percent))% ↻\($0.resetText ?? "?")"
    }.joined(separator: "   ")
    print("\(snapshot.symbol) \(snapshot.providerID): \(windows)"
        + "  [\(Format.duration(snapshot.age)) old\(snapshot.isStale ? ", stale" : "")]")
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
