import Foundation

/// Latest-state-only payload for a paired watch. Never sent to Firebase/APNs.
public struct GlanceWatchTransfer: Codable, Equatable {
    public static let contextKey = "diabeatthis.glucoseGlance.v1"
    public let installation: UUID
    public let revision: Int64
    public let snapshot: GlanceSnapshot?
    /// Opaque activation epoch, never a credential. A new opt-in uses a new UUID.
    public let directEpoch: UUID?

    public init(installation: UUID, revision: Int64, snapshot: GlanceSnapshot?, directEpoch: UUID? = nil) {
        self.installation = installation
        self.revision = revision
        self.snapshot = snapshot
        self.directEpoch = directEpoch
    }

    public func encoded() throws -> Data { try JSONEncoder().encode(self) }

    public static func decode(_ data: Data, nowMs: Int64) -> Self? {
        guard data.count <= 16_384, let message = try? JSONDecoder().decode(Self.self, from: data),
              message.revision > 0 else { return nil }
        // An expired sample still advances the watermark, preventing a delayed
        // older update from restoring a number after a clear or timeout.
        if let snapshot = message.snapshot {
            if snapshot.state(nowMs: nowMs) == .unavailable {
                return Self(installation: message.installation, revision: message.revision, snapshot: nil, directEpoch: message.directEpoch)
            }
        }
        return message
    }
}

/// The watch application is the only writer; its WidgetKit extension reads.
public final class GlanceWatchStore {
    private static let lock = NSLock()
    private let file: URL
    private struct Envelope: Codable {
        let message: GlanceWatchTransfer
        let retiredInstallations: Set<UUID>
    }

    public init(directory: URL) {
        file = directory.appendingPathComponent("glucose-glance-watch-v1.json")
    }

    private func read() -> Envelope? {
        guard let data = try? Data(contentsOf: file), data.count <= 16_384 else { return nil }
        return try? JSONDecoder().decode(Envelope.self, from: data)
    }

    public func receive(_ data: Data, nowMs: Int64) throws -> Bool {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard let message = GlanceWatchTransfer.decode(data, nowMs: nowMs) else { return false }
        let current = read()
        var retired = current?.retiredInstallations ?? []
        if let previous = current?.message {
            if previous.installation == message.installation {
                guard message.revision > previous.revision else { return false }
            } else {
                // Called only for WCSession's latest context from the current
                // paired phone. Reject subsequent callbacks from retired phones.
                guard !retired.contains(message.installation), retired.count < 128 else { return false }
                retired.insert(previous.installation)
            }
        }
        try write(Envelope(message: message, retiredInstallations: retired))
        return true
    }

    /// A paired session with no current glucose context must not revive
    /// the retained direct grant. Preserve the old revision as a watermark.
    @discardableResult
    public func clearCurrentContext() throws -> Bool {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard let current = read(), current.message.directEpoch != nil || current.message.snapshot != nil else { return false }
        let tombstone = GlanceWatchTransfer(installation: current.message.installation,
            revision: current.message.revision, snapshot: nil)
        try write(Envelope(message: tombstone, retiredInstallations: current.retiredInstallations))
        return true
    }

    private func write(_ envelope: Envelope) throws {
        let data = try JSONEncoder().encode(envelope)
        #if os(iOS) || os(watchOS)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: file, options: .atomic)
        #endif
        var url = file
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do { try url.setResourceValues(values) }
        catch { try? FileManager.default.removeItem(at: file); throw error }
    }

    public func directEpoch() -> UUID? {
        Self.lock.lock(); defer { Self.lock.unlock() }
        return read()?.message.directEpoch
    }

    public func snapshot(nowMs: Int64) -> GlanceSnapshot? {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard let snapshot = read()?.message.snapshot, snapshot.state(nowMs: nowMs) != .unavailable else { return nil }
        return snapshot
    }
}
