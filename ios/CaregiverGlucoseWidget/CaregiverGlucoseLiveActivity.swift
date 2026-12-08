import ActivityKit
import GlucoseGlance
import SwiftUI
import WidgetKit

@available(iOS 18.0, *)
struct CaregiverGlucoseLiveActivity: Widget {
    private func entry(_ context: ActivityViewContext<GlanceActivityAttributes>) -> GlanceTimelineEntry {
        let now = Date()
        let snapshot = context.state.snapshot
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        guard snapshot.valid(nowMs: nowMs),
              let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.pl.diabeatthis.app.glucose-glance"),
              GlanceStore(directory: directory).snapshot(nowMs: nowMs, generation: context.attributes.generation) != nil else {
            return GlanceTimelineEntry.entries(snapshot: nil, now: now)[0]
        }
        // Context.isStale is the system's staleDate transition. Never display a
        // trend from a stale state, even if the wall clock moved backwards.
        let date = context.isStale ? max(now, Date(timeIntervalSince1970: Double(snapshot.staleAtMs) / 1000)) : now
        return GlanceTimelineEntry.entries(snapshot: snapshot, now: date)[0]
    }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: GlanceActivityAttributes.self) { context in
            ActivityCard(entry: entry(context))
                .activityBackgroundTint(Color(red: 0.045, green: 0.075, blue: 0.12))
                .environment(\.colorScheme, .dark)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text("Glucose").font(.caption2.bold())
                }
                DynamicIslandExpandedRegion(.center) {
                    IslandReading(entry: entry(context), size: 29)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let delta = freshDelta(entry(context)) {
                        Text(delta > 0 ? "Δ+\(delta)" : "Δ\(delta)").font(.headline).privacySensitive()
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ActivityAge(entry: entry(context)).font(.caption)
                }
            } compactLeading: {
                VStack(spacing: 0) {
                    IslandReading(entry: entry(context), size: 14)
                    if let delta = freshDelta(entry(context)) {
                        Text(delta > 0 ? "Δ+\(delta)" : "Δ\(delta)")
                            .font(.system(size: 10, weight: .semibold)).monospacedDigit().privacySensitive()
                    } else if entry(context).state == .stale {
                        Text("OLD").font(.system(size: 8, weight: .bold))
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.7).frame(width: 40, height: 25)
            } compactTrailing: {
                ActivityAge(entry: entry(context))
                    .font(.system(size: 10, weight: .medium)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.7).frame(width: 30, height: 25)
            } minimal: {
                if entry(context).state == .fresh {
                    IslandReading(entry: entry(context), size: 12)
                } else {
                    Text(entry(context).state == .stale ? "OLD" : "—")
                        .font(.system(size: 9, weight: .bold))
                }
            }
            .keylineTint(.secondary)
        }
        .supplementalActivityFamilies([.small])
    }
    private func freshDelta(_ entry: GlanceTimelineEntry) -> Int? {
        entry.state == .fresh ? entry.snapshot?.delta : nil
    }
}

@available(iOS 18.0, *)
private struct ActivityCard: View {
    @Environment(\.activityFamily) private var family
    let entry: GlanceTimelineEntry
    var body: some View {
        GlanceCard(entry: entry, compact: family == .small, activity: true)
            .padding(family == .small ? 4 : 12)
            .foregroundStyle(.white)
    }
}

private struct ActivityAge: View {
    let entry: GlanceTimelineEntry
    var body: some View {
        if let reading = entry.snapshot {
            let date = Date(timeIntervalSince1970: Double(reading.measuredAtMs) / 1000)
            if #available(iOS 27.0, *) {
                Text(.durationOffset(to: date), format: .units(allowed: [.minutes], width: .abbreviated,
                                                              maximumUnitCount: 1, fractionalPart: .hide))
                    .multilineTextAlignment(.center)
            } else {
                Text(date, style: .time)
            }
        } else { Text("—") }
    }
}

private struct IslandReading: View {
    let entry: GlanceTimelineEntry
    let size: CGFloat
    private var tint: Color {
        guard let reading = entry.snapshot, entry.state == .fresh else { return .secondary }
        switch reading.displayRange {
        case .below: return Color(red: 0.98, green: 0.44, blue: 0.52)
        case .inRange: return Color(red: 0.29, green: 0.87, blue: 0.50)
        case .above: return Color(red: 0.98, green: 0.75, blue: 0.14)
        }
    }
    private var arrow: String? {
        guard entry.state == .fresh else { return nil }
        switch entry.snapshot?.direction {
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
    var body: some View {
        HStack(spacing: 2) {
            Text(entry.snapshot.map { String($0.mgDl) } ?? "—")
                .strikethrough(entry.state == .stale)
                .font(.system(size: size, weight: .bold, design: .rounded))
                .monospacedDigit().foregroundStyle(tint).privacySensitive()
            if let arrow { Text(arrow).font(.system(size: size * 0.65, weight: .semibold)).privacySensitive() }
        }
        .lineLimit(1).minimumScaleFactor(0.65)
    }
}
