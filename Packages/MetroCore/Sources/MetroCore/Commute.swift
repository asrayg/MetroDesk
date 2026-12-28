import Foundation

public struct SavedPlace: Codable, Hashable, Sendable, Identifiable {
    public enum Role: String, Codable, CaseIterable, Sendable { case home, work, other }
    public var id: UUID
    public var role: Role
    public var name: String
    public var coordinate: Coordinate?
    /// Station or stop used from this place, and the walk to it.
    public var stop: StopRef
    public var walkMinutes: Int
    public init(id: UUID = UUID(), role: Role, name: String, coordinate: Coordinate? = nil, stop: StopRef, walkMinutes: Int = 8) {
        self.id = id; self.role = role; self.name = name; self.coordinate = coordinate; self.stop = stop; self.walkMinutes = walkMinutes
    }
}

public struct CommuteSettings: Codable, Hashable, Sendable {
    public var enabled = true
    public var bufferMinutes = 2
    public var notify = false
    public var originID: UUID?
    public var destinationID: UUID?
    /// Empty means any line or route.
    public var lines: Set<String> = []
    /// Usual leaving times, minutes after midnight.
    public var outboundMinute = 8 * 60
    public var homewardMinute = 17 * 60 + 30
    public var weekdaysOnly = true
    public init() {}
}

public struct CommuteOption: Hashable, Sendable, Identifiable {
    public enum State: Sendable { case upcoming, leaveNow, missed }
    public let departure: Departure
    public let leaveAt: Date
    public let state: State
    public var id: String { departure.id }
}

public enum CommutePlanner {
    /// Leave time = arrival - walk - buffer. Trains reachable only by eating into the buffer read "leave now".
    public static func options(board: StopBoard, walkMinutes: Int, bufferMinutes: Int, lines: Set<String> = [],
                               destination: StopRef? = nil, network: TransitNetwork? = nil, now: Date) -> [CommuteOption] {
        board.upcoming(at: now).filter { d in
            guard lines.isEmpty || lines.contains(d.line) else { return false }
            guard let destination, destination.kind == .rail, board.stop.kind == .rail, let network,
                  let line = d.railLine, destination.stopID != board.stop.stopID else { return true }
            let end = d.destinationCode ?? network.stations.first { $0.name == d.destination }?.id
            // A transfer trip has no direct train; then every departure stays listed.
            let direct = network.patterns.contains { $0.stationIDs.contains(board.stop.stopID) && $0.stationIDs.contains(destination.stopID) }
            guard direct, let end else { return true }
            return network.serves(line: line, origin: board.stop.stopID, destination: end, target: destination.stopID)
        }.map { d in
            let leave = d.arrival.addingTimeInterval(-Double(walkMinutes + bufferMinutes) * 60)
            let latest = d.arrival.addingTimeInterval(-Double(walkMinutes) * 60)
            return CommuteOption(departure: d, leaveAt: leave, state: now < leave ? .upcoming : now <= latest ? .leaveNow : .missed)
        }
    }
    public static func next(_ options: [CommuteOption]) -> CommuteOption? { options.first { $0.state != .missed } }

    /// Straight-line distance with a street-grid allowance at 80 m/min.
    public static func walkEstimate(meters: Double) -> Int { max(1, Int((meters * 1.3 / 80).rounded(.up))) }
}

public enum CommuteLeg: String, Hashable, Sendable {
    case outbound, homeward
    /// The day flips from "to work" to "to home" halfway between the two usual departure times.
    public static func current(at now: Date, settings: CommuteSettings, calendar: Calendar = .current) -> CommuteLeg {
        let c = calendar.dateComponents([.hour, .minute], from: now)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0) < (settings.outboundMinute + settings.homewardMinute) / 2 ? .outbound : .homeward
    }
}

extension CommutePlanner {
    /// The first train or bus that can be left for at or after the usual time. nil outside a window around it.
    public static func reminder(_ options: [CommuteOption], leg: CommuteLeg, settings: CommuteSettings, now: Date, calendar: Calendar = .current) -> CommuteOption? {
        if settings.weekdaysOnly, calendar.isDateInWeekend(now) { return nil }
        let minute = leg == .outbound ? settings.outboundMinute : settings.homewardMinute
        guard let usual = calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: now),
              now > usual.addingTimeInterval(-1800), now < usual.addingTimeInterval(3600) else { return nil }
        return options.first { $0.state == .upcoming && $0.leaveAt >= usual }
    }
}
