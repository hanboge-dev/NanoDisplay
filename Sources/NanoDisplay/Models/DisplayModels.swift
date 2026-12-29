import Foundation
import CoreGraphics

public struct DisplayModeItem: Identifiable, Hashable {
    public let id: String
    public let ioModeID: Int32
    public let width: Int
    public let height: Int
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let refreshRate: Double
    public let isHiDPI: Bool
    public let isVRR: Bool
    public let isCurrent: Bool
    public let ioFlags: UInt32
    public let cgMode: CGDisplayMode?

    public var roundedRefreshRate: Int {
        Int(refreshRate.rounded())
    }

    public var resolutionLabel: String {
        "\(width) × \(height)"
    }

    public var pixelLabel: String {
        "\(pixelWidth) × \(pixelHeight)"
    }

    public var refreshLabel: String {
        if roundedRefreshRate > 0 {
            return isVRR ? "VRR \(roundedRefreshRate) Hz" : "\(roundedRefreshRate) Hz"
        }
        return L("display.refresh.default")
    }

    public var aspectRatioText: String {
        guard width > 0, height > 0 else { return "" }
        let ratio = Double(width) / Double(height)
        let standardRatios: [(String, Double, Double)] = [
            ("32:9", 32.0 / 9.0, 0.04),
            ("21:9", 21.0 / 9.0, 0.06),
            ("16:9", 16.0 / 9.0, 0.02),
            ("16:10", 16.0 / 10.0, 0.02),
            ("3:2", 3.0 / 2.0, 0.02),
            ("4:3", 4.0 / 3.0, 0.02),
            ("5:4", 5.0 / 4.0, 0.02),
            ("1:1", 1.0, 0.02)
        ]
        for (label, target, tol) in standardRatios {
            if abs(ratio - target) <= tol {
                return label
            }
        }
        let g = gcd(width, height)
        let rw = width / g
        let rh = height / g
        if rw <= 32 && rh <= 32 {
            return "\(rw):\(rh)"
        }
        return String(format: "%.2f:1", ratio)
    }

    public var resolutionKey: String {
        "\(width)x\(height)_\(isHiDPI ? "hidpi" : "lodpi")"
    }

    /// Flexible fuzzy search matching width, height, WxH pairs (with any separator like x / × / * / space),
    /// refresh rate, aspect ratio (e.g. "16:9", "4:3", "1:1"), or scaling mode ("hidpi" / "lodpi").
    /// Example: "2048" matches any mode whose width OR height contains "2048"; "2048 1152" matches both.
    public func matchesSearchQuery(_ rawQuery: String) -> Bool {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return true }

        let normalized = trimmed
            .replacingOccurrences(of: "：", with: ":")
            .replacingOccurrences(of: "×", with: " ")
            .replacingOccurrences(of: "x", with: " ")
            .replacingOccurrences(of: "*", with: " ")
            .replacingOccurrences(of: ",", with: " ")
        let tokens = normalized.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !tokens.isEmpty else { return true }

        let wStr = "\(width)"
        let hStr = "\(height)"
        let hzStr = "\(roundedRefreshRate)"
        let scaleStr = isHiDPI ? "hidpi" : "lodpi"
        let ratioStr = aspectRatioText.lowercased()

