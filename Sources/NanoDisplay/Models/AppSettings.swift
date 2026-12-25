import Foundation
import ServiceManagement
import Combine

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

    // Multi-display linked control (sync brightness & HDR across all connected displays)
    @Published public var syncAllDisplays: Bool {
        didSet { defaults.set(syncAllDisplays, forKey: Keys.syncAllDisplays) }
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
        static let customDisplayNames = "customDisplayNames"
        static let useCustomQuickResolutionsByDisplay = "useCustomQuickResolutionsByDisplay"
        static let customQuickResolutionKeysByDisplay = "customQuickResolutionKeysByDisplay"
        static let favoriteResolutionKeys = "favoriteResolutionKeys"
        static let customInputSources = "customInputSources"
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
        self.volumeRangeMin = defaults.object(forKey: Keys.volumeRangeMin) as? Int ?? 10
        self.volumeRangeMax = defaults.object(forKey: Keys.volumeRangeMax) as? Int ?? 50
        self.enableDeepDimming = defaults.object(forKey: Keys.enableDeepDimming) as? Bool ?? false
        self.syncAllDisplays = defaults.object(forKey: Keys.syncAllDisplays) as? Bool ?? false
        self.customDisplayNames = defaults.dictionary(forKey: Keys.customDisplayNames) as? [String: String] ?? [:]
        self.useCustomQuickResolutionsByDisplay = defaults.dictionary(forKey: Keys.useCustomQuickResolutionsByDisplay) as? [String: Bool] ?? [:]
        self.customQuickResolutionKeysByDisplay = defaults.dictionary(forKey: Keys.customQuickResolutionKeysByDisplay) as? [String: [String]] ?? [:]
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
            refreshLaunchAtLoginStatus()
            return nil
        } catch {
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

    /// Computes the default smart recommended resolution keys (current resolution first, up to 4 items).
    public func recommendedQuickResolutionKeys(for display: DisplayInfo) -> [String] {
        var keys: [String] = []
        if let cur = display.currentMode {
            keys.append(cur.resolutionKey)
        }
        for rec in HiDPIRecommendationEngine.recommend(for: display) {
            if let matched = HiDPIRecommendationEngine.bestMatchingMode(for: rec, in: display),
               !keys.contains(matched.resolutionKey) {
                keys.append(matched.resolutionKey)
            }
        }
        return Array(keys.prefix(Self.maxQuickResolutions))
    }

    /// Returns the exact ordered list of up to 4 quick-resolution keys currently shown in the Menu Bar.
    /// Always guarantees the display's currently active resolution is included.
    public func effectiveQuickResolutionKeys(for display: DisplayInfo) -> [String] {
        guard isUsingCustomQuickResolutions(for: display) else {
            return recommendedQuickResolutionKeys(for: display)
        }
        var list = Array((customQuickResolutionKeysByDisplay[display.persistentKey] ?? []).prefix(Self.maxQuickResolutions))
        if let curKey = display.currentMode?.resolutionKey, !list.contains(curKey) {
            if list.count >= Self.maxQuickResolutions {
                list.removeLast()
            }
            list.insert(curKey, at: 0)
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
        // The currently active resolution is always pinned and cannot be removed
        if mode.isCurrent || display.currentMode?.resolutionKey == mode.resolutionKey {
            return .lockedCurrent
        }

        // Entering custom mode from Smart Recommended seeds fresh from the exact currently visible list
        if !isUsingCustomQuickResolutions(for: display) {
            customQuickResolutionKeysByDisplay[display.persistentKey] = recommendedQuickResolutionKeys(for: display)
            useCustomQuickResolutionsByDisplay[display.persistentKey] = true
        }

        var list = effectiveQuickResolutionKeys(for: display)
        let key = mode.resolutionKey
        if let idx = list.firstIndex(of: key) {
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

    /// Active lower bound (0..95) of the volume slider/mapping.
    public var effectiveVolumeMin: Int {
        enableVolumeRangeLimit ? min(max(volumeRangeMin, 0), 95) : 0
    }

    /// Active upper bound (5..100) of the volume slider/mapping.
    public var effectiveVolumeMax: Int {
        guard enableVolumeRangeLimit else { return 100 }
        return max(effectiveVolumeMin + 5, min(volumeRangeMax, 100))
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
