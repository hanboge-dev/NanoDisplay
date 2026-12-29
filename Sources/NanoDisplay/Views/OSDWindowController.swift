import SwiftUI
import AppKit
import QuartzCore

enum OSDKind {
    case volume(segments: Double, muted: Bool)
    case brightness(segments: Double)

    var segments: Double {
        switch self {
        case .volume(let segments, _): return min(max(segments, 0), 16)
        case .brightness(let segments): return min(max(segments, 0), 16)
        }
    }

    var isMuted: Bool {
        if case .volume(let segments, let muted) = self {
            return muted || segments <= 0.001
        }
        return false
    }

    var iconName: String {
        switch self {
        case .volume(let segments, let muted):
            if muted || segments <= 0.001 { return "speaker.slash.fill" }
            let pct = segments / 16.0
            if pct < 0.34 { return "speaker.wave.1.fill" }
            if pct < 0.67 { return "speaker.wave.2.fill" }
            return "speaker.wave.3.fill"
        case .brightness:
            return "sun.max.fill"
        }
    }
}

@MainActor
private final class OSDViewModel: ObservableObject {
    @Published var animatedProgress: Double = 0
    @Published var iconName: String = "speaker.wave.2.fill"
    @Published var isMuted: Bool = false
    @Published var pillWidth: CGFloat = 304
    @Published var pillHeight: CGFloat = 64
    @Published var uiScale: CGFloat = 1.0
    @Published var edgeBounceX: CGFloat = 0
}

/// Animatable 16-segment track matching macOS 27's native crisp sliced-capsule bar
/// (rounded outer ends, clean razor-sharp vertical inner cuts, 60–180 Hz silky spring glide).
private struct AnimatedSegmentedTrack: View, Animatable {
    var progress: Double
    let barHeight: CGFloat
    let spacing: CGFloat

    private let totalSegments = 16

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(0..<totalSegments, id: \.self) { index in
                let rawFill = min(max(progress - Double(index), 0.0), 1.0)
                let fill = rawFill < 0.012 ? 0.0 : (rawFill > 0.988 ? 1.0 : rawFill)

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 0.75, style: .continuous)
                            .fill(Color.white.opacity(0.36))

                        if fill > 0 {
                            RoundedRectangle(cornerRadius: 0.75, style: .continuous)
                                .fill(Color.white.opacity(0.55 + 0.45 * fill))
                                .frame(width: max(geo.size.width * CGFloat(fill), 0))
                        }
                    }
                }
                .frame(height: barHeight)
            }
        }
        .clipShape(Capsule())
    }
}

/// Pure foreground content embedded directly inside Apple's native NSGlassEffectView.
private struct OSDGlassContentView: View {
    @ObservedObject var model: OSDViewModel

    var body: some View {
        let s = model.uiScale

        HStack(spacing: 14 * s) {
            Image(systemName: model.iconName)
                .font(.system(size: 22 * s, weight: .medium))
                .foregroundStyle(model.isMuted ? Color.white.opacity(0.55) : Color.white)
                .shadow(color: Color.black.opacity(0.10), radius: 1.0, y: 0.5)
                .frame(width: 25 * s, height: 25 * s)
                .contentTransition(.symbolEffect(.replace))

            AnimatedSegmentedTrack(
                progress: model.animatedProgress,
                barHeight: 4.5 * s,
                spacing: 1.5 * s
            )
        }
        .padding(.leading, 22 * s)
        .padding(.trailing, 24 * s)
        .offset(x: model.edgeBounceX)
        .frame(width: model.pillWidth, height: model.pillHeight)
    }
}

/// Fallback frosted capsule for macOS 14–15 (and "Classic Frosted" mode) with crisp high-contrast dark smoky glass
/// so white speaker icon & 16-segment ticks stay razor-sharp on bright white windows AND dark wallpapers alike.
private struct LegacyVisualEffectBackground: NSViewRepresentable {
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.appearance = NSAppearance(named: .vibrantDark)
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        v.wantsLayer = true
        v.layer?.cornerRadius = cornerRadius
        v.layer?.masksToBounds = true
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.appearance = NSAppearance(named: .vibrantDark)
        nsView.layer?.cornerRadius = cornerRadius
    }
}

private struct LegacyOSDPillView: View {
    @ObservedObject var model: OSDViewModel
    let edgeInset: CGFloat

    var body: some View {
        ZStack {
            LegacyVisualEffectBackground(cornerRadius: model.pillHeight / 2.0)
                .clipShape(Capsule())
            Capsule()
                .fill(Color(white: 0.12).opacity(0.42))
            Capsule()
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.32), Color.white.opacity(0.10)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.85
                )
            OSDGlassContentView(model: model)
        }
        .frame(width: model.pillWidth, height: model.pillHeight)
        .shadow(color: Color.black.opacity(0.18), radius: 8, x: 0, y: 3)
        .padding(edgeInset)
    }
}

