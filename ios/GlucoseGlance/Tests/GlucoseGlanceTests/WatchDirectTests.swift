import XCTest
@testable import GlucoseGlance

final class WatchDirectTests: XCTestCase {
    private let now: Int64 = 1_800_000_000_000

    func testPairedReplyBindsNonceEpochTokenAndExpiry() throws {
        let epoch = UUID(), token = String(repeating: "ab", count: 32)
        let request = GlanceWatchDirectRequest(epoch: epoch, token: token)
        let credential = GlanceWidgetCredentials(generation: epoch,
            sourceURL: "https://fixture.example.invalid", sourceToken: "synthetic-read-only",
            grant: String(repeating: "B", count: 43), expiresAtMs: now + 3600_000)
        let reply = GlanceWatchDirectReply(nonce: request.nonce, credential: credential)
        let data = try JSONEncoder().encode(reply)
        XCTAssertEqual(GlanceWatchDirectRequest.decode(try JSONEncoder().encode(request)), request)
        XCTAssertNotNil(GlanceWatchDirectReply.decode(data, request: request,
            currentEpoch: epoch, currentToken: token, nowMs: now))
        XCTAssertNil(GlanceWatchDirectReply.decode(data, request: request,
            currentEpoch: UUID(), currentToken: token, nowMs: now))
        XCTAssertNil(GlanceWatchDirectReply.decode(data, request: request,
            currentEpoch: epoch, currentToken: nil, nowMs: now))
        XCTAssertNil(GlanceWatchDirectReply.decode(data, request: request,
            currentEpoch: epoch, currentToken: token, nowMs: now + 3600_000))
        XCTAssertNil(GlanceWatchDirectReply.decode(data, request: GlanceWatchDirectRequest(epoch: epoch, token: token),
            currentEpoch: epoch, currentToken: token, nowMs: now))
    }

    func testRevokedEpochCannotBeRestoredByPriorContext() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let watch = GlanceWatchStore(directory: directory), installation = UUID(), epoch = UUID()
        let enable = try GlanceWatchTransfer(installation: installation, revision: 1,
            snapshot: nil, directEpoch: epoch).encoded()
        XCTAssertTrue(try watch.receive(enable, nowMs: now))
        XCTAssertEqual(watch.directEpoch(), epoch)
        let revoke = try GlanceWatchTransfer(installation: installation, revision: 2, snapshot: nil).encoded()
        XCTAssertTrue(try watch.receive(revoke, nowMs: now))
        XCTAssertNil(watch.directEpoch())
        XCTAssertFalse(try watch.receive(enable, nowMs: now))
        XCTAssertNil(watch.directEpoch())
        let newEpoch = UUID()
        let reenable = try GlanceWatchTransfer(installation: installation, revision: 3,
            snapshot: nil, directEpoch: newEpoch).encoded()
        XCTAssertTrue(try watch.receive(reenable, nowMs: now))
        XCTAssertEqual(watch.directEpoch(), newEpoch)
        XCTAssertNotEqual(newEpoch, epoch)
    }
    func testTimeoutAndReplyCanCompleteOnlyOnce() {
        var results: [Int?] = []
        let gate = GlanceWatchReplyGate<Int?> { results.append($0) }
        gate.finish(nil)
        gate.finish(1)
        XCTAssertEqual(results.count, 1)
        XCTAssertNil(results[0])
    }

    func testMissingPairContextClearsButDoesNotResetWatermark() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let watch = GlanceWatchStore(directory: directory), installation = UUID(), epoch = UUID()
        let current = try GlanceWatchTransfer(installation: installation, revision: 1,
            snapshot: nil, directEpoch: epoch).encoded()
        XCTAssertTrue(try watch.receive(current, nowMs: now))
        XCTAssertTrue(try watch.clearCurrentContext())
        XCTAssertNil(watch.directEpoch())
        XCTAssertFalse(try watch.receive(current, nowMs: now))
        XCTAssertNil(watch.directEpoch())
    }
}
