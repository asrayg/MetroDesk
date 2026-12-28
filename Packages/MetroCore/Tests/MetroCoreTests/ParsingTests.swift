import XCTest
@testable import MetroCore

/// Hand-built payloads in WMATA's documented shapes. No captured API data is stored in the repository.
enum Wire {
    static func varint(_ v: UInt64) -> [UInt8] {
        var v = v, out: [UInt8] = []
        while v >= 0x80 { out.append(UInt8(v & 0x7f) | 0x80); v >>= 7 }
        return out + [UInt8(v)]
    }
    static func int(_ f: Int, _ v: UInt64) -> [UInt8] { varint(UInt64(f << 3)) + varint(v) }
    static func msg(_ f: Int, _ b: [UInt8]) -> [UInt8] { varint(UInt64(f << 3 | 2)) + varint(UInt64(b.count)) + b }
    static func str(_ f: Int, _ s: String) -> [UInt8] { msg(f, Array(s.utf8)) }
    static func float(_ f: Int, _ v: Float) -> [UInt8] {
        varint(UInt64(f << 3 | 5)) + withUnsafeBytes(of: v.bitPattern.littleEndian) { Array($0) }
    }
    static func vehicle(id: String, route: String, lat: Float, lon: Float, at: UInt64) -> [UInt8] {
        msg(2, str(1, "e") + msg(4, msg(1, str(1, "trip") + str(5, route)) + msg(2, float(1, lat) + float(2, lon)) + int(5, at) + msg(8, str(1, id))))
    }
    /// Stored (uncompressed) ZIP.
    static func zip(_ files: [(String, String)]) -> Data {
        func le(_ v: Int, _ n: Int) -> [UInt8] { (0..<n).map { UInt8(v >> (8 * $0) & 0xff) } }
        var body: [UInt8] = [], dir: [UInt8] = []
        for (name, text) in files {
            let n = Array(name.utf8), d = Array(text.utf8), off = body.count
            body += le(0x0403_4b50, 4) + le(20, 2) + le(0, 2) + le(0, 2) + le(0, 4) + le(0, 4) + le(d.count, 4) + le(d.count, 4) + le(n.count, 2) + le(0, 2) + n + d
            dir += le(0x0201_4b50, 4) + le(20, 2) + le(20, 2) + le(0, 2) + le(0, 2) + le(0, 4) + le(0, 4) + le(d.count, 4) + le(d.count, 4) + le(n.count, 2) + le(0, 12) + le(off, 4) + n
        }
        return Data(body + dir + le(0x0605_4b50, 4) + le(0, 4) + le(files.count, 2) + le(files.count, 2) + le(dir.count, 4) + le(body.count, 4) + le(0, 2))
    }
}

