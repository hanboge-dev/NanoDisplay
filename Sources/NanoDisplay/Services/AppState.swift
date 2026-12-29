import Foundation
import CoreGraphics
import CoreAudio
import Combine

@MainActor
public final class AppState: ObservableObject {
    public static let shared = AppState()

    @Published public var displays: [DisplayInfo] = []
    @Published public var selectedDisplayID: CGDirectDisplayID? {
        didSet { updateMediaKeyRoutingSnapshot() }
    }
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
    private var lastLocalBrightnessWriteTimeByDisplay: [CGDirectDisplayID: Date] = [:]
    private var lastLocalVolumeWriteTime: Date = .distantPast
    private var lastVolumeSegments: Double? = nil
    private var lastBrightnessSegmentsByDisplay: [CGDirectDisplayID: Double] = [:]
    private var lastNonZeroBrightnessByDisplay: [CGDirectDisplayID: Int] = [:]
    private var ddcRetryWorkItem: DispatchWorkItem?
    private var reconfigDebounceWorkItem: DispatchWorkItem?
    private var pendingReconfigFlags: CGDisplayChangeSummaryFlags = []
    @Published public var isSwitchingMode: Bool = false
    public var onLayoutAffectingStateChanged: (() -> Void)?
    public var onDisplayTransitionStarted: ((TimeInterval) -> Void)?

