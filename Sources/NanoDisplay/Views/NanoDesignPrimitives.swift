import SwiftUI

/// Unified button visual roles across all NanoDisplay settings views so every page shares
/// one crisp, cohesive modern macOS design language (zero legacy boxy NSButton bevels).
enum NanoButtonRole {
    case primary
    case secondary
    case destructive
    case success
}

/// Modern macOS action button with consistent height, 8pt continuous corners, hairline border, and hover feedback.
struct NanoActionButton: View {
    let title: String
    let systemImage: String?
    let role: NanoButtonRole
    let height: CGFloat
    let isDisabled: Bool
    let action: () -> Void

    @State private var isHovered: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    init(
        _ title: String,
        systemImage: String? = nil,
        role: NanoButtonRole = .secondary,
        height: CGFloat = 26,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.role = role
        self.height = height
        self.isDisabled = disabled
        self.action = action
    }

    var body: some View {
        Button {
            if !isDisabled {
                action()
            }
        } label: {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: height >= 26 ? 11.5 : 11, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: height >= 26 ? 12.5 : 12, weight: role == .primary || role == .success ? .semibold : .medium))
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, height >= 26 ? 12 : 10)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(backgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 0.75)
            )
            .foregroundStyle(foregroundColor)
            .shadow(
                color: shadowColor,
                radius: role == .secondary && !isDisabled ? 1.0 : 0,
                y: 0.5
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovering in
            isHovered = hovering
        }
        .animation(.easeOut(duration: 0.14), value: isHovered)
    }

    private var backgroundColor: Color {
        if isDisabled {
            return colorScheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.055)
        }
        switch role {
        case .primary:
            return isHovered ? Color.accentColor.opacity(0.88) : Color.accentColor
        case .success:
            return isHovered ? Color.green.opacity(0.88) : Color.green
        case .destructive:
            return isHovered ? Color.red.opacity(colorScheme == .dark ? 0.24 : 0.16) : Color.red.opacity(colorScheme == .dark ? 0.15 : 0.09)
        case .secondary:
            if isHovered {
                return colorScheme == .dark ? Color.white.opacity(0.13) : Color.white
            }
            return colorScheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.90)
        }
    }

    private var borderColor: Color {
        if isDisabled {
            return Color.primary.opacity(0.06)
        }
        switch role {
        case .primary, .success:
            return Color.clear
        case .destructive:
            return Color.red.opacity(isHovered ? 0.45 : 0.25)
        case .secondary:
            return Color.primary.opacity(isHovered ? 0.22 : 0.12)
        }
    }

    private var foregroundColor: Color {
        if isDisabled {
            return Color.secondary.opacity(0.55)
        }
        switch role {
        case .primary, .success:
            return Color.white
        case .destructive:
            return Color.red
        case .secondary:
            return Color.primary
        }
    }

    private var shadowColor: Color {
        guard role == .secondary, !isDisabled else { return .clear }
        return colorScheme == .dark ? Color.black.opacity(0.22) : Color.black.opacity(0.05)
    }
}

/// Modern Apple-style soft-pill segmented control replacing dated flat Aqua segmented Pickers.
struct NanoSegmentedControl<Option: Hashable & Identifiable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var height: CGFloat = 28
    var fontSize: CGFloat = 12.5

    @ObservedObject private var l10n = LocalizationManager.shared
    @Namespace private var pillNamespace
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let _ = l10n.resolvedLanguage
        return HStack(spacing: 2.5) {
            ForEach(options) { option in
                let isSelected = (selection == option)
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                        selection = option
                    }
                } label: {
                    Text(title(option))
                        .font(.system(size: fontSize, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, height >= 28 ? 13 : 10)
                        .frame(height: height - 5)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(colorScheme == .dark ? Color.white.opacity(0.16) : Color.white)
                                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.08), radius: 2, y: 0.75)
                                    .matchedGeometryEffect(id: "activeSegment", in: pillNamespace)
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2.5)
        .frame(height: height)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.055))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
        )
    }
}
