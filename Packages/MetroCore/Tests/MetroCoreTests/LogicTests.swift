import XCTest
@testable import MetroCore
@testable import MetroUI

final class LogicTests: XCTestCase {
    let net = TransitNetwork.bundled
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func train(_ json: String) throws -> DTO.Train { try JSONDecoder().decode(DTO.Train.self, from: Data(json.utf8)) }

    func testRailBoardStatusesAndMissingValues() throws {
        let list = try [
            #"{"Car":"8","DestinationCode":"N12","DestinationName":"Ashburn","Group":"2","Line":"SV","LocationCode":"C05","Min":"BRD"}"#,
            #"{"Car":"-","DestinationCode":null,"DestinationName":"Largo","Group":"1","Line":"BL","LocationCode":"C05","Min":"4"}"#,
            #"{"Car":null,"DestinationName":"Vienna","Group":"2","Line":"OR","LocationCode":"C05","Min":"---"}"#,
            #"{"Car":null,"DestinationName":"No Passenger","Group":"2","Line":"No","LocationCode":"C05","Min":"3"}"#,
        ].map(train)
        let board = try XCTUnwrap(Mapping.railBoards(list, network: net, fetchedAt: now).first { $0.stop.stopID == "C05" })
        XCTAssertEqual(board.departures.map { $0.label(at: now) }, ["BRD", "4"])
        XCTAssertEqual(board.departures[1].destinationCode, "G05")
        XCTAssertEqual(board.departures.map(\.cars), [8, nil])
        XCTAssertEqual(board.departures[1].label(at: now.addingTimeInterval(120)), "2")
        XCTAssertTrue(board.upcoming(at: now.addingTimeInterval(400)).isEmpty, "departed trains must leave the board")
    }
    func testTransferStationMergesBothPlatforms() throws {
        let list = try [#"{"Line":"RD","LocationCode":"A01","Min":"2","Group":"1","DestinationName":"Glenmont"}"#,
                        #"{"Line":"OR","LocationCode":"C01","Min":"1","Group":"1","DestinationName":"Vienna"}"#].map(train)
        let b = try XCTUnwrap(Mapping.railBoards(list, network: net, fetchedAt: now).first { $0.stop.stopID == "A01_C01" })
        XCTAssertEqual(b.departures.map(\.line), ["OR", "RD"])
        XCTAssertEqual(b.byDirection(at: now).count, 2, "same track number on different levels stays separate")
    }

    private var routes: StandardRoutesResponse {
        .init(StandardRoutes: [.init(LineCode: "RD", TrackNum: 1, TrackCircuits: [
            .init(SeqNum: 3, CircuitId: 30, StationCode: "A14"), .init(SeqNum: 1, CircuitId: 10, StationCode: "A15"), .init(SeqNum: 2, CircuitId: 20, StationCode: nil)])])
    }
    func testCircuitInterpolationFollowsTrack() throws {
        let circuits = TrackCircuitsResponse(TrackCircuits: [
            .init(Track: 3, CircuitId: 99, Neighbors: [.init(NeighborType: "Left", CircuitIds: [20])]),
            .init(Track: 3, CircuitId: 500, Neighbors: [.init(NeighborType: "Left", CircuitIds: [501])])])
        let l = CircuitLocator(network: net, routes: routes, circuits: circuits)
        let p = try XCTUnwrap(net.patterns.first { $0.line == .red })
        let mid = try XCTUnwrap(p.path.point(at: (p.stationDistances[0] + p.stationDistances[1]) / 2))
        XCTAssertLessThan(try XCTUnwrap(l.locate(circuit: 20, line: .red)).distance(to: mid), 1)
        XCTAssertEqual(l.locate(circuit: 99, line: nil), l.locate(circuit: 20, line: .red))
        XCTAssertNil(l.locate(circuit: 500, line: nil), "unmapped circuits must never be placed")
    }
    func testTrainsPreferReportedPositionThenCircuitThenNothing() throws {
        func pos(_ id: String, _ circuit: Int, _ line: String?) -> DTO.TrainPosition {
            .init(TrainId: id, CircuitId: circuit, CarCount: 8, DestinationStationCode: "B11", LineCode: line, ServiceType: line == nil ? "Unknown" : "Normal")
        }
        let t = UInt64(now.timeIntervalSince1970)
        let rt = try GTFSRealtime(Data(Wire.vehicle(id: "1", route: "RED", lat: 38.95, lon: -77.0, at: t) + Wire.vehicle(id: "4", route: "RED", lat: 0, lon: 0, at: t)
            + Wire.vehicle(id: "5", route: "RED", lat: 38.95, lon: -77.0, at: t - 1000)))
        let out = Mapping.trains(realtime: rt, positions: [pos("1", 10, "RD"), pos("2", 20, "RD"), pos("3", 777, "RD"), pos("6", 20, nil)],
                                 network: net, locator: CircuitLocator(network: net, routes: routes, circuits: nil), now: now)
        XCTAssertEqual(out.map(\.id), ["rail-1", "rail-2"])
        XCTAssertEqual(out.map(\.source), [.reported, .circuitEstimate])
        XCTAssertEqual(out[0].destination, "Glenmont")
    }
    func testOldBusReportsAreDropped() {
        let stamp = "2026-12-27T16:39:41", at = WMATADate.parse("2026-12-27T16:39:41")!
        XCTAssertEqual(at.timeIntervalSince1970, 1_798_407_581, "Eastern time")
        let b = DTO.BusPosition(VehicleID: "7", Lat: 38.9, Lon: -77, DateTime: stamp, RouteID: "D60")
        XCTAssertEqual(Mapping.buses([b], now: at.addingTimeInterval(60)).count, 1)
        XCTAssertEqual(Mapping.buses([b], now: at.addingTimeInterval(600)).count, 0)
    }

    func testCommuteLeaveTimes() {
        let deps = [3.0, 9, 20].map { Departure(id: "\($0)", kind: .rail, line: "OR", destination: "New Carrollton", destinationCode: "D13", arrival: now.addingTimeInterval($0 * 60)) }
        let o = CommutePlanner.options(board: .init(stop: .rosslyn, departures: deps, fetchedAt: now), walkMinutes: 8, bufferMinutes: 2, now: now)
        XCTAssertEqual(o.map(\.state), [.missed, .leaveNow, .upcoming])
        XCTAssertEqual(o[2].leaveAt, now.addingTimeInterval(600))
        XCTAssertEqual(CommutePlanner.next(o)?.id, "9.0")
    }
    func testCommuteFiltersByReachableDestination() {
        func d(_ line: String, _ code: String) -> Departure { .init(id: line + code, kind: .rail, line: line, destination: code, destinationCode: code, arrival: now.addingTimeInterval(1800)) }
        let board = StopBoard(stop: .rosslyn, departures: [d("OR", "D13"), d("OR", "K08"), d("SV", "G05"), d("SV", "C04"), d("BL", "J03")], fetchedAt: now)
        let smithsonian = net.station(code: "D02")!.ref
        let o = CommutePlanner.options(board: board, walkMinutes: 1, bufferMinutes: 0, destination: smithsonian, network: net, now: now)
        XCTAssertEqual(Set(o.map(\.id)), ["ORD13", "SVG05"], "short-turns and opposite directions don't count")
    }

    func testBudgetSpacingCapAndBackoff() async throws {
        let b = RequestBudget(perSecond: 5, perDay: 3, persistent: false)
        let first = try await b.reserve(now: now), second = try await b.reserve(now: now)
        XCTAssertEqual(first, 0); XCTAssertEqual(second, 0.2, accuracy: 0.001)
        await b.backOff(seconds: 30, now: now)
        do { _ = try await b.reserve(now: now.addingTimeInterval(10)); XCTFail("should back off") } catch { XCTAssertEqual(error as? WMATAError, .rateLimited) }
        _ = try await b.reserve(now: now.addingTimeInterval(31))
        do { _ = try await b.reserve(now: now.addingTimeInterval(40)); XCTFail("should cap") } catch { XCTAssertEqual(error as? WMATAError, .dailyBudget) }
        _ = try await b.reserve(now: now.addingTimeInterval(90_000))
    }
    func testKeyTravelsInHeaderOnly() {
        let r = WMATAClient(budget: RequestBudget(persistent: false)) { "secret" }.request("Bus.svc/json/jStops", ["Lat": "1"], key: "secret")
        XCTAssertEqual(r.value(forHTTPHeaderField: "api_key"), "secret")
        XCTAssertFalse(r.url!.absoluteString.contains("secret"))
        XCTAssertEqual(r.url!.absoluteString, "https://api.wmata.com/Bus.svc/json/jStops?Lat=1")
    }

    func testDemoIsLabelledDeterministicAndConsistent() throws {
        let e = DemoEngine()
        let a = e.snapshot(at: now, favorites: [.rosslyn])
        XCTAssertTrue(a.isDemo)
        XCTAssertTrue(a.vehicles.allSatisfy { $0.source == .simulated })
        XCTAssertEqual(a, e.snapshot(at: now, favorites: [.rosslyn]))
        let dep = try XCTUnwrap(a.boards["rail:C05"]?.departures.first { $0.arrival.timeIntervalSince(now) > 60 })
        let later = e.snapshot(at: dep.arrival, favorites: [])
        XCTAssertTrue(later.vehicles.contains { $0.line == dep.line && $0.coordinate.distance(to: net.station(code: "C05")!.coordinate) < 60 },
                      "a predicted demo train should be at the station when it is due")
    }
    func testFreshness() {
        XCTAssertEqual(Freshness.of(nil, now: now, staleAfter: 60), .never)
        XCTAssertFalse(Freshness.of(now.addingTimeInterval(-59), now: now, staleAfter: 60).isStale)
        XCTAssertEqual(Freshness.of(now.addingTimeInterval(-300), now: now, staleAfter: 60).text, "Stale, 5 min old")
    }
    func testSnapshotAndSettingsPersist() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SharedStore(directory: dir), snap = DemoEngine().snapshot(at: now, favorites: [])
        try store.save(snap, as: "snapshot")
        let back = try XCTUnwrap(store.load(TransitSnapshot.self, "snapshot"))
        XCTAssertEqual(back.boards.count, snap.boards.count)
        XCTAssertNil(store.load(AppSettings.self, "snapshot"))
    }
    func testKeychainRoundTrip() throws {
        let k = KeychainStore(service: "com.asray.metrodesk.tests.\(UUID().uuidString)")
        defer { try? k.delete() }
        XCTAssertNil(try k.read())
        try k.write("one"); try k.write("two")
        XCTAssertEqual(try k.read(), "two")
        try k.delete()
        XCTAssertNil(try k.read())
    }
    func testBundledRootIsGenuineAndDoesNotTrustOtherCertificates() throws {
        let root = try XCTUnwrap(WMATATrust.root, "bundled root missing or altered")
        XCTAssertEqual(SecCertificateCopySubjectSummary(root) as String?, "Sectigo Public Server Authentication Root R46")
        // The root itself is not a certificate for api.wmata.com, so a hostname check must still fail.
        var trust: SecTrust?
        SecTrustCreateWithCertificates(root, SecPolicyCreateSSL(true, "api.wmata.com" as CFString), &trust)
        XCTAssertFalse(WMATATrust.accepts(try XCTUnwrap(trust)))
    }
    func testSettingsFromOlderVersionKeepUserChoices() throws {
        let old = #"{"theme":"map","favorites":[{"kind":"rail","stopID":"A15","name":"Shady Grove"}],"wallpaper":{"enabled":true}}"#
        let s = try XCTUnwrap(AppSettings.decode(Data(old.utf8)))
        XCTAssertEqual(s.theme, .map); XCTAssertEqual(s.primary.stopID, "A15")
        XCTAssertTrue(s.wallpaper.enabled); XCTAssertEqual(s.refresh, .balanced); XCTAssertEqual(s.commute.bufferMinutes, 2)
    }
    func testReminderPicksFirstTrainAfterUsualTimeOnWeekdays() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = WMATADate.eastern
        let monday = WMATADate.parse("2026-12-28T07:50:00")!, sunday = WMATADate.parse("2026-12-27T07:50:00")!
        func options(_ now: Date) -> [CommuteOption] {
            let d = [12.0, 22, 32].map { Departure(id: "\($0)", kind: .rail, line: "OR", destination: "x", arrival: now.addingTimeInterval($0 * 60)) }
            return CommutePlanner.options(board: .init(stop: .rosslyn, departures: d, fetchedAt: now), walkMinutes: 8, bufferMinutes: 2, now: now)
        }
        let c = CommuteSettings()
        XCTAssertEqual(CommutePlanner.reminder(options(monday), leg: .outbound, settings: c, now: monday, calendar: cal)?.id, "22.0")
        XCTAssertNil(CommutePlanner.reminder(options(sunday), leg: .outbound, settings: c, now: sunday, calendar: cal))
        XCTAssertNil(CommutePlanner.reminder(options(monday), leg: .homeward, settings: c, now: monday, calendar: cal))
        XCTAssertEqual(CommuteLeg.current(at: monday, settings: c, calendar: cal), .outbound)
    }
    func testVehiclesGlideOnlyBetweenReceivedPositions() {
        func v(_ lat: Double) -> Vehicle { .init(id: "a", kind: .rail, line: "RD", coordinate: .init(lat: lat, lon: -77), reportedAt: now, source: .reported) }
        var m = VehicleMotion()
        m.update([v(38.90)], now: now)
        XCTAssertEqual(m.positions(at: now)[0].1.lat, 38.90)
        m.update([v(38.91)], now: now.addingTimeInterval(10))
        let mid = m.positions(at: now.addingTimeInterval(10 + VehicleMotion.duration / 2))[0].1.lat
        XCTAssertEqual(mid, 38.905, accuracy: 0.0001)
        XCTAssertEqual(m.positions(at: now.addingTimeInterval(500))[0].1.lat, 38.91, "must hold at the last report, never run on")
        m.update([v(39.20)], now: now.addingTimeInterval(520))
        XCTAssertEqual(m.positions(at: now.addingTimeInterval(520.1))[0].1.lat, 39.20, "implausible jumps are not animated")
    }
    func testRedirectsNeverCarryTheKeyElsewhere() {
        XCTAssertTrue(WMATATrust.allowsRedirect(to: URL(string: "https://api.wmata.com/x")))
        XCTAssertFalse(WMATATrust.allowsRedirect(to: URL(string: "http://api.wmata.com/x")))
        XCTAssertFalse(WMATATrust.allowsRedirect(to: URL(string: "https://api.wmata.com.evil.test/x")))
    }
    func testAbbreviatedDestinationsResolve() {
        XCTAssertEqual(net.station(abbreviation: "NewCrlton", line: .orange)?.id, "D13")
        XCTAssertEqual(net.station(abbreviation: "Shady Grv", line: .red)?.id, "A15")
        XCTAssertEqual(net.station(abbreviation: "Brnch Av", line: .green)?.id, "F11")
        XCTAssertNil(net.station(abbreviation: "NewCrlton", line: .red))
        XCTAssertNil(net.station(abbreviation: "No Passenger", line: .red))
    }
    func testWalksListFavoritesAndNearestStations() {
        let courtHouse = net.station(code: "K01")!
        let w = Walk.candidates(from: courtHouse.coordinate, favorites: [.rosslyn], network: net)
        XCTAssertEqual(w.first?.stop.stopID, "K01")
        XCTAssertEqual(w.filter { $0.stop.stopID == "C05" }.count, 1, "a favorite that is also nearby appears once")
        XCTAssertTrue((20...30).contains(w.first { $0.stop.stopID == "C05" }!.minutes))
        let far = Walk(stop: .rosslyn, meters: 16_093, minutes: 262, isEstimate: true)
        XCTAssertEqual(far.label, "10.0 mi away")
        var s = TransitSnapshot(); s.walks = w
        XCTAssertEqual(s.nearestStation?.stopID, "K01")
    }
    func testHeadingFollowsTrackTowardDestination() throws {
        let c = net.station(code: "A08")!.coordinate // Friendship Heights
        let south = try XCTUnwrap(net.heading(line: .red, at: c, destination: "B11")), north = try XCTUnwrap(net.heading(line: .red, at: c, destination: "A15"))
        XCTAssertTrue((90...270).contains(south), "\(south)")
        XCTAssertTrue(north < 90 || north > 270, "\(north)")
        XCTAssertNil(net.heading(line: .red, at: c, destination: nil))
    }
    func testTrainDistanceFollowsTrack() {
        func train(_ at: String, to: String, line: String = "OR") -> Vehicle {
            Vehicle(id: "rail-7", kind: .rail, line: line, coordinate: net.station(code: at)!.coordinate, destination: net.station(code: to)!.name, reportedAt: now, source: .reported)
        }
        let rosslyn = net.station(code: "C05")!
        var t = GTFSRealtime.TripUpdate(); t.vehicleID = "7"
        var s = GTFSRealtime.StopTime(); s.stopID = "PF_C05_1"; s.arrival = now.addingTimeInterval(240); t.stops = [s]
        // Clarendon to Rosslyn: Court House, then Rosslyn.
        let d = net.distance(of: train("K02", to: "D13"), to: rosslyn, updates: [t], now: now)
        guard case .approaching(let m, let n) = d.status else { return XCTFail("\(d)") }
        XCTAssertEqual(n, 2); XCTAssertTrue((2000...3500).contains(m), "\(m)")
        XCTAssertEqual(d.arrival, s.arrival)
        XCTAssertEqual(net.distance(of: train("K02", to: "K08"), to: rosslyn, now: now).status, .passed)
        XCTAssertEqual(net.distance(of: train("C05", to: "K08"), to: rosslyn, now: now).status, .atStation)
        XCTAssertEqual(net.distance(of: train("A08", to: "A15", line: "RD"), to: rosslyn, now: now).status, .notServed)
        var lost = train("K02", to: "D13"); lost.destination = nil
        XCTAssertEqual(net.distance(of: lost, to: rosslyn, now: now).status, .unknown)
        var last = GTFSRealtime.StopTime(); last.stopID = "PF_D13_1"; t.stops.append(last)
        guard case .approaching(_, 2) = net.distance(of: lost, to: rosslyn, updates: [t], now: now).status else { return XCTFail("trip's last stop should supply the direction") }
    }
    func testRelayRequestsCarryNoKey() {
        let relay = WMATAClient(budget: RequestBudget(persistent: false), server: URL(string: "https://relay.test")) { "secret" }.request("Misc/Validate", key: "secret")
        XCTAssertNil(relay.value(forHTTPHeaderField: "api_key"))
        XCTAssertEqual(relay.url?.host, "relay.test")
        let direct = WMATAClient(budget: RequestBudget(persistent: false)) { "secret" }.request("Misc/Validate", key: "secret")
        XCTAssertEqual(direct.value(forHTTPHeaderField: "api_key"), "secret")
        XCTAssertEqual(direct.url?.host, "api.wmata.com")
    }
    func testClickFindsNearestTrain() {
        let c = net.station(code: "C05")!.coordinate, size = CGSize(width: 400, height: 300)
        let proj = MapProjection(style: .geographic, bounds: MapProjection.bounds(.favorite, network: net, favorite: c), size: size, frame: CGRect(origin: .zero, size: size))
        var m = VehicleMotion()
        m.update([Vehicle(id: "a", kind: .rail, line: "OR", coordinate: c, reportedAt: now, source: .reported)], now: .distantPast)
        let p = proj.point(c)
        XCTAssertEqual(m.train(at: CGPoint(x: p.x + 9, y: p.y), projection: proj, now: now)?.id, "a")
        XCTAssertNil(m.train(at: CGPoint(x: p.x + 60, y: p.y), projection: proj, now: now))
    }
    func testLeaveAdviceUsesWalkingTime() {
        var s = TransitSnapshot()
        let deps = [3.0, 12].map { Departure(id: "\($0)", kind: .rail, line: "OR", destination: "Vienna", arrival: now.addingTimeInterval($0 * 60)) }
        s.boards["rail:C05"] = StopBoard(stop: .rosslyn, departures: deps, fetchedAt: now)
        func content() -> WidgetContent { WidgetContent(snapshot: s, network: net, stop: .rosslyn, themeID: .map, date: now) }
        XCTAssertNil(content().catchable, "no walking time means no advice")
        s.walks = [Walk(stop: .rosslyn, meters: 400, minutes: 6, isEstimate: false)]
        XCTAssertEqual(content().catchable?.id, "12.0")
        XCTAssertEqual(content().leaveText, "Leave in 4 min")
        XCTAssertEqual(content().useful([1.0, 2, 3, 12].map { m in Departure(id: "\(m)", kind: .rail, line: "OR", destination: "", arrival: now.addingTimeInterval(m * 60)) }).count, 4, "only this stop's own missed trains are trimmed")
    }
    func testDestinationShortening() {
        XCTAssertEqual(ShortName.fit("Vienna", 8), "Vienna")
        XCTAssertEqual(ShortName.fit("Downtown Largo", 11), "Largo")
        XCTAssertEqual(ShortName.fit("Franconia-Springfield", 11), "Franconia")
        XCTAssertEqual(ShortName.fit("Shady Grove", 11), "Shady Grove")
    }
    func testIncidentLineParsing() throws {
        let i = try JSONDecoder().decode(DTO.RailIncident.self, from: Data(#"{"IncidentID":"x","Description":"Single  tracking ","LinesAffected":"GR; YL;"}"#.utf8))
        XCTAssertEqual(Mapping.alerts([i])[0].affected, ["GR", "YL"])
        XCTAssertEqual(Mapping.alerts([i])[0].title, "Green, Yellow Lines")
        XCTAssertEqual(Mapping.alerts([i])[0].detail, "Single tracking")
    }
}

/// Opt-in check against the real service: METRODESK_LIVE_KEY=... swift test --filter LiveTests
final class LiveTests: XCTestCase {
    func testLiveFeedsDecodeAndCircuitsAgreeWithReportedPositions() async throws {
        guard let key = ProcessInfo.processInfo.environment["METRODESK_LIVE_KEY"] else { throw XCTSkip("no key") }
        let c = WMATAClient(budget: RequestBudget(perSecond: 0.7, persistent: false)) { key }
        try await c.validate(key: key)
        do { try await c.validate(key: "bogus"); XCTFail("bogus key accepted") } catch { XCTAssertEqual(error as? WMATAError, .invalidKey) }
        let net = TransitNetwork.bundled
        async let sr = c.standardRoutes()
        async let tc = c.trackCircuits()
        let locator = CircuitLocator(network: net, routes: try await sr, circuits: try await tc)
        XCTAssertGreaterThan(locator.mappedCount, 2000)
        async let rt = c.railVehicles()
        async let tp = c.trainPositions()
        let (vehicles, positions) = (try await rt, try await tp)
        let reported = Mapping.trains(realtime: vehicles, positions: positions, network: net, locator: locator, now: Date())
        let estimated = Mapping.trains(realtime: nil, positions: positions, network: net, locator: locator, now: Date())
        let truth = Dictionary(uniqueKeysWithValues: reported.map { ($0.id, $0.coordinate) })
        let errors = estimated.compactMap { v in truth[v.id].map { $0.distance(to: v.coordinate) } }.sorted()
        print("LIVE trains reported=\(reported.count) circuit-estimated=\(estimated.count) median error=\(Int(errors[errors.count / 2]))m p90=\(Int(errors[errors.count * 9 / 10]))m")
        XCTAssertLessThan(errors[errors.count / 2], 500)
        let boards = Mapping.railBoards(try await c.railPredictions(), network: net, fetchedAt: Date())
        print("LIVE stations with departures:", boards.filter { !$0.departures.isEmpty }.count)
        let buses = Mapping.buses(try await c.busPositions(), now: Date()), rtBuses = Mapping.buses(try await c.busVehicles(), now: Date())
        print("LIVE buses json=\(buses.count) gtfs-rt=\(rtBuses.count)")
        let stop = StopRef(kind: .bus, stopID: "6000712", name: "")
        print("LIVE bus board:", Mapping.busBoard(try await c.busPredictions(stopID: "6000712"), stop: stop, fetchedAt: Date()).departures.map { "\($0.line) \($0.destination)" })
        print("LIVE alerts rail=\(Mapping.alerts(try await c.railIncidents()).count) bus=\(Mapping.alerts(try await c.busIncidents()).count) outages=\(Mapping.outages(try await c.outages()).count) stops=\(try await c.busStops().count)")
    }
}
