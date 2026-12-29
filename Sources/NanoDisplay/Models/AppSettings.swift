import Foundation
import ServiceManagement
import Combine

public enum OSDStyle: String, CaseIterable, Identifiable, Codable {
    case auto = "auto"
    case classic = "classic"
    case off = "off"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .auto: return L("osd.auto")
        case .classic: return L("osd.classic")
        case .off: return L("osd.off")
        }
    }
}

/// Pure, strictly-bounded validator for the Comfortable Volume Range (0..100%).
/// Enforces a minimum 16% span so every one of macOS's 16 keyboard volume ticks advances by at least 1%.
/// Adjusting one bound NEVER pushes or drags the opposite bound.
public enum VolumeRangeBounds {
    public static let minSpan: Int = 16
    public static let absoluteMin: Int = 0
    public static let absoluteMax: Int = 100

    public static func maxAllowedMin(forMax currentMax: Int) -> Int {
        min(max(currentMax - minSpan, absoluteMin), absoluteMax - minSpan)
    }

    public static func minAllowedMax(forMin currentMin: Int) -> Int {
        max(min(currentMin + minSpan, absoluteMax), absoluteMin + minSpan)
    }

    public static func clampMin(_ proposed: Int, currentMax: Int) -> Int {
        let ceiling = maxAllowedMin(forMax: currentMax)
        return min(max(proposed, absoluteMin), ceiling)
    }

    public static func clampMax(_ proposed: Int, currentMin: Int) -> Int {
        let floor = minAllowedMax(forMin: currentMin)
        return min(max(proposed, floor), absoluteMax)
    }

    /// Normalizes a saved/preset `(min, max)` pair to guarantee `0 <= min <= max - minSpan` and `max <= 100`.
    public static func normalize(min rawMin: Int, max rawMax: Int) -> (min: Int, max: Int) {
        let clampedMax = min(max(rawMax, absoluteMin + minSpan), absoluteMax)
        let clampedMin = clampMin(rawMin, currentMax: clampedMax)
        return (clampedMin, clampedMax)
    }
}

@MainActor
public final class AppSettings: ObservableObject {
    public static let shared = AppSettings()

    private let defaults = UserDefaults.standard

    @Published public var showMenuBarIcon: Bool {
        didSet { defaults.set(showMenuBarIcon, forKey: Keys.showMenuBarIcon) }
    }

    @Published public var showContrastInMenuBar: Bool {
        didSet { defaults.set(showContrastInMenuBar, forKey: Keys.showContrastInMenuBar) }
    }

    @Published public var showVolumeInMenuBar: Bool {
        didSet { defaults.set(showVolumeInMenuBar, forKey: Keys.showVolumeInMenuBar) }
    }

    @Published public var showInputSourceInMenuBar: Bool {
        didSet { defaults.set(showInputSourceInMenuBar, forKey: Keys.showInputSourceInMenuBar) }
    }

    @Published public var menuBarOnlyHiDPI: Bool {
        didSet { defaults.set(menuBarOnlyHiDPI, forKey: Keys.menuBarOnlyHiDPI) }
    }

    @Published public var confirmModeSwitch: Bool {
        didSet { defaults.set(confirmModeSwitch, forKey: Keys.confirmModeSwitch) }
    }

    @Published public var enableVolumeKeyControl: Bool {
        didSet {
            defaults.set(enableVolumeKeyControl, forKey: Keys.enableVolumeKeyControl)
            MediaKeyController.shared.syncWithSettings()
        }
    }

    @Published public var enableSDRBrightnessKeyControl: Bool {
        didSet {
            defaults.set(enableSDRBrightnessKeyControl, forKey: Keys.enableSDRBrightnessKeyControl)
            MediaKeyController.shared.syncWithSettings()
        }
    }

    // Custom Comfortable Volume Range Mapping (maps 1..100% UI & 16 HUD steps into [min..max] hardware %)
    @Published public var enableVolumeRangeLimit: Bool {
        didSet { defaults.set(enableVolumeRangeLimit, forKey: Keys.enableVolumeRangeLimit) }
    }

