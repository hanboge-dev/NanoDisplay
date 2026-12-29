import Foundation

public final class HiDPIOverrideManager {
    public static let shared = HiDPIOverrideManager()

    private init() {}

    // MARK: - Binary Encoding / Decoding of macOS scale-resolutions

    /// Decodes a single `scale-resolutions` Data entry.
    /// 8-byte entry:  [width: UInt32 BE, height: UInt32 BE]
    /// 16-byte entry: [width: UInt32 BE, height: UInt32 BE, flag1: UInt32 BE, flag2: UInt32 BE]
    /// Apple Silicon / macOS HiDPI 2x entries carry (2W, 2H) with flags 0x00000009 0x00200000 (or 0x00000001).
    public static func decodeEntry(_ data: Data) -> (width: Int, height: Int, isHiDPIFlag: Bool)? {
        guard data.count >= 8 else { return nil }
        let width = Int(readUInt32BE(data, offset: 0))
        let height = Int(readUInt32BE(data, offset: 4))
        guard width > 0, height > 0 else { return nil }

        if data.count >= 16 {
            let flag1 = readUInt32BE(data, offset: 8)
            let flag2 = readUInt32BE(data, offset: 12)
            let isHiDPI = (flag1 == 0x00000009 && flag2 == 0x00200000) || (flag1 == 0x00000001)
            return (width, height, isHiDPI)
        } else if data.count >= 12 {
            let flag1 = readUInt32BE(data, offset: 8)
            return (width, height, flag1 == 0x00000001 || flag1 == 0x00000009)
        }
        return (width, height, false)
    }

    public static func encodeEntry(width: Int, height: Int, hiDPIFlag: Bool) -> Data {
        var bytes = Data()
        appendUInt32BE(&bytes, UInt32(width))
        appendUInt32BE(&bytes, UInt32(height))
        if hiDPIFlag {
            appendUInt32BE(&bytes, 0x00000009)
            appendUInt32BE(&bytes, 0x00200000)
        }
        return bytes
    }

    private static func readUInt32BE(_ data: Data, offset: Int) -> UInt32 {
        let b0 = UInt32(data[data.startIndex + offset]) << 24
        let b1 = UInt32(data[data.startIndex + offset + 1]) << 16
        let b2 = UInt32(data[data.startIndex + offset + 2]) << 8
        let b3 = UInt32(data[data.startIndex + offset + 3])
        return b0 | b1 | b2 | b3
    }

