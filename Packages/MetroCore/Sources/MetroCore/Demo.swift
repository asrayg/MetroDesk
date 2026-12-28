import Foundation

/// Deterministic simulated service on the bundled map. Always surfaced with a DEMO label.
public struct DemoEngine: Sendable {
    public let network: TransitNetwork
    public let bus: BusNetwork
    static let railSpeed = 13.0, busSpeed = 6.0 // metres per second, including stops

    public init(network: TransitNetwork = .bundled, bus: BusNetwork = .bundled) { self.network = network; self.bus = bus }

    private struct Run { let id: String, distance: Double }
    /// Trips leave each end every `headway` seconds; the epoch makes every process agree on positions.
    private static func runs(length: Double, speed: Double, headway: Double, phase: Double, now: Date) -> [Run] {
        let t = now.timeIntervalSince1970 - phase
        let newest = Int((t / headway).rounded(.down)), oldest = Int(((t - length / speed) / headway).rounded(.up))
        guard newest >= oldest else { return [] }
        return (oldest...newest).map { Run(id: "\($0 % 1000)", distance: (t - Double($0) * headway) * speed) }
    }

    public func snapshot(at now: Date, favorites: [StopRef]) -> TransitSnapshot {
        var s = TransitSnapshot(isDemo: true)
        var rail: [String: [Departure]] = [:]
        for (pi, p) in network.patterns.enumerated() {
            for reverse in [false, true] {
                let len = p.path.length, headway = p.line == .red ? 420.0 : 720.0
                let phase = Double(pi * 97 + (reverse ? 211 : 0))
                let end = reverse ? p.stationIDs.first! : p.stationIDs.last!
                let name = network.station(code: end)?.name ?? p.headsign
                for r in Self.runs(length: len, speed: Self.railSpeed, headway: headway, phase: phase, now: now) {
                    guard let c = p.path.point(at: reverse ? len - r.distance : r.distance) else { continue }
                    s.vehicles.append(Vehicle(id: "demo-\(pi)\(reverse ? "r" : "f")\(r.id)", kind: .rail, line: p.line.rawValue, coordinate: c,
                                              destination: name, cars: p.line == .red ? 8 : 6, reportedAt: now, source: .simulated,
                                              bearing: network.heading(line: p.line, at: c, destination: end)))
                }
                let t = now.timeIntervalSince1970 - phase
                for (id, d) in zip(p.stationIDs, p.stationDistances) where id != end {
                    let travel = (reverse ? len - d : d) / Self.railSpeed
                    let first = Int(((t - travel) / headway).rounded(.up))
                    for k in 0..<4 {
                        let arrival = Date(timeIntervalSince1970: phase + Double(first + k) * headway + travel)
                        rail[id, default: []].append(Departure(
                            id: "demo-\(id)-\(pi)\(reverse)\(first + k)", kind: .rail, line: p.line.rawValue, destination: name,
                            destinationCode: end, arrival: arrival, status: arrival.timeIntervalSince(now) < 25 ? .arriving : .predicted,
                            cars: p.line == .red ? 8 : 6, direction: reverse ? "2" : "1"))
                    }
                }
            }
        }
        for st in network.stations {
            s.boards[st.ref.id] = StopBoard(stop: st.ref, departures: rail[st.id] ?? [], fetchedAt: now)
        }
        for (ri, route) in bus.routes.enumerated() {
            for (di, path) in route.paths.enumerated() {
                for r in Self.runs(length: path.length, speed: Self.busSpeed, headway: 600, phase: Double(ri * 131 + di * 307), now: now) {
                    guard let c = path.point(at: r.distance) else { continue }
                    s.vehicles.append(Vehicle(id: "demo-b\(ri).\(di).\(r.id)", kind: .bus, line: route.id, coordinate: c, reportedAt: now, source: .simulated))
                }
            }
        }
        for f in favorites where f.kind == .bus {
            guard let stop = bus.stops.first(where: { $0.id == f.stopID }) else { continue }
            var list: [Departure] = []
            for (ri, route) in bus.routes.enumerated() where stop.routes.contains(route.id) {
                for (di, path) in route.paths.enumerated() {
                    guard let p = path.project(stop.coordinate), p.offset < 40 else { continue }
                    let phase = Double(ri * 131 + di * 307), travel = p.along / Self.busSpeed
                    let first = Int(((now.timeIntervalSince1970 - phase - travel) / 600).rounded(.up))
                    for k in 0..<3 {
                        list.append(Departure(id: "demo-\(stop.id)-\(route.id)\(di)\(first + k)", kind: .bus, line: route.id, destination: route.name,
                                              arrival: Date(timeIntervalSince1970: phase + Double(first + k) * 600 + travel), direction: "\(di)"))
                    }
                }
            }
            s.boards[f.id] = StopBoard(stop: f, departures: list, fetchedAt: now)
        }
        s.alerts = [
            ServiceAlert(id: "demo-1", category: .rail, title: "Orange Line", detail: "Sample alert: trains share one track near Clarendon. Allow extra time.", affected: ["OR"], updatedAt: now),
            ServiceAlert(id: "demo-2", category: .bus, title: "Bus A58", detail: "Sample alert: short detour near Court House.", affected: ["A58"], updatedAt: now),
        ]
        s.outages = [ServiceAlert(id: "demo-3", category: .elevator, title: "Rosslyn", detail: "Sample outage: street elevator out of service.", affected: ["C05"], updatedAt: now)]
        Feed.allCases.forEach { s.succeed($0, at: now) }
        return s
    }
}
