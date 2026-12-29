import SwiftUI

private enum DisplaySubTab: String, CaseIterable, Identifiable {
    case overview = "overview"
    case hidpi = "hidpi"
    var id: String { rawValue }
    var localizedTitle: String {
        switch self {
        case .overview: return L("tab.overview")
        case .hidpi: return L("tab.hidpi")
        }
    }
}

struct ResolutionTabView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: AppSettings
    @ObservedObject private var l10n = LocalizationManager.shared
    let display: DisplayInfo

    @State private var subTab: DisplaySubTab = .overview
    @State private var selectedRefreshHz: Int = -1
    @State private var selectedAspectRatio: String = "全部"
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
    @State private var hoveredSwitchModeID: String? = nil
    @State private var showAllResolutionRows: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    private var recommendations: [HiDPIRecommendation] {
        HiDPIRecommendationEngine.recommend(for: display)
    }

    private var availableRefreshRates: [Int] {
        let rates = Set(display.availableModes.map { $0.roundedRefreshRate }).filter { $0 > 0 }
        return rates.sorted(by: >)
    }

    private var availableAspectRatios: [String] {
        let filterOnlyHiDPI = settings.isOnlyHiDPI(for: display)
        let currentVRR = display.currentMode?.isVRR ?? false
        let targetHz = effectiveRefreshHz
        var counts: [String: Int] = [:]
        for mode in display.availableModes {
            if filterOnlyHiDPI && !mode.isHiDPI { continue }
            if targetHz > 0 && mode.roundedRefreshRate != targetHz { continue }
            if targetHz > 0 && mode.isVRR != currentVRR { continue }
            let label = mode.aspectRatioText
            if !label.isEmpty {
                counts[label, default: 0] += 1
            }
        }
        let nativeLabel = DisplayModeItem(
            id: "native", ioModeID: 0,
            width: display.nativePixelWidth, height: display.nativePixelHeight,
            pixelWidth: display.nativePixelWidth, pixelHeight: display.nativePixelHeight,
            refreshRate: 0, isHiDPI: false, isVRR: false, isCurrent: false, ioFlags: 0, cgMode: nil
        ).aspectRatioText
        return counts.keys.sorted { lhs, rhs in
            if lhs == nativeLabel { return true }
            if rhs == nativeLabel { return false }
            let lc = counts[lhs] ?? 0
            let rc = counts[rhs] ?? 0
            if lc != rc { return lc > rc }
            return lhs < rhs
        }
    }

    private var effectiveRefreshHz: Int {
        if selectedRefreshHz == -1 {
            return display.currentMode?.roundedRefreshRate ?? 0
        }
        return selectedRefreshHz
    }

    private var customHiDPIKeys: Set<String> {
        HiDPIOverrideManager.userCustomHiDPIKeys(for: display, summary: appState.overrideSummary(for: display.id))
    }

    private var filteredModes: [DisplayModeItem] {
        var priorityMap: [String: Int] = [:]
        for rec in recommendations {
            priorityMap["\(rec.width)x\(rec.height)_hidpi"] = rec.priority
            if let matched = HiDPIRecommendationEngine.bestMatchingMode(for: rec, in: display) {
                priorityMap[matched.resolutionKey] = rec.priority
            }
        }
        let userCustomKeys = customHiDPIKeys
        let currentVRR = display.currentMode?.isVRR ?? false
        let targetHz = effectiveRefreshHz
        let filterOnlyHiDPI = settings.isOnlyHiDPI(for: display)

        let matched = display.availableModes.filter { mode in
            if filterOnlyHiDPI && !mode.isHiDPI { return false }
            if targetHz > 0 && mode.roundedRefreshRate != targetHz { return false }
            if targetHz > 0 && mode.isVRR != currentVRR { return false }
            if selectedAspectRatio != "全部" && mode.aspectRatioText != selectedAspectRatio { return false }
            if !searchText.isEmpty && !mode.matchesSearchQuery(searchText) {
                return false
            }
            return true
        }

        return matched.sorted { lhs, rhs in
            let lPri = priorityMap[lhs.resolutionKey] ?? Int.max
            let rPri = priorityMap[rhs.resolutionKey] ?? Int.max
            if lPri != rPri { return lPri < rPri }
            let lCustom = userCustomKeys.contains(lhs.resolutionKey)
            let rCustom = userCustomKeys.contains(rhs.resolutionKey)
            if lCustom != rCustom { return lCustom }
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
                NanoSegmentedControl(
                    options: DisplaySubTab.allCases,
                    selection: $subTab,
                    title: { $0.localizedTitle },
                    height: 28,
                    fontSize: 12.5
                )
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 4)

            if subTab == .hidpi {
                HiDPITabView(appState: appState, display: display)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        heroDisplayCard
                        controlsCard
                        recommendedSwitchSection
                        menuBarQuickManagerCard
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                }
                .clipped()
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
            showAllResolutionRows = false
            selectedAspectRatio = "全部"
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
        let diagText = display.diagonalInches.map { l10n.localized("display.inches_fmt", $0) } ?? ""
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
                        TextField(l10n.localized("display.nickname.placeholder"), text: $draftNickname)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 190)
                            .onSubmit { saveNickname() }

                        NanoActionButton(l10n.localized("common.save"), role: .primary, height: 28) {
                            saveNickname()
                        }

                        NanoActionButton(l10n.localized("common.cancel"), role: .secondary, height: 28) {
                            isEditingName = false
                            draftNickname = displayTitle
                        }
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
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(l10n.localized("display.nickname.help"))

                        if displayTitle != display.name {
                            Text("(\(display.name))")
                                .font(.callout)
                                .foregroundStyle(.tertiary)
                        }

                        if ddc.isHDRActive {
                            Text("HDR")
                                .font(.system(size: 11, weight: .bold))
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.18), in: Capsule())
                                .foregroundStyle(.orange)
                        } else {
                            Text("SDR")
                                .font(.system(size: 11, weight: .semibold))
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.08), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let cur = display.currentMode {
                    let role = display.isMain ? l10n.localized("display.main_label") : l10n.localized("display.secondary_label")
                    let nativeDesc = l10n.localized("display.native_fmt", nativeText)
                    Text("\(role) · \(cur.resolutionLabel) · \(cur.refreshLabel)\(diagText.isEmpty ? "" : " · \(diagText)") · \(nativeDesc)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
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
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(14)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func saveNickname() {
        settings.setCustomDisplayName(draftNickname, for: display)
        isEditingName = false
        appState.showBanner("已更新显示器名称为「\(settings.displayTitle(for: display))」", isError: false)
    }

    // MARK: - Display-Specific Controls Card (Brightness, SDR Contrast, Input Source)

    @ViewBuilder
    private var controlsCard: some View {
        let ddc = appState.ddcState(for: display.id)
        let hasBrightness = ddc.brightness.supported
        let hasContrast = !ddc.contrastLockedByHDR && ddc.contrast.supported
        let hasInputSource = ddc.inputSourceSupported

        VStack(alignment: .leading, spacing: 14) {
            if hasBrightness {
                ControlCenterSlider(
                    icon: ddc.brightness.current <= 0 ? "sun.min" : "sun.max.fill",
                    title: ddc.isHDRActive ? l10n.localized("display.brightness_hdr") : l10n.localized("display.brightness"),
                    value: ddc.brightness.current,
                    range: 0...max(ddc.brightness.maximum, 100),
                    barHeight: 24,
                    titleFontSize: 12,
                    onIconTap: {
                        appState.toggleBrightnessBlackout(for: display)
                    }
                ) { val in
                    appState.setBrightness(for: display, value: val)
                }
            } else if ddc.isLoading {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(l10n.localized("display.detecting_ddc"))
                        .font(.body)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "sun.max")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(Color.primary.opacity(0.06), in: Circle())

                    VStack(alignment: .leading, spacing: 2) {
                        Text(l10n.localized("display.brightness_unavailable_fmt", display.brightnessUnavailableShortReason))
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary.opacity(0.88))
                        Text(display.brightnessUnavailableDetailReason)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    if !display.isLikelyVirtualDisplay {
                        NanoActionButton(l10n.localized("display.redetect"), role: .secondary, height: 28) {
                            appState.refreshDDC(for: display)
                        }
                    }
                }
            }

            if hasContrast {
                ControlCenterSlider(
                    icon: "circle.lefthalf.filled",
                    title: l10n.localized("display.contrast"),
                    value: ddc.contrast.current,
                    range: 0...max(ddc.contrast.maximum, 100),
                    barHeight: 26,
                    titleFontSize: 12.5
                ) { val in
                    appState.setContrast(for: display, value: val)
                }
            }

            if hasInputSource {
                let inputSources = ddc.effectiveInputSources(fallback: settings.customInputSources)
                HStack(spacing: 8) {
                    Text(l10n.localized("display.input_source"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer()
                    ForEach(inputSources) { source in
                        let isActive = ddc.currentInputSource == source.code
                        Button {
                            appState.setInputSource(for: display, code: source.code)
                        } label: {
                            Text(source.name.replacingOccurrences(of: "DisplayPort ", with: "DP "))
                                .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5.5)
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
            let anyUnlocked = recommendations.contains { HiDPIRecommendationEngine.bestMatchingMode(for: $0, in: display) != nil }
            let allUnlocked = recommendations.allSatisfy { HiDPIRecommendationEngine.bestMatchingMode(for: $0, in: display) != nil }

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text(anyUnlocked ? l10n.localized("rec.title.ready") : l10n.localized("rec.title.locked"))
                        .font(.headline)

                    Spacer()

                    if !allUnlocked {
                        NanoActionButton(l10n.localized("rec.go_unlock"), systemImage: "sparkles", role: .secondary, height: 25) {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                subTab = .hidpi
                            }
                        }
                    }
                }

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(recommendations) { rec in
                        let matchedMode = HiDPIRecommendationEngine.bestMatchingMode(for: rec, in: display)
                        let isCurrent = matchedMode?.isCurrent == true
                        let isBest = rec.tag == .optimal
                        let isHovered = hoveredRecID == rec.id
                        let isLocked = (matchedMode == nil)
                        let displayResLabel = matchedMode?.resolutionLabel ?? rec.resolutionLabel

                        Button {
                            if let mode = matchedMode, !isCurrent {
                                appState.switchMode(display: display, to: mode)
                            } else if isLocked {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    subTab = .hidpi
                                }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(rec.tag.localizedTitle)
                                        .font(.system(size: 11, weight: .semibold))
                                        .fixedSize(horizontal: true, vertical: false)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2.5)
                                        .background(
                                            (isBest ? Color.green : Color.accentColor).opacity(isLocked ? 0.10 : 0.15),
                                            in: Capsule()
                                        )
                                        .foregroundStyle((isBest ? Color.green : Color.accentColor).opacity(isLocked ? 0.72 : 1.0))

                                    Spacer()

                                    if isCurrent {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 14))
                                            .foregroundStyle(Color.accentColor)
                                    } else if let mode = matchedMode {
                                        Text(mode.refreshLabel)
                                            .font(.system(size: 11.5).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: true, vertical: false)
                                    } else {
                                        Text(l10n.localized("rec.locked_badge"))
                                            .font(.system(size: 11, weight: .medium))
                                            .fixedSize(horizontal: true, vertical: false)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(Color.primary.opacity(0.06), in: Capsule())
                                            .foregroundStyle(.secondary)
                                    }
                                }

                                Text(displayResLabel)
                                    .font(.title3.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(isLocked ? .secondary : .primary)

                                Text(friendlyReason(rec.tag))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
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
        case .optimal: return l10n.localized("rec.reason.optimal")
        case .pixelPerfect: return l10n.localized("rec.reason.pixel_perfect")
        case .comfortable: return l10n.localized("rec.reason.comfortable")
        case .spacious: return l10n.localized("rec.reason.spacious")
        case .moreSpace: return l10n.localized("rec.reason.more_space")
        case .nativeSpace: return l10n.localized("rec.reason.native_space")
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
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(l10n.localized("quick.title"))
                            .font(.headline)
                        Text(l10n.localized("quick.selected_fmt", pinnedCount, AppSettings.maxQuickResolutions))
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(
                                (atQuickLimit ? Color.orange : Color.accentColor).opacity(0.12),
                                in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                            )
                            .foregroundStyle(atQuickLimit ? .orange : Color.accentColor)
                    }
                    Text(l10n.localized("quick.subtitle_fmt", AppSettings.maxQuickResolutions))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                if isCustom {
                    NanoActionButton(l10n.localized("quick.restore_smart"), role: .secondary, height: 25) {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                            settings.setUseCustomQuickResolutions(false, for: display)
                            quickLimitHintVisible = false
                        }
                        appState.showBanner(l10n.localized("quick.restored_banner"), isError: false)
                    }
                } else {
                    Text(l10n.localized("quick.smart_badge"))
                        .font(.system(size: 12, weight: .medium))
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .foregroundStyle(.secondary)
                }
            }

            if quickLimitHintVisible {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                    Text(l10n.localized("quick.limit_hint_fmt", AppSettings.maxQuickResolutions))
                        .font(.callout.weight(.medium))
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

            resolutionFilterBar

            let isSearching = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let isRatioFiltered = selectedAspectRatio != "全部" && availableAspectRatios.contains(selectedAspectRatio)
            let allFiltered = filteredModes
            let userCustomKeys = customHiDPIKeys
            let curated = curatedResolutionModes(
                from: allFiltered,
                activeChips: activeChips,
                userCustomKeys: userCustomKeys
            )
            let hiddenCount = max(0, allFiltered.count - curated.count)
            let shouldFold = !isSearching && !isRatioFiltered && hiddenCount > 3 && allFiltered.count > 15
            let visibleModes = (shouldFold && !showAllResolutionRows) ? curated : allFiltered

            if visibleModes.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.tertiary)
                    Text(l10n.localized("res.empty_title"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if isSearching || isRatioFiltered || effectiveRefreshHz > 0 {
                        NanoActionButton(l10n.localized("res.empty_reset"), role: .secondary, height: 24) {
                            searchText = ""
                            selectedAspectRatio = "全部"
                            selectedRefreshHz = 0
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            } else {
                LazyVStack(spacing: 5) {
                    ForEach(visibleModes) { mode in
                        resolutionListRow(
                            mode: mode,
                            inMenuBar: activeChips.contains(where: { $0.resolutionKey == mode.resolutionKey }),
                            isUserCustom: userCustomKeys.contains(mode.resolutionKey)
                        )
                    }
                }
            }

            if shouldFold {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showAllResolutionRows.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(showAllResolutionRows
                             ? l10n.localized("res.fold_collapse_fmt", hiddenCount)
                             : l10n.localized("res.fold_expand_fmt", hiddenCount))
                            .font(.system(size: 12.5, weight: .medium))
                            .fixedSize(horizontal: true, vertical: false)
                        Image(systemName: showAllResolutionRows ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(Color.accentColor)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var resolutionFilterBar: some View {
        HStack(spacing: 9) {
            HStack(spacing: 7) {
                Text(l10n.localized("filter.only_hidpi"))
                    .font(.system(size: 13))
                    .fixedSize(horizontal: true, vertical: false)
                Toggle("", isOn: Binding(
                    get: { settings.isOnlyHiDPI(for: display) },
                    set: { settings.setOnlyHiDPI($0, for: display) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            if availableAspectRatios.count > 1 {
                let activeRatio = availableAspectRatios.contains(selectedAspectRatio) ? selectedAspectRatio : "全部"
                let ratioOptions: [NativeMenuOption] = [
                    NativeMenuOption(id: "全部", title: l10n.localized("filter.ratio_all_menu"), isSelected: activeRatio == "全部")
                ] + availableAspectRatios.enumerated().map { idx, ratio in
                    NativeMenuOption(id: ratio, title: ratio, isSelected: activeRatio == ratio, isDividerBefore: idx == 0)
                }

                NativeCapsuleMenu(
                    prefix: l10n.localized("filter.ratio_prefix"),
                    value: activeRatio == "全部" ? l10n.localized("filter.ratio_all") : activeRatio,
                    chevronName: "chevron.up.chevron.down",
                    height: 25,
                    cornerRadius: 7,
                    isCapsule: false,
                    isHighlighted: activeRatio != "全部",
                    fontSize: 12,
                    options: ratioOptions
                ) { selectedID in
                    selectedAspectRatio = selectedID
                }
            }

            let refreshOptions: [NativeMenuOption] = [
                NativeMenuOption(id: "0", title: l10n.localized("filter.refresh_all_menu"), isSelected: effectiveRefreshHz == 0)
            ] + availableRefreshRates.enumerated().map { idx, hz in
                NativeMenuOption(id: "\(hz)", title: "\(hz) Hz", isSelected: effectiveRefreshHz == hz, isDividerBefore: idx == 0)
            }

            NativeCapsuleMenu(
                prefix: l10n.localized("filter.refresh_prefix"),
                value: effectiveRefreshHz == 0 ? l10n.localized("filter.refresh_all") : "\(effectiveRefreshHz) Hz",
                chevronName: "chevron.up.chevron.down",
                height: 25,
                cornerRadius: 7,
                isCapsule: false,
                isHighlighted: false,
                fontSize: 12,
                options: refreshOptions
            ) { selectedID in
                if let hz = Int(selectedID) {
                    selectedRefreshHz = hz
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                TextField(l10n.localized("filter.search_placeholder"), text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .frame(minWidth: 132, idealWidth: 152, maxWidth: 174)
            .frame(height: 25)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.06) : Color.white.opacity(0.75))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.11), lineWidth: 0.75)
            )
        }
    }

    @ViewBuilder
    private func resolutionListRow(mode: DisplayModeItem, inMenuBar: Bool, isUserCustom: Bool) -> some View {
        let isSwitchHovered = hoveredSwitchModeID == mode.id
        let switchFill: Color = isSwitchHovered
            ? Color.accentColor.opacity(0.14)
            : (colorScheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.92))
        let switchBorder: Color = isSwitchHovered ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.12)

        HStack(spacing: 7) {
            Text(mode.resolutionLabel)
                .font(.system(size: 13, weight: mode.isCurrent ? .semibold : .medium).monospacedDigit())
                .fixedSize(horizontal: true, vertical: false)

            if mode.isHiDPI {
                Text("HiDPI")
                    .font(.system(size: 10.5, weight: .semibold))
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.accentColor)
            }

            if !mode.aspectRatioText.isEmpty {
                Text(mode.aspectRatioText)
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.primary.opacity(0.065), in: Capsule())
                    .foregroundStyle(.secondary)
            }

            if isUserCustom {
                Text(l10n.localized("res.custom_badge"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.purple.opacity(0.14), in: Capsule())
                    .foregroundStyle(.purple)
            }

            Spacer()

            Text(mode.refreshLabel)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)

            if mode.isCurrent && inMenuBar {
                HStack(spacing: 3.5) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10))
                    Text(l10n.localized("res.pinned_locked"))
                        .font(.system(size: 11.5, weight: .medium))
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 8.5)
                .frame(height: 24)
                .background(
                    Color.accentColor.opacity(0.11),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .foregroundStyle(Color.accentColor.opacity(0.88))
            } else {
                Button {
                    toggleModeInMenuBar(mode)
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: inMenuBar ? "checkmark" : "plus")
                            .font(.system(size: 10, weight: .semibold))
                        Text(inMenuBar ? l10n.localized("res.in_menubar") : l10n.localized("res.add_to_menubar"))
                            .font(.system(size: 11.5, weight: .medium))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 8.5)
                    .frame(height: 24)
                    .background(
                        inMenuBar ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .foregroundStyle(inMenuBar ? Color.accentColor : .secondary)
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            if mode.isCurrent {
                HStack(spacing: 3.5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11.5))
                    Text(l10n.localized("res.current"))
                        .fixedSize(horizontal: true, vertical: false)
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(minWidth: 56)
                .frame(height: 24)
            } else {
                Button {
                    appState.switchMode(display: display, to: mode)
                } label: {
                    Text(l10n.localized("res.switch"))
                        .font(.system(size: 11.5, weight: .medium))
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(minWidth: 56)
                        .frame(height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(switchFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(switchBorder, lineWidth: 0.75)
                        )
                        .foregroundStyle(isSwitchHovered ? Color.accentColor : .primary)
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredSwitchModeID = hovering ? mode.id : (hoveredSwitchModeID == mode.id ? nil : hoveredSwitchModeID)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5.5)
        .background(
            mode.isCurrent ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.03),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
    }

    /// Selects the curated default resolution list when not searching:
    /// Recommended 4 + ALL hand-added user custom HiDPI entries + pinned/current modes +
    /// clean standard visual ladder tiers (hiding dense 16px smooth-scaling intermediate steps behind an expand toggle).
    private func curatedResolutionModes(
        from modes: [DisplayModeItem],
        activeChips: [DisplayModeItem],
        userCustomKeys: Set<String>
    ) -> [DisplayModeItem] {
        var keepKeys = Set<String>(activeChips.map(\.resolutionKey))
        keepKeys.formUnion(userCustomKeys)
        for rec in recommendations {
            keepKeys.insert("\(rec.width)x\(rec.height)_hidpi")
            if let matched = HiDPIRecommendationEngine.bestMatchingMode(for: rec, in: display) {
                keepKeys.insert(matched.resolutionKey)
            }
        }
        let standardLadder = HiDPIRecommendationEngine.standardScalingPresets(for: display)

        return modes.filter { mode in
            if mode.isCurrent || keepKeys.contains(mode.resolutionKey) {
                return true
            }
            if mode.width == display.nativePixelWidth && mode.height == display.nativePixelHeight {
                return true
            }
            return standardLadder.contains { preset in
                preset.width == mode.width && abs(preset.height - mode.height) <= 1
            }
        }
    }

    private let quickRowHeight: CGFloat = 34
    private let quickRowSpacing: CGFloat = 4

    @ViewBuilder
    private func quickOrderRow(for chipMode: DisplayModeItem, index: Int, activeChips: [DisplayModeItem]) -> some View {
        let key = chipMode.resolutionKey
        let isLockedCurrent = chipMode.isCurrent
        let isDragging = (draggingQuickKey == key)
        let isRemoveHovered = (hoveredRemoveKey == key)
        let isDragHovered = (hoveredDragKey == key)
        let rec = HiDPIRecommendationEngine.matchingRecommendation(for: chipMode, in: display, recommendations: recommendations)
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
                        .frame(width: 7, height: 7)
                } else {
                    Text("\(index + 1)")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(width: 18, alignment: .center)

            Text(chipMode.resolutionLabel)
                .font(.system(size: 13.5, weight: isLockedCurrent ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(isLockedCurrent ? Color.primary : Color.primary.opacity(0.9))
                .fixedSize(horizontal: true, vertical: false)

            if chipMode.isHiDPI {
                Text("HiDPI")
                    .font(.system(size: 11, weight: .semibold))
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .foregroundStyle(Color.accentColor)
            }

            if let rec {
                Text(rec.tag.localizedTitle)
                    .font(.system(size: 11, weight: .medium))
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(
                        (rec.tag == .optimal ? Color.green : Color.accentColor).opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )
                    .foregroundStyle(rec.tag == .optimal ? Color.green : Color.accentColor)
            }

            if isLockedCurrent {
                Text(l10n.localized("quick.in_use"))
                    .font(.system(size: 11, weight: .medium))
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
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isRemoveHovered ? Color.red : Color.secondary)
                        .frame(width: 26, height: 26)
                        .background(
                            isRemoveHovered ? Color.red.opacity(0.10) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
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
                    .font(.system(size: 11))
                    .foregroundStyle(Color.secondary.opacity(0.55))
                    .frame(width: 26, height: 26)
                    .help("当前正在使用的分辨率固定保留，但仍可拖动排序")
            }

            // Right-side three-bar drag handle (≡)
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 13.5, weight: .medium))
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
