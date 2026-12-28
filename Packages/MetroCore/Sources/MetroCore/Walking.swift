import Foundation

/// How long it takes to reach a stop on foot from where the user is now.
public struct Walk: Codable, Hashable, Sendable, Identifiable {
    public var stop: StopRef
    public var meters: Double
    public var minutes: Int
    /// False once Apple Maps walking directions replaced the straight-line estimate.
    public var isEstimate: Bool
    public var id: String { stop.id }
    public init(stop: StopRef, meters: Double, minutes: Int, isEstimate: Bool) {
        self.stop = stop; self.meters = meters; self.minutes = minutes; self.isEstimate = isEstimate
    }
    public var isWalkable: Bool { minutes <= 60 }
    public var label: String {
        isWalkable ? "\(isEstimate ? "~" : "")\(minutes) min walk" : String(format: "%.1f mi away", meters / 1609.34)
    }
    public var shortLabel: String { isWalkable ? "\(minutes) min" : String(format: "%.1f mi", meters / 1609.34) }

    /// Favorites plus the closest stations, nearest first, with straight-line estimates to start from.
    public static func candidates(from here: Coordinate, favorites: [StopRef], network: TransitNetwork, nearby: Int = 3) -> [Walk] {
        var seen: Set<String> = []
        return (favorites + network.nearestStations(to: here, limit: nearby).map(\.station.ref)).compactMap { s in
            guard seen.insert(s.id).inserted, let c = s.coordinate ?? network.station(code: s.stopID)?.coordinate else { return nil }
            let m = here.distance(to: c)
            return Walk(stop: s, meters: m, minutes: CommutePlanner.walkEstimate(meters: m), isEstimate: true)
        }.sorted { $0.meters < $1.meters }
    }
}

extension TransitSnapshot {
    public func walk(to stop: StopRef) -> Walk? { walks?.first { $0.stop.id == stop.id } }
    public var nearestStation: StopRef? { walks?.filter { $0.stop.kind == .rail }.min { $0.minutes < $1.minutes }?.stop }
}

extension TransitNetwork {
    /// Compass bearing of a train on `line` bound for `destination`, following the track. nil when it can't be known.
    public func heading(line: RailLine, at c: Coordinate, destination: String?) -> Double? {
        guard let destination else { return nil }
        for p in patterns where p.line == line {
            guard let i = p.stationIDs.firstIndex(of: destination), let here = p.path.project(c), here.offset < 400 else { continue }
            let end = p.stationDistances[i]
            guard abs(end - here.along) > 60 else { continue }
            let step = end > here.along ? 200.0 : -200.0
            guard let a = p.path.point(at: here.along), let b = p.path.point(at: here.along + step), a != b else { continue }
            let deg = atan2((b.lon - a.lon) * cos(a.lat * .pi / 180), b.lat - a.lat) * 180 / .pi
            return deg < 0 ? deg + 360 : deg
        }
        return nil
    }
}
