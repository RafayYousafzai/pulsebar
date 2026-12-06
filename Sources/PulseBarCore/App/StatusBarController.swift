import AppKit
import QuartzCore
import SwiftUI

private final class LiquidGlassPanel: NSPanel {
    var onEscapePressed: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscapePressed?()
    }
}

private final class PassThroughRimView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Renders a smooth rounded drop shadow strictly OUTSIDE the 26pt Liquid Glass card
/// (masked out on the interior via even-odd rule so the translucent glass is never darkened).
private final class ExteriorRoundedShadowView: NSView {
    var cardFrameInSelf: NSRect = .zero {
        didSet { needsLayout = true }
    }
    var cornerRadius: CGFloat = 26.0

    private let shadowCaster = CALayer()
    private let cutoutMask = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        guard let root = layer else { return }

        shadowCaster.shadowColor = NSColor.black.cgColor
        shadowCaster.shadowOpacity = 0.26
        shadowCaster.shadowRadius = 15.0
        shadowCaster.shadowOffset = CGSize(width: 0, height: -6)
        root.addSublayer(shadowCaster)

        cutoutMask.fillRule = .evenOdd
        root.mask = cutoutMask
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        shadowCaster.frame = bounds
        let cardPath = CGPath(
            roundedRect: cardFrameInSelf,
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        )
        shadowCaster.shadowPath = cardPath

        let maskPath = CGMutablePath()
        maskPath.addRect(bounds.insetBy(dx: -40, dy: -40))
        maskPath.addPath(cardPath)
        cutoutMask.frame = bounds
        cutoutMask.path = maskPath

        CATransaction.commit()
    }
}

@MainActor
public final class StatusBarController: NSObject {
    private static let cardCornerRadius: CGFloat = 26.0
    private static let shadowMarginSide: CGFloat = 24.0
    private static let shadowMarginBottom: CGFloat = 28.0
    private static let shadowMarginTop: CGFloat = 6.0

    private let engine: AudioMixerEngine
    private let nowPlaying: NowPlayingController
    private let statusItem: NSStatusItem
    private var panel: LiquidGlassPanel!
    private var hostingView: NSHostingView<PopoverRootView>!
    private var exteriorShadowView: ExteriorRoundedShadowView!

    private var globalClickMonitor: Any?
    private var workspaceActivateObserver: NSObjectProtocol?
    private var iconObserver: NSObjectProtocol?
    private var isPanelVisible = false

