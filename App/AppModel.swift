import AppKit
import Combine
import MetroCore
import MetroUI
import SwiftUI
import WidgetKit

enum KeyState: Equatable { case loading, missing, present, invalid, unreadable(String) }

@MainActor
final class AppModel: ObservableObject {
    @Published var settings: AppSettings { didSet { if settings != oldValue { settingsChanged(from: oldValue) } } }
    @Published private(set) var snapshot: TransitSnapshot
    @Published private(set) var motion = VehicleMotion()
    @Published private(set) var network: TransitNetwork
    @Published private(set) var bus: BusNetwork
    @Published private(set) var keyState = KeyState.missing
    @Published private(set) var mapDataStatus = "Bundled map"
    @Published var settingsError: String?

    let store: SharedStore
    let location = LocationService()
    let reminders = ReminderService()
    private let walking = WalkService()
    private var walks: [Walk]?
    /// Station and train picked by clicking the wallpaper.
    @Published var focusStop: StopRef?
    @Published var wallpaperTrain: String?
    var openPane: ((Pane) -> Void)?
    private let keychain = KeychainStore()
    private let keyBox = KeyBox()
    private let client: WMATAClient
    private var locator: CircuitLocator?
    private var due: [Feed: Date] = [:]
    private var loop: Task<Void, Never>?
    private var gtfsTask: Task<Void, Never>?
    private var mapDue = Date.distantPast
    private var saveTask: Task<Void, Never>?
    private var visible: Set<String> = []
    private var asleep = false
    private var lastWidgetReload = Date.distantPast
    private var bag: Set<AnyCancellable> = []

