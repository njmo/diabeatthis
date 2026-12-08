import Foundation

/// Scheduled state transitions, not a promise that WidgetKit will render on time.
public struct GlanceTimelineEntry: Equatable {
    public let date: Date
    public let snapshot: GlanceSnapshot?
    public let state: GlanceSnapshot.State

    public static func entries(snapshot: GlanceSnapshot?, now: Date) -> [Self] {
        let milliseconds = Int64(now.timeIntervalSince1970 * 1000)
        guard let snapshot, snapshot.state(nowMs: milliseconds) != .unavailable else {
            return [Self(date: now, snapshot: nil, state: .unavailable)]
        }
        let current = snapshot.state(nowMs: milliseconds)
        var result = [Self(date: now, snapshot: snapshot, state: current)]
        if current == .fresh {
            result.append(Self(date: Date(timeIntervalSince1970: Double(snapshot.staleAtMs) / 1000), snapshot: snapshot, state: .stale))
        }
        let removal = Date(timeIntervalSince1970: Double(snapshot.measuredAtMs + GlanceSnapshot.retentionMs) / 1000)
        result.append(Self(date: removal, snapshot: nil, state: .unavailable))
        return result
    }
}