    @Published public var volumeRangeMin: Int {
        didSet { defaults.set(volumeRangeMin, forKey: Keys.volumeRangeMin) }
    }

    @Published public var volumeRangeMax: Int {
        didSet { defaults.set(volumeRangeMax, forKey: Keys.volumeRangeMax) }
    }

    // Optional software deep dimming below hardware 0% down to true pitch-black screen
    @Published public var enableDeepDimming: Bool {
        didSet { defaults.set(enableDeepDimming, forKey: Keys.enableDeepDimming) }
    }

    // Multi-display linked control (defaults ON when 2+ displays are connected)
    @Published public var syncAllDisplays: Bool {
        didSet {
            defaults.set(syncAllDisplays, forKey: Keys.syncAllDisplays)
            AppState.shared.updateMediaKeyRoutingSnapshot()
        }
    }

    // Customizable per-property sync toggles when syncAllDisplays is ON
    @Published public var syncBrightness: Bool {
        didSet {
            defaults.set(syncBrightness, forKey: Keys.syncBrightness)
            AppState.shared.updateMediaKeyRoutingSnapshot()
        }
    }

    @Published public var syncContrast: Bool {
        didSet {
            defaults.set(syncContrast, forKey: Keys.syncContrast)
        }
    }

    @Published public var syncHDR: Bool {
        didSet {
            defaults.set(syncHDR, forKey: Keys.syncHDR)
        }
    }

    @Published public var syncResolution: Bool {
        didSet {
            defaults.set(syncResolution, forKey: Keys.syncResolution)
        }
    }

    // Displays explicitly excluded from the multi-display sync group (empty = all connected displays participate)
    @Published public var excludedSyncDisplayKeys: Set<String> {
        didSet {
            defaults.set(Array(excludedSyncDisplayKeys), forKey: Keys.excludedSyncDisplayKeys)
            AppState.shared.updateMediaKeyRoutingSnapshot()
        }
    }

    // Designated single keyboard primary display when Mirror Mode + Independent mode is active
    @Published public var mirrorKeyboardPrimaryKey: String {
        didSet {
            defaults.set(mirrorKeyboardPrimaryKey, forKey: Keys.mirrorKeyboardPrimaryKey)
            AppState.shared.updateMediaKeyRoutingSnapshot()
        }
    }

    // Per-display custom nicknames (keyed by DisplayInfo.persistentKey)
    @Published public var customDisplayNames: [String: String] {
        didSet { defaults.set(customDisplayNames, forKey: Keys.customDisplayNames) }
    }

    // Per-display custom menu bar quick resolutions mode & pinned list
    @Published public var useCustomQuickResolutionsByDisplay: [String: Bool] {
        didSet { defaults.set(useCustomQuickResolutionsByDisplay, forKey: Keys.useCustomQuickResolutionsByDisplay) }
    }

    @Published public var customQuickResolutionKeysByDisplay: [String: [String]] {
        didSet { defaults.set(customQuickResolutionKeysByDisplay, forKey: Keys.customQuickResolutionKeysByDisplay) }
    }

    // Per-display "Only HiDPI" filter state shared seamlessly between Settings and Menu Bar "更多"
    @Published public var onlyHiDPIByDisplay: [String: Bool] {
        didSet { defaults.set(onlyHiDPIByDisplay, forKey: Keys.onlyHiDPIByDisplay) }
    }

    @Published public var favoriteResolutionKeys: [String] {
        didSet { defaults.set(favoriteResolutionKeys, forKey: Keys.favoriteResolutionKeys) }
    }

    @Published public var customInputSources: [DDCInputSource] {
        didSet {
            if let data = try? JSONEncoder().encode(customInputSources) {
                defaults.set(data, forKey: Keys.customInputSources)
            }
        }
    }

    @Published public var osdStyle: OSDStyle {
        didSet {
            defaults.set(osdStyle.rawValue, forKey: Keys.osdStyle)
            OSDWindowController.shared.reloadStyle()
        }
    }

    @Published public var autoCheckUpdates: Bool {
        didSet {
            defaults.set(autoCheckUpdates, forKey: Keys.autoCheckUpdates)
            UpdateManager.shared.handleAutoCheckSettingChanged(enabled: autoCheckUpdates)
        }
    }

