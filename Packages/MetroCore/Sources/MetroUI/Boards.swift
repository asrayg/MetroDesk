import MetroCore
import SwiftUI

public enum ShortName {
    /// Shortens a destination to fit: whole name, then the part before "-" or "/", then its last word.
    public static func fit(_ name: String, _ limit: Int) -> String {
        if name.count <= limit { return name }
        let head = name.split(whereSeparator: { "-/".contains($0) }).first.map(String.init) ?? name
        if head.count <= limit { return head }
        let last = head.split(separator: " ").last.map(String.init) ?? head
        return last.count >= 4 && last.count < head.count ? last : head
    }
}

public struct DepartureRow: View {
    let d: Departure, now: Date, size: CGFloat, theme: Theme, width: CGFloat, showCars: Bool, compact: Bool
    public init(_ d: Departure, now: Date, size: CGFloat, theme: Theme, width: CGFloat, showCars: Bool = true, compact: Bool = false) {
        self.compact = compact
        self.d = d; self.now = now; self.size = size; self.theme = theme; self.width = width; self.showCars = showCars
    }
    public var body: some View {
        let label = d.label(at: now), cars = showCars ? d.cars : nil
        let char = theme.isLED ? DotText.width(characters: 1, height: size * 0.78) * 1.2 : size * 0.62
        let gap = size * (compact ? 0.45 : 0.6)
        let fixed = size * 1.45 + gap * 2 + char * 3 + (cars == nil ? 0 : gap + size * (compact ? 0.7 : 1.7))
        let room = max(3, Int((width - fixed) / char))
        HStack(spacing: gap) {
            LineBadge(d, size: size, theme: theme)
            BoardText(ShortName.fit(d.destination, room), size: size, theme: theme, columns: theme.isLED ? room : nil)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let cars {
                Text(compact ? "\(cars)c" : "\(cars)-car").font(.transit(size * 0.5)).foregroundStyle(theme.secondary).fixedSize()
            }
            BoardText(label, size: size, theme: theme, color: d.status == .predicted && label != "ARR" ? theme.primary : theme.warning)
                .fixedSize().frame(minWidth: char * 3, alignment: .trailing)
        }
        .frame(width: width)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(d.railLine.map { $0.name + " Line" } ?? "Bus " + d.line) to \(d.destination), \(label == "BRD" ? "boarding" : label == "ARR" ? "arriving" : label + " minutes")")
    }
}

public struct FreshnessLabel: View {
    let snapshot: TransitSnapshot, freshness: Freshness, theme: Theme, size: CGFloat
    public init(snapshot: TransitSnapshot, freshness: Freshness, theme: Theme, size: CGFloat = 10) {
        self.snapshot = snapshot; self.freshness = freshness; self.theme = theme; self.size = size
    }
    public var body: some View {
        if snapshot.isDemo {
            Text("DEMO: SIMULATED").font(.transit(size, .bold)).foregroundStyle(theme.background).lineLimit(1).fixedSize()
                .padding(.horizontal, size * 0.5).padding(.vertical, size * 0.2)
                .background(theme.warning, in: RoundedRectangle(cornerRadius: 3))
        } else {
            Text(freshness.text).font(.transit(size)).foregroundStyle(freshness.isStale ? theme.warning : theme.secondary).lineLimit(1)
        }
    }
}

