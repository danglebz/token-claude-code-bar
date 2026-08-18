import AppKit
import CoreAudio

/// Taking over the Touch Bar means taking responsibility for the controls it
/// displaced. Each one here talks to the lowest-level API that does the job
/// without asking the user for a permission grant — only Escape needs one,
/// because synthesising a keystroke is the only way to deliver it.

/// Brightness goes through the media keys rather than an API.
///
/// Both direct routes are dead on Apple Silicon — `DisplayServicesGetBrightness`
/// returns error 1000 for the built-in display, and
/// `CoreDisplay_Display_SetUserBrightness` is accepted but changes nothing.
/// Synthesising the hardware key is what is left, and it has the side benefit of
/// behaving exactly like the real key: same brightness curve, same on-screen HUD.
enum Brightness {
    private static let up: Int32 = 2    // NX_KEYTYPE_BRIGHTNESS_UP
    private static let down: Int32 = 3  // NX_KEYTYPE_BRIGHTNESS_DOWN

    /// Shares the Accessibility grant with Escape — synthesising either one is
    /// the same privileged operation.
    static var isAvailable: Bool { Keyboard.isTrusted }

    static func step(_ delta: Float) {
        Keyboard.postMediaKey(delta > 0 ? up : down)
    }
}

/// The keyboard backlight, through the same media keys the hardware uses.
enum KeyboardLight {
    private static let up: Int32 = 21    // NX_KEYTYPE_ILLUMINATION_UP
    private static let down: Int32 = 22  // NX_KEYTYPE_ILLUMINATION_DOWN

    static func step(_ delta: Float) {
        Keyboard.postMediaKey(delta > 0 ? up : down)
    }
}

enum Volume {
    private static var outputDevice: AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr && device != 0 ? device : nil
    }

    /// Some devices expose a main volume element, others only per-channel, so
    /// try element 0 first and fall back to the stereo pair.
    private static func volumeAddress(_ element: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                   mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: element)
    }

    private static func readVolume(_ device: AudioDeviceID) -> (Float, AudioObjectPropertyElement)? {
        for element in [kAudioObjectPropertyElementMain, 1] {
            var address = volumeAddress(element)
            guard AudioObjectHasProperty(device, &address) else { continue }
            var value: Float = 0
            var size = UInt32(MemoryLayout<Float>.size)
            if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr {
                return (value, element)
            }
        }
        return nil
    }

    static func step(_ delta: Float) {
        guard let device = outputDevice, let (current, element) = readVolume(device) else { return }
        var target = min(max(current + delta, 0), 1)

        // Nudging the volume off zero should also unmute, the way the hardware
        // keys behave.
        if target > 0 { setMuted(false, on: device) }

        // A main element controls everything; per-channel devices need both.
        let targets: [AudioObjectPropertyElement] =
            element == kAudioObjectPropertyElementMain ? [element] : [1, 2]

        for element in targets {
            var address = volumeAddress(element)
            guard AudioObjectHasProperty(device, &address) else { continue }
            AudioObjectSetPropertyData(device, &address, 0, nil,
                                       UInt32(MemoryLayout<Float>.size), &target)
        }
    }

    /// One-line state for `--probe-controls`.
    static func describe() -> String {
        guard let device = outputDevice else { return "no default output device" }
        guard let (level, element) = readVolume(device) else {
            return "device \(device) exposes no settable volume"
        }
        return String(format: "device %u, element %u, level %.2f%@",
                      device, element, level, isMuted(device) ? ", muted" : "")
    }

    static func toggleMute() {
        guard let device = outputDevice else { return }
        setMuted(!isMuted(device), on: device)
    }

    private static func muteAddress() -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                   mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func isMuted(_ device: AudioDeviceID? = nil) -> Bool {
        guard let device = device ?? outputDevice else { return false }
        var address = muteAddress()
        guard AudioObjectHasProperty(device, &address) else { return false }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return false }
        return value != 0
    }

    private static func setMuted(_ muted: Bool, on device: AudioDeviceID) {
        var address = muteAddress()
        guard AudioObjectHasProperty(device, &address) else { return }
        var value: UInt32 = muted ? 1 : 0
        AudioObjectSetPropertyData(device, &address, 0, nil,
                                   UInt32(MemoryLayout<UInt32>.size), &value)
    }
}

enum Keyboard {
    static let escapeKeyCode: CGKeyCode = 53

    /// Posting to another app's event stream is exactly what Accessibility
    /// gates, so Escape is the one control that needs a grant.
    static var isTrusted: Bool { AXIsProcessTrusted() }

    private static var didPrompt = false

    /// Toggling the permission makes macOS restart the app, so prompting on a
    /// timer or at launch turns into an endless loop of dialogs. Ask at most
    /// once per run, and only because the user pressed something that needs it.
    static func requestTrust() {
        guard !didPrompt else { return }
        didPrompt = true
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    static func pressEscape() {
        guard isTrusted else { requestTrust(); return }
        let source = CGEventSource(stateID: .hidSystemState)
        CGEvent(keyboardEventSource: source, virtualKey: escapeKeyCode, keyDown: true)?
            .post(tap: .cghidEventTap)
        CGEvent(keyboardEventSource: source, virtualKey: escapeKeyCode, keyDown: false)?
            .post(tap: .cghidEventTap)
    }

    /// Media keys are not ordinary keystrokes — they travel as NSSystemDefined
    /// events whose payload packs the key code and its up/down state into
    /// `data1`, which is why this cannot go through CGEvent's keyboard API.
    static func postMediaKey(_ key: Int32) {
        guard isTrusted else { requestTrust(); return }
        for pressed in [true, false] {
            let state: Int32 = pressed ? 0xA : 0xB
            let flags = NSEvent.ModifierFlags(rawValue: UInt(state) << 8)
            let data1 = Int((key << 16) | (state << 8))
            guard let event = NSEvent.otherEvent(
                with: .systemDefined, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil,
                subtype: 8, data1: data1, data2: -1)
            else { continue }
            event.cgEvent?.post(tap: .cghidEventTap)
        }
    }
}
