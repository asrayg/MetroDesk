import Foundation
import Security

public enum ThemeID: String, Codable, CaseIterable, Sendable { case board, map, minimal
    public var name: String { switch self { case .board: "Departure Board"; case .map: "Metro Map"; case .minimal: "Minimal" } }
}
public enum RefreshRate: String, Codable, CaseIterable, Sendable { case realtime, balanced, saver
    public var name: String { switch self { case .realtime: "Real time"; case .balanced: "Balanced"; case .saver: "Battery saver" } }
    public var positions: TimeInterval { switch self { case .realtime: 10; case .balanced: 20; case .saver: 60 } }
    public var predictions: TimeInterval { switch self { case .realtime: 20; case .balanced: 30; case .saver: 60 } }
}
public enum MapStyle: String, Codable, CaseIterable, Sendable { case geographic, diagram
    public var name: String { self == .geographic ? "Geographic" : "Expanded downtown" }
}
public enum MapExtent: String, Codable, CaseIterable, Sendable { case system, core, favorite
    public var name: String { switch self { case .system: "Whole network"; case .core: "Downtown"; case .favorite: "Around favorite" } }
}

public struct WallpaperSettings: Codable, Hashable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable { case live, still
        public var name: String { self == .live ? "Live layer" : "Rendered picture" }
    }
    public var enabled = false
    public var mode = Mode.live
    public var style = MapStyle.geographic
    public var extent = MapExtent.system
    public var showTrains = true
    public var showBuses = true
    public var showBusRoutes = false
    public var showAlerts = true
    /// Displays left on their normal wallpaper, by display UUID.
    public var excludedDisplays: Set<String> = []
    public init() {}
}

/// A widget drawn by the app itself, for macOS 13 or anyone who wants one that updates continuously.
public struct DesktopWidget: Codable, Hashable, Sendable, Identifiable {
    public enum Size: String, Codable, CaseIterable, Sendable { case small, medium, large
        public var name: String { rawValue.capitalized }
        public var points: CGSize {
            switch self {
            case .small: CGSize(width: 190, height: 190); case .medium: CGSize(width: 400, height: 200); case .large: CGSize(width: 400, height: 520)
            }
        }
    }
    public var id = UUID()
    public var size = Size.large
    /// nil follows the station nearest to the user, falling back to the first favorite.
    public var stop: StopRef? = .rosslyn
    public init(size: Size = .large, stop: StopRef? = .rosslyn) { self.size = size; self.stop = stop }
}

public struct AppSettings: Codable, Hashable, Sendable {
    public var onboarded = false
    public var demo = false
    public var theme = ThemeID.board
    public var refresh = RefreshRate.balanced
    public var favorites: [StopRef] = [.rosslyn]
    public var wallpaper = WallpaperSettings()
    public var menuBarShowsCountdown = true
    public var useLocation = false
    public var manualLocation: Coordinate?
    public var manualLocationName: String?
    public var places: [SavedPlace] = []
    public var commute = CommuteSettings()
    public var desktopWidgets: [DesktopWidget] = []
    /// One-time setup steps already done, so turning something off is respected.
    public var askedLocation = false
    public var seededWidget = false
    public init() {}
    public var primary: StopRef { favorites.first ?? .rosslyn }
}

extension AppSettings {
    /// Fills keys missing from an older settings file with defaults instead of discarding the file.
    public static func decode(_ data: Data) -> AppSettings? {
        func merge(_ base: Any, _ over: Any) -> Any {
            guard var b = base as? [String: Any], let o = over as? [String: Any] else { return over }
            for (k, v) in o { b[k] = b[k].map { merge($0, v) } ?? v }
            return b
        }
        guard let base = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings())),
              let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any], saved["favorites"] != nil,
              let merged = try? JSONSerialization.data(withJSONObject: merge(base, saved)) else { return nil }
        return try? JSONDecoder().decode(AppSettings.self, from: merged)
    }
}

/// Files shared between the app and widgets through the App Group container.
public struct SharedStore: Sendable {
    public static let groupID = "group.com.asray.metrodesk"
    public let directory: URL
    public init(directory: URL? = nil) {
        let fm = FileManager.default
        var override: URL?
        #if DEBUG
        override = ProcessInfo.processInfo.environment["METRODESK_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        #endif
        let dir = directory ?? override
            ?? fm.containerURL(forSecurityApplicationGroupIdentifier: Self.groupID)?.appendingPathComponent("MetroDesk", isDirectory: true)
            ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MetroDesk", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        self.directory = dir
    }
    public func save<T: Encodable>(_ value: T, as name: String) throws {
        try JSONEncoder().encode(value).write(to: directory.appendingPathComponent(name + ".json"), options: .atomic)
    }
    public func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let d = try? Data(contentsOf: directory.appendingPathComponent(name + ".json")) else { return nil }
        if type == AppSettings.self { return AppSettings.decode(d) as? T }
        return try? JSONDecoder().decode(T.self, from: d)
    }
}

public enum KeychainError: LocalizedError {
    case status(OSStatus)
    public var errorDescription: String? {
        if case .status(let s) = self { "Keychain: " + ((SecCopyErrorMessageString(s, nil) as String?) ?? "error \(s)") } else { nil }
    }
}

/// The API key lives only in the login Keychain, never in settings files or the App Group.
public struct KeychainStore: Sendable {
    public let service: String
    public init(service: String = "com.asray.metrodesk.wmata-api-key") { self.service = service }
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "wmata"]
    }
    public func read() throws -> String? {
        var q = query, item: CFTypeRef?
        q[kSecReturnData as String] = true
        let s = SecItemCopyMatching(q as CFDictionary, &item)
        if s == errSecItemNotFound { return nil }
        guard s == errSecSuccess, let d = item as? Data else { throw KeychainError.status(s) }
        return String(data: d, encoding: .utf8)
    }
    public func write(_ key: String) throws {
        let value = [kSecValueData as String: Data(key.utf8)]
        var s = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if s == errSecItemNotFound {
            var q = query
            q[kSecValueData as String] = Data(key.utf8)
            q[kSecAttrLabel as String] = "MetroDesk WMATA API key"
            s = SecItemAdd(q as CFDictionary, nil)
        }
        guard s == errSecSuccess else { throw KeychainError.status(s) }
    }
    public func delete() throws {
        let s = SecItemDelete(query as CFDictionary)
        guard s == errSecSuccess || s == errSecItemNotFound else { throw KeychainError.status(s) }
    }
}