    @Published public var skippedUpdateVersion: String {
        didSet { defaults.set(skippedUpdateVersion, forKey: Keys.skippedUpdateVersion) }
    }

    public var lastLaunchedAppVersion: String {
        get { defaults.string(forKey: Keys.lastLaunchedAppVersion) ?? "" }
        set { defaults.set(newValue, forKey: Keys.lastLaunchedAppVersion) }
    }

    /// Cryptographic fingerprint (CDHash / executable SHA-256) of the exact binary that most recently held
    /// valid Accessibility permission. Used to distinguish "user merely toggled this same binary OFF"
    /// (preserve existing System Settings row for 1-click re-enable!) vs "upgraded/rebuilt binary with stale TCC signature".
    public var lastGrantedAccessibilityBinaryHash: String {
        get { defaults.string(forKey: Keys.lastGrantedAccessibilityBinaryHash) ?? "" }
        set { defaults.set(newValue, forKey: Keys.lastGrantedAccessibilityBinaryHash) }
    }

    @Published public var lastAutoUpdateCheckTime: Date? {
        didSet {
            if let date = lastAutoUpdateCheckTime {
                defaults.set(date, forKey: Keys.lastAutoUpdateCheckTime)
            } else {
                defaults.removeObject(forKey: Keys.lastAutoUpdateCheckTime)
            }
        }
    }

    public var cachedAvailableUpdate: ReleaseUpdateInfo? {
        get {
            guard let data = defaults.data(forKey: Keys.cachedAvailableUpdate) else { return nil }
            return try? JSONDecoder().decode(ReleaseUpdateInfo.self, from: data)
        }
        set {
            if let value = newValue, let data = try? JSONEncoder().encode(value) {
                defaults.set(data, forKey: Keys.cachedAvailableUpdate)
            } else {
                defaults.removeObject(forKey: Keys.cachedAvailableUpdate)
            }
        }
    }

    public var pausedDownloadSnapshot: PausedDownloadSnapshot? {
        get {
            guard let data = defaults.data(forKey: Keys.pausedDownloadSnapshot) else { return nil }
            return try? JSONDecoder().decode(PausedDownloadSnapshot.self, from: data)
        }
        set {
            if let value = newValue, let data = try? JSONEncoder().encode(value) {
                defaults.set(data, forKey: Keys.pausedDownloadSnapshot)
            } else {
                defaults.removeObject(forKey: Keys.pausedDownloadSnapshot)
            }
        }
    }

    public var updateInProgress: Bool {
        get { defaults.bool(forKey: Keys.updateInProgress) }
        set {
            defaults.set(newValue, forKey: Keys.updateInProgress)
            defaults.synchronize()
        }
    }

    @Published public var launchAtLogin: Bool = false

    private enum Keys {
        static let showMenuBarIcon = "showMenuBarIcon"
        static let showContrastInMenuBar = "showContrastInMenuBar"
        static let showVolumeInMenuBar = "showVolumeInMenuBar"
        static let showInputSourceInMenuBar = "showInputSourceInMenuBar"
        static let menuBarOnlyHiDPI = "menuBarOnlyHiDPI"
        static let confirmModeSwitch = "confirmModeSwitch"
        static let enableVolumeKeyControl = "enableVolumeKeyControl"
        static let enableSDRBrightnessKeyControl = "enableSDRBrightnessKeyControl"
        static let enableVolumeRangeLimit = "enableVolumeRangeLimit"
        static let volumeRangeMin = "volumeRangeMin"
        static let volumeRangeMax = "volumeRangeMax"
        static let enableDeepDimming = "enableDeepDimming"
        static let syncAllDisplays = "syncAllDisplays"
        static let syncBrightness = "syncBrightness"
        static let syncContrast = "syncContrast"
        static let syncHDR = "syncHDR"
        static let syncResolution = "syncResolution"
        static let excludedSyncDisplayKeys = "excludedSyncDisplayKeys"
        static let mirrorKeyboardPrimaryKey = "mirrorKeyboardPrimaryKey"
        static let customDisplayNames = "customDisplayNames"
        static let useCustomQuickResolutionsByDisplay = "useCustomQuickResolutionsByDisplay"
        static let customQuickResolutionKeysByDisplay = "customQuickResolutionKeysByDisplay"
        static let onlyHiDPIByDisplay = "onlyHiDPIByDisplay"
        static let favoriteResolutionKeys = "favoriteResolutionKeys"
        static let customInputSources = "customInputSources"
        static let osdStyle = "osdStyle"
        static let autoCheckUpdates = "autoCheckUpdates"
        static let skippedUpdateVersion = "skippedUpdateVersion"
        static let lastLaunchedAppVersion = "lastLaunchedAppVersion"
        static let lastGrantedAccessibilityBinaryHash = "lastGrantedAccessibilityBinaryHash"
        static let lastAutoUpdateCheckTime = "lastAutoUpdateCheckTime"
        static let cachedAvailableUpdate = "cachedAvailableUpdate"
        static let pausedDownloadSnapshot = "pausedDownloadSnapshot"
        static let updateInProgress = "updateInProgress"
    }

