import SwiftUI
import WidgetKit
import OSLog
#if os(iOS)
import ActivityKit
#endif

struct LabEntry: TimelineEntry {
    let date: Date
    let reading: LabReading?
    let isStale: Bool

    init(date: Date, reading: LabReading?, isStale: Bool = false) {
        self.date = date
        self.reading = reading
        self.isStale = isStale
    }
}

struct LabProvider: TimelineProvider {
    func placeholder(in context: Context) -> LabEntry {
        LabEntry(date: Date(), reading: .synthetic())
    }
    func getSnapshot(in context: Context, completion: @escaping (LabEntry) -> Void) {
        completion(placeholder(in: context))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<LabEntry>) -> Void) {
        Task {
            let began = Date()
            let mode = LabPresentationMode(rawValue: LabShared.defaults?.string(forKey: "presentationMode") ?? "") ?? .timing
            let reading: LabReading?
            if mode == .timing {
                // Preserve the original timestamp of a validated synthetic sample
                // across a transient failure, scoped to the exact fixture setting.
                let defaults = LabShared.defaults
                let scope = defaults?.string(forKey: "fixtureURL") ?? ""
                let fetched = await LabReading.fetch(at: began)
                let currentMode = LabPresentationMode(rawValue:
                    defaults?.string(forKey: "presentationMode") ?? "") ?? .timing
                if (defaults?.string(forKey: "fixtureURL") ?? "") != scope || currentMode != mode {
                    reading = nil
                } else if let fetched {
                    reading = fetched
                    if let data = try? JSONEncoder().encode(fetched) {
                        defaults?.set(data, forKey: "lastSyntheticSample")
                        defaults?.set(scope, forKey: "lastSyntheticScope")
                    }
                } else if defaults?.string(forKey: "lastSyntheticScope") == scope,
                          let data = defaults?.data(forKey: "lastSyntheticSample"),
                          let cached = try? JSONDecoder().decode(LabReading.self, from: data),
                          cached.presentationHistory == nil {
                    reading = LabReading.validatedSynthetic(value: cached.value,
                        measuredAt: cached.measuredAt, allowStale: true)
                } else {
                    reading = nil
                }
            } else {
                reading = .presentationDemo(mode, at: began)
            }
            let now = Date()
            let slot = reading.map { Int($0.measuredAt.timeIntervalSince1970) } ?? 0
            // Timeline creation is not evidence of actual on-screen rendering.
            Logger(subsystem: "pl.diabeatthis.glucose-lab", category: "widget")
                .notice("timeline mode=\(mode.rawValue, privacy: .public) slot=\(slot, privacy: .public) began=\(Int(began.timeIntervalSince1970), privacy: .public) finished=\(Int(now.timeIntervalSince1970), privacy: .public)")
            var entries = [LabEntry(date: now, reading: reading,
                isStale: reading.map { $0.staleAt <= now } ?? false)]
            if let reading, reading.staleAt > now {
                entries.append(LabEntry(date: reading.staleAt, reading: reading, isStale: true))
            }
            if let reading, reading.hideAt > now {
                entries.append(LabEntry(date: reading.hideAt, reading: nil))
            }
            let pushOnly = LabShared.defaults?.bool(forKey: "pushOnly") == true
            let next = pushOnly ? now.addingTimeInterval(1800)
                : Date(timeIntervalSince1970: (floor(now.timeIntervalSince1970 / 300) + 1) * 300)
            completion(Timeline(entries: entries, policy: .after(next)))
        }
    }
}

struct LabPushHandler: WidgetPushHandler {
    func pushTokenDidChange(_ pushInfo: WidgetPushInfo, widgets: [WidgetInfo]) {
        // Visible only in the lab's local app. Never log or commit tokens.
        LabShared.defaults?.set(widgets.isEmpty ? nil : pushInfo.token.map { String(format: "%02x", $0) }.joined(), forKey: "widgetToken")
    }
}