    private init() {
        DisplayManager.shared.onVRRMapUpdated = { [weak self] in
            Task { @MainActor in
                self?.refreshDisplays(readDDC: false)
            }
        }
        refreshDisplays(readDDC: true)
        updateDeepDimmingWatcher()
        DisplayManager.shared.startObservingReconfiguration { [weak self] flags in
            Task { @MainActor in
                self?.handleDisplayReconfiguration(flags: flags)
            }
        }
        CoreAudioMonitor.shared.startObservingDefaultOutputChange { [weak self] in
            Task { @MainActor in
                DiagnosticsManager.shared.recordBreadcrumb(category: "audio", message: "CoreAudio default output or device list changed")
                self?.refreshAudioDevices()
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
        updateMediaKeyRoutingSnapshot()
        DiagnosticsManager.shared.recordBreadcrumb(category: "display", message: "Refreshed \(fresh.count) online display(s) (readDDC=\(readDDC))")
    }

    public var isMirrorModeActive: Bool {
        displays.count > 1 && displays.contains(where: \.isMirrored)
    }

    /// True when all connected displays (or active synced displays) share the same native panel pixel resolution.
    public var allDisplaysHaveSameNativeResolution: Bool {
        let group = activeSyncDisplays.count >= 2 ? activeSyncDisplays : displays
        guard group.count > 1 else { return true }
        let specs = Set(group.map { "\($0.nativePixelWidth)x\($0.nativePixelHeight)" })
        return specs.count <= 1
    }

    /// Displays currently participating in the active multi-display sync group (guaranteed empty or >= 2).
    public var activeSyncDisplays: [DisplayInfo] {
        let settings = AppSettings.shared
        guard settings.syncAllDisplays, displays.count > 1 else { return [] }
        let included = displays.filter { !settings.excludedSyncDisplayKeys.contains($0.persistentKey) }
        return included.count >= 2 ? included : []
    }

    public func isDisplayInSyncGroup(_ display: DisplayInfo) -> Bool {
        activeSyncDisplays.contains(where: { $0.id == display.id })
    }

    /// Pure rule for toggling a single display in/out of the multi-display sync group:
    /// - Removing a display when only 2 are left automatically disables sync altogether (`syncAllDisplays = false`).
    /// - Adding a display when sync is OFF re-enables sync once >= 2 displays participate.
    public static func applySyncMembershipToggle(
        allDisplayKeys: [String],
        targetKey: String,
        include: Bool,
        currentSyncEnabled: Bool,
        currentExcludedKeys: Set<String>
    ) -> (syncEnabled: Bool, excludedKeys: Set<String>) {
        guard allDisplayKeys.count > 1 else {
            return (false, [])
        }
        if include {
            var nextExcluded = currentExcludedKeys
            if !currentSyncEnabled {
                // Turning sync back on from fully off: include all displays cleanly
                return (true, [])
            }
            nextExcluded.remove(targetKey)
            let activeCount = allDisplayKeys.filter { !nextExcluded.contains($0) }.count
            if activeCount < 2 {
                return (true, [])
            }
            return (true, nextExcluded)
        } else {
            var nextExcluded = currentExcludedKeys
            nextExcluded.insert(targetKey)
            let remainingCount = allDisplayKeys.filter { !nextExcluded.contains($0) }.count
            if remainingCount < 2 {
                // Fewer than 2 displays left -> cancel multi-display sync completely & clear exclusions for next enable
                return (false, [])
            }
            return (true, nextExcluded)
        }
    }

    public func setDisplayInSyncGroup(_ display: DisplayInfo, included: Bool) {
        let settings = AppSettings.shared
        let next = Self.applySyncMembershipToggle(
            allDisplayKeys: displays.map(\.persistentKey),
            targetKey: display.persistentKey,
            include: included,
            currentSyncEnabled: settings.syncAllDisplays,
            currentExcludedKeys: settings.excludedSyncDisplayKeys
        )
        settings.excludedSyncDisplayKeys = next.excludedKeys
        settings.syncAllDisplays = next.syncEnabled
        updateMediaKeyRoutingSnapshot()
        onLayoutAffectingStateChanged?()
    }

    public func setSyncAllDisplaysEnabled(_ enabled: Bool) {
        let settings = AppSettings.shared
        if enabled {
            let activeIfKept = displays.filter { !settings.excludedSyncDisplayKeys.contains($0.persistentKey) }
            if activeIfKept.count < 2 {
                settings.excludedSyncDisplayKeys = []
            }
        }
        settings.syncAllDisplays = enabled
        updateMediaKeyRoutingSnapshot()
        onLayoutAffectingStateChanged?()
    }

    /// Resolves the single designated keyboard primary display when Mirror Mode + Independent mode is active.
    public var effectiveMirrorKeyboardPrimaryDisplay: DisplayInfo? {
        let key = AppSettings.shared.mirrorKeyboardPrimaryKey
        if !key.isEmpty, let match = displays.first(where: { $0.persistentKey == key }) {
            return match
        }
        return displays.first(where: \.isMain) ?? displays.first
    }

    public func updateMediaKeyRoutingSnapshot() {
        let settings = AppSettings.shared
        let ddcTarget = CoreAudioMonitor.shared.ddcAudioTargetDisplay(from: displays)
        let targets: [DisplayBrightnessTarget] = displays.map { d in
            let usesNative = NativeBrightnessController.shared.canChangeBrightness(displayID: d.id)
            let supportsDDC = ddcState(for: d.id).brightness.supported
            return DisplayBrightnessTarget(
                display: d,
                bounds: CGDisplayBounds(d.id),
                usesNativeBrightness: usesNative,
                supportsDDCBrightness: supportsDDC
            )
        }

        let syncIDs = Set(activeSyncDisplays.map(\.id))
        MediaKeyController.shared.updateRoutingSnapshot(MediaKeyRoutingSnapshot(
            enableVolumeKeyControl: settings.enableVolumeKeyControl,
            enableSDRBrightnessKeyControl: settings.enableSDRBrightnessKeyControl,
            ddcAudioTargetDisplay: ddcTarget,
            targets: targets,
            selectedDisplayID: selectedDisplayID,
            linkedMultiDisplay: settings.syncAllDisplays && settings.syncBrightness && syncIDs.count >= 2,
            syncedDisplayIDs: syncIDs,
            isMirrorModeActive: isMirrorModeActive,
            mirrorKeyboardPrimaryKey: settings.mirrorKeyboardPrimaryKey
        ))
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
                if merged.detectedInputSources.isEmpty && !prev.detectedInputSources.isEmpty {
                    merged.detectedInputSources = prev.detectedInputSources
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
            self.updateMediaKeyRoutingSnapshot()
            self.onLayoutAffectingStateChanged?()

            // Probe real physical input ports (MCCS 0xF3) once in background without blocking initial UI
            if merged.inputSourceSupported && merged.detectedInputSources.isEmpty {
                DDCController.shared.readSupportedInputSources(for: display) { [weak self] detected in
                    guard let self, !detected.isEmpty else { return }
                    var st = self.ddcStates[display.id] ?? DisplayDDCState()
                    if st.detectedInputSources != detected {
                        st.detectedInputSources = detected
                        self.ddcStates[display.id] = st
                        self.onLayoutAffectingStateChanged?()
                    }
                }
            }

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
        DiagnosticsManager.shared.recordCriticalBreadcrumb(category: "hdr", message: "Set HDR=\(enabled) for \(display.name)")
        onDisplayTransitionStarted?(2.4)
        let settings = AppSettings.shared
        let targets: [DisplayInfo] = (isDisplayInSyncGroup(display) && settings.syncHDR)
            ? activeSyncDisplays.filter { NativeBrightnessController.shared.supportsHDR(displayID: $0.id) }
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

    /// Coalesces rapid bursts of CGDisplayReconfiguration callbacks (macOS fires 2–6 callbacks per HiDPI switch)
    /// and avoids destroying VRR/DDC caches or invoking private MPDisplayMgr during a pure resolution switch.
    private func handleDisplayReconfiguration(flags: CGDisplayChangeSummaryFlags) {
        pendingReconfigFlags.formUnion(flags)
        reconfigDebounceWorkItem?.cancel()

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let merged = self.pendingReconfigFlags
            self.pendingReconfigFlags = []

            let topologyChanged = merged.contains(.addFlag)
                || merged.contains(.removeFlag)
                || merged.contains(.enabledFlag)
                || merged.contains(.disabledFlag)
                || merged.contains(.mirrorFlag)
                || merged.contains(.unMirrorFlag)

            DiagnosticsManager.shared.recordBreadcrumb(
                category: "display",
                message: "Display reconfiguration settled (topologyChanged=\(topologyChanged), flags=\(merged.rawValue))"
            )

            if topologyChanged {
                DDCController.shared.invalidateCache()
                DisplayManager.shared.invalidateVRRCache()
                self.refreshDisplays(readDDC: true)
            } else {
                // Pure resolution / desktop shape switch: keep VRR & DDC caches warm so we don't hammer
                // WindowServer (MPDisplayMgr) or DDC I2C while the GPU settles a 2x HiDPI framebuffer.
                self.refreshDisplays(readDDC: false)
            }
            self.checkDeepDimmingOverlayNow()
        }
        reconfigDebounceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    public func refreshOverrideSummary(for display: DisplayInfo) {
        overrideSummaries[display.id] = HiDPIOverrideManager.shared.readOverrideSummary(for: display)
    }

    // MARK: - Resolution Switching

    public func switchMode(display: DisplayInfo, to mode: DisplayModeItem) {
        if mode.isCurrent || isSwitchingMode { return }
        isSwitchingMode = true
        onDisplayTransitionStarted?(1.4)
        let previous = display.currentMode
        let targetDesc = "\(mode.resolutionLabel) (\(mode.isHiDPI ? "HiDPI" : "LoDPI")) @ \(mode.refreshLabel)"
        DiagnosticsManager.shared.recordCriticalBreadcrumb(category: "mode", message: "Switching mode on \(display.name) to \(targetDesc)")

        DisplayManager.shared.switchDisplayAsync(display.id, to: mode) { [weak self] ok in
            guard let self else { return }
            self.isSwitchingMode = false

            if !ok {
                DiagnosticsManager.shared.recordBreadcrumb(category: "mode", message: "Display mode switch rejected: \(targetDesc)")
                self.showBanner("切换分辨率失败：系统拒绝了 \(mode.resolutionLabel)", isError: true)
                return
            }
            DiagnosticsManager.shared.recordBreadcrumb(category: "mode", message: "Switched mode to \(targetDesc)")

            // Multi-display Resolution Sync (opt-in): switch all other displays in the active sync group
            let settings = AppSettings.shared
            var syncedCount = 1
            var skippedCount = 0
            if !self.isMirrorModeActive && self.isDisplayInSyncGroup(display) && settings.syncResolution {
                let others = self.activeSyncDisplays.filter { $0.id != display.id }
                for other in others {
                    if let matched = Self.bestMatchingSyncedMode(for: mode, on: other) {
                        if !matched.isCurrent {
                            DisplayManager.shared.switchDisplayAsync(other.id, to: matched) { [weak self] otherOK in
                                if otherOK {
                                    self?.refreshDisplays(readDDC: false)
                                }
                            }
                        }
                        syncedCount += 1
                    } else {
                        skippedCount += 1
                    }
                }
            }

            self.refreshDisplays(readDDC: false)

            // Verify macOS actually applied the mode (some async modesets settle within ~250ms)
            let appliedImmediately = self.displays.first(where: { $0.id == display.id })?.currentMode?.ioModeID == mode.ioModeID
            if !appliedImmediately {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) { [weak self] in
                    self?.refreshDisplays(readDDC: false)
                }
            }

            if AppSettings.shared.confirmModeSwitch, let previous, previous.ioModeID != mode.ioModeID {
                self.startRevertCountdown(displayID: display.id, previousMode: previous)
            } else if syncedCount > 1 && skippedCount > 0 {
                self.showBanner("已联动切换 \(syncedCount) 台显示器，其余 \(skippedCount) 台不支持该档位已保持原样", isError: false)
            } else if syncedCount > 1 {
                self.showBanner("已联动切换 \(syncedCount) 台显示器至 \(mode.resolutionLabel) (\(mode.isHiDPI ? "HiDPI" : "LoDPI"))", isError: false)
            } else if skippedCount > 0 && self.allDisplaysHaveSameNativeResolution {
                self.showBanner("已切换至 \(mode.resolutionLabel) · \(mode.refreshLabel)（另 \(skippedCount) 台未支持该档位，已保持原样）", isError: false)
            } else {
                self.showBanner("已切换至 \(mode.resolutionLabel) (\(mode.isHiDPI ? "HiDPI" : "LoDPI")) · \(mode.refreshLabel)", isError: false)
            }
        }
    }

    /// Finds the best matching mode on a secondary display when multi-display resolution sync is enabled:
    /// requires exact width × height + HiDPI/LoDPI parity, preferring the display's own current refresh rate or highest Hz.
    public static func bestMatchingSyncedMode(for targetMode: DisplayModeItem, on otherDisplay: DisplayInfo) -> DisplayModeItem? {
        bestMatchingSyncedMode(
            width: targetMode.width,
            height: targetMode.height,
            isHiDPI: targetMode.isHiDPI,
            preferredFallbackHz: targetMode.roundedRefreshRate,
            on: otherDisplay
        )
    }

    public static func bestMatchingSyncedMode(
        width: Int,
        height: Int,
        isHiDPI: Bool,
        preferredFallbackHz: Int = 60,
        on otherDisplay: DisplayInfo
    ) -> DisplayModeItem? {
        let candidates = otherDisplay.availableModes.filter {
            $0.width == width
                && $0.height == height
                && $0.isHiDPI == isHiDPI
        }
        guard !candidates.isEmpty else { return nil }
        let preferredHz = otherDisplay.currentMode?.roundedRefreshRate ?? preferredFallbackHz
        if let exactHz = candidates.first(where: { $0.roundedRefreshRate == preferredHz }) {
            return exactHz
        }
        return candidates.max(by: { $0.refreshRate < $1.refreshRate })
    }

    /// True if EVERY online display supports the exact `width × height + isHiDPI` of `mode`.
    public static func isModeSharedAcrossAllDisplays(_ mode: DisplayModeItem, displays: [DisplayInfo]) -> Bool {
        guard displays.count > 1 else { return false }
        return displays.allSatisfy { display in
            display.availableModes.contains {
                $0.width == mode.width && $0.height == mode.height && $0.isHiDPI == mode.isHiDPI
            }
        }
    }

    public struct SharedResolutionItem: Identifiable, Equatable {
        public let width: Int
        public let height: Int
        public let isHiDPI: Bool
        public let perDisplayRefreshLabels: [String]
        public let isAllCurrent: Bool

        public var id: String { "\(width)x\(height)_\(isHiDPI ? "hidpi" : "lodpi")" }
        public var resolutionLabel: String { "\(width) × \(height)" }
        public var refreshSummary: String { perDisplayRefreshLabels.joined(separator: " / ") }
    }

    /// Computes the exact intersection of resolutions supported by ALL online displays (2, 3, 4+ screens).
    public static func sharedResolutions(across displays: [DisplayInfo]) -> [SharedResolutionItem] {
        guard displays.count > 1, let first = displays.first else { return [] }

        struct Key: Hashable {
            let width: Int
            let height: Int
            let isHiDPI: Bool
        }

        var intersection = Set(first.availableModes.map { Key(width: $0.width, height: $0.height, isHiDPI: $0.isHiDPI) })
        for d in displays.dropFirst() {
            let keys = Set(d.availableModes.map { Key(width: $0.width, height: $0.height, isHiDPI: $0.isHiDPI) })
            intersection.formIntersection(keys)
        }

        return intersection.compactMap { key -> SharedResolutionItem? in
            var hzLabels: [String] = []
            var allCurrent = true
            for d in displays {
                guard let matched = bestMatchingSyncedMode(width: key.width, height: key.height, isHiDPI: key.isHiDPI, on: d) else {
                    return nil
                }
                hzLabels.append(matched.refreshLabel)
                if let cur = d.currentMode {
                    if cur.width != key.width || cur.height != key.height || cur.isHiDPI != key.isHiDPI {
                        allCurrent = false
                    }
                } else {
                    allCurrent = false
                }
            }
            return SharedResolutionItem(
                width: key.width,
                height: key.height,
                isHiDPI: key.isHiDPI,
                perDisplayRefreshLabels: hzLabels,
                isAllCurrent: allCurrent
            )
        }
        .sorted { lhs, rhs in
            if lhs.isHiDPI != rhs.isHiDPI { return lhs.isHiDPI && !rhs.isHiDPI }
            if lhs.width != rhs.width { return lhs.width > rhs.width }
            return lhs.height > rhs.height
        }
    }

    public struct MissingQuickHiDPIDiffItem: Identifiable, Equatable {
        public let targetDisplayID: CGDirectDisplayID
        public let targetDisplayName: String
        public let sourceDisplayName: String
        public let width: Int
        public let height: Int
        public let isHiDPI: Bool
        public let isCompatible: Bool
        public let alreadyPendingReload: Bool

        public var id: String { "\(targetDisplayID)_\(width)x\(height)_\(isHiDPI ? "hidpi" : "lodpi")" }
        public var resolutionLabel: String { "\(width) × \(height)" }
    }

    /// Compares every display's quick menu-bar resolutions (up to 4 per display) across all online displays
    /// to find which resolutions exist on one display but are missing on another, checking physical compatibility.
    public static func computeQuickResolutionSyncDiff(
        displays: [DisplayInfo],
        quickModesByDisplay: [CGDirectDisplayID: [DisplayModeItem]],
        existingOverrideEntriesByDisplay: [CGDirectDisplayID: [CustomHiDPIEntry]],
        titleForDisplay: (DisplayInfo) -> String = { $0.name }
    ) -> [MissingQuickHiDPIDiffItem] {
        guard displays.count > 1 else { return [] }

        struct ResSpec: Hashable {
            let width: Int
            let height: Int
            let isHiDPI: Bool
        }

        // Collect unique quick resolutions across all displays (preserving source display order)
        var orderedSpecs: [(spec: ResSpec, sourceName: String)] = []
        var seenSpecs = Set<ResSpec>()
        for display in displays {
            let quick = quickModesByDisplay[display.id] ?? []
            for mode in quick {
                let spec = ResSpec(width: mode.width, height: mode.height, isHiDPI: mode.isHiDPI)
                if !seenSpecs.contains(spec) {
                    seenSpecs.insert(spec)
                    orderedSpecs.append((spec, titleForDisplay(display)))
                }
            }
        }

        var diffs: [MissingQuickHiDPIDiffItem] = []
        for entry in orderedSpecs {
            let spec = entry.spec
            for target in displays {
                let alreadyAvailable = target.availableModes.contains {
                    $0.width == spec.width && $0.height == spec.height && $0.isHiDPI == spec.isHiDPI
                }
                if alreadyAvailable { continue }

                let savedEntries = existingOverrideEntriesByDisplay[target.id] ?? []
                let alreadyQueued = savedEntries.contains {
                    $0.width == spec.width && $0.height == spec.height && $0.isHiDPI == spec.isHiDPI
                }

                // Check physical compatibility (can't add HiDPI to builtin panels or exceed native size / aspect ratio)
                let compatible: Bool = {
                    guard !target.isBuiltin else { return false }
                    guard spec.width >= 640, spec.height >= 360 else { return false }
                    let natW = max(target.nativePixelWidth, 1)
                    let natH = max(target.nativePixelHeight, 1)
                    guard spec.width <= natW, spec.height <= natH else { return false }
                    let specRatio = Double(spec.width) / Double(spec.height)
                    let targetRatio = Double(natW) / Double(natH)
                    return abs(specRatio - targetRatio) / max(targetRatio, 0.1) <= 0.08
                }()

                diffs.append(MissingQuickHiDPIDiffItem(
                    targetDisplayID: target.id,
                    targetDisplayName: titleForDisplay(target),
                    sourceDisplayName: entry.sourceName,
                    width: spec.width,
                    height: spec.height,
                    isHiDPI: spec.isHiDPI,
                    isCompatible: compatible,
                    alreadyPendingReload: alreadyQueued
                ))
            }
        }

        return diffs.sorted { lhs, rhs in
            if lhs.isCompatible != rhs.isCompatible { return lhs.isCompatible && !rhs.isCompatible }
            if lhs.alreadyPendingReload != rhs.alreadyPendingReload { return !lhs.alreadyPendingReload && rhs.alreadyPendingReload }
            if lhs.targetDisplayName != rhs.targetDisplayName { return lhs.targetDisplayName < rhs.targetDisplayName }
            return lhs.width > rhs.width
        }
    }

    /// Switches all displays in the active sync group (or all online displays if called from preview) simultaneously.
    public func switchAllDisplaysToSharedResolution(width: Int, height: Int, isHiDPI: Bool) {
        let group = activeSyncDisplays.count >= 2 ? activeSyncDisplays : displays
        guard !isSwitchingMode, group.count > 1 else { return }
        let targets: [(DisplayInfo, DisplayModeItem)] = group.compactMap { d in
            guard let matched = Self.bestMatchingSyncedMode(width: width, height: height, isHiDPI: isHiDPI, on: d) else {
                return nil
            }
            return (d, matched)
        }
        guard targets.count == group.count else {
            showBanner("部分显示器暂不支持 \(width) × \(height)", isError: true)
            return
        }
        isSwitchingMode = true
        onDisplayTransitionStarted?(1.6)
        let groupDispatch = DispatchGroup()
        var succeeded = 0
        for (display, mode) in targets where !mode.isCurrent {
            groupDispatch.enter()
            DisplayManager.shared.switchDisplayAsync(display.id, to: mode) { ok in
                if ok { succeeded += 1 }
                groupDispatch.leave()
            }
        }
        let targetCount = group.count
        groupDispatch.notify(queue: .main) { [weak self] in
            guard let self else { return }
            self.isSwitchingMode = false
            self.refreshDisplays(readDDC: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) { [weak self] in
                self?.refreshDisplays(readDDC: false)
            }
            if succeeded > 0 {
                self.showBanner("已同步切换 \(targetCount) 台联动显示器至 \(width) × \(height) (\(isHiDPI ? "HiDPI" : "LoDPI"))", isError: false)
            }
        }
    }

    /// Batch-writes selected missing HiDPI entries across multiple displays in a single privilege prompt.
    public func applyMultiDisplayHiDPIDiff(
        _ selectedItems: [MissingQuickHiDPIDiffItem],
        completion: @escaping (Result<Int, Error>) -> Void
    ) {
        let validItems = selectedItems.filter { $0.isCompatible && !$0.alreadyPendingReload }
        guard !validItems.isEmpty else {
            completion(.success(0))
            return
        }

        var groupedByDisplay: [CGDirectDisplayID: [CustomHiDPIEntry]] = [:]
        for item in validItems {
            groupedByDisplay[item.targetDisplayID, default: []].append(
                CustomHiDPIEntry(width: item.width, height: item.height, isHiDPI: item.isHiDPI)
            )
        }

        var batchPayload: [(display: DisplayInfo, entries: [CustomHiDPIEntry], includeSmoothScaling: Bool)] = []
        for (displayID, newEntries) in groupedByDisplay {
            guard let display = displays.first(where: { $0.id == displayID }) else { continue }
            let summary = HiDPIOverrideManager.shared.readOverrideSummary(for: display)
            var mergedEntries = summary.hiDPIResolutions + summary.loDPIOnlyResolutions
            for ne in newEntries where !mergedEntries.contains(ne) {
                mergedEntries.append(ne)
            }
            let includeSmooth = summary.fileExists ? summary.looksLikeSmoothScaling : true
            batchPayload.append((display: display, entries: mergedEntries, includeSmoothScaling: includeSmooth))
        }

        let targetIDs = batchPayload.map(\.display.id)
        let payloadCopy = batchPayload
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try HiDPIOverrideManager.shared.applyBatchOverrides(payloadCopy)
                DispatchQueue.main.async {
                    guard let self else { return }
                    for id in targetIDs {
                        if let d = self.displays.first(where: { $0.id == id }) {
                            self.refreshOverrideSummary(for: d)
                        }
                    }
                    self.showBanner("已为 \(targetIDs.count) 台显示器写入缺失的 HiDPI 档位，重插屏幕线或重启电脑后生效", isError: false)
                    completion(.success(targetIDs.count))
                }
            } catch {
                DispatchQueue.main.async {
                    self?.showBanner("写入多屏 HiDPI 补齐失败：\(error.localizedDescription)", isError: true)
                    completion(.failure(error))
                }
            }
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
            DisplayManager.shared.switchDisplayAsync(displayID, to: prev) { [weak self] _ in
                self?.refreshDisplays(readDDC: false)
                self?.showBanner("已恢复之前的分辨率 \(prev.resolutionLabel)", isError: false)
            }
        }
        pendingRevertDisplayID = nil
        pendingRevertPreviousMode = nil
        revertCountdownSeconds = 0
    }

    // MARK: - Brightness & DDC Controls

    /// Brightness at or below this native fraction (0.025 = 2.5%, well below 1-bar = 6.25%) triggers pure 0% blackout.
    private static let blackoutNativeThreshold: Float = 0.025

    public func setBrightness(for display: DisplayInfo, value: Int, propagateLinked: Bool = true) {
        let settings = AppSettings.shared
        let shouldSync = propagateLinked && isDisplayInSyncGroup(display) && settings.syncBrightness
        let targets: [DisplayInfo] = shouldSync ? activeSyncDisplays : [display]
        for target in targets {
            applyBrightnessSingle(for: target, value: value)
        }
    }

    /// Toggles a display between 0% (blackout/minimum) and its previous non-zero brightness
    /// when the user clicks the left sun icon on any brightness slider.
    public func toggleBrightnessBlackout(for display: DisplayInfo) {
        let current = ddcState(for: display.id).brightness.current
        if current > 0 {
            lastNonZeroBrightnessByDisplay[display.id] = current
            setBrightness(for: display, value: 0)
        } else {
            let restore = max(lastNonZeroBrightnessByDisplay[display.id] ?? 50, 10)
            setBrightness(for: display, value: restore)
        }
    }

    private func applyBrightnessSingle(for display: DisplayInfo, value: Int) {
        var state = ddcStates[display.id] ?? DisplayDDCState()
        let maxVal = max(state.brightness.maximum, 100)
        let clamped = min(max(value, 0), maxVal)
        if clamped > 0 {
            lastNonZeroBrightnessByDisplay[display.id] = clamped
        } else if state.brightness.current > 0 {
            lastNonZeroBrightnessByDisplay[display.id] = state.brightness.current
        }
        state.brightness.current = clamped
        ddcStates[display.id] = state
        lastLocalBrightnessWriteTimeByDisplay[display.id] = Date()
        lastBrightnessSegmentsByDisplay[display.id] = Double(clamped) / Double(maxVal) * 16.0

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
        lastLocalBrightnessWriteTimeByDisplay.removeAll()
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
        guard AppSettings.shared.enableDeepDimming, !isSwitchingMode else { return }

        for display in displays where !display.isBuiltin {
            if let lastWrite = lastLocalBrightnessWriteTimeByDisplay[display.id],
               Date().timeIntervalSince(lastWrite) <= 0.25 {
                continue
            }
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
        let timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.syncNativeBrightnessNow()
            }
        }
        timer.tolerance = 0.05
        liveBrightnessSyncTimer = timer
    }

