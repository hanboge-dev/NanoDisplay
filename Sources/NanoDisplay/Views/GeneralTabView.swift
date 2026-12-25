import SwiftUI

struct GeneralTabView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: AppSettings
    @ObservedObject private var mediaKeys = MediaKeyController.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                keyboardControlCard
                appBehaviorCard
                menuBarCustomizeCard
            }
            .padding(22)
        }
        .onAppear {
            mediaKeys.refreshPermissionStatus()
        }
    }

    private var keyboardControlCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(appState.displays.count > 1 ? "键盘快捷键与多屏联动" : "键盘快捷键", systemImage: "keyboard")
                    .font(.headline)
                Spacer()
                HStack(spacing: 6) {
                    Circle()
                        .fill(mediaKeys.isTapActive ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(mediaKeys.isTapActive ? "已就绪" : "等待系统授权")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }

            if !mediaKeys.isAccessibilityGranted {
                HStack {
                    Text("在系统「辅助功能 / 设备控制」中允许 NanoDisplay，即可用键盘直接控制外接屏幕声音与亮度。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        mediaKeys.openAccessibilitySettings()
                    } label: {
                        Text("前往开启").fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(10)
                .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if appState.displays.count > 1 {
                Toggle("多屏联动控制（同时调节所有连接显示器的亮度与 HDR）", isOn: $settings.syncAllDisplays)
            }
            Toggle("键盘音量键控制当前音频设备（自动识别直连/显示器音频）", isOn: $settings.enableVolumeKeyControl)
            Toggle("键盘亮度键控制外接屏幕亮度", isOn: $settings.enableSDRBrightnessKeyControl)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var appBehaviorCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("通用")
                .font(.headline)

            Toggle("开机自动启动 NanoDisplay", isOn: Binding(
                get: { settings.launchAtLogin },
                set: { newValue in
                    if let err = settings.setLaunchAtLogin(newValue) {
                        appState.showBanner(err, isError: true)
                    } else {
                        appState.showBanner(newValue ? "已开启开机自启" : "已关闭开机自启", isError: false)
                    }
                }
            ))

            Toggle("在顶部菜单栏显示图标", isOn: $settings.showMenuBarIcon)

            Toggle("允许深度变暗至纯黑屏（0% 亮度时像 MacBook 一样熄屏）", isOn: Binding(
                get: { settings.enableDeepDimming },
                set: { newValue in
                    settings.enableDeepDimming = newValue
                    appState.handleDeepDimmingSettingChanged()
                    appState.showBanner(
                        newValue ? "已开启深度变暗：亮度拉到 0% 可全黑，按亮度+键即可恢复" : "已关闭深度变暗",
                        isError: false
                    )
                }
            ))

            Toggle("切换分辨率后弹出 15 秒安全确认", isOn: $settings.confirmModeSwitch)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var menuBarCustomizeCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("菜单栏显示项")
                .font(.headline)

            Toggle("显示音量滑块", isOn: $settings.showVolumeInMenuBar)
            Toggle("显示对比度滑块（非 HDR 时可用）", isOn: $settings.showContrastInMenuBar)
            Toggle("显示信号输入源切换", isOn: $settings.showInputSourceInMenuBar)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var cardBg: Color {
        colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.04)
    }
}