@MainActor
final class OSDWindowController {
    static let shared = OSDWindowController()

    private let viewModel = OSDViewModel()
    private var panel: NSPanel?
    private var glassBackgroundView: NSView?
    private var hideWorkItem: DispatchWorkItem?
    private var lastTargetProgress: Double?

    // Native macOS 27 Liquid Glass HUD exact calibrated dimensions (points)
    private static let basePillWidth: CGFloat = 304
    private static let basePillHeight: CGFloat = 64
    private static let baseRightMargin: CGFloat = 53
    private static let baseTopMargin: CGFloat = 11
    /// Transparent breathing room around NSGlassEffectView so its curved optical rim is never clipped by NSPanel bounds.
    private static let glassEdgeInset: CGFloat = 12

    private init() {}

    func show(_ kind: OSDKind, fromSegments: Double? = nil, on displayID: CGDirectDisplayID? = nil) {
        if AppSettings.shared.osdStyle == .off {
            hideImmediately()
            return
        }

        let screen = targetScreen(for: displayID) ?? NSScreen.main
        let metrics = layoutMetrics(for: screen)

        viewModel.pillWidth = metrics.pillWidth
        viewModel.pillHeight = metrics.pillHeight
        viewModel.uiScale = metrics.scale

        let panel = ensurePanel(metrics: metrics)
        updateGlassMetrics(metrics)

        let wasVisible = panel.isVisible && panel.alphaValue > 0.1
        let targetProgress = kind.isMuted ? 0.0 : kind.segments
        let hitBoundary: CGFloat = {
            guard wasVisible, let prev = lastTargetProgress else { return 0 }
            if targetProgress >= 16.0 && prev >= 16.0 { return 3.0 }
            if targetProgress <= 0.0 && prev <= 0.0 { return -3.0 }
            return 0
        }()
        lastTargetProgress = targetProgress

        viewModel.iconName = kind.iconName
        viewModel.isMuted = kind.isMuted

        if wasVisible {
            withAnimation(.interactiveSpring(response: 0.22, dampingFraction: 0.86, blendDuration: 0.08)) {
                viewModel.animatedProgress = targetProgress
            }
            if hitBoundary != 0 {
                triggerBoundaryBounce(offset: hitBoundary)
            }
        } else {
            let initialProgress = fromSegments.map { min(max($0, 0), 16) } ?? targetProgress
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) {
                viewModel.animatedProgress = initialProgress
                viewModel.edgeBounceX = 0
            }
            if abs(targetProgress - initialProgress) > 0.01 {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    withAnimation(.interactiveSpring(response: 0.24, dampingFraction: 0.86, blendDuration: 0.08)) {
                        self.viewModel.animatedProgress = targetProgress
                    }
                }
            }
        }

        let targetFrame = metrics.windowFrame
        if !wasVisible {
            let startFrame = NSRect(
                x: targetFrame.origin.x,
                y: targetFrame.origin.y + 4,
                width: targetFrame.width,
                height: targetFrame.height
            )
            panel.setFrame(startFrame, display: true)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                panel.animator().alphaValue = 1
                panel.animator().setFrame(targetFrame, display: true)
            }
        } else {
            if abs(panel.frame.origin.x - targetFrame.origin.x) > 1
                || abs(panel.frame.origin.y - targetFrame.origin.y) > 1
                || abs(panel.frame.width - targetFrame.width) > 1
                || abs(panel.frame.height - targetFrame.height) > 1 {
                panel.setFrame(targetFrame, display: true)
            }
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }

        hideWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, let panel = self.panel else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.28
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 0
            }, completionHandler: {
                Task { @MainActor in
                    if panel.alphaValue < 0.05 {
                        panel.orderOut(nil)
                        self.lastTargetProgress = nil
                    }
                }
            })
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.25, execute: item)
    }

    func hideImmediately() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        panel?.alphaValue = 0
        panel?.orderOut(nil)
        lastTargetProgress = nil
    }

    /// Rebuilds the OSD window on next show when the user switches OSD style (auto / classic / off).
    func reloadStyle() {
        hideImmediately()
        panel?.close()
        panel = nil
        glassBackgroundView = nil
    }

    /// Shows a quick volume OSD preview using the currently selected style.
    func previewOSD() {
        guard AppSettings.shared.osdStyle != .off else { return }
        show(.volume(segments: 10, muted: false), fromSegments: 7, on: nil)
    }

    private func triggerBoundaryBounce(offset: CGFloat) {
        withAnimation(.spring(response: 0.14, dampingFraction: 0.7)) {
            viewModel.edgeBounceX = offset
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) { [weak self] in
            withAnimation(.spring(response: 0.22, dampingFraction: 0.72)) {
                self?.viewModel.edgeBounceX = 0
            }
        }
    }

    // MARK: - Resolution-Adaptive Geometry

    private struct LayoutMetrics {
        let scale: CGFloat
        let pillWidth: CGFloat
        let pillHeight: CGFloat
        let windowFrame: NSRect
    }

    private func layoutMetrics(for screen: NSScreen?) -> LayoutMetrics {
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let rawScale: CGFloat
        if visible.width < 1100 {
            rawScale = max(0.80, min(1.0, visible.width / 1100.0))
        } else {
            rawScale = 1.0
        }

        let maxAllowedWidth = max(180, visible.width - 28)
        let pillWidth = min((Self.basePillWidth * rawScale).rounded(), maxAllowedWidth)
        let effectiveScale = pillWidth / Self.basePillWidth
        let pillHeight = (Self.basePillHeight * effectiveScale).rounded()

        let rightMargin: CGFloat = max(12, (Self.baseRightMargin * effectiveScale).rounded())
        let topMargin: CGFloat = max(8, (Self.baseTopMargin * effectiveScale).rounded())

        let pillX = max(visible.minX + 10, visible.maxX - pillWidth - rightMargin)
        let pillY = max(visible.minY + 10, visible.maxY - pillHeight - topMargin)

        let inset = Self.glassEdgeInset
        let windowFrame = NSRect(
            x: pillX - inset,
            y: pillY - inset,
            width: pillWidth + inset * 2,
            height: pillHeight + inset * 2
        )
        return LayoutMetrics(
            scale: effectiveScale,
            pillWidth: pillWidth,
            pillHeight: pillHeight,
            windowFrame: windowFrame
        )
    }

    private func updateGlassMetrics(_ metrics: LayoutMetrics) {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), let glass = glassBackgroundView as? NSGlassEffectView {
            let inset = Self.glassEdgeInset
            let targetRect = NSRect(x: inset, y: inset, width: metrics.pillWidth, height: metrics.pillHeight)
            if glass.frame != targetRect {
                glass.frame = targetRect
            }
            glass.cornerRadius = metrics.pillHeight / 2.0
        }
        #endif
    }

    private func installLegacyPill(into p: NSPanel) {
        let hosting = NSHostingController(rootView: LegacyOSDPillView(model: viewModel, edgeInset: Self.glassEdgeInset))
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor.clear.cgColor
        p.contentViewController = hosting
        glassBackgroundView = nil
    }

    private func ensurePanel(metrics: LayoutMetrics) -> NSPanel {
        if let existing = panel {
            return existing
        }
        let p = NSPanel(
            contentRect: metrics.windowFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        // Native macOS 27 Liquid Glass HUD has zero dark window drop shadow so edges stay crisp & luminous
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 1)
        p.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]

        let preferClassic = (AppSettings.shared.osdStyle == .classic)
        #if compiler(>=6.2)
        if !preferClassic, #available(macOS 26.0, *) {
            // Transparent container gives NSGlassEffectView breathing room so left/right semicircular rims are never clipped
            let container = NSView(frame: NSRect(origin: .zero, size: metrics.windowFrame.size))
            container.wantsLayer = true
            container.layer?.backgroundColor = NSColor.clear.cgColor
            container.autoresizingMask = [.width, .height]

            let inset = Self.glassEdgeInset
            let glass = NSGlassEffectView(
                frame: NSRect(x: inset, y: inset, width: metrics.pillWidth, height: metrics.pillHeight)
            )
            glass.style = .clear
            glass.cornerRadius = metrics.pillHeight / 2.0
            glass.tintColor = NSColor(white: 0.24, alpha: 0.18)

            let hostingView = NSHostingView(rootView: OSDGlassContentView(model: viewModel))
            hostingView.frame = glass.bounds
            hostingView.autoresizingMask = [.width, .height]
            hostingView.wantsLayer = true
            hostingView.layer?.backgroundColor = NSColor.clear.cgColor
            glass.contentView = hostingView

            container.addSubview(glass)
            p.contentView = container
            glassBackgroundView = glass
        } else {
            installLegacyPill(into: p)
        }
        #else
        installLegacyPill(into: p)
        #endif

        panel = p
        return p
    }

    private func targetScreen(for displayID: CGDirectDisplayID?) -> NSScreen? {
        guard let displayID else { return NSScreen.main }
        return NSScreen.screens.first { screen in
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                return CGDirectDisplayID(num.uint32Value) == displayID
            }
            return false
        }
    }
}
