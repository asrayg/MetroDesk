import MetroCore
import SwiftUI

/// Maps coordinates to a canvas. Geographic mode is Web Mercator, so it lines up with MapKit imagery;
/// diagram mode compresses distance from downtown so the dense core gets more room.
public struct MapProjection: Equatable, Sendable {
    static let center = Coordinate(lat: 38.8973, lon: -77.0282)
    public let style: MapStyle
    public let size: CGSize
    private let scale: Double, midX: Double, midY: Double

    static func world(_ c: Coordinate, _ style: MapStyle) -> (x: Double, y: Double) {
        func mercator(_ c: Coordinate) -> (Double, Double) {
            let s = sin(c.lat * .pi / 180)
            return ((c.lon + 180) / 360, 0.5 - log((1 + s) / (1 - s)) / (4 * .pi))
        }
        let (x, y) = mercator(c)
        guard style == .diagram else { return (x, y) }
        let (cx, cy) = mercator(center)
        let dx = (x - cx) * 1e4, dy = (y - cy) * 1e4, r = hypot(dx, dy)
        let k = r > 0 ? pow(r + 0.25, 0.62) / (r + 0.25) : 0
        return (dx * k, dy * k)
    }

    /// Fits `bounds` inside `frame`, a sub-rectangle of the canvas.
    public init(style: MapStyle, bounds: [Coordinate], size: CGSize, frame: CGRect) {
        let pts = bounds.map { Self.world($0, style) }
        let minX = pts.map(\.x).min() ?? 0, maxX = pts.map(\.x).max() ?? 1
        let minY = pts.map(\.y).min() ?? 0, maxY = pts.map(\.y).max() ?? 1
        let s = min(Double(frame.width) / max(maxX - minX, 1e-9), Double(frame.height) / max(maxY - minY, 1e-9))
        self.style = style; self.size = size; scale = s
        midX = (minX + maxX) / 2 - Double(frame.midX) / s
        midY = (minY + maxY) / 2 - Double(frame.midY) / s
    }
    public func point(_ c: Coordinate) -> CGPoint {
        let w = Self.world(c, style)
        return CGPoint(x: (w.x - midX) * scale, y: (w.y - midY) * scale)
    }
    /// Normalised Web Mercator rectangle (0...1) covered by the canvas, for the MapKit backdrop.
    public var mercatorRect: CGRect? {
        style == .geographic ? CGRect(x: midX, y: midY, width: Double(size.width) / scale, height: Double(size.height) / scale) : nil
    }

    public static func bounds(_ extent: MapExtent, network: TransitNetwork, favorite: Coordinate?) -> [Coordinate] {
        func box(_ c: Coordinate, _ dLat: Double, _ dLon: Double) -> [Coordinate] {
            [Coordinate(lat: c.lat - dLat, lon: c.lon - dLon), Coordinate(lat: c.lat + dLat, lon: c.lon + dLon)]
        }
        switch extent {
        case .system: return network.stations.map(\.coordinate)
        case .core: return box(center, 0.045, 0.06)
        case .favorite: return box(favorite ?? center, 0.03, 0.04)
        }
    }
}

/// Glides vehicles between their last two *received* positions, and stops there. Never extrapolates.
public struct VehicleMotion: Equatable, Sendable {
    public private(set) var vehicles: [Vehicle] = []
    private var from: [String: Coordinate] = [:]
    public private(set) var start = Date.distantPast
    public static let duration: TimeInterval = 8
    public init() {}

