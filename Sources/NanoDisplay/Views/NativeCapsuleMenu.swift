import SwiftUI
import AppKit

/// A single selectable entry inside `NativeCapsuleMenu`.
struct NativeMenuOption: Identifiable, Equatable {
    let id: String
    let title: String
    let isSelected: Bool
    let isDividerBefore: Bool

    init(id: String, title: String, isSelected: Bool, isDividerBefore: Bool = false) {
        self.id = id
        self.title = title
        self.isSelected = isSelected
        self.isDividerBefore = isDividerBefore
    }
}

/// 100% clickable, macOS-native AppKit `NSMenu` popup backed by a crisp SwiftUI capsule button.
/// Unlike SwiftUI `Menu.menuStyle(.borderlessButton)` (which flattens multi-view labels or collapses empty labels),
/// every single pixel of the capsule responds immediately to clicks on macOS 14 Sonoma, 15 Sequoia, and 27+.
struct NativeCapsuleMenu: View {
    let prefix: String?
    let leadingIcon: String?
    let value: String
    let chevronName: String
    let height: CGFloat
    let cornerRadius: CGFloat
    let isCapsule: Bool
    let isHighlighted: Bool
    let fontSize: CGFloat
    let fontWeight: Font.Weight
    let maxWidth: CGFloat?
    let options: [NativeMenuOption]
    let onSelect: (String) -> Void

    @State private var isHovered: Bool = false
    @State private var anchorView: NSView?
    @Environment(\.colorScheme) private var colorScheme

    init(
        prefix: String? = nil,
        leadingIcon: String? = nil,
        value: String,
        chevronName: String = "chevron.up.chevron.down",
        height: CGFloat = 25,
        cornerRadius: CGFloat = 7,
        isCapsule: Bool = false,
        isHighlighted: Bool = false,
        fontSize: CGFloat = 12,
        fontWeight: Font.Weight = .medium,
        maxWidth: CGFloat? = nil,
        options: [NativeMenuOption],
        onSelect: @escaping (String) -> Void
    ) {
        self.prefix = prefix
        self.leadingIcon = leadingIcon
        self.value = value
        self.chevronName = chevronName
        self.height = height
        self.cornerRadius = cornerRadius
        self.isCapsule = isCapsule
        self.isHighlighted = isHighlighted
        self.fontSize = fontSize
        self.fontWeight = fontWeight
        self.maxWidth = maxWidth
        self.options = options
        self.onSelect = onSelect
    }

    var body: some View {
        Button {
            showNativeMenu()
        } label: {
            HStack(spacing: 5) {
                if let leadingIcon {
                    Image(systemName: leadingIcon)
                        .font(.system(size: max(fontSize - 2, 9.5)))
                        .foregroundStyle(.secondary)
                }
                if let prefix, !prefix.isEmpty {
                    Text(prefix)
                        .font(.system(size: max(fontSize - 0.5, 11)))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                }
                if maxWidth != nil {
                    Text(value)
                        .font(.system(size: fontSize, weight: fontWeight).monospacedDigit())
                        .foregroundStyle(isHighlighted ? Color.accentColor : .primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Text(value)
                        .font(.system(size: fontSize, weight: fontWeight).monospacedDigit())
                        .foregroundStyle(isHighlighted ? Color.accentColor : .primary)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Image(systemName: chevronName)
                    .font(.system(size: isCapsule ? 8.5 : 9.5, weight: .semibold))
                    .foregroundStyle(isHighlighted ? Color.accentColor.opacity(0.85) : .secondary)
            }
            .padding(.horizontal, isCapsule ? 10 : 10)
            .frame(maxWidth: maxWidth, alignment: .leading)
            .frame(height: height)
            .background(backgroundShape)
            .overlay(borderShape)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(AnchorViewResolver { view in
            if anchorView !== view {
                DispatchQueue.main.async {
                    anchorView = view
                }
            }
        })
        .fixedSize()
        .onHover { hovering in
            isHovered = hovering
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text([prefix, value].compactMap { $0 }.joined(separator: " ")))
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var backgroundShape: some View {
        let fillColor: Color = {
            if isHighlighted {
                return Color.accentColor.opacity(colorScheme == .dark ? 0.17 : 0.10)
            }
            if isCapsule {
                if isHovered {
                    return colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08)
                }
                return colorScheme == .dark ? Color.white.opacity(0.065) : Color.black.opacity(0.048)
            }
            if isHovered {
                return colorScheme == .dark ? Color.white.opacity(0.12) : Color.white
            }
            return colorScheme == .dark ? Color.white.opacity(0.075) : Color.white.opacity(0.88)
        }()

        if isCapsule {
            Capsule().fill(fillColor)
        } else {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(fillColor)
        }
    }

    @ViewBuilder
    private var borderShape: some View {
        let strokeColor: Color = {
            if isHighlighted {
                return Color.accentColor.opacity(0.38)
            }
            if isCapsule {
                return Color.primary.opacity(isHovered ? 0.14 : 0.07)
            }
            return Color.primary.opacity(isHovered ? 0.22 : 0.12)
        }()

        if isCapsule {
            Capsule().strokeBorder(strokeColor, lineWidth: 0.75)
        } else {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(strokeColor, lineWidth: 0.75)
        }
    }

    private func showNativeMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let handler = MenuActionBridge(onSelect: onSelect)
        objc_setAssociatedObject(menu, &MenuActionBridge.associatedKey, handler, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

        for option in options {
            if option.isDividerBefore && !menu.items.isEmpty {
                menu.addItem(.separator())
            }
            let item = NSMenuItem(title: option.title, action: #selector(MenuActionBridge.didSelect(_:)), keyEquivalent: "")
            item.target = handler
            item.representedObject = option.id
            item.state = option.isSelected ? .on : .off
            item.isEnabled = true
            menu.addItem(item)
        }

        if let view = anchorView, view.window != nil {
            // In flipped or non-flipped NSView, pop up cleanly just below the button's left edge
            let yPos: CGFloat = view.isFlipped ? (view.bounds.height + 4) : -4
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: yPos), in: view)
        } else {
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }
}

private final class MenuActionBridge: NSObject {
    static var associatedKey: UInt8 = 0
    let onSelect: (String) -> Void

    init(onSelect: @escaping (String) -> Void) {
        self.onSelect = onSelect
    }

    @objc func didSelect(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        onSelect(id)
    }
}

private struct AnchorViewResolver: NSViewRepresentable {
    let onResolve: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async { onResolve(view) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { onResolve(nsView) }
    }
}
