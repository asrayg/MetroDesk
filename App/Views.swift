import MapKit
import MetroCore
import MetroUI
import SwiftUI

enum Pane: String, CaseIterable, Identifiable {
    case departures = "Departures", map = "Live map", alerts = "Alerts", commute = "Commute", stops = "Stations & stops", settings = "Settings"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .departures: "tram.fill"; case .map: "map"; case .alerts: "exclamationmark.triangle"
        case .commute: "figure.walk"; case .stops: "mappin.and.ellipse"; case .settings: "gearshape"
        }
    }
}

struct RootView: View {
    @ObservedObject var model: AppModel
    @State var pane: Pane?
    init(model: AppModel, pane: Pane) { self.model = model; _pane = State(initialValue: pane) }
    var body: some View {
        if !model.settings.onboarded { Onboarding(model: model) } else {
            NavigationSplitView {
                List(Pane.allCases, selection: $pane) { p in Label(p.rawValue, systemImage: p.icon).tag(p) }
                    .navigationSplitViewColumnWidth(min: 170, ideal: 190)
            } detail: {
                VStack(spacing: 0) {
                    StatusBanner(model: model)
                    switch pane ?? .departures {
                    case .departures: DeparturesPane(model: model)
                    case .map: MapPane(model: model)
                    case .alerts: AlertsPane(model: model)
                    case .commute: CommutePane(model: model)
                    case .stops: StopsPane(model: model)
                    case .settings: SettingsPane(model: model)
                    }
                }
            }
            .preferredColorScheme(.dark)
            .alert("Something went wrong", isPresented: Binding(get: { model.settingsError != nil }, set: { if !$0 { model.settingsError = nil } })) {
                Button("OK") {}
            } message: { Text(model.settingsError ?? "") }
        }
    }
}

struct StatusBanner: View {
    @ObservedObject var model: AppModel
    var body: some View {
        if model.settings.demo {
            banner("Demo mode: trains, buses, arrivals and alerts here are simulated.", "Use live data") { model.settings.demo = false }
        } else {
            switch model.keyState {
            case .loading: banner("Waiting for permission to read your saved API key. If macOS asks, enter your Mac password and choose Always Allow.", nil) {}
            case .missing: banner("Add a WMATA API key to see live arrivals.", "Try demo mode") { model.settings.demo = true }
            case .invalid: banner("WMATA rejected the saved API key. Enter a new one in Settings.", nil) {}
            case .unreadable(let m): banner("Couldn't read the API key. \(m)", nil) {}
            case .present:
                if let e = model.snapshot.status(.railPredictions).error { banner(e, "Retry") { model.refreshNow() } }
            }
        }
    }
    private func banner(_ text: String, _ action: String?, _ run: @escaping () -> Void) -> some View {
        HStack {
            Text(text).font(.callout)
            Spacer()
            if let action { Button(action, action: run) }
        }
        .padding(.horizontal, 20).padding(.vertical, 10).background(Color.orange.opacity(0.18))
    }
}

struct BoardCard: View {
    @ObservedObject var model: AppModel
    let stop: StopRef, now: Date
    var rows = 6
    var body: some View {
        let theme = Theme.of(model.settings.theme)
        GeometryReader { g in
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text(stop.name).font(.transit(17, .bold)).foregroundStyle(theme.primary).lineLimit(1)
                    Spacer()
                    FreshnessLabel(snapshot: model.snapshot, freshness: model.snapshot.boardFreshness(stop, now: now), theme: theme, size: 11)
                }
                let list = model.snapshot.boards[stop.id]?.upcoming(at: now) ?? []
                if list.isEmpty {
                    Text(model.snapshot.boards[stop.id] == nil ? "Waiting for arrivals" : "No departures listed").font(.transit(13)).foregroundStyle(theme.secondary)
                }
                ForEach(list.prefix(rows)) { DepartureRow($0, now: now, size: 18, theme: theme, width: g.size.width) }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 34 + CGFloat(rows) * 30)
        .padding(18).background(theme.panel, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct DeparturesPane: View {
    @ObservedObject var model: AppModel
    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { t in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 380), spacing: 16)], spacing: 16) {
                    ForEach(model.settings.favorites) { BoardCard(model: model, stop: $0, now: t.date) }
                }.padding(20)
            }
        }.background(Theme.of(model.settings.theme).background)
    }
}

struct AlertsPane: View {
    @ObservedObject var model: AppModel
    var body: some View {
        let theme = Theme.of(model.settings.theme), s = model.snapshot
        TimelineView(.periodic(from: .now, by: 30)) { t in
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    section("Rail", s.alerts.filter { $0.category == .rail }, .alerts, t.date, theme)
                    section("Elevators and escalators", s.outages.sorted { ($0.category.rawValue, $0.title) < ($1.category.rawValue, $1.title) }, .outages, t.date, theme)
                    section("Bus", s.alerts.filter { $0.category == .bus }, .alerts, t.date, theme)
                }.padding(24)
            }
        }.background(theme.background)
    }
    private func section(_ title: String, _ list: [ServiceAlert], _ feed: Feed, _ now: Date, _ theme: Theme) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(title).font(.transit(17, .bold)).foregroundStyle(theme.primary)
                Spacer()
                FreshnessLabel(snapshot: model.snapshot, freshness: model.snapshot.freshness(feed, now: now), theme: theme, size: 11)
            }
            if list.isEmpty { Text(model.snapshot.status(feed).lastSuccess == nil ? "Not loaded yet" : "None reported").font(.transit(12)).foregroundStyle(theme.secondary) }
            ForEach(list) { a in
                HStack(alignment: .top) {
                    if a.category == .elevator || a.category == .escalator {
                        Text(a.category.rawValue.capitalized).font(.transit(11)).foregroundStyle(theme.accent).frame(width: 78, alignment: .leading)
                    }
                    AlertRow(a, theme: theme, size: 13, lines: 8)
                }
            }
        }
    }
}

