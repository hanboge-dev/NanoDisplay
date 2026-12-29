import Foundation
import CoreGraphics

public enum HiDPIRecommendationTag: String, Hashable {
    case optimal = "最佳推荐"
    case pixelPerfect = "点对点最锐利"
    case comfortable = "舒适大字"
    case spacious = "宽敞视野"
    case moreSpace = "更多空间"
    case nativeSpace = "原生空间"

    public var localizedTitle: String {
        switch self {
        case .optimal: return L("tag.optimal")
        case .pixelPerfect: return L("tag.pixel_perfect")
        case .comfortable: return L("tag.comfortable")
        case .spacious: return L("tag.spacious")
        case .moreSpace: return L("tag.more_space")
        case .nativeSpace: return L("tag.native_space")
        }
    }

    public var localizedShortTitle: String {
        switch self {
        case .optimal: return L("tag.short.optimal")
        case .pixelPerfect: return L("tag.short.pixel_perfect")
        case .comfortable: return L("tag.short.comfortable")
        case .spacious: return L("tag.short.spacious")
        case .moreSpace: return L("tag.short.more_space")
        case .nativeSpace: return L("tag.short.native_space")
        }
    }
}

public struct StandardScalePreset: Identifiable, Hashable {
    public let width: Int
    public let height: Int
    public let scaleLabel: String
    public let percentOfNative: Int

    public var id: String { "\(width)x\(height)" }
    public var resolutionLabel: String { "\(width) × \(height)" }
    public var entry: CustomHiDPIEntry {
        CustomHiDPIEntry(width: width, height: height, isHiDPI: true)
    }
}

public struct HiDPIRecommendation: Identifiable, Hashable {
    public let width: Int
    public let height: Int
    public let tag: HiDPIRecommendationTag
    public let reason: String
    public let priority: Int
    public let logicalPPI: Int?

    public var id: String { "\(width)x\(height)" }
    public var resolutionLabel: String { "\(width) × \(height)" }
    public var backingLabel: String { "\(width * 2) × \(height * 2)" }

    public var entry: CustomHiDPIEntry {
        CustomHiDPIEntry(width: width, height: height, isHiDPI: true)
    }
}

public enum HiDPIRecommendationEngine {

    /// Generates ranked optimal HiDPI recommendations based on a display's native pixel dimensions
    /// and physical size (when available).
    public static func recommend(for display: DisplayInfo) -> [HiDPIRecommendation] {
        recommend(
            nativeWidth: display.nativePixelWidth,
            nativeHeight: display.nativePixelHeight,
            physicalSizeMM: display.physicalSizeMM,
            isBuiltin: display.isBuiltin
        )
    }

