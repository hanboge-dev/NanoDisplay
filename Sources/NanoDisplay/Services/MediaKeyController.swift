import Foundation
import CoreGraphics
import AppKit
import ApplicationServices
import Security
import CryptoKit

/// Per-display snapshot entry for zero-blocking background keyboard brightness routing.
public struct DisplayBrightnessTarget: Equatable {
    public let display: DisplayInfo
    public let bounds: CGRect
    public let usesNativeBrightness: Bool
    public let supportsDDCBrightness: Bool

    public var canControlBrightness: Bool {
        usesNativeBrightness || supportsDDCBrightness
    }

    public init(
        display: DisplayInfo,
        bounds: CGRect,
        usesNativeBrightness: Bool,
        supportsDDCBrightness: Bool
    ) {
        self.display = display
        self.bounds = bounds
        self.usesNativeBrightness = usesNativeBrightness
        self.supportsDDCBrightness = supportsDDCBrightness
    }
}

public enum BrightnessKeyRouteDecision: Equatable {
    case passThroughToMacOS
    case controlSingle(DisplayInfo)
    case controlAllSynced(osdDisplay: DisplayInfo)
}

/// Thread-safe snapshot consumed directly by the background CGEventTap thread so
/// keyboard interception NEVER blocks on MainActor or synchronous CoreAudio queries.
public struct MediaKeyRoutingSnapshot {
    public var enableVolumeKeyControl: Bool = true
    public var enableSDRBrightnessKeyControl: Bool = true
    public var ddcAudioTargetDisplay: DisplayInfo? = nil
    public var targets: [DisplayBrightnessTarget] = []
    public var selectedDisplayID: CGDirectDisplayID? = nil
    public var linkedMultiDisplay: Bool = false
    public var syncedDisplayIDs: Set<CGDirectDisplayID> = []
    public var isMirrorModeActive: Bool = false
    public var mirrorKeyboardPrimaryKey: String = ""

    public init(
        enableVolumeKeyControl: Bool = true,
        enableSDRBrightnessKeyControl: Bool = true,
        ddcAudioTargetDisplay: DisplayInfo? = nil,
        targets: [DisplayBrightnessTarget] = [],
        selectedDisplayID: CGDirectDisplayID? = nil,
        linkedMultiDisplay: Bool = false,
        syncedDisplayIDs: Set<CGDirectDisplayID> = [],
        isMirrorModeActive: Bool = false,
        mirrorKeyboardPrimaryKey: String = ""
    ) {
        self.enableVolumeKeyControl = enableVolumeKeyControl
        self.enableSDRBrightnessKeyControl = enableSDRBrightnessKeyControl
        self.ddcAudioTargetDisplay = ddcAudioTargetDisplay
        self.targets = targets
        self.selectedDisplayID = selectedDisplayID
        self.linkedMultiDisplay = linkedMultiDisplay
        self.syncedDisplayIDs = syncedDisplayIDs
        self.isMirrorModeActive = isMirrorModeActive
        self.mirrorKeyboardPrimaryKey = mirrorKeyboardPrimaryKey
    }
}

@MainActor
public final class MediaKeyController: ObservableObject {
    public static let shared = MediaKeyController()

    @Published public var isAccessibilityGranted: Bool = false
    @Published public var isTapActive: Bool = false

    private let tapLock = NSLock()
    private nonisolated(unsafe) var eventTap: CFMachPort?
    private nonisolated(unsafe) var runLoopSource: CFRunLoopSource?
    private nonisolated(unsafe) var tapRunLoop: CFRunLoop?
    private nonisolated(unsafe) var tapThread: Thread?
    private nonisolated(unsafe) var routingSnapshot = MediaKeyRoutingSnapshot()
    private nonisolated(unsafe) var timeoutReenableTimestamps: [TimeInterval] = []
    private nonisolated(unsafe) var lastBrightnessTriggerTime: TimeInterval = 0
    private nonisolated(unsafe) var lastBrightnessTriggerIsUp: Bool = false
    private nonisolated(unsafe) var lastBrightnessTriggerFromHID: Bool = false
    private var permissionPollTimer: Timer?
    private var isPollingPermissionUncached: Bool = false
    private var activeTrustWatchTimer: Timer?
    private var activeTrustWatchTick: Int = 0
    private var appSwitchObserver: NSObjectProtocol?
    private var isCheckingLiveTrust: Bool = false
    private var isHandlingRevocation: Bool = false
    private var accessibilityChangeObserver: NSObjectProtocol?

