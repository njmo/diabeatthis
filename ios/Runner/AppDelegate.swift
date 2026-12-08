import Flutter
import UIKit
import UserNotifications
import flutter_local_notifications
import WatchConnectivity
import WidgetKit
import ActivityKit
import GlucoseGlance

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let caregiverWatch = CaregiverWatchBridge()
  private let glucoseGlance = GlucoseGlanceBridge()
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    caregiverWatch.glanceDirectAck = { [weak self] session, data, reply in
      guard let self else { reply([:]); return }
      self.glucoseGlance.ackWatch(session: session, data: data, reply: reply)
    }
    caregiverWatch.glanceDirect = { [weak self] session, data, reply in
      guard let self else { reply([:]); return }
      self.glucoseGlance.provisionWatch(session: session, data: data, reply: reply)
    }
    caregiverWatch.glanceRefresh = { [weak self] in self?.glucoseGlance.syncWatch() }
    caregiverWatch.activate()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    FlutterLocalNotificationsPlugin.setPluginRegistrantCallback { registry in
      GeneratedPluginRegistrant.register(with: registry)
    }
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let messenger = engineBridge.applicationRegistrar.messenger()
    caregiverWatch.connect(messenger)
    glucoseGlance.connect(messenger)
  }
}

private final class CaregiverWatchBridge: NSObject, WCSessionDelegate {
  private var channel: FlutterMethodChannel?
  var glanceRefresh: (() -> Void)?
  var glanceDirect: ((WCSession, Data, @escaping ([String: Any]) -> Void) -> Void)?
  var glanceDirectAck: ((WCSession, Data, @escaping ([String: Any]) -> Void) -> Void)?

  func activate() {
    guard WCSession.isSupported() else { return }
    WCSession.default.delegate = self
    WCSession.default.activate()
  }

  func connect(_ messenger: FlutterBinaryMessenger) {
    guard WCSession.isSupported() else { return }
    let channel = FlutterMethodChannel(name: "pl.diabeatthis.app/meal_decision_watch", binaryMessenger: messenger)
    self.channel = channel
    channel.setMethodCallHandler { call, result in
      // Wear-only requests made by the shared runtime have no iOS implementation.
      if call.method == "inboxChanged" {
        result(nil)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
    if state == .activated {
      DispatchQueue.main.async { [weak self] in self?.glanceRefresh?() }
    }
  }
  func sessionWatchStateDidChange(_ session: WCSession) {
    DispatchQueue.main.async { [weak self] in self?.glanceRefresh?() }
  }
  func sessionDidBecomeInactive(_ session: WCSession) {}
  func sessionDidDeactivate(_ session: WCSession) { session.activate() }

  func session(_ session: WCSession, didReceiveMessage message: [String: Any],
               replyHandler: @escaping ([String: Any]) -> Void) {
    DispatchQueue.main.async { [weak self] in
      if let data = message[GlanceWatchDirectAck.messageKey] as? Data {
        guard message.count == 1, let handler = self?.glanceDirectAck else { replyHandler([:]); return }
        handler(session, data, replyHandler)
        return
      }
      if let data = message[GlanceWatchDirectRequest.messageKey] as? Data {
        guard message.count == 1, let handler = self?.glanceDirect else { replyHandler([:]); return }
        handler(session, data, replyHandler)
        return
      }
      guard let channel = self?.channel else {
        replyHandler(["status": "phoneNotReady"])
        return
      }
      channel.invokeMethod("exchangeAppleWatchCaregiver", arguments: message) { response in
        // WatchConnectivity accepts property-list values. JSON Data preserves
        // nulls in the existing Dart protocol without altering its wire format.
        guard let response = response as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: response) else {
          replyHandler(["status": "phoneNotReady"])
          return
        }
        replyHandler(["payload": data])
      }
    }
  }
}


// Local-only presentation. Missing App Group must not fall back to an insecure store.
private final class GlucoseGlanceBridge {
  private var channel: FlutterMethodChannel?
  private static let group = "group.pl.diabeatthis.app.glucose-glance"
  private static let kind = "CaregiverGlucoseGlance"
  private static let revisionKey = "glucoseGlanceWatchRevision"
  private static let installationKey = "glucoseGlanceWatchInstallation"
  private var watchAuthorized = false
  private var watchRetryScheduled = false
  private static let watchDirectScopeKey = "glucoseGlanceWatchDirectScope"
  private static let watchDirectEpochKey = "glucoseGlanceWatchDirectEpoch"
  private var directProvisioning = false
  private static let stoppedActivitiesKey = "glucoseGlanceStoppedActivities"
  private var blockedActivityIDs = Set(UserDefaults.standard.stringArray(forKey: "glucoseGlanceStoppedActivities") ?? [])

