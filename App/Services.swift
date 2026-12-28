import AppKit
import CoreLocation
import MetroCore
import ServiceManagement
import UserNotifications

@MainActor
final class LocationService: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var coordinate: Coordinate?
    @Published private(set) var message: String?
    private let manager = CLLocationManager()
    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.distanceFilter = 150
    }
    func start() {
        message = "Finding your location"
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        manager.startUpdatingLocation()
    }
    func stop() { manager.stopUpdatingLocation(); coordinate = nil; message = nil }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations l: [CLLocation]) {
        guard let c = l.last?.coordinate else { return }
        Task { @MainActor in self.coordinate = Coordinate(lat: c.latitude, lon: c.longitude); self.message = nil }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        let denied = (error as? CLError)?.code == .denied
        Task { @MainActor in
            self.message = denied ? "Location is off for MetroDesk. Allow it in System Settings, or set a location by hand." : "Location isn't available right now."
        }
    }
    static func geocode(_ address: String) async throws -> (Coordinate, String)? {
        let region = CLCircularRegion(center: .init(latitude: 38.9, longitude: -77.03), radius: 60_000, identifier: "dc")
        guard let p = try await CLGeocoder().geocodeAddressString(address, in: region).first, let c = p.location?.coordinate else { return nil }
        return (Coordinate(lat: c.latitude, lon: c.longitude), p.name ?? address)
    }
}

@MainActor
final class ReminderService {
    private var available: Bool { Bundle.main.bundleIdentifier != nil }
    private var done: [CommuteLeg: String] = [:]

    func authorize() async -> Bool {
        guard available else { return false }
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    /// One automatic reminder per leg per day, moved as predictions change until it fires.
    func update(settings: AppSettings, options: [CommuteOption], leg: CommuteLeg) {
        guard settings.commute.notify, available, !settings.demo else { return }
        let now = Date(), day = now.formatted(.iso8601.year().month().day())
        guard done[leg] != day, let target = CommutePlanner.reminder(options, leg: leg, settings: settings.commute, now: now) else { return }
        if target.leaveAt.timeIntervalSince(now) < 15 { done[leg] = day }
        schedule(target, id: "commute-\(leg.rawValue)")
    }

    func schedule(_ o: CommuteOption, id: String = "commute-manual") {
        let c = UNMutableNotificationContent()
        let d = o.departure
        c.title = "Time to leave"
        c.body = "\(d.railLine.map { $0.name + " Line" } ?? "Bus \(d.line)") to \(d.destination) arrives at \(d.arrival.formatted(date: .omitted, time: .shortened))."
        c.sound = .default
        let t = UNTimeIntervalNotificationTrigger(timeInterval: max(1, o.leaveAt.timeIntervalSinceNow), repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: t))
    }
}

enum LaunchAtLogin {
    static var enabled: Bool { SMAppService.mainApp.status == .enabled }
    static var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }
    static func set(_ on: Bool) throws { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
}