    public mutating func update(_ next: [Vehicle], now: Date) {
        guard next != vehicles else { return }
        var origins: [String: Coordinate] = [:]
        for (v, c) in positions(at: now) { origins[v.id] = c }
        from = origins.filter { id, _ in next.contains { $0.id == id } }
        vehicles = next
        start = now
    }
    public func only(_ kind: TransitKind) -> VehicleMotion {
        var m = self
        m.vehicles = vehicles.filter { $0.kind == kind }
        return m
    }
    /// The train drawn closest to `point`, if one is within reach of a click.
    public func train(at point: CGPoint, projection: MapProjection, now: Date, reach: CGFloat = 20) -> Vehicle? {
        positions(at: now).filter { $0.0.kind == .rail }
            .map { v, c in let p = projection.point(c); return (v, hypot(p.x - point.x, p.y - point.y)) }
            .filter { $0.1 <= reach }.min { $0.1 < $1.1 }?.0
    }
    public func isMoving(at now: Date) -> Bool { now.timeIntervalSince(start) < Self.duration }
    public func positions(at now: Date) -> [(Vehicle, Coordinate)] {
        let t = min(1, max(0, now.timeIntervalSince(start) / Self.duration)), e = t * t * (3 - 2 * t)
        return vehicles.map { v in
            // Large jumps are a reassigned id or a gap in reporting, not a trip worth animating.
            guard t < 1, let a = from[v.id], a.distance(to: v.coordinate) < 3000 else { return (v, v.coordinate) }
            return (v, a.interpolated(to: v.coordinate, fraction: e))
        }
    }
}

/// The network itself. Redrawn only when the map or theme changes.
public struct NetworkLayer: View, Equatable {
    let segments: [TrackSegment], stations: [Station], busRoutes: [BusRoute], projection: MapProjection
    let themeID: ThemeID, favorites: Set<String>, lineWidth: CGFloat, labels: Bool, fillsBackground: Bool

    public init(network: TransitNetwork, busRoutes: [BusRoute] = [], projection: MapProjection, themeID: ThemeID,
                favorites: Set<String>, lineWidth: CGFloat, labels: Bool, fillsBackground: Bool = true) {
        segments = network.segments(); stations = network.stations; self.busRoutes = busRoutes; self.projection = projection
        self.themeID = themeID; self.favorites = favorites; self.lineWidth = lineWidth; self.labels = labels; self.fillsBackground = fillsBackground
    }

    /// Shifts a path sideways so lines sharing track run in parallel.
    static func offset(_ pts: [CGPoint], by d: CGFloat) -> [CGPoint] {
        guard d != 0, pts.count > 1 else { return pts }
        return pts.indices.map { i in
            let a = pts[max(0, i - 1)], b = pts[min(pts.count - 1, i + 1)]
            let dx = b.x - a.x, dy = b.y - a.y, len = max(hypot(dx, dy), 0.001)
            return CGPoint(x: pts[i].x - dy / len * d, y: pts[i].y + dx / len * d)
        }
    }

