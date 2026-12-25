import SwiftUI

private enum DisplaySubTab: String, CaseIterable, Identifiable {
    case overview = "画面与分辨率"
    case hidpi = "HiDPI 缩放解锁"
    var id: String { rawValue }
}

struct ResolutionTabView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: AppSettings
    let display: DisplayInfo

    @State private var subTab: DisplaySubTab = .overview
    @State private var onlyHiDPI: Bool = true
    @State private var selectedRefreshHz: Int = -1
    @State private var searchText: String = ""
    @State private var hoveredRecID: String? = nil
    @State private var isEditingName: Bool = false
    @State private var draftNickname: String = ""
    @State private var quickLimitHintVisible: Bool = false
    @State private var draggingQuickKey: String? = nil
    @State private var dragQuickOffsetY: CGFloat = 0
    @State private var lastDragQuickY: CGFloat = 0
    @State private var hoveredRemoveKey: String? = nil
    @State private var hoveredDragKey: String? = nil
    @Environment(\.colorScheme) private var colorScheme

    private var recommendations: [HiDPIRecommendation] {
        HiDPIRecommendationEngine.recommend(for: display)
    }

    private var availableRefreshRates: [Int] {
        let rates = Set(display.availableModes.map { $0.roundedRefreshRate }).filter { $0 > 0 }
        return rates.sorted(by: >)
    }

    private var effectiveRefreshHz: Int {
        if selectedRefreshHz == -1 {
            return display.currentMode?.roundedRefreshRate ?? 0
        }
        return selectedRefreshHz
    }

    private var filteredModes: [DisplayModeItem] {
        let priorityMap = Dictionary(
            uniqueKeysWithValues: recommendations.map { ("\($0.width)x\($0.height)_hidpi", $0.priority) }
        )
        let currentVRR = display.currentMode?.isVRR ?? false
        let targetHz = effectiveRefreshHz

        let matched = display.availableModes.filter { mode in
            if onlyHiDPI && !mode.isHiDPI { return false }
            if targetHz > 0 && mode.roundedRefreshRate != targetHz { return false }
            if targetHz > 0 && mode.isVRR != currentVRR { return false }
            if !searchText.isEmpty {
                let q = searchText.lowercased().trimmingCharacters(in: .whitespaces)
                let match = "\(mode.width)x\(mode.height)".contains(q)
                    || "\(mode.width)".contains(q)
                    || "\(mode.height)".contains(q)
                    || "\(mode.roundedRefreshRate)".contains(q)
                if !match { return false }
            }
            return true
        }

        return matched.sorted { lhs, rhs in
            let lPri = priorityMap[lhs.resolutionKey] ?? Int.max
            let rPri = priorityMap[rhs.resolutionKey] ?? Int.max
            if lPri != rPri { return lPri < rPri }
            if lhs.width != rhs.width { return lhs.width > rhs.width }
            if lhs.height != rhs.height { return lhs.height > rhs.height }
            if lhs.isHiDPI != rhs.isHiDPI { return lhs.isHiDPI }
            return lhs.refreshRate > rhs.refreshRate
        }
    }

    /// Exact unique resolutions currently shown inside the Menu Bar quick list for this display.
    private var activeMenuBarModes: [DisplayModeItem] {
        let preferredHz = display.currentMode?.roundedRefreshRate
        let preferredVRR = display.currentMode?.isVRR ?? false

        var byKey: [String: DisplayModeItem] = [:]
        for mode in display.availableModes {
            let key = mode.resolutionKey
            if let existing = byKey[key] {
                if mode.isCurrent {
                    byKey[key] = mode
                } else if !existing.isCurrent {
                    let mVrr = (mode.isVRR == preferredVRR)
                    let eVrr = (existing.isVRR == preferredVRR)
                    if mVrr && !eVrr {
                        byKey[key] = mode
                    } else if mVrr == eVrr {
                        let mHz = (preferredHz != nil && mode.roundedRefreshRate == preferredHz)
                        let eHz = (preferredHz != nil && existing.roundedRefreshRate == preferredHz)
                        if mHz && !eHz { byKey[key] = mode }
                    }
                }
            } else {
                byKey[key] = mode
            }
        }

        let keys = settings.effectiveQuickResolutionKeys(for: display)
        return keys.compactMap { byKey[$0] }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $subTab) {
                    ForEach(DisplaySubTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 260)
                Spacer()
            }
            .padding(.horizontal, 22)
            .padding(.top, 14)
            .padding(.bottom, 6)

            if subTab == .hidpi {
                HiDPITabView(appState: appState, display: display)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        heroDisplayCard
                        controlsCard
                        recommendedSwitchSection
                        menuBarQuickManagerCard
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                }
            }
        }
        .onAppear {
            draftNickname = settings.displayTitle(for: display)
            if selectedRefreshHz == -1, let curHz = display.currentMode?.roundedRefreshRate, curHz > 0 {
                selectedRefreshHz = curHz
            }
        }
        .onChange(of: display.id) { _, _ in
            isEditingName = false
            draftNickname = settings.displayTitle(for: display)
            if let curHz = display.currentMode?.roundedRefreshRate, curHz > 0 {
                selectedRefreshHz = curHz
            } else {
                selectedRefreshHz = 0
            }
        }
    }

    // MARK: - Visual Display Hero Card with Editable Nickname & HDR Toggle

    private var heroDisplayCard: some View {
        let ddc = appState.ddcState(for: display.id)
        let diagText = display.diagonalInches.map { String(format: "%.1f 英寸", $0) } ?? ""
        let nativeText = "\(String(display.nativePixelWidth))×\(String(display.nativePixelHeight))"
        let displayTitle = settings.displayTitle(for: display)

        return HStack(spacing: 16) {
            VStack(spacing: 3) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: ddc.isHDRActive
                                    ? [Color.blue.opacity(0.85), Color.purple.opacity(0.75), Color.orange.opacity(0.65)]
                                    : [Color.accentColor.opacity(0.82), Color.cyan.opacity(0.65)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.22), lineWidth: 2)
                        )
                        .frame(width: 82, height: 50)

                    if let cur = display.currentMode {
                        Text("\(cur.roundedRefreshRate)Hz")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .shadow(radius: 2)
                    }
                }
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.secondary.opacity(0.45))
                    .frame(width: 14, height: 5)
                Capsule()
                    .fill(Color.secondary.opacity(0.5))
                    .frame(width: 32, height: 3)
            }

            VStack(alignment: .leading, spacing: 5) {
                if isEditingName {
                    HStack(spacing: 6) {
                        TextField("输入屏幕名称（如 主屏 / 副屏）", text: $draftNickname)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 190)
                            .onSubmit { saveNickname() }

                        Button {
                            saveNickname()
                        } label: {
                            Text("保存").fixedSize(horizontal: true, vertical: false)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button {
                            isEditingName = false
                            draftNickname = displayTitle
                        } label: {
                            Text("取消").fixedSize(horizontal: true, vertical: false)
                        }
                        .controlSize(.small)
                    }
                } else {
                    HStack(spacing: 7) {
                        Text(displayTitle)
                            .font(.title2.weight(.semibold))

                        Button {
                            draftNickname = displayTitle
                            isEditingName = true
                        } label: {
                            Image(systemName: "pencil")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("自定义此显示器名称")

                        if displayTitle != display.name {
                            Text("(\(display.name))")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }

                        if ddc.isHDRActive {
                            Text("HDR")
                                .font(.caption2.weight(.bold))
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.18), in: Capsule())
                                .foregroundStyle(.orange)
                        }
                    }
                }

                if let cur = display.currentMode {
                    Text("\(display.isMain ? "主显示器 · " : "副显示器 · ")当前 \(cur.resolutionLabel) · \(cur.refreshLabel)\(diagText.isEmpty ? "" : " · \(diagText)")（原生 \(nativeText)）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if ddc.supportsHDR {
                Toggle("HDR", isOn: Binding(
                    get: { ddc.isHDRActive },
                    set: { newVal in
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                            appState.setHDREnabled(for: display, enabled: newVal)
                        }
                    }
                ))
                .toggleStyle(.switch)
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(16)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func saveNickname() {
        settings.setCustomDisplayName(draftNickname, for: display)
        isEditingName = false
        appState.showBanner("已更新显示器名称为「\(settings.displayTitle(for: display))」", isError: false)
    }

    // MARK: - Display-Specific Controls Card (Brightness, SDR Contrast, Input Source)

    private var controlsCard: some View {
        let ddc = appState.ddcState(for: display.id)

        return VStack(alignment: .leading, spacing: 14) {
            if ddc.brightness.supported {
                ControlCenterSlider(
                    icon: "sun.max.fill",
                    title: ddc.isHDRActive ? "屏幕亮度 · HDR" : "屏幕亮度",
                    value: ddc.brightness.current,
                    range: 0...max(ddc.brightness.maximum, 100),
                    barHeight: 26
                ) { val in
                    appState.setBrightness(for: display, value: val)
                }
            }

            if !ddc.contrastLockedByHDR && ddc.contrast.supported {
                ControlCenterSlider(
                    icon: "circle.lefthalf.filled",
                    title: "对比度",
                    value: ddc.contrast.current,
                    range: 0...max(ddc.contrast.maximum, 100),
                    barHeight: 26
                ) { val in
                    appState.setContrast(for: display, value: val)
                }
            }

            if ddc.inputSourceSupported {
                HStack(spacing: 8) {
                    Text("信号输入源")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer()
                    ForEach(settings.customInputSources) { source in
                        let isActive = ddc.currentInputSource == source.code
                        Button {
                            appState.setInputSource(for: display, code: source.code)
                        } label: {
                            Text(source.name.replacingOccurrences(of: "DisplayPort ", with: "DP "))
                                .font(.caption.weight(isActive ? .semibold : .regular))
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    isActive ? Color.accentColor : Color.primary.opacity(0.06),
                                    in: Capsule()
                                )
                                .foregroundStyle(isActive ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(16)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - 1-Click Recommended Resolution Cards

    @ViewBuilder
    private var recommendedSwitchSection: some View {
        if !recommendations.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("推荐清晰度 · 点击立即切换")
                    .font(.headline)

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(recommendations) { rec in
                        let matchedMode = HiDPIRecommendationEngine.bestMatchingMode(for: rec, in: display)
                        let isCurrent = matchedMode?.isCurrent == true
                        let isBest = rec.tag == .optimal
                        let isHovered = hoveredRecID == rec.id
                        let displayResLabel = matchedMode?.resolutionLabel ?? rec.resolutionLabel

                        Button {
                            if let mode = matchedMode, !isCurrent {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    appState.switchMode(display: display, to: mode)
                                }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(rec.tag.rawValue)
                                        .font(.caption2.weight(.semibold))
                                        .fixedSize(horizontal: true, vertical: false)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(
                                            (isBest ? Color.green : Color.accentColor).opacity(0.15),
                                            in: Capsule()
                                        )
                                        .foregroundStyle(isBest ? Color.green : Color.accentColor)

                                    Spacer()

                                    if isCurrent {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 13))
                                            .foregroundStyle(Color.accentColor)
                                    } else if let mode = matchedMode {
                                        Text(mode.refreshLabel)
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: true, vertical: false)
                                    }
                                }

                                Text(displayResLabel)
                                    .font(.title3.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.primary)

                                Text(friendlyReason(rec.tag))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .padding(13)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(
                                        isCurrent
                                            ? Color.accentColor.opacity(0.11)
                                            : (isHovered ? Color.primary.opacity(0.07) : cardBg)
                                    )
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(
                                        isCurrent
                                            ? Color.accentColor.opacity(0.55)
                                            : (isHovered ? Color.accentColor.opacity(0.30) : Color.primary.opacity(0.06)),
                                        lineWidth: isCurrent ? 1.5 : 0.75
                                    )
                            )
                            .scaleEffect(isHovered && !isCurrent ? 1.01 : 1.0)
                            .animation(.spring(response: 0.22, dampingFraction: 0.82), value: isHovered)
                            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(matchedMode == nil)
                        .onHover { hovering in
                            hoveredRecID = hovering ? rec.id : (hoveredRecID == rec.id ? nil : hoveredRecID)
                        }
                    }
                }
            }
        }
    }

    private func friendlyReason(_ tag: HiDPIRecommendationTag) -> String {
        switch tag {
        case .optimal: return "文字锐利与视野空间的黄金平衡"
        case .pixelPerfect: return "整数点对点渲染，字体极致锐利"
        case .comfortable: return "字号更大更清晰，长时间看更省眼"
        case .spacious: return "视野更宽敞，适合多窗口办公"
        case .nativeSpace: return "最大化工作面积，保留超清文字"
        }
    }

    // MARK: - Direct Visual Menu Bar Quick List + All Resolutions Table

    private var menuBarQuickManagerCard: some View {
        let isCustom = settings.isUsingCustomQuickResolutions(for: display)
        let activeChips = activeMenuBarModes
        let pinnedCount = activeChips.count
        let atQuickLimit = pinnedCount >= AppSettings.maxQuickResolutions

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text("菜单栏快捷选项与全部分辨率")
                            .font(.headline)
                        Text("已选 \(pinnedCount)/\(AppSettings.maxQuickResolutions)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                (atQuickLimit ? Color.orange : Color.accentColor).opacity(0.12),
                                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                            )
                            .foregroundStyle(atQuickLimit ? .orange : Color.accentColor)
                    }
                    Text("拖动右侧 ≡ 可调整菜单栏上下顺序（最多 \(AppSettings.maxQuickResolutions) 项）；当前分辨率固定保留，其余可点 × 移除")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                if isCustom {
                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                            settings.setUseCustomQuickResolutions(false, for: display)
                            quickLimitHintVisible = false
                        }
                        appState.showBanner("已恢复菜单栏智能推荐清晰度", isError: false)
                    } label: {
                        Text("恢复智能推荐")
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .controlSize(.small)
                } else {
                    Text("智能推荐")
                        .font(.caption.weight(.medium))
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .foregroundStyle(.secondary)
                }
            }

            if quickLimitHintVisible {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text("菜单栏快捷清晰度最多只能设置 \(AppSettings.maxQuickResolutions) 个，请先点上方标签的 × 取消一个，再添加新的选项。")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            // Vertical live preview of the Menu Bar quick list — drag right ≡ handle to reorder top-to-bottom
            VStack(spacing: 4) {
                ForEach(Array(activeChips.enumerated()), id: \.element.resolutionKey) { index, chipMode in
                    quickOrderRow(for: chipMode, index: index, activeChips: activeChips)
                }
            }
            .coordinateSpace(name: "quickOrderList")
            .padding(6)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.03) : Color.black.opacity(0.025))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.75)
            )

            Divider()

            HStack(spacing: 10) {
                Toggle("仅清晰模式 (HiDPI)", isOn: $onlyHiDPI)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)

                Picker("刷新率", selection: Binding(
                    get: { effectiveRefreshHz },
                    set: { selectedRefreshHz = $0 }
                )) {
                    Text("全部刷新率").tag(0)
                    ForEach(availableRefreshRates, id: \.self) { hz in
                        Text("\(hz) Hz").tag(hz)
                    }
                }
                .frame(width: 145)

                Spacer()

                TextField("搜索（如 2048）", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 160)
            }

            VStack(spacing: 4) {
                ForEach(filteredModes.prefix(60)) { mode in
                    let inMenuBar = activeChips.contains(where: { $0.resolutionKey == mode.resolutionKey })

                    HStack(spacing: 10) {
                        Text(mode.resolutionLabel)
                            .font(.subheadline.monospacedDigit())
                            .fontWeight(mode.isCurrent ? .semibold : .regular)
                            .fixedSize(horizontal: true, vertical: false)

                        if mode.isHiDPI {
                            Text("HiDPI")
                                .font(.caption2.weight(.semibold))
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        }

                        Spacer()

                        Text(mode.refreshLabel)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)

                        if mode.isCurrent {
                            HStack(spacing: 4) {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 9))
                                Text("固定在菜单栏")
                                    .font(.caption.weight(.medium))
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Color.accentColor.opacity(0.10),
                                in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                            )
                            .foregroundStyle(Color.accentColor.opacity(0.85))
                        } else {
                            Button {
                                toggleModeInMenuBar(mode)
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: inMenuBar ? "checkmark" : "plus")
                                        .font(.caption2.weight(.semibold))
                                    Text(inMenuBar ? "已在菜单栏" : "放进菜单栏")
                                        .font(.caption.weight(.medium))
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    inMenuBar ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.055),
                                    in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                )
                                .foregroundStyle(inMenuBar ? Color.accentColor : .secondary)
                            }
                            .buttonStyle(.plain)
                        }

                        if mode.isCurrent {
                            HStack(spacing: 3) {
                                Image(systemName: "checkmark.circle.fill")
                                Text("当前")
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .frame(minWidth: 56)
                        } else {
                            Button {
                                appState.switchMode(display: display, to: mode)
                            } label: {
                                Text("切换")
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .controlSize(.small)
                            .frame(minWidth: 56)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        mode.isCurrent ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.03),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                }
            }
        }
        .padding(16)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private let quickRowHeight: CGFloat = 36
    private let quickRowSpacing: CGFloat = 4

    @ViewBuilder
    private func quickOrderRow(for chipMode: DisplayModeItem, index: Int, activeChips: [DisplayModeItem]) -> some View {
        let key = chipMode.resolutionKey
        let isLockedCurrent = chipMode.isCurrent
        let isDragging = (draggingQuickKey == key)
        let isRemoveHovered = (hoveredRemoveKey == key)
        let isDragHovered = (hoveredDragKey == key)
        let rec = HiDPIRecommendationEngine.matchingRecommendation(for: chipMode, in: recommendations)
        let pitch = quickRowHeight + quickRowSpacing

        let rowBg: Color = isDragging
            ? (colorScheme == .dark ? Color(white: 0.22) : Color.white)
            : (isLockedCurrent
                ? Color.accentColor.opacity(colorScheme == .dark ? 0.14 : 0.07)
                : (colorScheme == .dark ? Color.white.opacity(0.055) : Color.white.opacity(0.92)))
        let borderCol: Color = isDragging
            ? Color.accentColor.opacity(0.55)
            : (isLockedCurrent ? Color.accentColor.opacity(0.32) : Color.primary.opacity(0.09))

        HStack(spacing: 10) {
            // Left: order number (or live blue dot for active resolution)
            ZStack {
                if isLockedCurrent {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6.5, height: 6.5)
                } else {
                    Text("\(index + 1)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(width: 16, alignment: .center)

            Text(chipMode.resolutionLabel)
                .font(.system(size: 12.5, weight: isLockedCurrent ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(isLockedCurrent ? Color.primary : Color.primary.opacity(0.9))
                .fixedSize(horizontal: true, vertical: false)

            if let rec {
                Text(rec.tag.rawValue)
                    .font(.system(size: 10, weight: .medium))
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        (rec.tag == .optimal ? Color.green : Color.accentColor).opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    )
                    .foregroundStyle(rec.tag == .optimal ? Color.green : Color.accentColor)
            }

            if isLockedCurrent {
                Text("当前使用中")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .fixedSize(horizontal: true, vertical: false)
            }

            Spacer(minLength: 8)

            // Delete button (neatly tucked to the left of the drag handle; hidden on locked active resolution)
            if !isLockedCurrent {
                Button {
                    removeChipFromMenuBar(chipMode)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isRemoveHovered ? Color.red : Color.secondary)
                        .frame(width: 24, height: 24)
                        .background(
                            isRemoveHovered ? Color.red.opacity(0.10) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("从菜单栏快捷列表中移除")
                .onHover { hovering in
                    hoveredRemoveKey = hovering ? key : (hoveredRemoveKey == key ? nil : hoveredRemoveKey)
                }
            } else {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.secondary.opacity(0.55))
                    .frame(width: 24, height: 24)
                    .help("当前正在使用的分辨率固定保留，但仍可拖动排序")
            }

            // Right-side three-bar drag handle (≡)
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(isDragging || isDragHovered ? Color.primary : Color.secondary.opacity(0.75))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
                .onHover { hovering in
                    hoveredDragKey = hovering ? key : (hoveredDragKey == key ? nil : hoveredDragKey)
                    if hovering {
                        NSCursor.openHand.set()
                    } else if draggingQuickKey == nil {
                        NSCursor.arrow.set()
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .named("quickOrderList"))
                        .onChanged { value in
                            if draggingQuickKey == nil {
                                draggingQuickKey = key
                                lastDragQuickY = value.location.y
                                dragQuickOffsetY = 0
                            }
                            let deltaY = value.location.y - lastDragQuickY
                            lastDragQuickY = value.location.y
                            dragQuickOffsetY += deltaY

                            var currentIdx = activeMenuBarModes.firstIndex(where: { $0.resolutionKey == key }) ?? index
                            let total = activeMenuBarModes.count

                            while dragQuickOffsetY > pitch * 0.55 && currentIdx < total - 1 {
                                withAnimation(.spring(response: 0.22, dampingFraction: 0.84)) {
                                    settings.moveQuickResolution(from: currentIdx, to: currentIdx + 1, for: display)
                                }
                                dragQuickOffsetY -= pitch
                                currentIdx += 1
                            }
                            while dragQuickOffsetY < -pitch * 0.55 && currentIdx > 0 {
                                withAnimation(.spring(response: 0.22, dampingFraction: 0.84)) {
                                    settings.moveQuickResolution(from: currentIdx, to: currentIdx - 1, for: display)
                                }
                                dragQuickOffsetY += pitch
                                currentIdx -= 1
                            }
                        }
                        .onEnded { _ in
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                                dragQuickOffsetY = 0
                                draggingQuickKey = nil
                            }
                        }
                )
                .help("按住上下拖动调整菜单栏显示顺序")
        }
        .padding(.horizontal, 10)
        .frame(height: quickRowHeight)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(rowBg))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(borderCol, lineWidth: isDragging ? 1.0 : 0.75))
        .shadow(color: isDragging ? Color.black.opacity(0.14) : Color.clear, radius: isDragging ? 8 : 0, y: isDragging ? 3 : 0)
        .scaleEffect(isDragging ? 1.012 : 1.0)
        .offset(y: isDragging ? dragQuickOffsetY : 0)
        .zIndex(isDragging ? 10 : 0)
        .animation(isDragging ? nil : .spring(response: 0.24, dampingFraction: 0.85), value: index)
    }

    private func toggleModeInMenuBar(_ mode: DisplayModeItem) {
        withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
            let result = settings.togglePinnedToMenuBar(mode, for: display)
            switch result {
            case .limitReached:
                quickLimitHintVisible = true
                appState.showBanner("菜单栏快捷清晰度最多选 \(AppSettings.maxQuickResolutions) 个，请先取消一个再选新的", isError: true)
            case .lockedCurrent:
                appState.showBanner("当前正在使用的分辨率会固定保留在菜单栏中", isError: false)
            case .added, .removed:
                quickLimitHintVisible = false
            }
        }
    }

    private func removeChipFromMenuBar(_ mode: DisplayModeItem) {
        withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
            let result = settings.togglePinnedToMenuBar(mode, for: display)
            if result == .lockedCurrent {
                appState.showBanner("当前正在使用的分辨率会固定保留在菜单栏中", isError: false)
            } else {
                quickLimitHintVisible = false
            }
        }
    }

    private var cardBg: Color {
        colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.04)
    }
}
