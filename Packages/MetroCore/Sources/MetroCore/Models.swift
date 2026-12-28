import Foundation

public enum RailLine: String, Codable, CaseIterable, Sendable, Hashable {
    case red = "RD", orange = "OR", silver = "SV", blue = "BL", yellow = "YL", green = "GR"

    public var name: String {
        switch self {
        case .red: "Red"; case .orange: "Orange"; case .silver: "Silver"
        case .blue: "Blue"; case .yellow: "Yellow"; case .green: "Green"
        }
    }
    public var hex: UInt32 {
        switch self {
        case .red: 0xE0314B; case .orange: 0xF5921E; case .silver: 0xA9B4B8
        case .blue: 0x1E9BE6; case .yellow: 0xFFD21F; case .green: 0x18B85A
        }
    }
    /// GTFS route_id values are the upper-case colour names.
    public init?(gtfsRouteID: String) {
        guard let match = Self.allCases.first(where: { $0.name.uppercased() == gtfsRouteID.uppercased() }) else { return nil }
        self = match
    }
}

public enum TransitKind: String, Codable, Sendable, Hashable { case rail, bus }

public struct StopRef: Codable, Hashable, Sendable, Identifiable {
    public var kind: TransitKind
    /// GTFS station id without the STN_ prefix ("C05", "A01_C01"), or a bus stop id.
    public var stopID: String
    public var name: String
    public var coordinate: Coordinate?
    public var id: String { "\(kind.rawValue):\(stopID)" }
    public init(kind: TransitKind, stopID: String, name: String, coordinate: Coordinate? = nil) {
        self.kind = kind; self.stopID = stopID; self.name = name; self.coordinate = coordinate
    }
    public static let rosslyn = StopRef(kind: .rail, stopID: "C05", name: "Rosslyn", coordinate: .init(lat: 38.89603, lon: -77.07084))
}

public struct Departure: Codable, Hashable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable { case predicted, arriving, boarding }
    public var id: String
    public var kind: TransitKind
    public var line: String
    public var destination: String
    public var destinationCode: String?
    public var arrival: Date
    public var status: Status
    public var cars: Int?
    /// Rail: platform group ("1"/"2"). Bus: direction number when WMATA supplies one.
    public var direction: String?

    public init(id: String, kind: TransitKind, line: String, destination: String, destinationCode: String? = nil,
                arrival: Date, status: Status = .predicted, cars: Int? = nil, direction: String? = nil) {
        self.id = id; self.kind = kind; self.line = line; self.destination = destination
        self.destinationCode = destinationCode; self.arrival = arrival; self.status = status
        self.cars = cars; self.direction = direction
    }

    public var railLine: RailLine? { kind == .rail ? RailLine(rawValue: line) : nil }

    public func minutes(at now: Date) -> Int { max(0, Int((arrival.timeIntervalSince(now) / 60).rounded(.down))) }

    public func label(at now: Date) -> String {
        let m = Int((arrival.timeIntervalSince(now) / 60).rounded())
        if status == .boarding, arrival.timeIntervalSince(now) > -45 { return "BRD" }
        if status == .arriving || m <= 0 { return "ARR" }
        return "\(m)"
    }

    /// Departed predictions are hidden rather than left on the board.
    public func isCurrent(at now: Date) -> Bool { arrival.timeIntervalSince(now) > -45 }
}

public struct StopBoard: Codable, Hashable, Sendable {
    public var stop: StopRef
    public var departures: [Departure]
    public var fetchedAt: Date
    public init(stop: StopRef, departures: [Departure], fetchedAt: Date) {
        self.stop = stop; self.departures = departures.sorted { $0.arrival < $1.arrival }; self.fetchedAt = fetchedAt
    }
    public func upcoming(at now: Date) -> [Departure] { departures.filter { $0.isCurrent(at: now) } }

    /// Groups by platform (rail) or destination (bus), soonest group first.
    public func byDirection(at now: Date) -> [(key: String, departures: [Departure])] {
        Dictionary(grouping: upcoming(at: now)) { $0.kind == .rail ? ($0.direction ?? "") : $0.destination }
            .map { (key: $0.key, departures: $0.value) }
            .sorted { stop.kind == .rail ? $0.key < $1.key : $0.departures[0].arrival < $1.departures[0].arrival }
    }
}

public struct Vehicle: Codable, Hashable, Sendable, Identifiable {
    public enum Source: String, Codable, Sendable { case reported, circuitEstimate, simulated }
    public var id: String
    public var kind: TransitKind
    public var line: String
    public var coordinate: Coordinate
    public var destination: String?
    public var cars: Int?
    public var reportedAt: Date
    public var source: Source
    /// Degrees clockwise from north, along the track toward the destination.
    public var bearing: Double?
    public init(id: String, kind: TransitKind, line: String, coordinate: Coordinate, destination: String? = nil,
                cars: Int? = nil, reportedAt: Date, source: Source, bearing: Double? = nil) {
        self.bearing = bearing
        self.id = id; self.kind = kind; self.line = line; self.coordinate = coordinate
        self.destination = destination; self.cars = cars; self.reportedAt = reportedAt; self.source = source
    }
}

