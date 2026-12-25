import SwiftUI
import AppKit

struct MenuBarPopoverView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: AppSettings
    @ObservedObject private var mediaKeys = MediaKeyController.shared
    let onOpenSettings: () -> Void

    @State private var showAllQuickResolutions: Bool = false
    @State private var isEditingQuickResolutions: Bool = false
    @State private var quickEditHintText: String? = nil
    @State private var quickLimitHintTask: DispatchWorkItem? = nil
    @State private var hoveredModeID: String? = nil
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if !mediaKeys.isAccessibilityGranted {
                permissionOnboardingBanner
            }

            headerSection

            if appState.displays.count > 1 {
                multiDisplaySwitcher
            }

            if appState.pendingRevertDisplayID != nil {
                revertBanner
            }

            if let display = appState.selectedDisplay {
                slidersCard(for: display)
                quickActionsRow(for: display)
                resolutionCard(for: display)
            } else {
                Text("未检测到显示器")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 20)
            }

            footerSection
        }
        .padding(11)
        .frame(width: 308)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(colorScheme == .dark ? 0.22 : 0.65), Color.primary.opacity(0.08)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
        )
        .fixedSize(horizontal: true, vertical: true)
    }

    // MARK: - Friendly 1-Step Permission Card

    private var permissionOnboardingBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "keyboard.badge.ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 7, style: .continuous))

            VStack(alignment: .leading, spacing: 1) {
                Text("开启键盘控制")
                    .font(.system(size: 11.5, weight: .semibold))
                    .fixedSize(horizontal: true, vertical: false)
                Text("用键盘直接调音量与亮度")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
            }

            Spacer(minLength: 4)

            Button {
                mediaKeys.openAccessibilitySettings()
            } label: {
                Text("去开启")
                    .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
        }
        .padding(8)
        .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Header (Display Name + Multi-Display Link Switch when 2+ Displays + Refresh)

    private var headerSection: some View {
        HStack(spacing: 8) {
            // Flat minimalist ND brand mark matching the app icon & menu bar icon 1:1
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.14) : Color(red: 0.082, green: 0.090, blue: 0.110))
                Canvas { context, size in
                    let fw = size.width * 0.72
                    let fh = fw * 0.66
                    let strokeW: CGFloat = 1.15
                    let fRect = CGRect(
                        x: (size.width - fw) / 2,
                        y: (size.height - fh) / 2 - 1.1,
                        width: fw,
                        height: fh
                    )
                    let bezel = Path(roundedRect: fRect, cornerRadius: 2.0)
                    context.stroke(bezel, with: .color(.white), lineWidth: strokeW)

                    let barW = size.width * 0.30
                    let barH: CGFloat = 1.15
                    let barRect = CGRect(x: (size.width - barW) / 2, y: fRect.maxY + 1.8, width: barW, height: barH)
                    context.fill(Path(roundedRect: barRect, cornerRadius: barH / 2), with: .color(Color.white.opacity(0.62)))

                    // Interlocking geometric ND mark (y-down Canvas coordinates)
                    let totalGridW: CGFloat = 136.0
                    let gridH: CGFloat = 100.0
                    let t: CGFloat = 21.0
                    let targetH = fRect.height * 0.58
                    let sc = targetH / gridH
                    let ox = fRect.midX - (totalGridW * sc) / 2
                    let oy = fRect.midY - (gridH * sc) / 2
                    func pt(_ gx: CGFloat, _ gy: CGFloat) -> CGPoint {
                        CGPoint(x: ox + gx * sc, y: oy + gy * sc)
                    }

                    context.fill(Path(CGRect(x: ox, y: oy, width: t * sc, height: gridH * sc)), with: .color(.white))
                    context.fill(Path(CGRect(x: ox + 60.0 * sc, y: oy, width: t * sc, height: gridH * sc)), with: .color(.white))

                    var diag = Path()
                    diag.move(to: pt(0, 0))
                    diag.addLine(to: pt(t * 1.15, 0))
                    diag.addLine(to: pt(80.0, 100))
                    diag.addLine(to: pt(80.0 - t * 1.15, 100))
                    diag.closeSubpath()
                    context.fill(diag, with: .color(.white))

                    let dx: CGFloat = 60.0
                    let outerR: CGFloat = 50.0
                    let innerR: CGFloat = outerR - t
                    let sl: CGFloat = 26.0
                    var dPath = Path()
                    dPath.move(to: pt(dx, 0))
                    dPath.addLine(to: pt(dx + sl, 0))
                    dPath.addArc(center: pt(dx + sl, 50.0), radius: outerR * sc, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
                    dPath.addLine(to: pt(dx, 100))
                    dPath.closeSubpath()
                    dPath.move(to: pt(dx + t, t))
                    dPath.addLine(to: pt(dx + sl, t))
                    dPath.addArc(center: pt(dx + sl, 50.0), radius: innerR * sc, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
                    dPath.addLine(to: pt(dx + t, 100 - t))
                    dPath.closeSubpath()
                    context.fill(dPath, with: .color(.white), style: FillStyle(eoFill: true))
                }
            }
            .frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 0.5) {
                Text(appState.selectedDisplay.map { settings.displayTitle(for: $0) } ?? "NanoDisplay")
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)

                if let display = appState.selectedDisplay, let mode = display.currentMode {
                    Text("\(mode.resolutionLabel) · \(mode.refreshLabel)")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            // Only show multi-display Link toggle when 2 or more displays are connected
            if appState.displays.count > 1 {
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                        settings.syncAllDisplays.toggle()
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "link")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("联动")
                            .font(.system(size: 10.5, weight: .semibold))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(
                        settings.syncAllDisplays ? Color.accentColor : Color.primary.opacity(0.06),
                        in: Capsule()
                    )
                    .foregroundStyle(settings.syncAllDisplays ? .white : .secondary)
                }
                .buttonStyle(.plain)
                .help(settings.syncAllDisplays ? "多屏联动已开启：同时调节所有屏幕亮度与 HDR" : "开启多屏联动：同时调节所有连接屏幕")
            }

            Button {
                appState.refreshDisplays(readDDC: true)
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(Color.primary.opacity(0.06), in: Circle())
            }
            .buttonStyle(.plain)
            .help("刷新状态")
        }
    }

    // MARK: - Multi-Display Segmented Switcher (shown automatically when 2+ displays connected)

    private var multiDisplaySwitcher: some View {
        HStack(spacing: 4) {
            ForEach(appState.displays) { d in
                let isSelected = (appState.selectedDisplay?.id == d.id)
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                        appState.selectedDisplayID = d.id
                        isEditingQuickResolutions = false
                    }
                } label: {
                    Text(settings.displayTitle(for: d))
                        .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .padding(.horizontal, 6)
                        .background(
                            isSelected ? Color.accentColor.opacity(0.15) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    // MARK: - Revert Banner

    private var revertBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.caption2)
                .foregroundStyle(.orange)
            Text("\(appState.revertCountdownSeconds)s 后恢复")
                .font(.caption2)
                .fixedSize(horizontal: true, vertical: false)
            Spacer()
            Button {
                appState.revertPendingModeSwitch()
            } label: {
                Text("恢复")
                    .fixedSize(horizontal: true, vertical: false)
            }
            .controlSize(.mini)

            Button {
                appState.confirmPendingModeSwitch()
            } label: {
                Text("保留")
                    .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
        }
        .padding(7)
        .background(.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    // MARK: - Sliders Card

    @ViewBuilder
    private func slidersCard(for display: DisplayInfo) -> some View {
        let ddc = appState.ddcState(for: display.id)

        VStack(spacing: 9) {
            if ddc.brightness.supported {
                let bTitle: String = {
                    if settings.syncAllDisplays && appState.displays.count > 1 {
                        return "亮度 · 全部屏幕联动"
                    }
                    return ddc.isHDRActive ? "亮度 · HDR" : "亮度"
                }()

                ControlCenterSlider(
                    icon: "sun.max.fill",
                    title: bTitle,
                    value: ddc.brightness.current,
                    range: 0...max(ddc.brightness.maximum, 100),
                    barHeight: 24
                ) { newVal in
                    appState.setBrightness(for: display, value: newVal)
                }
            }

            if settings.showVolumeInMenuBar && appState.smartAudioAvailable {
                let minVol = settings.effectiveVolumeMin
                let maxVol = settings.effectiveVolumeMax
                let volFraction = Double(appState.smartVolume) / Double(max(maxVol, 1))

                let volIcon: String = {
                    if appState.smartMuted || appState.smartVolume == 0 { return "speaker.slash.fill" }
                    if volFraction < 0.34 { return "speaker.wave.1.fill" }
                    if volFraction < 0.67 { return "speaker.wave.2.fill" }
                    return "speaker.wave.3.fill"
                }()

                let volTitle: String = {
                    if settings.enableVolumeRangeLimit {
                        return "音量 · 区间 \(minVol)–\(maxVol)%"
                    }
                    return appState.smartAudioDeviceName.isEmpty ? "音量" : "音量 · \(appState.smartAudioDeviceName)"
                }()

                ControlCenterSlider(
                    icon: volIcon,
                    title: volTitle,
                    value: appState.smartVolume,
                    range: minVol...maxVol,
                    isDimmed: appState.smartMuted || appState.smartVolume == 0,
                    muteAtLowerEdge: true,
                    barHeight: 24,
                    onIconTap: {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                            appState.toggleSmartMute()
                        }
                    }
                ) { newVal in
                    appState.setSmartVolume(newVal)
                }
            }

            if settings.showContrastInMenuBar && !ddc.contrastLockedByHDR && ddc.contrast.supported {
                ControlCenterSlider(
                    icon: "circle.lefthalf.filled",
                    title: "对比度",
                    value: ddc.contrast.current,
                    range: 0...max(ddc.contrast.maximum, 100),
                    barHeight: 24
                ) { newVal in
                    appState.setContrast(for: display, value: newVal)
                }
            }
        }
        .padding(10)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    // MARK: - Quick Actions Pill Row (Left: HDR, Right: Refresh Rate & Input Source)

    @ViewBuilder
    private func quickActionsRow(for display: DisplayInfo) -> some View {
        let ddc = appState.ddcState(for: display.id)
        let currentHz = display.currentMode?.roundedRefreshRate ?? 0
        let availableHz = refreshRatesForCurrentRes(display: display)

        HStack(spacing: 6) {
            if ddc.supportsHDR {
                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) {
                        appState.setHDREnabled(for: display, enabled: !ddc.isHDRActive)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: ddc.isHDRActive ? "sun.max.fill" : "sun.max")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("HDR")
                            .font(.system(size: 11, weight: .semibold))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(
                        ddc.isHDRActive ? AnyShapeStyle(Color.orange) : AnyShapeStyle(cardBackground),
                        in: Capsule()
                    )
                    .foregroundStyle(ddc.isHDRActive ? .white : .primary)
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 6)

            if availableHz.count > 1 {
                Menu {
                    ForEach(availableHz, id: \.self) { hz in
                        Button {
                            switchToRefreshRate(display: display, hz: hz)
                        } label: {
                            if hz == currentHz {
                                Label("\(hz) Hz", systemImage: "checkmark")
                            } else {
                                Text("\(hz) Hz")
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                        Text("\(currentHz) Hz")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                    .background(cardBackground, in: Capsule())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            if settings.showInputSourceInMenuBar && ddc.inputSourceSupported {
                let sourceName = ddc.currentInputSource.map { code in
                    settings.customInputSources.first(where: { $0.code == code })?.name
                        ?? DDCInputSource.defaultName(for: code)
                } ?? "信号源"

                Menu {
                    ForEach(settings.customInputSources) { source in
                        Button {
                            appState.setInputSource(for: display, code: source.code)
                        } label: {
                            if ddc.currentInputSource == source.code {
                                Label(source.name, systemImage: "checkmark")
                            } else {
                                Text(source.name)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "cable.connector")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                        Text(shortInputLabel(sourceName))
                            .font(.system(size: 11, weight: .medium))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                    .background(cardBackground, in: Capsule())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
    }

    private func shortInputLabel(_ name: String) -> String {
        name.replacingOccurrences(of: "DisplayPort ", with: "DP ")
            .replacingOccurrences(of: "USB-C / DP Alt", with: "USB-C")
    }

    // MARK: - Resolution Card with Direct Inline Customization

    private func resolutionCard(for display: DisplayInfo) -> some View {
        let currentHz = display.currentMode?.roundedRefreshRate
        let recs = HiDPIRecommendationEngine.recommend(for: display)
        let isCustomMode = settings.isUsingCustomQuickResolutions(for: display)
        let pinnedCount = settings.effectiveQuickResolutionKeys(for: display).count
        let atQuickLimit = pinnedCount >= AppSettings.maxQuickResolutions
        let filteredModes = quickModes(
            for: display,
            preferredHz: currentHz,
            recommendations: recs,
            includeAll: isEditingQuickResolutions || showAllQuickResolutions
        )

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if isEditingQuickResolutions {
                    Text("自定义清晰度")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)

                    Text("\(pinnedCount)/\(AppSettings.maxQuickResolutions)")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            (atQuickLimit ? Color.orange : Color.accentColor).opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                        )
                        .foregroundStyle(atQuickLimit ? .orange : Color.accentColor)
                } else {
                    Text(isCustomMode ? "快捷清晰度" : "清晰度与缩放")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                }

                Spacer(minLength: 4)

                if isEditingQuickResolutions {
                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                            settings.setUseCustomQuickResolutions(false, for: display)
                            isEditingQuickResolutions = false
                            showAllQuickResolutions = false
                            quickEditHintText = nil
                        }
                        appState.onLayoutAffectingStateChanged?()
                    } label: {
                        Text("恢复推荐")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)

                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                            isEditingQuickResolutions = false
                            quickEditHintText = nil
                        }
                        appState.onLayoutAffectingStateChanged?()
                    } label: {
                        Text("完成")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                            if !settings.isUsingCustomQuickResolutions(for: display) {
                                settings.setUseCustomQuickResolutions(true, for: display)
                            }
                            isEditingQuickResolutions = true
                            quickEditHintText = nil
                        }
                        appState.onLayoutAffectingStateChanged?()
                    } label: {
                        Text("自定义")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)

                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                            showAllQuickResolutions.toggle()
                        }
                        appState.onLayoutAffectingStateChanged?()
                    } label: {
                        Text(showAllQuickResolutions ? "收起" : "全部")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                }
            }

            if isEditingQuickResolutions, let hint = quickEditHintText {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                    Text(hint)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.13), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            ScrollView(showsIndicators: false) {
                VStack(spacing: 3) {
                    ForEach(filteredModes) { mode in
                        let rec = HiDPIRecommendationEngine.matchingRecommendation(for: mode, in: recs)
                        let isHovered = hoveredModeID == mode.id
                        let isPinned = settings.isPinnedToMenuBar(mode, for: display)
                        let dimmedByCap = isEditingQuickResolutions && atQuickLimit && !isPinned

                        Button {
                            if isEditingQuickResolutions {
                                let result = settings.togglePinnedToMenuBar(mode, for: display)
                                withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                                    switch result {
                                    case .limitReached:
                                        triggerQuickEditHint("最多保留 \(AppSettings.maxQuickResolutions) 项，请先取消一项再选新的")
                                    case .lockedCurrent:
                                        triggerQuickEditHint("当前正在使用的分辨率会固定保留")
                                    case .added, .removed:
                                        quickEditHintText = nil
                                    }
                                }
                            } else {
                                withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                                    appState.switchMode(display: display, to: mode)
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if isEditingQuickResolutions {
                                    if mode.isCurrent {
                                        Image(systemName: "lock.fill")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(Color.accentColor.opacity(0.8))
                                            .frame(width: 13)
                                    } else {
                                        Image(systemName: isPinned ? "checkmark.square.fill" : "square")
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(isPinned ? Color.accentColor : (dimmedByCap ? Color.secondary.opacity(0.45) : .secondary))
                                            .frame(width: 13)
                                    }
                                }

                                Text(mode.resolutionLabel)
                                    .font(.system(size: 12, weight: mode.isCurrent ? .semibold : .regular).monospacedDigit())
                                    .foregroundStyle(
                                        mode.isCurrent && !isEditingQuickResolutions
                                            ? Color.accentColor
                                            : (dimmedByCap ? Color.primary.opacity(0.55) : .primary)
                                    )
                                    .fixedSize(horizontal: true, vertical: false)

                                if let rec {
                                    Text(shortTag(rec.tag))
                                        .font(.system(size: 9, weight: .semibold))
                                        .fixedSize(horizontal: true, vertical: false)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(
                                            (rec.tag == .optimal ? Color.green : Color.accentColor).opacity(0.14),
                                            in: Capsule()
                                        )
                                        .foregroundStyle(rec.tag == .optimal ? Color.green : Color.accentColor)
                                }

                                Spacer()

                                if !isEditingQuickResolutions && mode.isCurrent {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(Color.accentColor)
                                } else if isEditingQuickResolutions && mode.isCurrent {
                                    Text("当前")
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5.5)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(
                                        (!isEditingQuickResolutions && mode.isCurrent)
                                            ? Color.accentColor.opacity(0.12)
                                            : (isHovered ? Color.primary.opacity(0.06) : Color.clear)
                                    )
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in
                            hoveredModeID = hovering ? mode.id : (hoveredModeID == mode.id ? nil : hoveredModeID)
                        }
                    }
                }
            }
            .frame(height: min(CGFloat(max(filteredModes.count, 1)) * 29 + 4, (isEditingQuickResolutions || showAllQuickResolutions) ? 204 : 124))
        }
        .padding(10)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func triggerQuickEditHint(_ message: String) {
        quickLimitHintTask?.cancel()
        quickEditHintText = message
        appState.onLayoutAffectingStateChanged?()
        let task = DispatchWorkItem {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                quickEditHintText = nil
            }
            appState.onLayoutAffectingStateChanged?()
        }
        quickLimitHintTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8, execute: task)
    }

    private func shortTag(_ tag: HiDPIRecommendationTag) -> String {
        switch tag {
        case .optimal: return "最佳"
        case .pixelPerfect: return "点对点"
        case .comfortable: return "大字"
        case .spacious: return "宽敞"
        case .nativeSpace: return "最大视野"
        }
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack {
            Button {
                onOpenSettings()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 10.5))
                    Text("设置")
                        .font(.system(size: 11.5, weight: .medium))
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(.primary.opacity(0.85))
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .background(cardBackground, in: Capsule())
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Text("退出")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
        }
    }

    private var cardBackground: Color {
        colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.045)
    }

    // MARK: - Helpers

    private func refreshRatesForCurrentRes(display: DisplayInfo) -> [Int] {
        guard let cur = display.currentMode else { return [] }
        let matching = display.availableModes.filter {
            $0.width == cur.width && $0.height == cur.height && $0.isHiDPI == cur.isHiDPI && $0.isVRR == cur.isVRR
        }
        return Array(Set(matching.map(\.roundedRefreshRate))).filter { $0 > 0 }.sorted(by: >)
    }

    private func switchToRefreshRate(display: DisplayInfo, hz: Int) {
        guard let cur = display.currentMode else { return }
        if let target = display.availableModes.first(where: {
            $0.width == cur.width && $0.height == cur.height && $0.isHiDPI == cur.isHiDPI && $0.isVRR == cur.isVRR && $0.roundedRefreshRate == hz
        }) {
            appState.switchMode(display: display, to: target)
        }
    }

    private func quickModes(
        for display: DisplayInfo,
        preferredHz: Int?,
        recommendations: [HiDPIRecommendation],
        includeAll: Bool
    ) -> [DisplayModeItem] {
        var candidates = display.availableModes
        if settings.menuBarOnlyHiDPI {
            let hidpiOnly = candidates.filter { $0.isHiDPI }
            if !hidpiOnly.isEmpty {
                candidates = hidpiOnly
            }
        }

        let preferredVRR = display.currentMode?.isVRR ?? false
        var byRes: [String: DisplayModeItem] = [:]
        for mode in candidates {
            let key = mode.resolutionKey
            if let existing = byRes[key] {
                if mode.isCurrent {
                    byRes[key] = mode
                } else if !existing.isCurrent {
                    let modeMatchesVRR = (mode.isVRR == preferredVRR)
                    let existingMatchesVRR = (existing.isVRR == preferredVRR)
                    if modeMatchesVRR && !existingMatchesVRR {
                        byRes[key] = mode
                    } else if modeMatchesVRR == existingMatchesVRR {
                        let modeMatchesHz = (preferredHz != nil && mode.roundedRefreshRate == preferredHz)
                        let existingMatchesHz = (preferredHz != nil && existing.roundedRefreshRate == preferredHz)
                        if modeMatchesHz && !existingMatchesHz {
                            byRes[key] = mode
                        } else if modeMatchesHz == existingMatchesHz && mode.refreshRate > existing.refreshRate {
                            byRes[key] = mode
                        }
                    }
                }
            } else {
                byRes[key] = mode
            }
        }

        let effectiveKeys = settings.effectiveQuickResolutionKeys(for: display)

        var priorityByKey: [String: Int] = [:]
        for rec in recommendations {
            if let matched = HiDPIRecommendationEngine.bestMatchingMode(for: rec, in: display) {
                priorityByKey[matched.resolutionKey] = rec.priority
            }
            priorityByKey["\(rec.width)x\(rec.height)_hidpi"] = rec.priority
        }

        var list = byRes.values.sorted { lhs, rhs in
            let lIdx = effectiveKeys.firstIndex(of: lhs.resolutionKey) ?? Int.max
            let rIdx = effectiveKeys.firstIndex(of: rhs.resolutionKey) ?? Int.max
            if lIdx != rIdx { return lIdx < rIdx }
            let lPri = priorityByKey[lhs.resolutionKey] ?? Int.max
            let rPri = priorityByKey[rhs.resolutionKey] ?? Int.max
            if lPri != rPri { return lPri < rPri }
            if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
            if lhs.width != rhs.width { return lhs.width > rhs.width }
            return lhs.height > rhs.height
        }

        if !includeAll {
            let activeSet = Set(effectiveKeys)
            let filtered = list.filter { activeSet.contains($0.resolutionKey) }
            if !filtered.isEmpty {
                list = filtered
            }
        }
        return list
    }
}
