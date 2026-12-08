#if os(iOS) && canImport(ActivityKit)
import ActivityKit
import Foundation

/// Phone-local ActivityKit session. No remote push payload or token.
@available(iOS 16.2, *)
public struct GlanceActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        public let snapshot: GlanceSnapshot
        public init(snapshot: GlanceSnapshot) { self.snapshot = snapshot }
    }
    public let generation: UUID
    public let startedAtMs: Int64?
    public init(generation: UUID, startedAtMs: Int64? = nil) {
        self.generation = generation; self.startedAtMs = startedAtMs
    }
}
#endif
