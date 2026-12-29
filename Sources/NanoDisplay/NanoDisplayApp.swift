import SwiftUI
import AppKit
import Combine
import QuartzCore

private final class FloatingMenuPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static let shared = AppController()

    private var statusItem: NSStatusItem?
    private var menuPanel: FloatingMenuPanel?
    private var panelHostingController: NSHostingController<MenuBarPopoverView>?
    private var settingsWindow: NSWindow?
    private var cancellables = Set<AnyCancellable>()
    private var globalClickMonitor: Any?
    private var localEventMonitor: Any?
    private var isTrackingPopupMenu = false
    private var lastAutoCloseTime: Date = .distantPast
    private var suppressAutoCloseUntil: Date = .distantPast

    func applicationDidFinishLaunching(_ notification: Notification) {
        DiagnosticsManager.shared.markSessionStarted()
        DiagnosticsManager.shared.startWatchdog()
        let appState = AppState.shared
        let settings = AppSettings.shared

        setupMainMenu()
        setupMenuPanel(appState: appState, settings: settings)
        setupStatusItem(visible: settings.showMenuBarIcon)
        MediaKeyController.shared.syncWithSettings()
        UpdateManager.shared.handleAppLaunch()

        if UpdateManager.shared.upgradedFromVersion != nil {
            let newVer = DiagnosticsManager.shortVersion
            if UpdateManager.shared.needsPostUpgradeAccessibilityReauth {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    self?.openSettingsWindow()
                    appState.showBanner("已更新至 v\(newVer)，请点击上方按钮刷新键盘权限", isError: false)
                }
            } else {
                appState.showBanner("已成功更新至 v\(newVer)", isError: false)
            }
        }

        appState.onLayoutAffectingStateChanged = { [weak self] in
            self?.resizeMenuPanelIfVisible()
        }
        appState.onDisplayTransitionStarted = { [weak self] duration in
            self?.keepMenuPanelAliveDuringTransition(duration: duration)
        }

        settings.$showMenuBarIcon
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] show in
                self?.setupStatusItem(visible: show)
            }
            .store(in: &cancellables)

        LocalizationManager.shared.$resolvedLanguage
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.setupMainMenu()
                self?.settingsWindow?.title = L("app.settings_window_title")
                self?.resizeMenuPanelIfVisible()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, !self.isTrackingPopupMenu else { return }
                if Date() < self.suppressAutoCloseUntil { return }
                self.closeMenuPanel(recordAutoClose: true)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.isTrackingPopupMenu = true
                self?.suppressAutoCloseUntil = max(
                    self?.suppressAutoCloseUntil ?? .distantPast,
                    Date().addingTimeInterval(0.6)
                )
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.isTrackingPopupMenu = false
                // Give macOS time to finish dispatching the NSMenu action (e.g., 144Hz -> 120Hz switch)
                // and return focus back to our floating panel without closing it.
                self.suppressAutoCloseUntil = max(
                    self.suppressAutoCloseUntil,
                    Date().addingTimeInterval(0.55)
                )
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                    guard let self, let panel = self.menuPanel, panel.isVisible else { return }
                    NSRunningApplication.current.activate(options: [])
                    panel.makeKeyAndOrderFront(nil)
                }
            }
            .store(in: &cancellables)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettingsWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        DiagnosticsManager.shared.markCleanExit()
    }

    // MARK: - Native App Main Menu (Required so top-left  Apple Menu & Cmd+C/V/W/Q work when Settings is active)

    private func setupMainMenu() {
        let mainMenu = NSMenu(title: "MainMenu")

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "NanoDisplay")
        appMenu.addItem(withTitle: L("menu.about"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let hideItem = appMenu.addItem(withTitle: L("menu.hide"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        hideItem.keyEquivalentModifierMask = [.command]
        let hideOthersItem = appMenu.addItem(withTitle: L("menu.hide_others"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthersItem.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: L("menu.show_all"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("menu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: L("menu.edit"))
        editMenu.addItem(withTitle: L("menu.undo"), action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = editMenu.addItem(withTitle: L("menu.redo"), action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: L("menu.cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L("menu.copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L("menu.paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L("menu.select_all"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: L("menu.window"))
        windowMenu.addItem(withTitle: L("menu.close_window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: L("menu.minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: L("menu.zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    // MARK: - Arrow-Free Floating Glass Panel (Control Center Style)

    private func setupMenuPanel(appState: AppState, settings: AppSettings) {
        let rootView = MenuBarPopoverView(
            appState: appState,
            settings: settings,
            onOpenSettings: { [weak self] in
                self?.closeMenuPanel()
                self?.openSettingsWindow()
            }
        )
        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = [.preferredContentSize]
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor.clear.cgColor
        panelHostingController = hosting

        let panel = FloatingMenuPanel(
            contentRect: NSRect(x: 0, y: 0, width: 316, height: 380),
            styleMask: [.borderless],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)))
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.delegate = self
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.contentViewController = hosting
        menuPanel = panel
    }

    private func setupStatusItem(visible: Bool) {
        if visible {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                if let button = item.button {
                    button.image = makeMenuBarNDIcon()
                    button.toolTip = "NanoDisplay"
                    button.sendAction(on: [.leftMouseDown])
                    button.action = #selector(toggleMenuPanel(_:))
                    button.target = self
                }
                statusItem = item
            }
        } else {
            if let item = statusItem {
                closeMenuPanel()
                NSStatusBar.system.removeStatusItem(item)
                statusItem = nil
            }
        }
    }

    /// Crisp flat vector template icon matching the app icon 1:1:
    /// geometric display frame + floating base line + interlocking geometric "ND" mark.
    private func makeMenuBarNDIcon() -> NSImage {
        let size = NSSize(width: 22, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)

            let black = NSColor.black.cgColor
            ctx.setStrokeColor(black)
            ctx.setFillColor(black)

            // Crisp geometric display bezel matching the app icon
            let fRect = CGRect(x: 1.5, y: 4.6, width: 19.0, height: 12.2)
            let bezel = CGPath(roundedRect: fRect, cornerWidth: 2.3, cornerHeight: 2.3, transform: nil)
            ctx.setLineWidth(1.45)
            ctx.addPath(bezel)
            ctx.strokePath()

            // Single minimal floating base line (no neck, matching app icon A)
            let barRect = CGRect(x: 7.4, y: 1.5, width: 7.2, height: 1.35)
            let barPath = CGPath(roundedRect: barRect, cornerWidth: 0.675, cornerHeight: 0.675, transform: nil)
            ctx.addPath(barPath)
            ctx.fillPath()

            // Exact same interlocking geometric "ND" emblem centered inside the display frame
            let totalGridW: CGFloat = 136.0
            let gridH: CGFloat = 100.0
            let t: CGFloat = 21.5
            let targetH = fRect.height * 0.56
            let scale = targetH / gridH
            let drawW = totalGridW * scale
            let drawH = gridH * scale
            let ox = fRect.midX - drawW / 2.0
            let oy = fRect.midY - drawH / 2.0

            func pt(_ gx: CGFloat, _ gy: CGFloat) -> CGPoint {
                CGPoint(x: ox + gx * scale, y: oy + gy * scale)
            }

            // Left stem of N + shared central spine
            ctx.fill(CGRect(x: ox, y: oy, width: t * scale, height: gridH * scale))
            ctx.fill(CGRect(x: ox + 60.0 * scale, y: oy, width: t * scale, height: gridH * scale))

            // Diagonal of N
            let diag = CGMutablePath()
            diag.move(to: pt(0, 100))
            diag.addLine(to: pt(t * 1.15, 100))
            diag.addLine(to: pt(80.0, 0))
            diag.addLine(to: pt(80.0 - t * 1.15, 0))
            diag.closeSubpath()
            ctx.addPath(diag)
            ctx.fillPath()

            // Semicircular bowl of D fused to shared spine
            let dx: CGFloat = 60.0
            let outerR: CGFloat = 50.0
            let innerR: CGFloat = outerR - t
            let straightLen: CGFloat = 26.0

            let dOuter = CGMutablePath()
            dOuter.move(to: pt(dx, 0))
            dOuter.addLine(to: pt(dx + straightLen, 0))
            dOuter.addArc(center: pt(dx + straightLen, 50.0), radius: outerR * scale, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
            dOuter.addLine(to: pt(dx, 100))
            dOuter.closeSubpath()

            let dInner = CGMutablePath()
            dInner.move(to: pt(dx + t, t))
            dInner.addLine(to: pt(dx + straightLen, t))
            dInner.addArc(center: pt(dx + straightLen, 50.0), radius: innerR * scale, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
            dInner.addLine(to: pt(dx + t, 100 - t))
            dInner.closeSubpath()

            let dCombined = CGMutablePath()
            dCombined.addPath(dOuter)
            dCombined.addPath(dInner)
            ctx.addPath(dCombined)
            ctx.fillPath(using: .evenOdd)

            return true
        }
        image.isTemplate = true
        return image
    }

    @objc private func toggleMenuPanel(_ sender: Any?) {
        if let panel = menuPanel, panel.isVisible {
            closeMenuPanel()
        } else if Date().timeIntervalSince(lastAutoCloseTime) > 0.15 {
            showMenuPanel()
        }
    }

    private func showMenuPanel() {
        guard let panel = menuPanel,
              let hosting = panelHostingController,
              let button = statusItem?.button,
              let buttonWindow = button.window else { return }

        // Refresh displays/DDC if not yet available (e.g., launched at login before monitor woke up)
        if AppState.shared.displays.isEmpty {
            AppState.shared.refreshDisplays(readDDC: true)
        } else if let display = AppState.shared.selectedDisplay {
            let st = AppState.shared.ddcState(for: display.id)
            if (!st.isAvailable || !st.brightness.supported) && !st.isLoading {
                AppState.shared.refreshDDC(for: display)
            }
        }

        // Ensure media key tap activates immediately if Accessibility was just granted
        MediaKeyController.shared.syncWithSettings()

        // Sync live native brightness instantaneously and keep syncing while visible
        AppState.shared.startLiveBrightnessSync()

        let panelWidth: CGFloat = 316
        let targetSize = hosting.sizeThatFits(in: CGSize(width: panelWidth, height: 640))
        let panelHeight = max(200, min(ceil(targetSize.height), 600))
        let size = NSSize(width: panelWidth, height: panelHeight)
        hosting.preferredContentSize = size

        let buttonFrame = buttonWindow.frame
        let screenFrame = buttonWindow.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let idealX = buttonFrame.midX - panelWidth / 2
        let clampedX = min(max(idealX, screenFrame.minX + 8), screenFrame.maxX - panelWidth - 8)
        let topY = min(buttonFrame.minY, screenFrame.maxY) - 6
        let originY = max(screenFrame.minY + 8, topY - panelHeight)

        let targetFrame = NSRect(x: clampedX, y: originY, width: panelWidth, height: panelHeight)
        let startFrame = NSRect(x: clampedX, y: originY + 8, width: panelWidth, height: panelHeight)

        panel.setFrame(startFrame, display: true)
        panel.alphaValue = 0
        // Activate ONLY this floating panel without pulling any background settings window to the front
        NSRunningApplication.current.activate(options: [])
        panel.makeKeyAndOrderFront(nil)
        button.highlight(true)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.20
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(targetFrame, display: true)
        }

        installDismissMonitors()
    }

    private func keepMenuPanelAliveDuringTransition(duration: TimeInterval) {
        guard let panel = menuPanel, panel.isVisible else { return }
        suppressAutoCloseUntil = max(suppressAutoCloseUntil, Date().addingTimeInterval(duration))

        // Re-anchor ONCE after display mode / HDR transition settles so the panel stays rock-solid without bouncing.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
            guard let self, let panel = self.menuPanel, panel.isVisible else { return }
            self.reanchorMenuPanel()
            NSRunningApplication.current.activate(options: [])
            panel.makeKeyAndOrderFront(nil)
            self.statusItem?.button?.highlight(true)
        }
    }

    private func reanchorMenuPanel() {
        guard let panel = menuPanel,
              let hosting = panelHostingController,
              let buttonWindow = statusItem?.button?.window else { return }

        let panelWidth: CGFloat = 316
        let targetSize = hosting.sizeThatFits(in: CGSize(width: panelWidth, height: 640))
        let panelHeight = max(200, min(ceil(targetSize.height), 600))
        hosting.preferredContentSize = NSSize(width: panelWidth, height: panelHeight)

        let buttonFrame = buttonWindow.frame
        let screenFrame = buttonWindow.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let idealX = buttonFrame.midX - panelWidth / 2
        let clampedX = min(max(idealX, screenFrame.minX + 8), screenFrame.maxX - panelWidth - 8)
        let topY = min(buttonFrame.minY, screenFrame.maxY) - 6
        let originY = max(screenFrame.minY + 8, topY - panelHeight)

        // Keep horizontal X strictly pinned while already visible so switching monitors NEVER jitters left/right!
        let pinnedX = panel.isVisible ? panel.frame.origin.x : clampedX
        let nextFrame = NSRect(x: pinnedX, y: originY, width: panelWidth, height: panelHeight)
        if abs(nextFrame.height - panel.frame.height) > 2 || abs(nextFrame.origin.x - panel.frame.origin.x) > 2 || abs(nextFrame.origin.y - panel.frame.origin.y) > 2 {
            // Keep top edge strictly pinned and update frame synchronously without conflicting window animations
            // (eliminates panel bouncing/jiggling on expand/collapse or mode switch).
            panel.setFrame(nextFrame, display: true, animate: false)
        }
    }

    private func resizeMenuPanelIfVisible() {
        guard let panel = menuPanel, panel.isVisible else { return }
        suppressAutoCloseUntil = max(suppressAutoCloseUntil, Date().addingTimeInterval(0.30))
        DispatchQueue.main.async {
            self.reanchorMenuPanel()
        }
    }

    private func closeMenuPanel(recordAutoClose: Bool = false) {
        guard let panel = menuPanel, panel.isVisible else {
            removeDismissMonitors()
            statusItem?.button?.highlight(false)
            return
        }
        if recordAutoClose {
            lastAutoCloseTime = Date()
        }
        removeDismissMonitors()
        statusItem?.button?.highlight(false)

        let exitFrame = NSRect(
            x: panel.frame.origin.x,
            y: panel.frame.origin.y + 5,
            width: panel.frame.width,
            height: panel.frame.height
        )
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 0
            panel.animator().setFrame(exitFrame, display: true)
        }, completionHandler: {
            Task { @MainActor in
                if panel.alphaValue < 0.05 {
                    panel.orderOut(nil)
                    panel.alphaValue = 1
                }
                self.updateLiveSyncState()
            }
        })
    }

    private func updateLiveSyncState() {
        let anyVisible = (menuPanel?.isVisible == true) || (settingsWindow?.isVisible == true)
        if anyVisible {
            AppState.shared.startLiveBrightnessSync()
        } else {
            AppState.shared.stopLiveBrightnessSync()
        }
    }

    private func isClickInsideStatusButton() -> Bool {
        guard let buttonFrame = statusItem?.button?.window?.frame else { return false }
        return buttonFrame.contains(NSEvent.mouseLocation)
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, let panel = self.menuPanel, panel.isVisible, !self.isTrackingPopupMenu else { return }
                if Date() < self.suppressAutoCloseUntil { return }
                let mouseLoc = NSEvent.mouseLocation
                // Never close if the click landed inside our panel or status button (can fire via global monitor
                // right after an NSMenu or mode switch briefly deactivated our .accessory app!).
                if panel.frame.contains(mouseLoc) || self.isClickInsideStatusButton() { return }
                self.closeMenuPanel(recordAutoClose: true)
            }
        }

        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let panel = self.menuPanel, panel.isVisible else { return event }
            if event.type == .keyDown && event.keyCode == 53 { // Escape
                self.closeMenuPanel()
                return nil
            }
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                if self.isTrackingPopupMenu || Date() < self.suppressAutoCloseUntil { return event }
                let mouseLoc = NSEvent.mouseLocation
                let insidePanel = panel.frame.contains(mouseLoc)
                let insideButton = self.isClickInsideStatusButton()
                if !insidePanel && !insideButton {
                    self.closeMenuPanel(recordAutoClose: true)
                }
            }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let m = globalClickMonitor {
            NSEvent.removeMonitor(m)
            globalClickMonitor = nil
        }
        if let m = localEventMonitor {
            NSEvent.removeMonitor(m)
            localEventMonitor = nil
        }
    }

    // MARK: - NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        if let win = notification.object as? NSWindow, win === menuPanel {
            guard !isTrackingPopupMenu else { return }
            if Date() < suppressAutoCloseUntil { return }
            closeMenuPanel(recordAutoClose: true)
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let win = notification.object as? NSWindow, win === settingsWindow {
            DispatchQueue.main.async {
                self.updateLiveSyncState()
                if AppSettings.shared.showMenuBarIcon {
                    NSApp.setActivationPolicy(.accessory)
                }
            }
        }
    }

    // MARK: - Settings Window

    func openSettingsWindow() {
        NSApp.setActivationPolicy(.regular)

        if let window = settingsWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            updateLiveSyncState()
            return
        }

        let rootView = MainSettingsWindow(
            appState: AppState.shared,
            settings: AppSettings.shared
        )
        let hosting = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hosting)
        window.title = L("app.settings_window_title")
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        let visibleFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let adaptiveWidth = min(840, max(780, (visibleFrame.width * 0.85).rounded()))
        let adaptiveHeight = min(620, max(540, (visibleFrame.height * 0.82).rounded()))
        window.setContentSize(NSSize(width: adaptiveWidth, height: adaptiveHeight))
        window.minSize = NSSize(width: 780, height: 540)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()

        self.settingsWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        updateLiveSyncState()
    }
}