    private init() {
        self.showMenuBarIcon = defaults.object(forKey: Keys.showMenuBarIcon) as? Bool ?? true
        self.showContrastInMenuBar = defaults.object(forKey: Keys.showContrastInMenuBar) as? Bool ?? true
        self.showVolumeInMenuBar = defaults.object(forKey: Keys.showVolumeInMenuBar) as? Bool ?? true
        self.showInputSourceInMenuBar = defaults.object(forKey: Keys.showInputSourceInMenuBar) as? Bool ?? true
        self.menuBarOnlyHiDPI = defaults.object(forKey: Keys.menuBarOnlyHiDPI) as? Bool ?? true
        self.confirmModeSwitch = defaults.object(forKey: Keys.confirmModeSwitch) as? Bool ?? false
        self.enableVolumeKeyControl = defaults.object(forKey: Keys.enableVolumeKeyControl) as? Bool ?? true
        self.enableSDRBrightnessKeyControl = defaults.object(forKey: Keys.enableSDRBrightnessKeyControl) as? Bool ?? true
        self.enableVolumeRangeLimit = defaults.object(forKey: Keys.enableVolumeRangeLimit) as? Bool ?? false
        self.volumeRangeMin = defaults.object(forKey: Keys.volumeRangeMin) as? Int ?? 0
        self.volumeRangeMax = defaults.object(forKey: Keys.volumeRangeMax) as? Int ?? 50
        self.enableDeepDimming = defaults.object(forKey: Keys.enableDeepDimming) as? Bool ?? false
        self.syncAllDisplays = defaults.object(forKey: Keys.syncAllDisplays) as? Bool ?? true
        self.syncBrightness = defaults.object(forKey: Keys.syncBrightness) as? Bool ?? true
        self.syncContrast = defaults.object(forKey: Keys.syncContrast) as? Bool ?? true
        self.syncHDR = defaults.object(forKey: Keys.syncHDR) as? Bool ?? true
        self.syncResolution = defaults.object(forKey: Keys.syncResolution) as? Bool ?? false
        self.excludedSyncDisplayKeys = Set(defaults.stringArray(forKey: Keys.excludedSyncDisplayKeys) ?? [])
        self.mirrorKeyboardPrimaryKey = defaults.string(forKey: Keys.mirrorKeyboardPrimaryKey) ?? ""
        self.customDisplayNames = defaults.dictionary(forKey: Keys.customDisplayNames) as? [String: String] ?? [:]
        self.useCustomQuickResolutionsByDisplay = defaults.dictionary(forKey: Keys.useCustomQuickResolutionsByDisplay) as? [String: Bool] ?? [:]
        self.customQuickResolutionKeysByDisplay = defaults.dictionary(forKey: Keys.customQuickResolutionKeysByDisplay) as? [String: [String]] ?? [:]
        self.onlyHiDPIByDisplay = defaults.dictionary(forKey: Keys.onlyHiDPIByDisplay) as? [String: Bool] ?? [:]
        self.favoriteResolutionKeys = defaults.stringArray(forKey: Keys.favoriteResolutionKeys) ?? [
            "2048x1152_hidpi",
            "1920x1080_hidpi",
            "2560x1440_hidpi"
        ]

        if let data = defaults.data(forKey: Keys.customInputSources),
           let decoded = try? JSONDecoder().decode([DDCInputSource].self, from: data),
           !decoded.isEmpty {
            self.customInputSources = decoded
        } else {
            self.customInputSources = DDCInputSource.commonPresets
        }

        if let rawOSD = defaults.string(forKey: Keys.osdStyle),
           let parsedOSD = OSDStyle(rawValue: rawOSD) {
            self.osdStyle = parsedOSD
        } else {
            self.osdStyle = .auto
        }
        self.autoCheckUpdates = defaults.object(forKey: Keys.autoCheckUpdates) as? Bool ?? false
        self.skippedUpdateVersion = defaults.string(forKey: Keys.skippedUpdateVersion) ?? ""
        self.lastAutoUpdateCheckTime = defaults.object(forKey: Keys.lastAutoUpdateCheckTime) as? Date

        refreshLaunchAtLoginStatus()
    }