// One visual language for the synthetic widget and Live Activity.
// A stale sample is crossed out and neutral; never present its old trend/delta as current.
private enum GlanceStyle {
    static let ink = Color(red: 0.055, green: 0.10, blue: 0.16)
    static let surface = Color(red: 0.09, green: 0.18, blue: 0.25)
    static let accent = Color(red: 0.35, green: 0.88, blue: 0.82)
    static let muted = Color(red: 0.73, green: 0.82, blue: 0.88)

    // Match the existing diabeatthis GlucoseRangeColors palette. In accented
    // WidgetKit mode the host owns the colors; the range label remains visible.
    static func range(_ range: LabRange, dark: Bool) -> Color {
        switch range {
        case .inRange: return dark ? Color(red: 0.29, green: 0.87, blue: 0.50)
                                    : Color(red: 0.08, green: 0.50, blue: 0.24)
        case .above: return dark ? Color(red: 0.98, green: 0.75, blue: 0.14)
                                  : Color(red: 0.71, green: 0.33, blue: 0.04)
        case .below: return dark ? Color(red: 0.98, green: 0.44, blue: 0.52)
                                  : Color(red: 0.86, green: 0.15, blue: 0.15)
        }
    }
}

private struct LabBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "drop.fill")
                .foregroundStyle(GlanceStyle.accent)
            Text("DEMO")
                .tracking(1.0)
        }
        .font(.system(size: 11, weight: .semibold))
        .accessibilityLabel("Synthetic laboratory sample")
    }
}

private struct ReadingNumber: View {
    let reading: LabReading?
    let size: CGFloat
    var isStale: Bool = false
    var body: some View {
        Text(reading.map { String($0.value) } ?? "—")
            .font(.system(size: size, weight: .bold, design: .rounded))
            .monospacedDigit()
            .strikethrough(isStale && reading != nil)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .privacySensitive()
            .accessibilityLabel(reading.map {
                (isStale ? "Stale sample, " : "") + "\($0.value) milligrams per deciliter"
            } ?? "No recent sample")
    }
}

private struct ReadingTime: View {
    let reading: LabReading?
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: reading == nil ? "clock.badge.exclamationmark" : "clock")
                .accessibilityHidden(true)
            if let reading {
                Text(reading.measuredAt, style: .time)
            } else {
                Text("No recent sample")
            }
        }
        .font(.system(size: 11, weight: .medium))
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    }
}

private struct LabTrend: View {
    let reading: LabReading
    let size: CGFloat

    var body: some View {
        if let symbol = reading.demoTrendSymbol {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .privacySensitive()
                .accessibilityLabel(symbol == "arrow.right" ? "Synthetic steady trend" :
                    (symbol == "arrow.up.right" ? "Synthetic rising trend" : "Synthetic falling trend"))
        }
    }
}

private struct LabSparkline: View {
    let values: [Int]
    let tint: Color

