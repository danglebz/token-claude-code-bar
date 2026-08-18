import AppKit

/// macOS 26 no longer honours `DFRElementSetControlStripPresenceForIdentifier`
/// for third-party items — the call succeeds but the item never appears, and
/// reading the presence back returns false in every Touch Bar mode. The only
/// placement the system still grants is a full-width system modal, so TokenBar
/// owns the whole bar and puts back the controls it displaced.
final class TouchBarController: NSObject, NSTouchBarDelegate {
    private static let trayID = NSTouchBarItem.Identifier("com.dabz.tokenbar.tray")

    private enum ItemID {
        static let escape = NSTouchBarItem.Identifier("com.dabz.tokenbar.escape")
        static let usage = NSTouchBarItem.Identifier("com.dabz.tokenbar.usage")
        static let brightnessDown = NSTouchBarItem.Identifier("com.dabz.tokenbar.brightness.down")
        static let brightnessUp = NSTouchBarItem.Identifier("com.dabz.tokenbar.brightness.up")
        static let volumeDown = NSTouchBarItem.Identifier("com.dabz.tokenbar.volume.down")
        static let volumeUp = NSTouchBarItem.Identifier("com.dabz.tokenbar.volume.up")
        static let keyboardDown = NSTouchBarItem.Identifier("com.dabz.tokenbar.keyboard.down")
        static let keyboardUp = NSTouchBarItem.Identifier("com.dabz.tokenbar.keyboard.up")
        static let mute = NSTouchBarItem.Identifier("com.dabz.tokenbar.mute")
        static let yield = NSTouchBarItem.Identifier("com.dabz.tokenbar.yield")
    }

    /// Apps re-present their own bar on activation, which knocks ours out, so
    /// we re-assert on a slow timer as well as on every app switch.
    private static let reassertInterval: TimeInterval = 4

    /// Every system control is pinned to this width. Left to size themselves the
    /// eight of them overflow the bar, and anything past the right edge simply
    /// cannot be tapped.
    private static let controlWidth: CGFloat = 46

    /// How long the bar stands down when the user taps Yield, so an app's own
    /// Touch Bar controls are reachable without quitting TokenBar.
    ///
    /// Nothing else can summon TokenBar back — a Control Strip button would be
    /// the obvious way and macOS 26 does not allow one — so this timeout is the
    /// only route back. Long enough to use the app's controls, short enough that
    /// waiting never feels like the bar is gone for good.
    private static let yieldDuration: TimeInterval = 15

    var onRefresh: (() -> Void)?

    private let usageView = UsageStripView()
    private var bar: NSTouchBar?
    private var trayItem: NSCustomTouchBarItem?
    private var muteButton: NSButton?
    private var reassertTimer: Timer?
    private var yieldedUntil: Date?