    public static func recommend(
        nativeWidth: Int,
        nativeHeight: Int,
        physicalSizeMM: CGSize = .zero,
        isBuiltin: Bool = false
    ) -> [HiDPIRecommendation] {
        guard nativeWidth >= 1280, nativeHeight >= 720 else { return [] }

        let aspect = Double(nativeWidth) / Double(nativeHeight)
        let diagInches: Double? = (physicalSizeMM.width > 50 && physicalSizeMM.height > 50)
            ? hypot(physicalSizeMM.width, physicalSizeMM.height) / 25.4
            : nil
        let nativePPI: Double? = diagInches.flatMap { $0 > 5 ? hypot(Double(nativeWidth), Double(nativeHeight)) / $0 : nil }

        func ppi(forWidth w: Int, height h: Int) -> Int? {
            guard let diag = diagInches, diag > 5 else { return nil }
            return Int((hypot(Double(w), Double(h)) / diag).rounded())
        }

        func aligned(_ targetW: Double) -> (Int, Int) {
            // Snap width to multiple of 16 (standard macOS/GPU HiDPI alignment)
            let w = max(1024, Int((targetW / 16.0).rounded()) * 16)
            let rawH = Double(w) / aspect
            let h = max(576, Int((rawH / 2.0).rounded()) * 2)
            return (w, h)
        }

        var items: [HiDPIRecommendation] = []
        var seen = Set<String>()

        func add(_ w: Int, _ h: Int, tag: HiDPIRecommendationTag, reason: String, priority: Int) {
            let key = "\(w)x\(h)"
            guard !seen.contains(key), w >= 1024, h >= 576 else { return }
            seen.insert(key)
            items.append(HiDPIRecommendation(
                width: w,
                height: h,
                tag: tag,
                reason: reason,
                priority: priority,
                logicalPPI: ppi(forWidth: w, height: h)
            ))
        }

        // Case 1: 5K+ displays (>= 5000px wide AND >= 2160px tall, e.g., 5120x2880, 6016x3384 — excludes 32:9 5120x1440!)
        if nativeWidth >= 5000 && nativeHeight >= 2160 {
            let halfW = nativeWidth / 2
            let halfH = nativeHeight / 2
            add(halfW, halfH, tag: .optimal, reason: "原生 2:1 整数点对点 Retina · 最清晰", priority: 1)
            let (sW, sH) = aligned(Double(nativeWidth) * 0.5625)
            add(sW, sH, tag: .spacious, reason: "更宽敞工作空间 · Retina 锐利", priority: 2)
            let (cW, cH) = aligned(Double(nativeWidth) * 0.4375)
            add(cW, cH, tag: .comfortable, reason: "字体更大更护眼", priority: 3)
        }
        // Case 2: 4K UHD / 4K+ displays (3600..4999px wide AND >= 1800px tall — excludes 3840x1600 / 3840x1080 ultrawides!)
        else if nativeWidth >= 3600 && nativeHeight >= 1800 {
            let isLarge4K = (diagInches ?? 27.0) >= 30.0
            let (qhdW, qhdH) = (nativeWidth == 3840 && nativeHeight == 2160)
                ? (2560, 1440)
                : aligned(Double(nativeWidth) * 2.0 / 3.0)
            let halfW = nativeWidth / 2
            let halfH = nativeHeight / 2
            let (wideW, wideH) = (nativeWidth == 3840 && nativeHeight == 2160)
                ? (3008, 1692)
                : aligned(Double(nativeWidth) * 0.78)
            let (comfW, comfH) = (nativeWidth == 3840 && nativeHeight == 2160)
                ? (2304, 1296)
                : aligned(Double(nativeWidth) * 0.60)

            if isLarge4K {
                add(wideW, wideH, tag: .optimal, reason: "大屏 4K 黄金视野 · 清晰度与空间兼顾", priority: 1)
                add(qhdW, qhdH, tag: .comfortable, reason: "经典 2K 等效视野 · 字体舒适", priority: 2)
                add(halfW, halfH, tag: .pixelPerfect, reason: "2:1 整数像素点对点 · 极致锐利大字", priority: 3)
            } else {
                add(qhdW, qhdH, tag: .optimal, reason: "27 寸 4K 黄金比例 · 视野与清晰度最佳平衡", priority: 1)
                add(halfW, halfH, tag: .pixelPerfect, reason: "2:1 整数像素点对点 · 字体最大最锐利", priority: 2)
                add(comfW, comfH, tag: .comfortable, reason: "略大于 2K 字体 · 长时间阅读更省眼", priority: 3)
                add(wideW, wideH, tag: .spacious, reason: "更多内容显示 · 适合多窗口办公", priority: 4)
            }
        }
        // Case 3: Ultrawide QHD (e.g., 3440x1440)
        else if nativeWidth >= 3200 && aspect >= 2.1 {
            let (optW, optH) = aligned(Double(nativeWidth) * 0.80)
            let (comfW, comfH) = aligned(Double(nativeWidth) * 0.75)
            add(optW, optH, tag: .optimal, reason: "带鱼屏黄金缩放 (80%) · 字体清晰视野足", priority: 1)
            add(comfW, comfH, tag: .comfortable, reason: "舒适阅读字号 (75%) · 更省眼", priority: 2)
            add(nativeWidth, nativeHeight, tag: .nativeSpace, reason: "100% 原生工作空间 · 2× Retina 渲染", priority: 3)
        }
        // Case 4a: High-PPI Retina 2.5K–3.5K displays (MacBook 13"–16", portable 2.5K/2.8K, Retina virtual displays)
        // Native 2:1 integer Retina (halfW x halfH) is the true baseline so UI never becomes microscopic.
        else if nativeWidth >= 2400 && (isBuiltin || (nativePPI ?? 0) >= 140.0) {
            let halfW = (nativeWidth / 2 / 2) * 2
            let halfH = (nativeHeight / 2 / 2) * 2
            let is2880x1800 = (nativeWidth == 2880 && nativeHeight == 1800)
            let is2560x1600 = (nativeWidth == 2560 && nativeHeight == 1600)

            let (comfW, comfH) = is2880x1800 ? (1280, 800)
                : (is2560x1600 ? (1152, 720) : aligned(Double(nativeWidth) * 0.444))
            let (spaciousW, spaciousH) = is2880x1800 ? (1680, 1050)
                : (is2560x1600 ? (1440, 900) : aligned(Double(nativeWidth) * 0.583))
            let (moreW, moreH) = is2880x1800 ? (1920, 1200)
                : (is2560x1600 ? (1680, 1050) : aligned(Double(nativeWidth) * 0.667))

            add(halfW, halfH, tag: .optimal, reason: "原生 2:1 整数点对点 Retina · 字号清晰舒适", priority: 1)
            add(comfW, comfH, tag: .comfortable, reason: "字体更大更清晰 · 长时间看更省眼", priority: 2)
            add(spaciousW, spaciousH, tag: .spacious, reason: "更宽敞视野 · 兼顾锐利度与空间", priority: 3)
            add(moreW, moreH, tag: .moreSpace, reason: "更多内容空间 · 适合多窗口办公", priority: 4)
        }
        // Case 4b: Desktop 2K / QHD / QHD+ (2400..3599px wide, ~90–125 PPI, e.g., 27" 2560x1440)
        else if nativeWidth >= 2400 {
            let is16by9 = nativeWidth == 2560 && nativeHeight == 1440
            let is16by10 = nativeWidth == 2560 && nativeHeight == 1600

            let (optW, optH) = is16by9 ? (2048, 1152) : (is16by10 ? (2048, 1280) : aligned(Double(nativeWidth) * 0.80))
            let (comfW, comfH) = is16by9 ? (1920, 1080) : (is16by10 ? (1920, 1200) : aligned(Double(nativeWidth) * 0.75))
            let (spaciousW, spaciousH) = is16by9 ? (2304, 1296) : (is16by10 ? (2304, 1440) : aligned(Double(nativeWidth) * 0.90))

            add(optW, optH, tag: .optimal, reason: "2K 屏黄金平衡 (80%) · 4K 级渲染锐利且空间适中", priority: 1)
            add(comfW, comfH, tag: .comfortable, reason: "经典 4K 渲染 (75%) · 字号舒适不累眼", priority: 2)
            add(spaciousW, spaciousH, tag: .spacious, reason: "宽敞视野 (90%) · 接近原生布局大小", priority: 3)
            add(nativeWidth, nativeHeight, tag: .nativeSpace, reason: "100% 原生视野 · 5K 级超采样 HiDPI", priority: 4)
        }
        // Case 5: 1080p / Full HD (1600..2399px wide, e.g., 1920x1080)
        else {
            let (comfW, comfH) = (nativeWidth == 1920 && nativeHeight == 1080)
                ? (1600, 900)
                : aligned(Double(nativeWidth) * 0.833)
            let (largeW, largeH) = (nativeWidth == 1920 && nativeHeight == 1080)
                ? (1440, 810)
                : aligned(Double(nativeWidth) * 0.75)

            add(nativeWidth, nativeHeight, tag: .optimal, reason: "原生视野 + 4K 超采样 HiDPI · 彻底消除文字发虚", priority: 1)
            add(comfW, comfH, tag: .comfortable, reason: "更大字号 · 适合远距观感", priority: 2)
            add(largeW, largeH, tag: .spacious, reason: "超大字号 HiDPI", priority: 3)
        }

        return items.sorted { $0.priority < $1.priority }
    }