// MARK: MapKit

final class LinePolyline: MKPolyline { var line: RailLine? }
final class VehicleAnnotation: MKPointAnnotation { var vehicle: Vehicle? }
final class StationAnnotation: MKPointAnnotation { var favorite = false }

private extension MapPane {
    /// Opens a card without a click, for debug captures.
    var debugTrain: String? {
        #if DEBUG
        if ProcessInfo.processInfo.environment["METRODESK_CLICK"] != nil { return model.motion.vehicles.first { $0.kind == .rail && $0.line == "SV" }?.id }
        #endif
        return nil
    }
}

struct MapPane: View {
    @ObservedObject var model: AppModel
    @State private var showRoutes = false
    @State private var showBuses = false
    @State private var selected: String?
    var body: some View {
        MapKitView(model: model, showRoutes: showRoutes, showBuses: showBuses, selected: $selected)
            .overlay(alignment: .bottomLeading) {
                if let id = selected ?? debugTrain { TrainCard(model: model, id: id) { selected = nil }.id(id).padding(14).padding(.bottom, 18) }
            }
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Buses", isOn: $showBuses)
                    Toggle("Bus routes", isOn: $showRoutes)
                    Text("\(model.motion.vehicles.filter { $0.kind == .rail }.count) trains, \(model.motion.vehicles.filter { $0.kind == .bus }.count) buses")
                    if model.motion.vehicles.contains(where: { $0.source == .circuitEstimate }) { Text("Hollow markers are estimated from track circuits") }
                    TimelineView(.periodic(from: .now, by: 5)) { t in
                        FreshnessLabel(snapshot: model.snapshot, freshness: model.snapshot.freshness(.trains, now: t.date), theme: .of(.map), size: 11)
                    }
                }.font(.callout).padding(12).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10)).padding(14)
            }
    }
}

/// How far the clicked train is from the user's station.
struct TrainCard: View {
    @ObservedObject var model: AppModel
    let id: String
    /// nil on the wallpaper, where clicking elsewhere dismisses the card.
    var close: (() -> Void)?
    @State private var updates: [GTFSRealtime.TripUpdate] = []

