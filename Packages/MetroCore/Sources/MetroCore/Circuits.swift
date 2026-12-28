import Foundation

public struct StandardRoutesResponse: Codable, Sendable {
    public struct Route: Codable, Sendable { public var LineCode: String; public var TrackNum: Int; public var TrackCircuits: [Circuit] }
    public struct Circuit: Codable, Sendable { public var SeqNum: Int; public var CircuitId: Int; public var StationCode: String? }
    public var StandardRoutes: [Route]
}
public struct TrackCircuitsResponse: Codable, Sendable {
    public struct Circuit: Codable, Sendable { public var Track: Int; public var CircuitId: Int; public var Neighbors: [Neighbor]? }
    public struct Neighbor: Codable, Sendable { public var NeighborType: String; public var CircuitIds: [Int] }
    public var TrackCircuits: [Circuit]
}

/// Maps WMATA track circuits to coordinates using only published mappings: StandardRoutes says which circuits
/// are at stations and in what order the rest lie, so a circuit is placed proportionally along the GTFS path
/// between its two bounding stations. Crossovers and pockets borrow a mapped neighbour at most two circuits away.
/// Anything else has no position and is not drawn.
public struct CircuitLocator: Sendable {
    private var byLine: [RailLine: [Int: Coordinate]] = [:]
    private var any: [Int: Coordinate] = [:]
    private var neighbors: [Int: [Int]] = [:]
    public var mappedCount: Int { any.count }

    public init(network: TransitNetwork, routes: StandardRoutesResponse, circuits: TrackCircuitsResponse?) {
        for route in routes.StandardRoutes {
            guard let line = RailLine(rawValue: route.LineCode) else { continue }
            let list = route.TrackCircuits.sorted { $0.SeqNum < $1.SeqNum }
            let anchors = list.enumerated().compactMap { i, c in
                c.StationCode.flatMap { network.station(code: $0) }.map { (index: i, station: $0) }
            }
            for (a, b) in zip(anchors, anchors.dropFirst()) {
                guard let (path, da, db) = Self.path(network, line, a.station.id, b.station.id) else { continue }
                for i in a.index...b.index {
                    let f = Double(i - a.index) / Double(max(1, b.index - a.index))
                    guard let c = path.point(at: da + (db - da) * f) else { continue }
                    byLine[line, default: [:]][list[i].CircuitId] = c
                    if any[list[i].CircuitId] == nil { any[list[i].CircuitId] = c }
                }
            }
        }
        for c in circuits?.TrackCircuits ?? [] { neighbors[c.CircuitId] = (c.Neighbors ?? []).flatMap(\.CircuitIds) }
    }

    private static func path(_ n: TransitNetwork, _ line: RailLine, _ a: String, _ b: String) -> (Polyline, Double, Double)? {
        for p in n.patterns where p.line == line {
            if let i = p.stationIDs.firstIndex(of: a), let j = p.stationIDs.firstIndex(of: b) {
                return (p.path, p.stationDistances[i], p.stationDistances[j])
            }
        }
        return nil
    }

    public func locate(circuit: Int, line: RailLine?) -> Coordinate? {
        if let line, let c = byLine[line]?[circuit] { return c }
        if let c = any[circuit] { return c }
        var frontier = [circuit], seen: Set<Int> = [circuit]
        for _ in 0..<2 {
            frontier = frontier.flatMap { neighbors[$0] ?? [] }.filter { seen.insert($0).inserted }
            if let hit = frontier.first(where: { any[$0] != nil }) { return any[hit] }
        }
        return nil
    }
}
