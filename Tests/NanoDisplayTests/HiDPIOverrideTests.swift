import XCTest
@testable import NanoDisplay

final class HiDPIOverrideTests: XCTestCase {

    func testDDCPacketGenerationAndChecksums() {
        // Write brightness = 70 (0x0046) to VCP 0x10
        let writePkt = DDCController.makeWritePacket(vcp: VCPCode.brightness.rawValue, value: 70)
        XCTAssertEqual(writePkt.count, 6)
        XCTAssertEqual(writePkt[0], 0x84)
        XCTAssertEqual(writePkt[1], 0x03)
        XCTAssertEqual(writePkt[2], 0x10)
        XCTAssertEqual(writePkt[3], 0x00)
        XCTAssertEqual(writePkt[4], 0x46)
        let expectedWriteChecksum: UInt8 = 0x6E ^ 0x51 ^ 0x84 ^ 0x03 ^ 0x10 ^ 0x00 ^ 0x46
        XCTAssertEqual(writePkt[5], expectedWriteChecksum)

        // Read brightness VCP 0x10
        let readPkt = DDCController.makeReadRequestPacket(vcp: VCPCode.brightness.rawValue)
        XCTAssertEqual(readPkt.count, 4)
        XCTAssertEqual(readPkt[0], 0x82)
        XCTAssertEqual(readPkt[1], 0x01)
        XCTAssertEqual(readPkt[2], 0x10)
        let expectedReadChecksum: UInt8 = 0x6E ^ 0x51 ^ 0x82 ^ 0x01 ^ 0x10
        XCTAssertEqual(readPkt[3], expectedReadChecksum)
    }

    func testDDCReadReplyParsing() {
        // Valid reply: brightness current=70 (0x0046), max=100 (0x0064)
        var reply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x46, 0x00, 0x00]
        var chk: UInt8 = 0x50
        for i in 0..<10 {
            chk ^= reply[i]
        }
        reply[10] = chk

