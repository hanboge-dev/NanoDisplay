import SwiftUI
import AppKit

struct MenuBarPopoverView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: AppSettings
    @ObservedObject private var mediaKeys = MediaKeyController.shared
    @ObservedObject private var updater = UpdateManager.shared
    @ObservedObject private var l10n = LocalizationManager.shared
    let onOpenSettings: () -> Void

    @State private var isManagingResolutions: Bool = false
    @State private var resolutionSearchText: String = ""
    @State private var quickEditHintText: String? = nil
    @State private var quickLimitHintTask: DispatchWorkItem? = nil
    @State private var hoveredModeID: String? = nil
    @State private var isLinkHovered: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if !mediaKeys.isAccessibilityGranted {
                permissionOnboardingBanner
            }

            headerSection

            if appState.displays.count > 1 && appState.isMirrorModeActive && !(settings.syncAllDisplays && settings.syncBrightness),
               let display = appState.selectedDisplay {
                mirrorPrimaryControlBar(for: display)
            }

            if appState.pendingRevertDisplayID != nil {
                revertBanner
            }

            if let display = appState.selectedDisplay {
                slidersCard(for: display)
                quickActionsRow(for: display)
                if appState.isDisplayInSyncGroup(display) && settings.syncResolution && !appState.isMirrorModeActive {
                    sharedResolutionCard()
                } else {
                    resolutionCard(for: display)
                }
            } else {
                Text(l10n.localized("sidebar.no_display"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 20)
            }

            footerSection
        }
        .padding(11)
        .frame(width: 316)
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
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 26, height: 26)
                .help("按住拖动此图标到系统设置列表即可添加")
                .onDrag {
                    NSItemProvider(object: Bundle.main.bundleURL as NSURL)
                }

            VStack(alignment: .leading, spacing: 1.5) {
                Text(updater.needsPostUpgradeAccessibilityReauth ? l10n.localized("pop.perm_reauth_title") : l10n.localized("pop.perm_title"))
                    .font(.system(size: 12, weight: .semibold))
                    .fixedSize(horizontal: true, vertical: false)
                Text(updater.needsPostUpgradeAccessibilityReauth ? l10n.localized("pop.perm_reauth_sub") : l10n.localized("pop.perm_sub"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
            }

            Spacer(minLength: 4)

            Button {
                if updater.needsPostUpgradeAccessibilityReauth {
                    mediaKeys.resetStalePermissionAndOpenSettings()
                } else {
                    mediaKeys.openAccessibilitySettings()
                }
            } label: {
                Text(updater.needsPostUpgradeAccessibilityReauth ? l10n.localized("pop.perm_reauth_btn") : l10n.localized("pop.perm_open_btn"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(
                        updater.needsPostUpgradeAccessibilityReauth ? Color.orange : Color.accentColor,
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(8)
        .background((updater.needsPostUpgradeAccessibilityReauth ? Color.orange : Color.accentColor).opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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

            VStack(alignment: .leading, spacing: 2) {
                if appState.displays.count > 1, let selected = appState.selectedDisplay {
                    let primaryMirrorID = appState.effectiveMirrorKeyboardPrimaryDisplay?.id
                    let showMirrorKeyTag = appState.isMirrorModeActive && !(settings.syncAllDisplays && settings.syncBrightness)
                    let anySyncActive = appState.activeSyncDisplays.count >= 2
                    let displayOptions: [NativeMenuOption] = appState.displays.map { d in
                        var tags: [String] = []
                        if d.isMain { tags.append(l10n.localized("sidebar.main_badge")) }
                        if d.isMirrored { tags.append(l10n.localized("sidebar.mirror_badge")) }
                        if anySyncActive {
                            tags.append(l10n.localized(appState.isDisplayInSyncGroup(d) ? "pop.dropdown_synced_tag" : "pop.dropdown_independent_tag"))
                        }
                        if showMirrorKeyTag && d.id == primaryMirrorID {
                            tags.append(l10n.localized("pop.mirror_key_tag"))
                        }
                        let modeSuffix = d.currentMode.map { " · \($0.resolutionLabel)" } ?? ""
                        let tagSuffix = tags.isEmpty ? "" : " (\(tags.joined(separator: " · ")))"
                        return NativeMenuOption(
                            id: "\(d.id)",
                            title: "\(settings.displayTitle(for: d))\(modeSuffix)\(tagSuffix)",
                            isSelected: d.id == selected.id
                        )
                    }

                    NativeCapsuleMenu(
                        value: settings.displayTitle(for: selected),
                        chevronName: "chevron.down",
                        height: 24,
                        isCapsule: true,
                        isHighlighted: false,
                        fontSize: 12,
                        fontWeight: .semibold,
                        maxWidth: 146,
                        options: displayOptions
                    ) { chosenID in
                        if let raw = UInt32(chosenID) {
                            appState.selectedDisplayID = CGDirectDisplayID(raw)
                            isManagingResolutions = false
                            resolutionSearchText = ""
                            quickEditHintText = nil
                            appState.onLayoutAffectingStateChanged?()
                        }
                    }
                } else {
                    Text(appState.selectedDisplay.map { settings.displayTitle(for: $0) } ?? "NanoDisplay")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                }

                if let display = appState.selectedDisplay, let mode = display.currentMode {
                    Text("\(mode.resolutionLabel) · \(mode.refreshLabel)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .layoutPriority(1)

            Spacer(minLength: 2)

            // Only show multi-display Link toggle when 2 or more displays are connected
            if appState.displays.count > 1, let selected = appState.selectedDisplay {
                let isMirror = appState.isMirrorModeActive
                let selectedInSync = appState.isDisplayInSyncGroup(selected)
                let otherSyncActive = !selectedInSync && appState.activeSyncDisplays.count >= 2
                let iconName: String = selectedInSync
                    ? "link"
                    : (otherSyncActive ? "display" : (isMirror ? "keyboard" : "cursorarrow.motionlines"))
                let labelText: String = {
                    if selectedInSync {
                        return l10n.localized(isMirror ? "pop.link_mirror" : "pop.link_on")
                    }
                    if otherSyncActive {
                        return l10n.localized("pop.link_independent")
                    }
                    return l10n.localized(isMirror ? "pop.link_mirror_split" : "pop.link_cursor")
                }()
                let helpText: String = {
                    if selectedInSync {
                        return l10n.localized(isMirror ? "pop.link_mirror_help" : "pop.link_on_help")
                    }
                    if otherSyncActive {
                        return l10n.localized("pop.link_independent_help")
                    }
                    return l10n.localized(isMirror ? "pop.link_mirror_split_help" : "pop.link_cursor_help")
                }()
                let isLinked = selectedInSync

                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                        if selectedInSync {
                            // Unlinks this display; if only 2 were synced, automatically cancels sync for all
                            appState.setDisplayInSyncGroup(selected, included: false)
                        } else if otherSyncActive {
                            appState.setDisplayInSyncGroup(selected, included: true)
                        } else {
                            appState.setSyncAllDisplaysEnabled(true)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: iconName)
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(labelText)
                            .font(.system(size: 11, weight: .semibold))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 9.5)
                    .frame(height: 24)
                    .background(
                        Capsule()
                            .fill(
                                isLinked
                                    ? Color.accentColor.opacity(isLinkHovered ? 0.22 : (colorScheme == .dark ? 0.22 : 0.14))
                                    : (isLinkHovered
                                        ? (colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08))
                                        : (colorScheme == .dark ? Color.white.opacity(0.065) : Color.black.opacity(0.048)))
                            )
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                isLinked
                                    ? Color.accentColor.opacity(0.38)
                                    : Color.primary.opacity(isLinkHovered ? 0.14 : 0.07),
                                lineWidth: 0.75
                            )
                    )
                    .foregroundStyle(isLinked ? Color.accentColor : Color.primary)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    isLinkHovered = hovering
                }
                .help(helpText)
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

    /// Shown ONLY in Mirror Mode + Independent mode so the user can clearly see or switch
    /// which 1 display is controlled by the keyboard while all remaining displays use the slider.
    private func mirrorPrimaryControlBar(for display: DisplayInfo) -> some View {
        let isPrimary = (appState.effectiveMirrorKeyboardPrimaryDisplay?.id == display.id)
        return HStack(spacing: 6) {
            Image(systemName: isPrimary ? "keyboard.fill" : "slider.horizontal.3")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(isPrimary ? Color.accentColor : .secondary)

            Text(l10n.localized(isPrimary ? "pop.mirror_primary_active" : "pop.mirror_secondary_hint"))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(isPrimary ? Color.primary : .secondary)
                .lineLimit(1)

            Spacer(minLength: 4)

            if !isPrimary {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        settings.mirrorKeyboardPrimaryKey = display.persistentKey
                    }
                } label: {
                    Text(l10n.localized("pop.mirror_set_primary"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8.5)
                        .frame(height: 21)
                        .background(
                            Color.accentColor.opacity(colorScheme == .dark ? 0.24 : 0.14),
                            in: Capsule()
                        )
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5.5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isPrimary ? Color.accentColor.opacity(colorScheme == .dark ? 0.14 : 0.08) : cardBackground)
        )
    }

    // MARK: - Revert Banner

    private var revertBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.caption2)
                .foregroundStyle(.orange)
            Text(l10n.localized("pop.revert_short_fmt", appState.revertCountdownSeconds))
                .font(.caption2)
                .fixedSize(horizontal: true, vertical: false)
            Spacer()
            Button {
                appState.revertPendingModeSwitch()
            } label: {
                Text(l10n.localized("pop.revert_btn"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.85))
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(cardBackground, in: Capsule())
            }
            .buttonStyle(.plain)

            Button {
                appState.confirmPendingModeSwitch()
            } label: {
                Text(l10n.localized("pop.keep_btn"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.accentColor, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(7)
        .background(.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    // MARK: - Sliders Card

    @ViewBuilder
    private func slidersCard(for display: DisplayInfo) -> some View {
        let ddc = appState.ddcState(for: display.id)
        let showBrightness = ddc.brightness.supported
        let showVolume = settings.showVolumeInMenuBar && appState.smartAudioAvailable
        let showContrast = settings.showContrastInMenuBar && !ddc.contrastLockedByHDR && ddc.contrast.supported

        VStack(spacing: 9) {
            if showBrightness {
                let bTitle: String = {
                    if appState.isDisplayInSyncGroup(display) && settings.syncBrightness {
                        return l10n.localized(appState.isMirrorModeActive ? "pop.brightness_mirror_sync" : "pop.brightness_sync")
                    }
                    return ddc.isHDRActive ? l10n.localized("pop.brightness_hdr") : l10n.localized("pop.brightness")
                }()

                ControlCenterSlider(
                    icon: ddc.brightness.current <= 0 ? "sun.min" : "sun.max.fill",
                    title: bTitle,
                    value: ddc.brightness.current,
                    range: 0...max(ddc.brightness.maximum, 100),
                    barHeight: 24,
                    onIconTap: {
                        appState.toggleBrightnessBlackout(for: display)
                    }
                ) { newVal in
                    appState.setBrightness(for: display, value: newVal)
                }
            } else if ddc.isLoading {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text(l10n.localized("pop.detecting_brightness"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 2)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "sun.max")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary.opacity(0.8))
                    Text(l10n.localized("pop.brightness_unavailable_fmt", display.brightnessUnavailableShortReason))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                }
                .padding(.horizontal, 2)
                .help(display.brightnessUnavailableDetailReason)
            }

            if showVolume {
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
                        return l10n.localized("pop.volume_range_fmt", minVol, maxVol)
                    }
                    return appState.smartAudioDeviceName.isEmpty
                        ? l10n.localized("pop.volume")
                        : l10n.localized("pop.volume_fmt", appState.smartAudioDeviceName)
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

            if showContrast {
                let cTitle = (appState.isDisplayInSyncGroup(display) && settings.syncContrast)
                    ? l10n.localized("pop.contrast_sync")
                    : l10n.localized("display.contrast")
                ControlCenterSlider(
                    icon: "circle.lefthalf.filled",
                    title: cTitle,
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
        let hasQuickActions = ddc.supportsHDR
            || currentHz > 0
            || (settings.showInputSourceInMenuBar && ddc.inputSourceSupported)

        if hasQuickActions {
            HStack(spacing: 6) {
            if ddc.supportsHDR {
                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) {
                        appState.setHDREnabled(for: display, enabled: !ddc.isHDRActive)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: ddc.isHDRActive ? "sun.max.fill" : "sun.max")
                            .font(.system(size: 11, weight: .semibold))
                        Text("HDR")
                            .font(.system(size: 11.5, weight: .semibold))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 27)
                    .background(
                        ddc.isHDRActive ? AnyShapeStyle(Color.orange) : AnyShapeStyle(cardBackground),
                        in: Capsule()
                    )
                    .foregroundStyle(ddc.isHDRActive ? .white : .primary)
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 6)

            if currentHz > 0 {
                let hzOptions = availableHz.isEmpty ? [currentHz] : availableHz
                NativeCapsuleMenu(
                    leadingIcon: "bolt.fill",
                    value: "\(currentHz) Hz",
                    chevronName: "chevron.down",
                    height: 27,
                    isCapsule: true,
                    fontSize: 11.5,
                    options: hzOptions.map { hz in
                        NativeMenuOption(id: "\(hz)", title: "\(hz) Hz", isSelected: hz == currentHz)
                    }
                ) { selectedID in
                    if let hz = Int(selectedID), hz != currentHz {
                        switchToRefreshRate(display: display, hz: hz)
                    }
                }
            }

            if settings.showInputSourceInMenuBar && ddc.inputSourceSupported {
                let inputSources = ddc.effectiveInputSources(fallback: settings.customInputSources)
                let sourceName = ddc.currentInputSource.map { code in
                    inputSources.first(where: { $0.code == code })?.name
                        ?? DDCInputSource.defaultName(for: code)
                } ?? l10n.localized("pop.input_source_fallback")

                NativeCapsuleMenu(
                    leadingIcon: "cable.connector",
                    value: shortInputLabel(sourceName),
                    chevronName: "chevron.down",
                    height: 27,
                    isCapsule: true,
                    fontSize: 11.5,
                    options: inputSources.map { source in
                        NativeMenuOption(
                            id: "\(source.code)",
                            title: source.name,
                            isSelected: ddc.currentInputSource == source.code
                        )
                    }
                ) { selectedID in
                    if let code = UInt16(selectedID) {
                        appState.setInputSource(for: display, code: code)
                    }
                }
            }
            }
        }
    }

    private func shortInputLabel(_ name: String) -> String {
        name.replacingOccurrences(of: "DisplayPort ", with: "DP ")
            .replacingOccurrences(of: "USB-C / DP Alt", with: "USB-C")
    }

    // MARK: - Shared Multi-Display Resolution Card (shown when Resolution Sync is ON for a synced display)

    private func sharedResolutionCard() -> some View {
        let group = appState.activeSyncDisplays
        let allShared = AppState.sharedResolutions(across: group)
        let hiDPIOnly = allShared.filter { $0.isHiDPI || $0.isAllCurrent }
        let pool = hiDPIOnly.isEmpty ? allShared : hiDPIOnly

        var priorityKeys = Set<String>()
        for d in group {
            for key in settings.effectiveQuickResolutionKeys(for: d) {
                priorityKeys.insert(key)
            }
            for rec in HiDPIRecommendationEngine.recommend(for: d) {
                priorityKeys.insert("\(rec.width)x\(rec.height)_hidpi")
            }
        }

        let topShared = Array(
            pool.sorted { lhs, rhs in
                if lhs.isAllCurrent != rhs.isAllCurrent { return lhs.isAllCurrent && !rhs.isAllCurrent }
                let lp = priorityKeys.contains(lhs.id)
                let rp = priorityKeys.contains(rhs.id)
                if lp != rp { return lp && !rp }
                if lhs.isHiDPI != rhs.isHiDPI { return lhs.isHiDPI && !rhs.isHiDPI }
                if lhs.width != rhs.width { return lhs.width > rhs.width }
                return lhs.height > rhs.height
            }.prefix(AppSettings.maxQuickResolutions)
        )

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "link")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(l10n.localized("pop.shared_clarity_title"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                }

                Spacer(minLength: 4)

                Button {
                    onOpenSettings()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                        NotificationCenter.default.post(name: .nanoDisplayOpenMultiDisplayTab, object: nil)
                    }
                } label: {
                    Text(l10n.localized("pop.manage_sync"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
            }

            if topShared.isEmpty {
                Text(l10n.localized("multi.shared_empty"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 3) {
                    ForEach(topShared) { item in
                        Button {
                            appState.switchAllDisplaysToSharedResolution(
                                width: item.width,
                                height: item.height,
                                isHiDPI: item.isHiDPI
                            )
                        } label: {
                            HStack(spacing: 6) {
                                Text(item.resolutionLabel)
                                    .font(.system(size: 12.5, weight: item.isAllCurrent ? .semibold : .regular).monospacedDigit())
                                    .foregroundStyle(item.isAllCurrent ? Color.accentColor : .primary)
                                    .fixedSize(horizontal: true, vertical: false)

                                if item.isHiDPI {
                                    Text("HiDPI")
                                        .font(.system(size: 10, weight: .semibold))
                                        .fixedSize(horizontal: true, vertical: false)
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1.5)
                                        .background(Color.accentColor.opacity(0.13), in: Capsule())
                                        .foregroundStyle(Color.accentColor)
                                }

                                HStack(spacing: 2.5) {
                                    Image(systemName: "link")
                                        .font(.system(size: 8.5, weight: .bold))
                                    Text(l10n.localized("pop.res_shared_badge"))
                                        .font(.system(size: 10, weight: .semibold))
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1.5)
                                .background(Color.green.opacity(colorScheme == .dark ? 0.20 : 0.13), in: Capsule())
                                .foregroundStyle(.green)

                                Spacer()

                                if item.isAllCurrent {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(
                                        item.isAllCurrent
                                            ? Color.accentColor.opacity(0.12)
                                            : (hoveredModeID == item.id ? Color.primary.opacity(0.06) : Color.clear)
                                    )
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in
                            hoveredModeID = hovering ? item.id : (hoveredModeID == item.id ? nil : hoveredModeID)
                        }
                    }
                }
            }
        }
        .padding(8)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    // MARK: - Resolution Card with Direct Inline Customization

    private func resolutionCard(for display: DisplayInfo) -> some View {
        let currentHz = display.currentMode?.roundedRefreshRate
        let recs = HiDPIRecommendationEngine.recommend(for: display)
        let isCustomMode = settings.isUsingCustomQuickResolutions(for: display)
        let pinnedCount = settings.effectiveQuickResolutionKeys(for: display).count
        let atQuickLimit = pinnedCount >= AppSettings.maxQuickResolutions
        let customHiDPIKeys = HiDPIOverrideManager.userCustomHiDPIKeys(
            for: display,
            summary: appState.overrideSummary(for: display.id)
        )
        let filteredModes = quickModes(
            for: display,
            preferredHz: currentHz,
            recommendations: recs,
            userCustomKeys: customHiDPIKeys,
            includeAll: isManagingResolutions,
            searchQuery: isManagingResolutions ? resolutionSearchText : ""
        )

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if isManagingResolutions {
                    Text(l10n.localized("pop.manage_quick"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)

                    Text("\(pinnedCount)/\(AppSettings.maxQuickResolutions)")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(
                            (atQuickLimit ? Color.orange : Color.accentColor).opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                        )
                        .foregroundStyle(atQuickLimit ? .orange : Color.accentColor)
                } else {
                    Text(isCustomMode ? l10n.localized("pop.quick_clarity") : l10n.localized("pop.clarity_and_scale"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                }

                Spacer(minLength: 4)

                if isManagingResolutions {
                    if isCustomMode {
                        Button {
                            NSApp.keyWindow?.makeFirstResponder(nil)
                            settings.setUseCustomQuickResolutions(false, for: display)
                            isManagingResolutions = false
                            resolutionSearchText = ""
                            quickEditHintText = nil
                            appState.onLayoutAffectingStateChanged?()
                        } label: {
                            Text(l10n.localized("pop.restore_rec"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        NSApp.keyWindow?.makeFirstResponder(nil)
                        isManagingResolutions = false
                        resolutionSearchText = ""
                        quickEditHintText = nil
                        appState.onLayoutAffectingStateChanged?()
                    } label: {
                        Text(l10n.localized("pop.done"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        isManagingResolutions = true
                        quickEditHintText = nil
                        appState.onLayoutAffectingStateChanged?()
                    } label: {
                        Text(l10n.localized("pop.more"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                }
            }

            if isManagingResolutions {
                let hasMultipleHiDPI = Set(display.availableModes.filter(\.isHiDPI).map(\.resolutionKey)).count > 1
                let onlyHiDPIActive = settings.isOnlyHiDPI(for: display)
                HStack(spacing: 6) {
                    HStack(spacing: 5) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        TextField(l10n.localized("pop.search_short_placeholder"), text: $resolutionSearchText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11.5))
                        if !resolutionSearchText.isEmpty {
                            Button {
                                resolutionSearchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                    if hasMultipleHiDPI {
                        Button {
                            settings.setOnlyHiDPI(!onlyHiDPIActive, for: display)
                        } label: {
                            Text(l10n.localized("pop.only_hidpi_short"))
                                .font(.system(size: 10.5, weight: onlyHiDPIActive ? .semibold : .medium))
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    onlyHiDPIActive ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.055),
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                )
                                .foregroundStyle(onlyHiDPIActive ? Color.accentColor : .secondary)
                        }
                        .buttonStyle(.plain)
                        .help(onlyHiDPIActive ? "当前仅显示 HiDPI 清晰模式（与设置页同步），点此显示全部含非 HiDPI 分辨率" : "当前显示全部分辨率含非 HiDPI（与设置页同步），点此仅显示 HiDPI")
                    }
                }
            }

            if isManagingResolutions, let hint = quickEditHintText {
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
            }

            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 3) {
                    ForEach(filteredModes) { mode in
                        let rec = HiDPIRecommendationEngine.matchingRecommendation(for: mode, in: display, recommendations: recs)
                        let isHovered = hoveredModeID == mode.id
                        let isPinned = settings.isPinnedToMenuBar(mode, for: display)
                        let dimmedByCap = isManagingResolutions && atQuickLimit && !isPinned

                        HStack(spacing: 6) {
                            if isManagingResolutions {
                                Button {
                                    let result = settings.togglePinnedToMenuBar(mode, for: display)
                                    switch result {
                                    case .limitReached:
                                        triggerQuickEditHint("菜单栏快捷项最多保留 \(AppSettings.maxQuickResolutions) 个，请先取消勾选一个")
                                    case .lockedCurrent:
                                        triggerQuickEditHint("当前正在使用的固定项不可直接取消")
                                    case .added, .removed:
                                        quickEditHintText = nil
                                    }
                                } label: {
                                    if mode.isCurrent && isPinned {
                                        Image(systemName: "lock.fill")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(Color.accentColor.opacity(0.8))
                                            .frame(width: 16, height: 18)
                                    } else {
                                        Image(systemName: isPinned ? "checkmark.square.fill" : "square")
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(isPinned ? Color.accentColor : (dimmedByCap ? Color.secondary.opacity(0.45) : .secondary))
                                            .frame(width: 16, height: 18)
                                    }
                                }
                                .buttonStyle(.plain)
                                .help(isPinned ? "从菜单栏快捷列表中移除" : "固定到菜单栏快捷列表（最多 4 项）")
                            }

                            Button {
                                appState.switchMode(display: display, to: mode)
                            } label: {
                                HStack(spacing: 6) {
                                    Text(mode.resolutionLabel)
                                        .font(.system(size: 12.5, weight: mode.isCurrent ? .semibold : .regular).monospacedDigit())
                                        .foregroundStyle(
                                            mode.isCurrent
                                                ? Color.accentColor
                                                : .primary
                                        )
                                        .fixedSize(horizontal: true, vertical: false)

                                    if mode.isHiDPI {
                                        Text("HiDPI")
                                            .font(.system(size: 10, weight: .semibold))
                                            .fixedSize(horizontal: true, vertical: false)
                                            .padding(.horizontal, 5.5)
                                            .padding(.vertical, 1.5)
                                            .background(Color.accentColor.opacity(0.13), in: Capsule())
                                            .foregroundStyle(Color.accentColor)
                                    }

                                    if let rec {
                                        Text(rec.tag.localizedShortTitle)
                                            .font(.system(size: 10, weight: .semibold))
                                            .fixedSize(horizontal: true, vertical: false)
                                            .padding(.horizontal, 5.5)
                                            .padding(.vertical, 1.5)
                                            .background(
                                                (rec.tag == .optimal ? Color.green : Color.accentColor).opacity(0.14),
                                                in: Capsule()
                                            )
                                            .foregroundStyle(rec.tag == .optimal ? Color.green : Color.accentColor)
                                    } else if customHiDPIKeys.contains(mode.resolutionKey) {
                                        Text(l10n.localized("res.custom_badge"))
                                            .font(.system(size: 10, weight: .semibold))
                                            .fixedSize(horizontal: true, vertical: false)
                                            .padding(.horizontal, 5.5)
                                            .padding(.vertical, 1.5)
                                            .background(Color.purple.opacity(0.14), in: Capsule())
                                            .foregroundStyle(.purple)
                                    }

                                    if settings.syncAllDisplays && settings.syncResolution && appState.displays.count > 1 {
                                        let isShared = AppState.isModeSharedAcrossAllDisplays(mode, displays: appState.displays)
                                        HStack(spacing: 2.5) {
                                            if isShared {
                                                Image(systemName: "link")
                                                    .font(.system(size: 8.5, weight: .bold))
                                            }
                                            Text(l10n.localized(isShared ? "pop.res_shared_badge" : "pop.res_single_badge"))
                                                .font(.system(size: 10, weight: isShared ? .semibold : .medium))
                                                .fixedSize(horizontal: true, vertical: false)
                                        }
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1.5)
                                        .background(
                                            isShared
                                                ? Color.green.opacity(colorScheme == .dark ? 0.20 : 0.13)
                                                : Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06),
                                            in: Capsule()
                                        )
                                        .foregroundStyle(isShared ? Color.green : Color.secondary)
                                        .help(l10n.localized(isShared ? "pop.res_shared_help" : "pop.res_single_help"))
                                    }

                                    Spacer()

                                    if mode.isCurrent {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(
                                    mode.isCurrent
                                        ? Color.accentColor.opacity(0.12)
                                        : (isHovered ? Color.primary.opacity(0.06) : Color.clear)
                                )
                        )
                        .onHover { hovering in
                            hoveredModeID = hovering ? mode.id : (hoveredModeID == mode.id ? nil : hoveredModeID)
                        }
                    }
                }
            }
            .frame(height: isManagingResolutions ? 210 : CGFloat(max(filteredModes.count, 1)) * 32 + 2)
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
        case .moreSpace: return "更多空间"
        case .nativeSpace: return "最大视野"
        }
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack(spacing: 6) {
            Button {
                onOpenSettings()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11))
                    Text(l10n.localized("pop.settings"))
                        .font(.system(size: 12, weight: .medium))
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(.primary.opacity(0.88))
                .padding(.horizontal, 10.5)
                .padding(.vertical, 5)
                .background(cardBackground, in: Capsule())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            if case .available(let info) = updater.state {
                Button {
                    updater.shouldFocusUpdateSection = true
                    NotificationCenter.default.post(name: .nanoDisplayOpenUpdatesTab, object: nil)
                    onOpenSettings()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text(l10n.localized("pop.new_version_pill_fmt", info.version))
                            .font(.system(size: 11.5, weight: .medium))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 9.5)
                    .padding(.vertical, 5)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            } else if case .paused(let info, _, _, _, let canResume, _) = updater.state {
                Button {
                    updater.shouldFocusUpdateSection = true
                    NotificationCenter.default.post(name: .nanoDisplayOpenUpdatesTab, object: nil)
                    onOpenSettings()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "pause.circle.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text(canResume ? l10n.localized("pop.resume_pill_fmt", info.version) : l10n.localized("pop.redownload_pill_fmt", info.version))
                            .font(.system(size: 11.5, weight: .medium))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 9.5)
                    .padding(.vertical, 5)
                    .background(Color.orange.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            } else if case .readyToInstall(let info, let path) = updater.state {
                Button {
                    updater.openDMGAndQuit(info: info, at: path)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text(l10n.localized("pop.install_pill_fmt", info.version))
                            .font(.system(size: 11.5, weight: .medium))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(.green)
                    .padding(.horizontal, 9.5)
                    .padding(.vertical, 5)
                    .background(Color.green.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Text(l10n.localized("pop.quit"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4.5)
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
        userCustomKeys: Set<String> = [],
        includeAll: Bool,
        searchQuery: String = ""
    ) -> [DisplayModeItem] {
        let effectiveKeys = settings.effectiveQuickResolutionKeys(for: display)
        let pinnedSet = Set(effectiveKeys)

        var candidates = display.availableModes
        if settings.isOnlyHiDPI(for: display) {
            // Always preserve resolutions the user explicitly pinned (even LoDPI) or is currently using
            candidates = candidates.filter { $0.isHiDPI || $0.isCurrent || pinnedSet.contains($0.resolutionKey) }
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
            let lCustom = userCustomKeys.contains(lhs.resolutionKey)
            let rCustom = userCustomKeys.contains(rhs.resolutionKey)
            if lCustom != rCustom { return lCustom }
            if lhs.width != rhs.width { return lhs.width > rhs.width }
            if lhs.height != rhs.height { return lhs.height > rhs.height }
            if lhs.isHiDPI != rhs.isHiDPI { return lhs.isHiDPI }
            return lhs.refreshRate > rhs.refreshRate
        }

        if !includeAll {
            let activeSet = Set(effectiveKeys)
            // Strictly show ONLY the user's <= 4 pinned quick resolutions when collapsed (never cram a 5th row
            // or half-clip the list; the active resolution is always displayed in the top header card).
            let filtered = list.filter { activeSet.contains($0.resolutionKey) }
            if !filtered.isEmpty {
                list = Array(filtered.prefix(AppSettings.maxQuickResolutions))
            }
        } else if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            list = list.filter { $0.matchesSearchQuery(searchQuery) }
        }
        return list
    }
}
