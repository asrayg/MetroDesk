import Foundation

/// Pure conversions from feed payloads to app models.
public enum Mapping {
    /// Builds a board for every station. Transfer stations merge both platform codes.
    public static func railBoards(_ trains: [DTO.Train], network: TransitNetwork, fetchedAt: Date) -> [StopBoard] {
        var byStation: [String: [Departure]] = [:]
        for (i, t) in trains.enumerated() {
            guard let code = t.LocationCode, let station = network.station(code: code),
                  let line = t.Line, let rail = RailLine(rawValue: line), let min = t.Min else { continue }
            let status: Departure.Status, offset: Double
            switch min {
            case "BRD": status = .boarding; offset = 0
            case "ARR": status = .arriving; offset = 20
            default:
                guard let m = Double(min) else { continue } // "" and "---" carry no time
                status = .predicted; offset = m * 60
            }
            let sign = t.DestinationName ?? t.Destination ?? ""
            let end = t.DestinationCode.flatMap { network.station(code: $0) } ?? network.station(abbreviation: sign, line: rail)
            byStation[station.id, default: []].append(Departure(
                id: "\(code)-\(t.Group ?? "")-\(line)-\(i)", kind: .rail, line: line,
                destination: end?.name ?? (sign.isEmpty ? "Unknown" : sign),
                destinationCode: end?.id,
                arrival: fetchedAt.addingTimeInterval(offset), status: status, cars: t.Car.flatMap(Int.init),
                // Both levels of a transfer station number their tracks 1 and 2.
                direction: station.codes.count > 1 ? "\(code)·\(t.Group ?? "")" : t.Group))
        }
        return network.stations.map { StopBoard(stop: $0.ref, departures: byStation[$0.id] ?? [], fetchedAt: fetchedAt) }
    }

    public static func busBoard(_ list: [DTO.BusPrediction], stop: StopRef, fetchedAt: Date) -> StopBoard {
        StopBoard(stop: stop, departures: list.enumerated().compactMap { i, p in
            guard let route = p.RouteID, let m = p.Minutes else { return nil }
            return Departure(id: "\(p.TripID ?? "")-\(p.VehicleID ?? "")-\(i)", kind: .bus, line: route,
                             destination: p.DirectionText ?? "", arrival: fetchedAt.addingTimeInterval(Double(m) * 60),
                             direction: p.DirectionNum)
        }, fetchedAt: fetchedAt)
    }

    /// Joins GTFS-RT coordinates with TrainPositions details (shared train id). Trains missing from GTFS-RT
    /// are placed by track circuit; trains with neither, and non-revenue trains, are left out.
    public static func trains(realtime: GTFSRealtime?, positions: [DTO.TrainPosition], network: TransitNetwork,
                              locator: CircuitLocator?, now: Date) -> [Vehicle] {
        let details = Dictionary(positions.map { ($0.TrainId, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [Vehicle] = [], placed: Set<String> = []
        for v in realtime?.vehicles ?? [] {
            guard let c = v.coordinate, c.isPlausibleForDC, let stamp = v.timestamp ?? realtime?.timestamp,
                  now.timeIntervalSince(stamp) < 300 else { continue }
            let d = details[v.vehicleID]
            guard let line = RailLine(gtfsRouteID: v.routeID) ?? d?.LineCode.flatMap(RailLine.init(rawValue:)) else { continue }
            if let s = d?.ServiceType, s != "Normal", d?.LineCode == nil { continue }
            placed.insert(v.vehicleID)
            out.append(vehicle(v.vehicleID, line, c, d, stamp, .reported, network))
        }
        for p in positions where !placed.contains(p.TrainId) {
            guard let line = p.LineCode.flatMap(RailLine.init(rawValue:)),
                  let c = locator?.locate(circuit: p.CircuitId, line: line) else { continue }
            out.append(vehicle(p.TrainId, line, c, p, now, .circuitEstimate, network))
        }
        return out
    }
    private static func vehicle(_ id: String, _ line: RailLine, _ c: Coordinate, _ d: DTO.TrainPosition?, _ at: Date,
                                _ source: Vehicle.Source, _ n: TransitNetwork) -> Vehicle {
        Vehicle(id: "rail-\(id)", kind: .rail, line: line.rawValue, coordinate: c,
                destination: d?.DestinationStationCode.flatMap { n.station(code: $0)?.name },
                cars: d?.CarCount.flatMap { $0 > 0 ? $0 : nil }, reportedAt: at, source: source,
                bearing: n.heading(line: line, at: c, destination: d?.DestinationStationCode.flatMap { n.station(code: $0)?.id }))
    }

    public static func buses(_ list: [DTO.BusPosition], now: Date) -> [Vehicle] {
        list.compactMap { b in
            let c = Coordinate(lat: b.Lat, lon: b.Lon)
            guard c.isPlausibleForDC, let stamp = WMATADate.parse(b.DateTime), now.timeIntervalSince(stamp) < 300 else { return nil }
            return Vehicle(id: "bus-\(b.VehicleID)", kind: .bus, line: b.RouteID ?? "", coordinate: c,
                           destination: b.TripHeadsign, reportedAt: stamp, source: .reported)
        }
    }
    public static func buses(_ rt: GTFSRealtime, now: Date) -> [Vehicle] {
        rt.vehicles.compactMap { v in
            guard let c = v.coordinate, c.isPlausibleForDC, let stamp = v.timestamp ?? rt.timestamp,
                  now.timeIntervalSince(stamp) < 300 else { return nil }
            return Vehicle(id: "bus-\(v.vehicleID)", kind: .bus, line: v.routeID, coordinate: c, reportedAt: stamp, source: .reported)
        }
    }

    public static func alerts(_ list: [DTO.RailIncident]) -> [ServiceAlert] {
        list.map { i in
            let lines = (i.LinesAffected ?? "").split(whereSeparator: { ";, ".contains($0) }).map(String.init)
            let names = lines.compactMap { RailLine(rawValue: $0)?.name }
            return ServiceAlert(id: i.IncidentID, category: .rail,
                                title: names.isEmpty ? "Rail \(i.IncidentType ?? "alert")" : names.joined(separator: ", ") + (names.count == 1 ? " Line" : " Lines"),
                                detail: clean(i.Description), affected: lines, updatedAt: WMATADate.parse(i.DateUpdated))
        }
    }
    public static func alerts(_ list: [DTO.BusIncident]) -> [ServiceAlert] {
        list.map { i in
            let r = i.RoutesAffected ?? []
            return ServiceAlert(id: i.IncidentID, category: .bus, title: r.isEmpty ? "Metrobus" : "Bus " + r.joined(separator: ", "),
                                detail: clean(i.Description), affected: r, updatedAt: WMATADate.parse(i.DateUpdated))
        }
    }
    public static func outages(_ list: [DTO.Outage]) -> [ServiceAlert] {
        list.map { o in
            let kind: ServiceAlert.Category = o.UnitType?.uppercased() == "ELEVATOR" ? .elevator : .escalator
            return ServiceAlert(id: o.UnitName, category: kind, title: o.StationName ?? o.StationCode ?? "Station",
                                detail: [o.LocationDescription, o.SymptomDescription].compactMap { $0 }.map(clean).joined(separator: ". "),
                                affected: [o.StationCode].compactMap { $0 }, updatedAt: WMATADate.parse(o.DateUpdated))
        }
    }
    private static func clean(_ s: String?) -> String {
        (s ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
