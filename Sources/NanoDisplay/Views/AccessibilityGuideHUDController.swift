import AppKit
import SwiftUI
import CoreGraphics
import ApplicationServices

/// Floating, non-activating guide HUD that magnetically locks directly above macOS System Settings'
/// Accessibility ("设备控制和数据访问") list pane and tracks System Settings in real time as it moves.
/// Renders a native System-Settings-style `NanoDisplay` row where dragging anywhere on the entire row
/// drags `/Applications/NanoDisplay.app` straight down into the list underneath.
@MainActor
public final class AccessibilityGuideHUDController: NSObject {
    public static let shared = AccessibilityGuideHUDController()

    private var panel: NSPanel?
    private var trackingTimer: Timer?
    private var appActivateObserver: NSObjectProtocol?
    private var pollCounter: Int = 0
    private var hasSeenSystemSettings: Bool = false
    private var missingSystemSettingsTicks: Int = 0
    private var launchGraceUntil: Date = .distantPast
    private var autoDismissWorkItem: DispatchWorkItem?
    private let viewModel = GuideHUDViewModel()
    /// Strictly read-only flag during an active NSDraggingSession:
    /// NEVER mutate panel.ignoresMouseEvents, alphaValue, visibility, or frame mid-drag (mutating a drag-source window deadlocks CoreDrag).
    fileprivate var isActivelyDragging: Bool = false

    private override init() {
        super.init()
    }

    public func show(isPostUpgrade: Bool, canToggleExistingSwitch: Bool = false) {
        if MediaKeyController.shared.isAccessibilityGranted {
            dismiss()
            return
        }

        viewModel.isGranted = false
        viewModel.isPostUpgrade = isPostUpgrade
        viewModel.canToggleExistingSwitch = canToggleExistingSwitch
        hasSeenSystemSettings = false
        missingSystemSettingsTicks = 0
        pollCounter = 0
        launchGraceUntil = Date().addingTimeInterval(2.0)

        let hudView = AccessibilityGuideHUDView(
            viewModel: viewModel,
            onClose: { [weak self] in self?.dismiss() }
        )

        if let existing = panel {
            updatePositionLockedToSystemSettings(existing, fallbackToScreenCenter: true)
            existing.orderFrontRegardless()
        } else {
            let hosting = NSHostingController(rootView: hudView)
            hosting.sizingOptions = [.preferredContentSize]
            hosting.view.wantsLayer = true
            hosting.view.layer?.backgroundColor = NSColor.clear.cgColor

            let p = GuideFloatingPanel(
                contentRect: NSRect(x: 0, y: 0, width: 252, height: 32),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.level = .floating
            p.isMovableByWindowBackground = false
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.contentViewController = hosting

            p.setContentSize(NSSize(width: 252, height: 32))
            updatePositionLockedToSystemSettings(p, fallbackToScreenCenter: true)
            p.alphaValue = 0
            p.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                p.animator().alphaValue = 1
            }
            panel = p
        }

        startTrackingAndPolling()
        scheduleAutoDismiss(after: 180)
    }

    public func dismiss() {
        trackingTimer?.invalidate()
        trackingTimer = nil
        if let obs = appActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            appActivateObserver = nil
        }
        autoDismissWorkItem?.cancel()
        autoDismissWorkItem = nil

