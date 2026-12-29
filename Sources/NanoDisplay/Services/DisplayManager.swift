import Foundation
import CoreGraphics
import AppKit

public final class DisplayManager {
    public static let shared = DisplayManager()

    private var onReconfiguration: ((CGDisplayChangeSummaryFlags) -> Void)?
    public var onVRRMapUpdated: (() -> Void)?
    private var callbackRegistered = false

    private let nameCacheLock = NSLock()
    private var lastKnownDisplayNames: [CGDirectDisplayID: String] = [:]
    private let modeSwitchQueue = DispatchQueue(label: "local.nanodisplay.modeswitch", qos: .userInitiated)

    private init() {}

    public func invalidateVRRCache() {
        // Pure CoreGraphics mode inspection has no MonitorPanel cache to invalidate.
    }

    public func startObservingReconfiguration(_ handler: @escaping (CGDisplayChangeSummaryFlags) -> Void) {
        self.onReconfiguration = handler
        guard !callbackRegistered else { return }
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        CGDisplayRegisterReconfigurationCallback({ _, flags, userInfo in
            guard let userInfo else { return }
            if flags.contains(.beginConfigurationFlag) {
                return
            }
            let manager = Unmanaged<DisplayManager>.fromOpaque(userInfo).takeUnretainedValue()
            DispatchQueue.main.async {
                manager.onReconfiguration?(flags)
            }
        }, userInfo)
        callbackRegistered = true
    }

    public func fetchOnlineDisplays() -> [DisplayInfo] {
        var displayCount: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &displayCount) == .success, displayCount > 0 else {
            return []
        }

        var displayIDs = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        guard CGGetOnlineDisplayList(displayCount, &displayIDs, &displayCount) == .success else {
            return []
        }

        let screenNameMap = buildScreenNameMap()
        var results: [DisplayInfo] = []

        for displayID in displayIDs.prefix(Int(displayCount)) {
            if CGDisplayIsOnline(displayID) == 0 { continue }

            let vendorID = CGDisplayVendorNumber(displayID)
            let productID = CGDisplayModelNumber(displayID)
            let serialNumber = CGDisplaySerialNumber(displayID)
            let isBuiltin = CGDisplayIsBuiltin(displayID) != 0
            let isMain = CGDisplayIsMain(displayID) != 0
            let isMirrored = CGDisplayIsInMirrorSet(displayID) != 0
            let rawMirrorMaster = CGDisplayMirrorsDisplay(displayID)
            let mirrorMasterID: CGDirectDisplayID? = (rawMirrorMaster != kCGNullDirectDisplay) ? rawMirrorMaster : nil
            let physicalSize = CGDisplayScreenSize(displayID)
            let name = resolveDisplayName(displayID: displayID, screenNameMap: screenNameMap, isBuiltin: isBuiltin)

            let currentCGMode = CGDisplayCopyDisplayMode(displayID)
            let currentMode = currentCGMode.map { makeModeItem(from: $0, isCurrent: true) }
            let modes = fetchModes(for: displayID, currentCGMode: currentCGMode, currentIsVRR: currentMode?.isVRR ?? false)

            let nativeMode = modes.first(where: { !$0.isHiDPI }) ?? currentMode
            let nativeW = nativeMode?.pixelWidth ?? currentMode?.pixelWidth ?? 0
            let nativeH = nativeMode?.pixelHeight ?? currentMode?.pixelHeight ?? 0

            let info = DisplayInfo(
                id: displayID,
                name: name,
                vendorID: vendorID,
                productID: productID,
                serialNumber: serialNumber,
                isBuiltin: isBuiltin,
                isMain: isMain,
                isMirrored: isMirrored,
                mirrorMasterID: mirrorMasterID,
                physicalSizeMM: physicalSize,
                currentMode: currentMode,
                nativePixelWidth: nativeW,
                nativePixelHeight: nativeH,
                availableModes: modes
            )
            results.append(info)
        }

