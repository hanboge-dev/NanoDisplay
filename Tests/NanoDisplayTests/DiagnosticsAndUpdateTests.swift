import XCTest
import CryptoKit
@testable import NanoDisplay

final class DiagnosticsAndUpdateTests: XCTestCase {

    func testRedactionStripsUsernameHomePathAndEmails() {
        let raw = """
        Home: /Users/testuser/Documents/NanoDisplay
        Other: /Users/another_dev/Library/Logs/NanoDisplay.ips
        User: testuser launched app
        Contact: hello.world@example.com
        """
        let redacted = DiagnosticsManager.redact(raw, username: "testuser", homePath: "/Users/testuser")

        XCTAssertFalse(redacted.contains("testuser"))
        XCTAssertFalse(redacted.contains("another_dev"))
        XCTAssertFalse(redacted.contains("hello.world@example.com"))
        XCTAssertTrue(redacted.contains("/Users/<redacted>/Documents/NanoDisplay"))
        XCTAssertTrue(redacted.contains("<redacted-email>"))
    }

    func testReportTruncationRespects256KBLimitAndUTF8Boundary() {
        // ~320 KB of multi-byte Chinese characters + ASCII
        let chunk = "显示器诊断测试日志-NanoDisplay-ABC123\n"
        let huge = String(repeating: chunk, count: 9_000)
        XCTAssertGreaterThan(Data(huge.utf8).count, DiagnosticsManager.maxReportBytes)

        let capped = DiagnosticsManager.enforceByteLimit(huge, maxBytes: DiagnosticsManager.maxReportBytes)
        XCTAssertLessThanOrEqual(Data(capped.utf8).count, DiagnosticsManager.maxReportBytes)
        XCTAssertTrue(capped.contains("已截断"))
    }

    func testSemanticVersionComparison() {
        XCTAssertEqual(UpdateManager.compareVersions("1.0.1", "1.0.0"), .orderedDescending)
        XCTAssertEqual(UpdateManager.compareVersions("v1.1.0", "1.0.9"), .orderedDescending)
        XCTAssertEqual(UpdateManager.compareVersions("v1.0.1", "1.0.1"), .orderedSame)
        XCTAssertEqual(UpdateManager.compareVersions("1.0.0", "1.0.1"), .orderedAscending)
        XCTAssertEqual(UpdateManager.compareVersions("2.0", "1.9.9"), .orderedDescending)
    }

    func testDownloadedFileVerificationSizeAndSHA256() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("nd-verify-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let file = tmpDir.appendingPathComponent("test.dmg.part")
        let payload = Data("NanoDisplay test installer payload 1234567890".utf8)
        try payload.write(to: file)

        let hash = try XCTUnwrap(UpdateManager.sha256Hex(of: file))
        XCTAssertEqual(hash.count, 64)

        XCTAssertEqual(
            UpdateManager.verifyDownloadedFile(at: file, expectedSize: Int64(payload.count), expectedSHA256: "sha256:\(hash)"),
            .valid
        )
        XCTAssertEqual(
            UpdateManager.verifyDownloadedFile(at: file, expectedSize: Int64(payload.count + 10), expectedSHA256: hash),
            .sizeMismatch(expected: Int64(payload.count + 10), actual: Int64(payload.count))
        )
        let wrongHash = String(repeating: "0", count: 64)
        XCTAssertEqual(
            UpdateManager.verifyDownloadedFile(at: file, expectedSize: Int64(payload.count), expectedSHA256: wrongHash),
            .sha256Mismatch(expected: wrongHash, actual: hash)
        )
    }

