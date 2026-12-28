import AppIntents
import MetroCore
import MetroUI
import SwiftUI
import WidgetKit

private enum Shared {
    static let store = SharedStore()
    static var settings: AppSettings { store.load(AppSettings.self, "settings") ?? AppSettings() }
    static var network: TransitNetwork { store.load(TransitNetwork.self, "network") ?? .bundled }
    static var stops: [StopRef] {
        let s = settings
        var seen: Set<String> = []
        return (s.favorites + s.places.map(\.stop) + network.stations.map(\.ref).sorted { $0.name < $1.name }).filter { seen.insert($0.id).inserted }
    }
}

struct StopEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Station or stop"
    static let defaultQuery = StopQuery()
    let id: String
    let name: String
    let isBus: Bool
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: isBus ? "Bus stop" : "Station") }
    /// Follows the user instead of a fixed station.
    static let nearest = StopEntity(StopRef(kind: .rail, stopID: "nearest", name: "Nearest station"))
    init(_ s: StopRef) { id = s.id; name = s.name; isBus = s.kind == .bus }
}

struct StopQuery: EntityStringQuery {
    func entities(for ids: [String]) async throws -> [StopEntity] { (ids.contains(StopEntity.nearest.id) ? [.nearest] : []) + Shared.stops.filter { ids.contains($0.id) }.map(StopEntity.init) }
    func entities(matching text: String) async throws -> [StopEntity] { Shared.stops.filter { $0.name.localizedCaseInsensitiveContains(text) }.map(StopEntity.init) }
    /// Favorites first (including bus stops added in the app), then every station.
    func suggestedEntities() async throws -> [StopEntity] { [.nearest] + Shared.stops.map(StopEntity.init) }
    func defaultResult() async -> StopEntity? { StopEntity(Shared.settings.primary) }
}

enum DirectionOption: String, AppEnum {
    case both, one, two
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Direction"
    static let caseDisplayRepresentations: [DirectionOption: DisplayRepresentation] = [.both: "Both directions", .one: "Track 1", .two: "Track 2"]
}
enum ThemeOption: String, AppEnum {
    case app, board, map, minimal
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Theme"
    static let caseDisplayRepresentations: [ThemeOption: DisplayRepresentation] = [.app: "Same as app", .board: "Departure Board", .map: "Metro Map", .minimal: "Minimal"]
}

struct ConfigureWidget: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Departures"
    static let description = IntentDescription("Choose a station or stop.")
    @Parameter(title: "Station or stop") var stop: StopEntity?
    @Parameter(title: "Direction", default: .both) var direction: DirectionOption
    @Parameter(title: "Theme", default: .app) var theme: ThemeOption
    @Parameter(title: "Show buses on the large map", default: false) var buses: Bool
}

struct Entry: TimelineEntry { let date: Date; let content: WidgetContent }

struct Provider: AppIntentTimelineProvider {
    private func content(_ c: ConfigureWidget, _ snapshot: TransitSnapshot, _ date: Date) -> WidgetContent {
        let settings = Shared.settings
        let stop = (c.stop?.id == StopEntity.nearest.id ? snapshot.nearestStation : c.stop.flatMap { e in Shared.stops.first { $0.id == e.id } }) ?? settings.primary
        return WidgetContent(snapshot: snapshot, network: snapshot.isDemo ? .bundled : Shared.network, stop: stop,
                             themeID: ThemeID(rawValue: c.theme.rawValue) ?? settings.theme,
                             direction: c.direction == .both ? nil : c.direction == .one ? "1" : "2", showBuses: c.buses, date: date, buffer: settings.commute.bufferMinutes)
    }
    func placeholder(in context: Context) -> Entry {
        Entry(date: .now, content: content(ConfigureWidget(), DemoEngine().snapshot(at: .now, favorites: []), .now))
    }
    func snapshot(for c: ConfigureWidget, in context: Context) async -> Entry {
        let saved = Shared.store.load(TransitSnapshot.self, "snapshot")
        let snap = context.isPreview ? saved ?? DemoEngine().snapshot(at: .now, favorites: []) : saved ?? TransitSnapshot()
        return Entry(date: .now, content: content(c, snap, .now))
    }
    /// Arrivals are absolute times, so one saved snapshot yields a countdown for every minute without
    /// spending the system's reload budget. The app asks for a reload when it has newer data.
    func timeline(for c: ConfigureWidget, in context: Context) async -> Timeline<Entry> {
        let now = Date(), snap = Shared.store.load(TransitSnapshot.self, "snapshot") ?? TransitSnapshot()
        let base = content(c, snap, now)
        let entries = (0..<30).map { i -> Entry in
            var x = base
            x.date = now.addingTimeInterval(Double(i) * 60)
            return Entry(date: x.date, content: x)
        }
        return Timeline(entries: entries, policy: .after(now.addingTimeInterval(900)))
    }
}

struct EntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry
    var body: some View {
        Group {
            switch family {
            case .systemSmall: SmallWidgetView(entry.content)
            case .systemLarge: LargeWidgetView(entry.content)
            default: MediumWidgetView(entry.content)
            }
        }
        .containerBackground(Theme.of(entry.content.themeID).background, for: .widget)
        .environment(\.colorScheme, .dark)
        .widgetURL(URL(string: "metrodesk://departures"))
    }
}

@main
struct MetroDeskWidgets: WidgetBundle {
    var body: some Widget { DeparturesWidget() }
}
struct DeparturesWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "MetroDeskDepartures", intent: ConfigureWidget.self, provider: Provider()) { EntryView(entry: $0) }
            .configurationDisplayName("Departures")
            .description("Upcoming trains and buses. The large size adds a map and alerts.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
