import MetroCore
import SwiftUI

/// Where each clickable stop is drawn. The wallpaper sits under Finder's desktop, so it hit-tests clicks itself.
public struct StopFrames: PreferenceKey {
    public static let defaultValue: [StopRef: CGRect] = [:]
    public static func reduce(value: inout [StopRef: CGRect], nextValue: () -> [StopRef: CGRect]) { value.merge(nextValue()) { $1 } }
}
private struct SelectStopKey: EnvironmentKey { static let defaultValue: ((StopRef) -> Void)? = nil }
extension EnvironmentValues {
    /// Set by the app where rows can be clicked. WidgetKit leaves it nil.
    public var selectStop: ((StopRef) -> Void)? {
        get { self[SelectStopKey.self] }
        set { self[SelectStopKey.self] = newValue }
    }
}

/// Widget layouts, shared by the WidgetKit extension and the app's own desktop widgets.
public struct WidgetContent: Sendable {
    public var snapshot: TransitSnapshot, network: TransitNetwork, stop: StopRef, themeID: ThemeID
    /// nil shows both directions.
    public var direction: String?
    public var showBuses: Bool, date: Date, buffer: Int
    /// The usual stop, kept first in the nearby list while another is being looked at.
    public var home: StopRef?
    public init(snapshot: TransitSnapshot, network: TransitNetwork, stop: StopRef, themeID: ThemeID, direction: String? = nil,
                showBuses: Bool = false, date: Date, buffer: Int = 2) {
        self.snapshot = snapshot; self.network = network; self.stop = stop; self.themeID = themeID
        self.direction = direction; self.showBuses = showBuses; self.date = date; self.buffer = buffer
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
    var walk: Walk? { snapshot.walk(to: stop) }

    private var options: [CommuteOption] {
        guard let walk, walk.isWalkable, let board else { return [] }
        let shown = Set(departures.map(\.id))
        return CommutePlanner.options(board: board, walkMinutes: walk.minutes, bufferMinutes: buffer, now: date).filter { shown.contains($0.id) }
    }
    /// The first departure reachable on foot from here.
    var catchable: CommuteOption? { CommutePlanner.next(options) }
    var missed: Set<String> { Set(options.filter { $0.state == .missed }.map(\.id)) }
    /// Keeps only the latest unreachable departure, so rows go to trains that can still be caught.
    func useful(_ list: [Departure]) -> [Departure] {
        let gone = missed
        let late = list.filter { gone.contains($0.id) }
        return Array(late.suffix(1)) + list.filter { !gone.contains($0.id) }
    }
    var leaveText: String? {
        guard let c = catchable else { return nil }
        if c.state == .leaveNow { return "Leave now" }
        let m = Int((c.leaveAt.timeIntervalSince(date) / 60).rounded(.up))
        return m <= 0 ? "Leave now" : "Leave in \(m) min"
    }
    /// Other walkable stations, for when a different one suits better.
    var others: [Walk] {
        let all = (snapshot.walks ?? []).filter { $0.stop.kind == .rail && $0.isWalkable && $0.stop.id != stop.id }
        return all.filter { $0.stop.id == home?.id } + all.filter { $0.stop.id != home?.id }
    }
}

struct WidgetHeader: View {
    let c: WidgetContent
    var size: CGFloat = 15
    var body: some View {
        HStack(spacing: 7) {
            Text(c.stop.name).font(.transit(size, .bold)).foregroundStyle(c.theme.primary).lineLimit(1).minimumScaleFactor(0.7)
            HStack(spacing: 3) {
                ForEach(c.network.station(code: c.stop.stopID)?.lines ?? [], id: \.self) { Circle().fill($0.color).frame(width: 7, height: 7) }
            }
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

/// Walking time and when to go: the one thing to read at a glance.
struct WalkLine: View {
    let c: WidgetContent, size: CGFloat
    var body: some View {
        if let walk = c.walk {
            HStack(spacing: size * 0.5) {
                Image(systemName: "figure.walk").font(.system(size: size))
                Text(walk.label).font(.transit(size)).fixedSize()
                if let t = c.leaveText, let o = c.catchable {
                    Spacer(minLength: 4)
                    Text(t).font(.transit(size, .bold)).foregroundStyle(o.state == .leaveNow ? c.theme.warning : c.theme.primary).fixedSize()
                    LineBadge(o.departure, size: size * 1.2, theme: c.theme)
                } else { Spacer(minLength: 0) }
            }.foregroundStyle(c.theme.secondary)
        }
    }
}

/// Nearby stations with walking time and the next train there.
public struct NearbyStrip: View {
    let walks: [Walk], snapshot: TransitSnapshot, now: Date, theme: Theme, size: CGFloat
    @Environment(\.selectStop) private var select
    public init(walks: [Walk], snapshot: TransitSnapshot, now: Date, theme: Theme, size: CGFloat) {
        self.walks = walks; self.snapshot = snapshot; self.now = now; self.theme = theme; self.size = size
    }
    /// Skips trains that would leave before you could get there.
    private func next(_ w: Walk) -> Departure? {
        snapshot.boards[w.stop.id]?.upcoming(at: now).first { $0.arrival.timeIntervalSince(now) >= Double(w.minutes) * 60 }
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: size * 0.55) {
            ForEach(walks) { w in
                if let select {
                    Button { select(w.stop) } label: { row(w).contentShape(Rectangle()) }.buttonStyle(.plain).help("Show trains at \(w.stop.name)")
                } else { row(w) }
            }
        }
    }
    private func row(_ w: Walk) -> some View {
        HStack(spacing: size * 0.55) {
            Image(systemName: "figure.walk").font(.system(size: size * 0.9)).foregroundStyle(theme.secondary)
            Text(w.shortLabel).font(.transit(size, .bold)).foregroundStyle(theme.primary).fixedSize()
            Text(w.stop.name).font(.transit(size)).foregroundStyle(theme.secondary).lineLimit(1)
            Spacer(minLength: 2)
            if let d = next(w) {
                LineBadge(d, size: size * 1.15, theme: theme)
                Text(d.label(at: now)).font(.transit(size, .bold)).foregroundStyle(theme.primary).frame(minWidth: size * 1.8, alignment: .trailing)
            }
        }
        .background(GeometryReader { g in Color.clear.preference(key: StopFrames.self, value: [w.stop: g.frame(in: .global)]) })
        .accessibilityElement(children: .combine)
    }
}

public struct SmallWidgetView: View {
    let c: WidgetContent
    public init(_ c: WidgetContent) { self.c = c }
    public var body: some View {
        GeometryReader { g in
            VStack(alignment: .leading, spacing: 0) {
                WidgetHeader(c: c, size: 14)
                if let walk = c.walk {
                    HStack(spacing: 4) {
                        Image(systemName: "figure.walk")
                        Text(c.leaveText ?? walk.label).fontWeight(c.leaveText == nil ? .medium : .bold)
                    }.font(.transit(11)).foregroundStyle(c.catchable?.state == .leaveNow ? c.theme.warning : c.theme.accent).padding(.top, 4)
                }
                Spacer(minLength: 5)
                if c.departures.isEmpty { EmptyBoard(c: c) }
                VStack(spacing: 9) {
                    ForEach(c.useful(c.departures).prefix(3)) {
                        DepartureRow($0, now: c.date, size: 14, theme: c.theme, width: g.size.width, showCars: false, compact: true).opacity(c.missed.contains($0.id) ? 0.4 : 1)
                    }
                }
                Spacer(minLength: 5)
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
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    WidgetHeader(c: c)
                    FreshnessLabel(snapshot: c.snapshot, freshness: c.freshness, theme: c.theme, size: 9)
                }
                WalkLine(c: c, size: 11.5)
                if c.departures.isEmpty { Spacer(); EmptyBoard(c: c); Spacer() } else { DirectionColumns(c: c, width: g.size.width, rows: c.others.isEmpty ? 4 : 3) }
                Spacer(minLength: 0)
                if let near = c.others.first, c.walk != nil { NearbyStrip(walks: [near], snapshot: c.snapshot, now: c.date, theme: c.theme, size: 10.5) }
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
        let groups = self.groups, missed = c.missed
        let gap: CGFloat = 16, w = groups.count > 1 ? (width - gap) / 2 : width
        HStack(alignment: .top, spacing: gap) {
            ForEach(groups, id: \.key) { group in
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(c.useful(group.list).prefix(rows)) {
                        DepartureRow($0, now: c.date, size: 12.5, theme: c.theme, width: w, showCars: c.stop.kind == .rail, compact: true).opacity(missed.contains($0.id) ? 0.4 : 1)
                    }
                }
            }
        }
    }
}

public struct LargeWidgetView: View {
    let c: WidgetContent
    /// Supplied by the app's desktop widget so trains move; WidgetKit draws a still.
    let live: VehicleMotion?, selected: String?, onTrain: ((String?) -> Void)?
    public init(_ c: WidgetContent, live: VehicleMotion? = nil, selected: String? = nil, onTrain: ((String?) -> Void)? = nil) {
        self.c = c; self.live = live; self.selected = selected; self.onTrain = onTrain
    }
    public var body: some View {
        GeometryReader { g in
            let tall = g.size.height > 420
            // The map gives up height so the alert can be read in full.
            let extra = alert.map { AlertRow.height($0, size: 10.5, width: g.size.width) - (tall ? 48 : 26) } ?? 0
            let size = CGSize(width: g.size.width, height: max(tall ? 120 : 84, g.size.height * (tall ? 0.44 : 0.38) - max(0, extra)))
            VStack(alignment: .leading, spacing: 10) {
                map(size)
                HStack {
                    WidgetHeader(c: c, size: 16)
                    FreshnessLabel(snapshot: c.snapshot, freshness: c.freshness, theme: c.theme, size: 9)
                }
                WalkLine(c: c, size: 12)
                if c.departures.isEmpty { EmptyBoard(c: c) } else { DirectionColumns(c: c, width: g.size.width, rows: tall ? 4 : 3) }
                if !c.others.isEmpty {
                    Rectangle().fill(c.theme.secondary.opacity(0.25)).frame(height: 1)
                    NearbyStrip(walks: Array(c.others.prefix(tall ? 2 : 1)), snapshot: c.snapshot, now: c.date, theme: c.theme, size: 11)
                }
                Spacer(minLength: 0)
                if let a = alert { AlertRow(a, theme: c.theme, size: 10.5) }
            }
        }
    }
    /// Centred on the chosen stop, wide enough to see trains coming.
    private func map(_ size: CGSize) -> some View {
        let center = c.stop.coordinate ?? c.network.station(code: c.stop.stopID)?.coordinate
        let proj = MapProjection(style: .geographic, bounds: MapProjection.bounds(.favorite, network: c.network, favorite: center), size: size,
                                 frame: CGRect(origin: .zero, size: size).insetBy(dx: 4, dy: 4))
        return ZStack {
            NetworkLayer(network: c.network, projection: proj, themeID: c.themeID, favorites: [c.stop.stopID], lineWidth: 3.2, labels: true, fillsBackground: false).equatable()
            if let live {
                VehicleLayer(motion: live, projection: proj, themeID: c.themeID, lineWidth: 3.2, selected: selected)
                if let onTrain { Color.clear.contentShape(Rectangle()).onTapGesture { p in onTrain(live.train(at: p, projection: proj, now: Date())?.id) } }
            }
            else { VehicleLayer(motion: still, projection: proj, themeID: c.themeID, lineWidth: 3.2, at: c.date) }
        }
        .frame(width: size.width, height: size.height)
        .background(c.theme.panel).clipShape(RoundedRectangle(cornerRadius: 10))
    }
    private var still: VehicleMotion {
        var m = VehicleMotion()
        m.update(c.snapshot.currentVehicles(now: c.date).filter { $0.kind == .rail || c.showBuses }, now: .distantPast)
        return m
    }
    private var alert: ServiceAlert? {
        let station = Set(c.network.station(code: c.stop.stopID)?.lines.map(\.rawValue) ?? [])
        return c.snapshot.alerts(relevantTo: station.union(c.board?.departures.map(\.line) ?? [])).first
    }
}