    private static func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
        var bigEndian = value.bigEndian
        withUnsafeBytes(of: &bigEndian) { data.append(contentsOf: $0) }
    }

    // MARK: - Reading Existing System Overrides

    public func readOverrideSummary(for display: DisplayInfo) -> OverrideFileSummary {
        readOverrideSummary(atPath: display.overrideFilePath)
    }

    public func readOverrideSummary(atPath path: String) -> OverrideFileSummary {
        guard FileManager.default.fileExists(atPath: path),
              let data = FileManager.default.contents(atPath: path),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let rawEntries = plist["scale-resolutions"] as? [Data] else {
            return OverrideFileSummary(
                fileExists: FileManager.default.fileExists(atPath: path),
                filePath: path,
                rawEntryCount: 0,
                hiDPIResolutions: [],
                loDPIOnlyResolutions: [],
                looksLikeSmoothScaling: false
            )
        }

        var hiDPISet = Set<CustomHiDPIEntry>()
        var loDPISet = Set<CustomHiDPIEntry>()
        var backingSizesForHiDPI = Set<String>()

        for raw in rawEntries {
            guard let decoded = Self.decodeEntry(raw) else { continue }
            if decoded.isHiDPIFlag {
                let logicalW = decoded.width / 2
                let logicalH = decoded.height / 2
                if logicalW >= 640 && logicalH >= 360 {
                    hiDPISet.insert(CustomHiDPIEntry(width: logicalW, height: logicalH, isHiDPI: true))
                    backingSizesForHiDPI.insert("\(decoded.width)x\(decoded.height)")
                }
            } else {
                loDPISet.insert(CustomHiDPIEntry(width: decoded.width, height: decoded.height, isHiDPI: false))
            }
        }

        // Filter out LoDPI entries that are merely 1x or 2x companions of HiDPI entries
        let pureLoDPI = loDPISet.filter { entry in
            let is1xCompanion = hiDPISet.contains(CustomHiDPIEntry(width: entry.width, height: entry.height, isHiDPI: true))
            let is2xCompanion = backingSizesForHiDPI.contains("\(entry.width)x\(entry.height)")
            return !is1xCompanion && !is2xCompanion
        }

        let sortedHiDPI = hiDPISet.sorted {
            if $0.width != $1.width { return $0.width > $1.width }
            return $0.height > $1.height
        }
        let sortedLoDPI = pureLoDPI.sorted {
            if $0.width != $1.width { return $0.width > $1.width }
            return $0.height > $1.height
        }

        return OverrideFileSummary(
            fileExists: true,
            filePath: path,
            rawEntryCount: rawEntries.count,
            hiDPIResolutions: sortedHiDPI,
            loDPIOnlyResolutions: sortedLoDPI,
            looksLikeSmoothScaling: sortedHiDPI.count >= 25
        )
    }

    // MARK: - Generating Override Plist

    public static func generateSmoothScalingHiDPI(nativeWidth: Int, nativeHeight: Int) -> [CustomHiDPIEntry] {
        guard nativeWidth >= 1280, nativeHeight >= 720 else { return [] }
        let aspect = Double(nativeHeight) / Double(nativeWidth)
        let minWidth = max(1024, Int((Double(nativeWidth) * 0.40).rounded()))
        let maxWidth = nativeWidth

        var entries: [CustomHiDPIEntry] = []
        var w = (minWidth / 16) * 16
        while w <= maxWidth {
            let h = Int((Double(w) * aspect / 2.0).rounded()) * 2
            if w >= 1024 && h >= 576 {
                entries.append(CustomHiDPIEntry(width: w, height: h, isHiDPI: true))
            }
            w += 16
        }
        return entries
    }

    /// Returns `true` when `entry` matches an auto-generated smooth-scaling step (including legacy odd-height
    /// rounding within ±1 px) so hand-added user custom resolutions can be cleanly separated and surfaced first.
    public static func isAutoSmoothScalingEntry(_ entry: CustomHiDPIEntry, nativeWidth: Int, nativeHeight: Int) -> Bool {
        guard entry.isHiDPI, nativeWidth >= 1280, nativeHeight >= 720 else { return false }
        let minSmoothW = max(1024, (Int((Double(nativeWidth) * 0.40).rounded()) / 16) * 16)
        guard entry.width >= minSmoothW, entry.width <= nativeWidth, entry.width % 16 == 0 else { return false }
        let expectedH = (Double(entry.width) * Double(nativeHeight) / Double(nativeWidth)).rounded()
        return abs(Double(entry.height) - expectedH) <= 1.0
    }

    /// Extracts resolution keys (e.g. `"1111x1111_hidpi"`) that the user explicitly added as custom HiDPI
    /// entries — excluding auto-generated smooth-scaling steps and the display's 4 standard recommendations.
    public static func userCustomHiDPIKeys(for display: DisplayInfo, summary: OverrideFileSummary?) -> Set<String> {
        guard let summary, summary.fileExists, !summary.hiDPIResolutions.isEmpty else { return [] }
        let recs = HiDPIRecommendationEngine.recommend(for: display)
        var recKeys = Set<String>()
        for rec in recs {
            recKeys.insert("\(rec.width)x\(rec.height)_hidpi")
            if let matched = HiDPIRecommendationEngine.bestMatchingMode(for: rec, in: display) {
                recKeys.insert(matched.resolutionKey)
            }
        }

        var result = Set<String>()
        for entry in summary.hiDPIResolutions {
            let key = "\(entry.width)x\(entry.height)_hidpi"
            if recKeys.contains(key) { continue }
            if summary.looksLikeSmoothScaling,
               isAutoSmoothScalingEntry(entry, nativeWidth: display.nativePixelWidth, nativeHeight: display.nativePixelHeight) {
                continue
            }
            result.insert(key)
        }
        return result
    }

    public static func buildOverridePlistData(
        vendorID: UInt32,
        productID: UInt32,
        entries: [CustomHiDPIEntry],
        includeSmoothScaling: Bool,
        nativeWidth: Int,
        nativeHeight: Int
    ) throws -> Data {
        var allEntries = Set<CustomHiDPIEntry>(entries)
        if includeSmoothScaling {
            for smooth in generateSmoothScalingHiDPI(nativeWidth: nativeWidth, nativeHeight: nativeHeight) {
                allEntries.insert(smooth)
            }
        }

        var encodedSet = Set<Data>()
        for entry in allEntries {
            guard entry.width >= 640, entry.height >= 360 else { continue }
            if entry.isHiDPI {
                let backingW = entry.width * 2
                let backingH = entry.height * 2
                encodedSet.insert(encodeEntry(width: backingW, height: backingH, hiDPIFlag: true))
                encodedSet.insert(encodeEntry(width: backingW, height: backingH, hiDPIFlag: false))
                encodedSet.insert(encodeEntry(width: entry.width, height: entry.height, hiDPIFlag: false))
            } else {
                encodedSet.insert(encodeEntry(width: entry.width, height: entry.height, hiDPIFlag: false))
            }
        }

        let sortedData = encodedSet.sorted { lhs, rhs in
            let d1 = decodeEntry(lhs)
            let d2 = decodeEntry(rhs)
            if (d1?.width ?? 0) != (d2?.width ?? 0) { return (d1?.width ?? 0) < (d2?.width ?? 0) }
            if (d1?.height ?? 0) != (d2?.height ?? 0) { return (d1?.height ?? 0) < (d2?.height ?? 0) }
            return lhs.count < rhs.count
        }

        let plistDict: [String: Any] = [
            "DisplayVendorID": Int(vendorID),
            "DisplayProductID": Int(productID),
            "scale-resolutions": sortedData
        ]

        return try PropertyListSerialization.data(fromPropertyList: plistDict, format: .xml, options: 0)
    }

    // MARK: - Privileged Apply & Remove (Zero Background Daemon)

    public func applyOverride(
        for display: DisplayInfo,
        entries: [CustomHiDPIEntry],
        includeSmoothScaling: Bool
    ) throws {
        let plistData = try Self.buildOverridePlistData(
            vendorID: display.vendorID,
            productID: display.productID,
            entries: entries,
            includeSmoothScaling: includeSmoothScaling,
            nativeWidth: display.nativePixelWidth,
            nativeHeight: display.nativePixelHeight
        )

        backupExistingOverrideIfNeeded(for: display)

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("NanoDisplay-override-\(UUID().uuidString).plist")
        try plistData.write(to: tempURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let targetDir = "/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-\(display.vendorHex)"
        let targetFile = "\(targetDir)/DisplayProductID-\(display.productHex)"

        let shellCmd = """
        mkdir -p '\(targetDir)' && cp '\(tempURL.path)' '\(targetFile)' && chmod 644 '\(targetFile)' && chown root:wheel '\(targetFile)'
        """
        try runPrivilegedShell(shellCmd)
    }

    /// Writes HiDPI override plists for multiple displays in a SINGLE administrator privilege prompt.
    public func applyBatchOverrides(
        _ targets: [(display: DisplayInfo, entries: [CustomHiDPIEntry], includeSmoothScaling: Bool)]
    ) throws {
        guard !targets.isEmpty else { return }
        var tempURLs: [URL] = []
        var commands: [String] = []
        defer {
            for url in tempURLs {
                try? FileManager.default.removeItem(at: url)
            }
        }

        for item in targets {
            let plistData = try Self.buildOverridePlistData(
                vendorID: item.display.vendorID,
                productID: item.display.productID,
                entries: item.entries,
                includeSmoothScaling: item.includeSmoothScaling,
                nativeWidth: item.display.nativePixelWidth,
                nativeHeight: item.display.nativePixelHeight
            )
            backupExistingOverrideIfNeeded(for: item.display)

            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("NanoDisplay-override-\(UUID().uuidString).plist")
            try plistData.write(to: tempURL, options: .atomic)
            tempURLs.append(tempURL)

            let targetDir = "/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-\(item.display.vendorHex)"
            let targetFile = "\(targetDir)/DisplayProductID-\(item.display.productHex)"
            commands.append(
                "mkdir -p '\(targetDir)' && cp '\(tempURL.path)' '\(targetFile)' && chmod 644 '\(targetFile)' && chown root:wheel '\(targetFile)'"
            )
        }

        try runPrivilegedShell(commands.joined(separator: " && "))
    }

    public func removeOverride(for display: DisplayInfo) throws {
        backupExistingOverrideIfNeeded(for: display)
        let targetFile = display.overrideFilePath
        let shellCmd = "rm -f '\(targetFile)'"
        try runPrivilegedShell(shellCmd)
    }

    private func backupExistingOverrideIfNeeded(for display: DisplayInfo) {
        let path = display.overrideFilePath
        guard FileManager.default.fileExists(atPath: path),
              let data = FileManager.default.contents(atPath: path) else { return }
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return
        }
        let backupDir = appSupport.appendingPathComponent("NanoDisplay/Backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let backupFile = backupDir.appendingPathComponent("v\(display.vendorHex)-p\(display.productHex)-\(stamp).plist")
        try? data.write(to: backupFile, options: .atomic)
    }

    private func runPrivilegedShell(_ shellCommand: String) throws {
        let escaped = shellCommand
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges"

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]

        let errorPipe = Pipe()
        process.standardError = errorPipe

        try process.run()
        process.waitUntilExit()

        if process.terminationStatus != 0 {
            let errData = errorPipe.fileHandleForReading.readDataToEndOfFile()
            let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "用户取消或授权失败"
            throw NSError(domain: "NanoDisplay.Override", code: Int(process.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: errStr
            ])
        }
    }
}