    func testStalePartialFileCleanup() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("nd-cleanup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let stalePart = tmpDir.appendingPathComponent("old.dmg.part")
        let freshPart = tmpDir.appendingPathComponent("fresh.dmg.part")
        let normalFile = tmpDir.appendingPathComponent("keep.dmg")

        try Data("a".utf8).write(to: stalePart)
        try Data("b".utf8).write(to: freshPart)
        try Data("c".utf8).write(to: normalFile)

        let now = Date()
        let twoDaysAgo = now.addingTimeInterval(-48 * 3600)
        try FileManager.default.setAttributes([.modificationDate: twoDaysAgo], ofItemAtPath: stalePart.path)

        UpdateManager.cleanupStalePartialFiles(in: tmpDir, maxAgeSeconds: 24 * 3600, now: now)

        XCTAssertFalse(FileManager.default.fileExists(atPath: stalePart.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: freshPart.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: normalFile.path))
    }

    func testGitHubReleaseJSONParsingSelectsUniversalDMG() throws {
        let json = """
        {
          "tag_name": "v1.0.1",
          "body": "修复老版本编译问题与卡顿",
          "html_url": "https://github.com/hanboge-dev/NanoDisplay/releases/tag/v1.0.1",
          "assets": [
            {
              "name": "NanoDisplay-v1.0.1-AppleSilicon.dmg",
              "size": 1200000,
              "browser_download_url": "https://github.com/hanboge-dev/NanoDisplay/releases/download/v1.0.1/NanoDisplay-v1.0.1-AppleSilicon.dmg"
            },
            {
              "name": "NanoDisplay-v1.0.1-Universal.dmg",
              "size": 1850000,
              "digest": "sha256:abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789",
              "browser_download_url": "https://github.com/hanboge-dev/NanoDisplay/releases/download/v1.0.1/NanoDisplay-v1.0.1-Universal.dmg"
            }
          ]
        }
        """
        let info = try XCTUnwrap(UpdateManager.parseGitHubReleaseJSON(Data(json.utf8)))
        XCTAssertEqual(info.version, "1.0.1")
        XCTAssertEqual(info.dmgFileName, "NanoDisplay-v1.0.1-Universal.dmg")
        XCTAssertEqual(info.expectedByteSize, 1_850_000)
        XCTAssertEqual(info.expectedSHA256, "sha256:abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789")

        // Verify Codable persistence round-trip used to remember discovered updates across restarts
        let encoded = try JSONEncoder().encode(info)
        let decoded = try JSONDecoder().decode(ReleaseUpdateInfo.self, from: encoded)
        XCTAssertEqual(decoded, info)
    }

