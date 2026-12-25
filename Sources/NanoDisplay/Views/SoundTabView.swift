import SwiftUI

struct SoundTabView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme

    @State private var draftRangeEnabled: Bool = false
    @State private var draftMin: Int = 10
    @State private var draftMax: Int = 50
    @State private var didJustApply: Bool = false

    private var hasUnsavedRangeChanges: Bool {
        draftRangeEnabled != settings.enableVolumeRangeLimit
            || (draftRangeEnabled && (draftMin != settings.volumeRangeMin || draftMax != settings.volumeRangeMax))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                outputDevicesCard
                liveVolumeCard
                volumeRangeCard
            }
            .padding(22)
        }
        .onAppear {
            appState.refreshAudioDevices()
            syncDraftFromSettings()
        }
    }

    // MARK: - Output Device Picker Card

    private var outputDevicesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("声音输出设备", systemImage: "hifispeaker.2")
                    .font(.headline)
                Spacer()
                Button {
                    appState.refreshAudioDevices()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("刷新音频设备")
            }

            if appState.audioOutputDevices.isEmpty {
                Text("未检测到音频输出设备")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 6) {
                    ForEach(appState.audioOutputDevices) { device in
                        Button {
                            if !device.isDefault {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    appState.selectAudioOutputDevice(device.id)
                                }
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: iconForDevice(device))
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(device.isDefault ? Color.accentColor : .secondary)
                                    .frame(width: 28, height: 28)
                                    .background(
                                        (device.isDefault ? Color.accentColor : Color.primary).opacity(0.10),
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    )

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(device.name)
                                        .font(.subheadline.weight(device.isDefault ? .semibold : .regular))
                                        .foregroundStyle(.primary)
                                    Text(device.transportLabel)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                if device.isDefault {
                                    Label("当前输出", systemImage: "checkmark.circle.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(device.isDefault ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.035))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(device.isDefault ? Color.accentColor.opacity(0.45) : Color.clear, lineWidth: 1)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(16)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func iconForDevice(_ device: CoreAudioMonitor.OutputDeviceInfo) -> String {
        if device.isDisplayAudio { return "display" }
        if device.transportLabel.contains("蓝牙") { return "airpodsmax" }
        if device.transportLabel.contains("USB") { return "cable.connector" }
        if device.transportLabel.contains("内置") { return "speaker.wave.2" }
        return "hifispeaker"
    }

    // MARK: - Live Volume Card

    private var liveVolumeCard: some View {
        let minVol = settings.effectiveVolumeMin
        let maxVol = settings.effectiveVolumeMax
        let volFraction = Double(appState.smartVolume) / Double(max(maxVol, 1))

        let volIcon: String = {
            if appState.smartMuted || appState.smartVolume == 0 { return "speaker.slash.fill" }
            if volFraction < 0.34 { return "speaker.wave.1.fill" }
            if volFraction < 0.67 { return "speaker.wave.2.fill" }
            return "speaker.wave.3.fill"
        }()

        let sliderTitle: String = {
            let base = appState.smartAudioDeviceName.isEmpty ? "当前音量" : "当前音量 · \(appState.smartAudioDeviceName)"
            if settings.enableVolumeRangeLimit {
                return "\(base)（区间 \(minVol)–\(maxVol)%）"
            }
            return base
        }()

        return VStack(alignment: .leading, spacing: 10) {
            if appState.smartAudioAvailable {
                ControlCenterSlider(
                    icon: volIcon,
                    title: sliderTitle,
                    value: appState.smartVolume,
                    range: minVol...maxVol,
                    isDimmed: appState.smartMuted || appState.smartVolume == 0,
                    muteAtLowerEdge: true,
                    barHeight: 26,
                    onIconTap: {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                            appState.toggleSmartMute()
                        }
                    }
                ) { newVal in
                    appState.setSmartVolume(newVal)
                }
            } else {
                Text("当前输出设备不支持音量调节")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Custom Comfortable Volume Range Card (with explicit Apply button)

    private var volumeRangeCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("音量舒适区间", systemImage: "slider.horizontal.below.square.and.square.filled")
                    .font(.headline)
                Spacer()
                if hasUnsavedRangeChanges {
                    Text("有未应用更改")
                        .font(.caption.weight(.semibold))
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.16), in: Capsule())
                        .foregroundStyle(.orange)
                } else if didJustApply {
                    Label("已应用", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.green.opacity(0.16), in: Capsule())
                        .foregroundStyle(.green)
                } else if settings.enableVolumeRangeLimit {
                    Text("生效中 · \(settings.volumeRangeMin)% ～ \(settings.volumeRangeMax)%")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }
            }

            Toggle("限制音量调节区间（滑块上限与键盘 16 格精准对应所设范围）", isOn: Binding(
                get: { draftRangeEnabled },
                set: { newVal in
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        draftRangeEnabled = newVal
                    }
                }
            ))

            if draftRangeEnabled {
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        Text("最小有效音量")
                            .font(.subheadline)
                            .frame(width: 96, alignment: .leading)
                        Slider(
                            value: Binding(
                                get: { Double(draftMin) },
                                set: { newMin in
                                    let val = Int(newMin.rounded())
                                    draftMin = val
                                    if draftMax < val + 10 {
                                        draftMax = min(100, val + 10)
                                    }
                                }
                            ),
                            in: 0...60,
                            step: 1
                        )
                        Text("\(draftMin)%")
                            .font(.subheadline.monospacedDigit())
                            .frame(width: 42, alignment: .trailing)
                    }

                    HStack(spacing: 10) {
                        Text("最大音量上限")
                            .font(.subheadline)
                            .frame(width: 96, alignment: .leading)
                        Slider(
                            value: Binding(
                                get: { Double(draftMax) },
                                set: { newMax in
                                    let val = Int(newMax.rounded())
                                    draftMax = val
                                    if draftMin > val - 10 {
                                        draftMin = max(0, val - 10)
                                    }
                                }
                            ),
                            in: 15...100,
                            step: 1
                        )
                        Text("\(draftMax)%")
                            .font(.subheadline.monospacedDigit())
                            .frame(width: 42, alignment: .trailing)
                    }

                    HStack(spacing: 8) {
                        Text("快捷预设：")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                        ForEach([("轻柔 (5–30%)", 5, 30), ("日常 (10–45%)", 10, 45), ("偏大 (15–65%)", 15, 65)], id: \.0) { label, lo, hi in
                            Button {
                                draftMin = lo
                                draftMax = hi
                            } label: {
                                Text(label)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        Spacer()
                    }

                    let perTick = Double(max(draftMax - draftMin, 1)) / 16.0
                    Text(String(format: "预览：满格上限为 %d%%，键盘每按 1 格微调 %.1f%%，拉到最左自动静音。", draftMax, perTick))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.top, 2)
            }

            Divider()

            HStack(spacing: 10) {
                Spacer()
                if hasUnsavedRangeChanges {
                    Button {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                            syncDraftFromSettings()
                        }
                    } label: {
                        Text("还原")
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .controlSize(.regular)
                }

                Button {
                    applyVolumeRange()
                } label: {
                    Label(didJustApply && !hasUnsavedRangeChanges ? "已应用" : "应用设置", systemImage: didJustApply && !hasUnsavedRangeChanges ? "checkmark" : "checkmark.circle.fill")
                        .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.borderedProminent)
                .tint(didJustApply && !hasUnsavedRangeChanges ? .green : .accentColor)
                .disabled(!hasUnsavedRangeChanges)
                .controlSize(.regular)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func syncDraftFromSettings() {
        draftRangeEnabled = settings.enableVolumeRangeLimit
        draftMin = settings.volumeRangeMin
        draftMax = settings.volumeRangeMax
    }

    private func applyVolumeRange() {
        settings.enableVolumeRangeLimit = draftRangeEnabled
        settings.volumeRangeMin = draftMin
        settings.volumeRangeMax = draftMax

        if draftRangeEnabled {
            appState.reapplyVolumeRangeMapping()
            appState.showBanner("已应用音量舒适区间：\(draftMin)% ～ \(draftMax)%", isError: false)
        } else {
            appState.syncSmartAudioNow()
            appState.showBanner("已恢复完整音量范围（0% ～ 100%）", isError: false)
        }

        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
            didJustApply = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            withAnimation {
                didJustApply = false
            }
        }
    }

    private var cardBg: Color {
        colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.04)
    }
}
