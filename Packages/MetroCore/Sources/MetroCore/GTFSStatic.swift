import Foundation

/// Derives the rail map and bus geometry from WMATA's published GTFS archives. Nothing here is hardcoded per route.
public enum GTFSStatic {
    static func feedDates(_ zip: ZipArchive) throws -> (String, String) {
        var out = ("", "")
        try CSV.forEach(try zip.contents(of: "feed_info.txt"), columns: ["feed_start_date", "feed_end_date"]) { out = ($0[0], $0[1]) }
        return out
    }

    static func shapes(_ zip: ZipArchive, ids: Set<String>) throws -> [String: [Coordinate]] {
        var raw: [String: [(Int, Coordinate)]] = [:]
        try CSV.forEach(try zip.contents(of: "shapes.txt"), columns: ["shape_id", "shape_pt_lat", "shape_pt_lon", "shape_pt_sequence"]) { r in
            let id = r[0]
            guard ids.contains(id), let lat = r.double(1), let lon = r.double(2) else { return }
            raw[id, default: []].append((Int(r[3]) ?? 0, Coordinate(lat: lat, lon: lon)))
        }
        return raw.mapValues { $0.sorted { $0.0 < $1.0 }.map(\.1) }
    }

    public static func railNetwork(_ zip: ZipArchive) throws -> TransitNetwork {
        struct Key: Hashable { let line: RailLine, headsign: String, shape: String }
        var representative: [Key: String] = [:]
        try CSV.forEach(try zip.contents(of: "trips.txt"), columns: ["route_id", "trip_id", "trip_headsign", "direction_id", "shape_id"]) { r in
            guard r[3] == "0", let line = RailLine(gtfsRouteID: r[0]) else { return }
            let key = Key(line: line, headsign: r[2], shape: r[4])
            if representative[key] == nil { representative[key] = r[1] }
        }
        var parent: [String: String] = [:], names: [String: (String, Coordinate)] = [:]
        try CSV.forEach(try zip.contents(of: "stops.txt"), columns: ["stop_id", "stop_name", "stop_lat", "stop_lon", "location_type", "parent_station"]) { r in
            let id = r[0]
            if r[4] == "1", let lat = r.double(2), let lon = r.double(3) {
                names[strip(id)] = (r[1], Coordinate(lat: lat, lon: lon))
            } else if !r[5].isEmpty { parent[id] = strip(r[5]) }
        }
        let wanted = Set(representative.values)
        var calls: [String: [(Int, String)]] = [:]
        try CSV.forEach(try zip.contents(of: "stop_times.txt"), columns: ["trip_id", "stop_id", "stop_sequence"]) { r in
            let trip = r[0]
            guard wanted.contains(trip), let station = parent[r[1]] else { return }
            calls[trip, default: []].append((Int(r[2]) ?? 0, station))
        }
        // Longest stopping pattern per line and headsign, then drop short-turns contained in a longer one.
        var best: [String: (Key, [String])] = [:]
        for (key, trip) in representative.sorted(by: { $0.value < $1.value }) {
            let stations = (calls[trip] ?? []).sorted { $0.0 < $1.0 }.map(\.1)
            let k = key.line.rawValue + key.headsign
            if stations.count > (best[k]?.1.count ?? 1) { best[k] = (key, stations) }
        }
        let all = best.values.sorted { $0.1.count != $1.1.count ? $0.1.count > $1.1.count : $0.0.headsign < $1.0.headsign }
        var kept: [(Key, [String])] = []
        for c in all where !kept.contains(where: { $0.0.line == c.0.line && Set($0.1).isSuperset(of: c.1) }) { kept.append(c) }

        let shapeData = try shapes(zip, ids: Set(kept.map(\.0.shape)))
        var patterns: [LinePattern] = [], lines: [String: Set<RailLine>] = [:]
        for (key, ids) in kept.sorted(by: { ($0.0.line.rawValue, $0.0.headsign) < ($1.0.line.rawValue, $1.0.headsign) }) {
            let path = Polyline(shapeData[key.shape] ?? []).simplified(toleranceMeters: 8)
            let located = ids.compactMap { id in names[id].flatMap { path.project($0.1) }.map { (id, $0.along) } }
            guard located.count > 1 else { continue }
            located.forEach { lines[$0.0, default: []].insert(key.line) }
            patterns.append(LinePattern(line: key.line, headsign: key.headsign, stationIDs: located.map(\.0),
                                        stationDistances: located.map { ($0.1 * 10).rounded() / 10 }, path: path))
        }
        guard !patterns.isEmpty else { throw FeedError.malformed("rail GTFS has no patterns") }
        let stations = lines.keys.sorted().compactMap { id in
            names[id].map { Station(id: id, name: $0.0, coordinate: $0.1, lines: RailLine.allCases.filter(lines[id]!.contains)) }
        }
        let dates = try feedDates(zip)
        return TransitNetwork(feedStart: dates.0, feedEnd: dates.1, stations: stations, patterns: patterns)
    }