    private var stations: [Station] {
        var seen: Set<String> = []
        let near = (model.snapshot.walks ?? []).filter { $0.stop.kind == .rail && $0.isWalkable }.map(\.stop)
        return (model.settings.favorites.filter { $0.kind == .rail } + near).compactMap { model.network.station(code: $0.stopID) }.filter { seen.insert($0.id).inserted }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let v = model.motion.vehicles.first(where: { $0.id == id }) {
                let line = RailLine(rawValue: v.line)
                HStack(spacing: 8) {
                    Circle().fill(line?.color ?? .white).frame(width: 12, height: 12)
                    Text("\(line?.name ?? v.line) Line" + (v.destination.map { " to \($0)" } ?? "")).font(.headline)
                    Spacer()
                    if let close { Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel("Close") }
                }
                TimelineView(.periodic(from: .now, by: 5)) { t in
                    VStack(alignment: .leading, spacing: 8) {
                        let all = stations.map { ($0, model.network.distance(of: v, to: $0, updates: updates, now: t.date)) }
                        let served = all.filter { $0.1.status != .notServed }
                        ForEach(served.isEmpty ? all.prefix(1) : served.prefix(3), id: \.0.id) { row($0.0, $0.1, t.date) }
                        Text(footer(v, t.date)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                HStack { Text("This train is no longer being reported."); Spacer(); if let close { Button("Close", action: close) } }
            }
        }
        .padding(14).frame(width: 340).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .task {
            while !Task.isCancelled {
                let u = await model.tripUpdates()
                if Task.isCancelled { return }
                if !u.isEmpty { updates = u }
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
    }
    private func row(_ s: Station, _ d: TrainDistance, _ now: Date) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(s.name).fontWeight(.semibold)
                Text(detail(d)).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if let a = d.arrival, d.status != .passed, d.status != .atStation {
                let m = Int(a.timeIntervalSince(now) / 60)
                Text(m < 1 ? "Under 1 min" : "\(m) min").font(.title3.weight(.bold)).monospacedDigit()
            }
        }.accessibilityElement(children: .combine)
    }
    private func detail(_ d: TrainDistance) -> String {
        switch d.status {
        case .approaching(let m, let n): "\(TrainDistance.miles(m)) away, " + (n <= 1 ? "next stop" : "\(n) stops")
        case .atStation: "At the station now"
        case .passed: "Not ahead on this train's route"
        case .notServed: "This line doesn't stop here"
        case .unknown: "Distance unknown"
        }
    }
    private func footer(_ v: Vehicle, _ now: Date) -> String {
        [v.cars.map { "\($0) cars" }, model.here.map { "\(TrainDistance.miles($0.distance(to: v.coordinate))) from you in a straight line" },
         v.source == .simulated ? "simulated" : v.source == .circuitEstimate ? "position estimated from track circuit" : "position from \(max(0, Int(now.timeIntervalSince(v.reportedAt)))) s ago"]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

struct MapKitView: NSViewRepresentable {
    @ObservedObject var model: AppModel
    let showRoutes: Bool, showBuses: Bool
    @Binding var selected: String?

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> MKMapView {
        let m = MKMapView()
        m.delegate = context.coordinator
        m.appearance = NSAppearance(named: .darkAqua)
        let c = MKStandardMapConfiguration(emphasisStyle: .muted)
        c.pointOfInterestFilter = .excludingAll
        m.preferredConfiguration = c
        m.showsZoomControls = true
        m.region = MKCoordinateRegion(center: .init(latitude: 38.9, longitude: -77.05), latitudinalMeters: 15_000, longitudinalMeters: 15_000)
        if let c = model.settings.primary.coordinate { m.setCenter(.init(latitude: c.lat, longitude: c.lon + 0.02), animated: false) }
        return m
    }
    func updateNSView(_ m: MKMapView, context: Context) {
        let k = context.coordinator
        k.select = { selected = $0 }
        if selected == nil, let a = m.selectedAnnotations.first as? VehicleAnnotation, a.vehicle?.kind == .rail { m.deselectAnnotation(a, animated: true) }
        func cl(_ c: Coordinate) -> CLLocationCoordinate2D { .init(latitude: c.lat, longitude: c.lon) }
        m.showsUserLocation = model.settings.useLocation
        let key = "\(model.network.feedStart)\(model.network.stations.count)\(model.bus.routes.count)\(model.bus.feedStart)\(showRoutes)\(model.settings.favorites.map(\.id))"
        if key != k.key {
            k.key = key
            m.removeOverlays(m.overlays)
            m.removeAnnotations(m.annotations.filter { $0 is StationAnnotation })
            if showRoutes {
                m.addOverlays(model.bus.routes.flatMap(\.paths).map { p in LinePolyline(coordinates: p.points.map(cl), count: p.points.count) })
            }
            for s in model.network.segments() {
                for (i, line) in s.lines.enumerated() {
                    // Shared track: shift each line sideways by a few metres so every colour stays visible.
                    let shift = (Double(i) - Double(s.lines.count - 1) / 2) * 0.0007
                    let p = LinePolyline(coordinates: s.points.map { cl(Coordinate(lat: $0.lat + shift, lon: $0.lon)) }, count: s.points.count)
                    p.line = line
                    m.addOverlay(p)
                }
            }
            m.addAnnotations(model.network.stations.map { s in
                let a = StationAnnotation()
                a.coordinate = cl(s.coordinate); a.title = s.name; a.subtitle = s.lines.map(\.name).joined(separator: ", ")
                a.favorite = model.isFavorite(s.ref)
                return a
            })
        }
        let next = Dictionary(model.motion.vehicles.filter { $0.kind == .rail || showBuses }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        m.removeAnnotations(k.vehicles.filter { next[$0.key] == nil }.map(\.value))
        k.vehicles = k.vehicles.filter { next[$0.key] != nil }
        var added: [VehicleAnnotation] = []
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = VehicleMotion.duration
            ctx.allowsImplicitAnimation = true
            for (id, v) in next {
                let a = k.vehicles[id] ?? VehicleAnnotation()
                let redraw = a.vehicle.map { $0.line != v.line || $0.source != v.source || $0.bearing != v.bearing } ?? false
                if a.vehicle?.coordinate != v.coordinate { a.coordinate = cl(v.coordinate) }
                a.vehicle = v
                a.title = v.kind == .rail ? "\(RailLine(rawValue: v.line)?.name ?? v.line) Line" : "Bus \(v.line)"
                a.subtitle = [v.destination.map { "to \($0)" }, v.cars.map { "\($0) cars" },
                              v.source == .circuitEstimate ? "estimated from track circuit" : v.source == .simulated ? "simulated" : nil].compactMap { $0 }.joined(separator: ", ")
                if k.vehicles[id] == nil { k.vehicles[id] = a; added.append(a) }
                if redraw, let view = m.view(for: a) { k.style(view, v) }
            }
        }
        m.addAnnotations(added)
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var key = "", vehicles: [String: VehicleAnnotation] = [:]
        private var images: [String: NSImage] = [:]
        var select: (String?) -> Void = { _ in }

        func mapView(_ m: MKMapView, didSelect view: MKAnnotationView) {
            guard let v = (view.annotation as? VehicleAnnotation)?.vehicle, v.kind == .rail else { return }
            view.zPriority = .max
            DispatchQueue.main.async { self.select(v.id) }
        }
        func mapView(_ m: MKMapView, didDeselect view: MKAnnotationView) {
            guard let v = (view.annotation as? VehicleAnnotation)?.vehicle, v.kind == .rail else { return }
            view.zPriority = .init(rawValue: 900)
            // Picking another train sends deselect then select, so the later call wins.
            DispatchQueue.main.async { self.select(nil) }
        }

        func mapView(_ m: MKMapView, rendererFor o: MKOverlay) -> MKOverlayRenderer {
            let r = MKPolylineRenderer(overlay: o)
            let line = (o as? LinePolyline)?.line
            r.strokeColor = line.map { NSColor($0.color) } ?? NSColor.white.withAlphaComponent(0.25)
            r.lineWidth = line == nil ? 1 : 4
            r.lineCap = .round
            return r
        }
        func mapView(_ m: MKMapView, viewFor a: MKAnnotation) -> MKAnnotationView? {
            let id = a is StationAnnotation ? "station" : "vehicle"
            guard a is StationAnnotation || a is VehicleAnnotation else { return nil }
            let v = m.dequeueReusableAnnotationView(withIdentifier: id) ?? MKAnnotationView(annotation: a, reuseIdentifier: id)
            v.annotation = a
            v.canShowCallout = (a as? VehicleAnnotation)?.vehicle?.kind != .rail // trains open the card instead
            if let s = a as? StationAnnotation {
                v.image = dot("station\(s.favorite)", s.favorite ? 12 : 7, .black, s.favorite ? .systemYellow : .white)
                v.zPriority = .init(rawValue: 400)
            } else if let x = (a as? VehicleAnnotation)?.vehicle { style(v, x) }
            return v
        }
        func style(_ view: MKAnnotationView, _ v: Vehicle) {
            if v.kind == .bus { view.image = dot("bus", 6, NSColor.white.withAlphaComponent(0.75), .clear); view.zPriority = .init(rawValue: 300); return }
            let c = NSColor(RailLine(rawValue: v.line)?.color ?? .white)
            view.image = train(v, c)
            view.zPriority = .init(rawValue: 900)
        }
        /// Line-coloured disc with the line code, and a nose showing which way the train is heading.
        private func train(_ v: Vehicle, _ color: NSColor) -> NSImage {
            let turn = v.bearing.map { Int(($0 / 15).rounded()) * 15 % 360 }, estimated = v.source == .circuitEstimate
            let key = "train\(v.line)\(turn.map(String.init) ?? "-")\(estimated)"
            if let i = images[key] { return i }
            let i = NSImage(size: NSSize(width: 38, height: 38), flipped: false) { r in
                let mid = NSPoint(x: r.midX, y: r.midY), body = NSBezierPath(ovalIn: NSRect(x: mid.x - 11, y: mid.y - 11, width: 22, height: 22))
                if let turn {
                    let nose = NSBezierPath()
                    nose.move(to: NSPoint(x: 0, y: 18)); nose.line(to: NSPoint(x: 7.5, y: 8)); nose.line(to: NSPoint(x: -7.5, y: 8)); nose.close()
                    var t = AffineTransform(translationByX: mid.x, byY: mid.y)
                    t.rotate(byDegrees: -CGFloat(turn))
                    nose.transform(using: t)
                    NSColor.white.setFill(); nose.fill()
                }
                (estimated ? NSColor.black : color).setFill(); body.fill()
                (estimated ? color : NSColor.white).setStroke(); body.lineWidth = 2; body.stroke()
                let text = NSAttributedString(string: v.line, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 10, weight: .heavy), .foregroundColor: estimated ? color : NSColor.black])
                let s = text.size()
                text.draw(at: NSPoint(x: mid.x - s.width / 2, y: mid.y - s.height / 2))
                return true
            }
            images[key] = i
            return i
        }
        private func dot(_ key: String, _ size: CGFloat, _ fill: NSColor, _ stroke: NSColor) -> NSImage {
            if let i = images[key] { return i }
            let i = NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
                let w = size * 0.18, p = NSBezierPath(ovalIn: r.insetBy(dx: w, dy: w))
                p.lineWidth = w
                fill.setFill(); p.fill(); stroke.setStroke(); p.stroke()
                return true
            }
            images[key] = i
            return i
        }
    }
}

// MARK: Stops

struct StopsPane: View {
    @ObservedObject var model: AppModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                GroupBox("Favorites. The first one drives the menu bar.") {
                    VStack(spacing: 8) {
                        ForEach(model.settings.favorites) { f in
                            HStack {
                                StopLabel(stop: f, detail: nil)
                                Spacer()
                                if f.id != model.settings.primary.id {
                                    Button("Make first") { model.settings.favorites.removeAll { $0.id == f.id }; model.settings.favorites.insert(f, at: 0) }
                                }
                                Button("Remove") { model.toggleFavorite(f) }.disabled(model.settings.favorites.count == 1)
                            }
                        }
                    }.padding(8)
                }
                NearbySection(model: model)
                GroupBox("Find a station or bus stop") {
                    StopSearch(model: model, limit: 25) { s in
                        Button(model.isFavorite(s) ? "Added" : "Add") { model.toggleFavorite(s) }.disabled(model.isFavorite(s))
                    }.padding(8)
                }
            }.padding(24)
        }
    }
}

