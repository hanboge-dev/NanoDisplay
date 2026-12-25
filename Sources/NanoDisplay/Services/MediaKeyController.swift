import Foundation
import CoreGraphics
import AppKit
import ApplicationServices

@MainActor
public final class MediaKeyController: ObservableObject {
    public static let shared = MediaKeyController()

    @Published public var isAccessibilityGranted: Bool = false
    @Published public var isTapActive: Bool = false

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var permissionPollTimer: Timer?

    // NX keyType constants from IOKit/hidsystem/ev_keymap.h
    private static let nxKeySoundUp: Int32 = 0
    private static let nxKeySoundDown: Int32 = 1
    private static let nxKeyBrightnessUp: Int32 = 2
    private static let nxKeyBrightnessDown: Int32 = 3
    private static let nxKeyMute: Int32 = 7

    // Standard macOS external-keyboard brightness virtual keycodes (F14 = Brightness Down, F15 = Brightness Up)
    private nonisolated static let kVKF14: Int64 = 107
    private nonisolated static let kVKF15: Int64 = 113

    private init() {
        refreshPermissionStatus()
    }

    public func refreshPermissionStatus() {
        isAccessibilityGranted = AXIsProcessTrusted()
    }

    public func requestAccessibilityPermission() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        refreshPermissionStatus()
        startPermissionWatch()
    }

    public func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        startPermissionWatch()
    }

    private func startPermissionWatch() {
        permissionPollTimer?.invalidate()
        permissionPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self else { timer.invalidate(); return }
                self.refreshPermissionStatus()
                if self.isAccessibilityGranted {
                    timer.invalidate()
                    self.permissionPollTimer = nil
                    if AppSettings.shared.enableVolumeKeyControl || AppSettings.shared.enableSDRBrightnessKeyControl {
                        self.start()
                    }
                }
            }
        }
    }

    public func syncWithSettings() {
        let shouldRun = AppSettings.shared.enableVolumeKeyControl || AppSettings.shared.enableSDRBrightnessKeyControl
        if shouldRun {
            start()
        } else {
            stop()
        }
    }

    public func start() {
        refreshPermissionStatus()
        guard isAccessibilityGranted else {
            isTapActive = false
            startPermissionWatch()
            return
        }
        if eventTap != nil {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            isTapActive = true
            return
        }

        // Listen to NX_SYSDEFINED (media keys) + keyDown/keyUp (F14/F15 desktop keyboard brightness keys)
        let fullMask: CGEventMask = (1 << 14)
            | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
        let fallbackMask: CGEventMask = (1 << 14)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        let callback: CGEventTapCallBack = { _, type, cgEvent, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(cgEvent) }
            let controller = Unmanaged<MediaKeyController>.fromOpaque(userInfo).takeUnretainedValue()

            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = controller.eventTap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
                return Unmanaged.passUnretained(cgEvent)
            }

            if type == .keyDown || type == .keyUp {
                if controller.handleFunctionBrightnessKey(cgEvent, isKeyDown: type == .keyDown) {
                    return nil
                }
                return Unmanaged.passUnretained(cgEvent)
            }

            if controller.handleSystemDefinedEvent(cgEvent) {
                return nil // Swallow event so macOS does not show native HUD/disabled icon
            }
            return Unmanaged.passUnretained(cgEvent)
        }

        let createdTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: fullMask,
            callback: callback,
            userInfo: refcon
        ) ?? CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: fallbackMask,
            callback: callback,
            userInfo: refcon
        )

        guard let tap = createdTap else {
            isTapActive = false
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.eventTap = tap
        self.runLoopSource = source
        self.isTapActive = true
    }

    public func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
        isTapActive = false
    }

    /// Handles F14 (Brightness Down) / F15 (Brightness Up) sent by desktop / third-party keyboards on macOS.
    private nonisolated func handleFunctionBrightnessKey(_ cgEvent: CGEvent, isKeyDown: Bool) -> Bool {
        let keyCode = cgEvent.getIntegerValueField(.keyboardEventKeycode)
        guard keyCode == Self.kVKF14 || keyCode == Self.kVKF15 else { return false }

        let flags = cgEvent.flags
        // Ignore if user pressed Cmd/Ctrl+F14/F15 for another app shortcut
        if flags.contains(.maskCommand) || flags.contains(.maskControl) {
            return false
        }

        let fineStep = flags.contains(.maskAlternate) && flags.contains(.maskShift)
        let segmentDelta: Double = fineStep ? 0.25 : 1.0
        let isUp = (keyCode == Self.kVKF15)

        return MainActor.assumeIsolated {
            handleBrightnessKeyOnMain(isUp: isUp, isKeyDown: isKeyDown, segmentDelta: segmentDelta)
        }
    }

    /// Returns true if the event was handled and should be swallowed.
    private nonisolated func handleSystemDefinedEvent(_ cgEvent: CGEvent) -> Bool {
        guard let nsEvent = NSEvent(cgEvent: cgEvent),
              nsEvent.type == .systemDefined,
              nsEvent.subtype.rawValue == 8 else {
            return false
        }

        let data1 = nsEvent.data1
        let keyCode = Int32((data1 & 0xFFFF0000) >> 16)
        let keyFlags = data1 & 0x0000FFFF
        let keyState = (keyFlags & 0xFF00) >> 8
        let isKeyDown = (keyState == 0x0A)
        let isKeyUp = (keyState == 0x0B)
        guard isKeyDown || isKeyUp else { return false }

        let flags = cgEvent.flags
        let fineStep = flags.contains(.maskAlternate) && flags.contains(.maskShift)
        let segmentDelta: Double = fineStep ? 0.25 : 1.0

        // Quick check on MainActor (run loop callback is already on Main thread!)
        return MainActor.assumeIsolated {
            switch keyCode {
            case Self.nxKeySoundUp, Self.nxKeySoundDown, Self.nxKeyMute:
                guard AppSettings.shared.enableVolumeKeyControl else { return false }
                guard let target = CoreAudioMonitor.shared.ddcAudioTargetDisplay(from: AppState.shared.displays) else {
                    return false // Pass through to native macOS volume (e.g. AirPods / Mac mini speaker)
                }
                if isKeyDown {
                    if keyCode == Self.nxKeyMute {
                        AppState.shared.toggleMuteWithOSD(for: target)
                    } else {
                        let delta = (keyCode == Self.nxKeySoundUp) ? segmentDelta : -segmentDelta
                        AppState.shared.adjustVolumeBySegmentWithOSD(for: target, segmentDelta: delta)
                    }
                }
                return true

            case Self.nxKeyBrightnessUp, Self.nxKeyBrightnessDown:
                return handleBrightnessKeyOnMain(
                    isUp: keyCode == Self.nxKeyBrightnessUp,
                    isKeyDown: isKeyDown,
                    segmentDelta: segmentDelta
                )

            default:
                return false
            }
        }
    }

    private func handleBrightnessKeyOnMain(isUp: Bool, isKeyDown: Bool, segmentDelta: Double) -> Bool {
        guard AppSettings.shared.enableSDRBrightnessKeyControl else { return false }
        guard let target = AppState.shared.selectedDisplay, !target.isBuiltin else { return false }

        if NativeBrightnessController.shared.canChangeBrightness(displayID: target.id) {
            let linkedMulti = AppSettings.shared.syncAllDisplays && AppState.shared.displays.count > 1
            // Only intercept native HDR brightness keys when multi-display linking is active;
            // on single display, let native macOS / Logi Options+ drive brightness smoothly,
            // and AppState's 0% blackout watcher turns the display pitch black the instant it reaches 0%.
            guard linkedMulti else {
                return false
            }
            if isKeyDown {
                let delta = isUp ? segmentDelta : -segmentDelta
                AppState.shared.adjustBrightnessBySegmentWithOSD(for: target, segmentDelta: delta)
            }
            return true
        }

        let st = AppState.shared.ddcState(for: target.id)
        guard st.brightness.supported else { return false }
        if isKeyDown {
            let delta = isUp ? segmentDelta : -segmentDelta
            AppState.shared.adjustBrightnessBySegmentWithOSD(for: target, segmentDelta: delta)
        }
        return true
    }
}
