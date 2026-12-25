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
        // 27" 2K QHD (like AOC AG275QXPD) -> 2048x1152 should be #1 optimal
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
    }
}
