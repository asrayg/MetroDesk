import Foundation
import MetroCore

// Regenerates the bundled demo map from WMATA GTFS archives, using the same parsers as the app.
// usage: netgen <rail-gtfs-static.zip> <bus-gtfs-static.zip> <output directory>
let args = CommandLine.arguments
guard args.count == 4 else { print("usage: netgen rail.zip bus.zip outdir"); exit(2) }
let out = URL(fileURLWithPath: args[3])
let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
func write<T: Encodable>(_ v: T, _ name: String) throws {
    let d = try encoder.encode(v)
    try d.write(to: out.appendingPathComponent(name))
    print(name, d.count, "bytes")
}
let rail = try GTFSStatic.railNetwork(ZipArchive(Data(contentsOf: URL(fileURLWithPath: args[1]))))
for p in rail.patterns { print(p.line.name, p.headsign, p.stationIDs.count, "stations", Int(p.path.length), "m", p.path.points.count, "pts") }
try write(rail, "network.json")
let routes: Set<String> = ["A58", "F62", "A76", "D60", "D20", "D30", "C81", "F20", "A11", "M42"]
let busZip = try ZipArchive(Data(contentsOf: URL(fileURLWithPath: args[2])))
let bus = try GTFSStatic.busNetwork(busZip, stopRoutes: GTFSStatic.stopRoutes(busZip, routes: routes), onlyRoutes: routes)
print(bus.routes.count, "bus routes", bus.stops.count, "stops")
try write(bus, "bus.json")