        return tokens.allSatisfy { token in
            wStr.contains(token)
                || hStr.contains(token)
                || hzStr.contains(token)
                || scaleStr.contains(token)
                || ratioStr.contains(token)
        }
    }

    public static func == (lhs: DisplayModeItem, rhs: DisplayModeItem) -> Bool {
        lhs.id == rhs.id && lhs.isCurrent == rhs.isCurrent
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

public func gcd(_ a: Int, _ b: Int) -> Int {
    var x = abs(a)
    var y = abs(b)
    while y != 0 {
        let t = x % y
        x = y
        y = t
    }
    return max(x, 1)
}

public struct DisplayInfo: Identifiable, Equatable {
    public let id: CGDirectDisplayID
    public let name: String
    public let vendorID: UInt32
    public let productID: UInt32
    public let serialNumber: UInt32
    public let isBuiltin: Bool
    public let isMain: Bool
    public let isMirrored: Bool
    public let mirrorMasterID: CGDirectDisplayID?
    public let physicalSizeMM: CGSize
    public let currentMode: DisplayModeItem?
    public let nativePixelWidth: Int
    public let nativePixelHeight: Int
    public let availableModes: [DisplayModeItem]

    public init(
        id: CGDirectDisplayID,
        name: String,
        vendorID: UInt32,
        productID: UInt32,
        serialNumber: UInt32,
        isBuiltin: Bool,
        isMain: Bool,
        isMirrored: Bool = false,
        mirrorMasterID: CGDirectDisplayID? = nil,
        physicalSizeMM: CGSize,
        currentMode: DisplayModeItem?,
        nativePixelWidth: Int,
        nativePixelHeight: Int,
        availableModes: [DisplayModeItem]
    ) {
        self.id = id
        self.name = name
        self.vendorID = vendorID
        self.productID = productID
        self.serialNumber = serialNumber
        self.isBuiltin = isBuiltin
        self.isMain = isMain
        self.isMirrored = isMirrored
        self.mirrorMasterID = mirrorMasterID
        self.physicalSizeMM = physicalSizeMM
        self.currentMode = currentMode
        self.nativePixelWidth = nativePixelWidth
        self.nativePixelHeight = nativePixelHeight
        self.availableModes = availableModes
    }

    public var vendorHex: String {
        String(format: "%x", vendorID)
    }

    public var productHex: String {
        String(format: "%x", productID)
    }

    public var persistentKey: String {
        "v\(vendorID)m\(productID)s\(serialNumber)"
    }

    public var overrideFilePath: String {
        "/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-\(vendorHex)/DisplayProductID-\(productHex)"
    }

    public var diagonalInches: Double? {
        guard physicalSizeMM.width > 10, physicalSizeMM.height > 10 else { return nil }
        let diagMM = hypot(physicalSizeMM.width, physicalSizeMM.height)
        return diagMM / 25.4
    }

    public var summarySubtitle: String {
        guard let mode = currentMode else { return "在线" }
        let hidpiTag = mode.isHiDPI ? "HiDPI" : "LoDPI"
        return "\(mode.resolutionLabel) · \(hidpiTag) · \(mode.refreshLabel)"
    }

    /// True for VM / virtual / dummy / wireless-mirror displays that have no physical backlight or DDC/CI channel.
    public var isLikelyVirtualDisplay: Bool {
        let lower = name.lowercased()
        return lower.contains("virtual")
            || lower.contains("dummy")
            || lower.contains("sidecar")
            || lower.contains("airplay")
    }

    /// Concise single-line reason shown when hardware brightness control is unavailable.
    public var brightnessUnavailableShortReason: String {
        if isLikelyVirtualDisplay {
            return L("display.reason.virtual_short")
        }
        if isBuiltin {
            return L("display.reason.builtin_short")
        }
        return L("display.reason.ddc_short")
    }

    /// Detailed actionable explanation shown in Settings when hardware brightness control is unavailable.
    public var brightnessUnavailableDetailReason: String {
        if isLikelyVirtualDisplay {
            return L("display.reason.virtual_detail")
        }
        if isBuiltin {
            return L("display.reason.builtin_detail")
        }
        return L("display.reason.ddc_detail")
    }
}

public struct DDCInputSource: Identifiable, Hashable, Codable {
    public let code: UInt16
    public var name: String

    public var id: UInt16 { code }

    public static let commonPresets: [DDCInputSource] = [
        DDCInputSource(code: 15, name: "DisplayPort 1"),
        DDCInputSource(code: 16, name: "DisplayPort 2"),
        DDCInputSource(code: 17, name: "HDMI 1"),
        DDCInputSource(code: 18, name: "HDMI 2"),
        DDCInputSource(code: 27, name: "USB-C / DP Alt")
    ]

    public static func defaultName(for code: UInt16) -> String {
        switch code {
        case 1: return "VGA 1"
        case 2: return "VGA 2"
        case 3: return "DVI 1"
        case 4: return "DVI 2"
        case 15: return "DisplayPort 1"
        case 16: return "DisplayPort 2"
        case 17: return "HDMI 1"
        case 18: return "HDMI 2"
        case 19: return "HDMI 3"
        case 20: return "HDMI 4"
        case 26: return "Thunderbolt"
        case 27: return "USB-C"
        default: return "输入源 #\(code)"
        }
    }
}

public struct DDCValue: Equatable {
    public var current: Int
    public var maximum: Int
    public var supported: Bool

    public var percentage: Double {
        guard maximum > 0 else { return 0 }
        return min(max(Double(current) / Double(maximum), 0), 1)
    }

    public static let unsupported = DDCValue(current: 0, maximum: 100, supported: false)
}

public enum BrightnessControlSource: String, Equatable {
    case nativeHDR = "HDR 原生"
    case nativeApple = "系统原生"
    case ddcHardware = "DDC 硬件"
    case unavailable = "不可用"
}

public struct DisplayDDCState: Equatable {
    public var isAvailable: Bool = false
    public var isLoading: Bool = false
    public var supportsHDR: Bool = false
    public var isHDRActive: Bool = false
    public var brightnessSource: BrightnessControlSource = .unavailable
    public var contrastLockedByHDR: Bool = false
    public var statusMessage: String = "尚未检测"
    public var brightness: DDCValue = .unsupported
    public var contrast: DDCValue = .unsupported
    public var volume: DDCValue = .unsupported
    public var isMuted: Bool = false
    public var muteSupported: Bool = false
    public var currentInputSource: UInt16? = nil
    public var inputSourceSupported: Bool = false
    /// Real physical input sources reported by the monitor via DDC/CI MCCS 0xF3 Capabilities (`60(...)`).
    /// Empty when not yet probed or when a legacy monitor does not respond to 0xF3.
    public var detectedInputSources: [DDCInputSource] = []
    public var lastUpdated: Date? = nil

    /// Returns hardware-reported input sources when available (always keeping `currentInputSource` visible),
    /// or falls back gracefully to `fallback` for legacy displays without 0xF3 capabilities support.
    public func effectiveInputSources(fallback: [DDCInputSource]) -> [DDCInputSource] {
        var sources = detectedInputSources.isEmpty ? fallback : detectedInputSources
        if let cur = currentInputSource, !sources.contains(where: { $0.code == cur }) {
            sources.append(DDCInputSource(code: cur, name: DDCInputSource.defaultName(for: cur)))
        }
        return sources
    }
}

public struct CustomHiDPIEntry: Identifiable, Hashable, Codable {
    public let width: Int
    public let height: Int
    public var isHiDPI: Bool

    public var id: String {
        "\(width)x\(height)_\(isHiDPI ? "hidpi" : "lodpi")"
    }

    public var label: String {
        "\(width) × \(height)"
    }

    public var backingLabel: String {
        isHiDPI ? "\(width * 2) × \(height * 2)" : "\(width) × \(height)"
    }
}

public struct OverrideFileSummary: Equatable {
    public var fileExists: Bool
    public var filePath: String
    public var rawEntryCount: Int
    public var hiDPIResolutions: [CustomHiDPIEntry]
    public var loDPIOnlyResolutions: [CustomHiDPIEntry]
    public var looksLikeSmoothScaling: Bool
}