public struct AlertRow: View {
    let a: ServiceAlert, theme: Theme, size: CGFloat, lines: Int?
    /// Shows the whole alert unless `lines` caps it.
    public init(_ a: ServiceAlert, theme: Theme, size: CGFloat, lines: Int? = nil) { self.a = a; self.theme = theme; self.size = size; self.lines = lines }
    /// Approximate full height, so layouts can make room before drawing. The font is monospaced.
    static func height(_ a: ServiceAlert, size: CGFloat, width: CGFloat) -> CGFloat {
        let perLine = max(10, width / (size * 0.88 * 0.62) - 4)
        return size * 1.45 + (CGFloat(a.detail.count) / perLine).rounded(.up) * size * 1.08
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: size * 0.25) {
            HStack(spacing: size * 0.4) {
                ForEach(a.affected.compactMap(RailLine.init(rawValue:)), id: \.self) { Circle().fill($0.color).frame(width: size * 0.6, height: size * 0.6) }
                Text(a.title).font(.transit(size, .semibold)).foregroundStyle(theme.primary).lineLimit(1)
            }
            Text(a.detail).font(.transit(size * 0.88, .regular)).foregroundStyle(theme.secondary).lineLimit(lines)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Full-screen ambient scene: map on the right, clock, departures and alerts on the left.
public struct WallpaperScene: View {
    public struct Input {
        public var snapshot: TransitSnapshot, motion: VehicleMotion, network: TransitNetwork, busRoutes: [BusRoute]
        public var settings: AppSettings, commute: CommuteOption?, backdrop: CGImage?
        /// Screen space covered by the menu bar and Dock.
        public var safe: EdgeInsets, stillDate: Date?
        /// A nearby station the user clicked, shown in place of the first favorite station.
        public var focus: StopRef?
        public var selectedTrain: String?
        public init(snapshot: TransitSnapshot, motion: VehicleMotion, network: TransitNetwork, busRoutes: [BusRoute], settings: AppSettings,
                    commute: CommuteOption? = nil, backdrop: CGImage? = nil, safe: EdgeInsets = EdgeInsets(), stillDate: Date? = nil) {
            self.snapshot = snapshot; self.motion = motion; self.network = network; self.busRoutes = busRoutes; self.settings = settings
            self.commute = commute; self.backdrop = backdrop; self.safe = safe; self.stillDate = stillDate
        }
    }
    let input: Input, size: CGSize
    public init(_ input: Input, size: CGSize) { self.input = input; self.size = size }

    static func panelWidth(_ size: CGSize) -> CGFloat { min(max(size.width * 0.3, 300), 620) }
    static func margin(_ size: CGSize) -> CGFloat { max(24, min(size.width, size.height) * 0.045) }

    public static func projection(size: CGSize, safe: EdgeInsets, settings: AppSettings, network: TransitNetwork) -> MapProjection {
        let m = margin(size), left = panelWidth(size) + m * 4
        let frame = CGRect(x: left, y: safe.top + m, width: max(100, size.width - left - m * 2.2),
                           height: max(100, size.height - safe.top - safe.bottom - m * 2))
        return MapProjection(style: settings.wallpaper.style,
                             bounds: MapProjection.bounds(settings.wallpaper.extent, network: network, favorite: settings.primary.coordinate),
                             size: size, frame: frame)
    }

    public var body: some View {
        let s = input.settings, theme = Theme.of(s.theme), m = Self.margin(size), w = Self.panelWidth(size)
        let proj = Self.projection(size: size, safe: input.safe, settings: s, network: input.network)
        let zoomed = s.wallpaper.extent != .system
        let lw = max(2.4, min(size.width, size.height) / (zoomed ? 150 : 270)) * (s.theme == .minimal ? 0.7 : 1)
        ZStack(alignment: .topLeading) {
            theme.background
            if let image = input.backdrop, proj.mercatorRect != nil {
                Image(decorative: image, scale: 1).resizable().frame(width: size.width, height: size.height).opacity(0.36)
            }
            NetworkLayer(network: input.network, busRoutes: s.wallpaper.showBusRoutes ? input.busRoutes : [], projection: proj, themeID: s.theme,
                         favorites: Set(s.favorites.filter { $0.kind == .rail }.map(\.stopID)), lineWidth: lw, labels: true,
                         fillsBackground: false).equatable()
            VehicleLayer(motion: shown, projection: proj, themeID: s.theme, lineWidth: lw, at: input.stillDate, selected: input.selectedTrain)
            LinearGradient(stops: [.init(color: theme.background, location: 0), .init(color: theme.background, location: (w + m * 1.2) / (w + m * 2.2)),
                                   .init(color: theme.background.opacity(0), location: 1)], startPoint: .leading, endPoint: .trailing)
                .frame(width: w + m * 2.2)
            Group {
                if let d = input.stillDate { panel(d, theme, w, m) } else {
                    TimelineView(.periodic(from: Date(timeIntervalSince1970: 0), by: 5)) { t in panel(t.date, theme, w, m) }
                }
            }
            .padding(EdgeInsets(top: input.safe.top + m, leading: m, bottom: input.safe.bottom + m, trailing: 0))
        }
        .frame(width: size.width, height: size.height).clipped()
        .environment(\.colorScheme, .dark)
    }

    /// Follows the system 12/24-hour setting, without the AM/PM suffix.
    static func clock(_ d: Date) -> String {
        d.formatted(date: .omitted, time: .shortened).filter { $0.isNumber || $0 == ":" }
    }

    private var shown: VehicleMotion { input.motion }

    private func boards(_ now: Date) -> [StopBoard] {
        var stops = input.settings.favorites
        if let f = input.focus, !stops.contains(where: { $0.id == f.id }) {
            if let i = stops.firstIndex(where: { $0.kind == .rail }) { stops[i] = f } else { stops.insert(f, at: 0) }
        }
        return stops.compactMap { s in
            input.snapshot.boards[s.id] ?? (s.id == input.focus?.id ? StopBoard(stop: s, departures: [], fetchedAt: now) : nil)
        }
    }
    private func alertList(_ all: [ServiceAlert], _ n: Int, _ theme: Theme, _ unit: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: unit * 0.8) {
            ForEach(all.prefix(n)) { AlertRow($0, theme: theme, size: unit * 0.88) }
            if all.count > n {
                Text("\(all.count - n) more alert\(all.count - n == 1 ? "" : "s") in MetroDesk").font(.transit(unit * 0.75)).foregroundStyle(theme.secondary)
            }
        }
    }

    @ViewBuilder private func panel(_ now: Date, _ theme: Theme, _ w: CGFloat, _ m: CGFloat) -> some View {
        let s = input.settings, unit = w / 26
        let room = size.height - input.safe.top - input.safe.bottom - m * 2
        let rowHeight = unit * 1.95
        let boards = self.boards(now)
        let lines = Set(boards.flatMap { $0.departures.map(\.line) })
        let relevant = input.snapshot.alerts(relevantTo: lines)
        let alerts = s.wallpaper.showAlerts ? relevant + input.snapshot.alerts.filter { $0.category == .rail && !relevant.contains($0) } : []
        let nearbyRoom = input.snapshot.walks == nil ? 0 : unit * 4
        let alertRoom = nearbyRoom + alerts.prefix(2).reduce(0) { $0 + AlertRow.height($1, size: unit * 0.88, width: w) + unit }
        let perBoard = max(2, min(6, Int((room - unit * 9 - alertRoom) / CGFloat(max(1, min(boards.count, 3))) / rowHeight) - 2))
        VStack(alignment: .leading, spacing: unit * 1.3) {
            VStack(alignment: .leading, spacing: unit * 0.5) {
                BoardText(Self.clock(now), size: unit * 4.6, theme: theme)
                Text(now.formatted(.dateTime.weekday(.wide).month(.wide).day())).font(.transit(unit * 0.95)).foregroundStyle(theme.secondary)
            }
            if let c = input.commute {
                Text(c.state == .leaveNow ? "Leave now for the \(c.departure.arrival.formatted(date: .omitted, time: .shortened)) to \(c.departure.destination)"
                     : "Leave at \(c.leaveAt.formatted(date: .omitted, time: .shortened)) for \(c.departure.destination)")
                    .font(.transit(unit * 0.95, .semibold)).foregroundStyle(c.state == .leaveNow ? theme.warning : theme.primary).lineLimit(2)
            }
            ForEach(boards.prefix(3), id: \.stop.id) { b in
                VStack(alignment: .leading, spacing: unit * 0.65) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(b.stop.name).font(.transit(unit * 1.15, .bold)).foregroundStyle(theme.primary).lineLimit(1)
                        if let walk = input.snapshot.walk(to: b.stop) {
                            Label(walk.shortLabel, systemImage: "figure.walk").font(.transit(unit * 0.85)).foregroundStyle(theme.accent).fixedSize()
                        }
                        Spacer()
                        FreshnessLabel(snapshot: input.snapshot, freshness: input.snapshot.boardFreshness(b.stop, now: now), theme: theme, size: unit * 0.72)
                    }
                    let list = Array(b.upcoming(at: now).prefix(perBoard))
                    if list.isEmpty {
                        Text("No departures listed").font(.transit(unit)).foregroundStyle(theme.secondary)
                    }
                    ForEach(list) { DepartureRow($0, now: now, size: unit * 1.3, theme: theme, width: w) }
                }
            }
            let nearby = (input.snapshot.walks ?? []).filter { w in w.stop.kind == .rail && w.isWalkable && !boards.contains { $0.stop.id == w.stop.id } }
            let home = Set(s.favorites.map(\.id))
            let others = nearby.filter { home.contains($0.stop.id) } + nearby.filter { !home.contains($0.stop.id) }
            if !others.isEmpty { NearbyStrip(walks: Array(others.prefix(2)), snapshot: input.snapshot, now: now, theme: theme, size: unit * 0.9) }
            if boards.isEmpty { Text("Waiting for arrivals").font(.transit(unit)).foregroundStyle(theme.secondary) }
            Spacer(minLength: 0)
            if s.wallpaper.showAlerts {
                // Whole alerts only: show fewer when space is short, and say how many are left out.
                ViewThatFits(in: .vertical) {
                    alertList(alerts, 2, theme, unit)
                    alertList(alerts, 1, theme, unit)
                    alertList(alerts, 0, theme, unit)
                }
            }
            if !input.snapshot.isDemo, input.snapshot.freshness(.trains, now: now).isStale {
                Text("Vehicle positions: \(input.snapshot.freshness(.trains, now: now).text)").font(.transit(unit * 0.72)).foregroundStyle(theme.warning)
            }
        }
        .frame(width: w, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .animation(.easeInOut(duration: 0.5), value: input.snapshot.feeds)
    }
}
