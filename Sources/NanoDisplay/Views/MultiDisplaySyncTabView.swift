import SwiftUI
import CoreGraphics

/// Dedicated Multi-Display Sync center (shown in sidebar whenever 2+ displays are connected).
/// Combines:
/// 1. Unified multi-display sync switches (Brightness / Contrast / HDR / Resolution + Mirror Primary)
/// 2. Guaranteed shared-resolution intersection ("多屏共有") where every click switches ALL screens together
/// 3. Cross-display quick-resolution diff & 1-password batch HiDPI alignment ("快捷清晰度差异对比与一键补齐")
struct MultiDisplaySyncTabView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: AppSettings
    @ObservedObject private var l10n = LocalizationManager.shared
    @Environment(\.colorScheme) private var colorScheme

    @State private var onlyHiDPI: Bool = true
    @State private var showAllSharedModes: Bool = false
    @State private var selectedDiffIDs: Set<String> = []
    @State private var initializedSelectionForDiffs: Set<String> = []
    @State private var isApplyingDiff: Bool = false
    @State private var hasAppliedRestartNotice: Bool = false

    /// Displays currently scoped for shared-resolution & HiDPI diff (active sync group if >= 2, else all displays).
    private var scopedDisplays: [DisplayInfo] {
        let active = appState.activeSyncDisplays
        return active.count >= 2 ? active : appState.displays
    }

    private var sharedModes: [AppState.SharedResolutionItem] {
        let group = scopedDisplays
        let all = AppState.sharedResolutions(across: group)
        let filtered = onlyHiDPI ? all.filter { $0.isHiDPI || $0.isAllCurrent } : all

        // Prioritize currently active shared resolution, then quick/recommended tiers, then standard 16:9/16:10 sizes
        var priorityKeys = Set<String>()
        for display in group {
            for key in settings.effectiveQuickResolutionKeys(for: display) {
                priorityKeys.insert(key)
            }
            for rec in HiDPIRecommendationEngine.recommend(for: display) {
                priorityKeys.insert("\(rec.width)x\(rec.height)_hidpi")
            }
        }

        return filtered.sorted { lhs, rhs in
            if lhs.isAllCurrent != rhs.isAllCurrent { return lhs.isAllCurrent && !rhs.isAllCurrent }
            let lhsPri = priorityKeys.contains(lhs.id)
            let rhsPri = priorityKeys.contains(rhs.id)
            if lhsPri != rhsPri { return lhsPri && !rhsPri }
            if lhs.isHiDPI != rhs.isHiDPI { return lhs.isHiDPI && !rhs.isHiDPI }
            if lhs.width != rhs.width { return lhs.width > rhs.width }
            return lhs.height > rhs.height
        }
    }

    private var quickDiffItems: [AppState.MissingQuickHiDPIDiffItem] {
        let group = scopedDisplays
        var quickByDisplay: [CGDirectDisplayID: [DisplayModeItem]] = [:]
        var overridesByDisplay: [CGDirectDisplayID: [CustomHiDPIEntry]] = [:]

        for display in group {
            let keys = settings.effectiveQuickResolutionKeys(for: display)
            var resolved: [DisplayModeItem] = []
            for key in keys {
                if let exact = display.availableModes.first(where: { $0.resolutionKey == key }) {
                    resolved.append(exact)
                }
            }
            quickByDisplay[display.id] = resolved
            if let summary = appState.overrideSummary(for: display.id) {
                overridesByDisplay[display.id] = summary.hiDPIResolutions + summary.loDPIOnlyResolutions
            } else {
                overridesByDisplay[display.id] = []
            }
        }

        return AppState.computeQuickResolutionSyncDiff(
            displays: group,
            quickModesByDisplay: quickByDisplay,
            existingOverrideEntriesByDisplay: overridesByDisplay,
            titleForDisplay: { settings.displayTitle(for: $0) }
        )
    }

    private var selectableDiffs: [AppState.MissingQuickHiDPIDiffItem] {
        quickDiffItems.filter { $0.isCompatible && !$0.alreadyPendingReload }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                syncControlCard
                if appState.isMirrorModeActive {
                    mirrorResolutionNoteCard
                } else {
                    sharedResolutionsCard
                    quickDiffAlignmentCard
                }
            }
            .padding(18)
        }
        .onAppear {
            seedDefaultDiffSelection()
        }
        .onChange(of: quickDiffItems.map(\.id)) { _, _ in
            seedDefaultDiffSelection()
        }
    }

    private func seedDefaultDiffSelection() {
        let currentIDs = Set(selectableDiffs.map(\.id))
        let newIDs = currentIDs.subtracting(initializedSelectionForDiffs)
        if !newIDs.isEmpty {
            selectedDiffIDs.formUnion(newIDs)
            initializedSelectionForDiffs.formUnion(newIDs)
        }
        selectedDiffIDs.formIntersection(currentIDs)
    }

    // MARK: - Card 1: Multi-Display Control & Sync Items

    private var syncControlCard: some View {
        let modeBadge: String = {
            if appState.isMirrorModeActive {
                return l10n.localized(
                    (settings.syncAllDisplays && settings.syncBrightness)
                        ? "multi.badge_mirror_sync"
                        : "multi.badge_mirror_split"
                )
            }
            return l10n.localized("multi.badge_extended_fmt", appState.displays.count)
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(l10n.localized("multi.control_title"), systemImage: "rectangle.2.swap")
                    .font(.headline)
                Spacer()
                Text(modeBadge)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
            }

            groupedContainer {
                HStack(spacing: 10) {
                    iconBadge(systemName: "link", color: .blue)
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(l10n.localized("gen.sync_displays_title"))
                            .font(.system(size: 13, weight: .medium))
                        Text(l10n.localized("gen.sync_displays_sub"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 10)
                    Toggle("", isOn: Binding(
                        get: { settings.syncAllDisplays },
                        set: { appState.setSyncAllDisplaysEnabled($0) }
                    ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)

                if settings.syncAllDisplays {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text(l10n.localized("gen.sync_items_label"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: true, vertical: false)

                            HStack(spacing: 5) {
                                syncItemPill(title: l10n.localized("gen.sync_item_brightness"), systemImage: "sun.max.fill", isOn: $settings.syncBrightness)
                                syncItemPill(title: l10n.localized("gen.sync_item_contrast"), systemImage: "circle.lefthalf.filled", isOn: $settings.syncContrast)
                                syncItemPill(title: l10n.localized("gen.sync_item_hdr"), systemImage: "sparkles", isOn: $settings.syncHDR)
                                if !appState.isMirrorModeActive {
                                    syncItemPill(title: l10n.localized("gen.sync_item_resolution"), systemImage: "aspectratio", isOn: $settings.syncResolution)
                                }
                            }

                            Spacer(minLength: 0)
                        }

                        if settings.syncResolution && !appState.isMirrorModeActive {
                            let isSameSpec = appState.allDisplaysHaveSameNativeResolution
                            HStack(spacing: 5) {
                                Image(systemName: isSameSpec ? "info.circle" : "exclamationmark.triangle")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(isSameSpec ? Color.secondary : Color.orange)
                                Text(l10n.localized(isSameSpec ? "gen.sync_res_same_hint" : "gen.sync_res_mixed_hint"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(isSameSpec ? Color.secondary : Color.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(.leading, 42)
                    .padding(.trailing, 11)
                    .padding(.top, 1)
                    .padding(.bottom, 9)
                }

                // Per-display sync participation rows (unchecking when only 2 remain automatically cancels sync)
                Divider().opacity(0.55).padding(.leading, 42)
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(l10n.localized("multi.members_title"))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(l10n.localized("multi.members_min_hint"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 11)
                    .padding(.top, 8)
                    .padding(.bottom, 4)

                    ForEach(Array(appState.displays.enumerated()), id: \.element.id) { idx, display in
                        if idx > 0 {
                            Divider().opacity(0.45).padding(.leading, 42)
                        }
                        let inGroup = appState.isDisplayInSyncGroup(display)
                        HStack(spacing: 10) {
                            iconBadge(
                                systemName: display.isBuiltin ? "laptopcomputer" : "display",
                                color: inGroup ? .blue : .gray
                            )

                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 5) {
                                    Text(settings.displayTitle(for: display))
                                        .font(.system(size: 12.5, weight: .medium))
                                        .lineLimit(1)
                                    if display.isMain {
                                        Text(l10n.localized("sidebar.main_badge"))
                                            .font(.system(size: 9.5, weight: .bold))
                                            .padding(.horizontal, 4.5)
                                            .padding(.vertical, 0.5)
                                            .background(Color.primary.opacity(0.08), in: Capsule())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                if let cur = display.currentMode {
                                    Text("\(cur.resolutionLabel) · \(cur.refreshLabel)")
                                        .font(.system(size: 11).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }

                            Spacer(minLength: 8)

                            Text(l10n.localized(inGroup ? "multi.member_synced" : "multi.member_independent"))
                                .font(.system(size: 11, weight: .medium))
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 7.5)
                                .padding(.vertical, 2)
                                .background(
                                    inGroup ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.06),
                                    in: Capsule()
                                )
                                .foregroundStyle(inGroup ? Color.accentColor : .secondary)

                            Toggle("", isOn: Binding(
                                get: { inGroup },
                                set: { included in
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        appState.setDisplayInSyncGroup(display, included: included)
                                    }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6.5)
                    }
                }
                .padding(.bottom, 3)

                if appState.isMirrorModeActive && !(settings.syncAllDisplays && settings.syncBrightness) {
                    Divider().opacity(0.55).padding(.leading, 42)
                    HStack(spacing: 10) {
                        iconBadge(systemName: "keyboard.fill", color: .indigo)
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text(l10n.localized("multi.mirror_primary_title"))
                                .font(.system(size: 13, weight: .medium))
                            Text(l10n.localized("multi.mirror_primary_sub"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 10)
                        let currentPrimary = appState.effectiveMirrorKeyboardPrimaryDisplay
                        NativeCapsuleMenu(
                            value: currentPrimary.map { settings.displayTitle(for: $0) } ?? "",
                            chevronName: "chevron.up.chevron.down",
                            height: 25,
                            cornerRadius: 7,
                            isCapsule: false,
                            fontSize: 12,
                            options: appState.displays.map { d in
                                NativeMenuOption(
                                    id: d.persistentKey,
                                    title: settings.displayTitle(for: d),
                                    isSelected: d.id == currentPrimary?.id
                                )
                            }
                        ) { chosenKey in
                            settings.mirrorKeyboardPrimaryKey = chosenKey
                        }
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Mirror Mode Resolution Note

    private var mirrorResolutionNoteCard: some View {
        HStack(spacing: 10) {
            Image(systemName: "rectangle.on.rectangle.angled")
                .font(.system(size: 15))
                .foregroundStyle(Color.accentColor)
            Text(l10n.localized("multi.mirror_res_note"))
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Card 2: Guaranteed Shared Resolutions (Exact Intersection)

    private var sharedResolutionsCard: some View {
        let modes = sharedModes
        let collapsedLimit = 6
        let visibleModes = showAllSharedModes ? modes : Array(modes.prefix(collapsedLimit))
        let hiddenCount = max(modes.count - collapsedLimit, 0)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Label(l10n.localized("multi.shared_title"), systemImage: "display.2")
                            .font(.headline)
                        Text(l10n.localized("multi.shared_count_fmt", modes.count))
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                            .foregroundStyle(Color.accentColor)
                    }
                    Text(l10n.localized("multi.shared_sub"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    Text(l10n.localized("filter.only_hidpi"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                    Toggle("", isOn: $onlyHiDPI)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }

            if visibleModes.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "rectangle.on.rectangle.slash")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                    Text(l10n.localized("multi.shared_empty"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(colorScheme == .dark ? Color.white.opacity(0.045) : Color.white.opacity(0.76))
                )
            } else {
                groupedContainer {
                    ForEach(Array(visibleModes.enumerated()), id: \.element.id) { idx, item in
                        if idx > 0 {
                            Divider().opacity(0.55).padding(.leading, 12)
                        }
                        HStack(spacing: 8) {
                            Text(item.resolutionLabel)
                                .font(.system(size: 13.5, weight: item.isAllCurrent ? .semibold : .medium).monospacedDigit())
                                .foregroundStyle(item.isAllCurrent ? Color.accentColor : .primary)
                                .fixedSize(horizontal: true, vertical: false)

                            if item.isHiDPI {
                                Text("HiDPI")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Color.accentColor.opacity(0.13), in: Capsule())
                                    .foregroundStyle(Color.accentColor)
                            }

                            HStack(spacing: 3) {
                                Image(systemName: "link")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(l10n.localized("multi.shared_badge"))
                                    .font(.system(size: 10.5, weight: .medium))
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 1.5)
                            .background(Color.green.opacity(colorScheme == .dark ? 0.18 : 0.12), in: Capsule())
                            .foregroundStyle(.green)

                            Spacer(minLength: 6)

                            Text(item.refreshSummary)
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: true, vertical: false)

                            if item.isAllCurrent {
                                HStack(spacing: 4) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 12))
                                    Text(l10n.localized("multi.all_current"))
                                        .font(.system(size: 12, weight: .semibold))
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 9)
                                .frame(height: 25)
                            } else {
                                NanoActionButton(
                                    l10n.localized("multi.switch_all"),
                                    role: .secondary,
                                    height: 25,
                                    disabled: appState.isSwitchingMode
                                ) {
                                    appState.switchAllDisplaysToSharedResolution(
                                        width: item.width,
                                        height: item.height,
                                        isHiDPI: item.isHiDPI
                                    )
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7.5)
                        .background(item.isAllCurrent ? Color.accentColor.opacity(colorScheme == .dark ? 0.12 : 0.06) : Color.clear)
                    }
                }

                if hiddenCount > 0 {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            showAllSharedModes.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: showAllSharedModes ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                            Text(
                                showAllSharedModes
                                    ? l10n.localized("multi.fold_collapse_fmt", hiddenCount)
                                    : l10n.localized("multi.fold_expand_fmt", hiddenCount)
                            )
                            .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(Color.accentColor)
                        .padding(.top, 2)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Card 3: Cross-Display Quick Resolution Diff & 1-Click HiDPI Alignment

    private var quickDiffAlignmentCard: some View {
        let diffs = quickDiffItems
        let selectable = selectableDiffs
        let selectedCount = selectable.filter { selectedDiffIDs.contains($0.id) }.count
        let hasPendingReload = hasAppliedRestartNotice || diffs.contains(where: \.alreadyPendingReload)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Label(l10n.localized("multi.diff_title"), systemImage: "checklist")
                        .font(.headline)
                    Text(l10n.localized("multi.diff_sub"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                if diffs.isEmpty {
                    Text(l10n.localized("multi.diff_aligned_badge"))
                        .font(.system(size: 11, weight: .semibold))
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.green.opacity(0.14), in: Capsule())
                        .foregroundStyle(.green)
                } else {
                    Text(l10n.localized("multi.diff_count_badge_fmt", diffs.count))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                        .foregroundStyle(.orange)
                }
            }

            if diffs.isEmpty {
                groupedContainer {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(l10n.localized("multi.diff_all_matched_title"))
                                .font(.system(size: 13, weight: .medium))
                            Text(l10n.localized("multi.diff_all_matched_sub"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        if !(settings.syncAllDisplays && settings.syncResolution) {
                            NanoActionButton(l10n.localized("multi.diff_confirm_enable"), role: .primary, height: 26) {
                                settings.syncAllDisplays = true
                                settings.syncResolution = true
                                appState.showBanner(l10n.localized("multi.diff_enabled_banner"), isError: false)
                            }
                        } else {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 12))
                                Text(l10n.localized("multi.diff_ready_pill"))
                                    .font(.system(size: 12, weight: .semibold))
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .foregroundStyle(.green)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(Color.green.opacity(0.12), in: Capsule())
                        }
                    }
                    .padding(12)
                }
            } else {
                groupedContainer {
                    ForEach(Array(diffs.enumerated()), id: \.element.id) { idx, item in
                        if idx > 0 {
                            Divider().opacity(0.55).padding(.leading, 38)
                        }
                        diffItemRow(item)
                    }
                }

                if !selectable.isEmpty {
                    HStack(spacing: 8) {
                        if selectable.count > 1 {
                            let allSelected = (selectedCount == selectable.count)
                            NanoActionButton(
                                l10n.localized(allSelected ? "multi.deselect_all" : "multi.select_all"),
                                role: .secondary,
                                height: 26
                            ) {
                                if allSelected {
                                    selectedDiffIDs.removeAll()
                                } else {
                                    selectedDiffIDs = Set(selectable.map(\.id))
                                }
                            }
                        }

                        Text(l10n.localized("multi.diff_password_hint"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)

                        Spacer(minLength: 8)

                        NanoActionButton(
                            isApplyingDiff
                                ? l10n.localized("hidpi.apply.applying")
                                : l10n.localized("multi.diff_apply_fmt", selectedCount),
                            systemImage: isApplyingDiff ? nil : "checkmark.shield.fill",
                            role: .primary,
                            height: 26,
                            disabled: isApplyingDiff || selectedCount == 0
                        ) {
                            let chosen = selectable.filter { selectedDiffIDs.contains($0.id) }
                            isApplyingDiff = true
                            appState.applyMultiDisplayHiDPIDiff(chosen) { result in
                                isApplyingDiff = false
                                if case .success(let count) = result, count > 0 {
                                    hasAppliedRestartNotice = true
                                    settings.syncAllDisplays = true
                                    settings.syncResolution = true
                                }
                            }
                        }
                    }
                }
            }

            if hasPendingReload {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.orange)
                    Text(l10n.localized("multi.diff_restart_notice"))
                        .font(.system(size: 12))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                }
                .padding(10)
                .background(Color.orange.opacity(colorScheme == .dark ? 0.16 : 0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75)
                )
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func diffItemRow(_ item: AppState.MissingQuickHiDPIDiffItem) -> some View {
        let canToggle = item.isCompatible && !item.alreadyPendingReload
        let isChecked = canToggle && selectedDiffIDs.contains(item.id)

        return Button {
            guard canToggle else { return }
            if isChecked {
                selectedDiffIDs.remove(item.id)
            } else {
                selectedDiffIDs.insert(item.id)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: canToggle ? (isChecked ? "checkmark.square.fill" : "square") : (item.alreadyPendingReload ? "clock.fill" : "nosign"))
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(
                        canToggle
                            ? (isChecked ? Color.accentColor : Color.secondary)
                            : (item.alreadyPendingReload ? Color.orange : Color.secondary.opacity(0.6))
                    )
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(l10n.localized("multi.diff_for_display_fmt", item.targetDisplayName))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(canToggle ? .primary : .secondary)
                        Text(item.resolutionLabel)
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .foregroundStyle(canToggle ? .primary : .secondary)
                        if item.isHiDPI {
                            Text("HiDPI")
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(canToggle ? 0.13 : 0.07), in: Capsule())
                                .foregroundStyle(canToggle ? Color.accentColor : Color.secondary)
                        }
                    }

                    Text(l10n.localized("multi.diff_from_display_fmt", item.sourceDisplayName))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                if item.alreadyPendingReload {
                    Text(l10n.localized("hidpi.badge.pending"))
                        .font(.system(size: 11, weight: .medium))
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 2.5)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                        .foregroundStyle(.orange)
                } else if !item.isCompatible {
                    Text(l10n.localized("multi.diff_incompatible"))
                        .font(.system(size: 11, weight: .medium))
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 2.5)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canToggle)
    }

    // MARK: - Shared Primitives

    private func syncItemPill(title: String, systemImage: String, isOn: Binding<Bool>) -> some View {
        let active = isOn.wrappedValue
        return Button {
            isOn.wrappedValue.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: active ? "checkmark" : systemImage)
                    .font(.system(size: 9.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(active ? Color.accentColor : Color.secondary)
            .padding(.horizontal, 8.5)
            .frame(height: 23)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        active
                            ? Color.accentColor.opacity(colorScheme == .dark ? 0.24 : 0.13)
                            : Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.045)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        active
                            ? Color.accentColor.opacity(colorScheme == .dark ? 0.45 : 0.30)
                            : Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.09),
                        lineWidth: 0.75
                    )
            )
        }
        .buttonStyle(.plain)
    }

    private func groupedContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            content()
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(colorScheme == .dark ? Color.white.opacity(0.045) : Color.white.opacity(0.76))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06), lineWidth: 0.75)
        )
    }

    private func iconBadge(systemName: String, color: Color) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 22, height: 22)
            .background(color.opacity(colorScheme == .dark ? 0.20 : 0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private var cardBg: Color {
        colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.04)
    }
}
