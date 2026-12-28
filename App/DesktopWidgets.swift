import AppKit
import Combine
import MapKit
import MetroCore
import MetroUI
import SwiftUI

/// Walking times by Apple Maps, with a straight-line estimate until (or unless) directions arrive.
@MainActor
final class WalkService {
    private var key = "", task: Task<Void, Never>?

    func update(from here: Coordinate?, favorites: [StopRef], network: TransitNetwork, publish: @escaping ([Walk]?) -> Void) {
        guard let here else { if !key.isEmpty { publish(nil) }; key = ""; task?.cancel(); return }
        // About 100 m: enough to change the answer, without asking Apple on every GPS wobble.
        let next = String(format: "%.3f,%.3f", here.lat, here.lon) + favorites.map(\.id).joined() + network.feedStart
        guard next != key else { return }
        key = next
        task?.cancel()
        let first = Walk.candidates(from: here, favorites: favorites, network: network)
        publish(first)
        task = Task { [weak self] in
            var walks = first
            for i in walks.indices where walks[i].meters < 6000 {
                guard let c = walks[i].stop.coordinate ?? network.station(code: walks[i].stop.stopID)?.coordinate else { continue }
                let r = MKDirections.Request()
                r.source = MKMapItem(placemark: MKPlacemark(coordinate: .init(latitude: here.lat, longitude: here.lon)))
                r.destination = MKMapItem(placemark: MKPlacemark(coordinate: .init(latitude: c.lat, longitude: c.lon)))
                r.transportType = .walking
                guard let eta = try? await MKDirections(request: r).calculateETA() else { continue }
                if Task.isCancelled { return }
                walks[i] = Walk(stop: walks[i].stop, meters: eta.distance, minutes: max(1, Int((eta.expectedTravelTime / 60).rounded(.up))), isEstimate: false)
            }
            if Task.isCancelled { return }
            // Offline: keep the estimate now, and ask again on the next refresh.
            if walks == first { self?.key = "" }
            publish(walks.sorted { $0.minutes < $1.minutes })
        }
    }
}

struct DesktopWidgetView: View {
    @ObservedObject var model: AppModel
    let id: UUID
    @State private var focus: StopRef?
    @State private var train: String?
    var body: some View {
        if let w = model.settings.desktopWidgets.first(where: { $0.id == id }) {
            let theme = Theme.of(model.settings.theme), home = model.stop(for: w), stop = focus ?? home
            TimelineView(.periodic(from: Date(timeIntervalSince1970: 0), by: 5)) { t in
                let c = with(home, WidgetContent(snapshot: model.snapshot, network: model.network, stop: stop, themeID: model.settings.theme, date: t.date,
                                      buffer: model.settings.commute.bufferMinutes))
                VStack(alignment: .leading, spacing: 6) {
                    switch w.size {
                    case .small: SmallWidgetView(c)
                    case .medium: MediumWidgetView(c)
                    case .large: LargeWidgetView(c, live: model.railMotion, selected: train) { train = $0 }
                    }
                    if model.here == nil, w.size != .small {
                        Button(model.settings.useLocation ? "Location is unavailable. Set it by hand" : "Turn on location for walking times") {
                            if model.settings.useLocation { model.openPane?(.stops) } else { model.settings.useLocation = true }
                        }.buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.accent)
                    }
                }
            }
            .padding(17).frame(width: w.size.points.width, height: w.size.points.height)
            .background(theme.background.opacity(0.96), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(.white.opacity(0.13), lineWidth: 1))
            .overlay(alignment: .bottom) { if let train { TrainCard(model: model, id: train) { self.train = nil }.id(train).padding(10) } }
            .environment(\.selectStop) { focus = $0.id == home.id ? nil : $0 }
            .onChange(of: home) { _ in focus = nil }
            .onChange(of: w.size) { _ in train = nil }
            .contentShape(Rectangle())
            .contextMenu {
                Picker("Size", selection: binding(\.size)) { ForEach(DesktopWidget.Size.allCases, id: \.self) { Text($0.name).tag($0) } }
                Picker("Station", selection: binding(\.stop)) {
                    Text("Nearest station").tag(StopRef?.none)
                    ForEach(model.settings.favorites) { Text($0.name).tag(Optional($0)) }
                }
                Button("Open MetroDesk") { model.openPane?(.departures) }
                Divider()
                Button("Remove widget") { model.settings.desktopWidgets.removeAll { $0.id == id } }
            }
            .environment(\.colorScheme, .dark)
        }
    }
    private func with(_ home: StopRef, _ c: WidgetContent) -> WidgetContent { var c = c; c.home = home; return c }
    private func binding<T>(_ k: WritableKeyPath<DesktopWidget, T>) -> Binding<T> where T: Hashable {
        Binding(get: { (model.settings.desktopWidgets.first { $0.id == id } ?? DesktopWidget())[keyPath: k] },
                set: { v in if let i = model.settings.desktopWidgets.firstIndex(where: { $0.id == id }) { model.settings.desktopWidgets[i][keyPath: k] = v } })
    }
}

/// Takes clicks without needing the app to be active first.
final class ClickThroughHost<V: View>: NSHostingView<V> { override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true } }

@MainActor
final class DesktopWidgetController {
    private let model: AppModel
    private var panels: [UUID: NSPanel] = [:]
    private var bag: Set<AnyCancellable> = []

    init(model: AppModel) {
        self.model = model
        model.$settings.map(\.desktopWidgets).removeDuplicates().receive(on: RunLoop.main).sink { [weak self] in self?.sync($0) }.store(in: &bag)
        NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification).sink { [weak self] _ in self?.reportVisibility() }.store(in: &bag)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification).debounce(for: .seconds(0.5), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.panels.values.forEach { self?.keepOnScreen($0) } }.store(in: &bag)
    }
    private func reportVisibility() { model.setVisible("desktop-widgets", panels.values.contains { $0.occlusionState.contains(.visible) }) }

    private func sync(_ list: [DesktopWidget]) {
        for (id, p) in panels where !list.contains(where: { $0.id == id }) { p.close(); panels[id] = nil }
        for (n, w) in list.enumerated() {
            if let p = panels[w.id] {
                // Resize from the top-left corner, where the eye expects it to stay.
                let f = p.frame, s = w.size.points
                if f.size != s { p.setFrame(NSRect(x: f.minX, y: f.maxY - s.height, width: s.width, height: s.height), display: true); keepOnScreen(p) }
                continue
            }
            let area = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero, s = w.size.points
            let p = NSPanel(contentRect: NSRect(x: area.maxX - s.width - 24 - CGFloat(n) * 30, y: area.maxY - s.height - 24 - CGFloat(n) * 30, width: s.width, height: s.height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            // Above desktop icons so it can be dragged and clicked, below every normal window.
            p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
            p.isMovableByWindowBackground = true
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.title = "MetroDesk Widget"
            p.contentView = ClickThroughHost(rootView: DesktopWidgetView(model: model, id: w.id))
            p.setFrameAutosaveName("widget-\(w.id)")
            p.setContentSize(s)
            keepOnScreen(p)
            p.orderFrontRegardless()
            panels[w.id] = p
        }
        reportVisibility()
    }
    private func keepOnScreen(_ p: NSWindow) {
        guard !NSScreen.screens.contains(where: { $0.visibleFrame.intersection(p.frame).width > 60 && $0.visibleFrame.intersection(p.frame).height > 60 }),
              let a = NSScreen.main?.visibleFrame else { return }
        p.setFrameOrigin(NSPoint(x: a.maxX - p.frame.width - 24, y: a.maxY - p.frame.height - 24))
    }
}