    var body: some View {
        GeometryReader { geometry in
            if values.count > 1 {
                let low = Double(values.min() ?? 0)
                let span = max(10, Double((values.max() ?? 0)) - low)
                let w = max(1, geometry.size.width - 8)
                let h = max(1, geometry.size.height - 8)
                let points = values.enumerated().map { index, sample in
                    CGPoint(x: 4 + w * CGFloat(index) / CGFloat(values.count - 1),
                            y: 4 + h * (1 - CGFloat((Double(sample) - low) / span)))
                }
                ZStack {
                    Path { path in
                        path.move(to: CGPoint(x: 4, y: geometry.size.height - 4))
                        path.addLine(to: CGPoint(x: geometry.size.width - 4, y: geometry.size.height - 4))
                    }
                    .stroke(.primary.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                    Path { path in
                        guard let first = points.first else { return }
                        path.move(to: CGPoint(x: first.x, y: geometry.size.height - 4))
                        for point in points { path.addLine(to: point) }
                        if let last = points.last {
                            path.addLine(to: CGPoint(x: last.x, y: geometry.size.height - 4))
                        }
                        path.closeSubpath()
                    }
                    .fill(tint.opacity(0.14))
                    Path { path in
                        for (index, point) in points.enumerated() {
                            if index == 0 { path.move(to: point) }
                            else { path.addLine(to: point) }
                        }
                    }
                    .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    if let last = points.last {
                        Circle().fill(tint).frame(width: 5, height: 5).position(last)
                    }
                }
            }
        }
        .privacySensitive()
        .accessibilityLabel("Synthetic 30 minute history")
    }
}

private struct LabDelta: View {
    let reading: LabReading
    let wide: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("DELTA")
                .font(.system(size: wide ? 10 : 8, weight: .semibold))
                .tracking(0.8)
            if let delta = reading.delta {
                Text(delta > 0 ? "+\(delta)" : String(delta))
                    .font(.system(size: wide ? 25 : 20, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(wide ? "mg/dL / 5 min" : "5 min")
                    .font(.system(size: wide ? 10 : 9, weight: .medium))
            } else {
                Text("—").font(.headline)
            }
        }
        .privacySensitive()
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct LabGlanceContent: View {
    let reading: LabReading?
    var isStale: Bool = false
    let tint: Color
    let muted: Color
    let wide: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                LabBadge()
                Spacer(minLength: 0)
                Group {
                    if isStale || reading == nil {
                        Text(isStale ? "STALE" : "NO SAMPLE")
                    } else if let reading {
                        Text(reading.displayRange.rawValue.uppercased()).privacySensitive()
                    }
                }
                .font(.system(size: wide ? 12 : 9, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .foregroundStyle(reading == nil || isStale ? muted : tint)
            }
            Spacer(minLength: wide ? 0 : 1)
            if let reading, !isStale {
                HStack(alignment: .center, spacing: wide ? 14 : 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: wide ? 5 : 2) {
                            ReadingNumber(reading: reading, size: wide ? 37 : 33)
                                .foregroundStyle(tint)
                                .widgetAccentable()
                            LabTrend(reading: reading, size: wide ? 20 : 13)
                        }
                        Text("mg/dL")
                            .font(.system(size: wide ? 12 : 10, weight: .medium))
                            .foregroundStyle(muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    LabDelta(reading: reading, wide: wide)
                        .padding(6)
                        .background(.primary.opacity(0.085), in: RoundedRectangle(cornerRadius: wide ? 12 : 8))
                        .frame(width: wide ? 100 : 47)
                }
                if reading.syntheticHistory.count > 1 {
                    LabSparkline(values: reading.syntheticHistory, tint: tint)
                        .frame(height: wide ? 23 : 27)
                }
            } else {
                ReadingNumber(reading: reading, size: wide ? 40 : 36, isStale: isStale)
                    .foregroundStyle(muted)
                Text(isStale ? "mg/dL · Old reading" : "Awaiting sample")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(muted)
            }
            Spacer(minLength: wide ? 0 : 1)
            Rectangle().fill(.primary.opacity(0.16)).frame(height: 1)
            HStack {
                if wide, let reading {
                    HStack(spacing: 4) {
                        Image(systemName: "clock").accessibilityHidden(true)
                        if #available(iOS 27.0, *) {
                            Text(.durationOffset(to: reading.measuredAt),
                                 format: .units(allowed: [.minutes], width: .abbreviated,
                                                maximumUnitCount: 1, fractionalPart: .hide))
                                .multilineTextAlignment(.leading)
                                .frame(width: 52, alignment: .leading)
                        } else {
                            Text(reading.measuredAt, style: .time)
                        }
                    }
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.7)
                } else {
                    ReadingTime(reading: reading)
                }
                Spacer(minLength: 0)
                if let reading {
                    if !wide && isStale {
                        Text(reading.measuredAt, style: .relative)
                            .font(.system(size: 10, weight: .medium))
                    }
                    if !isStale && reading.syntheticHistory.count > 1 {
                        Text("30 min")
                            .font(.system(size: wide ? 10 : 9, weight: .medium))
                    }
                }
            }
            .foregroundStyle(muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct LabReadingView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    @Environment(\.colorScheme) private var colorScheme
    private var usesDarkSurface: Bool { renderingMode == .fullColor && showsBackground }
    private var readingTint: Color {
        if isStale { return .secondary }
        guard renderingMode == .fullColor, let reading else { return .primary }
        return GlanceStyle.range(reading.displayRange, dark: usesDarkSurface || colorScheme == .dark)
    }
    let reading: LabReading?
    var isStale: Bool = false
    var body: some View {
#if os(watchOS)
        Group {
            switch family {
            case .accessoryCircular:
                VStack(spacing: 1) {
                    Text(isStale ? "DEMO·OLD" : "DEMO")
                        .font(.system(size: 8, weight: .semibold))
                        .lineLimit(1).minimumScaleFactor(0.65)
                    HStack(spacing: 1) {
                        ReadingNumber(reading: reading, size: 18, isStale: isStale)
                            .widgetAccentable()
                            .foregroundStyle(readingTint)
                        if let reading, !isStale { LabTrend(reading: reading, size: 10) }
                    }
                    if let reading {
                        if isStale {
                            Text(reading.measuredAt, style: .relative)
                                .font(.system(size: 8, weight: .medium))
                                .lineLimit(1).minimumScaleFactor(0.6)
                        } else {
                            Text(reading.measuredAt, style: .time)
                                .font(.system(size: 8, weight: .medium))
                                .minimumScaleFactor(0.7)
                        }
                    } else {
                        Text("NO DATA").font(.system(size: 8, weight: .medium))
                    }
                }
            default:
                VStack(alignment: .leading, spacing: 2) {
                    Text(isStale ? "DEMO · STALE" : "DEMO · GLUCOSE")
                        .font(.system(size: 10, weight: .semibold))
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        ReadingNumber(reading: reading, size: 25, isStale: isStale)
                            .widgetAccentable()
                            .foregroundStyle(readingTint)
                        if let reading {
                            if !isStale { LabTrend(reading: reading, size: 12) }
                            Text("mg/dL").font(.system(size: 10, weight: .medium))
                        }
                    }
                    HStack(spacing: 4) {
                        ReadingTime(reading: reading)
                        if !isStale, let delta = reading?.delta {
                            Text(delta > 0 ? "Δ +\(delta)" : "Δ \(delta)")
                                .font(.system(size: 10, weight: .semibold))
                                .lineLimit(1)
                                .privacySensitive()
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .combine)
        .containerBackground(.fill.tertiary, for: .widget)
#else
        LabGlanceContent(reading: reading, isStale: isStale, tint: readingTint,
                         muted: usesDarkSurface ? GlanceStyle.muted : .secondary,
                         wide: family == .systemMedium)
        .foregroundStyle(usesDarkSurface ? .white : .primary)
        .containerBackground(for: .widget) {
            LinearGradient(colors: [GlanceStyle.surface, GlanceStyle.ink],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
#endif
    }
}

struct LabWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "GlucoseGlanceLab", provider: LabProvider()) { entry in
            LabReadingView(reading: entry.reading, isStale: entry.isStale)
        }
        .configurationDisplayName("Synthetic glucose lab")
        .description("Experimental five-minute update timing. No real glucose data.")
#if os(watchOS)
        .supportedFamilies([.accessoryCircular, .accessoryRectangular])
#else
        .supportedFamilies([.systemSmall, .systemMedium])
#endif
        .pushHandler(LabPushHandler.self)
    }
}

#if os(iOS)
private struct LabCompactActivity: View {
    let reading: LabReading?
    let isStale: Bool
    private var tint: Color {
        guard let reading, !isStale else { return GlanceStyle.muted }
        return GlanceStyle.range(reading.displayRange, dark: true)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 3) {
                Text("DEMO").font(.system(size: 8, weight: .bold))
                Group {
                    if isStale || reading == nil {
                        Text(isStale ? "STALE" : "NO SAMPLE")
                    } else if let reading {
                        Text(reading.displayRange.rawValue.uppercased()).privacySensitive()
                    }
                }
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(tint)
                Spacer(minLength: 0)
                ReadingTime(reading: reading)
            }
            HStack(spacing: 3) {
                ReadingNumber(reading: reading, size: 25, isStale: isStale)
                    .foregroundStyle(tint)
                if let reading, !isStale {
                    LabTrend(reading: reading, size: 12)
                }
                if reading != nil {
                    Text("mg/dL").font(.system(size: 9, weight: .medium))
                }
                Spacer(minLength: 2)
                if !isStale, let delta = reading?.delta {
                    Text(delta > 0 ? "Δ+\(delta)" : "Δ\(delta)")
                        .font(.system(size: 14, weight: .bold))
                        .privacySensitive()
                }
                if isStale, let reading {
                    Text(reading.measuredAt, style: .relative)
                        .font(.system(size: 9, weight: .medium))
                        .lineLimit(1)
                }
            }
            if !isStale, let reading, reading.syntheticHistory.count > 1 {
                LabSparkline(values: reading.syntheticHistory, tint: tint)
                    .frame(height: 12)
            }
        }
        .padding(4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.white)
        .accessibilityElement(children: .combine)
    }
}

// The lock screen has a system-controlled height; unlike widgets, its
// available vertical space must not depend on a flexible Spacer.
private struct LabLockScreenActivity: View {
    let reading: LabReading?
    let isStale: Bool
    private var tint: Color {
        guard let reading, !isStale else { return GlanceStyle.muted }
        return GlanceStyle.range(reading.displayRange, dark: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                LabBadge()
                Group {
                    if isStale || reading == nil {
                        Text(reading == nil ? "NO SAMPLE" : "STALE")
                    } else if let reading {
                        Text(reading.displayRange.rawValue.uppercased()).privacySensitive()
                    }
                }
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint)
                Spacer(minLength: 4)
                if let reading {
                    if #available(iOS 27.0, *) {
                        Text(.durationOffset(to: reading.measuredAt),
                             format: .units(allowed: [.minutes], width: .abbreviated,
                                            maximumUnitCount: 1, fractionalPart: .hide))
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 56, alignment: .trailing)
                    } else {
                        ReadingTime(reading: reading)
                    }
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            HStack(alignment: .center, spacing: 5) {
                ReadingNumber(reading: reading, size: 40, isStale: isStale)
                    .foregroundStyle(tint)
                if let reading {
                    if !isStale { LabTrend(reading: reading, size: 20) }
                    Text("mg/dL").font(.system(size: 11, weight: .medium))
                        .foregroundStyle(GlanceStyle.muted)
                }
                Spacer(minLength: 4)
                if !isStale, let delta = reading?.delta {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(delta > 0 ? "Δ+\(delta)" : "Δ\(delta)")
                            .font(.system(size: 23, weight: .bold))
                            .monospacedDigit()
                        Text("5 min").font(.system(size: 10, weight: .medium))
                            .foregroundStyle(GlanceStyle.muted)
                    }
                    .privacySensitive()
                }
            }
            if !isStale, let reading, reading.syntheticHistory.count > 1 {
                LabSparkline(values: reading.syntheticHistory, tint: tint)
                    .frame(height: 26)
                HStack {
                    ReadingTime(reading: reading)
                    Spacer(minLength: 4)
                    Text("30 min").font(.system(size: 10, weight: .medium))
                }
                .foregroundStyle(GlanceStyle.muted)
            } else {
                Text(reading == nil ? "Awaiting sample" : "Old reading")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(GlanceStyle.muted)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.white)
        .accessibilityElement(children: .combine)
    }
}

private struct LabActivityCard: View {
    @Environment(\.activityFamily) private var family
    let reading: LabReading?
    let isStale: Bool