  private func fenceStoppedActivities(_ ids: [String]) {
    blockedActivityIDs.formUnion(ids)
    // Only one activity may be active. Retain the stopped IDs across a crash
    // until ActivityKit confirms they no longer exist.
    UserDefaults.standard.set(Array(blockedActivityIDs), forKey: Self.stoppedActivitiesKey)
  }

  private func reconcileStoppedActivities() {
    guard #available(iOS 16.2, *) else { return }
    let activities = Activity<GlanceActivityAttributes>.activities
    let present = Set(activities.map(\.id))
    blockedActivityIDs.formIntersection(present)
    UserDefaults.standard.set(Array(blockedActivityIDs), forKey: Self.stoppedActivitiesKey)
    let stopping = activities.filter { blockedActivityIDs.contains($0.id) }
    Task { @MainActor in
      for activity in stopping { await activity.end(nil, dismissalPolicy: .immediate) }
    }
  }

  private var watchDirectEpoch: UUID? {
    guard let scope = UserDefaults.standard.string(forKey: Self.watchDirectScopeKey),
          let generation = UUID(uuidString: scope), store?.matches(generation: generation) == true,
          let epoch = UserDefaults.standard.string(forKey: Self.watchDirectEpochKey) else { return nil }
    return UUID(uuidString: epoch)
  }

  private func clearWatchDirect() {
    UserDefaults.standard.removeObject(forKey: Self.watchDirectEpochKey)
    UserDefaults.standard.removeObject(forKey: Self.watchDirectScopeKey)
  }

  /// Watch starts via an explicit tap; no unsolicited credential transfers.
  /// Use only the reply to this live message, never applicationContext.
  func provisionWatch(session: WCSession, data: Data, reply: @escaping ([String: Any]) -> Void) {
    guard #available(iOS 26.0, *), UIApplication.shared.applicationState == .active,
          session.activationState == .activated, session.isPaired, session.isWatchAppInstalled,
          session.isReachable, !directProvisioning,
          let request = GlanceWatchDirectRequest.decode(data), request.epoch == watchDirectEpoch,
          let channel else { reply([:]); return }
    directProvisioning = true
    let started = DispatchTime.now().uptimeNanoseconds
    channel.invokeMethod("provisionWatchGlucose", arguments: [
      "epoch": request.epoch.uuidString, "token": request.token, "nonce": request.nonce.uuidString
    ]) { [weak self] value in
      guard let self else { reply([:]); return }
      self.directProvisioning = false
      guard UIApplication.shared.applicationState == .active, session.isPaired,
            session.isWatchAppInstalled, session.isReachable, request.epoch == self.watchDirectEpoch,
            DispatchTime.now().uptimeNanoseconds - started < 30_000_000_000,
            let project = GlanceWidgetRefresh.configuredProject(),
            let value = value as? [String: Any],
            let url = value["sourceURL"] as? String, let token = value["sourceToken"] as? String,
            let grant = value["grant"] as? String, let expires = value["expiresAtMs"] as? Int64 else {
        reply([:]); return
      }
      let credential = GlanceWidgetCredentials(generation: request.epoch, sourceURL: url,
        sourceToken: token, grant: grant, expiresAtMs: expires, project: project)
      guard credential.valid(nowMs: Int64(Date().timeIntervalSince1970 * 1000)),
            let encoded = try? JSONEncoder().encode(GlanceWatchDirectReply(nonce: request.nonce, credential: credential)) else {
        reply([:]); return
      }
      reply([GlanceWatchDirectRequest.messageKey: encoded])
    }
  }

  func ackWatch(session: WCSession, data: Data, reply: @escaping ([String: Any]) -> Void) {
    guard #available(iOS 26.0, *), UIApplication.shared.applicationState == .active,
          session.activationState == .activated, session.isPaired, session.isWatchAppInstalled,
          let ack = GlanceWatchDirectAck.decode(data), ack.epoch == watchDirectEpoch,
          let channel else { reply([:]); return }
    channel.invokeMethod("ackWatchGlucose", arguments: [
      "epoch": ack.epoch.uuidString, "nonce": ack.nonce.uuidString, "phase": ack.phase.rawValue
    ]) { value in reply(["accepted": value as? Bool == true]) }
  }