    @discardableResult
    func install() -> Bool {
        // The modal API anchors to a system tray item even though the item
        // itself is never displayed any more.
        let tray = NSCustomTouchBarItem(identifier: Self.trayID)
        tray.view = NSView()
        NSTouchBarItem.addSystemTrayItem(tray)
        trayItem = tray
        DFR.setShowsCloseBoxWhenFrontMost(false)

        let bar = NSTouchBar()
        bar.delegate = self
        bar.defaultItemIdentifiers = [
            ItemID.escape, ItemID.usage, .flexibleSpace,
            ItemID.brightnessDown, ItemID.brightnessUp,
            ItemID.keyboardDown, ItemID.keyboardUp,
            ItemID.volumeDown, ItemID.volumeUp, ItemID.mute,
            ItemID.yield,
        ]
        self.bar = bar

        present()

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appActivated),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)

        reassertTimer = Timer.scheduledTimer(withTimeInterval: Self.reassertInterval,
                                             repeats: true) { [weak self] _ in self?.present() }
        return true
    }

    func uninstall() {
        reassertTimer?.invalidate()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if let bar { NSTouchBar.dismissSystemModalTouchBar(bar) }
        if let trayItem { NSTouchBarItem.removeSystemTrayItem(trayItem) }
    }

    func update(_ snapshots: [Snapshot]) {
        usageView.snapshots = snapshots
        refreshMuteIcon()
    }

    // MARK: - Holding the bar

    private func present() {
        if let yieldedUntil {
            guard Date() >= yieldedUntil else { return }
            self.yieldedUntil = nil
        }
        guard let bar else { return }
        NSTouchBar.presentSystemModalTouchBar(bar, placement: 1,
                                             systemTrayItemIdentifier: Self.trayID)
    }

    @objc private func appActivated() {
        // Let the incoming app install its bar first, then take it back.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.present() }
    }

    @objc private func yieldTapped() {
        yieldedUntil = Date().addingTimeInterval(Self.yieldDuration)
        if let bar { NSTouchBar.dismissSystemModalTouchBar(bar) }
    }

    // MARK: - Items

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        switch identifier {
        case ItemID.usage:
            let item = NSCustomTouchBarItem(identifier: identifier)
            usageView.onTap = { [weak self] in self?.onRefresh?() }
            item.view = usageView
            return item

        case ItemID.escape:
            return button(identifier, title: "esc", action: #selector(escapeTapped), width: 54)

        case ItemID.brightnessDown:
            return button(identifier, symbol: "sun.min", title: "☀-", action: #selector(brightnessDown))

        case ItemID.brightnessUp:
            return button(identifier, symbol: "sun.max", title: "☀+", action: #selector(brightnessUp))

        case ItemID.keyboardDown:
            return button(identifier, symbol: "light.min", title: "⌨-", action: #selector(keyboardLightDown))

        case ItemID.keyboardUp:
            return button(identifier, symbol: "light.max", title: "⌨+", action: #selector(keyboardLightUp))

        case ItemID.volumeDown:
            return button(identifier, symbol: "speaker.wave.1", title: "🔈-", action: #selector(volumeDown))

        case ItemID.volumeUp:
            return button(identifier, symbol: "speaker.wave.3", title: "🔈+", action: #selector(volumeUp))

        case ItemID.mute:
            let item = button(identifier, symbol: "speaker.slash", title: "🔇", action: #selector(muteTapped))
            muteButton = item.view as? NSButton
            refreshMuteIcon()
            return item

        case ItemID.yield:
            return button(identifier, symbol: "chevron.right.2", title: "››", action: #selector(yieldTapped))

        default:
            return nil
        }
    }

    private func button(_ identifier: NSTouchBarItem.Identifier, symbol: String? = nil,
                        title: String? = nil, action: Selector, width: CGFloat? = nil) -> NSCustomTouchBarItem {
        let item = NSCustomTouchBarItem(identifier: identifier)
        let button: NSButton
        if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: symbol) {
            button = NSButton(image: image, target: self, action: action)
        } else {
            button = NSButton(title: title ?? symbol ?? "?", target: self, action: action)
        }
        button.widthAnchor.constraint(equalToConstant: width ?? Self.controlWidth).isActive = true
        item.view = button
        return item
    }

    private func refreshMuteIcon() {
        let symbol = Volume.isMuted() ? "speaker.slash.fill" : "speaker.slash"
        muteButton?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "mute")
    }

    @objc private func escapeTapped() { Keyboard.pressEscape() }
    @objc private func brightnessDown() { Brightness.step(-1) }
    @objc private func brightnessUp() { Brightness.step(1) }
    @objc private func keyboardLightDown() { KeyboardLight.step(-1) }
    @objc private func keyboardLightUp() { KeyboardLight.step(1) }
    @objc private func volumeDown() { Volume.step(-1.0 / 16) }
    @objc private func volumeUp() { Volume.step(1.0 / 16) }

    @objc private func muteTapped() {
        Volume.toggleMute()
        refreshMuteIcon()
    }
}
