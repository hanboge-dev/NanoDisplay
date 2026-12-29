import SwiftUI

/// Pure Settings page (Keyboard Shortcuts, General & Appearance including Language, and Menu Bar Items).
/// Updates and Feedback & Diagnostics live in their own dedicated bottom-left sidebar tabs.
struct GeneralTabView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: AppSettings
    @ObservedObject private var mediaKeys = MediaKeyController.shared
    @ObservedObject private var l10n = LocalizationManager.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                keyboardControlCard
                appBehaviorCard
                menuBarCustomizeCard
            }
            .padding(18)
        }
        .onAppear {
            mediaKeys.refreshPermissionStatus()
        }
    }

    // MARK: - Keyboard Shortcuts Card

    private var keyboardControlCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(
                    appState.displays.count > 1
                        ? l10n.localized("gen.keyboard_multi_title")
                        : l10n.localized("gen.keyboard_title"),
                    systemImage: "keyboard"
                )
                .font(.headline)
                Spacer()
                HStack(spacing: 6) {
                    Circle()
                        .fill(mediaKeys.isTapActive ? Color.green : Color.orange)
                        .frame(width: 7.5, height: 7.5)
                    Text(mediaKeys.isTapActive ? l10n.localized("gen.status.ready") : l10n.localized("gen.status.waiting"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(mediaKeys.isTapActive ? Color.green : Color.orange)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background((mediaKeys.isTapActive ? Color.green : Color.orange).opacity(0.12), in: Capsule())
            }

            groupedContainer {
                if appState.displays.count > 1 {
                    settingsSwitchRow(
                        icon: "rectangle.2.swap",
                        iconColor: .blue,
                        title: l10n.localized("gen.sync_displays_title"),
                        subtitle: l10n.localized("gen.sync_displays_sub"),
                        isOn: Binding(
                            get: { settings.syncAllDisplays },
                            set: { appState.setSyncAllDisplaysEnabled($0) }
                        )
                    )
                    if settings.syncAllDisplays {
                        syncItemsSelectorRow
                    }
                    rowDivider
                }
                settingsSwitchRow(
                    icon: "speaker.wave.2.fill",
                    iconColor: .pink,
                    title: l10n.localized("gen.vol_key_title"),
                    subtitle: l10n.localized("gen.vol_key_sub"),
                    isOn: $settings.enableVolumeKeyControl
                )
                rowDivider
                settingsSwitchRow(
                    icon: "sun.max.fill",
                    iconColor: .orange,
                    title: l10n.localized("gen.bri_key_title"),
                    subtitle: l10n.localized("gen.bri_key_sub"),
                    isOn: $settings.enableSDRBrightnessKeyControl
                )
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var syncItemsSelectorRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(l10n.localized("gen.sync_items_label"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)

                HStack(spacing: 5) {
                    syncItemPill(
                        title: l10n.localized("gen.sync_item_brightness"),
                        systemImage: "sun.max.fill",
                        isOn: $settings.syncBrightness
                    )
                    syncItemPill(
                        title: l10n.localized("gen.sync_item_contrast"),
                        systemImage: "circle.lefthalf.filled",
                        isOn: $settings.syncContrast
                    )
                    syncItemPill(
                        title: l10n.localized("gen.sync_item_hdr"),
                        systemImage: "sparkles",
                        isOn: $settings.syncHDR
                    )
                    syncItemPill(
                        title: l10n.localized("gen.sync_item_resolution"),
                        systemImage: "aspectratio",
                        isOn: $settings.syncResolution
                    )
                }

                Spacer(minLength: 0)
            }

            if settings.syncResolution {
                let isSameSpec = appState.allDisplaysHaveSameNativeResolution
                HStack(spacing: 6) {
                    Image(systemName: isSameSpec ? "info.circle" : "exclamationmark.triangle")
                        .font(.system(size: 10.5))
                        .foregroundStyle(isSameSpec ? Color.secondary : Color.orange)
                    Text(l10n.localized(isSameSpec ? "gen.sync_res_same_hint" : "gen.sync_res_mixed_hint"))
                        .font(.system(size: 11))
                        .foregroundStyle(isSameSpec ? Color.secondary : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button {
                        NotificationCenter.default.post(name: .nanoDisplayOpenMultiDisplayTab, object: nil)
                    } label: {
                        HStack(spacing: 3) {
                            Text(l10n.localized("sidebar.multi_display"))
                                .font(.system(size: 11, weight: .semibold))
                                .fixedSize(horizontal: true, vertical: false)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.11), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.leading, 42)
        .padding(.trailing, 11)
        .padding(.top, 1)
        .padding(.bottom, 9)
    }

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

    // MARK: - General & Appearance Card

    private var appBehaviorCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(l10n.localized("gen.general_title"), systemImage: "gearshape.fill")
                .font(.headline)

            groupedContainer {
                settingsCustomRow(
                    icon: "globe",
                    iconColor: .indigo,
                    title: l10n.localized("lang.section_title"),
                    subtitle: l10n.localized("lang.section_subtitle")
                ) {
                    languageSelectorMenu
                }
                rowDivider

                settingsSwitchRow(
                    icon: "power.circle.fill",
                    iconColor: .green,
                    title: l10n.localized("gen.launch_login_title"),
                    subtitle: l10n.localized("gen.launch_login_sub"),
                    isOn: Binding(
                        get: { settings.launchAtLogin },
                        set: { newValue in
                            if let err = settings.setLaunchAtLogin(newValue) {
                                appState.showBanner(err, isError: true)
                            } else {
                                appState.showBanner(newValue ? "已开启开机自启" : "已关闭开机自启", isError: false)
                            }
                        }
                    )
                )
                rowDivider

                settingsSwitchRow(
                    icon: "menubar.rectangle",
                    iconColor: .blue,
                    title: l10n.localized("gen.menubar_icon_title"),
                    subtitle: l10n.localized("gen.menubar_icon_sub"),
                    isOn: $settings.showMenuBarIcon
                )
                rowDivider

                settingsSwitchRow(
                    icon: "moon.fill",
                    iconColor: .purple,
                    title: l10n.localized("gen.deep_dim_title"),
                    subtitle: l10n.localized("gen.deep_dim_sub"),
                    isOn: Binding(
                        get: { settings.enableDeepDimming },
                        set: { newValue in
                            settings.enableDeepDimming = newValue
                            appState.handleDeepDimmingSettingChanged()
                            appState.showBanner(
                                newValue ? "已开启深度变暗：亮度拉到 0% 可全黑，按亮度+键即可恢复" : "已关闭深度变暗",
                                isError: false
                            )
                        }
                    )
                )
                rowDivider

                settingsSwitchRow(
                    icon: "shield.checkered",
                    iconColor: .teal,
                    title: l10n.localized("gen.confirm_switch_title"),
                    subtitle: l10n.localized("gen.confirm_switch_sub"),
                    isOn: $settings.confirmModeSwitch
                )
                rowDivider

                settingsCustomRow(
                    icon: "rectangle.inset.filled.on.rectangle",
                    iconColor: .cyan,
                    title: l10n.localized("gen.osd_style_title"),
                    subtitle: l10n.localized("gen.osd_style_sub")
                ) {
                    HStack(spacing: 7) {
                        NanoSegmentedControl(
                            options: OSDStyle.allCases,
                            selection: $settings.osdStyle,
                            title: { $0.label },
                            height: 25,
                            fontSize: 11.5
                        )

                        NanoActionButton(
                            l10n.localized("gen.preview"),
                            role: .secondary,
                            height: 25,
                            disabled: settings.osdStyle == .off
                        ) {
                            OSDWindowController.shared.previewOSD()
                        }
                    }
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var languageSelectorMenu: some View {
        let currentValue: String = {
            if l10n.selectedLanguage == .system {
                return l10n.localized("lang.follow_system_with_resolved", l10n.resolvedLanguage.shortNativeName)
            }
            return l10n.selectedLanguage.nativeDisplayName
        }()

        let options: [NativeMenuOption] = [
            NativeMenuOption(
                id: AppLanguage.system.rawValue,
                title: l10n.localized("lang.follow_system_with_resolved", AppLanguage.resolveSystemLanguage().shortNativeName),
                isSelected: l10n.selectedLanguage == .system
            ),
            NativeMenuOption(
                id: AppLanguage.zhHans.rawValue,
                title: "简体中文",
                isSelected: l10n.selectedLanguage == .zhHans,
                isDividerBefore: true
            ),
            NativeMenuOption(
                id: AppLanguage.zhHant.rawValue,
                title: "繁體中文",
                isSelected: l10n.selectedLanguage == .zhHant
            ),
            NativeMenuOption(
                id: AppLanguage.en.rawValue,
                title: "English",
                isSelected: l10n.selectedLanguage == .en
            ),
            NativeMenuOption(
                id: AppLanguage.ja.rawValue,
                title: "日本語",
                isSelected: l10n.selectedLanguage == .ja
            )
        ]

        return NativeCapsuleMenu(
            value: currentValue,
            chevronName: "chevron.up.chevron.down",
            height: 25,
            cornerRadius: 7,
            isCapsule: false,
            isHighlighted: false,
            fontSize: 12,
            options: options
        ) { selectedID in
            if let lang = AppLanguage(rawValue: selectedID) {
                l10n.selectedLanguage = lang
            }
        }
    }

    // MARK: - Menu Bar Items Card

    private var menuBarCustomizeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(l10n.localized("gen.menubar_items_title"), systemImage: "slider.horizontal.3")
                .font(.headline)

            groupedContainer {
                settingsSwitchRow(
                    icon: "speaker.wave.2",
                    iconColor: .blue,
                    title: l10n.localized("gen.show_vol_title"),
                    subtitle: nil,
                    isOn: $settings.showVolumeInMenuBar
                )
                rowDivider
                settingsSwitchRow(
                    icon: "circle.lefthalf.filled",
                    iconColor: .gray,
                    title: l10n.localized("gen.show_contrast_title"),
                    subtitle: l10n.localized("gen.show_contrast_sub"),
                    isOn: $settings.showContrastInMenuBar
                )
                rowDivider
                settingsSwitchRow(
                    icon: "cable.connector",
                    iconColor: .orange,
                    title: l10n.localized("gen.show_input_title"),
                    subtitle: nil,
                    isOn: $settings.showInputSourceInMenuBar
                )
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Apple System Settings Row Primitives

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

    private var rowDivider: some View {
        Divider()
            .opacity(0.55)
            .padding(.leading, 42)
    }

    private func iconBadge(systemName: String, color: Color) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 22, height: 22)
            .background(color.opacity(colorScheme == .dark ? 0.20 : 0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func settingsSwitchRow(
        icon: String,
        iconColor: Color,
        title: String,
        subtitle: String?,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(spacing: 10) {
            iconBadge(systemName: icon, color: iconColor)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 10)

            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7.5)
    }

    private func settingsCustomRow<Trailing: View>(
        icon: String,
        iconColor: Color,
        title: String,
        subtitle: String?,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 10) {
            iconBadge(systemName: icon, color: iconColor)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 10)

            trailing()
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7.5)
    }

    private var cardBg: Color {
        colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.04)
    }
}
