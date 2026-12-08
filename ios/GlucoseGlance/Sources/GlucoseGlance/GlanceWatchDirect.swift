import Foundation

/// Foreground-only WatchConnectivity request. The random epoch is already
/// present in the phone's latest context. Credentials never enter context.
public struct GlanceWatchDirectRequest: Codable, Equatable {
    public static let messageKey = "diabeatthis.glucoseGlance.direct.v1"
    public let nonce: UUID
    public let epoch: UUID
    public let token: String

    public init(nonce: UUID = UUID(), epoch: UUID, token: String) {
        self.nonce = nonce
        self.epoch = epoch
        self.token = token
    }

    public var valid: Bool {
        token.range(of: "^(?:[0-9a-f]{2}){16,128}$", options: .regularExpression) != nil
    }

    public static func decode(_ data: Data) -> Self? {
        guard data.count <= 2048, let request = try? JSONDecoder().decode(Self.self, from: data),
              request.valid else { return nil }
        return request
    }
}

/// A response is accepted only for the caller's outstanding live request,
/// current epoch and current WidgetKit token. No persistent transport.
public struct GlanceWatchDirectReply: Codable {
    public let nonce: UUID
    public let credential: GlanceWidgetCredentials

    public init(nonce: UUID, credential: GlanceWidgetCredentials) {
        self.nonce = nonce; self.credential = credential
    }

    public static func decode(_ data: Data, request: GlanceWatchDirectRequest,
                              currentEpoch: UUID?, currentToken: String?, nowMs: Int64) -> Self? {
        guard data.count <= 16384,
              let reply = try? JSONDecoder().decode(Self.self, from: data),
              reply.nonce == request.nonce, request.valid,
              request.epoch == currentEpoch, request.token == currentToken,
              reply.credential.generation == request.epoch,
              reply.credential.valid(nowMs: nowMs) else { return nil }
        return reply
    }
}


/// Distinct message for preparation and durable Watch Keychain staging. Its nonce is
/// persisted on the phone only until acknowledged or revoked on timeout.
public struct GlanceWatchDirectAck: Codable {
    public static let messageKey = "diabeatthis.glucoseGlance.directAck.v1"
    public let epoch: UUID
    public let nonce: UUID
    public let phase: Phase
    public enum Phase: String, Codable { case prepared, activated }

    public init(epoch: UUID, nonce: UUID, phase: Phase) {
        self.epoch = epoch; self.nonce = nonce; self.phase = phase
    }

    public static func decode(_ data: Data) -> Self? {
        guard data.count <= 1024 else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}

/// Single completion gate for WCSession callback vs timeout.
public final class GlanceWatchReplyGate<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var callback: ((T) -> Void)?
    public init(_ callback: @escaping (T) -> Void) { self.callback = callback }
    public func finish(_ result: T) {
        lock.lock()
        let completion = callback
        callback = nil
        lock.unlock()
        completion?(result)
    }
}
