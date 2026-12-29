import SwiftUI

struct HiDPITabView: View {
    @ObservedObject var appState: AppState
    @ObservedObject private var l10n = LocalizationManager.shared
    let display: DisplayInfo

    @State private var customEntries: [CustomHiDPIEntry] = []
    @State private var includeSmoothScaling: Bool = true
    @State private var inputWidth: String = "2048"
    @State private var inputHeight: String = "1152"
    @State private var lockAspectRatio: Bool = true
    @State private var isApplying: Bool = false
    @State private var recentlySavedNeedsReload: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    private enum EntryStatus: Equatable {
        case active
        case activeNearNative(width: Int, height: Int)
        case savedPendingReload
        case ignoredBySystem
        case unsaved
    }

    /// True if macOS has already loaded this override plist (at least one saved custom/recommended HiDPI
    /// entry from the override file is already live in `display.availableModes`) AND the user didn't just
    /// write fresh changes during this session.
    private var overrideAppearsLoadedBySystem: Bool {
        guard summary.fileExists, !recentlySavedNeedsReload else { return false }
        let liveHiDPIKeys = Set(display.availableModes.filter(\.isHiDPI).map { "\($0.width)x\($0.height)" })
        return summary.hiDPIResolutions.contains { liveHiDPIKeys.contains("\($0.width)x\($0.height)") }
    }

    private func entryStatus(for entry: CustomHiDPIEntry) -> EntryStatus {
        let isLiveInSystem = display.availableModes.contains {
            $0.isHiDPI && $0.width == entry.width && $0.height == entry.height
        }
        if isLiveInSystem {
            return .active
        }
        // Apple Silicon WindowServer caps native-width HiDPI slightly below physical panel width
        // (e.g., 2544x1431 on 2560x1440, or 2800x1750 on 2880x1800). Recognize up to 5% below native as
        // already active rather than perpetually telling the user to reboot/replug!
        if entry.width == display.nativePixelWidth && entry.height == display.nativePixelHeight {
            let maxGap = max(32, Int((Double(entry.width) * 0.05).rounded()))
            let nearNative = display.availableModes
                .filter { $0.isHiDPI && $0.width <= entry.width && (entry.width - $0.width) <= maxGap }
                .max(by: { $0.width < $1.width })
            if let near = nearNative {
                return .activeNearNative(width: near.width, height: near.height)
            }
        }
        if summary.hiDPIResolutions.contains(entry) {
            return overrideAppearsLoadedBySystem ? .ignoredBySystem : .savedPendingReload
        }
        return .unsaved
    }

    private var unsavedEntryCount: Int {
        customEntries.filter { entryStatus(for: $0) == .unsaved }.count
    }

    private var savedPendingReloadCount: Int {
        customEntries.filter { entryStatus(for: $0) == .savedPendingReload }.count
    }

    private var summary: OverrideFileSummary {
        appState.overrideSummary(for: display.id) ?? HiDPIOverrideManager.shared.readOverrideSummary(for: display)
    }

    private var recommendations: [HiDPIRecommendation] {
        HiDPIRecommendationEngine.recommend(for: display)
    }

    private var scalePresets: [StandardScalePreset] {
        HiDPIRecommendationEngine.standardScalingPresets(for: display)
    }

    private var currentPresetIndex: Double {
        let presets = scalePresets
        guard !presets.isEmpty else { return 0 }
        let targetW = Int(inputWidth.trimmingCharacters(in: .whitespaces)) ?? (display.nativePixelWidth / 2)
        var bestIdx = 0
        var bestDist = Int.max
        for (i, p) in presets.enumerated() {
            let d = abs(p.width - targetW)
            if d < bestDist {
                bestDist = d
                bestIdx = i
            }
        }
        return Double(bestIdx)
    }

    private var matchedScalePreset: StandardScalePreset? {
        let presets = scalePresets
        guard !presets.isEmpty else { return nil }
        let idx = Int(currentPresetIndex)
        guard idx >= 0 && idx < presets.count else { return nil }
        let candidate = presets[idx]
        if let w = Int(inputWidth.trimmingCharacters(in: .whitespaces)),
           let h = Int(inputHeight.trimmingCharacters(in: .whitespaces)),
           w == candidate.width && h == candidate.height {
            return candidate
        }
        return nil
    }