    static func strip(_ id: String) -> String { id.hasPrefix("STN_") ? String(id.dropFirst(4)) : id }

    /// `stopRoutes` maps stop id to route ids (from the bus stops API; stop_times.txt is 200 MB and is not expanded at runtime).
    public static func busNetwork(_ zip: ZipArchive, stopRoutes: [String: [String]], onlyRoutes: Set<String>? = nil) throws -> BusNetwork {
        var names: [String: String] = [:]
        try CSV.forEach(try zip.contents(of: "routes.txt"), columns: ["route_id", "route_long_name"]) { names[$0[0]] = $0[1] }
        var counts: [String: [String: [String: Int]]] = [:]
        try CSV.forEach(try zip.contents(of: "trips.txt"), columns: ["route_id", "direction_id", "shape_id"]) { r in
            guard onlyRoutes?.contains(r[0]) ?? true else { return }
            counts[r[0], default: [:]][r[1], default: [:]][r[2], default: 0] += 1
        }
        let chosen = counts.mapValues { dirs in
            dirs.sorted { $0.key < $1.key }.compactMap { $0.value.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key }
        }
        let shapeData = try shapes(zip, ids: Set(chosen.values.flatMap { $0 }))
        let routes = chosen.keys.sorted().map { id in
            BusRoute(id: id, name: names[id] ?? id,
                     paths: chosen[id]!.compactMap { shapeData[$0] }.map { Polyline($0).simplified(toleranceMeters: 20) })
        }
        var stops: [BusStop] = []
        try CSV.forEach(try zip.contents(of: "stops.txt"), columns: ["stop_id", "stop_name", "stop_lat", "stop_lon"]) { r in
            guard let lat = r.double(2), let lon = r.double(3) else { return }
            let served = stopRoutes[r[0]] ?? []
            if onlyRoutes != nil, served.isEmpty { return }
            stops.append(BusStop(id: r[0], name: r[1].replacingOccurrences(of: "+", with: " & "),
                                 coordinate: Coordinate(lat: lat, lon: lon), routes: served))
        }
        let dates = try feedDates(zip)
        return BusNetwork(feedStart: dates.0, feedEnd: dates.1, routes: routes, stops: stops)
    }

    /// Offline helper for the demo-data generator: which of `routes` call at each stop.
    public static func stopRoutes(_ zip: ZipArchive, routes: Set<String>) throws -> [String: [String]] {
        var trips: [String: String] = [:], seen: Set<String> = []
        try CSV.forEach(try zip.contents(of: "trips.txt"), columns: ["route_id", "trip_id", "shape_id"]) { r in
            if routes.contains(r[0]), seen.insert(r[2]).inserted { trips[r[1]] = r[0] }
        }
        var out: [String: Set<String>] = [:]
        try CSV.forEach(try zip.contents(of: "stop_times.txt"), columns: ["trip_id", "stop_id"]) { r in
            if let route = trips[r[0]] { out[r[1], default: []].insert(route) }
        }
        return out.mapValues { $0.sorted() }
    }
}
