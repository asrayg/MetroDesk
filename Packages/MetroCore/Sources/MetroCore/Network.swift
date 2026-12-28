import Foundation

public struct Station: Codable, Hashable, Sendable, Identifiable {
    /// GTFS parent station without STN_; transfer stations join codes with "_" ("A01_C01").
    public var id: String
    public var name: String
    public var coordinate: Coordinate
    public var lines: [RailLine]
    public var codes: [String] { id.split(separator: "_").map(String.init) }
    public var ref: StopRef { StopRef(kind: .rail, stopID: id, name: name, coordinate: coordinate) }
    public init(id: String, name: String, coordinate: Coordinate, lines: [RailLine]) {
        self.id = id; self.name = name; self.coordinate = coordinate; self.lines = lines
    }
}

/// One service pattern of a line: ordered stations and the path between them.
public struct LinePattern: Codable, Hashable, Sendable {
    public var line: RailLine
    public var headsign: String
    public var stationIDs: [String]
    public var stationDistances: [Double]
    public var path: Polyline
    public init(line: RailLine, headsign: String, stationIDs: [String], stationDistances: [Double], path: Polyline) {
        self.line = line; self.headsign = headsign; self.stationIDs = stationIDs
        self.stationDistances = stationDistances; self.path = path
    }
}

/// A stretch between adjacent stations and every line that shares it.
public struct TrackSegment: Hashable, Sendable {
    public let from: String, to: String
    public let lines: [RailLine]
    public let points: [Coordinate]
}

public struct TransitNetwork: Codable, Sendable, Equatable {
    public var feedStart: String
    public var feedEnd: String
    public var stations: [Station]
    public var patterns: [LinePattern]
    public init(feedStart: String, feedEnd: String, stations: [Station], patterns: [LinePattern]) {
        self.feedStart = feedStart; self.feedEnd = feedEnd; self.stations = stations; self.patterns = patterns
    }

    public func station(code: String) -> Station? { stations.first { $0.id == code || $0.codes.contains(code) } }

    /// Resolves sign abbreviations such as "NewCrlton" or "Shady Grv", which WMATA sends without a station code.
    /// Accepts only a single station on that line whose name contains the letters in order.
    public func station(abbreviation: String, line: RailLine) -> Station? {
        func letters(_ s: String) -> [Character] { s.lowercased().filter(\.isLetter) }
        let want = letters(abbreviation)
        guard want.count >= 4 else { return nil }
        let hits = stations.filter { s in
            guard s.lines.contains(line) else { return false }
            // Signs may drop leading words ("Largo" for Downtown Largo), so try from each word.
            let words = s.name.split(separator: " ")
            return words.indices.contains { k in
                let name = letters(words[k...].joined())
                guard name.first == want.first else { return false }
                var i = 0
                for c in name where i < want.count && c == want[i] { i += 1 }
                return i == want.count
            }
        }
        let ends = hits.filter { h in patterns.contains { $0.line == line && ($0.stationIDs.first == h.id || $0.stationIDs.last == h.id) } }
        return hits.count == 1 ? hits[0] : ends.count == 1 ? ends[0] : nil
    }

    public func segments() -> [TrackSegment] {
        var order: [String] = [], found: [String: (a: String, b: String, lines: Set<RailLine>, points: [Coordinate])] = [:]
        for p in patterns {
            for i in p.stationIDs.indices.dropFirst() {
                let flip = p.stationIDs[i - 1] > p.stationIDs[i]
                let a = flip ? p.stationIDs[i] : p.stationIDs[i - 1], b = flip ? p.stationIDs[i - 1] : p.stationIDs[i]
                let key = a + "|" + b
                if found[key] == nil {
                    order.append(key)
                    let da = p.stationDistances[flip ? i : i - 1], db = p.stationDistances[flip ? i - 1 : i]
                    found[key] = (a, b, [], p.path.slice(from: da, to: db))
                }
                found[key]!.lines.insert(p.line)
            }
        }
        return order.map { k in
            let f = found[k]!
            return TrackSegment(from: f.a, to: f.b, lines: RailLine.allCases.filter(f.lines.contains), points: f.points)
        }
    }

    /// Whether a train on `line` bound for `destination` calls at `target` after leaving `origin`.
    public func serves(line: RailLine, origin: String, destination: String, target: String) -> Bool {
        for p in patterns where p.line == line {
            guard let o = p.stationIDs.firstIndex(of: origin), let t = p.stationIDs.firstIndex(of: target),
                  let d = p.stationIDs.firstIndex(of: destination), o != t else { continue }
            if (o < t && t <= d) || (d <= t && t < o) { return true }
        }
        return false
    }

    public func nearestStations(to c: Coordinate, limit: Int) -> [(station: Station, meters: Double)] {
        stations.map { ($0, $0.coordinate.distance(to: c)) }.sorted { $0.1 < $1.1 }.prefix(limit).map { (station: $0.0, meters: $0.1) }
    }

    /// Bundled GTFS-derived map, used by demo mode and before the first download.
    public static let bundled: TransitNetwork = BundledData.load("network") ?? TransitNetwork(feedStart: "", feedEnd: "", stations: [], patterns: [])
}

public struct BusRoute: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var paths: [Polyline]
    public init(id: String, name: String, paths: [Polyline]) { self.id = id; self.name = name; self.paths = paths }
}

public struct BusStop: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var coordinate: Coordinate
    public var routes: [String]
    public var ref: StopRef { StopRef(kind: .bus, stopID: id, name: name, coordinate: coordinate) }
    public init(id: String, name: String, coordinate: Coordinate, routes: [String]) {
        self.id = id; self.name = name; self.coordinate = coordinate; self.routes = routes
    }
}

public struct BusNetwork: Codable, Sendable, Equatable {
    public var feedStart: String
    public var feedEnd: String
    public var routes: [BusRoute]
    public var stops: [BusStop]
    public init(feedStart: String, feedEnd: String, routes: [BusRoute], stops: [BusStop]) {
        self.feedStart = feedStart; self.feedEnd = feedEnd; self.routes = routes; self.stops = stops
    }
    public func nearestStops(to c: Coordinate, limit: Int, within: Double = 1200) -> [(stop: BusStop, meters: Double)] {
        stops.map { ($0, $0.coordinate.distance(to: c)) }.filter { $0.1 <= within }.sorted { $0.1 < $1.1 }
            .prefix(limit).map { (stop: $0.0, meters: $0.1) }
    }
    public static let bundled: BusNetwork = BundledData.load("bus") ?? BusNetwork(feedStart: "", feedEnd: "", routes: [], stops: [])
}

enum BundledData {
    static func load<T: Decodable>(_ name: String) -> T? {
        guard let url = Bundle.module.url(forResource: name, withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