    public var body: some View {
        let theme = Theme.of(themeID)
        Canvas { ctx, size in
            if fillsBackground { ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(theme.background)) }
            for r in busRoutes {
                for p in r.paths {
                    var path = Path()
                    path.addLines(p.points.map(projection.point))
                    ctx.stroke(path, with: .color(theme.secondary.opacity(0.22)), lineWidth: max(0.5, lineWidth * 0.22))
                }
            }
            for s in segments {
                let base = s.points.map(projection.point)
                let gap = lineWidth * 1.15
                for (i, line) in s.lines.enumerated() {
                    var path = Path()
                    path.addLines(Self.offset(base, by: (CGFloat(i) - CGFloat(s.lines.count - 1) / 2) * gap))
                    ctx.stroke(path, with: .color(line.color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                }
            }
            var occupied: [CGRect] = []
            // Track samples and station dots that labels should stay clear of.
            var busy: [CGPoint] = stations.map { projection.point($0.coordinate) }
            for s in segments where labels {
                let pts = s.points.map(projection.point)
                for (a, b) in zip(pts, pts.dropFirst()) {
                    let n = max(1, Int(hypot(b.x - a.x, b.y - a.y) / 5))
                    for i in 0..<n { busy.append(CGPoint(x: a.x + (b.x - a.x) * CGFloat(i) / CGFloat(n), y: a.y + (b.y - a.y) * CGFloat(i) / CGFloat(n))) }
                }
            }
            // Favourites and transfers claim label space first.
            let ordered = stations.sorted { rank($0) > rank($1) }
            for st in ordered {
                let p = projection.point(st.coordinate), fav = favorites.contains(st.id)
                let r = (fav ? 1.5 : st.codes.count > 1 ? 1.15 : 0.62) * lineWidth
                let dot = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
                ctx.fill(dot, with: .color(theme.background))
                ctx.stroke(dot, with: .color(fav ? theme.accent : theme.primary.opacity(0.85)), lineWidth: max(0.8, lineWidth * (fav ? 0.45 : 0.25)))
                guard labels, CGRect(origin: .zero, size: size).insetBy(dx: 4, dy: 4).contains(p) else { continue }
                let text = ctx.resolve(Text(st.shortName).font(.transit(max(8.5, lineWidth * (fav ? 2.9 : 2.2)), fav ? .bold : .regular))
                    .foregroundColor(fav ? theme.accent : theme.primary.opacity(0.72)))
                let m = text.measure(in: CGSize(width: 220, height: 40)), g = r + lineWidth * CGFloat(st.lines.count) * 0.6 + 2
                let q = g * 0.7
                let spots = [CGPoint(x: p.x + g, y: p.y - m.height / 2), CGPoint(x: p.x - g - m.width, y: p.y - m.height / 2),
                             CGPoint(x: p.x + q, y: p.y - q - m.height), CGPoint(x: p.x + q, y: p.y + q),
                             CGPoint(x: p.x - q - m.width, y: p.y - q - m.height), CGPoint(x: p.x - q - m.width, y: p.y + q),
                             CGPoint(x: p.x - m.width / 2, y: p.y - g - m.height), CGPoint(x: p.x - m.width / 2, y: p.y + g)]
                    .map { CGRect(origin: $0, size: m) }.filter { r in CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2).contains(r) && !occupied.contains { $0.intersects(r) } }
                let clear = spots.first { r in let k = r.insetBy(dx: -lineWidth, dy: -lineWidth * 0.5); return !busy.contains { k.contains($0) } }
                // A crowded station goes unlabelled rather than printing over the tracks; favourites always show.
                if let o = (clear ?? (fav ? spots.first : nil))?.origin {
                    occupied.append(CGRect(origin: o, size: m).insetBy(dx: -3, dy: -1))
                    ctx.draw(text, at: o, anchor: .topLeading)
                }
            }
        }
        .accessibilityLabel("Map of the rail network")
    }
    private func rank(_ s: Station) -> Int {
        (favorites.contains(s.id) ? 100 : 0) + s.codes.count * 10 + (segments.filter { $0.from == s.id || $0.to == s.id }.count == 1 ? 5 : 0) + s.lines.count
    }
}

extension Station {
    /// Compact map label: the part before a slash or hyphenated suffix.
    var shortName: String {
        if name.hasSuffix("Airport") { return name.contains("Dulles") ? "Dulles Airport" : "National Airport" }
        let first = name.split(separator: "/").first.map(String.init) ?? name
        return first.count > 16 ? String(first.split(separator: "-").first ?? Substring(first)) : first
    }
}

