import Foundation
import CoreGraphics

public enum HiDPIRecommendationTag: String, Hashable {
    case optimal = "最佳推荐"
    case pixelPerfect = "点对点最锐利"
    case comfortable = "舒适大字"
    case spacious = "宽敞视野"
    case nativeSpace = "原生空间"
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
            physicalSizeMM: display.physicalSizeMM
        )
    }

    public static func recommend(
        nativeWidth: Int,
        nativeHeight: Int,
        physicalSizeMM: CGSize = .zero
    ) -> [HiDPIRecommendation] {
        guard nativeWidth >= 1280, nativeHeight >= 720 else { return [] }

        let aspect = Double(nativeWidth) / Double(nativeHeight)
        let diagInches: Double? = (physicalSizeMM.width > 50 && physicalSizeMM.height > 50)
            ? hypot(physicalSizeMM.width, physicalSizeMM.height) / 25.4
            : nil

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

        // Case 1: 5K+ displays (>= 5000px wide, e.g., 5120x2880)
        if nativeWidth >= 5000 {
            let halfW = nativeWidth / 2
            let halfH = nativeHeight / 2
            add(halfW, halfH, tag: .optimal, reason: "原生 2:1 整数点对点 Retina · 最清晰", priority: 1)
            let (sW, sH) = aligned(Double(nativeWidth) * 0.5625)
            add(sW, sH, tag: .spacious, reason: "更宽敞工作空间 · Retina 锐利", priority: 2)
            let (cW, cH) = aligned(Double(nativeWidth) * 0.4375)
            add(cW, cH, tag: .comfortable, reason: "字体更大更护眼", priority: 3)
        }
        // Case 2: 4K UHD / 4K+ displays (3600..4999px wide, e.g., 3840x2160)
        else if nativeWidth >= 3600 {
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
        // Case 4: 2K / QHD / QHD+ (2400..3599px wide, e.g., 2560x1440, 2560x1600)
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
        // Apple Silicon WindowServer often caps HiDPI width slightly below exact native width (e.g., 2544x1431 on 2560x1440)
        if candidates.isEmpty && rec.tag == .nativeSpace {
            let nearNative = display.availableModes.filter {
                $0.isHiDPI && $0.width <= rec.width && (rec.width - $0.width) <= 32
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

    /// Looks up whether a `DisplayModeItem` is one of the recommended HiDPI options for the display.
    public static func matchingRecommendation(
        for mode: DisplayModeItem,
        in recommendations: [HiDPIRecommendation]
    ) -> HiDPIRecommendation? {
        guard mode.isHiDPI else { return nil }
        if let exact = recommendations.first(where: { $0.width == mode.width && $0.height == mode.height }) {
            return exact
        }
        // Match near-native Apple Silicon capped HiDPI (e.g. 2544x1431 for 2560x1440 nativeSpace)
        return recommendations.first(where: {
            $0.tag == .nativeSpace && mode.width <= $0.width && ($0.width - mode.width) <= 32
        })
    }
}