    private var aspectRatio: Double {
        if display.nativePixelWidth > 0 && display.nativePixelHeight > 0 {
            return Double(display.nativePixelWidth) / Double(display.nativePixelHeight)
        }
        return 16.0 / 9.0
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                statusCard
                editorCard
                actionBar
                if recentlySavedNeedsReload || savedPendingReloadCount > 0 {
                    pendingReloadCard
                }
            }
            .padding(18)
        }
        .clipped()
        .onAppear { loadFromSystem() }
        .onChange(of: display.id) { _, _ in loadFromSystem() }
    }

    private var nativeHiDPICount: Int {
        Set(display.availableModes.filter(\.isHiDPI).map(\.resolutionKey)).count
    }

    private var statusCard: some View {
        let titleText: String
        let subtitleText: String
        if summary.fileExists {
            titleText = l10n.localized("hidpi.status.unlocked_title_fmt", display.name)
            subtitleText = l10n.localized("hidpi.status.unlocked_sub_fmt", summary.hiDPIResolutions.count)
        } else if nativeHiDPICount > 0 {
            titleText = l10n.localized("hidpi.status.native_title_fmt", nativeHiDPICount)
            subtitleText = l10n.localized("hidpi.status.native_sub_fmt", display.name)
        } else {
            titleText = l10n.localized("hidpi.status.none_title_fmt", display.name)
            subtitleText = l10n.localized("hidpi.status.none_sub")
        }

        return HStack(spacing: 12) {
            Image(systemName: summary.fileExists ? "checkmark.seal.fill" : "sparkles")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(summary.fileExists ? .green : Color.accentColor)
                .frame(width: 36, height: 36)
                .background((summary.fileExists ? Color.green : Color.accentColor).opacity(0.13), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(titleText)
                    .font(.headline)
                Text(subtitleText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            NanoActionButton(l10n.localized("hidpi.reload"), systemImage: "arrow.clockwise", role: .secondary, height: 25) {
                appState.refreshOverrideSummary(for: display)
                loadFromSystem()
            }
        }
        .padding(14)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var editorCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 22, height: 22)
                    .background(Color.accentColor.opacity(colorScheme == .dark ? 0.20 : 0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(l10n.localized("hidpi.smooth_title"))
                        .font(.system(size: 13, weight: .medium))
                    Text(l10n.localized("hidpi.smooth_sub"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 10)

                Toggle("", isOn: $includeSmoothScaling)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.045) : Color.white.opacity(0.72))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.75)
            )

            VStack(alignment: .leading, spacing: 9) {
                let allPresetsAdded = !recommendations.isEmpty && recommendations.allSatisfy { customEntries.contains($0.entry) }
                HStack {
                    Text(l10n.localized("hidpi.presets_title"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    NanoActionButton(
                        allPresetsAdded ? l10n.localized("hidpi.presets_all_added") : l10n.localized("hidpi.presets_add_all"),
                        systemImage: allPresetsAdded ? "checkmark" : "plus.circle",
                        role: .secondary,
                        height: 25,
                        disabled: allPresetsAdded
                    ) {
                        for rec in recommendations where !customEntries.contains(rec.entry) {
                            customEntries.append(rec.entry)
                        }
                        sortEntries()
                    }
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
                            HStack(spacing: 7) {
                                Image(systemName: exists ? "checkmark.circle.fill" : "plus.circle")
                                    .font(.system(size: 14))
                                    .foregroundStyle(exists ? .green : Color.accentColor)
                                Text("\(String(rec.width)) × \(String(rec.height))")
                                    .font(.system(size: 13.5, weight: .medium).monospacedDigit())
                                Spacer()
                                Text(rec.tag.localizedTitle)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(colorScheme == .dark ? Color.white.opacity(0.045) : Color.white.opacity(0.68))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.75)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(exists)
                    }
                }
            }

            Divider().opacity(0.55)

            if scalePresets.count >= 2 {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Text(l10n.localized("hidpi.visual_scale_title"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)

                        Spacer()

                        if let preset = matchedScalePreset {
                            Text("\(preset.resolutionLabel) · \(preset.scaleLabel)")
                                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(Color.accentColor.opacity(0.11), in: Capsule())
                                .fixedSize(horizontal: true, vertical: false)
                        } else {
                            Text(l10n.localized("hidpi.visual_scale_hint"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 10) {
                        Text(l10n.localized("hidpi.larger_text"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)

                        Slider(
                            value: Binding(
                                get: { currentPresetIndex },
                                set: { newVal in
                                    let presets = scalePresets
                                    let idx = min(max(Int(newVal.rounded()), 0), presets.count - 1)
                                    let chosen = presets[idx]
                                    inputWidth = "\(chosen.width)"
                                    inputHeight = "\(chosen.height)"
                                }
                            ),
                            in: 0...Double(scalePresets.count - 1),
                            step: 1
                        )

                        Text(l10n.localized("hidpi.more_space"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }

            HStack(spacing: 8) {
                Text(l10n.localized("hidpi.custom_label"))
                    .font(.system(size: 13, weight: .medium))

                dimensionInputField(placeholder: l10n.localized("hidpi.width_placeholder"), text: $inputWidth)
                    .onChange(of: inputWidth) { _, newValue in
                        if lockAspectRatio, let w = Int(newValue), w > 0 {
                            let evenH = max(2, Int((Double(w) / aspectRatio / 2.0).rounded()) * 2)
                            inputHeight = "\(evenH)"
                        }
                    }

                Text("×")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)

                dimensionInputField(placeholder: l10n.localized("hidpi.height_placeholder"), text: $inputHeight)

                Button {
                    lockAspectRatio.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: lockAspectRatio ? "lock.fill" : "lock.open")
                            .font(.system(size: 11, weight: .semibold))
                        Text(l10n.localized("hidpi.lock_ratio"))
                            .font(.system(size: 12, weight: .medium))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 25)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(
                                lockAspectRatio
                                    ? Color.accentColor.opacity(colorScheme == .dark ? 0.20 : 0.12)
                                    : (colorScheme == .dark ? Color.white.opacity(0.07) : Color.white.opacity(0.84))
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(
                                lockAspectRatio ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.12),
                                lineWidth: 0.75
                            )
                    )
                    .foregroundStyle(lockAspectRatio ? Color.accentColor : .secondary)
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)

                Spacer()

                NanoActionButton(l10n.localized("hidpi.add"), systemImage: "plus", role: .primary, height: 25) {
                    addManualEntry()
                }
            }

            if !customEntries.isEmpty {
                VStack(spacing: 6) {
                    ForEach(customEntries) { entry in
                        let status = entryStatus(for: entry)
                        HStack(spacing: 8) {
                            Text(entry.label)
                                .font(.system(size: 13.5, weight: .medium).monospacedDigit())
                            Text("HiDPI")
                                .font(.system(size: 11, weight: .semibold))
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                                .foregroundStyle(Color.accentColor)

                            switch status {
                            case .active:
                                Text(l10n.localized("hidpi.badge.active"))
                                    .font(.system(size: 11, weight: .medium))
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.green.opacity(0.14), in: Capsule())
                                    .foregroundStyle(.green)
                            case .activeNearNative(let actualW, let actualH):
                                Text(l10n.localized("hidpi.badge.active_cap_fmt", actualW, actualH))
                                    .font(.system(size: 11, weight: .medium))
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.green.opacity(0.14), in: Capsule())
                                    .foregroundStyle(.green)
                            case .savedPendingReload:
                                Text(l10n.localized("hidpi.badge.pending"))
                                    .font(.system(size: 11, weight: .medium))
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.orange.opacity(0.15), in: Capsule())
                                    .foregroundStyle(.orange)
                            case .ignoredBySystem:
                                Text(l10n.localized("hidpi.badge.ignored"))
                                    .font(.system(size: 11, weight: .medium))
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.primary.opacity(0.08), in: Capsule())
                                    .foregroundStyle(.secondary)
                                    .help(l10n.localized("hidpi.badge.ignored_help"))
                            case .unsaved:
                                Text(l10n.localized("hidpi.badge.unsaved"))
                                    .font(.system(size: 11, weight: .medium))
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.blue.opacity(0.14), in: Capsule())
                                    .foregroundStyle(.blue)
                            }

                            Spacer()
                            Button(role: .destructive) {
                                customEntries.removeAll { $0.id == entry.id }
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 26, height: 26)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
        }
        .padding(16)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var actionBar: some View {
        HStack(spacing: 8) {
            NanoActionButton(
                isApplying
                    ? l10n.localized("hidpi.apply.applying")
                    : (unsavedEntryCount > 0 ? l10n.localized("hidpi.apply.pending_fmt", unsavedEntryCount) : l10n.localized("hidpi.apply.default")),
                systemImage: "checkmark.shield.fill",
                role: .primary,
                height: 26,
                disabled: isApplying || (customEntries.isEmpty && !includeSmoothScaling)
            ) {
                applyChanges()
            }

            if summary.fileExists {
                NanoActionButton(
                    l10n.localized("hidpi.restore_default"),
                    role: .destructive,
                    height: 26,
                    disabled: isApplying
                ) {
                    removeOverride()
                }
            }

            Spacer()

            Text(l10n.localized("hidpi.action_hint"))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func dimensionInputField(placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 12.5, weight: .medium).monospacedDigit())
            .multilineTextAlignment(.center)
            .padding(.horizontal, 7)
            .frame(width: 72, height: 25)
            .background(
                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.95))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
            )
    }

    private var pendingReloadCard: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                .font(.title3)
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 2) {
                Text(
                    savedPendingReloadCount > 0
                        ? l10n.localized("hidpi.reload_card.title_fmt", savedPendingReloadCount)
                        : l10n.localized("hidpi.reload_card.title_generic")
                )
                .font(.body.weight(.semibold))
                Text(l10n.localized("hidpi.reload_card.desc"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 6)

            NanoActionButton(l10n.localized("hidpi.reload_card.btn"), systemImage: "arrow.clockwise", role: .secondary, height: 28) {
                appState.refreshDisplays(readDDC: false)
                appState.refreshOverrideSummary(for: display)
                loadFromSystem()
                if savedPendingReloadCount == 0 {
                    recentlySavedNeedsReload = false
                    appState.showBanner("已检测到新 HiDPI 档位生效！", isError: false)
                } else {
                    appState.showBanner("系统尚未加载新档位，请重插显示器视频线或重启后再点刷新", isError: false)
                }
            }
        }
        .padding(14)
        .background(Color.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var cardBg: Color {
        colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.04)
    }

    private func loadFromSystem() {
        let currentSummary = HiDPIOverrideManager.shared.readOverrideSummary(for: display)
        includeSmoothScaling = currentSummary.looksLikeSmoothScaling || !currentSummary.fileExists

        if currentSummary.looksLikeSmoothScaling {
            let aspectInv = display.nativePixelWidth > 0
                ? Double(display.nativePixelHeight) / Double(display.nativePixelWidth)
                : (9.0 / 16.0)
            let smoothMinW = max(1024, Int((Double(display.nativePixelWidth) * 0.40).rounded()))
            func isAutoSmoothEntry(_ e: CustomHiDPIEntry) -> Bool {
                guard e.width >= smoothMinW, e.width <= display.nativePixelWidth, e.width % 16 == 0 else {
                    return false
                }
                let expectedH = Int((Double(e.width) * aspectInv).rounded())
                return abs(e.height - expectedH) <= 1
            }

            var notable: [CustomHiDPIEntry] = []
            if let cur = display.currentMode, cur.isHiDPI {
                notable.append(CustomHiDPIEntry(width: cur.width, height: cur.height, isHiDPI: true))
            }
            for rec in recommendations {
                if currentSummary.hiDPIResolutions.contains(rec.entry) && !notable.contains(rec.entry) {
                    notable.append(rec.entry)
                }
            }
            // Always preserve any user-added custom resolutions that aren't part of auto smooth-scaling
            for saved in currentSummary.hiDPIResolutions {
                if !isAutoSmoothEntry(saved) && !notable.contains(saved) {
                    notable.append(saved)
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
            appState.showBanner("请输入有效的分辨率数值（宽 800–5120，高 450–2880）", isError: true)
            return
        }
        let entry = CustomHiDPIEntry(width: w, height: h, isHiDPI: true)
        if customEntries.contains(entry) {
            appState.showBanner("\(entry.label) HiDPI 已在列表中，无需重复添加", isError: true)
            return
        }
        customEntries.append(entry)
        sortEntries()

        let isOdd = (w % 2 != 0) || (h % 2 != 0)
        let ratioDiff = abs((Double(w) / Double(h)) - aspectRatio) / aspectRatio
        if isOdd || ratioDiff > 0.25 {
            appState.showBanner("已添加 \(entry.label)（请点下方「保存并生效」；注：奇数像素或非屏幕比例可能被 macOS 忽略）", isError: false)
        } else {
            appState.showBanner("已添加 \(entry.label) 到列表，请点击下方「保存并生效」写入系统", isError: false)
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
                    recentlySavedNeedsReload = true
                    appState.showBanner("已写入系统配置！重插显示器视频线或重启 Mac 后新档位即可生效", isError: false)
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