    func testFormatLastCheckedDescriptions() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        XCTAssertEqual(UpdateManager.formatLastChecked(nil, now: now), "上次检查：尚未检查")
        XCTAssertEqual(UpdateManager.formatLastChecked(now.addingTimeInterval(-25), now: now), "上次检查：刚刚")
        XCTAssertEqual(UpdateManager.formatLastChecked(now.addingTimeInterval(-15 * 60), now: now), "上次检查：15 分钟前")
    }

    func testResumeDataUsabilityDetectsEvictedTempFileAfterReboot() throws {
        let tmpFile = FileManager.default.temporaryDirectory.appendingPathComponent("nd-resume-check-\(UUID().uuidString).tmp")
        try Data("partial".utf8).write(to: tmpFile)
        defer { try? FileManager.default.removeItem(at: tmpFile) }

        let validPlist = try PropertyListSerialization.data(
            fromPropertyList: ["NSURLSessionResumeInfoLocalPath": tmpFile.path],
            format: .binary,
            options: 0
        )
        XCTAssertTrue(UpdateManager.isResumeDataUsable(validPlist))

        try FileManager.default.removeItem(at: tmpFile)
        XCTAssertFalse(UpdateManager.isResumeDataUsable(validPlist))
    }

    func testDirtyExitSentinelArchivesUncleanSessionAndIgnoresCleanExit() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nd-sentinel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Simulate a crashed / hard-rebooted previous session (cleanExit = false)
        let dirty = SessionSentinelRecord(
            startedAt: "2026-12-28T01:00:00Z",
            lastActivityAt: "2026-12-28T01:05:12Z",
            appVersion: "1.0.1 (2)",
            cleanExit: false,
            lastBreadcrumbs: ["[mode] Switching mode on Sample27QHD to 2048x1152 (HiDPI) @ 144Hz"]
        )
        DiagnosticsManager.writeSessionSentinel(dirty, in: dir)

        let detected = DiagnosticsManager.archiveDirtySessionIfNeeded(in: dir, nowTimestamp: "2026-12-28T01:06:00Z")
        XCTAssertNotNil(detected)
        XCTAssertEqual(detected?.lastBreadcrumbs.count, 1)
        XCTAssertEqual(DiagnosticsManager.loadAbnormalExits(in: dir).count, 1)

        // 2. Simulate a clean exit -> next launch must NOT archive a false abnormal exit
        let clean = SessionSentinelRecord(
            startedAt: "2026-12-28T01:06:00Z",
            lastActivityAt: "2026-12-28T01:10:00Z",
            appVersion: "1.0.1 (2)",
            cleanExit: true,
            lastBreadcrumbs: []
        )
        DiagnosticsManager.writeSessionSentinel(clean, in: dir)
        let secondCheck = DiagnosticsManager.archiveDirtySessionIfNeeded(in: dir, nowTimestamp: "2026-12-28T01:11:00Z")
        XCTAssertNil(secondCheck)
        XCTAssertEqual(DiagnosticsManager.loadAbnormalExits(in: dir).count, 1)
    }

    func testDiscoverLatestDiagnosticReportIncludesHangSpinAndSystemDir() throws {
        let userDir = FileManager.default.temporaryDirectory.appendingPathComponent("nd-diag-user-\(UUID().uuidString)", isDirectory: true)
        let sysDir = FileManager.default.temporaryDirectory.appendingPathComponent("nd-diag-sys-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sysDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: userDir)
            try? FileManager.default.removeItem(at: sysDir)
        }

        let oldIps = userDir.appendingPathComponent("NanoDisplay-2026-12-27.ips")
        let newHang = sysDir.appendingPathComponent("NanoDisplay-2026-12-28.hang")
        let unrelated = sysDir.appendingPathComponent("OtherApp-2026-12-28.spin")

        try Data("old ips".utf8).write(to: oldIps)
        try Data("new hang stack".utf8).write(to: newHang)
        try Data("unrelated".utf8).write(to: unrelated)

        let now = Date()
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-3600)], ofItemAtPath: oldIps.path)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: newHang.path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(60)], ofItemAtPath: unrelated.path)

        let found = DiagnosticsManager.discoverLatestDiagnosticReport(
            in: [userDir, sysDir],
            cutoff: now.addingTimeInterval(-7 * 24 * 3600)
        )
        XCTAssertEqual(found?.lastPathComponent, "NanoDisplay-2026-12-28.hang")
    }

    func testCleanExitDrainsQueuedCriticalBreadcrumbWithoutFalseAbnormalExit() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nd-race-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let mgr = DiagnosticsManager.shared
        mgr.markSessionStarted(in: dir)
        mgr.recordCriticalBreadcrumb(category: "eventTap", message: "Simulated revocation right before clean PID recycle")
        mgr.markCleanExit(in: dir)

        // Allow any async queue work to settle, then verify next launch does NOT misclassify clean exit as abnormal
        Thread.sleep(forTimeInterval: 0.05)
        let falsePositive = DiagnosticsManager.archiveDirtySessionIfNeeded(in: dir, nowTimestamp: "2026-12-28T07:00:00Z")
        XCTAssertNil(falsePositive)
    }

    func testEncryptedDiagnosticBundleRoundTripAndStrictRejection() throws {
        // Generate throwaway in-memory X25519 keypairs (never touches author private key)
        let authorPriv = Curve25519.KeyAgreement.PrivateKey()
        let authorPubB64 = authorPriv.publicKey.rawRepresentation.base64EncodedString()
        let authorPrivB64 = authorPriv.rawRepresentation.base64EncodedString()
        let wrongPrivB64 = Curve25519.KeyAgreement.PrivateKey().rawRepresentation.base64EncodedString()

        let validReport = "# NanoDisplay 脱敏诊断报告\n生成时间: 2026-12-29T00:00:00Z\n测试含转义\u{001B}[31m红色\u{001B}[0m与控制符\u{0007}正常\n"
        let encrypted = try DiagnosticsManager.encryptDiagnosticReport(validReport, recipientPublicKeyBase64: authorPubB64)

        // 1. Valid envelope starts with NDLOG1 magic and does NOT leak plaintext
        XCTAssertEqual(encrypted.prefix(6), DiagnosticsManager.encryptedLogMagic)
        XCTAssertNil(String(data: encrypted, encoding: .utf8))

        // 2. Decrypt with matching private key succeeds and strips ANSI/control characters
        let decrypted = try DiagnosticsManager.decryptAndVerifyDiagnosticReport(encrypted, privateKeyBase64: authorPrivB64)
        XCTAssertTrue(decrypted.hasPrefix("# NanoDisplay 脱敏诊断报告\n"))
        XCTAssertTrue(decrypted.contains("测试含转义红色与控制符正常"))
        XCTAssertFalse(decrypted.contains("\u{001B}"))
        XCTAssertFalse(decrypted.contains("\u{0007}"))

        // 3. Wrong private key must fail authentication
        XCTAssertThrowsError(try DiagnosticsManager.decryptAndVerifyDiagnosticReport(encrypted, privateKeyBase64: wrongPrivB64)) { err in
            XCTAssertEqual(err as? DiagnosticCryptoError, .authenticationFailed)
        }

        // 4. Tampering with 1 byte of header OR ciphertext must fail authentication
        var tamperedCipher = encrypted
        tamperedCipher[tamperedCipher.count - 5] ^= 0xFF
        XCTAssertThrowsError(try DiagnosticsManager.decryptAndVerifyDiagnosticReport(tamperedCipher, privateKeyBase64: authorPrivB64)) { err in
            XCTAssertEqual(err as? DiagnosticCryptoError, .authenticationFailed)
        }

        var tamperedHeader = encrypted
        tamperedHeader[8] ^= 0x01
        XCTAssertThrowsError(try DiagnosticsManager.decryptAndVerifyDiagnosticReport(tamperedHeader, privateKeyBase64: authorPrivB64)) { err in
            XCTAssertEqual(err as? DiagnosticCryptoError, .authenticationFailed)
        }

        // 5. Random non-NDLOG1 garbage file is rejected immediately
        let fakeGarbage = Data(repeating: 0x41, count: 512)
        XCTAssertThrowsError(try DiagnosticsManager.decryptAndVerifyDiagnosticReport(fakeGarbage, privateKeyBase64: authorPrivB64)) { err in
            XCTAssertEqual(err as? DiagnosticCryptoError, .invalidMagicOrVersion)
        }

        // 6. Oversized file (> 384 KB) is rejected before decryption
        let oversized = Data(repeating: 0x00, count: DiagnosticsManager.maxEncryptedLogBytes + 1)
        XCTAssertThrowsError(try DiagnosticsManager.decryptAndVerifyDiagnosticReport(oversized, privateKeyBase64: authorPrivB64)) { err in
            XCTAssertEqual(err as? DiagnosticCryptoError, .fileTooLarge)
        }

        // 7. Arbitrary non-report text encrypted with public key is rejected by schema check
        let fakePayload = try DiagnosticsManager.encryptDiagnosticReport("hello fake spam not a report", recipientPublicKeyBase64: authorPubB64)
        XCTAssertThrowsError(try DiagnosticsManager.decryptAndVerifyDiagnosticReport(fakePayload, privateKeyBase64: authorPrivB64)) { err in
            XCTAssertEqual(err as? DiagnosticCryptoError, .invalidReportSchema)
        }

        // 8. Embedded production public key in DiagnosticsManager must be valid and encryptable
        let prodEncrypted = try DiagnosticsManager.encryptDiagnosticReport(validReport)
        XCTAssertEqual(prodEncrypted.prefix(6), DiagnosticsManager.encryptedLogMagic)
    }

    func testGitHubWebRedirectFallbackParsingForRateLimit403() {
        let redirectURL = URL(string: "https://github.com/hanboge-dev/NanoDisplay/releases/tag/v1.0.2")!
        let parsed = UpdateManager.parseReleaseFromRedirectURL(redirectURL)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.version, "1.0.2")
        XCTAssertEqual(parsed?.tagName, "v1.0.2")
        XCTAssertEqual(parsed?.dmgFileName, "NanoDisplay-v1.0.2-Universal.dmg")
        XCTAssertEqual(
            parsed?.dmgDownloadURL?.absoluteString,
            "https://github.com/hanboge-dev/NanoDisplay/releases/download/v1.0.2/NanoDisplay-v1.0.2-Universal.dmg"
        )

        // Non-tag URLs (e.g. repo homepage / 404 page) must return nil
        XCTAssertNil(UpdateManager.parseReleaseFromRedirectURL(URL(string: "https://github.com/hanboge-dev/NanoDisplay/releases")!))
    }

    func testDiagnosticUnreadAlertClearsOnViewAndRelightsOnNewIncident() throws {
        let suiteName = "local.nanodisplay.test.diag.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nanodisplay-diag-unread-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let mgr = DiagnosticsManager.shared

        // 1. Simulate dirty exit from previous run -> unread orange dot lights up
        let dirtySentinel = SessionSentinelRecord(
            startedAt: "2026-12-29T08:00:00.000Z",
            lastActivityAt: "2026-12-29T08:05:00.000Z",
            appVersion: "1.0.1",
            cleanExit: false,
            lastBreadcrumbs: ["[2026-12-29T08:04:59.000Z] [display] switchMode"]
        )
        DiagnosticsManager.writeSessionSentinel(dirtySentinel, in: tempDir)
        let record = mgr.markSessionStarted(in: tempDir, defaults: defaults)
        XCTAssertNotNil(record)
        XCTAssertTrue(mgr.hasUnreadDiagnosticAlert, "New abnormal exit should light up the unread dot")

        // 2. User opens Feedback tab -> orange dot immediately disappears even without exporting
        mgr.markDiagnosticAlertSeen(defaults: defaults)
        XCTAssertFalse(mgr.hasUnreadDiagnosticAlert, "Opening Feedback tab must dismiss the unread dot")

        // 3. Re-registering the exact same incident ID stays dismissed
        if let rec = record {
            mgr.registerNewDiagnosticIncident(id: "abnormal:\(rec.detectedAt)", defaults: defaults)
            XCTAssertFalse(mgr.hasUnreadDiagnosticAlert, "Already-seen incident must not re-light the dot")
        }

        // 4. Clean exit + next launch stays dismissed
        mgr.markCleanExit(in: tempDir)
        let cleanNext = mgr.markSessionStarted(in: tempDir, defaults: defaults)
        XCTAssertNil(cleanNext)
        XCTAssertFalse(mgr.hasUnreadDiagnosticAlert)

        // 5. A brand new hang incident re-lights the unread dot until viewed again
        mgr.registerNewDiagnosticIncident(id: "hang:2026-12-29T09:30:00.000Z", defaults: defaults)
        XCTAssertTrue(mgr.hasUnreadDiagnosticAlert, "Brand new incident must re-light the unread dot")
        mgr.markDiagnosticAlertSeen(defaults: defaults)
        XCTAssertFalse(mgr.hasUnreadDiagnosticAlert)
    }
}
