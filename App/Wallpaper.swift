import AppKit
import Combine
import MapKit
import MetroCore
import MetroUI
import SwiftUI

extension NSScreen {
    var displayID: CGDirectDisplayID { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0 }
    var uuid: String {
        guard let u = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else { return "\(displayID)" }
        return CFUUIDCreateString(nil, u) as String
    }
    /// Menu bar and Dock space, so content stays clear of them.
    var safeInsets: EdgeInsets {
        EdgeInsets(top: frame.maxY - visibleFrame.maxY, leading: 0, bottom: visibleFrame.minY - frame.minY, trailing: 0)
    }
}

/// Apple Maps imagery behind the network in the Metro Map theme.
@MainActor
final class Backdrop: ObservableObject {
    @Published private(set) var image: CGImage?
    private var key = ""
    private var snapshotter: MKMapSnapshotter?

    func update(theme: ThemeID, projection: MapProjection) {
        guard theme == .map, let r = projection.mercatorRect else { key = ""; image = nil; return }
        let next = "\(r) \(projection.size)"
        guard next != key else { return }
        key = next
        let world = MKMapSize.world, o = MKMapSnapshotter.Options()
        o.mapRect = MKMapRect(x: r.minX * world.width, y: r.minY * world.height, width: r.width * world.width, height: r.height * world.height)
        o.size = projection.size
        o.appearance = NSAppearance(named: .darkAqua)
        o.mapType = .mutedStandard
        o.pointOfInterestFilter = .excludingAll
        snapshotter?.cancel()
        let s = MKMapSnapshotter(options: o)
        snapshotter = s
        Task { [weak self] in
            // Offline: the plain dark background stays, and the next layout change retries.
            guard let shot = try? await s.start() else { if self?.key == next { self?.key = "" }; return }
            guard let self, self.key == next else { return }
            self.image = shot.image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
    }
}

struct WallpaperRoot: View {
    @ObservedObject var model: AppModel
    @StateObject private var backdrop = Backdrop()
    let size: CGSize, safe: EdgeInsets
    var onStops: ([StopRef: CGRect]) -> Void = { _ in }
    var body: some View {
        let proj = WallpaperScene.projection(size: size, safe: safe, settings: model.settings, network: model.network)
        WallpaperScene(input, size: size)
            .overlay(alignment: .topLeading) { card(proj) }
            .overlay(alignment: .bottomTrailing) {
                if backdrop.image != nil {
                    Text("Base map: Apple Maps").font(.system(size: 9)).foregroundStyle(.white.opacity(0.5)).padding(4).background(.black.opacity(0.6)).padding(6).padding(.bottom, safe.bottom)
                }
            }
            .onPreferenceChange(StopFrames.self) { onStops($0) }
            .onAppear { backdrop.update(theme: model.settings.theme, projection: proj) }
            .onChange(of: proj) { backdrop.update(theme: model.settings.theme, projection: $0) }
            .onChange(of: model.settings.theme) { backdrop.update(theme: $0, projection: proj) }
    }
    private var input: WallpaperScene.Input {
        var i = WallpaperScene.Input(snapshot: model.snapshot, motion: model.motion, network: model.network, busRoutes: model.bus.routes, settings: model.settings,
                                     commute: CommutePlanner.next(model.commuteOptions(at: Date())), backdrop: backdrop.image, safe: safe)
        i.focus = model.focusStop
        i.selectedTrain = model.wallpaperTrain
        return i
    }
    /// Beside the clicked train, kept on screen.
    @ViewBuilder private func card(_ proj: MapProjection) -> some View {
        if let id = model.wallpaperTrain, let v = model.motion.vehicles.first(where: { $0.id == id }) {
            let p = proj.point(v.coordinate), w: CGFloat = 340, h: CGFloat = 210
            TrainCard(model: model, id: id).id(id)
                .offset(x: p.x + 30 + w > size.width ? p.x - 30 - w : p.x + 30, y: min(max(p.y - h / 2, safe.top + 10), size.height - safe.bottom - h - 10))
        }
    }
}

@MainActor
final class WallpaperController {
    private let model: AppModel
    private var windows: [String: NSWindow] = [:]
    private var stops: [String: [StopRef: CGRect]] = [:]
    private var clicks: Any?
    private var dismiss: Task<Void, Never>?
    private var bag: Set<AnyCancellable> = []
    private var signature = ""
    private var stillTask: Task<Void, Never>?
    private let defaults = UserDefaults.standard
    private var stillDir: URL { model.store.directory.appendingPathComponent("Wallpaper", isDirectory: true) }