    init(store: SharedStore = SharedStore()) {
        self.store = store
        var s = store.load(AppSettings.self, "settings") ?? AppSettings()
        if CommandLine.arguments.contains("--demo") { s.demo = true; s.onboarded = true }
        settings = s
        network = store.load(TransitNetwork.self, "network") ?? .bundled
        bus = store.load(BusNetwork.self, "bus") ?? .bundled
        let cached = store.load(TransitSnapshot.self, "snapshot")
        snapshot = cached.flatMap { $0.isDemo == s.demo ? $0 : nil } ?? TransitSnapshot(isDemo: s.demo)
        let box = keyBox
        client = WMATAClient(server: Self.server) { box.value }
        walks = snapshot.walks
        location.$coordinate.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in self?.updateWalks() }.store(in: &bag)
        location.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        loadKey()
    }

    // MARK: Key

    /// Relay that supplies live data without a personal key. Set at build time with METRODESK_SERVER; empty in source builds.
    static let server: URL? = {
        #if DEBUG
        if let s = ProcessInfo.processInfo.environment["METRODESK_SERVER"] { return URL(string: s) }
        #endif
        return (Bundle.main.object(forInfoDictionaryKey: "MetroDeskServer") as? String).flatMap { $0.isEmpty ? nil : URL(string: "https://" + $0) }
    }()
    var usesServer: Bool { Self.server != nil }

    private func loadKey() {
        if usesServer { keyState = .present; return }
        #if DEBUG
        if let k = ProcessInfo.processInfo.environment["METRODESK_KEY"] { keyBox.value = k; keyState = .present; return }
        #endif
        // After an update macOS may ask for permission to read the key. Waiting for that must not freeze the app.
        keyState = .loading
        let keychain = keychain
        Task { [weak self] in
            let result = await Task.detached { Result { try keychain.read() } }.value
            guard let self, self.keyState == .loading else { return }
            switch result {
            case .success(let k):
                self.keyBox.value = k
                self.keyState = k?.isEmpty == false ? .present : .missing
            case .failure(let e): self.keyState = .unreadable(e.localizedDescription)
            }
            self.restart()
        }
    }
    /// Checks the key with WMATA before saving it to the Keychain.
    func saveKey(_ raw: String) async throws {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.allSatisfy({ $0.isASCII && $0.isLetter || $0.isNumber }) else { throw WMATAError.invalidKey }
        try await client.validate(key: key)
        try keychain.write(key)
        keyBox.value = key
        keyState = .present
        settings.demo = false
        restart()
    }
    func removeKey() {
        do { try keychain.delete(); keyBox.value = nil; keyState = .missing; restart() }
        catch { settingsError = error.localizedDescription }
    }

    // MARK: Lifecycle

    func start() {
        let c = NSWorkspace.shared.notificationCenter
        c.publisher(for: NSWorkspace.screensDidSleepNotification).sink { [weak self] _ in self?.asleep = true; self?.loop?.cancel() }.store(in: &bag)
        c.publisher(for: NSWorkspace.screensDidWakeNotification).sink { [weak self] _ in self?.asleep = false; self?.restart() }.store(in: &bag)
        firstRunSetup()
        if settings.useLocation { location.start() }
        updateWalks()
        restart()
    }

    /// Views report visibility so vehicle feeds slow down when nothing shows them.
    func setVisible(_ id: String, _ on: Bool) {
        let before = visible.isEmpty
        if on { visible.insert(id) } else { visible.remove(id) }
        if before, !visible.isEmpty { due[.trains] = nil; due[.buses] = nil; startLoop() }
    }

    func restart() {
        due = [:]
        if snapshot.isDemo != settings.demo {
            snapshot = TransitSnapshot(isDemo: settings.demo)
            motion = VehicleMotion()
            network = settings.demo ? .bundled : store.load(TransitNetwork.self, "network") ?? .bundled
            bus = settings.demo ? .bundled : store.load(BusNetwork.self, "bus") ?? .bundled
        }
        startLoop()
        refreshMapData()
    }

    /// Runs once after onboarding. macOS shows its own permission prompt before any location is shared.
    private func firstRunSetup() {
        guard settings.onboarded else { return }
        if !settings.askedLocation {
            settings.askedLocation = true
            if settings.manualLocation == nil { settings.useLocation = true }
        }
        if !settings.seededWidget {
            settings.seededWidget = true
            // WidgetKit widgets need macOS 14, so older systems start with one of the app's own.
            if #unavailable(macOS 14.0), settings.desktopWidgets.isEmpty { settings.desktopWidgets = [DesktopWidget(stop: settings.primary)] }
        }
    }

    private func updateWalks() {
        walking.update(from: here, favorites: tracked, network: network) { [weak self] w in
            guard let self else { return }
            self.walks = w
            self.snapshot.walks = w
            self.reloadWidgets()
        }
    }

    func stop(for w: DesktopWidget) -> StopRef { w.stop ?? snapshot.nearestStation ?? settings.primary }
    /// Trains only: buses would bury a small map.
    var railMotion: VehicleMotion { motion.only(.rail) }

    /// WMATA's predicted stop times, fetched only while a train is selected on the map.
    func tripUpdates() async -> [GTFSRealtime.TripUpdate] {
        guard !settings.demo, keyState == .present else { return [] }
        return (try? await client.railTripUpdates().tripUpdates) ?? []
    }

    func refreshNow() { due = [:]; startLoop() }

    private func startLoop() {
        loop?.cancel()
        guard !asleep else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = await self?.tick() else { return }
                try? await Task.sleep(nanoseconds: UInt64(max(1, wait) * 1e9))
            }
        }
    }

    private func interval(_ f: Feed) -> TimeInterval {
        let saver: Double = ProcessInfo.processInfo.isLowPowerModeEnabled ? 2 : 1
        switch f {
        case .trains: return visible.isEmpty ? 300 : settings.refresh.positions * saver
        case .buses: return visible.isEmpty ? 300 : max(20, settings.refresh.positions * saver)
        case .railPredictions, .busPredictions: return (visible.isEmpty ? max(60, settings.refresh.predictions) : settings.refresh.predictions) * saver
        case .alerts: return 90 * saver
        case .outages: return 600
        }
    }

    private func tick() async -> TimeInterval {
        if settings.demo {
            apply(DemoEngine(network: network, bus: bus).snapshot(at: Date(), favorites: tracked))
            return visible.isEmpty ? 30 : 5
        }
        if keyState == .loading { return 300 }
        guard keyState == .present else {
            snapshot.fail(.railPredictions, WMATAError.missingKey.localizedDescription)
            return 300
        }
        if Date() > mapDue { refreshMapData() }
        let now = Date()
        let ready = Feed.allCases.filter { (due[$0] ?? .distantPast) <= now }
        for f in ready { due[f] = now.addingTimeInterval(interval(f)) }
        await withTaskGroup(of: Void.self) { g in for f in ready { g.addTask { await self.fetch(f) } } }
        guard !Task.isCancelled, !settings.demo else { return 1 }
        if !ready.isEmpty { apply(snapshot) }
        let next = Feed.allCases.compactMap { due[$0] }.min() ?? now
        return next.timeIntervalSinceNow
    }

    private func fetch(_ f: Feed) async {
        do {
            // Results are collected first, then written in one step, so a mode switch mid-request can't mix data.
            let update: (inout TransitSnapshot) -> Void
            switch f {
            case .railPredictions:
                let boards = Mapping.railBoards(try await client.railPredictions(), network: network, fetchedAt: Date())
                update = { s in boards.forEach { s.boards[$0.stop.id] = $0 } }
            case .busPredictions:
                let stops = tracked.filter { $0.kind == .bus }.prefix(12)
                var boards: [StopBoard] = []
                for s in stops { boards.append(Mapping.busBoard(try await client.busPredictions(stopID: s.stopID), stop: s, fetchedAt: Date())) }
                update = { s in boards.forEach { s.boards[$0.stop.id] = $0 } }
            case .trains:
                // Either feed alone is enough to draw trains, so only a double failure is an error.
                async let a = client.railVehicles()
                async let b = client.trainPositions()
                var rt: GTFSRealtime?, positions: [DTO.TrainPosition] = [], failure: Error?
                do { rt = try await a } catch { failure = error }
                do { positions = try await b } catch { if failure != nil || rt == nil { throw error } }
                let trains = Mapping.trains(realtime: rt, positions: positions, network: network, locator: locator, now: Date())
                // Nothing placeable from a partial answer is a failure, not an empty railway.
                if trains.isEmpty, let failure { throw failure }
                update = { s in
                    // One of the two feeds can fail alone; a train still on the same line keeps the destination it last reported.
                    let old = Dictionary(s.vehicles.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                    let merged = trains.map { t -> Vehicle in
                        guard t.destination == nil, let o = old[t.id], o.line == t.line, t.reportedAt.timeIntervalSince(o.reportedAt) < 180 else { return t }
                        var t = t
                        t.destination = o.destination; t.cars = t.cars ?? o.cars; t.bearing = t.bearing ?? o.bearing
                        return t
                    }
                    s.vehicles = merged + s.vehicles.filter { $0.kind == .bus }
                }
            case .buses:
                let buses: [Vehicle]
                do { buses = Mapping.buses(try await client.busPositions(), now: Date()) }
                catch let e as WMATAError where e != .invalidKey && e != .rateLimited && e != .offline { buses = Mapping.buses(try await client.busVehicles(), now: Date()) }
                update = { s in s.vehicles = s.vehicles.filter { $0.kind == .rail } + buses }
            case .alerts:
                async let r = client.railIncidents()
                async let b = client.busIncidents()
                let list = Mapping.alerts(try await r) + Mapping.alerts(try await b)
                update = { s in s.alerts = list }
            case .outages:
                let list = Mapping.outages(try await client.outages())
                update = { s in s.outages = list }
            }
            guard !Task.isCancelled, !settings.demo else { return }
            update(&snapshot)
            snapshot.succeed(f, at: Date())
        } catch is CancellationError {
            due[f] = nil
        } catch {
            guard !settings.demo else { return }
            snapshot.fail(f, error.localizedDescription)
            due[f] = Date().addingTimeInterval(min(interval(f), 35))
            if error as? WMATAError == .invalidKey { keyState = .invalid; loop?.cancel() }
        }
    }

    private func apply(_ s: TransitSnapshot) {
        var s = s
        s.walks = walks
        updateWalks()
        let alertsChanged = Set(s.alerts.map(\.id)) != lastAlertIDs
        lastAlertIDs = Set(s.alerts.map(\.id))
        snapshot = s
        motion.update(s.currentVehicles(now: Date()).filter { $0.kind == .rail ? settings.wallpaper.showTrains : settings.wallpaper.showBuses }, now: Date())
        reminders.update(settings: settings, options: commuteOptions(at: Date()), leg: currentLeg)
        // Widgets have a system refresh budget: the timeline carries its own minute-by-minute entries.
        let gap: TimeInterval = alertsChanged ? 300 : 900
        if Date().timeIntervalSince(lastWidgetReload) > gap { reloadWidgets() } else if Date().timeIntervalSince(lastSave) > 60 { persistSnapshot() }
    }
    private var lastAlertIDs: Set<String> = []
    private var lastSave = Date.distantPast
    private func persistSnapshot() { try? store.save(snapshot, as: "snapshot"); lastSave = Date() }
    func reloadWidgets() {
        persistSnapshot()
        lastWidgetReload = Date()
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: Map data (GTFS)

    func refreshMapData(force: Bool = false) {
        guard !settings.demo, keyState == .present, gtfsTask == nil else { return }
        mapDue = Date().addingTimeInterval(86_400)
        gtfsTask = Task { [weak self] in
            // Arrivals go first; the map download can wait a moment.
            if !force { try? await Task.sleep(nanoseconds: 4_000_000_000) }
            await self?.loadMapData(force: force)
            self?.gtfsTask = nil
        }
    }

    private func loadMapData(force: Bool) async {
        let d = UserDefaults.standard
        let routes = store.load(StandardRoutesResponse.self, "standard-routes"), circuits = store.load(TrackCircuitsResponse.self, "track-circuits")
        if let routes { locator = CircuitLocator(network: network, routes: routes, circuits: circuits) }
        let hasRail = store.load(TransitNetwork.self, "network") != nil, hasBus = store.load(BusNetwork.self, "bus")?.stops.isEmpty == false
        let fresh = Date().timeIntervalSince1970 - d.double(forKey: "gtfs.checked") < 86_400
        if fresh, !force, hasRail, hasBus, routes != nil { mapDataStatus = describeMap(); return }
        mapDataStatus = "Checking for map updates"
        let today = Int(Date().formatted(.iso8601.year().month().day().dateSeparator(.omitted))) ?? 0
        do {
            if let zip = try await client.gtfs("rail-gtfs-static.zip", etag: hasRail && !force ? d.string(forKey: "gtfs.rail") : nil) {
                let n = try await Task.detached(priority: .utility) { try GTFSStatic.railNetwork(ZipArchive(zip.data)) }.value
                // WMATA publishes ahead of the start date; keep the current map until the new one takes effect.
                if !hasRail || (Int(n.feedStart) ?? 0) <= today {
                    try store.save(n, as: "network"); network = n; d.set(zip.etag, forKey: "gtfs.rail")
                }
            }
            let r = try await client.standardRoutes(), c = try await client.trackCircuits()
            try store.save(r, as: "standard-routes"); try store.save(c, as: "track-circuits")
            locator = CircuitLocator(network: network, routes: r, circuits: c)
            if let zip = try await client.gtfs("bus-gtfs-static.zip", etag: hasBus && !force ? d.string(forKey: "gtfs.bus") : nil) {
                let stops = try await client.busStops()
                let map = Dictionary(stops.compactMap { s in s.StopID.map { ($0, s.Routes ?? []) } }, uniquingKeysWith: { a, _ in a })
                let b = try await Task.detached(priority: .utility) { try GTFSStatic.busNetwork(ZipArchive(zip.data), stopRoutes: map) }.value
                if !hasBus || (Int(b.feedStart) ?? 0) <= today {
                    try store.save(b, as: "bus"); bus = b; d.set(zip.etag, forKey: "gtfs.bus")
                }
            }
            d.set(Date().timeIntervalSince1970, forKey: "gtfs.checked")
            mapDataStatus = describeMap()
        } catch is CancellationError {
        } catch {
            mapDue = Date().addingTimeInterval(120)
            mapDataStatus = "Map update failed: \(error.localizedDescription) Using the \(hasRail ? "saved" : "bundled") map."
        }
    }
    private func describeMap() -> String { "GTFS \(network.feedStart) to \(network.feedEnd), \(bus.routes.count) bus routes, \(bus.stops.count) stops" }

    // MARK: Derived

    var tracked: [StopRef] {
        var seen: Set<String> = []
        return (settings.favorites + settings.places.map(\.stop)).filter { seen.insert($0.id).inserted }
    }
    var primaryBoard: StopBoard? { snapshot.boards[settings.primary.id] }

    var currentLeg: CommuteLeg { CommuteLeg.current(at: Date(), settings: settings.commute) }
    var origin: SavedPlace? {
        if let id = settings.commute.originID { return settings.places.first { $0.id == id } }
        return settings.places.first { $0.role == (currentLeg == .outbound ? .home : .work) } ?? settings.places.first
    }
    var destination: SavedPlace? {
        if let id = settings.commute.destinationID { return settings.places.first { $0.id == id } }
        let from = origin
        return settings.places.first { $0.role == (from?.role == .home ? .work : .home) && $0.id != from?.id }
    }
    func commuteOptions(at now: Date) -> [CommuteOption] {
        guard settings.commute.enabled, let o = origin, let board = snapshot.boards[o.stop.id] else { return [] }
        return CommutePlanner.options(board: board, walkMinutes: o.walkMinutes, bufferMinutes: settings.commute.bufferMinutes,
                                      lines: settings.commute.lines, destination: destination?.stop, network: network, now: now)
    }
    var here: Coordinate? { settings.useLocation ? location.coordinate ?? settings.manualLocation : settings.manualLocation }

    func toggleFavorite(_ s: StopRef) {
        if let i = settings.favorites.firstIndex(where: { $0.id == s.id }) {
            if settings.favorites.count > 1 { settings.favorites.remove(at: i) }
        } else { settings.favorites.append(s) }
    }
    func isFavorite(_ s: StopRef) -> Bool { settings.favorites.contains { $0.id == s.id } }

    private func settingsChanged(from old: AppSettings) {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            self?.flushSettings()
        }
        if old.demo != settings.demo { restart() }
        else if old.favorites != settings.favorites || old.places != settings.places || old.refresh != settings.refresh { refreshNow() }
        if old.onboarded != settings.onboarded { firstRunSetup() }
        if old.manualLocation != settings.manualLocation || old.favorites != settings.favorites || old.places != settings.places || old.useLocation != settings.useLocation {
            DispatchQueue.main.async { self.updateWalks() }
        }
        if old.wallpaper != settings.wallpaper { apply(snapshot) }
        if old.useLocation != settings.useLocation { settings.useLocation ? location.start() : location.stop() }
    }
    func flushSettings() {
        do { try store.save(settings, as: "settings"); reloadWidgets() } catch { settingsError = "Couldn't save settings: \(error.localizedDescription)" }
    }
}

/// Lets the networking code read the key off the main actor.
final class KeyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?
    var value: String? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