        guard let p = panel else { return }
        panel = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            p.animator().alphaValue = 0
        }, completionHandler: {
            p.orderOut(nil)
        })
    }

    // MARK: - Real-Time System Settings Window Tracking (Zero Permissions Needed)

    private func startTrackingAndPolling() {
        trackingTimer?.invalidate()
        if let obs = appActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        // Instant 0ms hide/restore when user switches away from or back to System Settings
        appActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let p = self.panel else { return }
                self.syncVisibilityWithSystemSettingsForeground(p)
            }
        }

        // 20 Hz lightweight CGWindowBounds tracking for silky-smooth magnetic lock;
        // AXIsProcessTrusted checked every 10 ticks (0.5s).
        trackingTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let p = self.panel else { return }
                self.pollCounter += 1

                // Never mutate panel frame or visibility while CoreDrag owns an active dragging session
                if !self.isActivelyDragging {
                    self.updatePositionLockedToSystemSettings(p, fallbackToScreenCenter: false)
                    self.syncVisibilityWithSystemSettingsForeground(p)
                }

                if self.pollCounter % 10 == 0 && !self.viewModel.isGranted {
                    if MediaKeyController.shared.isAccessibilityGranted {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                            self.viewModel.isGranted = true
                        }
                        p.orderFrontRegardless()
                        self.scheduleAutoDismiss(after: 1.1)
                    } else {
                        MediaKeyController.shared.pollPermissionUncachedNow()
                    }
                }
            }
        }
    }

    private func syncVisibilityWithSystemSettingsForeground(_ p: NSPanel) {
        if viewModel.isGranted || isActivelyDragging {
            if !p.isVisible { p.orderFrontRegardless() }
            return
        }
        let frontBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let isSystemSettingsFront = (frontBundleID == "com.apple.systempreferences")
        let inLaunchGrace = Date() < launchGraceUntil && (frontBundleID == Bundle.main.bundleIdentifier)

        if isSystemSettingsFront || inLaunchGrace {
            if !p.isVisible {
                updatePositionLockedToSystemSettings(p, fallbackToScreenCenter: false)
                p.orderFrontRegardless()
            }
        } else {
            if p.isVisible {
                p.orderOut(nil)
            }
        }
    }

    private func updatePositionLockedToSystemSettings(_ p: NSPanel, fallbackToScreenCenter: Bool) {
        if let cgRect = Self.systemSettingsWindowCGRect() {
            hasSeenSystemSettings = true
            missingSystemSettingsTicks = 0

            guard let primaryScreen = NSScreen.screens.first else { return }
            let primaryHeight = primaryScreen.frame.height
            let winBottomY = primaryHeight - (cgRect.origin.y + cgRect.height)
            let winAppKitRect = NSRect(x: cgRect.origin.x, y: winBottomY, width: cgRect.width, height: cgRect.height)

            // Find the screen currently hosting System Settings for clamping
            let hostScreen = NSScreen.screens.first(where: { $0.frame.intersects(winAppKitRect) }) ?? primaryScreen
            let visible = hostScreen.visibleFrame

            let hudSize = p.frame.size
            // Tuck neatly inside the open middle-right whitespace of the System Settings list,
            // clear of app names on the left and toggle switches (~72 pt) on the right.
            var targetX = cgRect.origin.x + cgRect.width - 74 - hudSize.width
            let minListX = cgRect.origin.x + (cgRect.width > 560 ? 226 : 16)
            targetX = max(targetX, minListX)
            targetX = min(max(targetX, visible.minX + 8), visible.maxX - hudSize.width - 8)

            // Vertically centered in the list area
            var targetY = winBottomY + (cgRect.height - hudSize.height) * 0.48
            targetY = min(max(targetY, visible.minY + 12), visible.maxY - hudSize.height - 12)

            let targetOrigin = NSPoint(x: round(targetX), y: round(targetY))
            if abs(p.frame.origin.x - targetOrigin.x) >= 1 || abs(p.frame.origin.y - targetOrigin.y) >= 1 {
                p.setFrameOrigin(targetOrigin)
            }
            return
        }

        // If System Settings was previously visible and has now been closed for > 1.2s, auto-dismiss HUD
        if hasSeenSystemSettings && !viewModel.isGranted {
            missingSystemSettingsTicks += 1
            if missingSystemSettingsTicks >= 24 {
                dismiss()
                return
            }
        }

        if fallbackToScreenCenter {
            let screen = NSScreen.main ?? NSScreen.screens.first
            guard let visible = screen?.visibleFrame else { return }
            let size = p.frame.size
            let x = visible.midX - size.width / 2
            let y = visible.maxY - size.height - 28
            p.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
        }
    }

    private static func systemSettingsWindowCGRect() -> CGRect? {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences")
        guard !apps.isEmpty else { return nil }
        let pids = Set(apps.map(\.processIdentifier))
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }

        var bestRect: CGRect?
        var bestArea: CGFloat = 0
        for w in list {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                  let layer = w[kCGWindowLayer as String] as? Int, layer == 0,
                  let bounds = w[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"],
                  let width = bounds["Width"], let height = bounds["Height"],
                  width >= 300, height >= 200 else {
                continue
            }
            let area = width * height
            if area > bestArea {
                bestArea = area
                bestRect = CGRect(x: x, y: y, width: width, height: height)
            }
        }
        return bestRect
    }

    private func scheduleAutoDismiss(after seconds: TimeInterval) {
        autoDismissWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.dismiss()
        }
        autoDismissWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }
}

private final class GuideFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class GuideHUDViewModel: ObservableObject {
    @Published var isGranted: Bool = false
    @Published var isPostUpgrade: Bool = false
    @Published var canToggleExistingSwitch: Bool = false
}

// MARK: - Single-Row Compact Floating System-Settings-Style Draggable Card

private struct AccessibilityGuideHUDView: View {
    @ObservedObject var viewModel: GuideHUDViewModel
    let onClose: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if viewModel.isGranted {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.green)

                    Text("键盘控制已开启")
                        .font(.system(size: 13, weight: .semibold))
                        .fixedSize(horizontal: true, vertical: false)

                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 10)
                .frame(width: 252, height: 32)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.green.opacity(0.45), lineWidth: 0.85)
                )
            } else {
                let hintText = viewModel.canToggleExistingSwitch ? "开启或拖入" : "拖入列表"
                let tooltipText = viewModel.canToggleExistingSwitch
                    ? "列表中已有 NanoDisplay 时直接打开右侧开关即可；若已移除，按住卡片任意位置拖入列表"
                    : "按住卡片任意位置，拖入系统设置列表即可"
                ZStack(alignment: .trailing) {
                    DraggableAppRowRepresentable(colorScheme: colorScheme, hintText: hintText)
                        .frame(width: 252, height: 32)
                        .help(tooltipText)

                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 17, height: 17)
                            .background(Color.primary.opacity(0.06), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 8)
                    .help("关闭引导")
                }
                .frame(width: 252, height: 32)
            }
        }
    }
}

