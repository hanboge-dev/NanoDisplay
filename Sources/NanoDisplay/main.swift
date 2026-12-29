import Foundation
import AppKit
import CoreGraphics

// Fast, zero-AppKit, strictly read-only (`preflight=yes`) EventTap permission probe used by
// MediaKeyController across macOS 14, 15, 26, and 27.
// IMPORTANT: Use `CGPreflightPostEventAccess()` instead of `AXIsProcessTrusted()` because on macOS 14 Sonoma,
// `AXIsProcessTrusted()` internally triggers `universalAccessAuthWarn`, which re-inserts a disabled (OFF)
// NanoDisplay row back into System Settings right after the user clicks '-' delete!
// `CGPreflightPostEventAccess()` in a fresh PID has zero stale cache AND never touches `universalAccessAuthWarn`.
if CommandLine.arguments.contains("--check-ax") {
    let trusted = CGPreflightPostEventAccess()
    exit(trusted ? 0 : 1)
}

private func runLiveProbe() {
    print("=== NanoDisplay (ND) Live Hardware Probe ===")
    let displays = DisplayManager.shared.fetchOnlineDisplays()
    print("Online displays found: \(displays.count)")

    for d in displays {
        print("\n--- Display #\(d.id): \(d.name) ---")
        print("Vendor: 0x\(d.vendorHex) (\(d.vendorID)), Product: 0x\(d.productHex) (\(d.productID)), Serial: \(d.serialNumber)")
        print("Builtin: \(d.isBuiltin), Main: \(d.isMain), Native: \(d.nativePixelWidth)x\(d.nativePixelHeight)")
        if let cur = d.currentMode {
            print("Current Mode: \(cur.resolutionLabel) (backing \(cur.pixelLabel)) HiDPI=\(cur.isHiDPI) @ \(cur.refreshLabel) ioModeID=\(cur.ioModeID)")
        }
        print("Total deduplicated desktop modes: \(d.availableModes.count)")
        let hidpiModes = d.availableModes.filter { $0.isHiDPI }
        print("HiDPI modes (\(hidpiModes.count)) sample:")
        for m in hidpiModes.prefix(8) {
            print("  - \(m.resolutionLabel) (\(m.pixelLabel)) @ \(m.refreshLabel)\(m.isCurrent ? " [CURRENT]" : "")")
        }

        let recs = HiDPIRecommendationEngine.recommend(for: d)
        print("Adaptive HiDPI Recommendations (\(recs.count)):")
        for rec in recs {
            let mode = HiDPIRecommendationEngine.bestMatchingMode(for: rec, in: d)
            let status = mode.map { "\($0.refreshLabel)\($0.isCurrent ? " [CURRENT]" : "")" } ?? "not unlocked"
            let ppiStr = rec.logicalPPI.map { "~\($0) PPI" } ?? ""
            print("  #\(rec.priority) [\(rec.tag.rawValue)] \(rec.resolutionLabel) (backing \(rec.backingLabel)) \(ppiStr) -> \(status) | \(rec.reason)")
        }

        let summary = HiDPIOverrideManager.shared.readOverrideSummary(for: d)
        print("Override file: \(summary.filePath)")
        print("  exists=\(summary.fileExists), rawEntries=\(summary.rawEntryCount), parsedHiDPI=\(summary.hiDPIResolutions.count), smoothScaling=\(summary.looksLikeSmoothScaling)")
        let has2048 = summary.hiDPIResolutions.contains(CustomHiDPIEntry(width: 2048, height: 1152, isHiDPI: true))
        print("  contains 2048x1152 HiDPI: \(has2048)")

        print("DDC/CI IOAVService supported: \(DDCController.shared.isIOAVSupported)")
        if !d.isBuiltin {
            let vcpList: [(String, VCPCode)] = [
                ("Brightness (0x10)", .brightness),
                ("Contrast   (0x12)", .contrast),
                ("Volume     (0x62)", .audioVolume),
                ("Mute       (0x8D)", .audioMute),
                ("InputSrc   (0x60)", .inputSource)
            ]
            for (label, code) in vcpList {
                if let res = DDCController.shared.readVCPSync(display: d, vcp: code) {
                    let hex = res.rawReply.map { String(format: "%02x", $0) }.joined(separator: " ")
                    print("  \(label): current=\(res.current), max=\(res.maximum) [raw: \(hex)]")
                } else {
                    print("  \(label): <no reply>")
                }
                usleep(15_000)
            }
        }
    }
    print("\n=== Probe Complete ===")
}

if CommandLine.arguments.contains("--probe") {
    _ = NSApplication.shared
    runLiveProbe()
} else {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        let delegate = AppController.shared
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