struct StopLabel: View {
    let stop: StopRef, detail: String?
    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(stop.name)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
        } icon: { Image(systemName: stop.kind == .rail ? "tram.fill" : "bus.fill") }
    }
}

struct StopSearch<Action: View>: View {
    @ObservedObject var model: AppModel
    let limit: Int
    @ViewBuilder let action: (StopRef) -> Action
    @State private var query = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Station name, street, stop number or bus route", text: $query).textFieldStyle(.roundedBorder)
            ForEach(results, id: \.0.id) { s, detail in
                HStack { StopLabel(stop: s, detail: detail); Spacer(); action(s) }
            }
            if query.count > 1, results.isEmpty { Text("No matches").foregroundStyle(.secondary) }
        }
    }
    private var results: [(StopRef, String)] {
        let words = query.lowercased().split(separator: " ")
        guard query.count > 1 else { return [] }
        func hit(_ t: String) -> Bool { let l = t.lowercased(); return words.allSatisfy { l.contains($0) } }
        let rail = model.network.stations.filter { hit($0.name) }.map { ($0.ref, $0.lines.map(\.name).joined(separator: ", ")) }
        let bus = model.bus.stops.lazy.filter { hit("\($0.name) \($0.id) \($0.routes.joined(separator: " "))") }.prefix(limit)
            .map { ($0.ref, "Stop \($0.id)" + ($0.routes.isEmpty ? "" : ", routes \($0.routes.joined(separator: ", "))")) }
        return Array((rail + bus).prefix(limit))
    }
}