    public func stopLiveBrightnessSync() {
        liveBrightnessSyncTimer?.invalidate()
        liveBrightnessSyncTimer = nil
    }

    public func syncNativeBrightnessNow() {
        syncSmartAudioNow()

        for display in displays {
            // Avoid overwriting a display while the user is actively dragging its slider
            if let lastWrite = lastLocalBrightnessWriteTimeByDisplay[display.id],
               Date().timeIntervalSince(lastWrite) <= 0.25 {
                continue
            }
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
        let settings = AppSettings.shared
        let targets: [DisplayInfo] = (isDisplayInSyncGroup(display) && settings.syncContrast)
            ? activeSyncDisplays.filter { d in
                let st = ddcState(for: d.id)
                return d.id == display.id || (st.contrast.supported && !st.contrastLockedByHDR)
            }
            : [display]

        for target in targets {
            var state = ddcStates[target.id] ?? DisplayDDCState()
            let clamped = min(max(value, 0), max(state.contrast.maximum, 100))
            state.contrast.current = clamped
            ddcStates[target.id] = state
            scheduleDDCWrite(key: "\(target.id)_contrast", display: target, vcp: .contrast, value: UInt16(clamped))
        }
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
            let newAvail = st.volume.supported || st.isAvailable
            if !smartAudioUsingDisplayDDC { smartAudioUsingDisplayDDC = true }
            if smartAudioDeviceName != target.name { smartAudioDeviceName = target.name }
            if smartAudioAvailable != newAvail { smartAudioAvailable = newAvail }
            if st.volume.supported {
                let newVol = AppSettings.shared.hardwarePercent(from: st.volume.current, hardwareMax: st.volume.maximum)
                if smartVolume != newVol {
                    smartVolume = newVol
                    lastVolumeSegments = nil
                }
                if smartMuted != st.isMuted {
                    smartMuted = st.isMuted
                    lastVolumeSegments = nil
                }
            }
        } else if let native = CoreAudioMonitor.shared.getNativeVolumePercent() {
            if smartAudioUsingDisplayDDC { smartAudioUsingDisplayDDC = false }
            if smartAudioDeviceName != native.deviceName { smartAudioDeviceName = native.deviceName }
            if !smartAudioAvailable { smartAudioAvailable = true }
            if smartVolume != native.volume {
                smartVolume = native.volume
                lastVolumeSegments = nil
            }
            if smartMuted != native.muted {
                smartMuted = native.muted
                lastVolumeSegments = nil
            }
        } else {
            if smartAudioAvailable { smartAudioAvailable = false }
        }
        updateMediaKeyRoutingSnapshot()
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

    public func adjustBrightnessBySegmentWithOSD(
        for display: DisplayInfo,
        segmentDelta: Double,
        propagateLinked: Bool = false
    ) {
        let state = ddcStates[display.id] ?? DisplayDDCState()
        let maxVal = max(state.brightness.maximum, 100)
        let isWholeStep = abs(segmentDelta) >= 0.99

        let lastWrite = lastLocalBrightnessWriteTimeByDisplay[display.id] ?? .distantPast
        let recentlyAdjustedLocally = Date().timeIntervalSince(lastWrite) < 1.2

        let baseSegments: Double
        if let cached = lastBrightnessSegmentsByDisplay[display.id], recentlyAdjustedLocally {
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
        setBrightness(for: display, value: nextVal, propagateLinked: propagateLinked)
        lastBrightnessSegmentsByDisplay[display.id] = nextSegments
        if propagateLinked && isDisplayInSyncGroup(display) && AppSettings.shared.syncBrightness {
            for d in activeSyncDisplays {
                lastBrightnessSegmentsByDisplay[d.id] = nextSegments
            }
        }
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