    var body: some View {
        if family == .small {
            LabCompactActivity(reading: reading, isStale: isStale)
        } else {
            LabLockScreenActivity(reading: reading, isStale: isStale)
        }
    }
}

struct LabLiveActivity: Widget {
    private func reading(_ context: ActivityViewContext<LabActivityAttributes>) -> LabReading? {
        if context.attributes.cacheDriven == true {
            // Neutral cache-driven experiment only; this is not an Apple
            // contract that App Group reads occur on each remote rerender.
            return LabShared.cachedSynthetic()
        }
        guard let value = context.state.value, let seconds = context.state.measuredAtSeconds else { return nil }
        return LabReading.validatedSynthetic(value: value,
            measuredAt: Date(timeIntervalSince1970: Double(seconds)), allowStale: true)
    }

    private func stale(_ context: ActivityViewContext<LabActivityAttributes>) -> Bool {
        context.isStale || (reading(context).map { $0.staleAt <= Date() } ?? true)
    }

    private func tint(_ context: ActivityViewContext<LabActivityAttributes>) -> Color {
        guard !stale(context), let sample = reading(context) else { return GlanceStyle.muted }
        return GlanceStyle.range(sample.displayRange, dark: true)
    }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LabActivityAttributes.self) { context in
            LabActivityCard(reading: reading(context), isStale: stale(context))
                .activityBackgroundTint(GlanceStyle.ink)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 3) {
                        LabBadge()
                        if stale(context) { Text("STALE").font(.caption2.bold()) }
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if !stale(context), let delta = reading(context)?.delta {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(delta > 0 ? "Δ+\(delta)" : "Δ\(delta)")
                                .font(.title3.bold())
                            Text("5 min").font(.caption2)
                        }.privacySensitive()
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    HStack(spacing: 3) {
                        ReadingNumber(reading: reading(context), size: 30, isStale: stale(context))
                            .foregroundStyle(tint(context))
                        if !stale(context), let sample = reading(context) {
                            LabTrend(reading: sample, size: 16)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 6) {
                        ReadingTime(reading: reading(context))
                        if let sample = reading(context) {
                            Text("·")
                            Text(sample.measuredAt, style: .relative)
                                .font(.caption)
                        }
                    }
                    .foregroundStyle(GlanceStyle.muted)
                }
            } compactLeading: {
                VStack(spacing: 0) {
                    HStack(spacing: 2) {
                        ReadingNumber(reading: reading(context), size: 14, isStale: stale(context))
                            .foregroundStyle(tint(context))
                        if !stale(context), let sample = reading(context) {
                            LabTrend(reading: sample, size: 9)
                        }
                    }
                    HStack(spacing: 2) {
                        Text("D").font(.system(size: 7, weight: .bold))
                            .accessibilityLabel("Synthetic demo")
                        if !stale(context), let delta = reading(context)?.delta {
                            Text(delta > 0 ? "Δ+\(delta)" : "Δ\(delta)")
                                .font(.system(size: 10, weight: .semibold))
                                .monospacedDigit()
                                .privacySensitive()
                                .accessibilityLabel("Five minute delta \(delta)")
                        } else {
                            Text(reading(context) == nil ? "NO DATA" : "OLD")
                                .font(.system(size: 8, weight: .bold))
                        }
                    }
                    .foregroundStyle(GlanceStyle.muted)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: 40, height: 25)
            } compactTrailing: {
                if let sample = reading(context) {
                    Group {
                        if #available(iOS 27.0, *) {
                            Text(.durationOffset(to: sample.measuredAt),
                                 format: .units(allowed: [.minutes], width: .abbreviated,
                                                maximumUnitCount: 1, fractionalPart: .hide))
                                .multilineTextAlignment(.center)
                        } else {
                            Text(sample.measuredAt, style: .time)
                        }
                    }
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: 30, height: 25)
                } else {
                    Text("—").font(.system(size: 10, weight: .medium))
                        .frame(width: 20, height: 25)
                }
            } minimal: {
                Text("DEMO").font(.system(size: 8, weight: .bold))
            }
            .keylineTint(GlanceStyle.accent)
        }
        .supplementalActivityFamilies([.small])
    }
}
#endif

@main
struct LabWidgets: WidgetBundle {
    var body: some Widget {
        LabWidget()
#if os(iOS)
        LabLiveActivity()
#endif
    }
}
