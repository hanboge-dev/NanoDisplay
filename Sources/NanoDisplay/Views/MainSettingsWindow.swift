import SwiftUI
import CoreGraphics

extension Notification.Name {
    static let nanoDisplayOpenGeneralSettings = Notification.Name("nanoDisplayOpenGeneralSettings")
    static let nanoDisplayOpenUpdatesTab = Notification.Name("nanoDisplayOpenUpdatesTab")
    static let nanoDisplayOpenMultiDisplayTab = Notification.Name("nanoDisplayOpenMultiDisplayTab")
}

enum SidebarItem: Hashable {
    case display(CGDirectDisplayID)
    case multiDisplay
    case sound
    case feedback
    case updates
    case general
}

struct MainSettingsWindow: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: AppSettings
    @ObservedObject private var mediaKeys = MediaKeyController.shared
    @ObservedObject private var updater = UpdateManager.shared
    @ObservedObject private var diagnostics = DiagnosticsManager.shared
    @ObservedObject private var l10n = LocalizationManager.shared
    @State private var selection: SidebarItem? = nil
    @State private var hoveredFooterItem: SidebarItem? = nil

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 204, ideal: 216, max: 244)
        } detail: {
            VStack(spacing: 0) {
                if !mediaKeys.isAccessibilityGranted {
                    permissionTopBar
                }
                if appState.pendingRevertDisplayID != nil {
                    revertHeaderBar
                }
                if let banner = appState.statusBanner {
                    toastBar(message: banner.message, isError: banner.isError)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                detailContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.85), value: appState.statusBanner?.message)
        }
        .frame(minWidth: 780, minHeight: 540)
        .onAppear {
            if updater.shouldFocusUpdateSection {
                selection = .updates
                updater.shouldFocusUpdateSection = false
            } else if updater.shouldOpenGeneralForPostUpgrade {
                selection = .general
                updater.shouldOpenGeneralForPostUpgrade = false
            } else if selection == nil {
                if let first = appState.selectedDisplay ?? appState.displays.first {
                    selection = .display(first.id)
                } else {
                    selection = .sound
                }
            }
        }
        .onChange(of: updater.shouldFocusUpdateSection) { _, shouldFocus in
            if shouldFocus {
                selection = .updates
                updater.shouldFocusUpdateSection = false
            }
        }
        .onChange(of: appState.displays) { _, fresh in
            if case .display(let id) = selection, !fresh.contains(where: { $0.id == id }) {
                if let first = fresh.first {
                    selection = .display(first.id)
                } else {
                    selection = .sound
                }
            } else if selection == .multiDisplay, fresh.count <= 1 {
                if let first = fresh.first {
                    selection = .display(first.id)
                } else {
                    selection = .sound
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nanoDisplayOpenGeneralSettings)) { _ in
            selection = .general
        }
        .onReceive(NotificationCenter.default.publisher(for: .nanoDisplayOpenUpdatesTab)) { _ in
            selection = .updates
        }
        .onReceive(NotificationCenter.default.publisher(for: .nanoDisplayOpenMultiDisplayTab)) { _ in
            if appState.displays.count > 1 {
                selection = .multiDisplay
            }
        }
    }

    private var hasPendingUpdateBadge: Bool {
        switch updater.state {
        case .available, .paused, .readyToInstall:
            return true
        default:
            return false
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                if appState.displays.count > 1 {
                    sidebarMultiDisplayRow
                        .padding(.bottom, 8)
                }

                sidebarSectionHeader(l10n.localized("sidebar.connected_displays"))

                if appState.displays.isEmpty {
                    Text(l10n.localized("sidebar.no_display"))
                        .foregroundStyle(.secondary)
                        .font(.callout)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                } else {
                    ForEach(appState.displays) { display in
                        sidebarDisplayRow(display)
                    }
                }

                sidebarSectionHeader(l10n.localized("sidebar.general_section"))
                    .padding(.top, 10)

                sidebarFooterRow(
                    item: .sound,
                    icon: "speaker.wave.2.fill",
                    title: l10n.localized("sidebar.sound"),
                    badgeText: nil,
                    showAlertDot: false
                )

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.top, 10)
            .padding(.bottom, 10)

            Divider()
                .opacity(0.55)
                .padding(.horizontal, 12)

            // Pinned bottom-left utility navigation: 问题反馈 -> 更新 -> 设置
            VStack(spacing: 2) {
                sidebarFooterRow(
                    item: .feedback,
                    icon: "stethoscope",
                    title: l10n.localized("sidebar.feedback"),
                    badgeText: nil,
                    showAlertDot: diagnostics.hasUnreadDiagnosticAlert
                )

                sidebarFooterRow(
                    item: .updates,
                    icon: "arrow.down.circle",
                    title: l10n.localized("sidebar.updates"),
                    badgeText: hasPendingUpdateBadge ? l10n.localized("sidebar.update_badge_new") : nil,
                    showAlertDot: false
                )

                sidebarFooterRow(
                    item: .general,
                    icon: "gearshape.fill",
                    title: l10n.localized("sidebar.preferences"),
                    badgeText: nil,
                    showAlertDot: false
                )
            }
            .padding(.horizontal, 9)
            .padding(.top, 6)
            .padding(.bottom, 10)
        }
    }

    private func sidebarSectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 9)
            .padding(.top, 4)
            .padding(.bottom, 3)
    }

    private var sidebarMultiDisplayRow: some View {
        let isSelected = (selection == .multiDisplay)
        let isHovered = (hoveredFooterItem == .multiDisplay)
        let syncedCount = appState.activeSyncDisplays.count

        return Button {
            selection = .multiDisplay
        } label: {
            HStack(spacing: 9) {
                sidebarIconBadge(systemName: "rectangle.2.swap", isSelected: isSelected)
                Text(l10n.localized("sidebar.multi_display"))
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 4)
                if syncedCount >= 2 {
                    Text("\(syncedCount)")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(
                            isSelected ? Color.white.opacity(0.24) : Color.accentColor.opacity(0.14),
                            in: Capsule()
                        )
                        .foregroundStyle(isSelected ? Color.white : Color.accentColor)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    .fill(
                        isSelected
                            ? Color.accentColor
                            : (isHovered ? Color.primary.opacity(0.06) : Color.clear)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredFooterItem = hovering ? .multiDisplay : (hoveredFooterItem == .multiDisplay ? nil : hoveredFooterItem)
        }
    }

    private func sidebarDisplayRow(_ display: DisplayInfo) -> some View {
        let item = SidebarItem.display(display.id)
        let isSelected = (selection == item)
        let isHovered = (hoveredFooterItem == item)

        return Button {
            selection = item
        } label: {
            HStack(spacing: 10) {
                sidebarIconBadge(
                    systemName: display.isBuiltin ? "laptopcomputer" : "display",
                    isSelected: isSelected
                )

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 5) {
                        Text(settings.displayTitle(for: display))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                            .lineLimit(1)
                        if appState.displays.count > 1 && display.isMain {
                            Text(l10n.localized("sidebar.main_badge"))
                                .font(.system(size: 9.5, weight: .bold))
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 0.5)
                                .background(
                                    isSelected ? Color.white.opacity(0.24) : Color.primary.opacity(0.10),
                                    in: Capsule()
                                )
                                .foregroundStyle(isSelected ? .white : .secondary)
                        }
                        if appState.displays.count > 1 && display.isMirrored {
                            Text(l10n.localized("sidebar.mirror_badge"))
                                .font(.system(size: 9.5, weight: .semibold))
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 0.5)
                                .background(
                                    isSelected ? Color.white.opacity(0.24) : Color.accentColor.opacity(0.13),
                                    in: Capsule()
                                )
                                .foregroundStyle(isSelected ? .white : Color.accentColor)
                        }
                    }
                    if let cur = display.currentMode {
                        Text("\(cur.resolutionLabel) · \(cur.refreshLabel)")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(isSelected ? Color.white.opacity(0.86) : .secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    .fill(
                        isSelected
                            ? Color.accentColor
                            : (isHovered ? Color.primary.opacity(0.06) : Color.clear)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredFooterItem = hovering ? item : (hoveredFooterItem == item ? nil : hoveredFooterItem)
        }
    }

    private func sidebarFooterRow(
        item: SidebarItem,
        icon: String,
        title: String,
        badgeText: String?,
        showAlertDot: Bool
    ) -> some View {
        let isSelected = (selection == item)
        let isHovered = (hoveredFooterItem == item)

        return Button {
            selection = item
        } label: {
            HStack(spacing: 9) {
                sidebarIconBadge(systemName: icon, isSelected: isSelected)
                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                    .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: 4)

                if let badgeText {
                    Text(badgeText)
                        .font(.system(size: 9.5, weight: .semibold))
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(
                            isSelected ? Color.white.opacity(0.24) : Color.accentColor.opacity(0.15),
                            in: Capsule()
                        )
                        .foregroundStyle(isSelected ? Color.white : Color.accentColor)
                } else if showAlertDot {
                    Circle()
                        .fill(isSelected ? Color.white.opacity(0.85) : Color.orange)
                        .frame(width: 6.5, height: 6.5)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    .fill(
                        isSelected
                            ? Color.accentColor
                            : (isHovered ? Color.primary.opacity(0.06) : Color.clear)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredFooterItem = hovering ? item : (hoveredFooterItem == item ? nil : hoveredFooterItem)
        }
    }

    private func sidebarIconBadge(
        systemName: String,
        isSelected: Bool
    ) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.65))
            .frame(width: 20, height: 20, alignment: .center)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch selection {
        case .display(let id):
            if let display = appState.displays.first(where: { $0.id == id }) {
                ResolutionTabView(appState: appState, settings: settings, display: display)
            } else {
                emptyDisplayView
            }
        case .multiDisplay:
            MultiDisplaySyncTabView(appState: appState, settings: settings)
        case .sound:
            SoundTabView(appState: appState, settings: settings)
        case .feedback:
            FeedbackTabView(appState: appState)
        case .updates:
            UpdateTabView(appState: appState, settings: settings)
        case .general:
            GeneralTabView(appState: appState, settings: settings)
        case nil:
            if let first = appState.displays.first {
                ResolutionTabView(appState: appState, settings: settings, display: first)
            } else {
                SoundTabView(appState: appState, settings: settings)
            }
        }
    }

    private var permissionTopBar: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 22, height: 22)

            Text(
                updater.needsPostUpgradeAccessibilityReauth
                    ? l10n.localized("perm.banner.reauth", DiagnosticsManager.shortVersion)
                    : l10n.localized("perm.banner.guide")
            )
            .font(.system(size: 13))

            Spacer(minLength: 6)

            if updater.needsPostUpgradeAccessibilityReauth {
                NanoActionButton(l10n.localized("perm.banner.reset_btn"), role: .primary, height: 25) {
                    mediaKeys.resetStalePermissionAndOpenSettings()
                }
            } else {
                NanoActionButton(l10n.localized("perm.banner.open_btn"), role: .primary, height: 25) {
                    mediaKeys.openAccessibilitySettings()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background((updater.needsPostUpgradeAccessibilityReauth ? Color.orange : Color.accentColor).opacity(0.11))
    }

    private var emptyDisplayView: some View {
        VStack(spacing: 12) {
            Image(systemName: "display.trianglebadge.exclamationmark")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
            Text(l10n.localized("empty.no_online_display"))
                .font(.headline)
            NanoActionButton(l10n.localized("empty.rescan"), systemImage: "arrow.clockwise", role: .secondary, height: 26) {
                appState.refreshDisplays(readDDC: true)
            }
        }
    }

    private var revertHeaderBar: some View {
        HStack {
            Image(systemName: "clock.arrow.circlepath")
                .foregroundStyle(.orange)
            Text(l10n.localized("revert.banner.text", appState.revertCountdownSeconds))
                .font(.body)
            Spacer()
            NanoActionButton(l10n.localized("revert.banner.revert"), role: .secondary, height: 25) {
                appState.revertPendingModeSwitch()
            }
            NanoActionButton(l10n.localized("revert.banner.keep"), role: .primary, height: 25) {
                appState.confirmPendingModeSwitch()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.orange.opacity(0.14))
    }

    private func toastBar(message: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "xmark.circle.fill" : "checkmark.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(isError ? .red : .green)
            Text(message)
                .font(.system(size: 13))
            Spacer()
            Button {
                appState.statusBanner = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background((isError ? Color.red : Color.green).opacity(0.12))
    }
}
