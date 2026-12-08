import Foundation
import CoreFoundation

public extension GlanceSnapshot {
    /// Widget-side input from the same read-only Nightscout endpoint as Flutter.
    /// No interpolation, no upload timestamp, no clinical decision.
    static func fromNightscout(_ data: Data, nowMs: Int64) -> GlanceSnapshot? {
        guard data.count <= 262_144,
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              rows.count <= 2_000 else { return nil }
        func integer(_ input: Any?) -> Int64? {
            guard let number = input as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue.isFinite, number.doubleValue.rounded() == number.doubleValue,
                  number.doubleValue >= 0, number.doubleValue < Double(Int64.max) else { return nil }
            return number.int64Value
        }
        var byTime: [Int64: (Int, String)] = [:]
        var ambiguous = Set<Int64>()
        let known = Set(["DoubleUp","SingleUp","FortyFiveUp","Flat","FortyFiveDown","SingleDown","DoubleDown"])
        for row in rows {
            if let type = row["type"] as? String, type != "sgv" { continue }
            guard row["type"] == nil || row["type"] is String,
                  let stamp = integer(row["date"]), stamp > 0, stamp <= nowMs + 30_000,
                  let value = integer(row["sgv"]), (1...2000).contains(value) else { continue }
            let direction = row["direction"] as? String ?? "NONE"
            let normalized = known.contains(direction) ? direction : "NONE"
            if let old = byTime[stamp], old.0 != Int(value) { ambiguous.insert(stamp) }
            if byTime[stamp] == nil { byTime[stamp] = (Int(value),normalized) }
        }
        guard let latest = byTime.keys.max(), !ambiguous.contains(latest), let sample = byTime[latest] else { return nil }
        let points = byTime.keys.filter { $0 >= latest - retentionMs && !ambiguous.contains($0) }.sorted().suffix(12)
            .compactMap { stamp in byTime[stamp].map { GlancePoint(mgDl: $0.0, measuredAtMs: stamp) } }
        let reading = GlanceSnapshot(mgDl: sample.0, measuredAtMs: latest, direction: sample.1, history: points)
        return reading.state(nowMs: nowMs) == .fresh ? reading : nil
    }
}