    /// Finds the best matching live `DisplayModeItem` for a recommendation,
    /// preferring the display's current refresh rate (or highest available refresh rate).
    public static func bestMatchingMode(
        for rec: HiDPIRecommendation,
        in display: DisplayInfo
    ) -> DisplayModeItem? {
        let preferredHz = display.currentMode?.roundedRefreshRate
        let preferredVRR = display.currentMode?.isVRR ?? false
        var candidates = display.availableModes.filter {
            $0.isHiDPI && $0.width == rec.width && $0.height == rec.height
        }
        // Apple Silicon WindowServer often caps native-width HiDPI slightly below exact panel width
        // (e.g., 2544x1431 on 2560x1440, or 2800x1750 on 2880x1800). Match up to 5% below native width
        // (strictly above the 90% spacious tier so tiers never collide).
        if candidates.isEmpty && rec.tag == .nativeSpace {
            let maxGap = max(32, Int((Double(rec.width) * 0.05).rounded()))
            let nearNative = display.availableModes.filter {
                $0.isHiDPI && $0.width <= rec.width && (rec.width - $0.width) <= maxGap
            }
            if let maxNearW = nearNative.map(\.width).max() {
                candidates = nearNative.filter { $0.width == maxNearW }
            }
        }
        guard !candidates.isEmpty else { return nil }

        if let current = candidates.first(where: { $0.isCurrent }) {
            return current
        }

        // Strongly prefer matching current VRR state to avoid jarring DisplayPort link renegotiation (black screen)
        let sameVRRCandidates = candidates.filter { $0.isVRR == preferredVRR }
        let pool = sameVRRCandidates.isEmpty ? candidates : sameVRRCandidates

        if let preferredHz, let sameHz = pool.first(where: { $0.roundedRefreshRate == preferredHz }) {
            return sameHz
        }
        return pool.max(by: { $0.refreshRate < $1.refreshRate })
    }