/// Single-row native AppKit `NSDraggingSource` (`236 x 44 pt`) styled like a compact macOS System Settings row:
/// `[ ND ]  NanoDisplay      拖入列表  ✕`. Grabbing anywhere on the card lifts the entire row for drag-and-drop.
private struct DraggableAppRowRepresentable: NSViewRepresentable {
    let colorScheme: ColorScheme
    let hintText: String

    func makeNSView(context: Context) -> DraggableAppRowNSView {
        let view = DraggableAppRowNSView()
        view.setHintText(hintText)
        return view
    }

    func updateNSView(_ nsView: DraggableAppRowNSView, context: Context) {
        nsView.applyAppearance(isDark: colorScheme == .dark)
        nsView.setHintText(hintText)
    }
}

private final class DraggableAppRowNSView: NSView, NSDraggingSource {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "NanoDisplay")
    private let hintLabel = NSTextField(labelWithString: "拖入列表")
    private var mouseDownPoint: NSPoint?
    private var isHovered = false
    private var isDarkMode = false
    private var trackingAreaRef: NSTrackingArea?

    func setHintText(_ text: String) {
        if hintLabel.stringValue != text {
            hintLabel.stringValue = text
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        iconView.image = NSApp.applicationIconImage
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        hintLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(hintLabel)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 22),
            iconView.heightAnchor.constraint(equalToConstant: 22),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 7),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            hintLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -31),
            hintLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        refreshCardStyle()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyAppearance(isDark: Bool) {
        isDarkMode = isDark
        titleLabel.textColor = isDark ? .white : .labelColor
        hintLabel.textColor = isDark ? NSColor.white.withAlphaComponent(0.55) : .secondaryLabelColor
        refreshCardStyle()
    }

    private func refreshCardStyle() {
        guard let layer else { return }
        if isDarkMode {
            layer.backgroundColor = NSColor(white: isHovered ? 0.24 : 0.19, alpha: 0.96).cgColor
            layer.borderWidth = isHovered ? 1.0 : 0.75
            layer.borderColor = isHovered
                ? NSColor.controlAccentColor.withAlphaComponent(0.75).cgColor
                : NSColor.white.withAlphaComponent(0.18).cgColor
        } else {
            layer.backgroundColor = NSColor.white.withAlphaComponent(isHovered ? 1.0 : 0.97).cgColor
            layer.borderWidth = isHovered ? 1.0 : 0.75
            layer.borderColor = isHovered
                ? NSColor.controlAccentColor.withAlphaComponent(0.70).cgColor
                : NSColor.black.withAlphaComponent(0.10).cgColor
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        refreshCardStyle()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refreshCardStyle()
    }

    // Critical: allow single press-and-drag directly while System Settings remains active underneath
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
    }

    private func renderRowDragImage() -> NSImage {
        let size = bounds.size
        let isDark = isDarkMode
        return NSImage(size: size, flipped: false) { rect in
            let cardRect = rect.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: cardRect, xRadius: 9, yRadius: 9)

            let fill = isDark
                ? NSColor(white: 0.22, alpha: 0.96)
                : NSColor(white: 1.0, alpha: 0.98)
            fill.setFill()
            path.fill()

            let stroke = NSColor.controlAccentColor.withAlphaComponent(0.65)
            stroke.setStroke()
            path.lineWidth = 1.0
            path.stroke()

            let iconRect = NSRect(x: 8, y: (rect.height - 22) / 2, width: 22, height: 22)
            NSApp.applicationIconImage.draw(in: iconRect)

            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13.5, weight: .medium),
                .foregroundColor: isDark ? NSColor.white : NSColor.labelColor
            ]
            let title = NSAttributedString(string: "NanoDisplay", attributes: attrs)
            let titleSize = title.size()
            let titleOrigin = NSPoint(x: 8 + 22 + 7, y: (rect.height - titleSize.height) / 2)
            title.draw(at: titleOrigin)
            return true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        let dist = hypot(current.x - start.x, current.y - start.y)
        guard dist >= 2 else { return }
        mouseDownPoint = nil

        let appURL = Bundle.main.bundleURL as NSURL
        let dragItem = NSDraggingItem(pasteboardWriter: appURL)
        // Lift the entire System-Settings-style row card as the drag preview (preserving exact grab offset)
        dragItem.setDraggingFrame(bounds, contents: renderRowDragImage())

        AccessibilityGuideHUDController.shared.isActivelyDragging = true
        beginDraggingSession(with: [dragItem], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        return .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        AccessibilityGuideHUDController.shared.isActivelyDragging = false
    }
}