  private var widgetVault: GlanceWidgetVault { GlanceWidgetVault(group: Self.group) }

  /// Called on the main queue; send only the current native snapshot, never
  /// capture an older value in a queued closure. WC application context
  /// coalesces updates while the paired watch is not reachable.
  func syncWatch(allowRetry: Bool = true) {
    guard WCSession.isSupported() else { return }
    let session = WCSession.default
    guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    let previous = UserDefaults.standard.object(forKey: Self.revisionKey) as? Int64 ?? 0
    guard previous < Int64.max else { return }
    let revision = max(now, previous + 1)
    UserDefaults.standard.set(revision, forKey: Self.revisionKey)
    let installation: UUID
    if let raw = UserDefaults.standard.string(forKey: Self.installationKey), let stored = UUID(uuidString: raw) {
      installation = stored
    } else {
      installation = UUID()
      UserDefaults.standard.set(installation.uuidString, forKey: Self.installationKey)
    }
    let transfer = GlanceWatchTransfer(installation: installation, revision: revision, snapshot: watchAuthorized ? store?.snapshot(nowMs: now) : nil, directEpoch: watchDirectEpoch)
    guard let data = try? transfer.encoded() else { return }
    var context = session.applicationContext
    context[GlanceWatchTransfer.contextKey] = data
    do {
      try session.updateApplicationContext(context)
    } catch {
      // A bounded retry only while visible; activation/state changes will
      // also resend the current state, never the captured obsolete payload.
      guard allowRetry, !watchRetryScheduled, UIApplication.shared.applicationState == .active else { return }
      watchRetryScheduled = true
      DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
        guard let self else { return }
        self.watchRetryScheduled = false
        if UIApplication.shared.applicationState == .active { self.syncWatch(allowRetry: false) }
      }
    }
  }

