import SwiftUI
import WidgetKit
import GlucoseGlance

private struct Entry: TimelineEntry {
    let content: GlanceTimelineEntry
    var date: Date { content.date }
}

private let watchGroup = "group.pl.diabeatthis.app.watch.glucose-glance"
private struct Provider: TimelineProvider {
    private var directory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: watchGroup)
    }

    private func entries(now: Date = Date()) -> [Entry] {
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        var snapshot: GlanceSnapshot?
        if let directory {
            let relay = GlanceWatchStore(directory: directory)
            snapshot = relay.snapshot(nowMs: nowMs)
            if #available(watchOS 26.0, *), let epoch = relay.directEpoch() {
                let store = GlanceStore(directory: directory)
                let vault = GlanceWidgetVault(group: watchGroup)
                if let credential = vault.credentials(), credential.generation == epoch,
                   credential.valid(nowMs: nowMs), credential.project == GlanceWidgetRefresh.configuredProject(),
                   store.matchesWidgetCredential(generation: epoch, revision: credential.revision),
                   let direct = store.snapshot(nowMs: nowMs, generation: epoch),
                   relay.directEpoch() == epoch,
                   direct.measuredAtMs > (snapshot?.measuredAtMs ?? 0) {
                    snapshot = direct
                }
            }
        }
        return GlanceTimelineEntry.entries(snapshot: snapshot, now: now).map { Entry(content: $0) }
    }
    func placeholder(in context: Context) -> Entry {
        Entry(content: GlanceTimelineEntry.entries(snapshot: nil, now: Date())[0])
    }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : entries()[0])
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        Task {
            if #available(watchOS 26.0, *), let directory {
                let relay = GlanceWatchStore(directory: directory)
                let vault = GlanceWidgetVault(group: watchGroup)
                let store = GlanceStore(directory: directory)
                if let credential = vault.credentials(), relay.directEpoch() == credential.generation {
                    func current() -> Bool {
                        relay.directEpoch() == credential.generation &&
                        store.matchesWidgetCredential(generation: credential.generation, revision: credential.revision) &&
                        vault.credentials() == credential
                    }
                    let refresh = GlanceWidgetRefresh(request: GlanceWidgetRefresh.ephemeralRequest, project: GlanceWidgetRefresh.configuredProject() ?? "")
                    await refresh.run(credential: credential, stillCurrent: current, publish: { reading in
                        guard current() else { return false }
                        return try store.publishWidget(generation: credential.generation, revision: credential.revision,
                            snapshot: reading, nowMs: Int64(Date().timeIntervalSince1970 * 1000))
                    }, onDenied: {
                        if current() { try store.invalidateWidgetSnapshot(generation: credential.generation, revision: credential.revision) }
                    })
                }
            }
            completion(Timeline(entries: entries(), policy: .never))
        }
    }
}

@available(watchOS 26.0, *)
private struct WatchGlucosePushHandler: WidgetPushHandler {
    func pushTokenDidChange(_ pushInfo: WidgetPushInfo, widgets: [WidgetInfo]) {
        let token = widgets.isEmpty ? nil : pushInfo.token.map { String(format: "%02x", $0) }.joined()
        let vault = GlanceWidgetVault(group: watchGroup)
        guard token != vault.widgetToken(),
              let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: watchGroup) else { return }
        try? GlanceStore(directory: directory).clearWidgetCredential {
            try vault.clearCredentials()
            try vault.clearStagedCredentials()
            try vault.setWidgetToken(token)
        }
    }
}

private struct Complication: View {
    @Environment(\.widgetFamily) private var family
    let entry: GlanceTimelineEntry

    private var value: some View {
        Text(entry.snapshot.map { String($0.mgDl) } ?? "—")
            .strikethrough(entry.state == .stale)
            .font(.system(size: 17, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(entry.state == .fresh ? .primary : .secondary)
            .privacySensitive().widgetAccentable()
    }
    private var trend: String? {
        guard entry.state == .fresh, let direction = entry.snapshot?.direction else { return nil }
        switch direction {
        case "DoubleUp": return "↑↑"
        case "SingleUp": return "↑"
        case "FortyFiveUp": return "↗"
        case "Flat": return "→"
        case "FortyFiveDown": return "↘"
        case "SingleDown": return "↓"
        case "DoubleDown": return "↓↓"
        default: return nil
        }
    }

    @ViewBuilder private var age: some View {
        if let reading = entry.snapshot {
            let measured = Date(timeIntervalSince1970: Double(reading.measuredAtMs) / 1000)
            if #available(watchOS 27.0, *) {
                Text(.durationOffset(to: measured),
                     format: .units(allowed: [.minutes], width: .abbreviated, maximumUnitCount: 1, fractionalPart: .hide))
                    .multilineTextAlignment(.center)
            } else {
                Text(measured, style: .time)
            }
        } else {
            Text("NO DATA")
        }
    }

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                VStack(spacing: 0) {
                    Text(entry.state == .stale ? "OLD" : "mg/dL").font(.system(size: 8, weight: .medium))
                    HStack(spacing: 1) {
                        value
                        if let trend { Text(trend).font(.system(size: 10, weight: .semibold)).privacySensitive() }
                    }
                    age.font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
                        .frame(maxWidth: 45).lineLimit(1)
                }
            case .accessoryInline:
                HStack(spacing: 2) {
                    value
                    if let trend { Text(trend).privacySensitive() }
                    if entry.state == .stale { Text("OLD") }
                    age
                }
            default:
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 3) {
                        value
                        if let trend { Text(trend).privacySensitive() }
                        Text("mg/dL").font(.caption2)
                        Spacer(minLength: 1)
                        if entry.state == .fresh, let delta = entry.snapshot?.delta {
                            Text(delta > 0 ? "Δ+\(delta)" : "Δ\(delta)")
                                .font(.caption2.bold()).privacySensitive()
                        }
                    }
                    HStack(spacing: 3) {
                        if entry.state == .stale { Text("OLD") }
                        age
                    }.font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .lineLimit(1).minimumScaleFactor(0.6)
        .accessibilityElement(children: .combine)
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

@main
struct CaregiverWatchGlucoseWidget: Widget {
    var body: some WidgetConfiguration {
        let configuration = StaticConfiguration(kind: "CaregiverWatchGlucose", provider: Provider()) { entry in
            Complication(entry: entry.content)
        }
        .configurationDisplayName("Caregiver glucose")
        .description("Last available caregiver reading, not a real-time monitor.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
        if #available(watchOS 26.0, *) { return configuration.pushHandler(WatchGlucosePushHandler.self) }
        return configuration
    }
}