        let parsed = DDCController.parseReadReply(reply, expectedVCP: 0x10)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.current, 70)
        XCTAssertEqual(parsed?.maximum, 100)

        // Corrupted checksum should fail
        reply[10] ^= 0xFF
        XCTAssertNil(DDCController.parseReadReply(reply, expectedVCP: 0x10))
    }

    func testHiDPIEntryEncodingAndDecoding() {
        let encodedHiDPI = HiDPIOverrideManager.encodeEntry(width: 4096, height: 2304, hiDPIFlag: true)
        XCTAssertEqual(encodedHiDPI.count, 16)
        XCTAssertEqual(encodedHiDPI.map { String(format: "%02x", $0) }.joined(), "00001000000009000000000900200000")

        let decoded = HiDPIOverrideManager.decodeEntry(encodedHiDPI)
        XCTAssertEqual(decoded?.width, 4096)
        XCTAssertEqual(decoded?.height, 2304)
        XCTAssertEqual(decoded?.isHiDPIFlag, true)

        let encodedLoDPI = HiDPIOverrideManager.encodeEntry(width: 2048, height: 1152, hiDPIFlag: false)
        XCTAssertEqual(encodedLoDPI.count, 8)
        let decodedLo = HiDPIOverrideManager.decodeEntry(encodedLoDPI)
        XCTAssertEqual(decodedLo?.width, 2048)
        XCTAssertEqual(decodedLo?.height, 1152)
        XCTAssertEqual(decodedLo?.isHiDPIFlag, false)
    }

    func testBuildAndReadOverridePlistRoundTrip() throws {
        let custom = [CustomHiDPIEntry(width: 2048, height: 1152, isHiDPI: true)]
        let data = try HiDPIOverrideManager.buildOverridePlistData(
            vendorID: 1507,
            productID: 42274,
            entries: custom,
            includeSmoothScaling: true,
            nativeWidth: 2560,
            nativeHeight: 1440
        )

        let tmpFile = FileManager.default.temporaryDirectory.appendingPathComponent("test-override-\(UUID().uuidString).plist")
        try data.write(to: tmpFile)
        defer { try? FileManager.default.removeItem(at: tmpFile) }

        let summary = HiDPIOverrideManager.shared.readOverrideSummary(atPath: tmpFile.path)
        XCTAssertTrue(summary.fileExists)
        XCTAssertTrue(summary.looksLikeSmoothScaling)
        XCTAssertTrue(summary.hiDPIResolutions.contains(CustomHiDPIEntry(width: 2048, height: 1152, isHiDPI: true)))
        XCTAssertTrue(summary.hiDPIResolutions.contains(CustomHiDPIEntry(width: 1920, height: 1080, isHiDPI: true)))
        XCTAssertTrue(summary.hiDPIResolutions.contains(CustomHiDPIEntry(width: 2560, height: 1440, isHiDPI: true)))
    }

    func testAdaptiveHiDPIRecommendationsForCommonDisplays() {
        // 27" 2K QHD -> 2048x1152 should be #1 optimal
        let qhd27 = HiDPIRecommendationEngine.recommend(
            nativeWidth: 2560,
            nativeHeight: 1440,
            physicalSizeMM: CGSize(width: 601, height: 340)
        )
        XCTAssertEqual(qhd27.first?.width, 2048)
        XCTAssertEqual(qhd27.first?.height, 1152)
        XCTAssertEqual(qhd27.first?.tag, .optimal)
        XCTAssertTrue(qhd27.contains(where: { $0.width == 1920 && $0.height == 1080 }))
        XCTAssertTrue(qhd27.contains(where: { $0.width == 2560 && $0.height == 1440 }))

        // 27" 4K UHD -> 2560x1440 optimal + 1920x1080 pixelPerfect
        let uhd27 = HiDPIRecommendationEngine.recommend(
            nativeWidth: 3840,
            nativeHeight: 2160,
            physicalSizeMM: CGSize(width: 597, height: 336)
        )
        XCTAssertEqual(uhd27.first?.width, 2560)
        XCTAssertEqual(uhd27.first?.height, 1440)
        XCTAssertTrue(uhd27.contains(where: { $0.width == 1920 && $0.height == 1080 && $0.tag == .pixelPerfect }))

        // 32" 4K UHD -> 3008x1692 optimal
        let uhd32 = HiDPIRecommendationEngine.recommend(
            nativeWidth: 3840,
            nativeHeight: 2160,
            physicalSizeMM: CGSize(width: 708, height: 398)
        )
        XCTAssertEqual(uhd32.first?.width, 3008)
        XCTAssertEqual(uhd32.first?.height, 1692)

        // 24" 1080p -> 1920x1080 HiDPI optimal
        let fhd24 = HiDPIRecommendationEngine.recommend(
            nativeWidth: 1920,
            nativeHeight: 1080,
            physicalSizeMM: CGSize(width: 527, height: 296)
        )
        XCTAssertEqual(fhd24.first?.width, 1920)
        XCTAssertEqual(fhd24.first?.height, 1080)

        // 34" 21:9 Ultrawide 3440x1440 -> ~80% width aligned
        let uw34 = HiDPIRecommendationEngine.recommend(
            nativeWidth: 3440,
            nativeHeight: 1440,
            physicalSizeMM: CGSize(width: 797, height: 334)
        )
        XCTAssertEqual(uw34.first?.tag, .optimal)
        XCTAssertEqual(uw34.first?.width, 2752)
    }

    @MainActor
    func testVolumeRangeMappingRoundTrip() {
        let settings = AppSettings.shared
        let origEnabled = settings.enableVolumeRangeLimit
        let origMin = settings.volumeRangeMin
        let origMax = settings.volumeRangeMax
        defer {
            settings.enableVolumeRangeLimit = origEnabled
            settings.volumeRangeMin = origMin
            settings.volumeRangeMax = origMax
        }

        settings.enableVolumeRangeLimit = true
        settings.volumeRangeMin = 10
        settings.volumeRangeMax = 50

        XCTAssertEqual(settings.mapUserVolumeToHardware(0), 0)
        XCTAssertEqual(settings.mapUserVolumeToHardware(50), 30)
        XCTAssertEqual(settings.mapUserVolumeToHardware(100), 50)

        XCTAssertEqual(settings.mapHardwareVolumeToUser(0), 0)
        XCTAssertEqual(settings.mapHardwareVolumeToUser(30), 50)
        XCTAssertEqual(settings.mapHardwareVolumeToUser(50), 100)
    }

    @MainActor
    func testQuickResolutionFourItemCap() {
        let settings = AppSettings.shared
        let dummyDisplay = DisplayInfo(
            id: 999999,
            name: "TestDisplay",
            vendorID: 1234,
            productID: 5678,
            serialNumber: 9012,
            isBuiltin: false,
            isMain: false,
            physicalSizeMM: CGSize(width: 600, height: 340),
            currentMode: nil,
            nativePixelWidth: 2560,
            nativePixelHeight: 1440,
            availableModes: []
        )
        defer {
            settings.customQuickResolutionKeysByDisplay.removeValue(forKey: dummyDisplay.persistentKey)
            settings.useCustomQuickResolutionsByDisplay.removeValue(forKey: dummyDisplay.persistentKey)
        }

        let modes = [
            DisplayModeItem(id: "m1", ioModeID: 1, width: 2048, height: 1152, pixelWidth: 4096, pixelHeight: 2304, refreshRate: 144, isHiDPI: true, isVRR: false, isCurrent: true, ioFlags: 0, cgMode: nil),
            DisplayModeItem(id: "m2", ioModeID: 2, width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, refreshRate: 144, isHiDPI: true, isVRR: false, isCurrent: false, ioFlags: 0, cgMode: nil),
            DisplayModeItem(id: "m3", ioModeID: 3, width: 2304, height: 1296, pixelWidth: 4608, pixelHeight: 2592, refreshRate: 144, isHiDPI: true, isVRR: false, isCurrent: false, ioFlags: 0, cgMode: nil),
            DisplayModeItem(id: "m4", ioModeID: 4, width: 2544, height: 1431, pixelWidth: 5088, pixelHeight: 2862, refreshRate: 144, isHiDPI: true, isVRR: false, isCurrent: false, ioFlags: 0, cgMode: nil),
            DisplayModeItem(id: "m5", ioModeID: 5, width: 1680, height: 945, pixelWidth: 3360, pixelHeight: 1890, refreshRate: 144, isHiDPI: true, isVRR: false, isCurrent: false, ioFlags: 0, cgMode: nil)
        ]

        let displayWithCurrent = DisplayInfo(
            id: 999999,
            name: "TestDisplay",
            vendorID: 1234,
            productID: 5678,
            serialNumber: 9012,
            isBuiltin: false,
            isMain: false,
            physicalSizeMM: CGSize(width: 600, height: 340),
            currentMode: modes[0],
            nativePixelWidth: 2560,
            nativePixelHeight: 1440,
            availableModes: modes
        )
        settings.setUseCustomQuickResolutions(false, for: displayWithCurrent)
        settings.customQuickResolutionKeysByDisplay[displayWithCurrent.persistentKey] = [modes[0].resolutionKey]
        settings.useCustomQuickResolutionsByDisplay[displayWithCurrent.persistentKey] = true

        // Active current resolution cannot be removed
        XCTAssertEqual(settings.togglePinnedToMenuBar(modes[0], for: displayWithCurrent), .lockedCurrent)
        XCTAssertEqual(settings.togglePinnedToMenuBar(modes[1], for: displayWithCurrent), .added)
        XCTAssertEqual(settings.togglePinnedToMenuBar(modes[2], for: displayWithCurrent), .added)
        XCTAssertEqual(settings.togglePinnedToMenuBar(modes[3], for: displayWithCurrent), .added)
        // 5th item must be rejected until one is removed
        XCTAssertEqual(settings.togglePinnedToMenuBar(modes[4], for: displayWithCurrent), .limitReached)
        XCTAssertEqual(settings.effectiveQuickResolutionKeys(for: displayWithCurrent).count, 4)

        // Removing 1 item leaves exactly 3 (never removes 2)
        XCTAssertEqual(settings.togglePinnedToMenuBar(modes[3], for: displayWithCurrent), .removed)
        XCTAssertEqual(settings.effectiveQuickResolutionKeys(for: displayWithCurrent).count, 3)
        XCTAssertEqual(settings.togglePinnedToMenuBar(modes[4], for: displayWithCurrent), .added)
        XCTAssertEqual(settings.effectiveQuickResolutionKeys(for: displayWithCurrent).count, 4)

        // Reordering preserves exact custom top-to-bottom order (even moving active resolution)
        let beforeMove = settings.effectiveQuickResolutionKeys(for: displayWithCurrent)
        settings.moveQuickResolution(from: 0, to: 2, for: displayWithCurrent)
        let afterMove = settings.effectiveQuickResolutionKeys(for: displayWithCurrent)
        XCTAssertEqual(afterMove.count, 4)
        XCTAssertEqual(afterMove[2], beforeMove[0])
        XCTAssertEqual(afterMove[0], beforeMove[1])

        // Temporarily switching to a 5th unpinned resolution must NEVER evict the user's 4 saved custom slots
        let trialModes = modes.enumerated().map { idx, m in
            DisplayModeItem(
                id: m.id, ioModeID: m.ioModeID, width: m.width, height: m.height,
                pixelWidth: m.pixelWidth, pixelHeight: m.pixelHeight, refreshRate: m.refreshRate,
                isHiDPI: m.isHiDPI, isVRR: m.isVRR, isCurrent: idx == 3, ioFlags: 0, cgMode: nil
            )
        }
        let displayOnTrialMode = DisplayInfo(
            id: 999999, name: "TestDisplay", vendorID: 1234, productID: 5678, serialNumber: 9012,
            isBuiltin: false, isMain: false, physicalSizeMM: CGSize(width: 600, height: 340),
            currentMode: trialModes[3], nativePixelWidth: 2560, nativePixelHeight: 1440, availableModes: trialModes
        )
        XCTAssertEqual(settings.effectiveQuickResolutionKeys(for: displayOnTrialMode), afterMove)

        // Smart Recommended mode (default fresh install): switching currentMode between rows 1..4 must NEVER
        // promote the newly selected row to row 1 — every row must remain stationary under the cursor.
        settings.setUseCustomQuickResolutions(false, for: displayWithCurrent)
        let smartOrderRow1 = settings.effectiveQuickResolutionKeys(for: displayWithCurrent)
        XCTAssertEqual(smartOrderRow1.count, 4)

        let row2ActiveModes = modes.enumerated().map { idx, m in
            DisplayModeItem(
                id: m.id, ioModeID: m.ioModeID, width: m.width, height: m.height,
                pixelWidth: m.pixelWidth, pixelHeight: m.pixelHeight, refreshRate: m.refreshRate,
                isHiDPI: m.isHiDPI, isVRR: m.isVRR, isCurrent: idx == 1, ioFlags: 0, cgMode: nil
            )
        }
        let displayOnRow2 = DisplayInfo(
            id: 999999, name: "TestDisplay", vendorID: 1234, productID: 5678, serialNumber: 9012,
            isBuiltin: false, isMain: false, physicalSizeMM: CGSize(width: 600, height: 340),
            currentMode: row2ActiveModes[1], nativePixelWidth: 2560, nativePixelHeight: 1440, availableModes: row2ActiveModes
        )
        let smartOrderRow2 = settings.effectiveQuickResolutionKeys(for: displayOnRow2)
        XCTAssertEqual(smartOrderRow2, smartOrderRow1, "Switching to row 2 in Smart Recommended mode must not jump row 2 to row 1")
    }

    func testFuzzyResolutionSearchMatchesWidthOrHeightOrPairs() {
        let m2048 = DisplayModeItem(id: "a", ioModeID: 1, width: 2048, height: 1152, pixelWidth: 4096, pixelHeight: 2304, refreshRate: 144, isHiDPI: true, isVRR: false, isCurrent: false, ioFlags: 0, cgMode: nil)
        let mTall = DisplayModeItem(id: "b", ioModeID: 2, width: 3072, height: 2048, pixelWidth: 6144, pixelHeight: 4096, refreshRate: 60, isHiDPI: true, isVRR: false, isCurrent: false, ioFlags: 0, cgMode: nil)
        let m1920 = DisplayModeItem(id: "c", ioModeID: 3, width: 1920, height: 1080, pixelWidth: 1920, pixelHeight: 1080, refreshRate: 144, isHiDPI: false, isVRR: false, isCurrent: false, ioFlags: 0, cgMode: nil)

        // Single number matches EITHER width OR height
        XCTAssertTrue(m2048.matchesSearchQuery("2048"))
        XCTAssertTrue(mTall.matchesSearchQuery("2048"))
        XCTAssertFalse(m1920.matchesSearchQuery("2048"))
        XCTAssertTrue(m2048.matchesSearchQuery("1152"))

        // Pairs with any separator (×, x, *, space)
        XCTAssertTrue(m2048.matchesSearchQuery("2048×1152"))
        XCTAssertTrue(m2048.matchesSearchQuery("2048 1152"))
        XCTAssertTrue(m2048.matchesSearchQuery("2048*1152"))
        XCTAssertFalse(mTall.matchesSearchQuery("2048 1152"))
    }

    @MainActor
    func testOnlyHiDPIFilterPerDisplayDefaultsAndSync() {
        let mHi1 = DisplayModeItem(id: "h1", ioModeID: 1, width: 2048, height: 1152, pixelWidth: 4096, pixelHeight: 2304, refreshRate: 144, isHiDPI: true, isVRR: false, isCurrent: true, ioFlags: 0, cgMode: nil)
        let mHi2 = DisplayModeItem(id: "h2", ioModeID: 2, width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, refreshRate: 144, isHiDPI: true, isVRR: false, isCurrent: false, ioFlags: 0, cgMode: nil)
        let mLo = DisplayModeItem(id: "l1", ioModeID: 3, width: 2560, height: 1440, pixelWidth: 2560, pixelHeight: 1440, refreshRate: 144, isHiDPI: false, isVRR: false, isCurrent: false, ioFlags: 0, cgMode: nil)

        let multiHiDisplay = DisplayInfo(
            id: 9901, name: "Test2K", vendorID: 0x1111, productID: 0x2222, serialNumber: 1,
            isBuiltin: false, isMain: true, physicalSizeMM: CGSize(width: 597, height: 336),
            currentMode: mHi1, nativePixelWidth: 2560, nativePixelHeight: 1440,
            availableModes: [mHi1, mHi2, mLo]
        )
        let singleHiDisplay = DisplayInfo(
            id: 9902, name: "Test1Hi", vendorID: 0x1111, productID: 0x3333, serialNumber: 2,
            isBuiltin: false, isMain: false, physicalSizeMM: CGSize(width: 597, height: 336),
            currentMode: mLo, nativePixelWidth: 2560, nativePixelHeight: 1440,
            availableModes: [mHi1, mLo]
        )

        let settings = AppSettings.shared
        settings.onlyHiDPIByDisplay.removeValue(forKey: multiHiDisplay.persistentKey)
        settings.onlyHiDPIByDisplay.removeValue(forKey: singleHiDisplay.persistentKey)
        defer {
            settings.onlyHiDPIByDisplay.removeValue(forKey: multiHiDisplay.persistentKey)
            settings.onlyHiDPIByDisplay.removeValue(forKey: singleHiDisplay.persistentKey)
        }

        // Defaults: > 1 unique HiDPI -> true; <= 1 unique HiDPI -> false
        XCTAssertTrue(settings.isOnlyHiDPI(for: multiHiDisplay))
        XCTAssertFalse(settings.isOnlyHiDPI(for: singleHiDisplay))

        // Turning OFF for multiHiDisplay persists and doesn't affect other displays
        settings.setOnlyHiDPI(false, for: multiHiDisplay)
        XCTAssertFalse(settings.isOnlyHiDPI(for: multiHiDisplay))

        // Turning ON again restores filtering
        settings.setOnlyHiDPI(true, for: multiHiDisplay)
        XCTAssertTrue(settings.isOnlyHiDPI(for: multiHiDisplay))
    }

    func testRetinaHighPPIDisplaysRecommendReadable2xTiersAndStandardLadder() {
        // Apple Virtual / 15" Retina 2880x1800 (23.7" = 143 PPI or 15.4" = 221 PPI) must recommend 1440x900 (#1),
        // NEVER microscopic 2304x1440!
        let vmRetina = HiDPIRecommendationEngine.recommend(
            nativeWidth: 2880,
            nativeHeight: 1800,
            physicalSizeMM: CGSize(width: 510, height: 319)
        )
        XCTAssertEqual(vmRetina.first?.width, 1440)
        XCTAssertEqual(vmRetina.first?.height, 900)
        XCTAssertEqual(vmRetina.first?.tag, .optimal)
        XCTAssertTrue(vmRetina.contains(where: { $0.width == 1280 && $0.height == 800 }))
        XCTAssertTrue(vmRetina.contains(where: { $0.width == 1680 && $0.height == 1050 }))
        XCTAssertTrue(vmRetina.contains(where: { $0.width == 1920 && $0.height == 1200 }))

        // Standard ladder for 2560x1440 must include lower large-text tiers (1280x720, 1440x810, 1600x900)
        // all with even dimensions matching 16:9
        let ladder2K = HiDPIRecommendationEngine.standardScalingPresets(nativeWidth: 2560, nativeHeight: 1440)
        XCTAssertTrue(ladder2K.contains(where: { $0.width == 1280 && $0.height == 720 }))
        XCTAssertTrue(ladder2K.contains(where: { $0.width == 1440 && $0.height == 810 }))
        XCTAssertTrue(ladder2K.contains(where: { $0.width == 1600 && $0.height == 900 }))
        XCTAssertTrue(ladder2K.allSatisfy { $0.width % 2 == 0 && $0.height % 2 == 0 })

        // Smooth scaling also covers lower large-text tiers (e.g. 1280x800 on 2880x1800)
        let smooth2880 = HiDPIOverrideManager.generateSmoothScalingHiDPI(nativeWidth: 2880, nativeHeight: 1800)
        XCTAssertTrue(smooth2880.contains(CustomHiDPIEntry(width: 1280, height: 800, isHiDPI: true)))
        XCTAssertTrue(smooth2880.contains(CustomHiDPIEntry(width: 1440, height: 900, isHiDPI: true)))
    }

    func testUserCustomHiDPIKeysExtractsOnlyHandAddedCustomEntries() {
        var smoothEntries = HiDPIOverrideManager.generateSmoothScalingHiDPI(nativeWidth: 2560, nativeHeight: 1440)
        // Add legacy odd-height smooth entry + hand-typed custom 1111x1111
        smoothEntries.append(CustomHiDPIEntry(width: 2544, height: 1431, isHiDPI: true))
        smoothEntries.append(CustomHiDPIEntry(width: 1111, height: 1111, isHiDPI: true))
        let summary = OverrideFileSummary(
            fileExists: true,
            filePath: "/tmp/test",
            rawEntryCount: smoothEntries.count,
            hiDPIResolutions: smoothEntries,
            loDPIOnlyResolutions: [],
            looksLikeSmoothScaling: true
        )
        let display = DisplayInfo(
            id: 777, name: "2KMonitor", vendorID: 1, productID: 2, serialNumber: 3,
            isBuiltin: false, isMain: true, physicalSizeMM: CGSize(width: 600, height: 340),
            currentMode: nil, nativePixelWidth: 2560, nativePixelHeight: 1440, availableModes: []
        )
        let customKeys = HiDPIOverrideManager.userCustomHiDPIKeys(for: display, summary: summary)
        XCTAssertEqual(customKeys, ["1111x1111_hidpi"])
    }

    func testAspectRatioLabelsAndRatioSearchMatching() {
        func mode(_ w: Int, _ h: Int) -> DisplayModeItem {
            DisplayModeItem(id: "\(w)x\(h)", ioModeID: 1, width: w, height: h, pixelWidth: w * 2, pixelHeight: h * 2, refreshRate: 144, isHiDPI: true, isVRR: false, isCurrent: false, ioFlags: 0, cgMode: nil)
        }
        XCTAssertEqual(mode(2560, 1440).aspectRatioText, "16:9")
        XCTAssertEqual(mode(2544, 1431).aspectRatioText, "16:9")
        XCTAssertEqual(mode(2880, 1800).aspectRatioText, "16:10")
        XCTAssertEqual(mode(3440, 1440).aspectRatioText, "21:9")
        XCTAssertEqual(mode(5120, 1440).aspectRatioText, "32:9")
        XCTAssertEqual(mode(800, 600).aspectRatioText, "4:3")
        XCTAssertEqual(mode(1280, 1024).aspectRatioText, "5:4")
        XCTAssertEqual(mode(1111, 1111).aspectRatioText, "1:1")
        XCTAssertTrue(mode(800, 600).matchesSearchQuery("4:3"))
        XCTAssertTrue(mode(2560, 1440).matchesSearchQuery("16：9"))
        XCTAssertFalse(mode(800, 600).matchesSearchQuery("16:9"))
    }

    func testVolumeRangeBoundsStrictNonPushingAnd16StepInvariant() {
        // 1. Minimum span is strictly 16% so every 16-tick keyboard step is >= 1%
        XCTAssertEqual(VolumeRangeBounds.minSpan, 16)
        XCTAssertEqual(VolumeRangeBounds.maxAllowedMin(forMax: 16), 0)
        XCTAssertEqual(VolumeRangeBounds.minAllowedMax(forMin: 0), 16)
        XCTAssertEqual(VolumeRangeBounds.maxAllowedMin(forMax: 100), 84)
        XCTAssertEqual(VolumeRangeBounds.minAllowedMax(forMin: 84), 100)

        // 2. Dragging or typing Min above (Max - 16) MUST stop hard at (Max - 16) and NEVER push Max
        let fixedMax = 30
        XCTAssertEqual(VolumeRangeBounds.clampMin(14, currentMax: fixedMax), 14)
        XCTAssertEqual(VolumeRangeBounds.clampMin(25, currentMax: fixedMax), 14)
        XCTAssertEqual(VolumeRangeBounds.clampMin(100, currentMax: fixedMax), 14)
        XCTAssertEqual(VolumeRangeBounds.clampMin(-10, currentMax: fixedMax), 0)

        // 3. Dragging or typing Max below (Min + 16) MUST stop hard at (Min + 16) and NEVER push Min
        let fixedMin = 20
        XCTAssertEqual(VolumeRangeBounds.clampMax(36, currentMin: fixedMin), 36)
        XCTAssertEqual(VolumeRangeBounds.clampMax(10, currentMin: fixedMin), 36)
        XCTAssertEqual(VolumeRangeBounds.clampMax(0, currentMin: fixedMin), 36)
        XCTAssertEqual(VolumeRangeBounds.clampMax(150, currentMin: fixedMin), 100)

        // 4. Normalizing invalid/inverted pairs always restores 0 <= min <= max - 16 <= 84
        for rawMin in [-5, 0, 14, 50, 90, 120] {
            for rawMax in [-5, 0, 10, 16, 24, 50, 100, 140] {
                let norm = VolumeRangeBounds.normalize(min: rawMin, max: rawMax)
                XCTAssertGreaterThanOrEqual(norm.min, 0)
                XCTAssertLessThanOrEqual(norm.max, 100)
                XCTAssertGreaterThanOrEqual(norm.max - norm.min, VolumeRangeBounds.minSpan)
            }
        }
    }

    func testLocalizationCompletenessPlaceholderParityAndSystemResolution() {
        // 1. System locale resolution maps Chinese variants, Japanese, English, and fallbacks accurately
        XCTAssertEqual(AppLanguage.resolveSystemLanguage(preferredLanguages: ["zh-Hans-CN"]), .zhHans)
        XCTAssertEqual(AppLanguage.resolveSystemLanguage(preferredLanguages: ["zh-Hant-TW"]), .zhHant)
        XCTAssertEqual(AppLanguage.resolveSystemLanguage(preferredLanguages: ["zh-HK"]), .zhHant)
        XCTAssertEqual(AppLanguage.resolveSystemLanguage(preferredLanguages: ["ja-JP"]), .ja)
        XCTAssertEqual(AppLanguage.resolveSystemLanguage(preferredLanguages: ["en-US"]), .en)
        XCTAssertEqual(AppLanguage.resolveSystemLanguage(preferredLanguages: ["fr-FR", "de-DE"]), .en)

        // 2. Every key in zh-Hans must exist, be non-empty, and match format specifiers across ALL 4 languages
        let baseKeys = LocalizationManager.allKeys
        XCTAssertGreaterThan(baseKeys.count, 100)

        func extractSpecifiers(_ s: String) -> [String] {
            let pattern = #"%(\.\d+)?[@df]"#
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
            let ns = s as NSString
            return regex.matches(in: s, range: NSRange(location: 0, length: ns.length))
                .map { ns.substring(with: $0.range) }
        }

        let zhTable = LocalizationManager.table(for: .zhHans)
        for lang in AppLanguage.Resolved.allCases {
            let table = LocalizationManager.table(for: lang)
            for key in baseKeys {
                let val = table[key]
                XCTAssertNotNil(val, "Missing key '\(key)' in \(lang.rawValue)")
                XCTAssertFalse((val ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty value for '\(key)' in \(lang.rawValue)")
                if let baseVal = zhTable[key], let targetVal = val {
                    XCTAssertEqual(
                        extractSpecifiers(baseVal),
                        extractSpecifiers(targetVal),
                        "Format placeholder mismatch for '\(key)' in \(lang.rawValue): base='\(baseVal)' vs target='\(targetVal)'"
                    )
                }
            }
        }
    }

    func testMultiDisplayBrightnessKeyRoutingSyncedExtendedAndMirror() {
        let macbook = DisplayInfo(
            id: 1, name: "Built-in Retina", vendorID: 0x0610, productID: 0xA001, serialNumber: 1,
            isBuiltin: true, isMain: true, isMirrored: false,
            physicalSizeMM: CGSize(width: 300, height: 196),
            currentMode: nil, nativePixelWidth: 3024, nativePixelHeight: 1964, availableModes: []
        )
        let extA = DisplayInfo(
            id: 2, name: "Monitor A", vendorID: 0x10AC, productID: 0x4123, serialNumber: 2,
            isBuiltin: false, isMain: false, isMirrored: false,
            physicalSizeMM: CGSize(width: 600, height: 340),
            currentMode: nil, nativePixelWidth: 2560, nativePixelHeight: 1440, availableModes: []
        )
        let extB = DisplayInfo(
            id: 3, name: "Monitor B", vendorID: 0x1E6D, productID: 0x5B11, serialNumber: 3,
            isBuiltin: false, isMain: false, isMirrored: false,
            physicalSizeMM: CGSize(width: 600, height: 340),
            currentMode: nil, nativePixelWidth: 3840, nativePixelHeight: 2160, availableModes: []
        )

        let tMac = DisplayBrightnessTarget(display: macbook, bounds: CGRect(x: 0, y: 0, width: 1512, height: 982), usesNativeBrightness: true, supportsDDCBrightness: false)
        let tExtA = DisplayBrightnessTarget(display: extA, bounds: CGRect(x: 1512, y: 0, width: 2048, height: 1152), usesNativeBrightness: false, supportsDDCBrightness: true)
        let tExtB = DisplayBrightnessTarget(display: extB, bounds: CGRect(x: 3560, y: 0, width: 1920, height: 1080), usesNativeBrightness: true, supportsDDCBrightness: true)

        // 1. Extended + Synced (default): routes to controlAllSynced with OSD on cursor's screen
        let syncedSnap = MediaKeyRoutingSnapshot(
            enableVolumeKeyControl: true,
            enableSDRBrightnessKeyControl: true,
            targets: [tMac, tExtA, tExtB],
            selectedDisplayID: extA.id,
            linkedMultiDisplay: true,
            isMirrorModeActive: false
        )
        XCTAssertEqual(
            MediaKeyController.resolveBrightnessKeyRoute(snapshot: syncedSnap, mouseLocation: CGPoint(x: 2000, y: 500)),
            .controlAllSynced(osdDisplay: extA)
        )
        XCTAssertEqual(
            MediaKeyController.resolveBrightnessKeyRoute(snapshot: syncedSnap, mouseLocation: CGPoint(x: 400, y: 400)),
            .controlAllSynced(osdDisplay: macbook)
        )

        // 2. Extended + Independent: follows mouse cursor; MacBook built-in passes through natively to macOS!
        let extIndepSnap = MediaKeyRoutingSnapshot(
            enableVolumeKeyControl: true,
            enableSDRBrightnessKeyControl: true,
            targets: [tMac, tExtA, tExtB],
            selectedDisplayID: extA.id,
            linkedMultiDisplay: false,
            isMirrorModeActive: false
        )
        XCTAssertEqual(
            MediaKeyController.resolveBrightnessKeyRoute(snapshot: extIndepSnap, mouseLocation: CGPoint(x: 500, y: 500)),
            .passThroughToMacOS,
            "Mouse on MacBook built-in display must pass straight through to native macOS brightness"
        )
        XCTAssertEqual(
            MediaKeyController.resolveBrightnessKeyRoute(snapshot: extIndepSnap, mouseLocation: CGPoint(x: 2200, y: 500)),
            .controlSingle(extA),
            "Mouse on External Monitor A must control ONLY Monitor A"
        )
        XCTAssertEqual(
            MediaKeyController.resolveBrightnessKeyRoute(snapshot: extIndepSnap, mouseLocation: CGPoint(x: 4000, y: 500)),
            .controlSingle(extB),
            "Mouse on External Monitor B must control ONLY Monitor B"
        )

        // 3. Mirror + Independent: controls ONLY the designated single keyboard primary display (even with 3+ screens)
        let mirrorBounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let mMac = DisplayInfo(id: 1, name: "Built-in", vendorID: 1, productID: 1, serialNumber: 1, isBuiltin: true, isMain: true, isMirrored: true, physicalSizeMM: .zero, currentMode: nil, nativePixelWidth: 3024, nativePixelHeight: 1964, availableModes: [])
        let mExtA = DisplayInfo(id: 2, name: "Monitor A", vendorID: 2, productID: 2, serialNumber: 2, isBuiltin: false, isMain: false, isMirrored: true, mirrorMasterID: 1, physicalSizeMM: .zero, currentMode: nil, nativePixelWidth: 2560, nativePixelHeight: 1440, availableModes: [])
        let mExtB = DisplayInfo(id: 3, name: "Monitor B", vendorID: 3, productID: 3, serialNumber: 3, isBuiltin: false, isMain: false, isMirrored: true, mirrorMasterID: 1, physicalSizeMM: .zero, currentMode: nil, nativePixelWidth: 2560, nativePixelHeight: 1440, availableModes: [])
        let mTargets = [
            DisplayBrightnessTarget(display: mMac, bounds: mirrorBounds, usesNativeBrightness: true, supportsDDCBrightness: false),
            DisplayBrightnessTarget(display: mExtA, bounds: mirrorBounds, usesNativeBrightness: false, supportsDDCBrightness: true),
            DisplayBrightnessTarget(display: mExtB, bounds: mirrorBounds, usesNativeBrightness: false, supportsDDCBrightness: true)
        ]

        // Primary = Monitor A (even if user is currently viewing Monitor B's slider!)
        let mirrorPrimaryExtA = MediaKeyRoutingSnapshot(
            enableVolumeKeyControl: true,
            enableSDRBrightnessKeyControl: true,
            targets: mTargets,
            selectedDisplayID: mExtB.id,
            linkedMultiDisplay: false,
            isMirrorModeActive: true,
            mirrorKeyboardPrimaryKey: mExtA.persistentKey
        )
        XCTAssertEqual(
            MediaKeyController.resolveBrightnessKeyRoute(snapshot: mirrorPrimaryExtA, mouseLocation: CGPoint(x: 500, y: 500)),
            .controlSingle(mExtA),
            "Mirror + Independent must control ONLY designated primary Monitor A"
        )

        // Primary = MacBook built-in -> passes through cleanly to macOS native brightness
        let mirrorPrimaryBuiltin = MediaKeyRoutingSnapshot(
            enableVolumeKeyControl: true,
            enableSDRBrightnessKeyControl: true,
            targets: mTargets,
            selectedDisplayID: mExtA.id,
            linkedMultiDisplay: false,
            isMirrorModeActive: true,
            mirrorKeyboardPrimaryKey: mMac.persistentKey
        )
        XCTAssertEqual(
            MediaKeyController.resolveBrightnessKeyRoute(snapshot: mirrorPrimaryBuiltin, mouseLocation: CGPoint(x: 500, y: 500)),
            .passThroughToMacOS
        )

        // Mirror + Synced (default) -> aligns all mirrored screens together
        let mirrorSynced = MediaKeyRoutingSnapshot(
            enableVolumeKeyControl: true,
            enableSDRBrightnessKeyControl: true,
            targets: mTargets,
            selectedDisplayID: mExtA.id,
            linkedMultiDisplay: true,
            isMirrorModeActive: true
        )
        XCTAssertEqual(
            MediaKeyController.resolveBrightnessKeyRoute(snapshot: mirrorSynced, mouseLocation: CGPoint(x: 500, y: 500)),
            .controlAllSynced(osdDisplay: mMac)
        )

        // Apple Silicon IORegistry dispextN token matching for multi-monitor DDC routing
        XCTAssertEqual(
            DDCController.extractDisplayNodeToken(from: "IOService:/AppleARMPE/arm-io@10F00000/AppleSoCIOPSD/dcpext0@2AE00000/dispext0:dcpav-service-epic:0/DCPAVServiceProxy"),
            "dispext0"
        )
        XCTAssertEqual(
            DDCController.extractDisplayNodeToken(from: "IOService:/AppleARMPE/arm-io@10F00000/AppleSoCIOPSD/dispext1@0/IOMobileFramebufferShim"),
            "dispext1"
        )
        XCTAssertEqual(
            DDCController.extractDisplayNodeToken(from: "IOService:/AppleARMPE/arm-io@10F00000/AppleSoCIOPSD/dcpext1@2E000000/DCPAVServiceProxy"),
            "dispext1"
        )
    }

    @MainActor
    func testBestMatchingSyncedModeForMultiDisplayResolutionSync() {
        let targetHiDPI144 = DisplayModeItem(
            id: "a1", ioModeID: 1, width: 2048, height: 1152,
            pixelWidth: 4096, pixelHeight: 2304, refreshRate: 144,
            isHiDPI: true, isVRR: false, isCurrent: true, ioFlags: 0, cgMode: nil
        )
        let otherHiDPI60 = DisplayModeItem(
            id: "b1", ioModeID: 10, width: 2048, height: 1152,
            pixelWidth: 4096, pixelHeight: 2304, refreshRate: 60,
            isHiDPI: true, isVRR: false, isCurrent: false, ioFlags: 0, cgMode: nil
        )
        let otherHiDPI120 = DisplayModeItem(
            id: "b2", ioModeID: 11, width: 2048, height: 1152,
            pixelWidth: 4096, pixelHeight: 2304, refreshRate: 120,
            isHiDPI: true, isVRR: false, isCurrent: false, ioFlags: 0, cgMode: nil
        )
        let otherLoDPI60 = DisplayModeItem(
            id: "b3", ioModeID: 12, width: 2048, height: 1152,
            pixelWidth: 2048, pixelHeight: 1152, refreshRate: 60,
            isHiDPI: false, isVRR: false, isCurrent: false, ioFlags: 0, cgMode: nil
        )
        let otherCurrent2560At60 = DisplayModeItem(
            id: "b0", ioModeID: 9, width: 2560, height: 1440,
            pixelWidth: 2560, pixelHeight: 1440, refreshRate: 60,
            isHiDPI: false, isVRR: false, isCurrent: true, ioFlags: 0, cgMode: nil
        )

        let secondaryAt60 = DisplayInfo(
            id: 200, name: "Secondary", vendorID: 1, productID: 2, serialNumber: 3,
            isBuiltin: false, isMain: false, physicalSizeMM: .zero,
            currentMode: otherCurrent2560At60, nativePixelWidth: 2560, nativePixelHeight: 1440,
            availableModes: [otherCurrent2560At60, otherHiDPI60, otherHiDPI120, otherLoDPI60]
        )

        // Exact W×H + HiDPI parity prefers secondary display's own current refresh rate (60Hz)
        let matched60 = AppState.bestMatchingSyncedMode(for: targetHiDPI144, on: secondaryAt60)
        XCTAssertEqual(matched60?.ioModeID, otherHiDPI60.ioModeID)

        // When secondary has no current mode, falls back to highest available Hz among exact matches
        let secondaryNoCurrent = DisplayInfo(
            id: 201, name: "SecondaryNoCur", vendorID: 1, productID: 2, serialNumber: 4,
            isBuiltin: false, isMain: false, physicalSizeMM: .zero,
            currentMode: nil, nativePixelWidth: 2560, nativePixelHeight: 1440,
            availableModes: [otherHiDPI60, otherHiDPI120, otherLoDPI60]
        )
        let matchedHighest = AppState.bestMatchingSyncedMode(for: targetHiDPI144, on: secondaryNoCurrent)
        XCTAssertEqual(matchedHighest?.ioModeID, otherHiDPI120.ioModeID)

        // When secondary only has LoDPI at that resolution, never mismatches HiDPI -> returns nil safely
        let secondaryLoDPIOnly = DisplayInfo(
            id: 202, name: "SecondaryLoDPI", vendorID: 1, productID: 2, serialNumber: 5,
            isBuiltin: false, isMain: false, physicalSizeMM: .zero,
            currentMode: otherCurrent2560At60, nativePixelWidth: 2560, nativePixelHeight: 1440,
            availableModes: [otherCurrent2560At60, otherLoDPI60]
        )
        XCTAssertNil(AppState.bestMatchingSyncedMode(for: targetHiDPI144, on: secondaryLoDPIOnly))
    }

    func testDDCCapabilitiesPacketAndInputSourceParsing() {
        // Packet format & checksum for offset 0x0000 and 0x0020
        let req0 = DDCController.makeCapabilitiesRequestPacket(offset: 0)
        XCTAssertEqual(req0.count, 5)
        XCTAssertEqual(req0[0], 0x83)
        XCTAssertEqual(req0[1], 0xF3)
        XCTAssertEqual(req0[2], 0x00)
        XCTAssertEqual(req0[3], 0x00)
        XCTAssertEqual(req0[4], 0x6E ^ 0x51 ^ 0x83 ^ 0xF3 ^ 0x00 ^ 0x00)

        // Real 3-port monitor (DP 1 + HDMI 1 + HDMI 2)
        let cap3 = "(prot(monitor)type(LCD)model(Test3Port)cmds(01 02 03 E3 F3)vcp(02 10 12 14(01 05 06) 60(0F 11 12 ) 62 8D)mccs_ver(2.2))"
        let parsed3 = DDCController.parseInputSources(fromCapabilitiesString: cap3)
        XCTAssertEqual(parsed3.map(\.code), [15, 17, 18])
        XCTAssertEqual(parsed3.map(\.name), ["DisplayPort 1", "HDMI 1", "HDMI 2"])

        // Real 2-port monitor (DP 1 + HDMI 1; DP-Out is not an input)
        let cap2 = "(prot(monitor)type(LCD)model(Test2Port)cmds(01 02 03 E3 F3)vcp(10 12 60(0F 11 ) AA(01 02) DF)mccs_ver(2.1))"
        let parsed2 = DDCController.parseInputSources(fromCapabilitiesString: cap2)
        XCTAssertEqual(parsed2.map(\.code), [15, 17])

        // Lowercase + USB-C + duplicate code deduplication + ignore `60(...)` nested inside another VCP
        let capUSBC = "(vcp(14(60(01 02)) 60(0f 10 11 1b 0f 00)))"
        let parsedUSBC = DDCController.parseInputSources(fromCapabilitiesString: capUSBC)
        XCTAssertEqual(parsedUSBC.map(\.code), [15, 16, 17, 27])
        XCTAssertEqual(parsedUSBC.last?.name, "USB-C")

        // Legacy monitor without 60(...) or malformed/truncated strings never crash and return empty
        XCTAssertTrue(DDCController.parseInputSources(fromCapabilitiesString: "(prot(monitor)vcp(10 12 62))").isEmpty)
        XCTAssertTrue(DDCController.parseInputSources(fromCapabilitiesString: "vcp(60(0F 11").isEmpty)
        XCTAssertTrue(DDCController.parseInputSources(fromCapabilitiesString: "(((garbage").isEmpty)

        // DisplayDDCState.effectiveInputSources uses detected list when present, appends unknown current code, or falls back
        var state = DisplayDDCState()
        state.detectedInputSources = parsed2
        state.currentInputSource = 15
        XCTAssertEqual(state.effectiveInputSources(fallback: DDCInputSource.commonPresets).map(\.code), [15, 17])

        // If monitor reports a vendor-specific active input code not in 60(...), preserve it cleanly
        state.currentInputSource = 27
        XCTAssertEqual(state.effectiveInputSources(fallback: DDCInputSource.commonPresets).map(\.code), [15, 17, 27])

        // Empty detected list falls back to common presets
        state.detectedInputSources = []
        state.currentInputSource = 18
        XCTAssertEqual(state.effectiveInputSources(fallback: DDCInputSource.commonPresets).map(\.code), [15, 16, 17, 18, 27])
    }

    @MainActor
    func testMultiDisplaySharedResolutionsAndQuickSyncDiff() {
        let m2048_144 = DisplayModeItem(id: "a1", ioModeID: 1, width: 2048, height: 1152, pixelWidth: 4096, pixelHeight: 2304, refreshRate: 144, isHiDPI: true, isVRR: false, isCurrent: true, ioFlags: 0, cgMode: nil)
        let m2304_144 = DisplayModeItem(id: "a2", ioModeID: 2, width: 2304, height: 1296, pixelWidth: 4608, pixelHeight: 2592, refreshRate: 144, isHiDPI: true, isVRR: false, isCurrent: false, ioFlags: 0, cgMode: nil)
        let m2544_144 = DisplayModeItem(id: "a3", ioModeID: 3, width: 2544, height: 1431, pixelWidth: 5088, pixelHeight: 2862, refreshRate: 144, isHiDPI: true, isVRR: false, isCurrent: false, ioFlags: 0, cgMode: nil)

        let m2048_60 = DisplayModeItem(id: "b1", ioModeID: 10, width: 2048, height: 1152, pixelWidth: 4096, pixelHeight: 2304, refreshRate: 60, isHiDPI: true, isVRR: false, isCurrent: true, ioFlags: 0, cgMode: nil)
        let m1920_60 = DisplayModeItem(id: "b2", ioModeID: 11, width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, refreshRate: 60, isHiDPI: true, isVRR: false, isCurrent: false, ioFlags: 0, cgMode: nil)

        let dispA = DisplayInfo(
            id: 1, name: "ScreenA", vendorID: 1, productID: 1, serialNumber: 1,
            isBuiltin: false, isMain: true, physicalSizeMM: .zero,
            currentMode: m2048_144, nativePixelWidth: 2560, nativePixelHeight: 1440,
            availableModes: [m2048_144, m2304_144, m2544_144]
        )
        let dispB = DisplayInfo(
            id: 2, name: "ScreenB", vendorID: 2, productID: 2, serialNumber: 2,
            isBuiltin: false, isMain: false, physicalSizeMM: .zero,
            currentMode: m2048_60, nativePixelWidth: 2560, nativePixelHeight: 1440,
            availableModes: [m2048_60, m1920_60]
        )
        let disp1080p = DisplayInfo(
            id: 3, name: "Screen1080", vendorID: 3, productID: 3, serialNumber: 3,
            isBuiltin: false, isMain: false, physicalSizeMM: .zero,
            currentMode: m1920_60, nativePixelWidth: 1920, nativePixelHeight: 1080,
            availableModes: [m1920_60]
        )

        // Exact intersection across dispA + dispB is ONLY 2048x1152 HiDPI (with per-screen 144 Hz / 60 Hz)
        let shared = AppState.sharedResolutions(across: [dispA, dispB])
        XCTAssertEqual(shared.count, 1)
        XCTAssertEqual(shared[0].resolutionLabel, "2048 × 1152")
        XCTAssertEqual(shared[0].refreshSummary, "144 Hz / 60 Hz")
        XCTAssertTrue(shared[0].isAllCurrent)

        XCTAssertTrue(AppState.isModeSharedAcrossAllDisplays(m2048_144, displays: [dispA, dispB]))
        XCTAssertFalse(AppState.isModeSharedAcrossAllDisplays(m2304_144, displays: [dispA, dispB]))

        // Quick resolution sync diff between two 2K displays:
        // dispB is missing 2304x1296 & 2544x1431 (compatible); dispA is missing 1920x1080 (compatible)
        let diffs = AppState.computeQuickResolutionSyncDiff(
            displays: [dispA, dispB],
            quickModesByDisplay: [
                dispA.id: [m2048_144, m2304_144, m2544_144],
                dispB.id: [m2048_60, m1920_60]
            ],
            existingOverrideEntriesByDisplay: [
                dispB.id: [CustomHiDPIEntry(width: 2544, height: 1431, isHiDPI: true)]
            ]
        )
        XCTAssertEqual(diffs.count, 3)
        let b2304 = diffs.first { $0.targetDisplayID == dispB.id && $0.width == 2304 }
        XCTAssertEqual(b2304?.isCompatible, true)
        XCTAssertEqual(b2304?.alreadyPendingReload, false)
        let b2544 = diffs.first { $0.targetDisplayID == dispB.id && $0.width == 2544 }
        XCTAssertEqual(b2544?.alreadyPendingReload, true)
        let a1920 = diffs.first { $0.targetDisplayID == dispA.id && $0.width == 1920 }
        XCTAssertEqual(a1920?.isCompatible, true)

        // Mixed 2K + 1080p: 2304x1296 MUST be marked incompatible for 1080p target!
        let mixedDiffs = AppState.computeQuickResolutionSyncDiff(
            displays: [dispA, disp1080p],
            quickModesByDisplay: [dispA.id: [m2304_144], disp1080p.id: [m1920_60]],
            existingOverrideEntriesByDisplay: [:]
        )
        let incompatible2304 = mixedDiffs.first { $0.targetDisplayID == disp1080p.id && $0.width == 2304 }
        XCTAssertEqual(incompatible2304?.isCompatible, false)

        // Per-display sync membership rule:
        // 1) With 2 displays synced, unchecking 1 automatically cancels sync completely (never leaves 1-display sync!)
        let twoCancel = AppState.applySyncMembershipToggle(
            allDisplayKeys: ["d1", "d2"],
            targetKey: "d2",
            include: false,
            currentSyncEnabled: true,
            currentExcludedKeys: []
        )
        XCTAssertFalse(twoCancel.syncEnabled)
        XCTAssertTrue(twoCancel.excludedKeys.isEmpty)

        // 2) With 3 displays synced, unchecking 1 keeps the other 2 synced!
        let threeRemoveOne = AppState.applySyncMembershipToggle(
            allDisplayKeys: ["d1", "d2", "d3"],
            targetKey: "d3",
            include: false,
            currentSyncEnabled: true,
            currentExcludedKeys: []
        )
        XCTAssertTrue(threeRemoveOne.syncEnabled)
        XCTAssertEqual(threeRemoveOne.excludedKeys, ["d3"])

        // 3) Removing a 2nd display from the 3-display setup drops to 1 remaining -> auto-cancels sync completely!
        let threeRemoveTwo = AppState.applySyncMembershipToggle(
            allDisplayKeys: ["d1", "d2", "d3"],
            targetKey: "d2",
            include: false,
            currentSyncEnabled: true,
            currentExcludedKeys: ["d3"]
        )
        XCTAssertFalse(threeRemoveTwo.syncEnabled)
        XCTAssertTrue(threeRemoveTwo.excludedKeys.isEmpty)

        // 4) Keyboard routing with partial sync group (d1+d2 synced, d3 independent):
        //    Cursor on d3 -> controls ONLY d3; cursor on d1 -> syncs d1+d2!
        let t1 = DisplayBrightnessTarget(display: dispA, bounds: CGRect(x: 0, y: 0, width: 2560, height: 1440), usesNativeBrightness: false, supportsDDCBrightness: true)
        let t2 = DisplayBrightnessTarget(display: dispB, bounds: CGRect(x: 2560, y: 0, width: 2560, height: 1440), usesNativeBrightness: false, supportsDDCBrightness: true)
        let t3 = DisplayBrightnessTarget(display: disp1080p, bounds: CGRect(x: 5120, y: 0, width: 1920, height: 1080), usesNativeBrightness: false, supportsDDCBrightness: true)
        let partialSnap = MediaKeyRoutingSnapshot(
            enableVolumeKeyControl: true,
            enableSDRBrightnessKeyControl: true,
            targets: [t1, t2, t3],
            selectedDisplayID: dispA.id,
            linkedMultiDisplay: true,
            syncedDisplayIDs: [dispA.id, dispB.id],
            isMirrorModeActive: false
        )
        XCTAssertEqual(
            MediaKeyController.resolveBrightnessKeyRoute(snapshot: partialSnap, mouseLocation: CGPoint(x: 5500, y: 500)),
            .controlSingle(disp1080p),
            "Cursor on excluded 3rd display must control ONLY that independent display"
        )
        XCTAssertEqual(
            MediaKeyController.resolveBrightnessKeyRoute(snapshot: partialSnap, mouseLocation: CGPoint(x: 1000, y: 500)),
            .controlAllSynced(osdDisplay: dispA),
            "Cursor on synced display must sync the active group"
        )
    }
}
