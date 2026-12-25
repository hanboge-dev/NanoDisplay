import SwiftUI
import CoreGraphics

enum SidebarItem: Hashable {
    case display(CGDirectDisplayID)
    case sound
    case general
}

struct MainSettingsWindow: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: AppSettings
    @ObservedObject private var mediaKeys = MediaKeyController.shared
    @State private var selection: SidebarItem? = nil

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 230, max: 260)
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
        .frame(minWidth: 840, minHeight: 580)
        .onAppear {
            if selection == nil {
                if let first = appState.selectedDisplay ?? appState.displays.first {
                    selection = .display(first.id)
                } else {
                    selection = .sound
                }
            }
        }
        .onChange(of: appState.displays) { _, fresh in
            if case .display(let id) = selection, !fresh.contains(where: { $0.id == id }) {
                if let first = fresh.first {
                    selection = .display(first.id)
                } else {
                    selection = .sound
                }
            }
        }
    }

    private var sidebar: some View {
        List(selection: $selection) {
            Section("已连接显示器") {
                if appState.displays.isEmpty {
                    Text("未检测到显示器")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                } else {
                    ForEach(appState.displays) { display in
                        let isSelected = (selection == .display(display.id))
                        HStack(spacing: 10) {
                            sidebarIconBadge(
                                systemName: display.isBuiltin ? "laptopcomputer" : "display",
                                topColor: Color(red: 0.40, green: 0.54, blue: 0.69),
                                bottomColor: Color(red: 0.29, green: 0.43, blue: 0.58),
                                isSelected: isSelected
                            )

                            VStack(alignment: .leading, spacing: 1.5) {
                                HStack(spacing: 5) {
                                    Text(settings.displayTitle(for: display))
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    if appState.displays.count > 1 && display.isMain {
                                        Text("主")
                                            .font(.system(size: 9, weight: .bold))
                                            .fixedSize(horizontal: true, vertical: false)
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 0.5)
                                            .background(
                                                isSelected ? Color.white.opacity(0.24) : Color.primary.opacity(0.10),
                                                in: Capsule()
                                            )
                                            .foregroundStyle(isSelected ? .white : .secondary)
                                    }
                                }
                                if let cur = display.currentMode {
                                    Text("\(cur.resolutionLabel) · \(cur.refreshLabel)")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(isSelected ? Color.white.opacity(0.84) : .secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                        .padding(.vertical, 3)
                        .tag(SidebarItem.display(display.id))
                    }
                }
            }

            Section("通用") {
                let soundSelected = (selection == .sound)
                HStack(spacing: 10) {
                    sidebarIconBadge(
                        systemName: "speaker.wave.2.fill",
                        topColor: Color(red: 0.36, green: 0.65, blue: 0.59),
                        bottomColor: Color(red: 0.26, green: 0.54, blue: 0.48),
                        isSelected: soundSelected
                    )
                    Text("声音")
                        .font(.subheadline.weight(soundSelected ? .medium : .regular))
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.vertical, 2)
                .tag(SidebarItem.sound)

                let generalSelected = (selection == .general)
                HStack(spacing: 10) {
                    sidebarIconBadge(
                        systemName: "gearshape.fill",
                        topColor: Color(red: 0.49, green: 0.53, blue: 0.58),
                        bottomColor: Color(red: 0.37, green: 0.40, blue: 0.45),
                        isSelected: generalSelected
                    )
                    Text("偏好设置")
                        .font(.subheadline.weight(generalSelected ? .medium : .regular))
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.vertical, 2)
                .tag(SidebarItem.general)
            }
        }
        .listStyle(.sidebar)
    }

    private func sidebarIconBadge(
        systemName: String,
        topColor: Color,
        bottomColor: Color,
        isSelected: Bool
    ) -> some View {
        // Crisp flat minimal icon (muted neutral when unselected, clean pure white inversion when selected)
        Image(systemName: systemName)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.62))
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
        case .sound:
            SoundTabView(appState: appState, settings: settings)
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
            Image(systemName: "keyboard.badge.ellipsis")
                .foregroundStyle(Color.accentColor)
            Text("开启系统键盘控制权限后，即可直接用键盘按键调节外接屏幕音量与亮度")
                .font(.caption)
            Spacer()
            Button {
                mediaKeys.openAccessibilitySettings()
            } label: {
                Text("前往系统设置开启").fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(Color.accentColor.opacity(0.10))
    }

    private var emptyDisplayView: some View {
        VStack(spacing: 12) {
            Image(systemName: "display.trianglebadge.exclamationmark")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
            Text("未检测到在线显示器")
                .font(.headline)
            Button {
                appState.refreshDisplays(readDDC: true)
            } label: {
                Text("重新扫描").fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private var revertHeaderBar: some View {
        HStack {
            Image(systemName: "clock.arrow.circlepath")
                .foregroundStyle(.orange)
            Text("分辨率已切换，\(appState.revertCountdownSeconds) 秒后将自动恢复原分辨率")
                .font(.subheadline)
            Spacer()
            Button {
                appState.revertPendingModeSwitch()
            } label: {
                Text("恢复原分辨率").fixedSize(horizontal: true, vertical: false)
            }
            Button {
                appState.confirmPendingModeSwitch()
            } label: {
                Text("保留新设置").fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.orange.opacity(0.14))
    }

    private func toastBar(message: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "xmark.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? .red : .green)
            Text(message)
                .font(.caption)
            Spacer()
            Button {
                appState.statusBanner = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background((isError ? Color.red : Color.green).opacity(0.12))
    }
}