    // NX keyType constants from IOKit/hidsystem/ev_keymap.h
    private nonisolated static let nxKeySoundUp: Int32 = 0
    private nonisolated static let nxKeySoundDown: Int32 = 1
    private nonisolated static let nxKeyBrightnessUp: Int32 = 2
    private nonisolated static let nxKeyBrightnessDown: Int32 = 3
    private nonisolated static let nxKeyMute: Int32 = 7

    // Standard macOS external-keyboard brightness virtual keycodes:
    // - F14 (107) / F15 (113): full-size Apple desktop keyboards
    // - 145 (0x91) / 144 (0x90): Apple Magic Keyboard / Mac-mode keyboards in SDR / non-native display setups
    private nonisolated static let kVKF14: Int64 = 107
    private nonisolated static let kVKF15: Int64 = 113
    private nonisolated static let kVKBrightnessDown: Int64 = 145
    private nonisolated static let kVKBrightnessUp: Int64 = 144

    private init() {
        refreshPermissionStatus()
        // Observe macOS Accessibility TCC updates so revoking/deleting NanoDisplay ('-' in System Settings)
        // triggers an immediate zero-cache `--check-ax` check without ever invoking universalAccessAuthWarn.
        accessibilityChangeObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.isTapActive {
                    self.triggerLiveTrustProbe(forceSubprocess: true)
                } else {
                    self.pollPermissionUncachedNow()
                }
            }
        }
    }

    public func updateRoutingSnapshot(_ snapshot: MediaKeyRoutingSnapshot) {
        tapLock.lock()
        routingSnapshot = snapshot
        tapLock.unlock()
    }

    private nonisolated func currentSnapshot() -> MediaKeyRoutingSnapshot {
        tapLock.lock()
        defer { tapLock.unlock() }
        return routingSnapshot
    }

    /// Spawns our own executable with `--check-ax` (4ms, zero AppKit, strictly `preflight=yes` via
    /// `CGPreflightPostEventAccess()`) so we get an authoritative, zero-cache EventTap permission answer
    /// on macOS 14–27 without ever waking `universalAccessAuthWarn` or re-inserting an OFF row into TCC.
    public nonisolated static func checkAccessibilityTrustUncached() -> Bool {
        guard Bundle.main.bundleURL.pathExtension == "app",
              let execURL = Bundle.main.executableURL else {
            return CGPreflightPostEventAccess()
        }
        let proc = Process()
        proc.executableURL = execURL
        proc.arguments = ["--check-ax"]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return CGPreflightPostEventAccess()
        }
    }

    /// Returns a stable cryptographic fingerprint of the running binary's code signature (CDHash via `SecCode`,
    /// falling back to executable SHA-256). Matches across restarts of the exact same build, and changes
    /// whenever the app is upgraded or re-signed.
    public nonisolated static func currentBinaryFingerprint() -> String? {
        var selfCode: SecCode?
        if SecCodeCopySelf([], &selfCode) == errSecSuccess, let code = selfCode {
            var staticCode: SecStaticCode?
            if SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let sCode = staticCode {
                var infoCF: CFDictionary?
                if SecCodeCopySigningInformation(sCode, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF) == errSecSuccess,
                   let info = infoCF as? [String: Any],
                   let cdHash = info[kSecCodeInfoUnique as String] as? Data,
                   !cdHash.isEmpty {
                    return "cdhash:" + cdHash.map { String(format: "%02x", $0) }.joined()
                }
            }
        }
        guard let execURL = Bundle.main.executableURL,
              let data = try? Data(contentsOf: execURL) else {
            return nil
        }
        let digest = SHA256.hash(data: data)
        return "sha256:" + digest.map { String(format: "%02x", $0) }.joined()
    }

    private func recordGrantedBinaryFingerprint() {
        if let fp = Self.currentBinaryFingerprint(), !fp.isEmpty {
            AppSettings.shared.lastGrantedAccessibilityBinaryHash = fp
        }
    }

    public var isSameBinaryPreviouslyGranted: Bool {
        let saved = AppSettings.shared.lastGrantedAccessibilityBinaryHash
        guard !saved.isEmpty, let current = Self.currentBinaryFingerprint() else { return false }
        return saved == current
    }

    public func refreshPermissionStatus() {
        if CGPreflightPostEventAccess() {
            isAccessibilityGranted = true
            recordGrantedBinaryFingerprint()
            UpdateManager.shared.clearPostUpgradePermissionBannerIfGranted(granted: true)
        } else if !isTapActive && !isAccessibilityGranted {
            // Once granted live in this PID, macOS keeps in-process CGPreflightPostEventAccess() cached `false`
            // until restart; revocation is handled authoritatively by our zero-cache `--check-ax` watcher.
            isAccessibilityGranted = false
        }
    }

    /// Runs a single uncached grant check off the main thread.
    /// Because `CGPreflightPostEventAccess()` stays cached `false` inside an already-running process across
    /// a live grant, checking via fresh-PID `--check-ax` detects the grant immediately without touching
    /// `universalAccessAuthWarn`, then activates the tap (or seamlessly recycles PID if in-process cache is stale).
    public func pollPermissionUncachedNow() {
        guard !isAccessibilityGranted, !isPollingPermissionUncached else { return }
        if CGPreflightPostEventAccess() {
            handlePermissionGranted(inProcessCacheTrusted: true)
            return
        }
        isPollingPermissionUncached = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let uncachedTrusted = Self.checkAccessibilityTrustUncached()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isPollingPermissionUncached = false
                if uncachedTrusted {
                    self.handlePermissionGranted(inProcessCacheTrusted: CGPreflightPostEventAccess())
                }
            }
        }
    }

    private func handlePermissionGranted(inProcessCacheTrusted: Bool) {
        permissionPollTimer?.invalidate()
        permissionPollTimer = nil
        isAccessibilityGranted = true
        recordGrantedBinaryFingerprint()
        UpdateManager.shared.clearPostUpgradePermissionBannerIfGranted(granted: true)

        guard AppSettings.shared.enableVolumeKeyControl || AppSettings.shared.enableSDRBrightnessKeyControl else {
            return
        }

        // Try creating the live CGEventTap immediately (works on macOS 27 even if CGPreflightPostEventAccess()
        // is cached false!). Only recycle PID if CGEvent.tapCreate itself fails due to stale CGSConnection cache.
        start(trustConfirmedByProbe: true)
        if !isTapActive && !inProcessCacheTrusted {
            DiagnosticsManager.shared.recordCriticalBreadcrumb(
                category: "permission",
                message: "Accessibility granted via uncached probe while CGSConnection cache stale; recycling PID cleanly"
            )
            let bundleURL = Bundle.main.bundleURL
            if bundleURL.pathExtension == "app" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                    DiagnosticsManager.shared.markCleanExit()
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                    proc.arguments = ["-n", bundleURL.path]
                    proc.standardInput = FileHandle.nullDevice
                    proc.standardOutput = FileHandle.nullDevice
                    proc.standardError = FileHandle.nullDevice
                    try? proc.run()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        NSApplication.shared.terminate(nil)
                    }
                }
            }
        }
    }

    public func requestAccessibilityPermission() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        refreshPermissionStatus()
        startPermissionWatch()
    }

    public func openAccessibilitySettings() {
        if !isAccessibilityGranted {
            // If this EXACT binary (matching CDHash) previously held Accessibility permission, there is NO stale
            // old-version signature in TCC — preserve any existing System Settings row (do NOT reset TCC) while
            // still showing the lightweight "开启或拖入" floating card so BOTH toggle-OFF and '-' delete work in 1 step.
            if isSameBinaryPreviouslyGranted && !UpdateManager.shared.needsPostUpgradeAccessibilityReauth {
                openAccessibilitySettingsDirectly(canToggleExistingSwitch: true)
                return
            }
            // Fresh install or upgraded/rebuilt binary: clear any stale old-version TCC entry first so
            // dragging the new binary into System Settings never silently no-ops.
            resetStalePermissionAndOpenSettings()
            return
        }
        openAccessibilitySettingsDirectly(canToggleExistingSwitch: true)
    }

    private func openAccessibilitySettingsDirectly(canToggleExistingSwitch: Bool) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        startPermissionWatch()
        AccessibilityGuideHUDController.shared.show(
            isPostUpgrade: UpdateManager.shared.needsPostUpgradeAccessibilityReauth,
            canToggleExistingSwitch: canToggleExistingSwitch
        )
    }

    /// Resets ONLY NanoDisplay's own stale TCC Accessibility entry via Apple's official `/usr/bin/tccutil`,
    /// then opens System Settings directly alongside our floating drag-helper HUD (no redundant macOS alert popup).
    public func resetStalePermissionAndOpenSettings() {
        let bundleID = Bundle.main.bundleIdentifier ?? "local.nanodisplay.app"
        DiagnosticsManager.shared.recordBreadcrumb(category: "permission", message: "Resetting stale TCC entry for \(bundleID)")

        DispatchQueue.global(qos: .userInitiated).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            proc.arguments = ["reset", "Accessibility", bundleID]
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            try? proc.run()
            proc.waitUntilExit()

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                Task { @MainActor in
                    self.openAccessibilitySettingsDirectly(canToggleExistingSwitch: false)
                }
            }
        }
    }

    /// Reveals NanoDisplay.app in Finder so the user can drag it directly into System Settings if needed.
    public func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    private func startPermissionWatch() {
        permissionPollTimer?.invalidate()
        permissionPollTimer = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self else { timer.invalidate(); return }
                if self.isAccessibilityGranted {
                    timer.invalidate()
                    self.permissionPollTimer = nil
                    return
                }
                self.pollPermissionUncachedNow()
            }
        }
    }

    public func syncWithSettings() {
        let shouldRun = AppSettings.shared.enableVolumeKeyControl || AppSettings.shared.enableSDRBrightnessKeyControl
        AppState.shared.updateMediaKeyRoutingSnapshot()
        if shouldRun {
            start()
        } else {
            stop()
        }
    }

    public func start(trustConfirmedByProbe: Bool = false) {
        tapLock.lock()
        if let existingTap = eventTap {
            CGEvent.tapEnable(tap: existingTap, enable: true)
            tapLock.unlock()
            isTapActive = true
            return
        }
        tapLock.unlock()

        if !trustConfirmedByProbe {
            refreshPermissionStatus()
        }
        guard isAccessibilityGranted else {
            isTapActive = false
            startPermissionWatch()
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

            if type == .tapDisabledByUserInput {
                controller.handleTapDisabled(byUserInput: true)
                return Unmanaged.passUnretained(cgEvent)
            }

            if type == .tapDisabledByTimeout {
                controller.handleTapDisabled(byUserInput: false)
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
            DiagnosticsManager.shared.recordBreadcrumb(category: "eventTap", message: "CGEvent.tapCreate returned nil")
            return
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            isTapActive = false
            return
        }

        // Run the CGEventTap on a dedicated high-priority background thread RunLoop so main-thread UI/display work
        // can NEVER stall system-wide keyboard input!
        tapLock.lock()
        self.eventTap = tap
        self.runLoopSource = source
        tapLock.unlock()

        let readySem = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            guard let self else {
                readySem.signal()
                return
            }
            let rl = CFRunLoopGetCurrent()
            self.tapLock.lock()
            let activeTap = self.eventTap
            let activeSource = self.runLoopSource
            self.tapRunLoop = rl
            self.tapLock.unlock()

            if let activeSource, let activeTap {
                CFRunLoopAddSource(rl, activeSource, .commonModes)
                CGEvent.tapEnable(tap: activeTap, enable: true)
            }
            readySem.signal()
            CFRunLoopRun()
        }
        thread.name = "local.nanodisplay.eventTap"
        thread.qualityOfService = .userInteractive

        tapLock.lock()
        self.tapThread = thread
        tapLock.unlock()

        thread.start()
        _ = readySem.wait(timeout: .now() + 1.0)
        isTapActive = true
        startActiveTrustWatch()
        DiagnosticsManager.shared.recordCriticalBreadcrumb(category: "eventTap", message: "CGEventTap started on dedicated background RunLoop")
    }

    /// Uncached live revocation probe that works reliably across macOS 14 Sonoma, 15 Sequoia, 26, and 27:
    /// - Inside an already-running process, `AXIsProcessTrusted()` stays cached `true` after the user clicks
    ///   '-' or toggles OFF in System Settings, and `AXUIElementCopyAttributeValue` also continues succeeding on Sonoma.
    /// - Calling `CGEvent.tapCreate` while revoked would re-insert a disabled (OFF) entry into System Settings.
    /// - Spawning our own executable with `--check-ax` (which ONLY calls `AXIsProcessTrusted()` and exits in ~4ms,
    ///   without initializing AppKit) runs in a fresh PID with zero stale TCC cache and strictly `preflight=yes`,
    ///   so it catches revocation immediately on every macOS version with ZERO TCC re-insertion side-effects!
    private nonisolated static func isLiveEventTapPermitted(runSubprocessProbe: Bool) -> Bool {
        guard runSubprocessProbe else {
            return true
        }
        return checkAccessibilityTrustUncached()
    }

    /// Watches live permission status while the CGEventTap is active.
    /// - When System Settings is frontmost (where the user can click '-' or toggle OFF), runs the 4ms
    ///   fresh-PID `--check-ax` probe every 0.35s so revocation is caught immediately on macOS 14–27.
    /// - Also runs one immediate check whenever the user switches apps away from System Settings.
    /// - Runs a low-frequency fallback check every ~5.25s while System Settings is not frontmost.
    private func startActiveTrustWatch() {
        activeTrustWatchTimer?.invalidate()
        if let obs = appSwitchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            appSwitchObserver = nil
        }
        activeTrustWatchTick = 0

        appSwitchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.triggerLiveTrustProbe(forceSubprocess: true)
            }
        }

        activeTrustWatchTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] timer in
            Task { @MainActor [weak self] in
                guard let self else { timer.invalidate(); return }
                guard self.isTapActive, !self.isHandlingRevocation else {
                    timer.invalidate()
                    self.activeTrustWatchTimer = nil
                    return
                }
                self.activeTrustWatchTick += 1
                let isSettingsFront = (NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences")
                let runSubprocess = isSettingsFront || (self.activeTrustWatchTick % 15 == 0)
                self.triggerLiveTrustProbe(forceSubprocess: runSubprocess)
            }
        }
    }

    private func triggerLiveTrustProbe(forceSubprocess: Bool) {
        guard isTapActive, !isHandlingRevocation, !isCheckingLiveTrust else { return }
        isCheckingLiveTrust = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let stillPermitted = Self.isLiveEventTapPermitted(runSubprocessProbe: forceSubprocess)
            Task { @MainActor [weak self] in
                self?.isCheckingLiveTrust = false
            }
            if !stillPermitted {
                self?.immediatelyInvalidateTapOnRevocation()
            }
        }
    }

    private nonisolated func immediatelyInvalidateTapOnRevocation() {
        tapLock.lock()
        let tap = eventTap
        tapLock.unlock()
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        Task { @MainActor [weak self] in
            guard let self, !self.isHandlingRevocation else { return }
            self.isHandlingRevocation = true
            self.isAccessibilityGranted = false
            DiagnosticsManager.shared.recordCriticalBreadcrumb(
                category: "eventTap",
                message: "Accessibility revoked while CGEventTap active; releasing WindowServer connection cleanly"
            )
            self.stop()

            // On macOS 27, revoking an active .defaultTap leaves WindowServer's existing CGSConnection
            // flagging "Sender is prohibited from synthesizing events" until the old PID exits.
            // Cleanly relaunch into a fresh PID (which starts without an active tap) so input never freezes.
            let bundleURL = Bundle.main.bundleURL
            if bundleURL.pathExtension == "app" {
                DiagnosticsManager.shared.markCleanExit()
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                proc.arguments = ["-n", bundleURL.path]
                proc.standardInput = FileHandle.nullDevice
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
                try? proc.run()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    NSApplication.shared.terminate(nil)
                }
            } else {
                self.isHandlingRevocation = false
                if AppSettings.shared.enableVolumeKeyControl || AppSettings.shared.enableSDRBrightnessKeyControl {
                    self.startPermissionWatch()
                }
            }
        }
    }

    public func stop() {
        activeTrustWatchTimer?.invalidate()
        activeTrustWatchTimer = nil
        if let obs = appSwitchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            appSwitchObserver = nil
        }
        isCheckingLiveTrust = false

        tapLock.lock()
        let tap = eventTap
        let source = runLoopSource
        let rl = tapRunLoop
        eventTap = nil
        runLoopSource = nil
        tapRunLoop = nil
        tapThread = nil
        tapLock.unlock()

        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let rl {
            CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue) {
                if let source {
                    CFRunLoopRemoveSource(rl, source, .commonModes)
                }
                CFRunLoopStop(rl)
            }
            CFRunLoopWakeUp(rl)
        }
        isTapActive = false
    }

    private nonisolated func handleTapDisabled(byUserInput: Bool) {
        if byUserInput {
            // System explicitly disabled tap -> tear down cleanly on MainActor without calling AXIsProcessTrusted()
            Task { @MainActor [weak self] in
                guard let self else { return }
                DiagnosticsManager.shared.recordBreadcrumb(
                    category: "eventTap",
                    message: "CGEventTap disabled by user input; stopping cleanly"
                )
                self.stop()
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    let stillPermitted = Self.checkAccessibilityTrustUncached()
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.isAccessibilityGranted = stillPermitted
                        if !stillPermitted && (AppSettings.shared.enableVolumeKeyControl || AppSettings.shared.enableSDRBrightnessKeyControl) {
                            self.startPermissionWatch()
                        }
                    }
                }
            }
            return
        }

        // Timeout while still trusted: rate-limit re-enables (max 3 per 10s) so we can never spin WindowServer
        let now = Date().timeIntervalSinceReferenceDate
        tapLock.lock()
        timeoutReenableTimestamps = timeoutReenableTimestamps.filter { now - $0 < 10.0 }
        let allowReenable = timeoutReenableTimestamps.count < 3
        if allowReenable {
            timeoutReenableTimestamps.append(now)
        }
        let tap = eventTap
        tapLock.unlock()

        if allowReenable, let tap {
            CGEvent.tapEnable(tap: tap, enable: true)
            DiagnosticsManager.shared.recordBreadcrumb(category: "eventTap", message: "CGEventTap timed out; re-enabled safely")
        } else {
            DiagnosticsManager.shared.recordBreadcrumb(category: "eventTap", message: "CGEventTap repeated timeouts; stopping for safety")
            Task { @MainActor [weak self] in
                self?.stop()
            }
        }
    }

    /// Handles F14/F15 (107/113) and Apple/HID Brightness Down/Up (145/144) on the background eventTap thread.
    private nonisolated func handleFunctionBrightnessKey(_ cgEvent: CGEvent, isKeyDown: Bool) -> Bool {
        let keyCode = cgEvent.getIntegerValueField(.keyboardEventKeycode)
        let isUp: Bool
        switch keyCode {
        case Self.kVKF14, Self.kVKBrightnessDown:
            isUp = false
        case Self.kVKF15, Self.kVKBrightnessUp:
            isUp = true
        default:
            return false
        }

        let flags = cgEvent.flags
        // Ignore if user pressed Cmd/Ctrl+F14/F15 for another app shortcut
        if flags.contains(.maskCommand) || flags.contains(.maskControl) {
            return false
        }

        let fineStep = flags.contains(.maskAlternate) && flags.contains(.maskShift)
        let segmentDelta: Double = fineStep ? 0.25 : 1.0

        return routeBrightnessKey(isUp: isUp, isKeyDown: isKeyDown, segmentDelta: segmentDelta, fromHIDKeyCode: true)
    }

    /// Returns true if the event was handled and should be swallowed (executes strictly off main thread).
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

        switch keyCode {
        case Self.nxKeySoundUp, Self.nxKeySoundDown, Self.nxKeyMute:
            let snap = currentSnapshot()
            guard snap.enableVolumeKeyControl, let target = snap.ddcAudioTargetDisplay else {
                return false // Pass through to native macOS volume (AirPods / Mac mini speaker)
            }
            if isKeyDown {
                if keyCode == Self.nxKeyMute {
                    Task { @MainActor in
                        AppState.shared.toggleMuteWithOSD(for: target)
                    }
                } else {
                    let delta = (keyCode == Self.nxKeySoundUp) ? segmentDelta : -segmentDelta
                    Task { @MainActor in
                        AppState.shared.adjustVolumeBySegmentWithOSD(for: target, segmentDelta: delta)
                    }
                }
            }
            return true

        case Self.nxKeyBrightnessUp, Self.nxKeyBrightnessDown:
            return routeBrightnessKey(
                isUp: keyCode == Self.nxKeyBrightnessUp,
                isKeyDown: isKeyDown,
                segmentDelta: segmentDelta,
                fromHIDKeyCode: false
            )

        default:
            return false
        }
    }

    /// Pure, thread-safe brightness key routing logic covering single-display,
    /// multi-display synced, extended follow-mouse, and mirror primary/secondary modes.
    public nonisolated static func resolveBrightnessKeyRoute(
        snapshot: MediaKeyRoutingSnapshot,
        mouseLocation: CGPoint?
    ) -> BrightnessKeyRouteDecision {
        guard snapshot.enableSDRBrightnessKeyControl, !snapshot.targets.isEmpty else {
            return .passThroughToMacOS
        }

        let selectedTarget = snapshot.targets.first(where: { $0.display.id == snapshot.selectedDisplayID })
        let cursorTarget: DisplayBrightnessTarget = {
            if let loc = mouseLocation,
               let hit = snapshot.targets.first(where: { $0.bounds.contains(loc) }) {
                return hit
            }
            return selectedTarget ?? snapshot.targets[0]
        }()

        // 1. Multi-display Synced (2+ displays participating in sync group):
        // In Extended mode, if the cursor is on a display NOT in the sync group, control ONLY that independent display.
        if snapshot.linkedMultiDisplay && snapshot.targets.count > 1 {
            let activeSyncIDs = snapshot.syncedDisplayIDs.isEmpty
                ? Set(snapshot.targets.map(\.display.id))
                : snapshot.syncedDisplayIDs
            let syncedTargets = snapshot.targets.filter { activeSyncIDs.contains($0.display.id) }
            let cursorInSyncGroup = snapshot.isMirrorModeActive || activeSyncIDs.contains(cursorTarget.display.id)

            if syncedTargets.count >= 2 && cursorInSyncGroup {
                let hasControllableExternal = syncedTargets.contains { !$0.display.isBuiltin && $0.canControlBrightness }
                let controllableCount = syncedTargets.filter(\.canControlBrightness).count
                guard hasControllableExternal || controllableCount > 1 else {
                    return .passThroughToMacOS
                }
                let osdHost = activeSyncIDs.contains(cursorTarget.display.id) ? cursorTarget.display : syncedTargets[0].display
                return .controlAllSynced(osdDisplay: osdHost)
            }
        }

        // 2. Single display: pass through built-in screen to macOS; intercept controllable external display.
        if snapshot.targets.count == 1 {
            let sole = snapshot.targets[0]
            if sole.display.isBuiltin || !sole.canControlBrightness {
                return .passThroughToMacOS
            }
            return .controlSingle(sole.display)
        }

        // 3. Multi-display Independent — Mirror Mode:
        // All mirrored screens share one coordinate space, so keyboard brightness keys control ONLY
        // the user's single designated primary display (leaving all other N screens for manual slider control).
        if snapshot.isMirrorModeActive {
            let mirrorPrimary = snapshot.targets.first(where: {
                !snapshot.mirrorKeyboardPrimaryKey.isEmpty && $0.display.persistentKey == snapshot.mirrorKeyboardPrimaryKey
            })
                ?? snapshot.targets.first(where: { $0.display.isMain })
                ?? snapshot.targets[0]

            if mirrorPrimary.display.isBuiltin || !mirrorPrimary.canControlBrightness {
                return .passThroughToMacOS
            }
            return .controlSingle(mirrorPrimary.display)
        }

        // 4. Multi-display Independent — Extended Mode:
        // Follow the display under the mouse cursor. Built-in MacBook screen passes straight through to macOS.
        if cursorTarget.display.isBuiltin || !cursorTarget.canControlBrightness {
            return .passThroughToMacOS
        }
        return .controlSingle(cursorTarget.display)
    }

    private nonisolated func routeBrightnessKey(
        isUp: Bool,
        isKeyDown: Bool,
        segmentDelta: Double,
        fromHIDKeyCode: Bool
    ) -> Bool {
        let snap = currentSnapshot()
        let mouseLocation = CGEvent(source: nil)?.location
        let decision = Self.resolveBrightnessKeyRoute(snapshot: snap, mouseLocation: mouseLocation)

        switch decision {
        case .passThroughToMacOS:
            return false
        case .controlSingle(let target):
            if isKeyDown {
                guard shouldDispatchBrightnessStep(isUp: isUp, fromHIDKeyCode: fromHIDKeyCode) else {
                    return true
                }
                let delta = isUp ? segmentDelta : -segmentDelta
                Task { @MainActor in
                    AppState.shared.adjustBrightnessBySegmentWithOSD(for: target, segmentDelta: delta, propagateLinked: false)
                }
            }
            return true
        case .controlAllSynced(let osdDisplay):
            if isKeyDown {
                guard shouldDispatchBrightnessStep(isUp: isUp, fromHIDKeyCode: fromHIDKeyCode) else {
                    return true
                }
                let delta = isUp ? segmentDelta : -segmentDelta
                Task { @MainActor in
                    AppState.shared.adjustBrightnessBySegmentWithOSD(for: osdDisplay, segmentDelta: delta, propagateLinked: true)
                }
            }
            return true
        }
    }

    /// Deduplicates hardware keyboards that emit BOTH a virtual keyCode (144/145/107/113) AND an
    /// NX_SYSDEFINED brightness event within 50ms for a single physical press, while preserving key-repeat.
    private nonisolated func shouldDispatchBrightnessStep(isUp: Bool, fromHIDKeyCode: Bool) -> Bool {
        let now = Date().timeIntervalSinceReferenceDate
        tapLock.lock()
        defer { tapLock.unlock() }
        if fromHIDKeyCode != lastBrightnessTriggerFromHID
            && isUp == lastBrightnessTriggerIsUp
            && (now - lastBrightnessTriggerTime) < 0.05 {
            return false
        }
        lastBrightnessTriggerTime = now
        lastBrightnessTriggerIsUp = isUp
        lastBrightnessTriggerFromHID = fromHIDKeyCode
        return true
    }
}
