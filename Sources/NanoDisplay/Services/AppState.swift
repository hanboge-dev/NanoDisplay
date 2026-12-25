import Foundation
import CoreGraphics
import CoreAudio
import Combine

@MainActor
public final class AppState: ObservableObject {
    public static let shared = AppState()

    @Published public var displays: [DisplayInfo] = []
    @Published public var selectedDisplayID: CGDirectDisplayID?
    @Published public var ddcStates: [CGDirectDisplayID: DisplayDDCState] = [:]
    @Published public var overrideSummaries: [CGDirectDisplayID: OverrideFileSummary] = [:]

    // Unified Smart Audio State (automatically switches between System CoreAudio & Display DDC)
    @Published public var audioOutputDevices: [CoreAudioMonitor.OutputDeviceInfo] = []
    /// Honest actual volume percentage (0..effectiveVolumeMax, e.g. 0..50 when capped at 50%).
    @Published public var smartVolume: Int = 50
    @Published public var smartMuted: Bool = false
    @Published public var smartAudioDeviceName: String = ""
    @Published public var smartAudioUsingDisplayDDC: Bool = false
    @Published public var smartAudioAvailable: Bool = false

    // Safe mode-switch confirmation banner
    @Published public var pendingRevertDisplayID: CGDirectDisplayID?
    @Published public var pendingRevertPreviousMode: DisplayModeItem?
    @Published public var revertCountdownSeconds: Int = 0

    // Toast / feedback message
    @Published public var statusBanner: (message: String, isError: Bool)?

    private var revertTimer: Timer?
    private var ddcDebounceWorkItems: [String: DispatchWorkItem] = [:]
    private var liveBrightnessSyncTimer: Timer?
    private var deepDimmingWatchTimer: Timer?
    private var lastLocalBrightnessWriteTime: Date = .distantPast
    private var lastLocalVolumeWriteTime: Date = .distantPast
    private var lastVolumeSegments: Double? = nil
    private var lastBrightnessSegments: Double? = nil
    private var ddcRetryWorkItem: DispatchWorkItem?
    public var onLayoutAffectingStateChanged: (() -> Void)?
    public var onDisplayTransitionStarted: ((TimeInterval) -> Void)?

    private init() {
        refreshDisplays(readDDC: true)
        updateDeepDimmingWatcher()
        DisplayManager.shared.startObservingReconfiguration { [weak self] in
            Task { @MainActor in
                DDCController.shared.invalidateCache()
                self?.refreshDisplays(readDDC: true)
                self?.checkDeepDimmingOverlayNow()
            }
        }
    }

    public var selectedDisplay: DisplayInfo? {
        if let id = selectedDisplayID, let found = displays.first(where: { $0.id == id }) {
            return found
        }
        return displays.first
    }

    public func ddcState(for displayID: CGDirectDisplayID) -> DisplayDDCState {
        ddcStates[displayID] ?? DisplayDDCState()
    }

    public func overrideSummary(for displayID: CGDirectDisplayID) -> OverrideFileSummary? {
        overrideSummaries[displayID]
    }

    public func refreshDisplays(readDDC: Bool = false) {
        let fresh = DisplayManager.shared.fetchOnlineDisplays()
        self.displays = fresh

        if let currentID = selectedDisplayID, fresh.contains(where: { $0.id == currentID }) {
            // keep selection
        } else {
            self.selectedDisplayID = fresh.first?.id
        }

        for display in fresh {
            overrideSummaries[display.id] = HiDPIOverrideManager.shared.readOverrideSummary(for: display)
            if readDDC {
                refreshDDC(for: display)
            }
        }
        refreshAudioDevices()
    }

    public func refreshAudioDevices() {
        audioOutputDevices = CoreAudioMonitor.shared.listOutputDevices()
        syncSmartAudioNow()
    }

