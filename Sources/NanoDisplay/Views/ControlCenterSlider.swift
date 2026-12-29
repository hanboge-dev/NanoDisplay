import SwiftUI

/// Sleek Apple Control Center style capsule slider with icon inside track & silky spring physics.
struct ControlCenterSlider: View {
    let icon: String
    let title: String
    let value: Int
    let range: ClosedRange<Int>
    var isDimmed: Bool = false
    var muteAtLowerEdge: Bool = false
    var barHeight: CGFloat = 24
    var titleFontSize: CGFloat = 11.5
    var onIconTap: (() -> Void)? = nil
    let onChange: (Int) -> Void

    @State private var isDragging = false
    @State private var startedOnIcon = false
    @State private var hasDragged = false
    @ObservedObject private var l10n = LocalizationManager.shared
    @Environment(\.colorScheme) private var colorScheme

    private var fraction: CGFloat {
        if isDimmed || (muteAtLowerEdge && value <= 0) {
            return 0
        }
        let span = max(range.upperBound - range.lowerBound, 1)
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        return CGFloat(clamped - range.lowerBound) / CGFloat(span)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: titleFontSize, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(isDimmed ? l10n.localized("slider.muted") : "\(value)%")
                    .font(.system(size: titleFontSize, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
                    .contentTransition(.numericText())
            }

            GeometryReader { geo in
                let h = geo.size.height
                let w = max(geo.size.width, h)
                let fillWidth = isDimmed ? h : max(h, w * fraction)

                ZStack(alignment: .leading) {
                    // Track
                    Capsule()
                        .fill(colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.08))

                    // Filled capsule
                    Capsule()
                        .fill(
                            isDimmed
                                ? (colorScheme == .dark ? Color.white.opacity(0.22) : Color.black.opacity(0.14))
                                : (colorScheme == .dark ? Color.white.opacity(0.92) : Color.white)
                        )
                        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.12 : 0.14), radius: 2.5, y: 1)
                        .frame(width: fillWidth)
                        .animation(isDragging ? nil : .spring(response: 0.22, dampingFraction: 0.85), value: fillWidth)

                    // Icon tucked inside the left cap (tapping cleanly triggers onIconTap without drag conflict)
                    Image(systemName: icon)
                        .font(.system(size: barHeight * 0.46, weight: .semibold))
                        .foregroundStyle(
                            isDimmed
                                ? Color.secondary
                                : (colorScheme == .dark ? Color.black.opacity(0.78) : Color.black.opacity(0.68))
                        )
                        .frame(width: h, height: h)
                        .allowsHitTesting(false)
                }
                .overlay(
                    Capsule()
                        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08), lineWidth: 0.5)
                )
                .contentShape(Capsule())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            if !isDragging {
                                isDragging = true
                                startedOnIcon = (onIconTap != nil && drag.startLocation.x <= h + 2)
                                hasDragged = false
                            }
                            if startedOnIcon && !hasDragged && abs(drag.translation.width) < 3.5 {
                                return
                            }
                            hasDragged = true
                            let usable = max(w - h, 1)
                            let raw = (drag.location.x - h / 2) / usable
                            let clamped = min(max(raw, 0), 1)
                            let next: Int
                            if muteAtLowerEdge && clamped <= 0.035 {
                                next = 0
                            } else if clamped <= 0.035 {
                                next = range.lowerBound
                            } else if clamped >= 0.985 {
                                next = range.upperBound
                            } else {
                                let span = Double(range.upperBound - range.lowerBound)
                                next = range.lowerBound + Int((Double(clamped) * span).rounded())
                            }
                            if next != value {
                                onChange(next)
                            }
                        }
                        .onEnded { _ in
                            if startedOnIcon && !hasDragged {
                                onIconTap?()
                            }
                            isDragging = false
                            startedOnIcon = false
                            hasDragged = false
                        }
                )
            }
            .frame(height: barHeight)
        }
    }
}
