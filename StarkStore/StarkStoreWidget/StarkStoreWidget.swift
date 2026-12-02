import WidgetKit
import SwiftUI
import AppIntents

// MARK: - Interactive refresh (tap the droplet on the widget)

struct RefreshStoreUpdatesIntent: AppIntent {
    static var title: LocalizedStringResource = "Refresh Store Updates"

    func perform() async throws -> some IntentResult {
        // fetch fresh and cache it; the reload then renders the cache
        let key = UserDefaults.standard.string(forKey: "ssw.key") ?? ""
        let server = UserDefaults.standard.string(forKey: "ssw.server") ?? "http://100.85.127.42:18998"
        let feed = await StoreUpdatesFetcher.fetch(server: server, key: key)
        if let data = try? JSONEncoder().encode(feed) {
            UserDefaults.standard.set(data, forKey: "ssw.cachedFeed")
        }
        WidgetCenter.shared.reloadTimelines(ofKind: "StarkStoreUpdates")
        return .result()
    }
}

// ============================================================
//  STARK STORE — Home-screen update herald.
//  Shows every installed app that has a newer version waiting
//  in the crypt. Tapping an app opens the system install
//  confirmation directly (itms-services) — no app navigation.
//  Configure once: paste your store key in the widget settings.
// ============================================================

struct StoreUpdateEntry: Identifiable, Codable {
    let id: String
    let name: String
    let latest: String
    let installed: String
    let otaURL: URL?
}

struct UpdatesFeed: Codable {
    var updates: [StoreUpdateEntry]
    var fetched: Date

    static func empty() -> UpdatesFeed {
        UpdatesFeed(updates: [], fetched: Date())
    }
}

// MARK: - Fetch

enum StoreUpdatesFetcher {
    static func fetch(server: String, key: String) async -> UpdatesFeed {
        guard !key.isEmpty else { return .empty() }
        var comps = URLComponents(string: server.trimmingCharacters(in: .whitespaces) + "/sidestore-api/store-updates")
        comps?.queryItems = [URLQueryItem(name: "key", value: key)]
        guard let url = comps?.url else { return .empty() }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue("StarkStoreWidget/1.0 (iPhone)", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else {
            return .empty()
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = obj["updates"] as? [[String: Any]] else {
            return .empty()
        }
        var updates: [StoreUpdateEntry] = []
        for item in raw.prefix(10) {
            guard let bid = item["bundleId"] as? String else { continue }
            let otaString = item["otaURL"] as? String
            updates.append(StoreUpdateEntry(
                id: bid,
                name: (item["name"] as? String) ?? bid,
                latest: (item["latest"] as? String) ?? "?",
                installed: (item["installed"] as? String) ?? "?",
                otaURL: otaString.flatMap(URL.init(string:))
            ))
        }
        return UpdatesFeed(updates: updates, fetched: Date())
    }
}

// MARK: - Configuration (paste your store key once)

struct StoreUpdatesConfigIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Store Updates"
    static var description = IntentDescription("Shows your Stark Store apps with updates waiting.")

    @Parameter(title: "Store Key", default: "")
    var storeKey: String

    @Parameter(title: "Server", default: "http://100.85.127.42:18998")
    var server: String
}

// MARK: - Timeline

struct StoreUpdatesEntry: TimelineEntry {
    let date: Date
    let feed: UpdatesFeed
    let keyMissing: Bool
}

struct StoreUpdatesProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> StoreUpdatesEntry {
        StoreUpdatesEntry(date: Date(), feed: .empty(), keyMissing: false)
    }

    func snapshot(for configuration: StoreUpdatesConfigIntent, in context: Context) async -> StoreUpdatesEntry {
        let feed = await StoreUpdatesFetcher.fetch(server: configuration.server, key: configuration.storeKey)
        return StoreUpdatesEntry(date: Date(), feed: feed, keyMissing: configuration.storeKey.isEmpty)
    }

    func timeline(for configuration: StoreUpdatesConfigIntent, in context: Context) async -> Timeline<StoreUpdatesEntry> {
        // remember the config for the refresh intent's own defaults
        UserDefaults.standard.set(configuration.storeKey, forKey: "ssw.key")
        UserDefaults.standard.set(configuration.server, forKey: "ssw.server")
        // a freshly-cached feed (written by the refresh intent) wins if it's younger than 2 min
        let d = UserDefaults.standard
        if let data = d.data(forKey: "ssw.cachedFeed"),
           let cached = try? JSONDecoder().decode(UpdatesFeed.self, from: data),
           Date().timeIntervalSince(cached.fetched) < 120 {
            d.removeObject(forKey: "ssw.cachedFeed")
            let entry = StoreUpdatesEntry(date: Date(), feed: cached, keyMissing: configuration.storeKey.isEmpty)
            return Timeline(entries: [entry], policy: .after(Date(timeIntervalSinceNow: 15 * 60)))
        }
        let feed = await StoreUpdatesFetcher.fetch(server: configuration.server, key: configuration.storeKey)
        let entry = StoreUpdatesEntry(date: Date(), feed: feed, keyMissing: configuration.storeKey.isEmpty)
        return Timeline(entries: [entry], policy: .after(Date(timeIntervalSinceNow: 15 * 60)))
    }
}

