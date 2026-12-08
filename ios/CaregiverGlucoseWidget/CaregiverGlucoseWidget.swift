import SwiftUI
import WidgetKit
import GlucoseGlance

private struct Entry: TimelineEntry {
    let content: GlanceTimelineEntry
    var date: Date { content.date }
}

private struct Provider: TimelineProvider {
    private static let group = "group.pl.diabeatthis.app.glucose-glance"
    private var store: GlanceStore? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.group)
            .map { GlanceStore(directory: $0) }
    }

    private func entries(now: Date = Date()) -> [Entry] {
        GlanceTimelineEntry.entries(snapshot: store?.snapshot(nowMs: Int64(now.timeIntervalSince1970 * 1000)), now: now)
            .map { Entry(content: $0) }
    }

    func placeholder(in context: Context) -> Entry {
        Entry(content: GlanceTimelineEntry.entries(snapshot: nil, now: Date())[0])
    }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        // Never expose actual readings in the widget gallery.
        completion(context.isPreview ? placeholder(in: context) : entries()[0])
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        Task {
            if #available(iOS 26.0, *), let store {
                let vault = GlanceWidgetVault(group: Self.group)
                if let credentials = vault.credentials() {
                    let refresh = GlanceWidgetRefresh(request: GlanceWidgetRefresh.ephemeralRequest, project: GlanceWidgetRefresh.configuredProject() ?? "")
                    func current() -> Bool {
                        store.matchesWidgetCredential(generation: credentials.generation, revision: credentials.revision) && vault.credentials() == credentials
                    }
                    await refresh.run(credential: credentials, stillCurrent: current, publish: { reading in
                        guard current() else { return false }
                        return try store.publishWidget(generation: credentials.generation, revision: credentials.revision, snapshot: reading,
                            nowMs: Int64(Date().timeIntervalSince1970*1000))
                    }, onDenied: {
                        if current() { try store.invalidateWidgetSnapshot(generation: credentials.generation, revision: credentials.revision) }
                    })
                }
            }
            completion(Timeline(entries: entries(), policy: .never))
        }
    }
}

@available(iOS 26.0, *)
private struct CaregiverWidgetPushHandler: WidgetPushHandler {
    func pushTokenDidChange(_ pushInfo: WidgetPushInfo, widgets: [WidgetInfo]) {
        let token = widgets.isEmpty ? nil : pushInfo.token.map { String(format: "%02x", $0) }.joined()
        let group = "group.pl.diabeatthis.app.glucose-glance"
        let vault = GlanceWidgetVault(group: group)
        guard token != vault.widgetToken() else { return }
        if let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
            let store = GlanceStore(directory: directory)
            // Token rotation must invalidate the old credential atomically
            // before the new token is exposed to the foreground registrar.
            try? store.clearWidgetCredential {
                try vault.clearCredentials()
                try vault.setWidgetToken(token)
            }
        }
    }
}

private struct WidgetContent: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    @Environment(\.colorScheme) private var colorScheme
    private var darkSurface: Bool { renderingMode == .fullColor && showsBackground }
    let entry: Entry
    var body: some View {
        GlanceCard(entry: entry.content, compact: family == .systemSmall,
                   useRangeColor: renderingMode == .fullColor)
            .foregroundStyle(darkSurface ? .white : .primary)
            .environment(\.colorScheme, darkSurface ? .dark : colorScheme)
            .containerBackground(for: .widget) {
                LinearGradient(colors: [Color(red: 0.17, green: 0.24, blue: 0.29),
                                        Color(red: 0.045, green: 0.075, blue: 0.12)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
    }
}

struct CaregiverGlucoseWidget: Widget {
    var body: some WidgetConfiguration {
        let configuration = StaticConfiguration(kind: "CaregiverGlucoseGlance", provider: Provider()) { entry in
            WidgetContent(entry: entry)
        }
        .configurationDisplayName("Caregiver glucose")
        .description("Last available glucose reading. Not a real-time monitor.")
        .supportedFamilies([.systemSmall, .systemMedium])
        if #available(iOS 26.0, *) {
            return configuration.pushHandler(CaregiverWidgetPushHandler.self)
        }
        return configuration
    }
}

@main
struct GlucoseWidgetBundle: WidgetBundle {
    var body: some Widget {
        CaregiverGlucoseWidget()
        if #available(iOS 18.0, *) { CaregiverGlucoseLiveActivity() }
    }
}
