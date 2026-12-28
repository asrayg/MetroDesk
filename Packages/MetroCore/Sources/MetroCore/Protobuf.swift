import Foundation

public enum FeedError: Error, Equatable { case malformed(String) }

/// Minimal protobuf wire-format reader; enough for GTFS-Realtime without a dependency.
struct ProtoReader {
    enum Value { case varint(UInt64), fixed64(UInt64), bytes(ArraySlice<UInt8>), fixed32(UInt32) }
    private var data: ArraySlice<UInt8>
    init(_ data: ArraySlice<UInt8>) { self.data = data }

    private mutating func varint() throws -> UInt64 {
        var result: UInt64 = 0, shift: UInt64 = 0
        while let b = data.popFirst() {
            result |= UInt64(b & 0x7f) << shift
            if b < 0x80 { return result }
            shift += 7
            if shift > 63 { break }
        }
        throw FeedError.malformed("varint")
    }
    private mutating func take(_ n: UInt64) throws -> ArraySlice<UInt8> {
        guard n <= UInt64(data.count) else { throw FeedError.malformed("truncated field") }
        let s = data.prefix(Int(n))
        data = data.dropFirst(Int(n))
        return s
    }
    mutating func next() throws -> (field: Int, value: Value)? {
        guard !data.isEmpty else { return nil }
        let key = try varint()
        let field = Int(key >> 3)
        switch key & 7 {
        case 0: return (field, .varint(try varint()))
        case 1: return (field, .fixed64(try take(8).reversed().reduce(0) { $0 << 8 | UInt64($1) }))
        case 2: return (field, .bytes(try take(try varint())))
        case 5: return (field, .fixed32(try take(4).reversed().reduce(0) { $0 << 8 | UInt32($1) }))
        default: throw FeedError.malformed("wire type")
        }
    }
    static func each(_ data: ArraySlice<UInt8>, _ body: (Int, Value) throws -> Void) throws {
        var r = ProtoReader(data)
        while let (f, v) = try r.next() { try body(f, v) }
    }
}

extension ProtoReader.Value {
    var string: String? { if case .bytes(let b) = self { String(decoding: b, as: UTF8.self) } else { nil } }
    var message: ArraySlice<UInt8>? { if case .bytes(let b) = self { b } else { nil } }
    var uint: UInt64? { if case .varint(let v) = self { v } else { nil } }
    var float: Double? { if case .fixed32(let v) = self { Double(Float(bitPattern: v)) } else { nil } }
}

public struct GTFSRealtime: Sendable {
    public struct VehiclePosition: Sendable, Equatable {
        public var vehicleID = "", tripID = "", routeID = "", label = ""
        public var coordinate: Coordinate?
        public var timestamp: Date?
        public var stopID: String?
    }
    public struct StopTime: Sendable, Equatable {
        public var stopID = ""
        public var arrival: Date?
        public var departure: Date?
    }
    public struct TripUpdate: Sendable, Equatable {
        public var tripID = "", routeID = "", vehicleID = ""
        public var stops: [StopTime] = []
    }
    public struct Alert: Sendable, Equatable {
        public var id = "", header = "", description = ""
        public var routes: [String] = []
        public var start: Date?
    }
    public var timestamp: Date?
    public var vehicles: [VehiclePosition] = []
    public var tripUpdates: [TripUpdate] = []
    public var alerts: [Alert] = []

    public init(_ data: Data) throws {
        try ProtoReader.each(Array(data)[...]) { f, v in
            if f == 1, let m = v.message {
                try ProtoReader.each(m) { f, v in if f == 3, let t = v.uint { timestamp = Self.date(t) } }
            } else if f == 2, let m = v.message { try entity(m) }
        }
    }
    static func date(_ t: UInt64) -> Date? { t > 0 && t < 10_000_000_000 ? Date(timeIntervalSince1970: Double(t)) : nil }

    private mutating func entity(_ m: ArraySlice<UInt8>) throws {
        var id = ""
        try ProtoReader.each(m) { f, v in
            switch f {
            case 1: id = v.string ?? ""
            case 3: if let m = v.message { tripUpdates.append(try Self.trip(m)) }
            case 4: if let m = v.message { vehicles.append(try Self.vehicle(m)) }
            case 5: if let m = v.message { var a = try Self.alert(m); a.id = id; alerts.append(a) }
            default: break
            }
        }
    }
    private static func descriptor(_ m: ArraySlice<UInt8>) throws -> (trip: String, route: String) {
        var out = (trip: "", route: "")
        try ProtoReader.each(m) { f, v in
            if f == 1 { out.trip = v.string ?? "" } else if f == 5 { out.route = v.string ?? "" }
        }
        return out
    }
    private static func vehicle(_ m: ArraySlice<UInt8>) throws -> VehiclePosition {
        var p = VehiclePosition()
        try ProtoReader.each(m) { f, v in
            switch f {
            case 1: if let m = v.message { let d = try descriptor(m); p.tripID = d.trip; p.routeID = d.route }
            case 2:
                var lat: Double?, lon: Double?
                if let m = v.message {
                    try ProtoReader.each(m) { f, v in if f == 1 { lat = v.float } else if f == 2 { lon = v.float } }
                }
                if let lat, let lon { p.coordinate = Coordinate(lat: lat, lon: lon) }
            case 5: p.timestamp = v.uint.flatMap(date)
            case 7: p.stopID = v.string
            case 8:
                if let m = v.message {
                    try ProtoReader.each(m) { f, v in
                        if f == 1 { p.vehicleID = v.string ?? "" } else if f == 2 { p.label = v.string ?? "" }
                    }
                }
            default: break
            }
        }
        return p
    }
    private static func trip(_ m: ArraySlice<UInt8>) throws -> TripUpdate {
        var t = TripUpdate()
        func time(_ m: ArraySlice<UInt8>) throws -> Date? {
            var d: Date?
            try ProtoReader.each(m) { f, v in if f == 2 { d = v.uint.flatMap(date) } }
            return d
        }
        try ProtoReader.each(m) { f, v in
            guard let m = v.message else { return }
            if f == 1 { let d = try descriptor(m); t.tripID = d.trip; t.routeID = d.route }
            if f == 3 { try ProtoReader.each(m) { f, v in if f == 1 { t.vehicleID = v.string ?? "" } } }
            if f == 2 {
                var s = StopTime()
                try ProtoReader.each(m) { f, v in
                    if f == 4 { s.stopID = v.string ?? "" }
                    if f == 2, let m = v.message { s.arrival = try time(m) }
                    if f == 3, let m = v.message { s.departure = try time(m) }
                }
                t.stops.append(s)
            }
        }
        return t
    }
    private static func alert(_ m: ArraySlice<UInt8>) throws -> Alert {
        var a = Alert()
        func text(_ m: ArraySlice<UInt8>) throws -> String {
            var out = ""
            try ProtoReader.each(m) { f, v in
                if f == 1, let t = v.message {
                    try ProtoReader.each(t) { f, v in if f == 1, out.isEmpty { out = v.string ?? "" } }
                }
            }
            return out
        }
        try ProtoReader.each(m) { f, v in
            guard let m = v.message else { return }
            switch f {
            case 1: try ProtoReader.each(m) { f, v in if f == 1 { a.start = v.uint.flatMap(date) } }
            case 5: try ProtoReader.each(m) { f, v in if f == 2, let r = v.string { a.routes.append(r) } }
            case 10: a.header = try text(m)
            case 11: a.description = try text(m)
            default: break
            }
        }
        return a
    }
}