    /// Looks up whether a `DisplayModeItem` is the exact recommended HiDPI option for `display`.
    /// Matches ONLY the single best-matching resolution per recommendation so near-native tags
    /// (e.g., `最大视野` / `原生空间`) are never duplicated onto multiple neighboring widths.
    public static func matchingRecommendation(
        for mode: DisplayModeItem,
        in display: DisplayInfo,
        recommendations: [HiDPIRecommendation]
    ) -> HiDPIRecommendation? {
        guard mode.isHiDPI else { return nil }
        for rec in recommendations {
            if let best = bestMatchingMode(for: rec, in: display),
               best.width == mode.width && best.height == mode.height {
                return rec
            }
        }
        return nil
    }

    /// Generates an ordered, aspect-matched ladder of macOS-legal standard HiDPI resolutions
    /// from large-text (~40% native width) up to full native width (100%), so users can pick any
    /// lower/larger or higher/smaller visual scale with a slider instead of guessing raw pixel numbers.
    public static func standardScalingPresets(for display: DisplayInfo) -> [StandardScalePreset] {
        standardScalingPresets(
            nativeWidth: display.nativePixelWidth,
            nativeHeight: display.nativePixelHeight
        )
    }

    public static func standardScalingPresets(nativeWidth: Int, nativeHeight: Int) -> [StandardScalePreset] {
        guard nativeWidth >= 1280, nativeHeight >= 720 else { return [] }
        let aspect = Double(nativeWidth) / Double(nativeHeight)
        let minW = max(960, Int((Double(nativeWidth) * 0.38).rounded()))

        // Well-known clean standard widths matching macOS display presets
        let standardWidths: [Int]
        if abs(aspect - (16.0 / 9.0)) < 0.04 {
            standardWidths = [1024, 1152, 1280, 1440, 1600, 1792, 1920, 2048, 2304, 2560, 2880, 3008, 3200, 3840]
        } else if abs(aspect - (16.0 / 10.0)) < 0.04 {
            standardWidths = [1024, 1152, 1280, 1440, 1680, 1920, 2048, 2304, 2560, 2880]
        } else {
            let ratios: [Double] = [0.40, 0.45, 0.50, 0.5625, 0.625, 0.70, 0.75, 0.80, 0.90, 1.00]
            standardWidths = ratios.map { Int((Double(nativeWidth) * $0 / 16.0).rounded()) * 16 }
        }

        var candidateWidths = standardWidths.filter { $0 >= minW && $0 <= nativeWidth }
        let halfW = (nativeWidth / 2 / 2) * 2
        if halfW >= 960 && !candidateWidths.contains(halfW) {
            candidateWidths.append(halfW)
        }
        if !candidateWidths.contains(nativeWidth) {
            candidateWidths.append(nativeWidth)
        }
        candidateWidths = Array(Set(candidateWidths)).sorted()

        var seen = Set<String>()
        var presets: [StandardScalePreset] = []
        for w in candidateWidths {
            let h = (w == nativeWidth)
                ? nativeHeight
                : max(540, Int((Double(w) / aspect / 2.0).rounded()) * 2)
            let key = "\(w)x\(h)"
            guard !seen.contains(key) else { continue }
            seen.insert(key)

            let pct = Int((Double(w) / Double(nativeWidth) * 100.0).rounded())
            let isExactHalf = abs(w * 2 - nativeWidth) <= 4 && abs(h * 2 - nativeHeight) <= 4
            let label: String
            if isExactHalf {
                label = "2× 点对点 · 清晰大字"
            } else if w == nativeWidth {
                label = "原生空间（文字最小）"
            } else if pct <= 48 {
                label = "超大字"
            } else if pct <= 58 {
                label = "大字"
            } else if pct <= 68 {
                label = "偏大字"
            } else if pct <= 82 {
                label = "适中清晰"
            } else {
                label = "宽敞视野"
            }

            presets.append(StandardScalePreset(
                width: w,
                height: h,
                scaleLabel: label,
                percentOfNative: pct
            ))
        }
        return presets
    }

    /// Backwards-compatible overload when no `DisplayInfo` is available.
    public static func matchingRecommendation(
        for mode: DisplayModeItem,
        in recommendations: [HiDPIRecommendation]
    ) -> HiDPIRecommendation? {
        guard mode.isHiDPI else { return nil }
        return recommendations.first(where: { $0.width == mode.width && $0.height == mode.height })
    }
}