    public init(engine: AudioMixerEngine, nowPlaying: NowPlayingController) {
        self.engine = engine
        self.nowPlaying = nowPlaying
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        configureLiquidGlassPanel()
        configureStatusButton()

        iconObserver = NotificationCenter.default.addObserver(
            forName: .pulseBarIconStyleDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshStatusIcon()
            }
        }
    }

    private func configureLiquidGlassPanel() {
        var callbackBox: (() -> Void)?
        let rootView = PopoverRootView(engine: engine, nowPlaying: nowPlaying) {
            callbackBox?()
        }
        let hosting = NSHostingView(rootView: rootView)
        hosting.translatesAutoresizingMaskIntoConstraints = false

        let cardSize = hosting.fittingSize
        let totalSize = NSSize(
            width: cardSize.width + Self.shadowMarginSide * 2,
            height: cardSize.height + Self.shadowMarginTop + Self.shadowMarginBottom
        )

        let createdPanel = LiquidGlassPanel(
            contentRect: NSRect(origin: .zero, size: totalSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        createdPanel.isFloatingPanel = true
        createdPanel.level = .statusBar
        createdPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        createdPanel.isOpaque = false
        createdPanel.backgroundColor = .clear
        // CRITICAL: hasShadow = false prevents macOS WindowServer from drawing a rectangular
        // 1px dark window border outside the 26pt rounded Liquid Glass corners!
        createdPanel.hasShadow = false
        createdPanel.isMovable = false
        createdPanel.hidesOnDeactivate = false
        createdPanel.onEscapePressed = { [weak self] in
            self?.closePopover()
        }

        // Transparent outer wrapper with margin for our custom 26pt rounded drop shadow
        let outerContainer = NSView(frame: NSRect(origin: .zero, size: totalSize))
        outerContainer.wantsLayer = true
        outerContainer.layer?.backgroundColor = NSColor.clear.cgColor

        // Exterior-only rounded shadow caster (never darkens the translucent Liquid Glass interior)
        let shadowView = ExteriorRoundedShadowView(frame: NSRect(origin: .zero, size: totalSize))
        shadowView.translatesAutoresizingMaskIntoConstraints = false
        shadowView.cornerRadius = Self.cardCornerRadius
        shadowView.cardFrameInSelf = NSRect(
            x: Self.shadowMarginSide,
            y: Self.shadowMarginBottom,
            width: cardSize.width,
            height: cardSize.height
        )
        outerContainer.addSubview(shadowView)
        self.exteriorShadowView = shadowView

        // Native Liquid Glass view (static fast shader: effectIsInteractive = false for 120Hz zero-lag dragging)
        let cardView: NSView
        if #available(macOS 26.0, *) {
            let glassView = NSGlassEffectView(frame: .zero)
            glassView.translatesAutoresizingMaskIntoConstraints = false
            glassView.style = .regular
            glassView.cornerRadius = Self.cardCornerRadius
            if #available(macOS 27.0, *) {
                glassView.effectIsInteractive = false
            }
            glassView.contentView = hosting
            NSLayoutConstraint.activate([
                hosting.leadingAnchor.constraint(equalTo: glassView.leadingAnchor),
                hosting.trailingAnchor.constraint(equalTo: glassView.trailingAnchor),
                hosting.topAnchor.constraint(equalTo: glassView.topAnchor),
                hosting.bottomAnchor.constraint(equalTo: glassView.bottomAnchor)
            ])
            cardView = glassView
        } else {
            let visualEffect = NSVisualEffectView(frame: .zero)
            visualEffect.translatesAutoresizingMaskIntoConstraints = false
            visualEffect.material = .hudWindow
            visualEffect.blendingMode = .behindWindow
            visualEffect.state = .active
            visualEffect.wantsLayer = true
            visualEffect.layer?.cornerRadius = Self.cardCornerRadius
            visualEffect.layer?.cornerCurve = .continuous
            visualEffect.layer?.masksToBounds = true
            visualEffect.addSubview(hosting)
            NSLayoutConstraint.activate([
                hosting.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor),
                hosting.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor),
                hosting.topAnchor.constraint(equalTo: visualEffect.topAnchor),
                hosting.bottomAnchor.constraint(equalTo: visualEffect.bottomAnchor)
            ])
            cardView = visualEffect
        }
        outerContainer.addSubview(cardView)

        // Crisp 0.75pt specular Liquid Glass edge highlight
        let rimView = PassThroughRimView(frame: .zero)
        rimView.translatesAutoresizingMaskIntoConstraints = false
        rimView.wantsLayer = true
        if let rimLayer = rimView.layer {
            rimLayer.cornerRadius = Self.cardCornerRadius
            rimLayer.cornerCurve = .continuous
            rimLayer.borderWidth = 0.75
            rimLayer.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        }
        outerContainer.addSubview(rimView)

        NSLayoutConstraint.activate([
            cardView.leadingAnchor.constraint(equalTo: outerContainer.leadingAnchor, constant: Self.shadowMarginSide),
            cardView.trailingAnchor.constraint(equalTo: outerContainer.trailingAnchor, constant: -Self.shadowMarginSide),
            cardView.topAnchor.constraint(equalTo: outerContainer.topAnchor, constant: Self.shadowMarginTop),
            cardView.bottomAnchor.constraint(equalTo: outerContainer.bottomAnchor, constant: -Self.shadowMarginBottom),

            shadowView.leadingAnchor.constraint(equalTo: outerContainer.leadingAnchor),
            shadowView.trailingAnchor.constraint(equalTo: outerContainer.trailingAnchor),
            shadowView.topAnchor.constraint(equalTo: outerContainer.topAnchor),
            shadowView.bottomAnchor.constraint(equalTo: outerContainer.bottomAnchor),

            rimView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            rimView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
            rimView.topAnchor.constraint(equalTo: cardView.topAnchor),
            rimView.bottomAnchor.constraint(equalTo: cardView.bottomAnchor)
        ])

        createdPanel.contentView = outerContainer
        self.hostingView = hosting
        self.panel = createdPanel

        callbackBox = { [weak self] in
            Task { @MainActor [weak self] in
                self?.syncPanelHeightIfNeeded()
            }
        }
    }

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        button.appearsDisabled = false
        button.target = self
        button.action = #selector(handleStatusItemClick(_:))
        // Trigger immediately on mouseDown (like Apple Control Center) so open & close are instantaneous
        // and never race between mouseDown/mouseUp!
        button.sendAction(on: [.leftMouseDown, .rightMouseUp])
        refreshStatusIcon()
    }

    public func refreshStatusIcon() {
        guard let button = statusItem.button else { return }
        button.appearsDisabled = false
        button.image = Self.makeMenuBarIcon(style: engine.preferences.menuBarIconStyle)
    }

    public static func makeMenuBarIcon(style: MenuBarIconStyle) -> NSImage {
        switch style {
        case .equalizerCircle:
            let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
                let cx: CGFloat = 9.0
                let cy: CGFloat = 9.0
                let r: CGFloat = 6.25

                NSColor.black.setStroke()
                let ring = NSBezierPath(ovalIn: NSRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
                ring.lineWidth = 1.45
                ring.stroke()

                NSColor.black.setFill()
                let barW: CGFloat = 1.4
                let heights: [CGFloat] = [3.8, 6.6, 4.6]
                let offsets: [CGFloat] = [-2.65, 0.0, 2.65]
                for i in 0..<3 {
                    let h = heights[i]
                    let rect = NSRect(x: cx + offsets[i] - barW / 2, y: cy - h / 2, width: barW, height: h)
                    NSBezierPath(roundedRect: rect, xRadius: barW / 2, yRadius: barW / 2).fill()
                }
                return true
            }
            img.isTemplate = true
            return img

        case .speaker:
            let cfg = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)
            let img = NSImage(
                systemSymbolName: "speaker.wave.2.fill",
                accessibilityDescription: "PulseBar"
            )?.withSymbolConfiguration(cfg) ?? NSImage(size: NSSize(width: 18, height: 18))
            img.isTemplate = true
            return img

        case .volumePills:
            let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
                let cx: CGFloat = 9.0
                let cy: CGFloat = 9.0
                let w: CGFloat = 13.8
                let h: CGFloat = 5.6

                NSColor.black.setStroke()
                NSColor.black.setFill()

                let topRect = NSRect(x: cx - w / 2, y: cy + 1.1, width: w, height: h)
                let topPill = NSBezierPath(roundedRect: topRect, xRadius: h / 2, yRadius: h / 2)
                topPill.lineWidth = 1.45
                topPill.stroke()

                let topFillRect = NSRect(x: cx - w / 2, y: cy + 1.1, width: w * 0.66, height: h)
                NSBezierPath(roundedRect: topFillRect, xRadius: h / 2, yRadius: h / 2).fill()

                let botRect = NSRect(x: cx - w / 2, y: cy - 1.1 - h, width: w, height: h)
                let botPill = NSBezierPath(roundedRect: botRect, xRadius: h / 2, yRadius: h / 2)
                botPill.lineWidth = 1.45
                botPill.stroke()

                let botFillRect = NSRect(x: cx - w / 2, y: cy - 1.1 - h, width: w * 0.42, height: h)
                NSBezierPath(roundedRect: botFillRect, xRadius: h / 2, yRadius: h / 2).fill()

                return true
            }
            img.isTemplate = true
            return img
        }
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePanel(sender)
            return
        }

        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            if isPanelVisible { closePopover() }
            showQuickContextMenu(on: sender)
        } else {
            togglePanel(sender)
        }
    }

    private func togglePanel(_ sender: NSStatusBarButton) {
        if isPanelVisible {
            closePopover()
        } else {
            openPanel(below: sender)
        }
    }

    private func openPanel(below button: NSStatusBarButton) {
        engine.setPopoverVisible(true)
        hostingView.layoutSubtreeIfNeeded()
        let cardSize = hostingView.fittingSize
        let frame = anchoredWindowFrame(forCardSize: cardSize, below: button)

        panel.setFrame(frame, display: true)
        panel.alphaValue = 1.0
        panel.makeKeyAndOrderFront(nil)
        isPanelVisible = true
        button.highlight(true)

        installDismissMonitors()
    }

    public func closePopover() {
        guard isPanelVisible else { return }
        isPanelVisible = false
        statusItem.button?.highlight(false)
        removeDismissMonitors()
        panel.orderOut(nil)
        engine.setPopoverVisible(false)
    }

    private func syncPanelHeightIfNeeded() {
        guard isPanelVisible, let button = statusItem.button, button.window != nil else { return }
        hostingView.layoutSubtreeIfNeeded()
        let cardSize = hostingView.fittingSize
        let nextFrame = anchoredWindowFrame(forCardSize: cardSize, below: button)
        if abs(nextFrame.height - panel.frame.height) > 1.0 {
            panel.setFrame(nextFrame, display: true)
        }
    }

    private func anchoredWindowFrame(forCardSize cardSize: NSSize, below button: NSStatusBarButton) -> NSRect {
        let totalWidth = cardSize.width + Self.shadowMarginSide * 2
        let totalHeight = cardSize.height + Self.shadowMarginTop + Self.shadowMarginBottom

        guard let buttonWindow = button.window else {
            return NSRect(origin: .zero, size: NSSize(width: totalWidth, height: totalHeight))
        }

        let buttonScreenRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screenFrame = buttonWindow.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        var cardOriginX = round(buttonScreenRect.midX - cardSize.width / 2.0)
        cardOriginX = min(cardOriginX, screenFrame.maxX - cardSize.width - 8.0)
        cardOriginX = max(cardOriginX, screenFrame.minX + 8.0)

        let windowOriginX = cardOriginX - Self.shadowMarginSide
        let windowOriginY = round(buttonScreenRect.minY - totalHeight)
        exteriorShadowView?.cardFrameInSelf = NSRect(
            x: Self.shadowMarginSide,
            y: Self.shadowMarginBottom,
            width: cardSize.width,
            height: cardSize.height
        )
        return NSRect(x: windowOriginX, y: windowOriginY, width: totalWidth, height: totalHeight)
    }

    private func isMouseOverStatusButton(_ screenPoint: NSPoint) -> Bool {
        guard let button = statusItem.button, let win = button.window else { return false }
        let rect = win.convertToScreen(button.convert(button.bounds, to: nil)).insetBy(dx: -4, dy: -4)
        return rect.contains(screenPoint)
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            let clickLocation = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                guard let self, self.isPanelVisible else { return }
                // Let statusItem.button handle its own click cleanly without double-toggling
                if self.isMouseOverStatusButton(clickLocation) {
                    return
                }
                self.closePopover()
            }
        }

        workspaceActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let activatedPID = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                guard let self, self.isPanelVisible else { return }
                if let pid = activatedPID, pid != ProcessInfo.processInfo.processIdentifier {
                    self.closePopover()
                }
            }
        }
    }

    private func removeDismissMonitors() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
        if let obs = workspaceActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            workspaceActivateObserver = nil
        }
    }

    // MARK: - Right-Click Context Menu

    private func showQuickContextMenu(on button: NSStatusBarButton) {
        let menu = NSMenu()

        let muteTitle = engine.isMasterMuted ? "Unmute System Output" : "Mute System Output"
        let muteItem = NSMenuItem(title: muteTitle, action: #selector(toggleMasterMuteAction), keyEquivalent: "m")
        muteItem.target = self
        menu.addItem(muteItem)

        let resetItem = NSMenuItem(title: "Reset All App Volumes", action: #selector(resetAllVolumesAction), keyEquivalent: "r")
        resetItem.target = self
        menu.addItem(resetItem)

        let iconMenu = NSMenu()
        let currentStyle = engine.preferences.menuBarIconStyle
        for style in MenuBarIconStyle.allCases {
            let item = NSMenuItem(title: style.title, action: #selector(selectIconStyleAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = style.rawValue
            item.state = (style == currentStyle) ? .on : .off
            iconMenu.addItem(item)
        }
        let iconSubmenuItem = NSMenuItem(title: "Menu Bar Icon", action: nil, keyEquivalent: "")
        iconSubmenuItem.submenu = iconMenu
        menu.addItem(iconSubmenuItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit PulseBar", action: #selector(quitAppAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func selectIconStyleAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let style = MenuBarIconStyle(rawValue: raw) else { return }
        engine.preferences.menuBarIconStyle = style
    }

    @objc private func toggleMasterMuteAction() {
        engine.toggleMasterMute()
    }

    @objc private func resetAllVolumesAction() {
        engine.resetAllAppSettings()
    }

    @objc private func quitAppAction() {
        NSApplication.shared.terminate(nil)
    }
}