// MARK: - Views

struct StoreUpdatesWidgetView: View {
    var entry: StoreUpdatesEntry

    var body: some View {
        ZStack {
            Color(red: 0.02, green: 0.004, blue: 0.012)
            VStack(alignment: .leading, spacing: 6) {
                header
                if entry.keyMissing {
                    Text("Tap & hold → Edit → paste your store key (from the Stark Store app).")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(Color(red: 0.69, green: 0.53, blue: 0.56))
                } else if entry.feed.updates.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 22))
                            .foregroundColor(Color(red: 0.62, green: 0.06, blue: 0.16))
                        Text("The crypt is at peace")
                            .font(.system(size: 12, weight: .heavy, design: .serif))
                            .foregroundColor(Color(red: 0.94, green: 0.89, blue: 0.88))
                        Text("No updates waiting.")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(Color(red: 0.69, green: 0.53, blue: 0.56))
                    }
                } else {
                    ForEach(entry.feed.updates.prefix(3)) { upd in
                        updateRow(upd)
                    }
                    if entry.feed.updates.count > 3 {
                        Text("+\(entry.feed.updates.count - 3) more await")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundColor(Color(red: 0.69, green: 0.53, blue: 0.56))
                    }
                }
                Spacer(minLength: 0)
                footer
            }
            .padding(12)
        }
        .widgetBackground()
    }

    var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "drop.fill")
                .font(.system(size: 10, weight: .heavy))
                .foregroundColor(Color(red: 0.83, green: 0.09, blue: 0.23))
            Text("STARK STORE")
                .font(.system(size: 10, weight: .heavy, design: .monospaced))
                .foregroundColor(Color(red: 0.94, green: 0.89, blue: 0.88))
            Spacer()
            Button(intent: RefreshStoreUpdatesIntent()) {
                Image(systemName: "arrow.clockwise.circle.fill")
                    .font(.system(size: 14))
                    .foregroundColor(Color(red: 0.83, green: 0.09, blue: 0.23))
            }
            if !entry.feed.updates.isEmpty {
                Text("\(entry.feed.updates.count)")
                    .font(.system(size: 12, weight: .heavy, design: .monospaced))
                    .foregroundColor(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color(red: 0.62, green: 0.06, blue: 0.16))
                    .clipShape(Capsule())
            }
        }
    }

    func updateRow(_ upd: StoreUpdateEntry) -> some View {
        Link(destination: upd.otaURL ?? URL(string: "starkstore://install/\(upd.id)")!) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(upd.name)
                        .font(.system(size: 12, weight: .heavy, design: .serif))
                        .foregroundColor(Color(red: 0.94, green: 0.89, blue: 0.88))
                        .lineLimit(1)
                    Text("v\(upd.installed) → v\(upd.latest)")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(Color(red: 0.94, green: 0.31, blue: 0.44))
                }
                Spacer()
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 15))
                    .foregroundColor(Color(red: 0.83, green: 0.09, blue: 0.23))
            }
            .padding(.vertical, 4)
        }
    }

    var footer: some View {
        HStack {
            Text("tap an app to install")
                .font(.system(size: 8, design: .monospaced))
                .foregroundColor(Color(red: 0.61, green: 0.52, blue: 0.54))
            Spacer()
            Text(entry.feed.fetched, style: .time)
                .font(.system(size: 8, design: .monospaced))
                .foregroundColor(Color(red: 0.61, green: 0.52, blue: 0.54))
        }
    }
}

extension View {
    // iOS 17+ standard widget background handling
    func widgetBackground() -> some View {
        if #available(iOSApplicationExtension 17.0, *) {
            return containerBackground(for: .widget) { EmptyView() }
        } else {
            return self
        }
    }
}

// MARK: - Widget declaration

struct StarkStoreUpdatesWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: "StarkStoreUpdates",
            intent: StoreUpdatesConfigIntent.self,
            provider: StoreUpdatesProvider()
        ) { entry in
            StoreUpdatesWidgetView(entry: entry)
        }
        .configurationDisplayName("Stark Store Updates")
        .description("Installed apps with updates waiting — tap to install.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct StarkStoreWidgetBundle: WidgetBundle {
    var body: some Widget {
        StarkStoreUpdatesWidget()
    }
}
