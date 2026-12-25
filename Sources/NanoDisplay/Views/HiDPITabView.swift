import SwiftUI

struct HiDPITabView: View {
    @ObservedObject var appState: AppState
    let display: DisplayInfo

    @State private var customEntries: [CustomHiDPIEntry] = []
    @State private var includeSmoothScaling: Bool = true
    @State private var inputWidth: String = "2048"
    @State private var inputHeight: String = "1152"
    @State private var lockAspectRatio: Bool = true
    @State private var isApplying: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    private var summary: OverrideFileSummary {
        appState.overrideSummary(for: display.id) ?? HiDPIOverrideManager.shared.readOverrideSummary(for: display)
    }

    private var recommendations: [HiDPIRecommendation] {
        HiDPIRecommendationEngine.recommend(for: display)
    }

    private var aspectRatio: Double {
        if display.nativePixelWidth > 0 && display.nativePixelHeight > 0 {
            return Double(display.nativePixelWidth) / Double(display.nativePixelHeight)
        }
        return 16.0 / 9.0
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                statusCard
                editorCard
                actionBar
            }
            .padding(22)
        }
        .onAppear { loadFromSystem() }
        .onChange(of: display.id) { _, _ in loadFromSystem() }
    }

    private var statusCard: some View {
        HStack(spacing: 12) {
            Image(systemName: summary.fileExists ? "checkmark.seal.fill" : "sparkles")
                .font(.title2)
                .foregroundStyle(summary.fileExists ? .green : Color.accentColor)

            VStack(alignment: .leading, spacing: 3) {
                Text(summary.fileExists ? "已为 \(display.name) 解锁系统级 HiDPI" : "尚未为 \(display.name) 解锁 HiDPI")
                    .font(.headline)
                Text(summary.fileExists ? "已解锁 \(summary.hiDPIResolutions.count) 个清晰缩放档位 · 仅对当前显示器单独生效，多屏互不影响" : "仅对当前显示器单独生效（可单屏开启、其他屏幕不开），解锁后字体如 Retina 般锐利")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                appState.refreshOverrideSummary(for: display)
                loadFromSystem()
            } label: {
                Text("重新读取").fixedSize(horizontal: true, vertical: false)
            }
            .controlSize(.small)
        }
        .padding(16)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var editorCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(isOn: $includeSmoothScaling) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("平滑清晰缩放（推荐）")
                        .font(.subheadline.weight(.medium))
                    Text("自动生成适配当前屏幕比例的完整 HiDPI 档位")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("推荐预设")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        for rec in recommendations where !customEntries.contains(rec.entry) {
                            customEntries.append(rec.entry)
                        }
                        sortEntries()
                    } label: {
                        Text("一键添加全部").fixedSize(horizontal: true, vertical: false)
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                }

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(recommendations) { rec in
                        let exists = customEntries.contains(rec.entry)
                        Button {
                            if !exists {
                                customEntries.append(rec.entry)
                                sortEntries()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: exists ? "checkmark.circle.fill" : "plus.circle")
                                    .foregroundStyle(exists ? .green : Color.accentColor)
                                Text("\(String(rec.width)) × \(String(rec.height))")
                                    .font(.subheadline.monospacedDigit())
                                Spacer()
                                Text(rec.tag.rawValue)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(exists)
                    }
                }
            }

            Divider()

            HStack(spacing: 8) {
                Text("自定义")
                    .font(.subheadline)
                TextField("宽", text: $inputWidth)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 76)
                    .onChange(of: inputWidth) { _, newValue in
                        if lockAspectRatio, let w = Int(newValue), w > 0 {
                            inputHeight = "\(Int((Double(w) / aspectRatio).rounded()))"
                        }
                    }
                Text("×")
                    .foregroundStyle(.secondary)
                TextField("高", text: $inputHeight)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 76)

                Toggle("锁定比例", isOn: $lockAspectRatio)
                    .controlSize(.small)

                Spacer()

                Button {
                    addManualEntry()
                } label: {
                    Text("添加").fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            if !customEntries.isEmpty {
                VStack(spacing: 5) {
                    ForEach(customEntries) { entry in
                        HStack {
                            Text(entry.label)
                                .font(.subheadline.monospacedDigit().weight(.medium))
                            Text("HiDPI")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                            Spacer()
                            Button(role: .destructive) {
                                customEntries.removeAll { $0.id == entry.id }
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
        }
        .padding(16)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var actionBar: some View {
        HStack(spacing: 12) {
            Button {
                applyChanges()
            } label: {
                Label(isApplying ? "正在应用" : "保存并生效（需输入一次密码）", systemImage: "checkmark.shield.fill")
                    .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isApplying || (customEntries.isEmpty && !includeSmoothScaling))

            if summary.fileExists {
                Button(role: .destructive) {
                    removeOverride()
                } label: {
                    Text("还原默认").fixedSize(horizontal: true, vertical: false)
                }
                .disabled(isApplying)
            }

            Spacer()

            Text("修改后重插屏幕线或重启生效")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var cardBg: Color {
        colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.04)
    }

    private func loadFromSystem() {
        let currentSummary = HiDPIOverrideManager.shared.readOverrideSummary(for: display)
        includeSmoothScaling = currentSummary.looksLikeSmoothScaling || !currentSummary.fileExists

        if currentSummary.looksLikeSmoothScaling {
            var notable: [CustomHiDPIEntry] = []
            if let cur = display.currentMode, cur.isHiDPI {
                notable.append(CustomHiDPIEntry(width: cur.width, height: cur.height, isHiDPI: true))
            }
            for rec in recommendations {
                if currentSummary.hiDPIResolutions.contains(rec.entry) && !notable.contains(rec.entry) {
                    notable.append(rec.entry)
                }
            }
            customEntries = notable
        } else {
            customEntries = currentSummary.hiDPIResolutions
        }
        if let best = recommendations.first {
            inputWidth = "\(best.width)"
            inputHeight = "\(best.height)"
        }
        sortEntries()
    }

    private func addManualEntry() {
        guard let w = Int(inputWidth.trimmingCharacters(in: .whitespaces)),
              let h = Int(inputHeight.trimmingCharacters(in: .whitespaces)),
              w >= 800, h >= 450, w <= 5120, h <= 2880 else {
            appState.showBanner("请输入有效的分辨率数值", isError: true)
            return
        }
        let entry = CustomHiDPIEntry(width: w, height: h, isHiDPI: true)
        if !customEntries.contains(entry) {
            customEntries.append(entry)
            sortEntries()
        }
    }

    private func sortEntries() {
        customEntries.sort {
            if $0.width != $1.width { return $0.width > $1.width }
            return $0.height > $1.height
        }
    }

    private func applyChanges() {
        isApplying = true
        let entries = customEntries
        let smooth = includeSmoothScaling
        let targetDisplay = display

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try HiDPIOverrideManager.shared.applyOverride(
                    for: targetDisplay,
                    entries: entries,
                    includeSmoothScaling: smooth
                )
                DispatchQueue.main.async {
                    isApplying = false
                    appState.refreshOverrideSummary(for: targetDisplay)
                    appState.showBanner("已保存，重插显示器或重启 Mac 后新档位生效", isError: false)
                }
            } catch {
                DispatchQueue.main.async {
                    isApplying = false
                    appState.showBanner("保存失败：\(error.localizedDescription)", isError: true)
                }
            }
        }
    }

    private func removeOverride() {
        isApplying = true
        let targetDisplay = display

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try HiDPIOverrideManager.shared.removeOverride(for: targetDisplay)
                DispatchQueue.main.async {
                    isApplying = false
                    appState.refreshOverrideSummary(for: targetDisplay)
                    loadFromSystem()
                    appState.showBanner("已还原默认配置，重插显示器或重启后生效", isError: false)
                }
            } catch {
                DispatchQueue.main.async {
                    isApplying = false
                    appState.showBanner("还原失败：\(error.localizedDescription)", isError: true)
                }
            }
        }
    }
}
