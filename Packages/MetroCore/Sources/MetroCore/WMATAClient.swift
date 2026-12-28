import Foundation
import os

let netLog = Logger(subsystem: "com.asray.metrodesk", category: "network")

public enum WMATAError: LocalizedError, Equatable {
    case missingKey, invalidKey, rateLimited, dailyBudget, http(Int), offline, insecure, badData
    public var errorDescription: String? {
        switch self {
        case .missingKey: "Add your WMATA API key in Settings."
        case .invalidKey: "WMATA rejected this API key."
        case .rateLimited: "WMATA rate limit reached. Retrying shortly."
        case .dailyBudget: "Daily request budget reached. Updates resume tomorrow."
        case .http(let c): "WMATA returned an error (HTTP \(c))."
        case .offline: "Can't reach WMATA. Showing saved data."
        case .insecure: "Couldn't verify WMATA's security certificate, so nothing was sent."
        case .badData: "WMATA sent data MetroDesk couldn't read."
        }
    }
}

/// Client-side throttle. Stays well below the commonly documented default tier of 10 calls/s and 50,000 calls/day.
public actor RequestBudget {
    public let perSecond: Double, perDay: Int
    private var nextSlot = Date.distantPast
    private var blockedUntil = Date.distantPast
    private var day = "", used = 0
    private let defaults: UserDefaults?

    public init(perSecond: Double = 3, perDay: Int = 40_000, persistent: Bool = true) {
        self.perSecond = perSecond; self.perDay = perDay
        defaults = persistent ? .standard : nil
        day = defaults?.string(forKey: "budget.day") ?? ""
        used = defaults?.integer(forKey: "budget.used") ?? 0
    }

    /// Reserves a slot and returns how long to wait before sending.
    public func reserve(now: Date = Date()) throws -> TimeInterval {
        let today = WMATADate.dayString(now)
        if today != day { day = today; used = 0 }
        guard now >= blockedUntil else { throw WMATAError.rateLimited }
        guard used < perDay else { throw WMATAError.dailyBudget }
        used += 1
        if used % 20 == 0 || used == 1 { defaults?.set(day, forKey: "budget.day"); defaults?.set(used, forKey: "budget.used") }
        let slot = max(now, nextSlot)
        nextSlot = slot.addingTimeInterval(1 / perSecond)
        return slot.timeIntervalSince(now)
    }
    public func backOff(seconds: TimeInterval, now: Date = Date()) { blockedUntil = now.addingTimeInterval(min(max(seconds, 5), 3600)) }
    public var usedToday: Int { used }
}

public enum WMATADate {
    static let eastern = TimeZone(identifier: "America/New_York")!
    private static func formatter(_ f: String) -> DateFormatter {
        let d = DateFormatter()
        d.locale = Locale(identifier: "en_US_POSIX"); d.timeZone = eastern; d.dateFormat = f
        return d
    }
    private static let stamp = formatter("yyyy-MM-dd'T'HH:mm:ss")
    private static let day = formatter("yyyy-MM-dd")
    /// WMATA JSON timestamps are Eastern time with no zone suffix.
    public static func parse(_ s: String?) -> Date? { s.flatMap { stamp.date(from: String($0.prefix(19))) } }
    static func dayString(_ d: Date) -> String { day.string(from: d) }
}

public final class WMATAClient: Sendable {
    public static let base = URL(string: "https://api.wmata.com/")!
    private let key: @Sendable () -> String?
    /// When set, requests go to MetroDesk's relay, which holds the key. No key is sent from the Mac.
    private let server: URL?
    private let session: URLSession
    public let budget: RequestBudget

    public init(session: URLSession? = nil, budget: RequestBudget = RequestBudget(), server: URL? = nil, key: @escaping @Sendable () -> String?) {
        if let session { self.session = session } else {
            let c = URLSessionConfiguration.ephemeral
            c.timeoutIntervalForRequest = 20
            c.timeoutIntervalForResource = 300
            c.httpAdditionalHeaders = ["User-Agent": "MetroDesk/1.0 (macOS)"]
            self.session = URLSession(configuration: c, delegate: WMATATrust(), delegateQueue: nil)
        }
        self.budget = budget; self.key = key; self.server = server
    }

