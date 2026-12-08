#if canImport(SwiftUI)
import SwiftUI

/// Read-only presentation, used by the iPhone widget and compact car surface.
/// The value is not an alarm; stale entries never display a trend or a delta.
public struct GlanceCard: View {
    public let entry: GlanceTimelineEntry
    public let compact: Bool
    public let activity: Bool
    public let useRangeColor: Bool
    @Environment(\.colorScheme) private var colorScheme

    public init(entry: GlanceTimelineEntry, compact: Bool, activity: Bool = false, useRangeColor: Bool = true) {
        self.entry = entry
        self.compact = compact
        self.activity = activity
        self.useRangeColor = useRangeColor
    }

    // Explicit standard display interval, not an individualized glucose goal.
    private var tint: Color {
        guard let sample = entry.snapshot, entry.state == .fresh else { return .secondary }
        guard useRangeColor else { return .primary }
        let dark = colorScheme == .dark
        switch sample.displayRange {
        case .below: return Color(rgb: dark ? 0xFB7185 : 0xDC2626)
        case .inRange: return Color(rgb: dark ? 0x4ADE80 : 0x15803D)
        case .above: return Color(rgb: dark ? 0xFBBF24 : 0xB45309)
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: activity ? 2 : 4) {
            HStack(spacing: 4) {
                Image(systemName: "drop.fill").font(.system(size: 11, weight: .medium)).accessibilityHidden(true)
                Text("Glucose").font(.system(size: compact ? 9 : 11, weight: .semibold))
                Spacer(minLength: 0)
                if entry.state == .stale {
                    Text("STALE").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                } else if let reading = entry.snapshot {
                    Text(reading.displayRange == .below ? "BELOW" : reading.displayRange == .above ? "ABOVE" : "IN RANGE")
                        .font(.system(size: compact ? 9 : 10, weight: .bold))
                        .foregroundStyle(tint)
                        .privacySensitive()
                        .accessibilityLabel(Text((reading.displayRange == .below ? "Below" : reading.displayRange == .above ? "Above" : "In") + " standard glucose display range: 70 to 179 milligrams per deciliter"))
                }
                if activity {
                    age.font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.65)
            if !activity { Spacer(minLength: 0) }
            HStack(alignment: .center, spacing: 5) {
                if activity {
                    number
                    if entry.snapshot != nil {
                        Text("mg/dL").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 1) {
                        number
                        if entry.snapshot != nil {
                            Text("mg/dL").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: 2)
                if entry.state == .fresh, let delta = entry.snapshot?.delta {
                    if activity {
                        Text(delta > 0 ? "Δ+\(delta)" : "Δ\(delta)")
                            .font(.system(size: compact ? 15 : 21, weight: .semibold))
                            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65).privacySensitive()
                    } else {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("DELTA").font(.system(size: 8, weight: .semibold))
                            Text(delta > 0 ? "+\(delta)" : String(delta))
                                .font(.system(size: compact ? 19 : 25, weight: .bold, design: .rounded))
                                .monospacedDigit()
                            Text("5 min").font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
                        }
                        .lineLimit(1).minimumScaleFactor(0.65).privacySensitive()
                        .padding(6)
                        .background(.primary.opacity(0.085), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            if entry.state == .fresh, let reading = entry.snapshot, reading.history.count > 1 {
                GlanceHistory(points: reading.history, measuredAtMs: reading.measuredAtMs, tint: tint)
                    .frame(height: activity ? (compact ? 12 : 26) : (compact ? 27 : 23))
                    .privacySensitive().accessibilityLabel("Actual glucose measurements over the last 30 minutes")
            } else if entry.snapshot == nil {
                Text("No recent sample").font(.caption).foregroundStyle(.secondary)
            } else if entry.state == .stale {
                Text("Old reading").font(.caption).foregroundStyle(.secondary)
            }
            if !activity {
                Spacer(minLength: 0)
                Rectangle().fill(.primary.opacity(0.16)).frame(height: 1)
                HStack {
                    Image(systemName: "clock").font(.system(size: 11, weight: .medium)).accessibilityHidden(true)
                    age.font(.system(size: 10, weight: .medium))
                    Spacer(minLength: 0)
                    if entry.state == .fresh, let reading = entry.snapshot, reading.history.count > 1 {
                        Text("30 min").font(.system(size: 9, weight: .medium))
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var number: some View {
        HStack(spacing: 2) {
            Text(entry.snapshot.map { String($0.mgDl) } ?? "—")
                .strikethrough(entry.state == .stale)
                .font(.system(size: activity ? (compact ? 25 : 40) : (compact ? 33 : 37),
                              weight: .bold, design: .rounded))
                .monospacedDigit().foregroundStyle(tint)
                .lineLimit(1).minimumScaleFactor(0.65).privacySensitive()
                .accessibilityLabel(Text(entry.snapshot.map { (entry.state == .stale ? "Old reading, " : "") + "\($0.mgDl) milligrams per deciliter" } ?? "No recent sample"))
            if entry.state == .fresh, let reading = entry.snapshot, let symbol = symbol(for: reading.direction) {
                HStack(spacing: 0) {
                    Image(systemName: symbol)
                    if reading.direction == "DoubleUp" || reading.direction == "DoubleDown" { Image(systemName: symbol) }
                }
                .font(.system(size: compact ? 12 : 20, weight: .semibold))
                .privacySensitive().accessibilityLabel(Text(reading.direction))
            }
        }
    }

    @ViewBuilder private var age: some View {
        if let reading = entry.snapshot {
            let date = Date(timeIntervalSince1970: Double(reading.measuredAtMs) / 1000)
            #if os(iOS)
            if activity, #available(iOS 27.0, *) {
                Text(.durationOffset(to: date), format: .units(allowed: [.minutes], width: .abbreviated,
                                                             maximumUnitCount: 1, fractionalPart: .hide))
                    .multilineTextAlignment(.leading).frame(width: 48, alignment: .leading)
            } else {
                Text(date, style: .time)
            }
            #else
            Text(date, style: .time)
            #endif
        } else { Text("No data") }
    }

    private func symbol(for direction: String) -> String? {
        switch direction {
        case "DoubleUp", "SingleUp": return "arrow.up"
        case "FortyFiveUp": return "arrow.up.right"
        case "Flat": return "arrow.right"
        case "FortyFiveDown": return "arrow.down.right"
        case "DoubleDown", "SingleDown": return "arrow.down"
        default: return nil
        }
    }
}

private struct GlanceHistory: View {
    let points: [GlancePoint]
    let measuredAtMs: Int64
    let tint: Color

    var body: some View {
        GeometryReader { geometry in
            let minimum = Double(points.map(\.mgDl).min() ?? 0)
            let span = max(10, Double(points.map(\.mgDl).max() ?? 0) - minimum)
            let positions = points.map { point in
                CGPoint(x: 3 + max(1, geometry.size.width - 6) * (1 - CGFloat(measuredAtMs - point.measuredAtMs) / 1_800_000),
                        y: 3 + max(1, geometry.size.height - 6) * (1 - CGFloat((Double(point.mgDl) - minimum) / span)))
            }
            ZStack {
                Path { path in
                    for index in points.indices {
                        if index == 0 || points[index].measuredAtMs - points[index - 1].measuredAtMs > 360_000 {
                            path.move(to: positions[index])
                        } else {
                            path.addLine(to: positions[index])
                        }
                    }
                }.stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                ForEach(points.indices, id: \.self) { index in
                    Circle().fill(tint).frame(width: 4, height: 4).position(positions[index])
                }
            }
        }
    }
}

private extension Color {
    init(rgb: UInt32) {
        self.init(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}
#endif
