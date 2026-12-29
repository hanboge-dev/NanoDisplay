import SwiftUI

struct SoundTabView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: AppSettings
    @ObservedObject private var l10n = LocalizationManager.shared
    @Environment(\.colorScheme) private var colorScheme

    @State private var draftRangeEnabled: Bool = false
    @State private var draftMax: Int = 50
    @State private var maxInputText: String = "50"
    @State private var clampHintMessage: String? = nil
    @State private var clampHintTask: DispatchWorkItem? = nil
    @State private var highlightMaxBox: Bool = false
    @State private var didJustApply: Bool = false
    @FocusState private var focusedField: VolumeField?

    private enum VolumeField: Hashable {
        case maxInput
    }

    private var hasUnsavedRangeChanges: Bool {
        draftRangeEnabled != settings.enableVolumeRangeLimit
            || (draftRangeEnabled && (settings.volumeRangeMin != 0 || draftMax != settings.volumeRangeMax))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                outputDevicesCard
                liveVolumeCard
                volumeRangeCard
            }
            .padding(18)
        }
        .onAppear {
            appState.refreshAudioDevices()
            syncDraftFromSettings()
        }
        .onChange(of: focusedField) { oldFocus, newFocus in
            if oldFocus == .maxInput && newFocus != .maxInput {
                commitMaxText()
            }
        }
    }

    // MARK: - Output Device Picker Card

    private var outputDevicesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(l10n.localized("sound.devices_title"), systemImage: "hifispeaker.2")
                    .font(.headline)
                Spacer()
                Button {
                    appState.refreshAudioDevices()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(Color.primary.opacity(0.05), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(l10n.localized("sound.refresh_help"))
            }

            if appState.audioOutputDevices.isEmpty {
                Text(l10n.localized("sound.no_device"))
                    .font(.body)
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
                            HStack(spacing: 10) {
                                Image(systemName: iconForDevice(device))
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(device.isDefault ? Color.accentColor : .secondary)
                                    .frame(width: 28, height: 28)
                                    .background(
                                        (device.isDefault ? Color.accentColor : Color.primary).opacity(0.10),
                                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    )

                                VStack(alignment: .leading, spacing: 1.5) {
                                    Text(device.name)
                                        .font(.system(size: 13, weight: device.isDefault ? .semibold : .medium))
                                        .foregroundStyle(.primary)
                                    Text(device.transportLabel)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                if device.isDefault {
                                    Label(l10n.localized("sound.current_output"), systemImage: "checkmark.circle.fill")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(Color.accentColor)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Color.accentColor.opacity(0.11), in: Capsule())
                                }
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7.5)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(device.isDefault ? Color.accentColor.opacity(0.09) : Color.primary.opacity(0.035))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(device.isDefault ? Color.accentColor.opacity(0.42) : Color.primary.opacity(0.05), lineWidth: 1)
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
        if device.transportKey == "sound.transport.bluetooth" { return "airpodsmax" }
        if device.transportKey == "sound.transport.usb" { return "cable.connector" }
        if device.transportKey == "sound.transport.builtin" { return "speaker.wave.2" }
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
            let base = appState.smartAudioDeviceName.isEmpty
                ? l10n.localized("sound.live_volume")
                : l10n.localized("sound.live_volume_fmt", appState.smartAudioDeviceName)
            if settings.enableVolumeRangeLimit {
                return l10n.localized("sound.live_volume_range_fmt", base, minVol, maxVol)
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
                    barHeight: 24,
                    titleFontSize: 12,
                    onIconTap: {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                            appState.toggleSmartMute()
                        }
                    }
                ) { newVal in
                    appState.setSmartVolume(newVal)
                }
            } else {
                Text(l10n.localized("sound.unsupported"))
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Custom Comfortable Volume Cap Card (0% Mute -> User Max Cap, 16–100% + Manual Input)

    private var volumeRangeCard: some View {
        let minAllowedMax = VolumeRangeBounds.minSpan
        let span = max(draftMax, minAllowedMax)
        let perTick = Double(span) / 16.0

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(l10n.localized("sound.range_title"), systemImage: "slider.horizontal.below.square.and.square.filled")
                    .font(.headline)
                Spacer()
                if hasUnsavedRangeChanges {
                    Text(l10n.localized("sound.range_unsaved"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(Color.orange.opacity(0.16), in: Capsule())
                        .foregroundStyle(.orange)
                } else if didJustApply {
                    Label(l10n.localized("sound.range_applied"), systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(Color.green.opacity(0.16), in: Capsule())
                        .foregroundStyle(.green)
                } else if settings.enableVolumeRangeLimit {
                    Text(l10n.localized("sound.range_active_fmt", 0, settings.effectiveVolumeMax))
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }
            }

            // Modern System Settings toggle row with right-aligned Switch
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2.5) {
                    Text(l10n.localized("sound.range_toggle_title"))
                        .font(.system(size: 13.5, weight: .medium))
                    Text(l10n.localized("sound.range_toggle_sub"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: Binding(
                    get: { draftRangeEnabled },
                    set: { newVal in
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                            draftRangeEnabled = newVal
                            clampHintMessage = nil
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(innerRowBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            if draftRangeEnabled {
                VStack(alignment: .leading, spacing: 12) {
                    // Single clean Max Volume Cap slider (16%..100%) + bidirectional manual input
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 12) {
                            Text(l10n.localized("sound.max_label"))
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: 96, alignment: .leading)

                            BoundedPercentSlider(
                                value: draftMax,
                                allowedRange: minAllowedMax...100,
                                activeBandRange: 0...draftMax,
                                isLowerBound: false,
                                onChange: { nextMax in
                                    applyMaxChange(nextMax, showHintIfClamped: false)
                                },
                                onBoundaryBlocked: {
                                    showTransientBoundaryFeedback(
                                        message: l10n.localized("sound.max_cap_floor_hint_fmt", minAllowedMax),
                                        highlightMax: true
                                    )
                                }
                            )

                            percentInputField(
                                text: $maxInputText,
                                field: .maxInput,
                                isHighlighted: highlightMaxBox,
                                accessibilityLabel: l10n.localized("sound.max_label"),
                                onLiveEdit: { raw in handleLiveMaxText(raw) },
                                onCommit: { commitMaxText() }
                            )
                        }

                        Text(l10n.localized("sound.max_only_hint_fmt", minAllowedMax))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 108)
                    }

                    if let hint = clampHintMessage {
                        HStack(spacing: 7) {
                            Image(systemName: "info.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.orange)
                            Text(hint)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.orange)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }

                    // Modern selectable preset pills
                    HStack(spacing: 8) {
                        Text(l10n.localized("sound.presets_label"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)

                        ForEach(volumePresets, id: \.key) { preset in
                            let isSelected = (draftMax == preset.hi)
                            Button {
                                withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                                    draftMax = preset.hi
                                    maxInputText = "\(preset.hi)"
                                    clampHintMessage = nil
                                }
                            } label: {
                                Text(l10n.localized(preset.key))
                                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium).monospacedDigit())
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 9.5)
                                    .frame(height: 25)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(
                                                isSelected
                                                    ? Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.13)
                                                    : (colorScheme == .dark ? Color.white.opacity(0.07) : Color.white.opacity(0.86))
                                            )
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .strokeBorder(
                                                isSelected ? Color.accentColor.opacity(0.50) : Color.primary.opacity(0.11),
                                                lineWidth: isSelected ? 1.0 : 0.75
                                            )
                                    )
                                    .foregroundStyle(isSelected ? Color.accentColor : .primary)
                                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }

                        Spacer(minLength: 0)
                    }

                    // Crisp live keyboard-step telemetry strip
                    HStack(spacing: 7) {
                        Image(systemName: "waveform.path.ecg")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                        Text(l10n.localized("sound.preview_fmt", draftMax, span, perTick))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .padding(14)
                .background(innerRowBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            Divider().opacity(0.6)

            // Polished footer action bar using unified NanoActionButton
            HStack(spacing: 10) {
                Spacer()
                if hasUnsavedRangeChanges {
                    NanoActionButton(l10n.localized("sound.revert"), role: .secondary, height: 26) {
                        focusedField = nil
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                            syncDraftFromSettings()
                        }
                    }
                }

                let applyEnabled = hasUnsavedRangeChanges
                let showAppliedState = didJustApply && !hasUnsavedRangeChanges
                NanoActionButton(
                    showAppliedState ? l10n.localized("sound.range_applied") : l10n.localized("sound.apply"),
                    systemImage: showAppliedState ? "checkmark" : "checkmark.circle.fill",
                    role: showAppliedState ? .success : .primary,
                    height: 26,
                    disabled: !applyEnabled
                ) {
                    focusedField = nil
                    commitMaxText()
                    applyVolumeRange()
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var volumePresets: [(key: String, hi: Int)] {
        [
            ("sound.preset.quiet", 16),
            ("sound.preset.soft", 30),
            ("sound.preset.daily", 45),
            ("sound.preset.loud", 65)
        ]
    }

    private func percentInputField(
        text: Binding<String>,
        field: VolumeField,
        isHighlighted: Bool,
        accessibilityLabel: String,
        onLiveEdit: @escaping (String) -> Void,
        onCommit: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 3) {
            TextField("", text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 13, weight: .medium).monospacedDigit())
                .multilineTextAlignment(.trailing)
                .frame(width: 34)
                .focused($focusedField, equals: field)
                .accessibilityLabel(Text(accessibilityLabel))
                .onChange(of: text.wrappedValue) { _, newValue in
                    let digitsOnly = newValue.filter(\.isNumber)
                    let trimmed = String(digitsOnly.prefix(3))
                    if trimmed != newValue {
                        text.wrappedValue = trimmed
                    }
                    onLiveEdit(trimmed)
                }
                .onSubmit {
                    onCommit()
                }

            Text("%")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 7)
        .frame(width: 64, height: 25)
        .background(
            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                .fill(
                    isHighlighted
                        ? Color.orange.opacity(colorScheme == .dark ? 0.22 : 0.14)
                        : (colorScheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.95))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                .strokeBorder(
                    isHighlighted
                        ? Color.orange.opacity(0.75)
                        : (focusedField == field ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.15)),
                    lineWidth: (isHighlighted || focusedField == field) ? 1.2 : 0.75
                )
        )
        .animation(.easeOut(duration: 0.18), value: isHighlighted)
    }

    private func showTransientBoundaryFeedback(message: String, highlightMax: Bool = false) {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        withAnimation(.easeInOut(duration: 0.18)) {
            clampHintMessage = message
            highlightMaxBox = highlightMax
        }
        clampHintTask?.cancel()
        let task = DispatchWorkItem {
            withAnimation(.easeOut(duration: 0.25)) {
                highlightMaxBox = false
            }
        }
        clampHintTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: task)
    }

    // MARK: - Single Max Cap Clamping & Live Bidirectional Input Sync

    private func applyMaxChange(_ proposed: Int, showHintIfClamped: Bool) {
        let clamped = VolumeRangeBounds.clampMax(proposed, currentMin: 0)
        draftMax = clamped
        maxInputText = "\(clamped)"
        if showHintIfClamped && clamped != proposed {
            showTransientBoundaryFeedback(
                message: l10n.localized("sound.max_cap_floor_hint_fmt", VolumeRangeBounds.minSpan),
                highlightMax: true
            )
        } else {
            clampHintMessage = nil
        }
    }

    private func handleLiveMaxText(_ digits: String) {
        guard let parsed = Int(digits) else { return }
        let floor = VolumeRangeBounds.minSpan
        if parsed >= floor && parsed <= 100 {
            if parsed != draftMax {
                draftMax = parsed
                clampHintMessage = nil
            }
        } else if parsed > 100 {
            draftMax = 100
            maxInputText = "100"
            clampHintMessage = nil
        } else if parsed < floor {
            withAnimation(.easeInOut(duration: 0.16)) {
                clampHintMessage = l10n.localized(
                    "sound.live_input_below_max_fmt",
                    parsed,
                    floor,
                    floor,
                    floor
                )
            }
        }
    }

    private func commitMaxText() {
        let parsed = Int(maxInputText) ?? draftMax
        applyMaxChange(parsed, showHintIfClamped: true)
    }

    private func syncDraftFromSettings() {
        draftRangeEnabled = settings.enableVolumeRangeLimit
        let clampedMax = VolumeRangeBounds.clampMax(settings.volumeRangeMax, currentMin: 0)
        draftMax = clampedMax
        maxInputText = "\(clampedMax)"
        clampHintMessage = nil
    }

    private func applyVolumeRange() {
        let clampedMax = VolumeRangeBounds.clampMax(draftMax, currentMin: 0)
        draftMax = clampedMax
        maxInputText = "\(clampedMax)"

        settings.enableVolumeRangeLimit = draftRangeEnabled
        settings.volumeRangeMin = 0
        settings.volumeRangeMax = clampedMax

        if draftRangeEnabled {
            appState.reapplyVolumeRangeMapping()
            appState.showBanner(l10n.localized("sound.applied_banner_fmt", 0, clampedMax), isError: false)
        } else {
            appState.syncSmartAudioNow()
            appState.showBanner(l10n.localized("sound.full_range_banner"), isError: false)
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

    private var innerRowBg: Color {
        colorScheme == .dark ? Color.white.opacity(0.04) : Color.white.opacity(0.62)
    }
}

/// Custom unified 0..100% slider track with visible legal/locked boundary stop.
/// Guarantees min and max sliders share the exact same 0..100% visual scale and NEVER push the opposite bound.
private struct BoundedPercentSlider: View {
    let value: Int
    let allowedRange: ClosedRange<Int>
    let activeBandRange: ClosedRange<Int>
    let isLowerBound: Bool
    let onChange: (Int) -> Void
    let onBoundaryBlocked: () -> Void

    @State private var didNotifyBlockedThisDrag: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { geo in
            let thumbSize: CGFloat = 18
            let usableW = max(geo.size.width - thumbSize, 1)
            let fraction = CGFloat(min(max(value, 0), 100)) / 100.0
            let thumbX = usableW * fraction

            let allowLoX = thumbSize / 2 + usableW * CGFloat(allowedRange.lowerBound) / 100.0
            let allowHiX = thumbSize / 2 + usableW * CGFloat(allowedRange.upperBound) / 100.0
            let bandLoX = thumbSize / 2 + usableW * CGFloat(activeBandRange.lowerBound) / 100.0
            let bandHiX = thumbSize / 2 + usableW * CGFloat(activeBandRange.upperBound) / 100.0
            let stopX = isLowerBound ? allowHiX : allowLoX

            ZStack(alignment: .leading) {
                // Full 0..100% base track (dimmed in locked forbidden zone)
                Capsule()
                    .fill(colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.06))
                    .frame(height: 6)

                // Allowed draggable segment highlight
                Capsule()
                    .fill(colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.13))
                    .frame(width: max(allowHiX - allowLoX, 4), height: 6)
                    .offset(x: allowLoX)

                // Active comfort band tint
                Capsule()
                    .fill(Color.accentColor.opacity(0.55))
                    .frame(width: max(bandHiX - bandLoX, 4), height: 6)
                    .offset(x: bandLoX)

                // Crisp vertical boundary tick marking hard stop
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.orange.opacity(0.75))
                    .frame(width: 2, height: 12)
                    .offset(x: stopX - 1)

                // Clean macOS circular knob
                Circle()
                    .fill(Color.white)
                    .overlay(
                        Circle()
                            .strokeBorder(Color.black.opacity(colorScheme == .dark ? 0.25 : 0.16), lineWidth: 0.75)
                    )
                    .shadow(color: Color.black.opacity(0.18), radius: 2.5, y: 1)
                    .frame(width: thumbSize, height: thumbSize)
                    .offset(x: thumbX)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let rawFrac = (drag.location.x - thumbSize / 2) / usableW
                        let rawPct = Int((min(max(rawFrac, 0), 1) * 100.0).rounded())
                        let hitCeiling = isLowerBound && (rawPct > allowedRange.upperBound || (allowedRange.lowerBound == allowedRange.upperBound && drag.translation.width > 3))
                        let hitFloor = !isLowerBound && (rawPct < allowedRange.lowerBound || (allowedRange.lowerBound == allowedRange.upperBound && drag.translation.width < -3))
                        if hitCeiling || hitFloor {
                            if !didNotifyBlockedThisDrag {
                                didNotifyBlockedThisDrag = true
                                onBoundaryBlocked()
                            }
                        } else {
                            didNotifyBlockedThisDrag = false
                        }
                        let clamped = min(max(rawPct, allowedRange.lowerBound), allowedRange.upperBound)
                        if clamped != value {
                            onChange(clamped)
                        }
                    }
                    .onEnded { _ in
                        didNotifyBlockedThisDrag = false
                    }
            )
        }
        .frame(height: 24)
    }
}