    public func selectAudioOutputDevice(_ deviceID: AudioDeviceID) {
        if CoreAudioMonitor.shared.setDefaultOutputDevice(deviceID) {
            refreshAudioDevices()
            if let dev = audioOutputDevices.first(where: { $0.id == deviceID }) {
                showBanner("已切换音频输出至 \(dev.name)", isError: false)
            }
        }
    }

    public func refreshDDC(for display: DisplayInfo, allowTransientRetry: Bool = true) {
        let previous = ddcStates[display.id]
        var current = previous ?? DisplayDDCState()
        current.isLoading = true
        current.statusMessage = "正在读取显示器硬件参数"
        ddcStates[display.id] = current

        DDCController.shared.readAllControls(for: display) { [weak self] fresh in
            guard let self else { return }
            var merged = fresh
            var missedKnownChannel = false

            // Preserve known DDC capabilities if monitor was momentarily busy during HDR/mode handshake
            if let prev = previous {
                if !merged.inputSourceSupported && prev.inputSourceSupported {
                    merged.inputSourceSupported = prev.inputSourceSupported
                    merged.currentInputSource = prev.currentInputSource
                    missedKnownChannel = true
                }
                if !merged.volume.supported && prev.volume.supported {
                    merged.volume = prev.volume
                    merged.isMuted = prev.isMuted
                    merged.muteSupported = prev.muteSupported
                    missedKnownChannel = true
                }
                if !merged.brightness.supported && prev.brightness.supported && !merged.isHDRActive {
                    merged.brightness = prev.brightness
                    merged.brightnessSource = prev.brightnessSource
                    missedKnownChannel = true
                }
                if !merged.isAvailable && prev.isAvailable {
                    merged.isAvailable = true
                }
            }

            self.ddcStates[display.id] = merged
            self.syncSmartAudioNow()
            self.onLayoutAffectingStateChanged?()

            if missedKnownChannel && allowTransientRetry {
                self.ddcRetryWorkItem?.cancel()
                let retry = DispatchWorkItem { [weak self] in
                    self?.refreshDDC(for: display, allowTransientRetry: false)
                }
                self.ddcRetryWorkItem = retry
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: retry)
            }
        }
    }

    public func setHDREnabled(for display: DisplayInfo, enabled: Bool) {
        onDisplayTransitionStarted?(2.4)
        let targets: [DisplayInfo] = AppSettings.shared.syncAllDisplays
            ? displays.filter { NativeBrightnessController.shared.supportsHDR(displayID: $0.id) }
            : [display]

        var anyApplied = false
        for target in targets {
            if NativeBrightnessController.shared.setHDREnabled(displayID: target.id, enabled: enabled) {
                anyApplied = true
                var st = ddcStates[target.id] ?? DisplayDDCState()
                st.isHDRActive = enabled
                st.contrastLockedByHDR = enabled
                ddcStates[target.id] = st
            }
        }
        guard anyApplied else {
            showBanner("当前显示器不支持切换 HDR", isError: true)
            return
        }
        onLayoutAffectingStateChanged?()

        // First refresh native HDR/modes quickly, then refresh DDC after monitor finishes HDR handshake
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
            self?.refreshDisplays(readDDC: false)
            self?.syncNativeBrightnessNow()
            self?.onLayoutAffectingStateChanged?()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            guard let self else { return }
            for target in targets {
                if let fresh = self.displays.first(where: { $0.id == target.id }) {
                    self.refreshDDC(for: fresh, allowTransientRetry: true)
                }
            }
        }
    }

    public func refreshOverrideSummary(for display: DisplayInfo) {
        overrideSummaries[display.id] = HiDPIOverrideManager.shared.readOverrideSummary(for: display)
    }

    // MARK: - Resolution Switching

    public func switchMode(display: DisplayInfo, to mode: DisplayModeItem) {
        if mode.isCurrent { return }
        onDisplayTransitionStarted?(1.4)
        let previous = display.currentMode
        let ok = DisplayManager.shared.switchDisplay(display.id, to: mode)
        if !ok {
            showBanner("切换分辨率失败：系统拒绝了 \(mode.resolutionLabel)", isError: true)
            return
        }

        refreshDisplays(readDDC: false)

        // Verify macOS actually applied the mode (some async modesets settle within ~150ms)
        let appliedImmediately = displays.first(where: { $0.id == display.id })?.currentMode?.ioModeID == mode.ioModeID
        if !appliedImmediately {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.refreshDisplays(readDDC: false)
            }
        }

        if AppSettings.shared.confirmModeSwitch, let previous, previous.ioModeID != mode.ioModeID {
            startRevertCountdown(displayID: display.id, previousMode: previous)
        } else {
            showBanner("已切换至 \(mode.resolutionLabel) (\(mode.isHiDPI ? "HiDPI" : "LoDPI")) · \(mode.refreshLabel)", isError: false)
        }
    }

    private func startRevertCountdown(displayID: CGDirectDisplayID, previousMode: DisplayModeItem) {
        revertTimer?.invalidate()
        pendingRevertDisplayID = displayID
        pendingRevertPreviousMode = previousMode
        revertCountdownSeconds = 15

        revertTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.revertCountdownSeconds > 1 {
                    self.revertCountdownSeconds -= 1
                } else {
                    self.revertPendingModeSwitch()
                }
            }
        }
    }

    public func confirmPendingModeSwitch() {
        revertTimer?.invalidate()
        revertTimer = nil
        pendingRevertDisplayID = nil
        pendingRevertPreviousMode = nil
        revertCountdownSeconds = 0
        showBanner("已确认并保存新分辨率设置", isError: false)
    }

    public func revertPendingModeSwitch() {
        revertTimer?.invalidate()
        revertTimer = nil
        if let displayID = pendingRevertDisplayID, let prev = pendingRevertPreviousMode {
            DisplayManager.shared.switchDisplay(displayID, to: prev)
            refreshDisplays(readDDC: false)
            showBanner("已恢复之前的分辨率 \(prev.resolutionLabel)", isError: false)
        }
        pendingRevertDisplayID = nil
        pendingRevertPreviousMode = nil
        revertCountdownSeconds = 0
    }

    // MARK: - Brightness & DDC Controls

    /// Brightness at or below this native fraction (0.025 = 2.5%, well below 1-bar = 6.25%) triggers pure 0% blackout.
    private static let blackoutNativeThreshold: Float = 0.025

    public func setBrightness(for display: DisplayInfo, value: Int, propagateLinked: Bool = true) {
        let targets: [DisplayInfo] = (propagateLinked && AppSettings.shared.syncAllDisplays) ? displays : [display]
        for target in targets {
            applyBrightnessSingle(for: target, value: value)
        }
    }

    private func applyBrightnessSingle(for display: DisplayInfo, value: Int) {
        var state = ddcStates[display.id] ?? DisplayDDCState()
        let maxVal = max(state.brightness.maximum, 100)
        let clamped = min(max(value, 0), maxVal)
        state.brightness.current = clamped
        ddcStates[display.id] = state
        lastLocalBrightnessWriteTime = Date()
        lastBrightnessSegments = Double(clamped) / Double(maxVal) * 16.0

        let rawFraction = Double(clamped) / Double(maxVal)
        let shouldBlackout = AppSettings.shared.enableDeepDimming && !display.isBuiltin && clamped == 0
        // Keep >= 1% slider positions strictly above blackoutNativeThreshold so 1% never triggers blackout
        let hardwareFraction: Double = (AppSettings.shared.enableDeepDimming && !display.isBuiltin && clamped > 0)
            ? max(rawFraction, 0.035)
            : rawFraction

        DeepDimmingController.shared.setDimmingAlpha(shouldBlackout ? 1.0 : 0.0, for: display.id, animated: true)

        if state.brightnessSource == .nativeHDR
            || state.brightnessSource == .nativeApple
            || NativeBrightnessController.shared.canChangeBrightness(displayID: display.id) {
            NativeBrightnessController.shared.setBrightness(displayID: display.id, value: Float(hardwareFraction))
        } else {
            let hwVal = Int((hardwareFraction * Double(maxVal)).rounded())
            scheduleDDCWrite(key: "\(display.id)_brightness", display: display, vcp: .brightness, value: UInt16(hwVal))
        }
    }

    public func handleDeepDimmingSettingChanged() {
        if !AppSettings.shared.enableDeepDimming {
            DeepDimmingController.shared.clearAll()
        }
        updateDeepDimmingWatcher()
        lastLocalBrightnessWriteTime = .distantPast
        checkDeepDimmingOverlayNow()
        syncNativeBrightnessNow()
    }

    /// Lightweight background monitor so pressing Brightness Down to 0% via ANY source
    /// (Logi Options+, Apple keyboard, Control Center, System Settings) triggers instant pure-black blackout.
    private func updateDeepDimmingWatcher() {
        if AppSettings.shared.enableDeepDimming {
            guard deepDimmingWatchTimer == nil else { return }
            deepDimmingWatchTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.checkDeepDimmingOverlayNow()
                }
            }
        } else {
            deepDimmingWatchTimer?.invalidate()
            deepDimmingWatchTimer = nil
        }
    }

    private func checkDeepDimmingOverlayNow() {
        guard AppSettings.shared.enableDeepDimming else { return }
        guard Date().timeIntervalSince(lastLocalBrightnessWriteTime) > 0.25 else { return }

        for display in displays where !display.isBuiltin {
            guard NativeBrightnessController.shared.canChangeBrightness(displayID: display.id),
                  let live = NativeBrightnessController.shared.getBrightness(displayID: display.id) else {
                continue
            }
            let currentlyBlack = DeepDimmingController.shared.currentAlpha(for: display.id) > 0.5
            if live <= Self.blackoutNativeThreshold {
                if !currentlyBlack {
                    DeepDimmingController.shared.setDimmingAlpha(1.0, for: display.id, animated: true)
                    var st = ddcStates[display.id] ?? DisplayDDCState()
                    st.brightness.current = 0
                    ddcStates[display.id] = st
                }
            } else if currentlyBlack {
                DeepDimmingController.shared.clear(for: display.id, animated: true)
                var st = ddcStates[display.id] ?? DisplayDDCState()
                st.brightness.current = Int((live * 100.0).rounded())
                ddcStates[display.id] = st
            }
        }
    }

    // MARK: - Live Sync with System Brightness Keys / Control Center (only active while UI is visible)

    public func startLiveBrightnessSync() {
        syncNativeBrightnessNow()
        guard liveBrightnessSyncTimer == nil else { return }
        liveBrightnessSyncTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.syncNativeBrightnessNow()
            }
        }
    }

    public func stopLiveBrightnessSync() {
        liveBrightnessSyncTimer?.invalidate()
        liveBrightnessSyncTimer = nil
    }

    public func syncNativeBrightnessNow() {
        syncSmartAudioNow()

        // Avoid overwriting while the user is actively dragging our own slider
        guard Date().timeIntervalSince(lastLocalBrightnessWriteTime) > 0.25 else { return }

        for display in displays {
            let supportsHDR = NativeBrightnessController.shared.supportsHDR(displayID: display.id)
            let isHDR = NativeBrightnessController.shared.isHDRActive(displayID: display.id)
            if let stExisting = ddcStates[display.id],
               stExisting.isHDRActive != isHDR || stExisting.supportsHDR != supportsHDR {
                var st = stExisting
                st.supportsHDR = supportsHDR
                st.isHDRActive = isHDR
                ddcStates[display.id] = st
            }

            guard NativeBrightnessController.shared.canChangeBrightness(displayID: display.id),
                  let live = NativeBrightnessController.shared.getBrightness(displayID: display.id) else {
                continue
            }

            if AppSettings.shared.enableDeepDimming && !display.isBuiltin {
                if live <= Self.blackoutNativeThreshold {
                    if DeepDimmingController.shared.currentAlpha(for: display.id) <= 0.5 {
                        DeepDimmingController.shared.setDimmingAlpha(1.0, for: display.id, animated: true)
                    }
                } else if DeepDimmingController.shared.currentAlpha(for: display.id) > 0.005 {
                    DeepDimmingController.shared.clear(for: display.id, animated: true)
                }
            }

            let pct = Int((Double(live) * 100.0).rounded())
            let source: BrightnessControlSource = (isHDR && !display.isBuiltin) ? .nativeHDR : .nativeApple

            var st = ddcStates[display.id] ?? DisplayDDCState()
            if st.brightness.current != pct || st.brightnessSource != source || st.isHDRActive != isHDR || !st.brightness.supported {
                st.supportsHDR = supportsHDR
                st.brightness = DDCValue(current: pct, maximum: 100, supported: true)
                st.brightnessSource = source
                st.isHDRActive = isHDR
                st.isAvailable = true
                if isHDR && !display.isBuiltin {
                    st.contrastLockedByHDR = true
                }
                ddcStates[display.id] = st
            }
        }
    }

    public func setContrast(for display: DisplayInfo, value: Int) {
        var state = ddcStates[display.id] ?? DisplayDDCState()
        let clamped = min(max(value, 0), max(state.contrast.maximum, 100))
        state.contrast.current = clamped
        ddcStates[display.id] = state
        scheduleDDCWrite(key: "\(display.id)_contrast", display: display, vcp: .contrast, value: UInt16(clamped))
    }

    public func setVolume(for display: DisplayInfo, value: Int) {
        var state = ddcStates[display.id] ?? DisplayDDCState()
        let clamped = min(max(value, 0), max(state.volume.maximum, 100))
        state.volume.current = clamped
        if clamped > 0 && state.isMuted {
            state.isMuted = false
            DDCController.shared.writeVCP(display: display, vcp: .audioMute, value: 2)
        }
        ddcStates[display.id] = state
        scheduleDDCWrite(key: "\(display.id)_volume", display: display, vcp: .audioVolume, value: UInt16(clamped))
    }

    public func toggleMute(for display: DisplayInfo) {
        var state = ddcStates[display.id] ?? DisplayDDCState()
        let newMuted = !state.isMuted
        state.isMuted = newMuted
        ddcStates[display.id] = state
        // VESA MCCS 0x8D: 1 = Mute, 2 = Unmute
        DDCController.shared.writeVCP(display: display, vcp: .audioMute, value: newMuted ? 1 : 2)
    }

    public func setSmartVolume(_ actualPercent: Int) {
        let maxBound = AppSettings.shared.effectiveVolumeMax
        let minBound = AppSettings.shared.effectiveVolumeMin
        let clamped: Int
        if actualPercent <= 0 {
            clamped = 0
        } else if AppSettings.shared.enableVolumeRangeLimit {
            clamped = min(max(actualPercent, minBound), maxBound)
        } else {
            clamped = min(max(actualPercent, 0), 100)
        }

        smartVolume = clamped
        if clamped == 0 {
            lastVolumeSegments = 0
        } else {
            let span = max(Double(maxBound - minBound), 1.0)
            lastVolumeSegments = min(max((Double(clamped - minBound) / span) * 16.0, 0), 16.0)
        }

        if clamped > 0 && smartMuted {
            smartMuted = false
        }
        lastLocalVolumeWriteTime = Date()

        if let target = CoreAudioMonitor.shared.ddcAudioTargetDisplay(from: displays) {
            smartAudioUsingDisplayDDC = true
            let hwMax = max(ddcState(for: target.id).volume.maximum, 100)
            let hwVal = Int((Double(clamped) / 100.0 * Double(hwMax)).rounded())
            setVolume(for: target, value: hwVal)
        } else {
            if CoreAudioMonitor.shared.setNativeVolumePercent(clamped) {
                smartAudioUsingDisplayDDC = false
                if clamped > 0 {
                    CoreAudioMonitor.shared.setNativeMute(false)
                }
            }
        }
    }

    public func toggleSmartMute() {
        let nextMuted = !smartMuted
        smartMuted = nextMuted
        lastLocalVolumeWriteTime = Date()

        if let target = CoreAudioMonitor.shared.ddcAudioTargetDisplay(from: displays) {
            smartAudioUsingDisplayDDC = true
            var state = ddcStates[target.id] ?? DisplayDDCState()
            state.isMuted = nextMuted
            ddcStates[target.id] = state
            DDCController.shared.writeVCP(display: target, vcp: .audioMute, value: nextMuted ? 1 : 2)
        } else {
            smartAudioUsingDisplayDDC = false
            CoreAudioMonitor.shared.setNativeMute(nextMuted)
        }
    }

    public func syncSmartAudioNow() {
        guard Date().timeIntervalSince(lastLocalVolumeWriteTime) > 0.30 else { return }

        if let target = CoreAudioMonitor.shared.ddcAudioTargetDisplay(from: displays) {
            let st = ddcState(for: target.id)
            smartAudioUsingDisplayDDC = true
            smartAudioDeviceName = target.name
            smartAudioAvailable = st.volume.supported || st.isAvailable
            if st.volume.supported {
                smartVolume = AppSettings.shared.hardwarePercent(from: st.volume.current, hardwareMax: st.volume.maximum)
                smartMuted = st.isMuted
                lastVolumeSegments = nil
            }
        } else if let native = CoreAudioMonitor.shared.getNativeVolumePercent() {
            smartAudioUsingDisplayDDC = false
            smartAudioDeviceName = native.deviceName
            smartAudioAvailable = true
            smartVolume = native.volume
            smartMuted = native.muted
            lastVolumeSegments = nil
        } else {
            smartAudioAvailable = false
        }
    }

    /// Clamps and re-applies current actual volume cleanly when the user applies a new comfortable range.
    public func reapplyVolumeRangeMapping() {
        guard smartAudioAvailable else { return }
        if smartMuted || smartVolume == 0 {
            lastVolumeSegments = 0
            return
        }
        let lo = AppSettings.shared.effectiveVolumeMin
        let hi = AppSettings.shared.effectiveVolumeMax
        let clamped = min(max(smartVolume, lo), hi)
        setSmartVolume(clamped)
    }

    public func adjustVolumeBySegmentWithOSD(for display: DisplayInfo, segmentDelta: Double) {
        let lo = Double(AppSettings.shared.effectiveVolumeMin)
        let hi = Double(AppSettings.shared.effectiveVolumeMax)
        let span = max(hi - lo, 1.0)
        let isWholeStep = abs(segmentDelta) >= 0.99

        let computedBase: Double = {
            if let cached = lastVolumeSegments { return cached }
            if smartVolume <= 0 { return 0 }
            let clamped = min(max(Double(smartVolume), lo), hi)
            return ((clamped - lo) / span) * 16.0
        }()

        let nextSegments: Double
        if isWholeStep {
            let curWhole = computedBase.rounded()
            nextSegments = min(max(curWhole + (segmentDelta > 0 ? 1.0 : -1.0), 0.0), 16.0)
        } else {
            let curQuarter = (computedBase * 4.0).rounded() / 4.0
            nextSegments = min(max(curQuarter + segmentDelta, 0.0), 16.0)
        }

        lastVolumeSegments = nextSegments
        let actualPct: Int
        if nextSegments <= 0.001 {
            actualPct = 0
        } else {
            actualPct = Int((lo + (nextSegments / 16.0) * span).rounded())
        }

        let wasMuted = smartMuted
        smartVolume = actualPct
        smartMuted = (nextSegments <= 0.001)
        lastLocalVolumeWriteTime = Date()

        let hwMax = max(ddcState(for: display.id).volume.maximum, 100)
        let hwVal = Int((Double(actualPct) / 100.0 * Double(hwMax)).rounded())
        setVolume(for: display, value: hwVal)
        OSDWindowController.shared.show(
            .volume(segments: nextSegments, muted: nextSegments <= 0.001),
            fromSegments: wasMuted ? 0 : computedBase,
            on: display.id
        )
    }

    public func toggleMuteWithOSD(for display: DisplayInfo) {
        let wasMuted = smartMuted
        toggleMute(for: display)
        let state = ddcStates[display.id] ?? DisplayDDCState()
        smartMuted = state.isMuted
        lastLocalVolumeWriteTime = Date()
        let lo = Double(AppSettings.shared.effectiveVolumeMin)
        let hi = Double(AppSettings.shared.effectiveVolumeMax)
        let span = max(hi - lo, 1.0)
        let segs = lastVolumeSegments ?? (smartVolume <= 0 ? 0 : (((min(max(Double(smartVolume), lo), hi) - lo) / span) * 16.0).rounded())
        OSDWindowController.shared.show(
            .volume(segments: segs, muted: state.isMuted),
            fromSegments: wasMuted ? 0 : segs,
            on: display.id
        )
    }

    public func adjustBrightnessBySegmentWithOSD(for display: DisplayInfo, segmentDelta: Double) {
        let state = ddcStates[display.id] ?? DisplayDDCState()
        let maxVal = max(state.brightness.maximum, 100)
        let isWholeStep = abs(segmentDelta) >= 0.99

        let recentlyAdjustedLocally = Date().timeIntervalSince(lastLocalBrightnessWriteTime) < 1.2

        let baseSegments: Double
        if let cached = lastBrightnessSegments, recentlyAdjustedLocally {
            baseSegments = cached
        } else if NativeBrightnessController.shared.canChangeBrightness(displayID: display.id),
                  let live = NativeBrightnessController.shared.getBrightness(displayID: display.id) {
            baseSegments = Double(live) * 16.0
        } else {
            let current = state.brightness.supported ? state.brightness.current : 50
            baseSegments = Double(current) / Double(maxVal) * 16.0
        }

        let nextSegments: Double
        if isWholeStep {
            nextSegments = min(max(baseSegments.rounded() + (segmentDelta > 0 ? 1.0 : -1.0), 0.0), 16.0)
        } else {
            let curQuarter = (baseSegments * 4.0).rounded() / 4.0
            nextSegments = min(max(curQuarter + segmentDelta, 0.0), 16.0)
        }
        let nextVal = (nextSegments <= 0.001) ? 0 : Int((nextSegments / 16.0 * Double(maxVal)).rounded())
        setBrightness(for: display, value: nextVal)
        lastBrightnessSegments = nextSegments
        OSDWindowController.shared.show(.brightness(segments: nextSegments), fromSegments: baseSegments, on: display.id)
    }

    public func setInputSource(for display: DisplayInfo, code: UInt16) {
        var state = ddcStates[display.id] ?? DisplayDDCState()
        state.currentInputSource = code
        ddcStates[display.id] = state
        DDCController.shared.writeVCP(display: display, vcp: .inputSource, value: code) { [weak self] ok in
            if ok {
                self?.showBanner("已发送切换信号源指令（\(DDCInputSource.defaultName(for: code))）", isError: false)
            } else {
                self?.showBanner("切换信号源失败，请重试", isError: true)
            }
        }
    }

    private func scheduleDDCWrite(key: String, display: DisplayInfo, vcp: VCPCode, value: UInt16) {
        ddcDebounceWorkItems[key]?.cancel()
        let item = DispatchWorkItem {
            DDCController.shared.writeVCP(display: display, vcp: vcp, value: value)
        }
        ddcDebounceWorkItems[key] = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: item)
    }

    public func showBanner(_ message: String, isError: Bool) {
        statusBanner = (message, isError)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
            if self?.statusBanner?.message == message {
                self?.statusBanner = nil
            }
        }
    }
}
