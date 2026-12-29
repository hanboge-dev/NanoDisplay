import XCTest
import CryptoKit
@testable import NanoDisplay

/// Adversarial fuzzing, extreme display geometry matrix, and multi-thread TSan/ASan stress tests.
final class FuzzAndConcurrencyStressTests: XCTestCase {

    /// Deterministic PRNG so fuzz tests are 100% reproducible across CI and local runs.
    private struct SplitMix64 {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        mutating func nextByte() -> UInt8 { UInt8(truncatingIfNeeded: next()) }
    }

    func testDDCParserFuzzingNeverCrashesOnMalformedPackets() {
        var rng = SplitMix64(state: 0x2026_1229_0001)
        for length in 0...48 {
            for _ in 0..<20 {
                var bytes = [UInt8](repeating: 0, count: length)
                for i in 0..<length { bytes[i] = rng.nextByte() }
                _ = DDCController.parseReadReply(bytes, expectedVCP: 0x10)
            }
        }
        // Valid-checksum edge case: maximum = 0, current = 65535
        var edge: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x00, 0xFF, 0xFF, 0x00, 0x00]
        var chk: UInt8 = 0x50
        for i in 0..<10 { chk ^= edge[i] }
        edge[10] = chk
        let parsed = DDCController.parseReadReply(edge, expectedVCP: 0x10)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.current, 65535)
        XCTAssertEqual(parsed?.maximum, 0)
    }

    func testHiDPIBinaryDecoderFuzzingNeverCrashes() {
        var rng = SplitMix64(state: 0x2026_1229_0002)
        for length in 0...32 {
            for _ in 0..<25 {
                var bytes = [UInt8](repeating: 0, count: length)
                for i in 0..<length { bytes[i] = rng.nextByte() }
                _ = HiDPIOverrideManager.decodeEntry(Data(bytes))
            }
        }
        // All-zero and all-0xFF buffers
        XCTAssertNil(HiDPIOverrideManager.decodeEntry(Data(repeating: 0x00, count: 16)))
        let maxDecoded = HiDPIOverrideManager.decodeEntry(Data(repeating: 0xFF, count: 16))
        XCTAssertNotNil(maxDecoded)
    }

    func testExtremeDisplayGeometryMatrixRecommendationsAndPresets() {
        let geometries: [(name: String, w: Int, h: Int, mmW: CGFloat, mmH: CGFloat, builtin: Bool)] = [
            ("Unplugged 0x0", 0, 0, 0, 0, false),
            ("Tiny 800x600", 800, 600, 200, 150, false),
            ("HD 1280x720", 1280, 720, 340, 190, false),
            ("Odd Laptop 1366x768", 1366, 768, 309, 174, true),
            ("FHD 24in", 1920, 1080, 527, 296, false),
            ("Portrait 2K 1440x2560", 1440, 2560, 336, 597, false),
            ("Portrait 4K 2160x3840", 2160, 3840, 336, 597, false),
            ("QHD 27in", 2560, 1440, 597, 336, false),
            ("MacBook 13in 2560x1600", 2560, 1600, 286, 179, true),
            ("MacBook 15in 2880x1800", 2880, 1800, 331, 207, true),
            ("MacBook 14in 3024x1964", 3024, 1964, 302, 196, true),
            ("UWQHD 34in 3440x1440", 3440, 1440, 797, 334, false),
            ("MacBook 16in 3456x2234", 3456, 2234, 345, 223, true),
            ("Ultrawide 38in 3840x1600", 3840, 1600, 880, 367, false),
            ("SuperUW 3840x1080", 3840, 1080, 1195, 336, false),
            ("UHD 4K 27in", 3840, 2160, 597, 336, false),
            ("SuperUW 49in 5120x1440", 5120, 1440, 1195, 336, false),
            ("Studio 5K 5120x2880", 5120, 2880, 597, 336, false),
            ("Pro Display 6K 6016x3384", 6016, 3384, 700, 394, false),
            ("8K 7680x4320", 7680, 4320, 700, 394, false)
        ]

        for g in geometries {
            let recs = HiDPIRecommendationEngine.recommend(
                nativeWidth: g.w,
                nativeHeight: g.h,
                physicalSizeMM: CGSize(width: g.mmW, height: g.mmH),
                isBuiltin: g.builtin
            )
            let presets = HiDPIRecommendationEngine.standardScalingPresets(nativeWidth: g.w, nativeHeight: g.h)
            let smooth = HiDPIOverrideManager.generateSmoothScalingHiDPI(nativeWidth: g.w, nativeHeight: g.h)

            if g.w < 1280 || g.h < 720 {
                XCTAssertTrue(recs.isEmpty, "\(g.name) should yield no recs")
                XCTAssertTrue(presets.isEmpty, "\(g.name) should yield no presets")
                XCTAssertTrue(smooth.isEmpty, "\(g.name) should yield no smooth scaling")
                continue
            }

            XCTAssertFalse(recs.isEmpty, "\(g.name) must produce recommendations")
            XCTAssertFalse(presets.isEmpty, "\(g.name) must produce standard presets")
            for rec in recs {
                XCTAssertGreaterThan(rec.width, 0, "\(g.name) invalid rec width")
                XCTAssertGreaterThan(rec.height, 0, "\(g.name) invalid rec height")
                XCTAssertLessThanOrEqual(rec.width, g.w, "\(g.name) rec width exceeds native")
            }
            for p in presets {
                XCTAssertGreaterThan(p.width, 0)
                XCTAssertGreaterThan(p.height, 0)
                XCTAssertLessThanOrEqual(p.width, g.w)
            }
        }

        // Regression guard: 49" 32:9 Super-Ultrawide (5120x1440) MUST be treated as Ultrawide (~4096x1152), NOT 5K (2560x720)!
        let g9 = HiDPIRecommendationEngine.recommend(
            nativeWidth: 5120,
            nativeHeight: 1440,
            physicalSizeMM: CGSize(width: 1195, height: 336)
        )
        XCTAssertEqual(g9.first?.width, 4096)
        XCTAssertEqual(g9.first?.height, 1152)

        // Regression guard: 38" 21:9 Ultrawide (3840x1600) MUST be treated as Ultrawide (~3072x1280), NOT 4K (1920x800)!
        let uw38 = HiDPIRecommendationEngine.recommend(
            nativeWidth: 3840,
            nativeHeight: 1600,
            physicalSizeMM: CGSize(width: 880, height: 367)
        )
        XCTAssertEqual(uw38.first?.width, 3072)
    }

    func testUTF8TruncationAtEveryByteBoundaryAndCryptoFuzzing() {
        let richText = "# NanoDisplay 脱敏诊断报告\n显示器🖥️中文测试🔥混合ASCII-1234567890-分辨率缩放解锁正常✅\n"
        for limit in 40...220 {
            let capped = DiagnosticsManager.enforceByteLimit(richText, maxBytes: limit)
            XCTAssertLessThanOrEqual(Data(capped.utf8).count, max(limit, 80))
            // Must always remain valid UTF-8
            XCTAssertNotNil(String(data: Data(capped.utf8), encoding: .utf8))
        }

        let priv = Curve25519.KeyAgreement.PrivateKey()
        let privB64 = priv.rawRepresentation.base64EncodedString()
        var rng = SplitMix64(state: 0x2026_1229_0003)
        for _ in 0..<150 {
            let len = Int(rng.next() % 512)
            var buf = [UInt8](repeating: 0, count: len)
            for i in 0..<len { buf[i] = rng.nextByte() }
            XCTAssertThrowsError(
                try DiagnosticsManager.decryptAndVerifyDiagnosticReport(Data(buf), privateKeyBase64: privB64)
            )
        }
    }

    func testUpdateParsersFuzzingNeverCrash() {
        let badJSONPayloads = [
            "", "{}", "[]", "null", "{\"tag_name\": 123}",
            "{\"tag_name\": \"v1.0.2\", \"assets\": \"not-an-array\"}",
            "{\"tag_name\": \"\", \"assets\": [{\"name\": null}]}",
            "{\"tag_name\": \"v999999999999999999999999.0.0\"}"
        ]
        for s in badJSONPayloads {
            _ = UpdateManager.parseGitHubReleaseJSON(Data(s.utf8))
        }

        let weirdVersions = ["", "v", "1", "1.0", "1.0.1", "v1.0.10", "v1.0.2-beta.1", "abc.def", "999999999999999999999"]
        for a in weirdVersions {
            for b in weirdVersions {
                _ = UpdateManager.compareVersions(a, b)
            }
        }

        let badURLs = [
            "https://github.com/hanboge-dev/NanoDisplay",
            "https://github.com/hanboge-dev/NanoDisplay/releases",
            "https://github.com/hanboge-dev/NanoDisplay/releases/tag/",
            "https://github.com/hanboge-dev/NanoDisplay/releases/tag/   "
        ]
        for u in badURLs {
            if let url = URL(string: u) {
                XCTAssertNil(UpdateManager.parseReleaseFromRedirectURL(url))
            }
        }
    }

    func testHighConcurrencyBreadcrumbAndCryptoHammerUnderTSan() {
        let group = DispatchGroup()
        let authorPriv = Curve25519.KeyAgreement.PrivateKey()
        let pubB64 = authorPriv.publicKey.rawRepresentation.base64EncodedString()
        let privB64 = authorPriv.rawRepresentation.base64EncodedString()

        // Hammer DiagnosticsManager + CryptoKit from 8 concurrent threads simultaneously (100 ops/thread = 800 ops)
        for worker in 0..<8 {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                for i in 0..<100 {
                    DiagnosticsManager.shared.recordBreadcrumb(
                        category: "stress-\(worker)",
                        message: "Worker \(worker) iter \(i) /Users/testuser/Desktop/a.txt user@example.com"
                    )
                    let snap = DiagnosticsManager.shared.recentBreadcrumbsSnapshot()
                    XCTAssertLessThanOrEqual(snap.count, DiagnosticsManager.maxBreadcrumbs)

                    if i % 25 == 0 {
                        let report = "# NanoDisplay 脱敏诊断报告\nworker=\(worker) iter=\(i)\n"
                        if let enc = try? DiagnosticsManager.encryptDiagnosticReport(report, recipientPublicKeyBase64: pubB64),
                           let dec = try? DiagnosticsManager.decryptAndVerifyDiagnosticReport(enc, privateKeyBase64: privB64) {
                            XCTAssertTrue(dec.contains("worker=\(worker) iter=\(i)"))
                        } else {
                            XCTFail("Concurrent encrypt/decrypt failed")
                        }
                    }
                }
            }
        }

        let result = group.wait(timeout: .now() + 20.0)
        XCTAssertEqual(result, .success, "Concurrent TSan stress test timed out")
    }
}