struct NearbySection: View {
    @ObservedObject var model: AppModel
    @State private var address = ""
    @State private var message: String?
    var body: some View {
        GroupBox("Nearby") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Use my location (Apple Maps works out walking times)", isOn: $model.settings.useLocation)
                HStack {
                    TextField("Or enter an address (looked up with Apple Maps)", text: $address).textFieldStyle(.roundedBorder).onSubmit(find)
                    Button("Set", action: find).disabled(address.isEmpty)
                    if model.settings.manualLocation != nil { Button("Clear") { model.settings.manualLocation = nil; model.settings.manualLocationName = nil } }
                }
                if let m = message ?? model.location.message { Text(m).font(.callout).foregroundStyle(.secondary) }
                if let n = model.settings.manualLocationName, model.location.coordinate == nil || !model.settings.useLocation { Text("Near \(n)").font(.callout).foregroundStyle(.secondary) }
                if let here = model.here {
                    ForEach(model.network.nearestStations(to: here, limit: 4), id: \.station.id) { row($0.station.ref, $0.meters, $0.station.lines.map(\.name).joined(separator: ", ")) }
                    ForEach(model.bus.nearestStops(to: here, limit: 6), id: \.stop.id) { row($0.stop.ref, $0.meters, "Routes " + $0.stop.routes.joined(separator: ", ")) }
                }
            }.padding(8)
        }
    }
    private func row(_ s: StopRef, _ meters: Double, _ detail: String) -> some View {
        HStack {
            StopLabel(stop: s, detail: "About \(CommutePlanner.walkEstimate(meters: meters)) min walk. \(detail)")
            Spacer()
            Button(model.isFavorite(s) ? "Added" : "Add") { model.toggleFavorite(s) }.disabled(model.isFavorite(s))
        }
    }
    private func find() {
        Task {
            do {
                if let (c, name) = try await LocationService.geocode(address) {
                    model.settings.manualLocation = c; model.settings.manualLocationName = name; message = nil
                } else { message = "No match for that address." }
            } catch { message = "Couldn't look up that address." }
        }
    }
}

// MARK: Commute

