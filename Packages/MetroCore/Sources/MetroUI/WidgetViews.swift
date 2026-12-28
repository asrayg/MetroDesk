import MetroCore
import SwiftUI

/// Widget layouts, kept out of the extension so the app and tests can render them.
public struct WidgetContent: Sendable {
    public var snapshot: TransitSnapshot, network: TransitNetwork, stop: StopRef, themeID: ThemeID
    /// nil shows both directions.
    public var direction: String?
    public var showBuses: Bool, date: Date
    public init(snapshot: TransitSnapshot, network: TransitNetwork, stop: StopRef, themeID: ThemeID, direction: String? = nil, showBuses: Bool = false, date: Date) {
        self.snapshot = snapshot; self.network = network; self.stop = stop; self.themeID = themeID
        self.direction = direction; self.showBuses = showBuses; self.date = date
    }
    var theme: Theme { .of(themeID) }
    var board: StopBoard? { snapshot.boards[stop.id] }
    var departures: [Departure] {
        (board?.upcoming(at: date) ?? []).filter { d in
            guard let direction, d.kind == .rail else { return true }
            return d.direction?.hasSuffix(direction) ?? false
        }
    }
    var freshness: Freshness { snapshot.boardFreshness(stop, now: date) }
}

struct WidgetHeader: View {
    let c: WidgetContent
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(c.stop.name).font(.transit(13, .bold)).foregroundStyle(c.theme.primary).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
    }
}

struct EmptyBoard: View {
    let c: WidgetContent
    var body: some View {
        Text(c.board == nil ? "Open MetroDesk to load arrivals" : c.freshness.isStale ? "Saved arrivals have passed. Open MetroDesk." : "No departures listed")
            .font(.transit(11)).foregroundStyle(c.theme.secondary)
    }
}

public struct SmallWidgetView: View {
    let c: WidgetContent
    public init(_ c: WidgetContent) { self.c = c }
    public var body: some View {
        GeometryReader { g in
            VStack(alignment: .leading, spacing: 0) {
                WidgetHeader(c: c)
                Spacer(minLength: 6)
                if c.departures.isEmpty { EmptyBoard(c: c) }
                VStack(spacing: 9) {
                    ForEach(c.departures.prefix(3)) { DepartureRow($0, now: c.date, size: 14, theme: c.theme, width: g.size.width, showCars: false, compact: true) }
                }
                Spacer(minLength: 6)
                FreshnessLabel(snapshot: c.snapshot, freshness: c.freshness, theme: c.theme, size: 9)
            }
        }
    }
}

public struct MediumWidgetView: View {
    let c: WidgetContent
    public init(_ c: WidgetContent) { self.c = c }
    public var body: some View {
        GeometryReader { g in
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    WidgetHeader(c: c)
                    FreshnessLabel(snapshot: c.snapshot, freshness: c.freshness, theme: c.theme, size: 9)
                }
                if c.departures.isEmpty { Spacer(); EmptyBoard(c: c); Spacer() } else { DirectionColumns(c: c, width: g.size.width, rows: 4) }
                Spacer(minLength: 0)
            }
        }
    }
}

struct DirectionColumns: View {
    let c: WidgetContent, width: CGFloat, rows: Int
    private struct Group { let key: String, list: [Departure] }
    private var groups: [Group] {
        let rail = c.stop.kind == .rail
        func key(_ d: Departure) -> String { rail ? String(d.direction?.last ?? "1") : d.destination }
        let all = Dictionary(grouping: c.departures, by: key).map { Group(key: $0.key, list: $0.value) }
        let sorted = all.sorted { a, b in rail ? a.key < b.key : a.list[0].arrival < b.list[0].arrival }
        return Array(sorted.prefix(2))
    }
    var body: some View {
        let groups = self.groups
        let gap: CGFloat = 16, w = groups.count > 1 ? (width - gap) / 2 : width
        HStack(alignment: .top, spacing: gap) {
            ForEach(groups, id: \.key) { group in
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(group.list.prefix(rows)) { DepartureRow($0, now: c.date, size: 12.5, theme: c.theme, width: w, showCars: c.stop.kind == .rail, compact: true) }
                }
            }
        }
    }
}

public struct LargeWidgetView: View {
    let c: WidgetContent
    public init(_ c: WidgetContent) { self.c = c }
    public var body: some View {
        GeometryReader { g in
            let size = CGSize(width: g.size.width, height: g.size.height * 0.5)
            let proj = MapProjection(style: .diagram, bounds: c.network.stations.map(\.coordinate), size: size,
                                     frame: CGRect(origin: .zero, size: size).insetBy(dx: 8, dy: 8))
            VStack(alignment: .leading, spacing: 9) {
                ZStack {
                    NetworkLayer(network: c.network, projection: proj, themeID: c.themeID, favorites: [c.stop.stopID], lineWidth: 2.2, labels: false, fillsBackground: false)
                    VehicleLayer(motion: vehicles, projection: proj, themeID: c.themeID, lineWidth: 2.2, at: c.date)
                }
                .frame(width: size.width, height: size.height)
                HStack {
                    WidgetHeader(c: c)
                    FreshnessLabel(snapshot: c.snapshot, freshness: c.freshness, theme: c.theme, size: 9)
                }
                if c.departures.isEmpty { EmptyBoard(c: c) } else { DirectionColumns(c: c, width: g.size.width, rows: 3) }
                Spacer(minLength: 0)
                if let a = alert { AlertRow(a, theme: c.theme, size: 10.5, lines: 2) }
                else { Text("No alerts for this stop's lines").font(.transit(10)).foregroundStyle(c.theme.secondary) }
            }
        }
    }
    private var vehicles: VehicleMotion {
        var m = VehicleMotion()
        m.update(c.snapshot.currentVehicles(now: c.date).filter { $0.kind == .rail || c.showBuses }, now: .distantPast)
        return m
    }
    private var alert: ServiceAlert? {
        let station = Set(c.network.station(code: c.stop.stopID)?.lines.map(\.rawValue) ?? [])
        return c.snapshot.alerts(relevantTo: station.union(c.board?.departures.map(\.line) ?? [])).first
    }
}
