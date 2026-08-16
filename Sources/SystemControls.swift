import AppKit
import CoreAudio

/// Taking over the Touch Bar means taking responsibility for the controls it
/// displaced. Each one here talks to the lowest-level API that does the job
/// without asking the user for a permission grant — only Escape needs one,
/// because synthesising a keystroke is the only way to deliver it.

enum Brightness {
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private static let handle: UnsafeMutableRawPointer? = dlopen(
        "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)

    private static let readBrightness: Get? = handle
        .flatMap { dlsym($0, "DisplayServicesGetBrightness") }
        .map { unsafeBitCast($0, to: Get.self) }

    private static let writeBrightness: Set? = handle
        .flatMap { dlsym($0, "DisplayServicesSetBrightness") }
        .map { unsafeBitCast($0, to: Set.self) }

    static var isAvailable: Bool { readBrightness != nil && writeBrightness != nil }

    static func step(_ delta: Float) {
        guard let readBrightness, let writeBrightness else { return }
        let display = CGMainDisplayID()
        var current: Float = 0
        guard readBrightness(display, &current) == 0 else { return }
        _ = writeBrightness(display, min(max(current + delta, 0), 1))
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

    static func requestTrust() {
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
}
