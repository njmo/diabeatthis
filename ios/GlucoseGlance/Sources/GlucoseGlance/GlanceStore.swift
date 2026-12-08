import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Runner and WidgetKit may write. Generation checks and atomic replacement share a cross-process lock.
/// The persistent generation is a random UUID, never UID/family/credentials.
public final class GlanceStore {
    private struct Envelope: Codable {
        let generation: UUID
        let snapshot: GlanceSnapshot?
        var widgetRevision: UUID? = nil
    }
    private let file: URL
    private let lockFile: URL
    // Process-local lock also serializes instances before taking the file lock.
    private static let lock = NSLock()

    public init(directory: URL) {
        file = directory.appendingPathComponent("glucose-glance-v1.json")
        lockFile = directory.appendingPathComponent("glucose-glance-v1.lock")
    }

    private func withLock<T>(_ action: () throws -> T) throws -> T {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let fd = open(lockFile.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(fd) }
        // Never block a widget indefinitely if a process is suspended.
        var locked = false
        for _ in 0..<50 {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { locked = true; break }
            if errno != EWOULDBLOCK && errno != EAGAIN { break }
            usleep(20_000)
        }
        guard locked else { throw CocoaError(.fileLocking) }
        defer { flock(fd, LOCK_UN) }
        return try action()
    }

    public func matches(generation: UUID) -> Bool {
        (try? withLock { read()?.generation == generation }) ?? false
    }

    private func read() -> Envelope? {
        guard let data = try? Data(contentsOf: file), data.count <= 16_384 else { return nil }
        return try? JSONDecoder().decode(Envelope.self, from: data)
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
        do {
            try url.setResourceValues(values)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    public func configure(generation: UUID?) throws {
        try withLock {
            if let generation {
                if read()?.generation != generation {
                    try write(Envelope(generation: generation, snapshot: nil))
                }
            } else if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
        }
    }

    public func publish(generation: UUID, snapshot: GlanceSnapshot, nowMs: Int64) throws -> Bool {
        try withLock {
            guard let current = read(), current.generation == generation,
                  snapshot.state(nowMs: nowMs) == .fresh else { return false }
            if let old = current.snapshot, old.valid(nowMs: nowMs), old.measuredAtMs >= snapshot.measuredAtMs {
                return old.measuredAtMs == snapshot.measuredAtMs &&
                    old.mgDl == snapshot.mgDl && old.direction == snapshot.direction
            }
            try write(Envelope(generation: generation, snapshot: snapshot, widgetRevision: current.widgetRevision))
            return true
        }
    }

    @discardableResult
    public func clear(generation: UUID) throws -> Bool {
        try withLock {
            guard read()?.generation == generation else { return false }
            try FileManager.default.removeItem(at: file)
            return true
        }
    }

    public func matchesWidgetCredential(generation: UUID, revision: UUID) -> Bool {
        (try? withLock {
            let current = read()
            return current?.generation == generation && current?.widgetRevision == revision
        }) ?? false
    }

    // Install and revoke share the same cross-process lock as widget publication.
    // Credentials live in Keychain; the file retains only an opaque revision.
    public func installWidgetCredential(generation: UUID, revision: UUID, install: () throws -> Void) throws -> Bool {
        try withLock {
            guard var current = read(), current.generation == generation else { return false }
            try install()
            current.widgetRevision = revision
            try write(current)
            return true
        }
    }

    public func clearWidgetCredential(generation: UUID? = nil, clear: () throws -> Void) throws {
        try withLock {
            if var current = read() {
                guard generation == nil || current.generation == generation else { return }
                current.widgetRevision = nil
                try write(current)
            } else if generation != nil { return }
            try clear()
        }
    }

    public func publishWidget(generation: UUID, revision: UUID, snapshot: GlanceSnapshot, nowMs: Int64) throws -> Bool {
        try withLock {
            guard let current = read(), current.generation == generation, current.widgetRevision == revision,
                  snapshot.state(nowMs: nowMs) == .fresh else { return false }
            if let old = current.snapshot, old.valid(nowMs: nowMs), old.measuredAtMs >= snapshot.measuredAtMs {
                return old.measuredAtMs == snapshot.measuredAtMs && old.mgDl == snapshot.mgDl && old.direction == snapshot.direction
            }
            try write(Envelope(generation:generation,snapshot:snapshot,widgetRevision:revision))
            return true
        }
    }

    public func invalidateWidgetSnapshot(generation: UUID, revision: UUID) throws {
        try withLock {
            guard let current = read(), current.generation == generation, current.widgetRevision == revision else { return }
            try write(Envelope(generation:generation,snapshot:nil,widgetRevision:revision))
        }
    }

    public func snapshot(nowMs: Int64, generation: UUID? = nil) -> GlanceSnapshot? {
        try? withLock {
            guard let envelope = read(), generation == nil || envelope.generation == generation,
                  let snapshot = envelope.snapshot, snapshot.state(nowMs: nowMs) != .unavailable else { return nil }
            return snapshot
        }
    }
}