public struct ServiceAlert: Codable, Hashable, Sendable, Identifiable {
    public enum Category: String, Codable, Sendable { case rail, bus, elevator, escalator }
    public var id: String
    public var category: Category
    public var title: String
    public var detail: String
    /// Line codes, bus route ids, or station codes for outages.
    public var affected: [String]
    public var updatedAt: Date?
    public init(id: String, category: Category, title: String, detail: String, affected: [String], updatedAt: Date?) {
        self.id = id; self.category = category; self.title = title; self.detail = detail
        self.affected = affected; self.updatedAt = updatedAt
    }
}

public enum Feed: String, Codable, CaseIterable, Sendable {
    case railPredictions, busPredictions, trains, buses, alerts, outages
    /// Age after which data is flagged. Based on WMATA's documented refresh cadence plus polling slack.
    public var staleAfter: TimeInterval {
        switch self {
        case .railPredictions, .busPredictions, .trains, .buses: 150
        case .alerts: 600
        case .outages: 1800
        }
    }
    public var title: String {
        switch self {
        case .railPredictions: "Train arrivals"; case .busPredictions: "Bus arrivals"
        case .trains: "Train positions"; case .buses: "Bus positions"
        case .alerts: "Service alerts"; case .outages: "Elevators & escalators"
        }
    }
}

public struct FeedStatus: Codable, Hashable, Sendable {
    public var lastSuccess: Date?
    public var error: String?
    public init(lastSuccess: Date? = nil, error: String? = nil) { self.lastSuccess = lastSuccess; self.error = error }
}

public enum Freshness: Equatable, Sendable {
    case never, fresh(TimeInterval), stale(TimeInterval)
    public static func of(_ date: Date?, now: Date, staleAfter: TimeInterval) -> Freshness {
        guard let date else { return .never }
        let age = max(0, now.timeIntervalSince(date))
        return age > staleAfter ? .stale(age) : .fresh(age)
    }
    public var isStale: Bool { if case .fresh = self { false } else { true } }
    public var text: String {
        switch self {
        case .never: "No data"
        case .fresh(let a): a < 60 ? "Updated now" : "Updated \(Self.short(a)) ago"
        case .stale(let a): "Stale, \(Self.short(a)) old"
        }
    }
    static func short(_ s: TimeInterval) -> String {
        s < 60 ? "\(Int(s))s" : s < 3600 ? "\(Int(s / 60)) min" : s < 86400 ? "\(Int(s / 3600)) hr" : "\(Int(s / 86400)) d"
    }
}

/// Everything the wallpaper, menu bar and widgets show. Persisted as the offline cache.
public struct TransitSnapshot: Codable, Sendable, Equatable {
    public var isDemo: Bool
    public var boards: [String: StopBoard]
    public var vehicles: [Vehicle]
    public var alerts: [ServiceAlert]
    public var outages: [ServiceAlert]
    public var feeds: [String: FeedStatus]
    /// Walking times from the user's location, nearest first. nil until a location is known.
    public var walks: [Walk]?

    public init(isDemo: Bool = false, boards: [String: StopBoard] = [:], vehicles: [Vehicle] = [],
                alerts: [ServiceAlert] = [], outages: [ServiceAlert] = [], feeds: [String: FeedStatus] = [:]) {
        self.isDemo = isDemo; self.boards = boards; self.vehicles = vehicles
        self.alerts = alerts; self.outages = outages; self.feeds = feeds
    }
    public func status(_ f: Feed) -> FeedStatus { feeds[f.rawValue] ?? FeedStatus() }
    public mutating func succeed(_ f: Feed, at d: Date) { feeds[f.rawValue] = FeedStatus(lastSuccess: d) }
    public mutating func fail(_ f: Feed, _ message: String) { feeds[f.rawValue, default: FeedStatus()].error = message }
    public func freshness(_ f: Feed, now: Date) -> Freshness {
        .of(status(f).lastSuccess, now: now, staleAfter: f.staleAfter)
    }
    public func boardFreshness(_ stop: StopRef, now: Date) -> Freshness {
        .of(boards[stop.id]?.fetchedAt, now: now, staleAfter: Feed.railPredictions.staleAfter)
    }

    /// Vehicles too old to show as current. A stale position is never presented as live.
    public func currentVehicles(now: Date, maxAge: TimeInterval = 300) -> [Vehicle] {
        vehicles.filter { now.timeIntervalSince($0.reportedAt) <= maxAge }
    }

    /// Alerts touching any of the given lines/routes first, then the rest.
    public func alerts(relevantTo tokens: Set<String>) -> [ServiceAlert] {
        alerts.filter { !tokens.isDisjoint(with: $0.affected) }
    }
}
