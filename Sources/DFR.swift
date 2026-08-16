import Foundation

/// DFRFoundation is what actually owns the Control Strip. Its symbols are
/// resolved at runtime rather than linked, so a future macOS that drops or
/// renames them degrades to "no Touch Bar item" instead of failing to launch.
enum DFR {
    private typealias SetPresence = @convention(c) (CFString, Bool) -> Void
    private typealias ShowsCloseBox = @convention(c) (Bool) -> Void

    private static let handle: UnsafeMutableRawPointer? = dlopen(
        "/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_NOW)

    static var isAvailable: Bool { handle != nil && setPresence != nil }

    private static let setPresence: SetPresence? = {
        guard let handle, let sym = dlsym(handle, "DFRElementSetControlStripPresenceForIdentifier")
        else { return nil }
        return unsafeBitCast(sym, to: SetPresence.self)
    }()

    private static let showsCloseBox: ShowsCloseBox? = {
        guard let handle, let sym = dlsym(handle, "DFRSystemModalShowsCloseBoxWhenFrontMost")
        else { return nil }
        return unsafeBitCast(sym, to: ShowsCloseBox.self)
    }()

    static func setControlStripPresence(_ identifier: String, _ visible: Bool) {
        setPresence?(identifier as CFString, visible)
    }

    /// We run as an accessory app and are never frontmost, so the system close
    /// box would never appear — the expanded bar carries its own Close button.
    static func setShowsCloseBoxWhenFrontMost(_ shows: Bool) {
        showsCloseBox?(shows)
    }
}
