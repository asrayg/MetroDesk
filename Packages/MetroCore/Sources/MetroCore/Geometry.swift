import Foundation

public struct Coordinate: Hashable, Sendable, Codable {
    public var lat: Double
    public var lon: Double
    public init(lat: Double, lon: Double) { self.lat = lat; self.lon = lon }

    public var isPlausibleForDC: Bool { (38.2...39.7).contains(lat) && (-78.2 ... -76.2).contains(lon) }

    /// Great-circle distance in metres.
    public func distance(to other: Coordinate) -> Double {
        let r = 6_371_000.0, d = Double.pi / 180
        let dLat = (other.lat - lat) * d, dLon = (other.lon - lon) * d
        let a = sin(dLat / 2) * sin(dLat / 2) + cos(lat * d) * cos(other.lat * d) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(a)))
    }

    public func interpolated(to other: Coordinate, fraction f: Double) -> Coordinate {
        Coordinate(lat: lat + (other.lat - lat) * f, lon: lon + (other.lon - lon) * f)
    }
}

/// A path with cumulative distances. Serialised with the encoded-polyline algorithm (1e-5 degrees).
public struct Polyline: Hashable, Sendable, Codable {
    public let points: [Coordinate]
    public let cumulative: [Double]
    public var length: Double { cumulative.last ?? 0 }

    public init(_ points: [Coordinate]) {
        self.points = points
        var total = 0.0
        var acc: [Double] = []
        acc.reserveCapacity(points.count)
        for i in points.indices {
            if i > 0 { total += points[i - 1].distance(to: points[i]) }
            acc.append(total)
        }
        cumulative = acc
    }

    public func point(at distance: Double) -> Coordinate? {
        guard let first = points.first, let last = points.last else { return nil }
        if distance <= 0 { return first }
        if distance >= length { return last }
        var lo = 0, hi = cumulative.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if cumulative[mid] <= distance { lo = mid } else { hi = mid }
        }
        let span = cumulative[hi] - cumulative[lo]
        return points[lo].interpolated(to: points[hi], fraction: span > 0 ? (distance - cumulative[lo]) / span : 0)
    }

    /// Nearest position on the path: distance along it, and how far off it the coordinate is.
    public func project(_ c: Coordinate) -> (along: Double, offset: Double)? {
        guard let first = points.first else { return nil }
        var best = (along: 0.0, offset: first.distance(to: c))
        let kx = cos(c.lat * .pi / 180)
        for i in points.indices.dropFirst() {
            let a = points[i - 1], b = points[i]
            let bx = (b.lon - a.lon) * kx, by = b.lat - a.lat
            let px = (c.lon - a.lon) * kx, py = c.lat - a.lat
            let len2 = bx * bx + by * by
            let t = len2 > 0 ? max(0, min(1, (px * bx + py * by) / len2)) : 0
            let off = a.interpolated(to: b, fraction: t).distance(to: c)
            if off < best.offset { best = (cumulative[i - 1] + (cumulative[i] - cumulative[i - 1]) * t, off) }
        }
        return best
    }

    public func slice(from: Double, to: Double) -> [Coordinate] {
        let lo = min(from, to), hi = max(from, to)
        guard let start = point(at: lo), let end = point(at: hi) else { return [] }
        var out = [start]
        for i in points.indices where cumulative[i] > lo && cumulative[i] < hi { out.append(points[i]) }
        out.append(end)
        return from <= to ? out : out.reversed()
    }

    /// Douglas–Peucker simplification.
    public func simplified(toleranceMeters tol: Double) -> Polyline {
        guard points.count > 2 else { return self }
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true; keep[points.count - 1] = true
        var stack = [(0, points.count - 1)]
        while let (a, b) = stack.popLast() {
            guard b - a > 1 else { continue }
            let kx = cos(points[a].lat * .pi / 180) * 111_320, ky = 111_320.0
            let bx = (points[b].lon - points[a].lon) * kx, by = (points[b].lat - points[a].lat) * ky
            let len2 = bx * bx + by * by
            var worst = 0.0, index = a
            for i in (a + 1)..<b {
                let px = (points[i].lon - points[a].lon) * kx, py = (points[i].lat - points[a].lat) * ky
                let t = len2 > 0 ? max(0, min(1, (px * bx + py * by) / len2)) : 0
                let d = hypot(px - bx * t, py - by * t)
                if d > worst { worst = d; index = i }
            }
            if worst > tol { keep[index] = true; stack.append((a, index)); stack.append((index, b)) }
        }
        return Polyline(points.indices.filter { keep[$0] }.map { points[$0] })
    }

    // MARK: Encoding

    public init(from decoder: Decoder) throws {
        self.init(Self.decode(try decoder.singleValueContainer().decode(String.self)))
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(encoded)
    }

    public var encoded: String {
        var out: [UInt8] = []
        var prevLat = 0, prevLon = 0
        func put(_ v: Int) {
            var x = v < 0 ? ~(v << 1) : v << 1
            while x >= 0x20 { out.append(UInt8((0x20 | (x & 0x1f)) + 63)); x >>= 5 }
            out.append(UInt8(x + 63))
        }
        for p in points {
            let lat = Int((p.lat * 1e5).rounded()), lon = Int((p.lon * 1e5).rounded())
            put(lat - prevLat); put(lon - prevLon)
            prevLat = lat; prevLon = lon
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func decode(_ s: String) -> [Coordinate] {
        let b = Array(s.utf8)
        var i = 0, lat = 0, lon = 0
        var out: [Coordinate] = []
        func next() -> Int? {
            var result = 0, shift = 0
            while i < b.count, shift < 60 {
                let v = Int(b[i]) - 63
                i += 1
                result |= (v & 0x1f) << shift
                shift += 5
                if v < 0x20 { return result & 1 == 1 ? ~(result >> 1) : result >> 1 }
            }
            return nil
        }
        while i < b.count {
            guard let a = next(), let o = next() else { break }
            lat += a; lon += o
            out.append(Coordinate(lat: Double(lat) / 1e5, lon: Double(lon) / 1e5))
        }
        return out
    }
}