  private var store: GlanceStore? {
    FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.group)
      .map { GlanceStore(directory: $0) }
  }

  private func generation(_ scope: Any?) -> UUID? {
    guard let scope = scope as? String,
          let suffix = scope.split(separator: "|").last else { return nil }
    return UUID(uuidString: String(suffix))
  }

  func connect(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "pl.diabeatthis.app/glucose_glance", binaryMessenger: messenger)
    self.channel = channel
    self.reconcileStoppedActivities()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(FlutterError(code: "not_ready", message: nil, details: nil)); return }
      if call.method == "available" {
        guard #available(iOS 17.0, *),
              let plugIns = Bundle.main.builtInPlugInsURL,
              FileManager.default.fileExists(atPath: plugIns.appendingPathComponent("CaregiverGlucoseWidget.appex").path)
        else { result(false); return }
        result(self.store != nil); return
      }
      guard let store = self.store else {
        // This also permits logout/cleanup on builds without the capability.
        if call.method == "clear" || (call.method == "configure" && (call.arguments == nil || call.arguments is NSNull)) {
          result(nil)
        } else {
          result(FlutterError(code: "glance_unavailable", message: nil, details: nil))
        }
        return
      }
      do {
        switch call.method {
        case "configure":
          let generation = self.generation(call.arguments)
          guard generation != nil || call.arguments == nil || call.arguments is NSNull else {
            result(FlutterError(code: "invalid_scope", message: nil, details: nil)); return
          }
          let changed = generation.map { !store.matches(generation: $0) } ?? true
          try store.configure(generation: generation)
          if changed { try? self.widgetVault.clearCredentials(); self.clearWatchDirect() }
          self.watchAuthorized = false
          WidgetCenter.shared.reloadTimelines(ofKind: Self.kind)
          self.syncWatch()
          self.endActivities(except: generation, completion: { result(nil) })
        case "publish", "publishFromActivitySignal":
          let now = Int64(Date().timeIntervalSince1970 * 1000)
          guard let data = call.arguments as? [String: Any],
                let generation = self.generation(data["scope"]),
                let snapshot = GlanceSnapshot.decode(platform: data, nowMs: now) else { result(false); return }
          if call.method == "publishFromActivitySignal" {
            guard let activity = self.activitySession(generation: generation),
                  activity["id"] as? String == data["activityId"] as? String,
                  activity["expiresAtMs"] as? Int64 == data["activityExpiresAtMs"] as? Int64 else {
              result(false); return
            }
          }
          let accepted = try store.publish(generation: generation, snapshot: snapshot, nowMs: now)
          if accepted {
            self.watchAuthorized = true
            self.updateActivity(generation: generation)
            WidgetCenter.shared.reloadTimelines(ofKind: Self.kind)
            self.syncWatch()
          }
          result(accepted)
        case "clear":
          guard let generation = self.generation(call.arguments) else {
            result(FlutterError(code: "invalid_scope", message: nil, details: nil)); return
          }
          if try store.clear(generation: generation) {
            self.watchAuthorized = false
            self.clearWatchDirect()
            try? self.widgetVault.clearCredentials()
          } else if self.widgetVault.credentials()?.generation == generation {
            try? self.widgetVault.clearCredentials()
          }
          WidgetCenter.shared.reloadTimelines(ofKind: Self.kind)
          self.syncWatch()
          self.endActivity(generation: generation, completion: { result(nil) })
        case "setWatchDirectEpoch":
          guard let data = call.arguments as? [String: Any], let generation = self.generation(data["scope"]) else { result(false); return }
          if let raw = data["epoch"] as? String {
            guard #available(iOS 26.0, *), store.matches(generation: generation),
                  let epoch = UUID(uuidString: raw) else { result(false); return }
            UserDefaults.standard.set(generation.uuidString, forKey: Self.watchDirectScopeKey)
            UserDefaults.standard.set(epoch.uuidString, forKey: Self.watchDirectEpochKey)
          } else if UserDefaults.standard.string(forKey: Self.watchDirectScopeKey) == generation.uuidString {
            self.clearWatchDirect()
          }
          self.syncWatch()
          result(true)
        case "widgetPushProject":
          result(GlanceWidgetRefresh.configuredProject())
        case "widgetPushSupported":
          if #available(iOS 26.0, *) { result(true) } else { result(false) }
        case "widgetPushToken":
          if #available(iOS 26.0, *) { result(self.widgetVault.widgetToken()) }
          else { result(nil) }
        case "widgetCredentialExpiry":
          guard let generation = self.generation(call.arguments),
                let credential = self.widgetVault.credentials(), credential.generation == generation,
                store.matchesWidgetCredential(generation: generation, revision: credential.revision) else { result(nil); return }
          result(credential.expiresAtMs)
        case "installWidgetCredentials":
          guard #available(iOS 26.0, *), UIApplication.shared.applicationState == .active,
                let project = GlanceWidgetRefresh.configuredProject(),
                let data = call.arguments as? [String: Any], let generation = self.generation(data["scope"]),
                store.matches(generation: generation),
                let sourceURL = data["sourceURL"] as? String, let token = data["sourceToken"] as? String,
                let grant = data["grant"] as? String, let expiresAtMs = data["expiresAtMs"] as? Int64,
                let expectedToken = data["expectedToken"] as? String else { result(false); return }
          let credential = GlanceWidgetCredentials(generation: generation, sourceURL: sourceURL,
            sourceToken: token, grant: grant, expiresAtMs: expiresAtMs, project: project)
          guard credential.valid(nowMs: Int64(Date().timeIntervalSince1970*1000)) else { result(false); return }
          let installed = try store.installWidgetCredential(generation: generation, revision: credential.revision) {
            guard self.widgetVault.widgetToken() == expectedToken else { throw CocoaError(.userCancelled) }
            try self.widgetVault.setCredentials(credential)
          }
          if installed { WidgetCenter.shared.reloadTimelines(ofKind: Self.kind) }
          result(installed)
        case "clearWidgetCredentials":
          guard let generation = self.generation(call.arguments) else { result(nil); return }
          try store.clearWidgetCredential(generation: generation) {
            if self.widgetVault.credentials()?.generation == generation { try self.widgetVault.clearCredentials() }
          }
          result(nil)
        case "liveActivityAvailable":
          if #available(iOS 18.0, *) {
            result(ActivityAuthorizationInfo().areActivitiesEnabled)
          } else { result(false) }
        case "startLiveActivity":
          guard let generation = self.generation(call.arguments) else { result(false); return }
          result(self.startActivity(generation: generation))
        case "liveActivitySession":
          guard let generation = self.generation(call.arguments) else { result(nil); return }
          result(self.activitySession(generation: generation))
        case "stopLiveActivity":
          if #available(iOS 16.2, *) {
            let activities = Activity<GlanceActivityAttributes>.activities
            self.fenceStoppedActivities(activities.map(\.id))
            Task { @MainActor in
              for activity in activities { await activity.end(nil, dismissalPolicy: .immediate) }
              result(nil)
            }
          } else { result(nil) }
        case "liveActivityActive":
          if #available(iOS 16.2, *) {
            result(Activity<GlanceActivityAttributes>.activities.contains { ($0.activityState == .active || $0.activityState == .stale) && !self.blockedActivityIDs.contains($0.id) })
          } else { result(false) }
        default:
          result(FlutterMethodNotImplemented)
        }
      } catch {
        result(FlutterError(code: "glance_storage_failed", message: nil, details: nil))
      }
    }
  }

  private func activitySession(generation: UUID) -> [String: Any]? {
    guard #available(iOS 16.2, *) else { return nil }
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    guard let activity = Activity<GlanceActivityAttributes>.activities.first(where: {
      $0.attributes.generation == generation && !blockedActivityIDs.contains($0.id) &&
      ($0.activityState == .active || $0.activityState == .stale)
    }), let startedAt = activity.attributes.startedAtMs,
          startedAt > 0, startedAt <= now, now - startedAt < 28_800_000 else { return nil }
    return ["id": activity.id, "expiresAtMs": startedAt + 28_800_000]
  }

  private func startActivity(generation: UUID) -> [String: Any]? {
    guard #available(iOS 18.0, *), UIApplication.shared.applicationState == .active,
          ActivityAuthorizationInfo().areActivitiesEnabled else { return nil }
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    guard let reading = store?.snapshot(nowMs: now, generation: generation),
          reading.state(nowMs: now) == .fresh else { return nil }
    if let existing = activitySession(generation: generation) { return existing }
    let activities = Activity<GlanceActivityAttributes>.activities.filter {
      $0.activityState == .active || $0.activityState == .stale
    }
    // Explicit, foreground-only user action. Never start from a signal.
    guard activities.isEmpty else { return nil }
    let content = ActivityContent(state: GlanceActivityAttributes.ContentState(snapshot: reading),
                                  staleDate: Date(timeIntervalSince1970: Double(reading.staleAtMs) / 1000))
    guard let activity = try? Activity.request(attributes: GlanceActivityAttributes(generation: generation, startedAtMs: now),
                                  content: content, pushType: nil) else { return nil }
    return ["id": activity.id, "expiresAtMs": now + 28_800_000]
  }

  private func updateActivity(generation: UUID) {
    guard #available(iOS 16.2, *) else { return }
    Task { @MainActor [weak self] in
      let now = Int64(Date().timeIntervalSince1970 * 1000)
      guard let reading = self?.store?.snapshot(nowMs: now, generation: generation),
            reading.state(nowMs: now) == .fresh else { return }
      let content = ActivityContent(state: GlanceActivityAttributes.ContentState(snapshot: reading),
                                    staleDate: Date(timeIntervalSince1970: Double(reading.staleAtMs) / 1000))
      for activity in Activity<GlanceActivityAttributes>.activities where activity.attributes.generation == generation && self?.blockedActivityIDs.contains(activity.id) != true {
        await activity.update(content)
      }
    }
  }

  private func endActivity(generation: UUID, completion: @escaping () -> Void) {
    guard #available(iOS 16.2, *) else { completion(); return }
    let activities = Activity<GlanceActivityAttributes>.activities.filter { $0.attributes.generation == generation }
    fenceStoppedActivities(activities.map(\.id))
    Task { @MainActor in
      for activity in activities { await activity.end(nil, dismissalPolicy: .immediate) }
      completion()
    }
  }

  private func endActivities(except generation: UUID?, completion: @escaping () -> Void) {
    guard #available(iOS 16.2, *) else { completion(); return }
    let activities = Activity<GlanceActivityAttributes>.activities.filter { $0.attributes.generation != generation }
    fenceStoppedActivities(activities.map(\.id))
    Task { @MainActor in
      for activity in activities { await activity.end(nil, dismissalPolicy: .immediate) }
      completion()
    }
  }

}