public enum TrainShape {
    /// A carriage with a pointed nose, facing up before rotation. Trains with no known direction are round.
    public static func path(width w: CGFloat, bearing: Double?, at p: CGPoint) -> Path {
        guard let bearing else { return Path(ellipseIn: CGRect(x: p.x - w * 0.75, y: p.y - w * 0.75, width: w * 1.5, height: w * 1.5)) }
        let h = w * 1.1, r = w * 0.3
        var c = Path()
        c.move(to: CGPoint(x: 0, y: -h - w * 0.35))
        c.addLine(to: CGPoint(x: w / 2, y: -h * 0.45))
        c.addLine(to: CGPoint(x: w / 2, y: h - r))
        c.addQuadCurve(to: CGPoint(x: w / 2 - r, y: h), control: CGPoint(x: w / 2, y: h))
        c.addLine(to: CGPoint(x: -w / 2 + r, y: h))
        c.addQuadCurve(to: CGPoint(x: -w / 2, y: h - r), control: CGPoint(x: -w / 2, y: h))
        c.addLine(to: CGPoint(x: -w / 2, y: -h * 0.45))
        c.closeSubpath()
        return c.applying(CGAffineTransform(rotationAngle: bearing * .pi / 180)).applying(CGAffineTransform(translationX: p.x, y: p.y))
    }
    static func draw(in ctx: GraphicsContext, at p: CGPoint, bearing: Double?, width w: CGFloat, color: Color, estimated: Bool, background: Color) {
        let body = path(width: w, bearing: bearing, at: p), glow = w * 1.9
        ctx.fill(Path(ellipseIn: CGRect(x: p.x - glow, y: p.y - glow, width: glow * 2, height: glow * 2)), with: .color(color.opacity(0.22)))
        ctx.stroke(body, with: .color(background), style: StrokeStyle(lineWidth: w * 0.75, lineJoin: .round))
        ctx.stroke(body, with: .color(.white), style: StrokeStyle(lineWidth: w * 0.4, lineJoin: .round))
        ctx.fill(body, with: .color(estimated ? background : color))
    }
}

public struct VehicleLayer: View {
    let motion: VehicleMotion, projection: MapProjection, themeID: ThemeID, lineWidth: CGFloat, fps: Double
    /// `at` freezes the layer for still rendering.
    let at: Date?
    let selected: String?
    public init(motion: VehicleMotion, projection: MapProjection, themeID: ThemeID, lineWidth: CGFloat, fps: Double = 12, at: Date? = nil, selected: String? = nil) {
        self.selected = selected
        self.motion = motion; self.projection = projection; self.themeID = themeID; self.lineWidth = lineWidth; self.fps = fps; self.at = at
    }
    @State private var settled = false
    public var body: some View {
        if let at { canvas(at) } else {
            // The clock runs only while something is moving, so the layer costs nothing between updates.
            TimelineView(.animation(minimumInterval: 1 / fps, paused: settled)) { t in canvas(t.date) }
                .task(id: motion.start) {
                    settled = false
                    let left = VehicleMotion.duration - Date().timeIntervalSince(motion.start) + 0.2
                    if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1e9)) }
                    if !Task.isCancelled { settled = true }
                }
        }
    }
    private func canvas(_ now: Date) -> some View {
        let theme = Theme.of(themeID)
        return Canvas { ctx, size in
            let area = CGRect(origin: .zero, size: size)
            let all = motion.positions(at: now).map { ($0.0, projection.point($0.1)) }.filter { area.contains($0.1) }
            var buses = Path()
            let b = max(1.1, lineWidth * 0.36)
            for (v, p) in all where v.kind == .bus { buses.addRect(CGRect(x: p.x - b, y: p.y - b, width: b * 2, height: b * 2)) }
            ctx.fill(buses, with: .color(theme.primary.opacity(themeID == .map ? 0.5 : 0.42)))
            // Trains are drawn as carriages pointing the way they are going, well clear of station-dot size.
            for (v, p) in all where v.kind == .rail {
                if v.id == selected {
                    let r = max(5, lineWidth * 2.1) * 2.3
                    ctx.stroke(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)), with: .color(theme.accent), lineWidth: 2.5)
                }
                let color = RailLine(rawValue: v.line)?.color ?? theme.primary
                TrainShape.draw(in: ctx, at: p, bearing: v.bearing, width: max(5, lineWidth * 2.1), color: color,
                                estimated: v.source == .circuitEstimate, background: theme.background)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
