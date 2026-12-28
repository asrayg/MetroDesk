import Foundation

/// How far a train is from a station, measured along its track.
public struct TrainDistance: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        /// `stops` counts the station itself, so 1 means it is the next stop.
        case approaching(meters: Double, stops: Int)
        case atStation
        case passed
        case notServed
        /// The train's destination or place on the track isn't known, so nothing is claimed.
        case unknown
    }
    public var status: Status
    /// WMATA's own predicted arrival. Never computed from distance.
    public var arrival: Date?
    public init(status: Status, arrival: Date? = nil) { self.status = status; self.arrival = arrival }

    public static func miles(_ meters: Double) -> String {
        let mi = meters / 1609.34
        return mi < 0.1 ? "less than 0.1 mi" : String(format: "%.1f mi", mi)
    }
}

extension TransitNetwork {
    public func distance(of train: Vehicle, to station: Station, updates: [GTFSRealtime.TripUpdate] = [], now: Date) -> TrainDistance {
        guard train.kind == .rail, let line = RailLine(rawValue: train.line) else { return TrainDistance(status: .unknown) }
        guard station.lines.contains(line) else { return TrainDistance(status: .notServed) }
        // Platform ids look like PF_C05_1.
        func at(_ stopID: String) -> Station? { stopID.split(separator: "_").lazy.compactMap { self.station(code: String($0)) }.first }
        let trip = updates.first { "rail-\($0.vehicleID)" == train.id }
        let arrival = trip?.stops.first { at($0.stopID)?.id == station.id }.flatMap { $0.arrival ?? $0.departure }.flatMap { $0 >= now ? $0 : nil }
        // Without a reported destination, the trip's own last stop says where the train is going.
        guard let end = train.destination.flatMap({ name in stations.first { $0.name == name && $0.lines.contains(line) } }) ?? trip?.stops.last.flatMap({ at($0.stopID) }) else {
            return TrainDistance(status: .unknown, arrival: arrival)
        }
        var ended = false
        for p in patterns where p.line == line {
            guard let e = p.stationIDs.firstIndex(of: end.id), let here = p.path.project(train.coordinate), here.offset < 400 else { continue }
            guard let i = p.stationIDs.firstIndex(of: station.id) else { continue }
            let dir = p.stationDistances[e] >= here.along ? 1.0 : -1.0
            let gap = (p.stationDistances[i] - here.along) * dir
            if abs(gap) < 120 { return TrainDistance(status: .atStation) }
            let last = (p.stationDistances[e] - here.along) * dir
            if gap < 0 || gap > last + 1 { ended = true; continue }
            let stops = p.stationDistances.filter { let d = ($0 - here.along) * dir; return d > 120 && d <= gap + 1 }.count
            return TrainDistance(status: .approaching(meters: gap, stops: stops), arrival: arrival)
        }
        return TrainDistance(status: ended ? .passed : .unknown, arrival: ended ? nil : arrival)
    }
}