    public func refreshLaunchAtLoginStatus() {
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    public func setLaunchAtLogin(_ enabled: Bool) -> String? {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            if let rawOSD = defaults.string(forKey: Keys.osdStyle),
           let parsedOSD = OSDStyle(rawValue: rawOSD) {
            self.osdStyle = parsedOSD
        } else {
            self.osdStyle = .auto
        }
        self.autoCheckUpdates = defaults.object(forKey: Keys.autoCheckUpdates) as? Bool ?? false
        self.skippedUpdateVersion = defaults.string(forKey: Keys.skippedUpdateVersion) ?? ""
        self.lastAutoUpdateCheckTime = defaults.object(forKey: Keys.lastAutoUpdateCheckTime) as? Date

        refreshLaunchAtLoginStatus()
            return nil
        } catch {
            if let rawOSD = defaults.string(forKey: Keys.osdStyle),
           let parsedOSD = OSDStyle(rawValue: rawOSD) {
            self.osdStyle = parsedOSD
        } else {
            self.osdStyle = .auto
        }
        self.autoCheckUpdates = defaults.object(forKey: Keys.autoCheckUpdates) as? Bool ?? false
        self.skippedUpdateVersion = defaults.string(forKey: Keys.skippedUpdateVersion) ?? ""
        self.lastAutoUpdateCheckTime = defaults.object(forKey: Keys.lastAutoUpdateCheckTime) as? Date

        refreshLaunchAtLoginStatus()
            return "设置开机自启失败：\(error.localizedDescription)（请确保已将 NanoDisplay.app 放入 /Applications 目录后重试）"
        }
    }

    public func isFavorite(_ mode: DisplayModeItem) -> Bool {
        favoriteResolutionKeys.contains(mode.resolutionKey)
    }

    public func toggleFavorite(_ mode: DisplayModeItem) {
        let key = mode.resolutionKey
        if let index = favoriteResolutionKeys.firstIndex(of: key) {
            favoriteResolutionKeys.remove(at: index)
        } else {
            favoriteResolutionKeys.append(key)
        }
    }

    // MARK: - Per-Display Nickname & Custom Menu Bar Resolutions

    public func displayTitle(for display: DisplayInfo) -> String {
        if let custom = customDisplayNames[display.persistentKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return custom
        }
        return display.name
    }

