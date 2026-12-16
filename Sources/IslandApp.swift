import AppKit
import SwiftUI

// MARK: - Panel that floats over the menu bar around the notch

final class IslandPanel: NSPanel {
    init() {
        super.init(contentRect: .zero,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
        hidesOnDeactivate = false
        // Keep the island out of screen shares and screenshots unless the user opts in.
        sharingType = UserDefaults.standard.bool(forKey: "showInScreenShare") ? .readOnly : .none
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Geometry

struct NotchGeometry {
    let screen: NSScreen
    let notchWidth: CGFloat
    let notchHeight: CGFloat

    static func current() -> NotchGeometry {
        let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main!
        let top = screen.safeAreaInsets.top
        var width: CGFloat = 200
        if let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
            width = screen.frame.width - l.width - r.width
        }
        let height = top > 0 ? top : NSStatusBar.system.thickness
        return NotchGeometry(screen: screen, notchWidth: width, notchHeight: height)
    }
}

// MARK: - App delegate

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let claude = ClaudeFeed()
    let codex = CodexFeed()
    let antigravity = AntigravityFeed()
    let copilot = CopilotFeed()
    let usage = UsageTracker()
    let voice = VoiceInput()
    let ui = IslandUIState()
    var panel: IslandPanel!
    var statusItem: NSStatusItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let geo = NotchGeometry.current()
        ui.notchWidth = geo.notchWidth
        ui.notchHeight = geo.notchHeight

        panel = IslandPanel()
        let root = IslandView(claude: claude, codex: codex, antigravity: antigravity,
                              copilot: copilot, usage: usage, ui: ui, voice: voice)
        let host = NSHostingView(rootView: root)
        host.wantsLayer = true
        host.layer?.backgroundColor = .clear
        panel.contentView = host
        layout(animated: false)
        panel.orderFrontRegardless()

        ui.onChange = { [weak self] in self?.layout(animated: true) }

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            let g = NotchGeometry.current()
            self.ui.notchWidth = g.notchWidth
            self.ui.notchHeight = g.notchHeight
            self.layout(animated: false)
        }

        setupStatusItem()
        startHitTesting()
        claude.start()
        codex.start()
        antigravity.start()
        copilot.start()
        usage.start()
    }

    func layout(animated: Bool) {
        let geo = NotchGeometry.current()
        let size = ui.panelSize
        let f = geo.screen.frame
        let frame = NSRect(x: f.midX - size.width / 2, y: f.maxY - size.height,
                           width: size.width, height: size.height)
        panel.setFrame(frame, display: true, animate: false)
        _ = animated
    }

    /// The panel is bigger than the visible island; let clicks fall through
    /// to the menu bar / windows underneath unless the pointer is on the island.
    func startHitTesting() {
        Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            guard let self, let panel = self.panel else { return }
            let s = self.ui.expanded ? IslandUIState.expandedSize
                                     : CGSize(width: self.ui.notchWidth + 96, height: self.ui.notchHeight)
            let pf = panel.frame
            let island = NSRect(x: pf.midX - s.width / 2, y: pf.maxY - s.height, width: s.width, height: s.height)
            let inside = island.contains(NSEvent.mouseLocation)
            if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
        }
    }

    func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "sparkle", accessibilityDescription: "Agent Island")
        let menu = NSMenu()
        menu.delegate = self
        for (i, m) in IslandMode.allCases.enumerated() {
            let item = NSMenuItem(title: "Show \(m.label)", action: #selector(pickMode(_:)), keyEquivalent: "\(i + 1)")
            item.target = self
            item.representedObject = m.rawValue
            item.image = NSImage(systemSymbolName: m.symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Expand / Collapse", action: #selector(toggle), keyEquivalent: "e").target = self
        menu.addItem(withTitle: "Hide / Show Island", action: #selector(toggleVisible), keyEquivalent: "h").target = self
        let share = NSMenuItem(title: "Show in Screen Sharing", action: #selector(toggleScreenShare(_:)), keyEquivalent: "")
        share.target = self
        share.state = UserDefaults.standard.bool(forKey: "showInScreenShare") ? .on : .off
        menu.addItem(share)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Agent Island", action: #selector(quit), keyEquivalent: "q").target = self
        statusItem.menu = menu
    }

    @objc func pickMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let m = IslandMode(rawValue: raw) else { return }
        ui.mode = m
        ui.expanded = true
        if m == .usage { usage.refresh() }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items {
            if let raw = item.representedObject as? String { item.state = raw == ui.mode.rawValue ? .on : .off }
        }
    }

    @objc func toggle() { ui.expanded.toggle() }
    @objc func toggleScreenShare(_ sender: NSMenuItem) {
        let show = !UserDefaults.standard.bool(forKey: "showInScreenShare")
        UserDefaults.standard.set(show, forKey: "showInScreenShare")
        panel.sharingType = show ? .readOnly : .none
        sender.state = show ? .on : .off
    }

    @objc func toggleVisible() {
        if panel.isVisible { panel.orderOut(nil) } else { panel.orderFrontRegardless() }
    }
    @objc func quit() { NSApp.terminate(nil) }
}

// MARK: - UI state

final class IslandUIState: ObservableObject {
    @Published var expanded = true { didSet { onChange?() } }
    @Published var mode: IslandMode = IslandMode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .claude {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "mode") }
    }
    @Published var notchWidth: CGFloat = 200
    @Published var notchHeight: CGFloat = 32
    var onChange: (() -> Void)?

    static let expandedSize = CGSize(width: 600, height: 200)

    // The window is always the expanded size so SwiftUI can animate the shape
    // inside it; the transparent part lets clicks through (see hit testing).
    var panelSize: CGSize {
        CGSize(width: max(IslandUIState.expandedSize.width, notchWidth + 160),
               height: IslandUIState.expandedSize.height)
    }
}

@main
enum Main {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