    init(model: AppModel) {
        self.model = model
        model.$settings.map(\.wallpaper).removeDuplicates().receive(on: RunLoop.main).sink { [weak self] _ in self?.sync() }.store(in: &bag)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .debounce(for: .seconds(0.5), scheduler: RunLoop.main).sink { [weak self] _ in self?.sync() }.store(in: &bag)
        NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification).sink { [weak self] n in
            guard let self, let w = n.object as? NSWindow, self.windows.values.contains(w) else { return }
            self.reportVisibility()
        }.store(in: &bag)
    }

    /// Finder's desktop is above the wallpaper and receives the clicks, so watch for ones that land on empty desktop.
    /// Finder still gets them too. macOS allows observing mouse clicks without extra permission.
    private func watchClicks() {
        guard clicks == nil else { return }
        clicks = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            let at = NSEvent.mouseLocation
            Task { @MainActor in self?.click(at) }
        }
    }
    private func click(_ at: NSPoint) {
        let top = NSWindow.windowNumber(at: at, belowWindowWithWindowNumber: 0)
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(max(0, top))) as? [[String: Any]])?.first,
              let layer = info[kCGWindowLayer as String] as? Int, layer <= Int(CGWindowLevelForKey(.desktopIconWindow)),
              let (id, win) = windows.first(where: { $0.value.frame.contains(at) }) else { return }
        hit(CGPoint(x: at.x - win.frame.minX, y: win.frame.maxY - at.y), id, win)
    }
    private func hit(_ p: CGPoint, _ id: String, _ win: NSWindow) {
        if let s = stops[id]?.first(where: { $0.value.insetBy(dx: -8, dy: -4).contains(p) })?.key {
            model.focusStop = model.isFavorite(s) ? nil : s
            return
        }
        guard let screen = NSScreen.screens.first(where: { $0.uuid == id }) else { return }
        let proj = WallpaperScene.projection(size: win.frame.size, safe: screen.safeInsets, settings: model.settings, network: model.network)
        model.wallpaperTrain = model.motion.train(at: p, projection: proj, now: Date())?.id
        dismiss?.cancel()
        guard model.wallpaperTrain != nil else { return }
        dismiss = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000_000)
            if !Task.isCancelled { self?.model.wallpaperTrain = nil }
        }
    }

    #if DEBUG
    /// Clicks the first nearby stop and the train nearest the map's centre, for checking without moving the pointer.
    func simulateClicks() {
        guard let (id, win) = windows.first, let screen = NSScreen.screens.first(where: { $0.uuid == id }) else { return }
        if let r = stops[id]?.values.min(by: { $0.minY < $1.minY }) { hit(CGPoint(x: r.midX, y: r.midY), id, win) }
        let proj = WallpaperScene.projection(size: win.frame.size, safe: screen.safeInsets, settings: model.settings, network: model.network)
        if let v = model.motion.vehicles.first(where: { $0.line == "OR" }) { hit(proj.point(v.coordinate), id, win) }
        NSLog("%@", "clicks: \(["focus": model.focusStop?.name ?? "-", "train": model.wallpaperTrain ?? "-"])")
        print("stops:", stops[id]?.keys.map(\.name) ?? [], "focus:", model.focusStop?.name ?? "-", "train:", model.wallpaperTrain ?? "-")
    }
    #endif
    private func reportVisibility() {
        model.setVisible("wallpaper", windows.values.contains { $0.occlusionState.contains(.visible) } || stillTask != nil)
    }

    func sync() {
        let w = model.settings.wallpaper
        let screens = w.enabled ? NSScreen.screens.filter { !w.excludedDisplays.contains($0.uuid) } : []
        if w.enabled, w.mode == .live { restoreOriginals(); showLive(screens) } else { hideLive() }
        stillTask?.cancel()
        stillTask = nil
        if w.enabled, w.mode == .still {
            stillTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    await self.renderStill()
                    // Setting the desktop picture is comparatively expensive, so once a minute at most.
                    try? await Task.sleep(nanoseconds: 60_000_000_000)
                }
            }
        } else if !w.enabled { restoreOriginals() }
        reportVisibility()
    }

    // MARK: Live layer

    private func showLive(_ screens: [NSScreen]) {
        let next = screens.map { "\($0.uuid)\($0.frame)\($0.visibleFrame)" }.joined()
        guard next != signature || windows.isEmpty else { return }
        hideLive()
        signature = next
        for s in screens {
            let win = NSWindow(contentRect: s.frame, styleMask: .borderless, backing: .buffered, defer: false)
            // One step above the system wallpaper and well below desktop icons.
            win.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
            win.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
            win.ignoresMouseEvents = true
            win.isReleasedWhenClosed = false
            win.canHide = false
            win.hasShadow = false
            win.isOpaque = true
            win.backgroundColor = .black
            win.animationBehavior = .none
            win.title = "MetroDesk Wallpaper"
            win.contentView = NSHostingView(rootView: WallpaperRoot(model: model, size: s.frame.size, safe: s.safeInsets) { [weak self, id = s.uuid] in self?.stops[id] = $0 }.ignoresSafeArea())
            win.setFrame(s.frame, display: true)
            win.orderFrontRegardless()
            windows[s.uuid] = win
        }
        watchClicks()
    }
    private func hideLive() {
        windows.values.forEach { $0.orderOut(nil); $0.close() }
        windows = [:]
        stops = [:]
        signature = ""
        if let clicks { NSEvent.removeMonitor(clicks) }
        clicks = nil
    }

    // MARK: Rendered picture fallback

    private func renderStill() async {
        try? FileManager.default.createDirectory(at: stillDir, withIntermediateDirectories: true)
        for s in NSScreen.screens where !model.settings.wallpaper.excludedDisplays.contains(s.uuid) {
            let input = WallpaperScene.Input(snapshot: model.snapshot, motion: model.motion, network: model.network, busRoutes: model.bus.routes,
                                             settings: model.settings, commute: CommutePlanner.next(model.commuteOptions(at: Date())), safe: s.safeInsets, stillDate: Date())
            let r = ImageRenderer(content: WallpaperScene(input, size: s.frame.size))
            r.scale = s.backingScaleFactor
            guard let image = r.cgImage else { continue }
            // macOS ignores a changed file at the same path, so names alternate.
            let slot = defaults.bool(forKey: "still.slot.\(s.uuid)") ? "a" : "b"
            let url = stillDir.appendingPathComponent("\(s.uuid)-\(slot).png")
            let ok = await Task.detached(priority: .utility) { () -> Bool in
                guard let d = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return false }
                return (try? d.write(to: url, options: .atomic)) != nil
            }.value
            guard ok, !Task.isCancelled else { continue }
            rememberOriginal(s)
            do { try NSWorkspace.shared.setDesktopImageURL(url, for: s, options: NSWorkspace.shared.desktopImageOptions(for: s) ?? [:]); defaults.set(slot == "b", forKey: "still.slot.\(s.uuid)") }
            catch { model.settingsError = "Couldn't set the desktop picture: \(error.localizedDescription)" }
        }
    }
    private func rememberOriginal(_ s: NSScreen) {
        guard let u = NSWorkspace.shared.desktopImageURL(for: s), !u.path.hasPrefix(stillDir.path) else { return }
        defaults.set(u.path, forKey: "still.original.\(s.uuid)")
    }
    /// Puts back the picture that was there before the rendered fallback replaced it.
    func restoreOriginals() {
        for s in NSScreen.screens {
            guard let path = defaults.string(forKey: "still.original.\(s.uuid)") else { continue }
            if FileManager.default.fileExists(atPath: path) { try? NSWorkspace.shared.setDesktopImageURL(URL(fileURLWithPath: path), for: s, options: NSWorkspace.shared.desktopImageOptions(for: s) ?? [:]) }
            defaults.removeObject(forKey: "still.original.\(s.uuid)")
        }
    }
    func shutdown() { stillTask?.cancel(); restoreOriginals(); hideLive() }
}
