import AppKit
import CoreGraphics
import QuartzCore

private final class SolidBlackView: NSView {
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        dirtyRect.fill()
    }
}

private final class BlackoutPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Prevent macOS from pushing the blackout panel below the top menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Click-through, non-activating pure black dimming overlay panel per display.
/// Covers 100% of the screen (including menu bar and Dock), while NanoDisplay's
/// own floating menu bar panel and OSD sit at higher window levels above it.
@MainActor
final class DeepDimmingController {
    static let shared = DeepDimmingController()

    private var overlayPanels: [CGDirectDisplayID: BlackoutPanel] = [:]
    private var currentAlphas: [CGDirectDisplayID: CGFloat] = [:]

    private init() {}

    /// Sets software dimming opacity (0.0 = completely off/hidden, 1.0 = true pitch black).
    func setDimmingAlpha(_ alpha: CGFloat, for displayID: CGDirectDisplayID, animated: Bool = false) {
        let clamped = min(max(alpha, 0), 1)
        let prev = currentAlphas[displayID] ?? 0
        currentAlphas[displayID] = clamped

        if clamped <= 0.005 {
            guard let win = overlayPanels[displayID], win.isVisible else { return }
            if animated {
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.16
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    win.animator().alphaValue = 0
                }, completionHandler: {
                    Task { @MainActor in
                        if (self.currentAlphas[displayID] ?? 0) <= 0.005 {
                            win.orderOut(nil)
                        }
                    }
                })
            } else {
                win.alphaValue = 0
                win.orderOut(nil)
            }
            return
        }

        guard let screen = screen(for: displayID) else { return }
        let panel = ensureOverlayPanel(for: displayID, frame: screen.frame)
        if panel.frame != screen.frame {
            panel.setFrame(screen.frame, display: true)
            panel.contentView?.frame = NSRect(origin: .zero, size: screen.frame.size)
        }
        panel.contentView?.needsDisplay = true

        let wasHidden = !panel.isVisible || prev <= 0.005
        if animated && wasHidden {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().alphaValue = clamped
            }
        } else {
            panel.alphaValue = clamped
            panel.orderFrontRegardless()
        }
    }

    func currentAlpha(for displayID: CGDirectDisplayID) -> CGFloat {
        currentAlphas[displayID] ?? 0
    }

    func clearAll() {
        for (_, win) in overlayPanels {
            win.alphaValue = 0
            win.orderOut(nil)
        }
        currentAlphas.removeAll()
    }

    func clear(for displayID: CGDirectDisplayID, animated: Bool = false) {
        setDimmingAlpha(0, for: displayID, animated: animated)
    }

    private func ensureOverlayPanel(for displayID: CGDirectDisplayID, frame: NSRect) -> BlackoutPanel {
        if let existing = overlayPanels[displayID] {
            return existing
        }
        let panel = BlackoutPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.backgroundColor = .black
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        // Float above normal windows, Dock, and menu bar; NanoDisplay's own panel & OSD sit higher
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) - 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false

        let blackView = SolidBlackView(frame: NSRect(origin: .zero, size: frame.size))
        blackView.wantsLayer = true
        blackView.layer?.backgroundColor = NSColor.black.cgColor
        blackView.autoresizingMask = [.width, .height]
        panel.contentView = blackView

        overlayPanels[displayID] = panel
        return panel
    }

    private func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        if let matched = NSScreen.screens.first(where: { screen in
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                return CGDirectDisplayID(num.uint32Value) == displayID
            }
            return false
        }) {
            return matched
        }
        return CGDisplayIsMain(displayID) != 0 ? NSScreen.main : nil
    }
}