    func request(_ path: String, _ query: [String: String] = [:], key: String) -> URLRequest {
        var c = URLComponents(url: (server ?? Self.base).appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var r = URLRequest(url: c.url!)
        if server == nil { r.setValue(key, forHTTPHeaderField: "api_key") } // header, never the URL, so it stays out of logs
        return r
    }

    /// Logs path and error code only; never headers.
    private static func note(_ e: Error, _ r: URLRequest) -> Bool {
        netLog.error("\(r.url?.path ?? "", privacy: .public) failed: \((e as NSError).domain, privacy: .public) \((e as NSError).code) cancelled=\(Task.isCancelled)")
        return false
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let wait = try await budget.reserve()
        if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch let e where Self.note(e, request) { throw e }
        catch is CancellationError { throw CancellationError() }
        catch let e as URLError where e.code == .cancelled {
            // A rejected certificate also surfaces as .cancelled; a cancelled task is the normal case.
            throw Task.isCancelled ? CancellationError() : WMATAError.insecure
        }
        catch let e as URLError where [.serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .secureConnectionFailed].contains(e.code) { throw WMATAError.insecure }
        catch { throw WMATAError.offline }
        guard let http = response as? HTTPURLResponse else { throw WMATAError.offline }
        switch http.statusCode {
        case 200, 304: return (data, http)
        case 401: throw WMATAError.invalidKey
        case 403, 429:
            await budget.backOff(seconds: http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 30)
            throw WMATAError.rateLimited
        default: throw WMATAError.http(http.statusCode)
        }
    }

    private func credential() throws -> String {
        if server != nil { return "" }
        guard let k = key(), !k.isEmpty else { throw WMATAError.missingKey }
        return k
    }
    public func data(_ path: String, _ query: [String: String] = [:]) async throws -> Data {
        let k = try credential()
        return try await send(request(path, query, key: k)).0
    }
    func json<T: Decodable>(_ type: T.Type, _ path: String, _ query: [String: String] = [:]) async throws -> T {
        let d = try await data(path, query)
        do { return try JSONDecoder().decode(T.self, from: d) } catch { throw WMATAError.badData }
    }
    private func realtime(_ path: String) async throws -> GTFSRealtime {
        let d = try await data(path)
        do { return try GTFSRealtime(d) } catch { throw WMATAError.badData }
    }

    // MARK: Endpoints

    public func validate(key: String) async throws { _ = try await send(request("Misc/Validate", key: key)) }

    public func railPredictions() async throws -> [DTO.Train] {
        try await json(DTO.Trains.self, "StationPrediction.svc/json/GetPrediction/All").Trains
    }
    public func busPredictions(stopID: String) async throws -> [DTO.BusPrediction] {
        try await json(DTO.BusPredictions.self, "NextBusService.svc/json/jPredictions", ["StopID": stopID]).Predictions
    }
    public func trainPositions() async throws -> [DTO.TrainPosition] {
        try await json(DTO.TrainPositions.self, "TrainPositions/TrainPositions", ["contentType": "json"]).TrainPositions
    }
    public func railVehicles() async throws -> GTFSRealtime { try await realtime("gtfs/rail-gtfsrt-vehiclepositions.pb") }
    public func railTripUpdates() async throws -> GTFSRealtime { try await realtime("gtfs/rail-gtfsrt-tripupdates.pb") }
    public func busVehicles() async throws -> GTFSRealtime { try await realtime("gtfs/bus-gtfsrt-vehiclepositions.pb") }
    public func busAlerts() async throws -> GTFSRealtime { try await realtime("gtfs/bus-gtfsrt-alerts.pb") }
    public func busPositions() async throws -> [DTO.BusPosition] {
        try await json(DTO.BusPositions.self, "Bus.svc/json/jBusPositions").BusPositions
    }
    public func busStops() async throws -> [DTO.Stop] { try await json(DTO.Stops.self, "Bus.svc/json/jStops").Stops }
    public func railIncidents() async throws -> [DTO.RailIncident] {
        try await json(DTO.RailIncidents.self, "Incidents.svc/json/Incidents").Incidents
    }
    public func busIncidents() async throws -> [DTO.BusIncident] {
        try await json(DTO.BusIncidents.self, "Incidents.svc/json/BusIncidents").BusIncidents
    }
    public func outages() async throws -> [DTO.Outage] {
        try await json(DTO.Outages.self, "Incidents.svc/json/ElevatorIncidents").ElevatorIncidents
    }
    public func standardRoutes() async throws -> StandardRoutesResponse {
        try await json(StandardRoutesResponse.self, "TrainPositions/StandardRoutes", ["contentType": "json"])
    }
    public func trackCircuits() async throws -> TrackCircuitsResponse {
        try await json(TrackCircuitsResponse.self, "TrainPositions/TrackCircuits", ["contentType": "json"])
    }

    /// Conditional GTFS download; nil means the cached copy (by ETag) is still current.
    public func gtfs(_ name: String, etag: String?) async throws -> (data: Data, etag: String?)? {
        let k = try credential()
        var r = request("gtfs/\(name)", key: k)
        r.timeoutInterval = 120
        if let etag { r.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let (d, http) = try await send(r)
        let tag = http.value(forHTTPHeaderField: "ETag")
        if http.statusCode == 304 || (etag != nil && tag == etag) { return nil }
        return (d, tag)
    }
}

/// JSON shapes as documented on developer.wmata.com; fields WMATA marks nullable are optional.
public enum DTO {
    public struct Trains: Codable { public var Trains: [Train] }
    public struct Train: Codable, Sendable {
        public var Car: String?, Destination: String?, DestinationCode: String?, DestinationName: String?
        public var Group: String?, Line: String?, LocationCode: String?, LocationName: String?, Min: String?
    }
    public struct BusPredictions: Codable { public var StopName: String?; public var Predictions: [BusPrediction] }
    public struct BusPrediction: Codable, Sendable {
        public var RouteID: String?, DirectionText: String?, DirectionNum: String?, VehicleID: String?, TripID: String?
        public var Minutes: Int?
    }
    public struct TrainPositions: Codable { public var TrainPositions: [TrainPosition] }
    public struct TrainPosition: Codable, Sendable {
        public var TrainId: String, CircuitId: Int
        public var TrainNumber: String?, CarCount: Int?, DirectionNum: Int?, DestinationStationCode: String?
        public var LineCode: String?, SecondsAtLocation: Int?, ServiceType: String?
    }
    public struct BusPositions: Codable { public var BusPositions: [BusPosition] }
    public struct BusPosition: Codable, Sendable {
        public var VehicleID: String, Lat: Double, Lon: Double
        public var DateTime: String?, RouteID: String?, TripHeadsign: String?, Deviation: Double?
    }
    public struct Stops: Codable { public var Stops: [Stop] }
    public struct Stop: Codable, Sendable { public var StopID: String?, Name: String?, Lat: Double?, Lon: Double?, Routes: [String]? }
    public struct RailIncidents: Codable { public var Incidents: [RailIncident] }
    public struct RailIncident: Codable, Sendable {
        public var IncidentID: String, Description: String?, IncidentType: String?, LinesAffected: String?, DateUpdated: String?
    }
    public struct BusIncidents: Codable { public var BusIncidents: [BusIncident] }
    public struct BusIncident: Codable, Sendable {
        public var IncidentID: String, Description: String?, IncidentType: String?, RoutesAffected: [String]?, DateUpdated: String?
    }
    public struct Outages: Codable { public var ElevatorIncidents: [Outage] }
    public struct Outage: Codable, Sendable {
        public var UnitName: String, UnitType: String?, StationCode: String?, StationName: String?
        public var LocationDescription: String?, SymptomDescription: String?, DateUpdated: String?, EstimatedReturnToService: String?
    }
}
