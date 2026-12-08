import Foundation

/// Local-only, read-only display data. Never use for alerts or treatment.
public struct GlancePoint: Codable, Hashable {
    public let mgDl: Int
    public let measuredAtMs: Int64
}

public struct GlanceSnapshot: Codable, Hashable {
    public let mgDl: Int
    public let measuredAtMs: Int64
    public let direction: String
    public let history: [GlancePoint]

    public static let freshnessMs: Int64 = 7 * 60 * 1000
    public static let retentionMs: Int64 = 30 * 60 * 1000
    private static let directions = Set(["DoubleUp", "SingleUp", "FortyFiveUp", "Flat", "FortyFiveDown", "SingleDown", "DoubleDown", "NONE"])

    public var staleAtMs: Int64 { measuredAtMs + Self.freshnessMs }
    public var delta: Int? {
        history.reversed().first { (240_000...360_000).contains(measuredAtMs - $0.measuredAtMs) }.map { mgDl - $0.mgDl }
    }

    /// Standard display interval used by the existing app, not a personalized goal.
    public enum DisplayRange: Equatable { case below, inRange, above }
    public var displayRange: DisplayRange {
        if mgDl < 70 { return .below }
        if mgDl >= 180 { return .above }
        return .inRange
    }

    public enum State: Equatable { case fresh, stale, unavailable }
    public func state(nowMs: Int64) -> State {
        guard valid(nowMs: nowMs), nowMs - measuredAtMs < Self.retentionMs else { return .unavailable }
        return nowMs < staleAtMs ? .fresh : .stale
    }

    public func valid(nowMs: Int64) -> Bool {
        guard (1...2000).contains(mgDl), measuredAtMs > 0,
              measuredAtMs <= nowMs + 30_000,
              measuredAtMs <= Int64.max - Self.retentionMs,
              Self.directions.contains(direction), history.count <= 12 else { return false }
        var last: Int64 = 0
        for point in history {
            guard (1...2000).contains(point.mgDl), point.measuredAtMs > last,
                  point.measuredAtMs >= measuredAtMs - Self.retentionMs,
                  point.measuredAtMs <= measuredAtMs else { return false }
            last = point.measuredAtMs
        }
        return history.isEmpty || (history.last?.measuredAtMs == measuredAtMs && history.last?.mgDl == mgDl)
    }

    /// Decode only the presentation fields. Ignore the caller's claimed expiry/delta.
    public static func decode(platform: [String: Any], nowMs: Int64) -> Self? {
        guard let mgDl = platform["mgDl"] as? Int,
              let measuredAtMs = platform["measuredAtMs"] as? Int64,
              let direction = platform["direction"] as? String else { return nil }
        var history: [GlancePoint] = []
        if let raw = platform["history"] {
            guard let points = raw as? [[String: Any]], points.count <= 12 else { return nil }
            for point in points {
                guard let value = point["mgDl"] as? Int, let time = point["measuredAtMs"] as? Int64 else { return nil }
                history.append(GlancePoint(mgDl: value, measuredAtMs: time))
            }
        }
        let snapshot = Self(mgDl: mgDl, measuredAtMs: measuredAtMs, direction: direction, history: history)
        return snapshot.state(nowMs: nowMs) == .fresh ? snapshot : nil
    }
}