        return results.sorted { lhs, rhs in
            if lhs.isMain != rhs.isMain { return lhs.isMain }
            if lhs.isBuiltin != rhs.isBuiltin { return !lhs.isBuiltin }
            return lhs.id < rhs.id
        }
    }

    private func resolveDisplayName(
        displayID: CGDirectDisplayID,
        screenNameMap: [CGDirectDisplayID: String],
        isBuiltin: Bool
    ) -> String {
        if let live = screenNameMap[displayID], !live.isEmpty {
            nameCacheLock.lock()
            lastKnownDisplayNames[displayID] = live
            nameCacheLock.unlock()
            return live
        }
        nameCacheLock.lock()
        let cached = lastKnownDisplayNames[displayID]
        nameCacheLock.unlock()
        if let cached, !cached.isEmpty {
            return cached
        }
        return isBuiltin ? "内置显示器" : "外接显示器 #\(displayID)"
    }

    private func buildScreenNameMap() -> [CGDirectDisplayID: String] {
        var map: [CGDirectDisplayID: String] = [:]
        for screen in NSScreen.screens {
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                map[CGDirectDisplayID(num.uint32Value)] = screen.localizedName
            }
        }
        return map
    }

    private func makeModeItem(from mode: CGDisplayMode, isCurrent: Bool) -> DisplayModeItem {
        let isHiDPI = mode.pixelWidth > mode.width || mode.pixelHeight > mode.height
        let isVRR = (mode.ioFlags & 0x40000000) != 0
        let roundedHz = Int(mode.refreshRate.rounded())
        let id = "\(mode.width)x\(mode.height)_\(isHiDPI ? "2x" : "1x")_\(roundedHz)Hz_\(isVRR ? "vrr" : "fix")_\(mode.ioDisplayModeID)"
        return DisplayModeItem(
            id: id,
            ioModeID: mode.ioDisplayModeID,
            width: mode.width,
            height: mode.height,
            pixelWidth: mode.pixelWidth,
            pixelHeight: mode.pixelHeight,
            refreshRate: mode.refreshRate,
            isHiDPI: isHiDPI,
            isVRR: isVRR,
            isCurrent: isCurrent,
            ioFlags: mode.ioFlags,
            cgMode: mode
        )
    }

    private func fetchModes(
        for displayID: CGDirectDisplayID,
        currentCGMode: CGDisplayMode?,
        currentIsVRR: Bool
    ) -> [DisplayModeItem] {
        let options: CFDictionary = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue as Any] as CFDictionary
        guard let rawModes = CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode] else {
            return []
        }

        let currentIOModeID = currentCGMode?.ioDisplayModeID
        let currentFlags = currentCGMode?.ioFlags

        struct ModeGroupKey: Hashable {
            let width: Int
            let height: Int
            let isHiDPI: Bool
            let roundedHz: Int
            let isVRR: Bool
        }

        var bestByGroup: [ModeGroupKey: DisplayModeItem] = [:]

        for cgMode in rawModes {
            guard cgMode.isUsableForDesktopGUI() else { continue }
            guard cgMode.width >= 800, cgMode.height >= 450 else { continue }

            let isCurrent = (currentIOModeID != nil && cgMode.ioDisplayModeID == currentIOModeID)
            let item = makeModeItem(from: cgMode, isCurrent: isCurrent)
            let key = ModeGroupKey(
                width: item.width,
                height: item.height,
                isHiDPI: item.isHiDPI,
                roundedHz: item.roundedRefreshRate,
                isVRR: item.isVRR
            )

            if let existing = bestByGroup[key] {
                if item.isCurrent {
                    bestByGroup[key] = item
                } else if !existing.isCurrent {
                    let itemMatchesFlags = (currentFlags != nil && item.ioFlags == currentFlags)
                    let existingMatchesFlags = (currentFlags != nil && existing.ioFlags == currentFlags)
                    if itemMatchesFlags && !existingMatchesFlags {
                        bestByGroup[key] = item
                    } else if itemMatchesFlags == existingMatchesFlags && item.ioModeID > existing.ioModeID {
                        bestByGroup[key] = item
                    }
                }
            } else {
                bestByGroup[key] = item
            }
        }

        return bestByGroup.values.sorted { lhs, rhs in
            if lhs.width != rhs.width { return lhs.width > rhs.width }
            if lhs.height != rhs.height { return lhs.height > rhs.height }
            if lhs.isHiDPI != rhs.isHiDPI { return lhs.isHiDPI }
            if lhs.refreshRate != rhs.refreshRate { return lhs.refreshRate > rhs.refreshRate }
            let lhsMatchesVRR = (lhs.isVRR == currentIsVRR)
            let rhsMatchesVRR = (rhs.isVRR == currentIsVRR)
            if lhsMatchesVRR != rhsMatchesVRR { return lhsMatchesVRR }
            return !lhs.isVRR && rhs.isVRR
        }
    }

    /// Resolves a fresh live CGDisplayMode matching `mode.ioModeID` right before modeset so a stale
    /// CGDisplayMode captured prior to sleep/reconfiguration can never be handed to WindowServer.
    private func resolveFreshCGMode(for displayID: CGDirectDisplayID, matching mode: DisplayModeItem) -> CGDisplayMode? {
        let options: CFDictionary = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue as Any] as CFDictionary
        if let liveModes = CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode] {
            if let exact = liveModes.first(where: { $0.ioDisplayModeID == mode.ioModeID }) {
                return exact
            }
            if let byGeometry = liveModes.first(where: {
                $0.width == mode.width &&
                $0.height == mode.height &&
                ($0.pixelWidth > $0.width) == mode.isHiDPI &&
                Int($0.refreshRate.rounded()) == mode.roundedRefreshRate
            }) {
                return byGeometry
            }
        }
        return mode.cgMode
    }

    @discardableResult
    public func switchDisplay(_ displayID: CGDirectDisplayID, to mode: DisplayModeItem) -> Bool {
        guard let targetCGMode = resolveFreshCGMode(for: displayID, matching: mode) else { return false }

        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let cfg = config else {
            return false
        }

        let configureErr = CGConfigureDisplayWithDisplayMode(cfg, displayID, targetCGMode, nil)
        guard configureErr == .success else {
            CGCancelDisplayConfiguration(cfg)
            return false
        }

        let completeErr = CGCompleteDisplayConfiguration(cfg, .permanently)
        return completeErr == .success
    }

    /// Runs `CGCompleteDisplayConfiguration` strictly off the main thread so HiDPI 2x framebuffer
    /// reallocation inside WindowServer never stalls SwiftUI / AppKit main-thread event processing.
    public func switchDisplayAsync(_ displayID: CGDirectDisplayID, to mode: DisplayModeItem, completion: @escaping (Bool) -> Void) {
        modeSwitchQueue.async { [weak self] in
            let ok = self?.switchDisplay(displayID, to: mode) ?? false
            DispatchQueue.main.async {
                completion(ok)
            }
        }
    }
}
