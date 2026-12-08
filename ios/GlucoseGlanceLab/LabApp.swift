import SwiftUI
import WidgetKit
#if os(iOS)
import ActivityKit
#endif

@main
struct GlucoseGlanceLabApp: App {
    var body: some Scene {
        WindowGroup { LabControls() }
    }
}

struct LabControls: View {
    @State private var widgetToken = ""
    @State private var activityToken = ""
    @State private var fixtureURL = LabShared.defaults?.string(forKey: "fixtureURL") ?? ""
    @State private var presentationMode = LabPresentationMode(
        rawValue: LabShared.defaults?.string(forKey: "presentationMode") ?? "") ?? .timing
    @State private var pushOnly = LabShared.defaults?.bool(forKey: "pushOnly") == true
    @State private var status = "Synthetic data only"
#if os(iOS)
    @State private var activityEnabled = false
    @State private var durationHours = 1
    @State private var activityBusy = false
    @State private var tokenTask: Task<Void, Never>?
    @State private var stopTask: Task<Void, Never>?
#endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Glucose Glance Lab").font(.headline)
                Text("SYNTHETIC — not for treatment")
                TextField("HTTPS synthetic fixture URL", text: $fixtureURL)
                Picker("Presentation", selection: $presentationMode) {
                    ForEach(LabPresentationMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                if presentationMode != .timing {
                    Text("Visual preview only – not a timing measurement.").font(.caption)
                }
                Toggle("Push experiment (30 min fallback)", isOn: $pushOnly)
                Button("Save experiment configuration") {
                    LabShared.defaults?.set(fixtureURL.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "fixtureURL")
                    LabShared.defaults?.set(pushOnly, forKey: "pushOnly")
                    LabShared.defaults?.set(presentationMode.rawValue, forKey: "presentationMode")
                    WidgetCenter.shared.reloadAllTimelines()
                }
                Button("Reload widget / read token") {
                    WidgetCenter.shared.reloadAllTimelines()
                    widgetToken = LabShared.defaults?.string(forKey: "widgetToken") ?? ""
                }
                if !widgetToken.isEmpty {
                    Text("Widget token (private)").font(.caption)
#if os(iOS)
                    Text(widgetToken).font(.caption2.monospaced()).textSelection(.enabled)
#else
                    Text(widgetToken).font(.caption2.monospaced())
#endif
                }
#if os(iOS)
                Toggle("Enable temporary Live Activity", isOn: $activityEnabled)
                    .accessibilityIdentifier("lab-enable-activity")
                    .disabled(activityBusy)
                    .onChange(of: activityEnabled) { _, enabled in
                        if !enabled { Task { await endActivities() } }
                    }
                if activityEnabled {
                    Picker("Monitoring duration", selection: $durationHours) {
                        ForEach([1, 2, 4, 8], id: \.self) { hours in
                            Text("\(hours) h").tag(hours)
                        }
                    }
                    Text("Dynamic Island is occupied while active. Automatic end is best effort; stop manually when finished.")
                        .font(.caption)
                    Button("Start synthetic Live Activity") { Task { await start(remote: true) } }
                        .disabled(activityBusy)
                    Button("Start neutral cache-driven activity (experiment)") { Task { await start(remote: true, neutral: true) } }
                        .disabled(activityBusy)
                    Button("Write synthetic cache only (no refresh)") {
                        if let data = try? JSONEncoder().encode(LabReading.synthetic()) {
                            LabShared.defaults?.set(data, forKey: "lastSyntheticSample")
                            LabShared.defaults?.set(LabShared.defaults?.string(forKey: "fixtureURL") ?? "", forKey: "lastSyntheticScope")
                            status = "Synthetic cache written — no Activity.update or widget reload"
                        }
                    }
                    Button("Start local synthetic activity (simulator)") { Task { await start(remote: false) } }
                        .accessibilityIdentifier("lab-start-local")
                        .disabled(activityBusy)
                }
                Button("End activities") { Task { await endActivities() } }
                    .disabled(activityBusy)
                if !activityToken.isEmpty {
                    Text("Activity token (private)").font(.caption)
                    Text(activityToken).font(.caption2.monospaced()).textSelection(.enabled)
                }
#endif
                Text(status).font(.caption).accessibilityIdentifier("lab-status")
            }
            .padding()
        }
#if os(iOS)
        .task {
            // A fresh lab session never silently restores an old Dynamic Island.
            if !activityEnabled && !Activity<LabActivityAttributes>.activities.isEmpty {
                await endActivities()
            }
        }
#endif
    }

#if os(iOS)
    @MainActor
    private func endActivities(updateStatus: Bool = true) async {
        tokenTask?.cancel()
        tokenTask = nil
        stopTask?.cancel()
        stopTask = nil
        for activity in Activity<LabActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        activityToken = ""
        LabShared.defaults?.removeObject(forKey: "activityToken")
        if updateStatus { status = "Synthetic activities ended" }
    }

    @MainActor
    private func start(remote: Bool, neutral: Bool = false) async {
        guard activityEnabled, !activityBusy else { return }
        activityBusy = true
        defer { activityBusy = false }
        await endActivities(updateStatus: false)
        guard activityEnabled else { return }
        let reading = LabReading.synthetic()
        let duration = TimeInterval(durationHours * 3600)
        do {
            let activity = try Activity.request(
                attributes: LabActivityAttributes(name: "Synthetic lab", cacheDriven: neutral),
                content: .init(state: neutral
                    ? .init(nonce: Int(Date().timeIntervalSince1970))
                    : .init(value: reading.value, measuredAtSeconds: Int(reading.measuredAt.timeIntervalSince1970)),
                    staleDate: neutral ? LabShared.cachedSynthetic()?.staleAt : reading.staleAt),
                pushType: remote ? .token : nil)
            stopTask = Task {
                do {
                    try await Task.sleep(for: .seconds(duration))
                    await endActivities()
                } catch { /* A newer session or explicit stop canceled this timer. */ }
            }
            if !remote {
                status = "Local synthetic activity active"
                return
            }
            status = neutral ? "Neutral cache-driven experiment — synthetic only" :
                (ActivityAuthorizationInfo().frequentPushesEnabled
                    ? "Frequent activity pushes enabled" : "Frequent activity pushes disabled")
            tokenTask = Task {
                for await token in activity.pushTokenUpdates {
                    guard !Task.isCancelled else { break }
                    activityToken = token.map { String(format: "%02x", $0) }.joined()
                    LabShared.defaults?.set(activityToken, forKey: "activityToken")
                }
            }
        } catch {
            status = "Activity unavailable"
        }
    }
#endif
}
