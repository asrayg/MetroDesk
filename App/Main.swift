import AppKit
import Combine
import MetroCore
import MetroUI
import SwiftUI
import UserNotifications

@main
enum Main {
    @MainActor static func main() {
        if let i = CommandLine.arguments.firstIndex(of: "--render-previews"), CommandLine.arguments.count > i + 1 {
            Previews.render(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
            return
        }
        let app = NSApplication.shared, delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate, UNUserNotificationCenterDelegate {
    private let model = AppModel()
    private var wallpaper: WallpaperController?
    private var widgets: DesktopWidgetController?
    private var status: NSStatusItem!
    private let popover = NSPopover()
    private var window: NSWindow?
    private var bag: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ n: Notification) {
        // A second copy would double API use and fight over the desktop.
        var alone = false
        #if DEBUG
        alone = ProcessInfo.processInfo.environment["METRODESK_HOME"] != nil
        #endif
        if !alone, let id = Bundle.main.bundleIdentifier, let other = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { $0 != .current }) {
            other.activate(options: [])
            NSApp.terminate(nil)
            return
        }
        NSApp.mainMenu = Self.menu()
        UNUserNotificationCenter.current().delegate = self
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.target = self
        status.button?.action = #selector(togglePopover)
        popover.behavior = .transient
        popover.delegate = self
        let host = NSHostingController(rootView: CompactDashboard(model: model, openWindow: { [weak self] in self?.showWindow($0) }))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host

        wallpaper = WallpaperController(model: model)
        widgets = DesktopWidgetController(model: model)
        #if DEBUG
        if ProcessInfo.processInfo.environment["METRODESK_CLICK"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 14) { [weak self] in self?.wallpaper?.simulateClicks() }
        }
        #endif
        model.openPane = { [weak self] in self?.showWindow($0) }
        model.start()
        model.$snapshot.combineLatest(model.$settings).receive(on: RunLoop.main).sink { [weak self] _ in self?.updateStatus() }.store(in: &bag)
        Timer.publish(every: 15, tolerance: 5, on: .main, in: .common).autoconnect().sink { [weak self] _ in self?.updateStatus() }.store(in: &bag)
        // --open [pane] opens the dashboard; panes are named by their first word, e.g. --open live
        let args = CommandLine.arguments, open = args.firstIndex(of: "--open")
        let pane = open.flatMap { args.count > $0 + 1 ? args[$0 + 1].lowercased() : nil }.flatMap { a in Pane.allCases.first { $0.rawValue.lowercased().hasPrefix(a) } }
        if !model.settings.onboarded || open != nil { showWindow(pane ?? .departures) }
        #if DEBUG
        if args.contains("--popover") { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.togglePopover() } }
        #endif
    }
    func applicationWillTerminate(_ n: Notification) { model.flushSettings(); wallpaper?.shutdown() }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { showWindow(.departures); return true }
    func application(_ a: NSApplication, open urls: [URL]) { showWindow(.departures) }

    private func updateStatus() {
        guard let b = status?.button else { return }
        let now = Date(), s = model.snapshot
        let next = model.primaryBoard?.upcoming(at: now).first
        let stale = s.boardFreshness(model.settings.primary, now: now).isStale
        guard model.settings.menuBarShowsCountdown, let next else {
            b.image = NSImage(systemSymbolName: "tram.fill", accessibilityDescription: "MetroDesk")
            b.image?.isTemplate = true
            b.title = ""
            b.toolTip = "MetroDesk"
            return
        }
        let label = next.label(at: now)
        let color = next.railLine.map { NSColor($0.color) } ?? .secondaryLabelColor
        b.image = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { r in
            color.setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 0.5, dy: 0.5)).fill()
            return true
        }
        b.imagePosition = .imageLeading
        b.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        b.title = " \(s.isDemo ? "DEMO " : "")\(next.line) \(Int(label) == nil ? label : label + " min")\(stale ? " (old)" : "")"
        b.toolTip = "\(model.settings.primary.name): \(next.line) to \(next.destination)"
    }

    @objc private func togglePopover() {
        guard let b = status.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        model.setVisible("popover", true)
        popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }
    func popoverDidClose(_ n: Notification) { model.setVisible("popover", false) }

    func showWindow(_ pane: Pane) {
        popover.performClose(nil)
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 462), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            w.title = "MetroDesk"
            w.minSize = NSSize(width: 720, height: 460)
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            w.setFrameAutosaveName("dashboard-2")
            window = w
        }
        window?.contentView = NSHostingView(rootView: RootView(model: model, pane: pane))
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        model.setVisible("window", true)
    }
    func windowWillClose(_ n: Notification) {
        window?.contentView = nil
        model.setVisible("window", false)
        NSApp.setActivationPolicy(.accessory)
    }
    func windowDidChangeOcclusionState(_ n: Notification) {
        if let w = window, w.contentView != nil { model.setVisible("window", w.occlusionState.contains(.visible)) }
    }

    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .sound] }

    /// Menu-bar apps have no storyboard menu; without one, Cmd-V in the key field does nothing.
    private static func menu() -> NSMenu {
        let main = NSMenu()
        func add(_ title: String, _ items: [(String, Selector, String)]) {
            let top = NSMenuItem(), sub = NSMenu(title: title)
            items.forEach { sub.addItem(withTitle: $0.0, action: $0.1, keyEquivalent: $0.2) }
            top.submenu = sub
            main.addItem(top)
        }
        add("MetroDesk", [("Hide MetroDesk", #selector(NSApplication.hide(_:)), "h"), ("Quit MetroDesk", #selector(NSApplication.terminate(_:)), "q")])
        add("Edit", [("Undo", Selector(("undo:")), "z"), ("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
                     ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")])
        add("Window", [("Close", #selector(NSWindow.performClose(_:)), "w"), ("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")])
        return main
    }
}

/// `MetroDesk --render-previews <dir>` draws the wallpaper and widget layouts from demo data. Used for the README and visual checks.
enum Previews {
    @MainActor static func render(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_798_466_520)
        let net = TransitNetwork.bundled, stop = BusNetwork.bundled.stops.first { $0.routes.contains("A58") }?.ref
        let favorites = [StopRef.rosslyn] + [stop].compactMap { $0 }
        var snap = DemoEngine().snapshot(at: now, favorites: favorites)
        snap.walks = [Walk(stop: .rosslyn, meters: 420, minutes: 6, isEstimate: false),
                      Walk(stop: net.station(code: "K01")!.ref, meters: 900, minutes: 12, isEstimate: false),
                      Walk(stop: net.station(code: "C06")!.ref, meters: 1500, minutes: 19, isEstimate: false)]
        var motion = VehicleMotion()
        motion.update(snap.vehicles, now: .distantPast)
        func save<V: View>(_ v: V, _ name: String, scale: CGFloat = 2) {
            let r = ImageRenderer(content: v)
            r.scale = scale
            guard let cg = r.cgImage, let d = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { print("failed", name); return }
            try? d.write(to: dir.appendingPathComponent(name + ".png"))
        }
        for theme in ThemeID.allCases {
            var s = AppSettings()
            s.theme = theme; s.favorites = favorites
            for style in MapStyle.allCases {
                s.wallpaper.style = style
                let size = CGSize(width: 1440, height: 900)
                save(WallpaperScene(.init(snapshot: snap, motion: motion, network: net, busRoutes: [], settings: s,
                                          safe: EdgeInsets(top: 25, leading: 0, bottom: 70, trailing: 0), stillDate: now), size: size), "wallpaper-\(theme.rawValue)-\(style.rawValue)", scale: 1.5)
            }
            let c = WidgetContent(snapshot: snap, network: net, stop: .rosslyn, themeID: theme, date: now)
            func frame<V: View>(_ v: V, _ w: CGFloat, _ h: CGFloat) -> some View {
                v.padding(16).frame(width: w, height: h).background(Theme.of(theme).background).clipShape(RoundedRectangle(cornerRadius: 22))
            }
            save(frame(SmallWidgetView(c), 170, 170), "widget-small-\(theme.rawValue)")
            save(frame(MediumWidgetView(c), 364, 170), "widget-medium-\(theme.rawValue)")
            save(frame(LargeWidgetView(c), 364, 382), "widget-large-\(theme.rawValue)")
            save(frame(LargeWidgetView(c), 400, 520), "desktop-large-\(theme.rawValue)")
        }
        print("Rendered to \(dir.path)")
    }
}