final class ParsingTests: XCTestCase {
    func testRealtimeVehicle() throws {
        let feed = try GTFSRealtime(Data(Wire.msg(1, Wire.int(3, 1_800_000_000)) + Wire.vehicle(id: "442", route: "GREEN", lat: 38.85, lon: -76.95, at: 1_800_000_001)))
        XCTAssertEqual(feed.timestamp, Date(timeIntervalSince1970: 1_800_000_000))
        let v = try XCTUnwrap(feed.vehicles.first)
        XCTAssertEqual(v.vehicleID, "442"); XCTAssertEqual(v.routeID, "GREEN")
        XCTAssertEqual(try XCTUnwrap(v.coordinate).lat, 38.85, accuracy: 1e-4)
    }
    func testRealtimeAlertAndTripUpdate() throws {
        func text(_ s: String) -> [UInt8] { Wire.msg(1, Wire.str(1, s) + Wire.str(2, "en")) }
        let alert = Wire.msg(2, Wire.str(1, "a1") + Wire.msg(5, Wire.msg(5, Wire.str(2, "D60")) + Wire.msg(10, text("Detour")) + Wire.msg(11, text("Long text"))))
        let trip = Wire.msg(2, Wire.str(1, "t") + Wire.msg(3, Wire.msg(1, Wire.str(1, "T1") + Wire.str(5, "RED")) + Wire.msg(2, Wire.str(4, "PF_A15_C") + Wire.msg(2, Wire.int(2, 1_800_000_060)))))
        let feed = try GTFSRealtime(Data(alert + trip))
        XCTAssertEqual(feed.alerts, [.init(id: "a1", header: "Detour", description: "Long text", routes: ["D60"], start: nil)])
        XCTAssertEqual(feed.tripUpdates.first?.stops.first?.arrival, Date(timeIntervalSince1970: 1_800_000_060))
    }
    func testCorruptRealtimeThrowsInsteadOfCrashing() {
        let good = Wire.vehicle(id: "1", route: "RED", lat: 38.9, lon: -77, at: 1_800_000_000)
        for n in 1..<good.count { XCTAssertThrowsError(try GTFSRealtime(Data(good.prefix(n)))) }
        XCTAssertThrowsError(try GTFSRealtime(Data([UInt8](repeating: 0xff, count: 40))))
        XCTAssertThrowsError(try GTFSRealtime(Data("{\"statusCode\": 500}".utf8)))
    }
    func testCSVQuotesBOMAndMissingColumns() throws {
        var rows: [[String]] = []
        try CSV.forEach(Data("\u{FEFF}id,name,x\r\n1,\"Rosslyn, \"\"North\"\"\",5\r\n\r\n2,,7".utf8), columns: ["name", "id", "nope"]) { rows.append([$0[0], $0[1], $0[2]]) }
        XCTAssertEqual(rows, [["Rosslyn, \"North\"", "1", ""], ["", "2", ""]])
    }
    func testZipRoundTripAndGarbage() throws {
        XCTAssertEqual(try ZipArchive(Wire.zip([("a.txt", "hello"), ("b.txt", "x")])).contents(of: "a.txt"), Data("hello".utf8))
        XCTAssertThrowsError(try ZipArchive(Data("not a zip at all, just some text".utf8)))
        XCTAssertThrowsError(try ZipArchive(Wire.zip([("a.txt", "hello")])).contents(of: "missing.txt"))
    }
    func testDeflatedZipFromSystemTool() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let text = String(repeating: "stop,1,2,3\n", count: 5000)
        try Data(text.utf8).write(to: dir.appendingPathComponent("big.txt"))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zip"); p.arguments = ["-q", "o.zip", "big.txt"]; p.currentDirectoryURL = dir
        try p.run(); p.waitUntilExit()
        XCTAssertEqual(try ZipArchive(Data(contentsOf: dir.appendingPathComponent("o.zip"))).contents(of: "big.txt"), Data(text.utf8))
    }
    func testRailNetworkDropsShortTurns() throws {
        let zip = try ZipArchive(Wire.zip([
            ("feed_info.txt", "feed_start_date,feed_end_date\n20260101,20260201"),
            ("trips.txt", "route_id,trip_id,trip_headsign,direction_id,shape_id\nRED,t1,Far,0,s1\nRED,t2,Mid,0,s1\nRED,t3,Back,1,s1"),
            ("stops.txt", "stop_id,stop_name,stop_lat,stop_lon,location_type,parent_station\nSTN_A,Aye,38.9,-77.0,1,\nSTN_B,Bee,38.91,-77.0,1,\nSTN_C,Sea,38.92,-77.0,1,\nPF_A,,,,0,STN_A\nPF_B,,,,0,STN_B\nPF_C,,,,0,STN_C"),
            ("stop_times.txt", "trip_id,stop_id,stop_sequence\nt1,PF_C,3\nt1,PF_A,1\nt1,PF_B,2\nt2,PF_A,1\nt2,PF_B,2"),
            ("shapes.txt", "shape_id,shape_pt_lat,shape_pt_lon,shape_pt_sequence\ns1,38.92,-77.0,2\ns1,38.9,-77.0,1"),
        ]))
        let n = try GTFSStatic.railNetwork(zip)
        XCTAssertEqual(n.patterns.map(\.stationIDs), [["A", "B", "C"]])
        XCTAssertEqual(n.patterns[0].stationDistances[1], 1112, accuracy: 5)
        XCTAssertEqual(n.feedEnd, "20260201")
    }
    func testBundledNetworkIsComplete() {
        let n = TransitNetwork.bundled
        XCTAssertEqual(Set(n.patterns.map(\.line)), Set(RailLine.allCases))
        XCTAssertEqual(n.stations.count, 98)
        XCTAssertEqual(n.station(code: "C05")?.name, "Rosslyn")
        XCTAssertEqual(n.station(code: "C01")?.id, "A01_C01")
        XCTAssertEqual(Set(n.station(code: "C05")!.lines), [.blue, .orange, .silver])
        for p in n.patterns { XCTAssertEqual(p.stationDistances, p.stationDistances.sorted(), "\(p.line) stations out of order") }
        XCTAssertFalse(BusNetwork.bundled.routes.isEmpty)
    }
    func testPolylineCodecAndProjection() throws {
        let p = Polyline([.init(lat: 38.9, lon: -77.1), .init(lat: 38.9, lon: -77.0), .init(lat: 38.95, lon: -77.0)])
        XCTAssertEqual(try JSONDecoder().decode([Polyline].self, from: JSONEncoder().encode([p]))[0].points, p.points)
        let hit = try XCTUnwrap(p.project(.init(lat: 38.901, lon: -77.05)))
        XCTAssertEqual(hit.along, p.cumulative[1] / 2, accuracy: 5)
        XCTAssertEqual(hit.offset, 111, accuracy: 2)
    }
}