struct CommutePane: View {
    @ObservedObject var model: AppModel
    @State private var adding = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Toggle("Commute mode", isOn: $model.settings.commute.enabled)
                GroupBox("Next departures you can catch") { TimelineView(.periodic(from: .now, by: 5)) { t in options(t.date) }.padding(8) }
                GroupBox("Places") {
                    VStack(alignment: .leading, spacing: 12) {
                        if model.settings.places.isEmpty { Text("Add home and work to get leave times.").foregroundStyle(.secondary) }
                        ForEach($model.settings.places) { $p in
                            HStack {
                                TextField("Name", text: $p.name).frame(width: 110)
                                Text("from \(p.stop.name)").lineLimit(1)
                                Spacer()
                                Stepper("\(p.walkMinutes) min walk", value: $p.walkMinutes, in: 0...60).fixedSize()
                                Button("Remove") { model.settings.places.removeAll { $0.id == p.id } }
                            }
                        }
                        Button("Add a place") { adding = true }
                    }.padding(8)
                }
                GroupBox("Trip") {
                    Form {
                        Picker("From", selection: $model.settings.commute.originID) {
                            Text("Automatic by time of day").tag(UUID?.none)
                            ForEach(model.settings.places) { Text($0.name).tag(Optional($0.id)) }
                        }
                        Picker("To", selection: $model.settings.commute.destinationID) {
                            Text("Automatic").tag(UUID?.none)
                            ForEach(model.settings.places) { Text($0.name).tag(Optional($0.id)) }
                        }
                        Stepper("Buffer: \(model.settings.commute.bufferMinutes) min", value: $model.settings.commute.bufferMinutes, in: 0...30)
                        LabeledContent("Lines") {
                            HStack { ForEach(RailLine.allCases, id: \.self) { l in Toggle(l.name, isOn: line(l.rawValue)).toggleStyle(.button).tint(model.settings.commute.lines.contains(l.rawValue) ? l.color : nil) } }
                        }
                        Text("No line selected means any line or route.").font(.caption).foregroundStyle(.secondary)
                    }.padding(8)
                }
                GroupBox("Reminders") {
                    Form {
                        Toggle("Notify me when it's time to leave", isOn: Binding(get: { model.settings.commute.notify }, set: setNotify))
                        DatePicker("Usually leave home at", selection: time(\.outboundMinute), displayedComponents: .hourAndMinute)
                        DatePicker("Usually leave work at", selection: time(\.homewardMinute), displayedComponents: .hourAndMinute)
                        Toggle("Weekdays only", isOn: $model.settings.commute.weekdaysOnly)
                    }.padding(8)
                }
            }.padding(24)
        }.sheet(isPresented: $adding) { AddPlace(model: model) }
    }
    @ViewBuilder private func options(_ now: Date) -> some View {
        let list = model.commuteOptions(at: now)
        VStack(alignment: .leading, spacing: 10) {
            if list.isEmpty { Text(model.settings.places.isEmpty ? "Save a place first." : "No matching departures listed right now.").foregroundStyle(.secondary) }
            ForEach(list.prefix(6)) { o in
                HStack(spacing: 12) {
                    LineBadge(o.departure, size: 20, theme: .of(model.settings.theme == .board ? .map : model.settings.theme))
                    Text(o.departure.destination).lineLimit(1)
                    Text(o.departure.arrival, style: .time).foregroundStyle(.secondary)
                    Spacer()
                    switch o.state {
                    case .missed: Text("Too late to walk").foregroundStyle(.secondary)
                    case .leaveNow: Text("Leave now").bold().foregroundStyle(.orange)
                    case .upcoming:
                        Text("Leave at \(o.leaveAt.formatted(date: .omitted, time: .shortened))")
                        if !model.settings.demo { Button("Remind me") { Task { if await model.reminders.authorize() { model.reminders.schedule(o) } else { denied() } } } }
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func denied() { model.settingsError = "Notifications are off for MetroDesk. Allow them in System Settings." }
    private func setNotify(_ on: Bool) {
        guard on else { model.settings.commute.notify = false; return }
        Task { if await model.reminders.authorize() { model.settings.commute.notify = true } else { denied() } }
    }
    private func line(_ l: String) -> Binding<Bool> {
        Binding(get: { model.settings.commute.lines.contains(l) }, set: { if $0 { model.settings.commute.lines.insert(l) } else { model.settings.commute.lines.remove(l) } })
    }
    private func time(_ k: WritableKeyPath<CommuteSettings, Int>) -> Binding<Date> {
        Binding(get: { Calendar.current.startOfDay(for: Date()).addingTimeInterval(Double(model.settings.commute[keyPath: k]) * 60) },
                set: { let c = Calendar.current.dateComponents([.hour, .minute], from: $0); model.settings.commute[keyPath: k] = (c.hour ?? 0) * 60 + (c.minute ?? 0) })
    }
}

struct AddPlace: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var role = SavedPlace.Role.home
    @State private var name = "Home"
    @State private var address = ""
    @State private var found: Coordinate?
    @State private var message: String?
    @State private var walk = 8
    @State private var stop: StopRef?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add a place").font(.title2.bold())
            Picker("Type", selection: $role) { ForEach(SavedPlace.Role.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) } }.pickerStyle(.segmented)
                .onChange(of: role) { r in if ["Home", "Work", "Other", ""].contains(name) { name = r.rawValue.capitalized } }
            TextField("Name", text: $name)
            HStack {
                TextField("Address (optional, finds nearby stops)", text: $address).onSubmit(find)
                Button("Find", action: find).disabled(address.isEmpty)
                if let here = model.here { Button("Use current location") { locate(here) } }
            }
            if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
            if let c = found {
                ForEach(model.network.nearestStations(to: c, limit: 2), id: \.station.id) { pick($0.station.ref, $0.meters) }
                ForEach(model.bus.nearestStops(to: c, limit: 3), id: \.stop.id) { pick($0.stop.ref, $0.meters) }
            }
            ScrollView { StopSearch(model: model, limit: 6) { s in Button("Choose") { stop = s } } }.frame(height: 170)
            Stepper("\(walk) min walk to \(stop?.name ?? "the stop")", value: $walk, in: 0...60)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save place") {
                    guard let stop else { return }
                    model.settings.places.append(SavedPlace(role: role, name: name, coordinate: found, stop: stop, walkMinutes: walk))
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(stop == nil || name.isEmpty)
            }
        }.textFieldStyle(.roundedBorder).padding(24).frame(width: 520)
    }
    private func pick(_ s: StopRef, _ m: Double) -> some View {
        let w = CommutePlanner.walkEstimate(meters: m)
        return HStack { StopLabel(stop: s, detail: "About \(w) min walk"); Spacer(); Button("Choose") { stop = s; walk = min(60, w) } }
    }
    private func locate(_ c: Coordinate) {
        found = c
        if let n = model.network.nearestStations(to: c, limit: 1).first { stop = n.station.ref; walk = min(60, CommutePlanner.walkEstimate(meters: n.meters)) }
    }
    private func find() {
        Task {
            if let r = try? await LocationService.geocode(address) { locate(r.0); message = r.1 } else { message = "No match for that address." }
        }
    }
}

