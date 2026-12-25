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
        return "默认"
    }

    public var aspectRatioText: String {
        guard height > 0 else { return "" }
        let g = gcd(width, height)
        let rw = width / g
        let rh = height / g
        if rw == 16 && rh == 9 { return "16:9" }
        if rw == 16 && rh == 10 { return "16:10" }
        if rw == 21 && rh == 9 { return "21:9" }
        if rw == 32 && rh == 9 { return "32:9" }
        let ratio = Double(width) / Double(height)
        if abs(ratio - 16.0 / 9.0) < 0.02 { return "16:9" }
        if abs(ratio - 16.0 / 10.0) < 0.02 { return "16:10" }
        if abs(ratio - 21.0 / 9.0) < 0.05 { return "21:9" }
        return "\(rw):\(rh)"
    }

    public var resolutionKey: String {
        "\(width)x\(height)_\(isHiDPI ? "hidpi" : "lodpi")"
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
    public let physicalSizeMM: CGSize
    public let currentMode: DisplayModeItem?
    public let nativePixelWidth: Int
    public let nativePixelHeight: Int
    public let availableModes: [DisplayModeItem]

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
        case 3: return "DVI 1"
        case 4: return "DVI 2"
        case 15: return "DisplayPort 1"
        case 16: return "DisplayPort 2"
        case 17: return "HDMI 1"
        case 18: return "HDMI 2"
        case 19: return "HDMI 3"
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
    public var lastUpdated: Date? = nil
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