    public func setCustomDisplayName(_ name: String, for display: DisplayInfo) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == display.name {
            customDisplayNames.removeValue(forKey: display.persistentKey)
        } else {
            customDisplayNames[display.persistentKey] = trimmed
        }
    }

    public static let maxQuickResolutions = 4

    public enum QuickResolutionToggleResult: Equatable {
        case added
        case removed
        case limitReached
        case lockedCurrent
    }

    public func isUsingCustomQuickResolutions(for display: DisplayInfo) -> Bool {
        useCustomQuickResolutionsByDisplay[display.persistentKey] ?? false
    }

    /// Whether the resolution list (shared between Settings and Menu Bar "更多") filters to HiDPI only.
    /// Defaults to `true` when the display has > 1 unique HiDPI resolution, and `false` otherwise.
    public func isOnlyHiDPI(for display: DisplayInfo) -> Bool {
        let uniqueHiDPICount = Set(display.availableModes.filter(\.isHiDPI).map(\.resolutionKey)).count
        if let explicit = onlyHiDPIByDisplay[display.persistentKey] {
            return explicit && uniqueHiDPICount > 0
        }
        return uniqueHiDPICount > 1
    }

    public func setOnlyHiDPI(_ enabled: Bool, for display: DisplayInfo) {
        onlyHiDPIByDisplay[display.persistentKey] = enabled
    }

    /// Computes the default smart recommended resolution keys in stable priority order (up to 4 items).
    /// Never promotes `currentMode` to row 1, so clicking any item in the Menu Bar keeps all rows stationary.
    public func recommendedQuickResolutionKeys(for display: DisplayInfo) -> [String] {
        var keys: [String] = []
        for rec in HiDPIRecommendationEngine.recommend(for: display) {
            if let matched = HiDPIRecommendationEngine.bestMatchingMode(for: rec, in: display),
               !keys.contains(matched.resolutionKey) {
                keys.append(matched.resolutionKey)
            }
        }
        if keys.count < Self.maxQuickResolutions,
           let cur = display.currentMode,
           !keys.contains(cur.resolutionKey) {
            keys.append(cur.resolutionKey)
        }
        return Array(keys.prefix(Self.maxQuickResolutions))
    }

    /// Returns the exact ordered list of up to 4 quick-resolution keys saved for the Menu Bar.
    /// In custom mode, strictly preserves the user's saved pinned resolutions even if the user
    /// temporarily tests a 5th resolution (never silently evicts their 4th pinned slot!).
    public func effectiveQuickResolutionKeys(for display: DisplayInfo) -> [String] {
        guard isUsingCustomQuickResolutions(for: display) else {
            return recommendedQuickResolutionKeys(for: display)
        }
        var list = Array((customQuickResolutionKeysByDisplay[display.persistentKey] ?? []).prefix(Self.maxQuickResolutions))
        if list.isEmpty, let curKey = display.currentMode?.resolutionKey {
            list.append(curKey)
        }
        return list
    }

    public func setUseCustomQuickResolutions(_ useCustom: Bool, for display: DisplayInfo) {
        if !useCustom {
            useCustomQuickResolutionsByDisplay[display.persistentKey] = false
            // Clear saved custom list so switching back to custom later always starts fresh from current recommendations
            customQuickResolutionKeysByDisplay.removeValue(forKey: display.persistentKey)
            return
        }
        useCustomQuickResolutionsByDisplay[display.persistentKey] = true
        if customQuickResolutionKeysByDisplay[display.persistentKey] == nil {
            customQuickResolutionKeysByDisplay[display.persistentKey] = recommendedQuickResolutionKeys(for: display)
        }
    }

    public func customQuickResolutionKeys(for display: DisplayInfo) -> [String] {
        effectiveQuickResolutionKeys(for: display)
    }

    public func isPinnedToMenuBar(_ mode: DisplayModeItem, for display: DisplayInfo) -> Bool {
        effectiveQuickResolutionKeys(for: display).contains(mode.resolutionKey)
    }

    @discardableResult
    public func togglePinnedToMenuBar(_ mode: DisplayModeItem, for display: DisplayInfo) -> QuickResolutionToggleResult {
        // Entering custom mode from Smart Recommended seeds fresh from the exact currently visible list
        if !isUsingCustomQuickResolutions(for: display) {
            customQuickResolutionKeysByDisplay[display.persistentKey] = recommendedQuickResolutionKeys(for: display)
            useCustomQuickResolutionsByDisplay[display.persistentKey] = true
        }

        var list = effectiveQuickResolutionKeys(for: display)
        let key = mode.resolutionKey
        let isCurrentlyActive = mode.isCurrent || display.currentMode?.resolutionKey == key
        if let idx = list.firstIndex(of: key) {
            // An already-pinned active resolution stays locked so the user never deletes the active slot accidentally
            if isCurrentlyActive {
                return .lockedCurrent
            }
            list.remove(at: idx)
            customQuickResolutionKeysByDisplay[display.persistentKey] = list
            return .removed
        }
        guard list.count < Self.maxQuickResolutions else {
            return .limitReached
        }
        list.append(key)
        customQuickResolutionKeysByDisplay[display.persistentKey] = list
        return .added
    }

    /// Reorders a pinned quick resolution from `sourceIndex` to `destinationIndex` (synced 1:1 with the Menu Bar order).
    public func moveQuickResolution(from sourceIndex: Int, to destinationIndex: Int, for display: DisplayInfo) {
        if !isUsingCustomQuickResolutions(for: display) {
            customQuickResolutionKeysByDisplay[display.persistentKey] = recommendedQuickResolutionKeys(for: display)
            useCustomQuickResolutionsByDisplay[display.persistentKey] = true
        }
        var list = effectiveQuickResolutionKeys(for: display)
        guard sourceIndex != destinationIndex,
              sourceIndex >= 0, sourceIndex < list.count,
              destinationIndex >= 0, destinationIndex < list.count else {
            return
        }
        let moved = list.remove(at: sourceIndex)
        list.insert(moved, at: destinationIndex)
        customQuickResolutionKeysByDisplay[display.persistentKey] = list
    }

    // MARK: - Volume Range Mapping Helpers

    /// Active lower bound (0..84) of the volume slider/mapping.
    public var effectiveVolumeMin: Int {
        guard enableVolumeRangeLimit else { return 0 }
        return VolumeRangeBounds.normalize(min: volumeRangeMin, max: volumeRangeMax).min
    }

    /// Active upper bound (16..100) of the volume slider/mapping, always at least `VolumeRangeBounds.minSpan` (16%) above min.
    public var effectiveVolumeMax: Int {
        guard enableVolumeRangeLimit else { return 100 }
        return VolumeRangeBounds.normalize(min: volumeRangeMin, max: volumeRangeMax).max
    }

    /// Maps a logical 0..100 normalized progress into the actual hardware 0..maxHW value.
    public func mapUserVolumeToHardware(_ userPercent: Int, hardwareMax: Int = 100) -> Int {
        let clampedUser = min(max(userPercent, 0), 100)
        guard enableVolumeRangeLimit else {
            return Int((Double(clampedUser) / 100.0 * Double(hardwareMax)).rounded())
        }
        if clampedUser == 0 { return 0 }
        let lo = effectiveVolumeMin
        let hi = effectiveVolumeMax
        let mappedPct = Double(lo) + (Double(clampedUser) / 100.0) * Double(hi - lo)
        return Int((mappedPct / 100.0 * Double(hardwareMax)).rounded())
    }

    /// Inverse-maps an actual hardware volume (0..maxHW) back to normalized 0..100 progress.
    public func mapHardwareVolumeToUser(_ hardwareValue: Int, hardwareMax: Int = 100) -> Int {
        let maxHW = max(hardwareMax, 1)
        let hwPct = min(max(Double(hardwareValue) / Double(maxHW) * 100.0, 0), 100)
        guard enableVolumeRangeLimit else {
            return Int(hwPct.rounded())
        }
        if hardwareValue <= 0 { return 0 }
        let lo = Double(effectiveVolumeMin)
        let hi = Double(effectiveVolumeMax)
        if hwPct <= lo { return 1 }
        if hwPct >= hi { return 100 }
        let normalized = (hwPct - lo) / (hi - lo)
        return min(max(Int((normalized * 100.0).rounded()), 1), 100)
    }

    /// Converts an actual hardware volume (0..maxHW) directly into its honest 0..100 hardware percentage.
    public func hardwarePercent(from hardwareValue: Int, hardwareMax: Int = 100) -> Int {
        let maxHW = max(hardwareMax, 1)
        return min(max(Int((Double(hardwareValue) / Double(maxHW) * 100.0).rounded()), 0), 100)
    }
}