// MARK: Popover

struct CompactDashboard: View {
    @ObservedObject var model: AppModel
    let openWindow: (Pane) -> Void
    @State private var picked: StopRef?
    var body: some View {
        let theme = Theme.of(model.settings.theme)
        let stop = picked ?? model.settings.primary
        TimelineView(.periodic(from: .now, by: 5)) { t in
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Picker("Station", selection: Binding(get: { stop }, set: { picked = $0 })) {
                        ForEach(model.settings.favorites) { Text($0.name).tag($0) }
                        if !model.isFavorite(stop) { Text(stop.name).tag(stop) }
                    }.labelsHidden().fixedSize()
                    Spacer()
                    FreshnessLabel(snapshot: model.snapshot, freshness: model.snapshot.boardFreshness(stop, now: t.date), theme: theme, size: 10)
                }
                let list = model.snapshot.boards[stop.id]?.upcoming(at: t.date) ?? []
                if list.isEmpty {
                    Text(model.settings.demo || model.keyState == .present ? "No departures listed" : "Add a WMATA API key in Settings to see arrivals.")
                        .font(.transit(12)).foregroundStyle(theme.secondary)
                }
                ForEach(list.prefix(6)) { DepartureRow($0, now: t.date, size: 16, theme: theme, width: 328) }
                if let walks = model.snapshot.walks, !walks.isEmpty {
                    Divider()
                    NearbyStrip(walks: Array(walks.filter { $0.isWalkable || $0.stop.id == stop.id }.prefix(4)), snapshot: model.snapshot, now: t.date, theme: theme, size: 12)
                        .environment(\.selectStop) { picked = $0 }
                } else if model.here == nil, !model.settings.useLocation {
                    Button("Turn on location for walking times") { model.settings.useLocation = true }.controlSize(.small)
                }
                if let c = CommutePlanner.next(model.commuteOptions(at: t.date)), let o = model.origin {
                    Divider()
                    Text(c.state == .leaveNow ? "Leave \(o.name) now for \(c.departure.destination)" : "Leave \(o.name) at \(c.leaveAt.formatted(date: .omitted, time: .shortened)) for \(c.departure.destination)")
                        .font(.transit(12, .semibold)).foregroundStyle(theme.primary)
                }
                let alerts = model.snapshot.alerts(relevantTo: Set((model.snapshot.boards[stop.id]?.departures ?? []).map(\.line)))
                if !alerts.isEmpty {
                    Divider()
                    ForEach(alerts.prefix(2)) { AlertRow($0, theme: theme, size: 11.5) }
                }
                Divider()
                HStack {
                    Button("Dashboard") { openWindow(.departures) }
                    Button("Settings") { openWindow(.settings) }
                    Spacer()
                    Button { model.refreshNow() } label: { Image(systemName: "arrow.clockwise") }.help("Refresh")
                    Button("Quit") { NSApp.terminate(nil) }
                }.controlSize(.small)
            }
            .padding(16).frame(width: 360).background(theme.background)
        }.preferredColorScheme(.dark)
    }
}

// MARK: Settings and onboarding

struct KeyEntry: View {
    @ObservedObject var model: AppModel
    var onSaved: () -> Void = {}
    @State private var key = ""
    @State private var busy = false
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SecureField("WMATA API key", text: $key).textFieldStyle(.roundedBorder).onSubmit(save)
                Button(busy ? "Checking" : "Check and save", action: save).disabled(key.isEmpty || busy)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.orange) }
            HStack(spacing: 4) {
                Text("Free from").foregroundStyle(.secondary)
                Link("developer.wmata.com", destination: URL(string: "https://developer.wmata.com/")!)
                Text("Stored only in your Mac's Keychain.").foregroundStyle(.secondary)
            }.font(.callout)
        }
    }
    private func save() {
        busy = true; error = nil
        Task {
            do { try await model.saveKey(key); key = ""; onSaved() } catch { self.error = error.localizedDescription }
            busy = false
        }
    }
}

struct SettingsPane: View {
    @ObservedObject var model: AppModel
    @State private var launch = LaunchAtLogin.enabled
    var body: some View {
        Form {
            Section("Data") {
                if model.usesServer { LabeledContent("Live data") { Text("Provided by MetroDesk") } }
                else if model.keyState == .present { LabeledContent("WMATA API key") { HStack { Text("Saved in Keychain"); Button("Remove") { model.removeKey() } } } }
                else { KeyEntry(model: model) }
                Toggle("Demo mode (simulated data)", isOn: $model.settings.demo)
                Picker("Refresh", selection: $model.settings.refresh) { ForEach(RefreshRate.allCases, id: \.self) { Text($0.name).tag($0) } }
                LabeledContent("Map data") { HStack { Text(model.mapDataStatus).lineLimit(3); Button("Update now") { model.refreshMapData(force: true) }.disabled(model.keyState != .present || model.settings.demo) } }
            }
            Section("Appearance") {
                Picker("Theme", selection: $model.settings.theme) { ForEach(ThemeID.allCases, id: \.self) { Text($0.name).tag($0) } }.pickerStyle(.segmented)
                Toggle("Show next arrival in the menu bar", isOn: $model.settings.menuBarShowsCountdown)
            }
            Section("Wallpaper") {
                Toggle("Show live wallpaper", isOn: $model.settings.wallpaper.enabled)
                Picker("Method", selection: $model.settings.wallpaper.mode) { ForEach(WallpaperSettings.Mode.allCases, id: \.self) { Text($0.name).tag($0) } }
                Text("Live layer sits behind desktop icons and animates. Rendered picture updates your desktop picture once a minute; use it if the live layer misbehaves.").font(.caption).foregroundStyle(.secondary)
                Picker("Map shape", selection: $model.settings.wallpaper.style) { ForEach(MapStyle.allCases, id: \.self) { Text($0.name).tag($0) } }
                Picker("Area", selection: $model.settings.wallpaper.extent) { ForEach(MapExtent.allCases, id: \.self) { Text($0.name).tag($0) } }
                Toggle("Trains", isOn: $model.settings.wallpaper.showTrains)
                Toggle("Buses", isOn: $model.settings.wallpaper.showBuses)
                Toggle("Bus routes", isOn: $model.settings.wallpaper.showBusRoutes)
                Toggle("Service alerts", isOn: $model.settings.wallpaper.showAlerts)
                ForEach(NSScreen.screens, id: \.uuid) { s in
                    Toggle("Show on \(s.localizedName)", isOn: Binding(
                        get: { !model.settings.wallpaper.excludedDisplays.contains(s.uuid) },
                        set: { if $0 { model.settings.wallpaper.excludedDisplays.remove(s.uuid) } else { model.settings.wallpaper.excludedDisplays.insert(s.uuid) } }))
                }
            }
            Section("Desktop widgets") {
                ForEach($model.settings.desktopWidgets) { $w in
                    HStack {
                        Picker("Size", selection: $w.size) { ForEach(DesktopWidget.Size.allCases, id: \.self) { Text($0.name).tag($0) } }.labelsHidden().fixedSize()
                        Picker("Station", selection: $w.stop) {
                            Text("Nearest station").tag(StopRef?.none)
                            ForEach(model.settings.favorites) { Text($0.name).tag(Optional($0)) }
                            if let s = w.stop, !model.isFavorite(s) { Text(s.name).tag(Optional(s)) }
                        }.labelsHidden()
                        Spacer()
                        Button("Remove") { model.settings.desktopWidgets.removeAll { $0.id == w.id } }
                    }
                }
                Button("Add desktop widget") { model.settings.desktopWidgets.append(DesktopWidget(size: .medium, stop: model.settings.primary)) }
                Text("Drag one to move it. Right-click for size and station. These work on macOS 13 and later.").font(.caption).foregroundStyle(.secondary)
            }
            Section("System") {
                Toggle("Open at login", isOn: Binding(get: { launch }, set: { on in
                    do { try LaunchAtLogin.set(on) } catch { model.settingsError = "Couldn't change the login item: \(error.localizedDescription)" }
                    launch = LaunchAtLogin.enabled
                    if on, LaunchAtLogin.needsApproval { model.settingsError = "Approve MetroDesk in System Settings, under Login Items." }
                }))
            }
            Section {
                Text("Transit data provided by WMATA, as is and as available. MetroDesk is an independent project with no affiliation to, or endorsement by, WMATA. Predictions can be wrong or late.").font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }
}

struct Onboarding: View {
    @ObservedObject var model: AppModel
    var body: some View {
        let theme = Theme.of(.board)
        VStack(alignment: .leading, spacing: 26) {
            DotText("METRODESK", height: 34, color: theme.primary)
            Text("Live DC trains and buses on your desktop, in your menu bar and in widgets.").font(.title3)
            VStack(alignment: .leading, spacing: 10) {
                Text("Your station").font(.headline)
                Picker("Station", selection: Binding(get: { model.settings.primary.stopID }, set: { id in
                    if let s = model.network.station(code: id) { model.settings.favorites = [s.ref] }
                })) { ForEach(model.network.stations.sorted { $0.name < $1.name }) { Text($0.name).tag($0.id) } }.labelsHidden().frame(width: 320)
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Theme").font(.headline)
                Picker("Theme", selection: $model.settings.theme) { ForEach(ThemeID.allCases, id: \.self) { Text($0.name).tag($0) } }.pickerStyle(.segmented).labelsHidden().frame(width: 420)
            }
            Toggle("Turn on the live wallpaper", isOn: $model.settings.wallpaper.enabled)
            VStack(alignment: .leading, spacing: 10) {
                Text("Live data").font(.headline)
                if model.usesServer { Button("Start") { model.settings.onboarded = true }.controlSize(.large).buttonStyle(.borderedProminent) }
                else { KeyEntry(model: model) { model.settings.onboarded = true } }
            }
            Button("Explore with demo data") { model.settings.demo = true; model.settings.onboarded = true }
            Spacer(minLength: 0)
        }
        .padding(48).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(theme.background).preferredColorScheme(.dark)
    }
}
