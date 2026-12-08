import XCTest
@testable import GlucoseGlance

final class GlanceTests: XCTestCase {
    private let now: Int64 = 1_800_000_000_000
    private func snapshot(value: Int = 126, time: Int64? = nil) -> GlanceSnapshot {
        let measured = time ?? now
        return GlanceSnapshot.decode(platform: ["mgDl": value, "measuredAtMs": measured, "direction": "Flat",
            "history": [["mgDl": value - 2, "measuredAtMs": measured - 300_000], ["mgDl": value, "measuredAtMs": measured]],
            "delta": 999, "staleAtMs": Int64.max], nowMs: now)!
    }

    func testAgeAndVerifiedDelta() {
        let reading = snapshot()
        XCTAssertEqual(reading.delta, 2)
        XCTAssertEqual(reading.state(nowMs: now + 419_999), .fresh)
        XCTAssertEqual(reading.state(nowMs: now + 420_000), .stale)
        XCTAssertEqual(reading.state(nowMs: now + 1_800_000), .unavailable)
        XCTAssertEqual(reading.state(nowMs: now - 30_001), .unavailable)
    }

    func testMalformedHistoryAndFutureRejected() {
        XCTAssertNil(GlanceSnapshot.decode(platform: ["mgDl": 126, "measuredAtMs": now + 30_001, "direction": "Flat"], nowMs: now))
        XCTAssertNil(GlanceSnapshot.decode(platform: ["mgDl": 126, "measuredAtMs": now, "direction": "Flat", "history": [["mgDl": 125, "measuredAtMs": now]]], nowMs: now))
    }

    func testGenerationAndOrderingAcrossStoreInstances() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = UUID(), second = UUID()
        let writer = GlanceStore(directory: directory), reader = GlanceStore(directory: directory)
        try writer.configure(generation: first)
        XCTAssertTrue(try writer.publish(generation: first, snapshot: snapshot(), nowMs: now))
        XCTAssertEqual(reader.snapshot(nowMs: now)?.mgDl, 126)
        XCTAssertTrue(try GlanceStore(directory: directory).publish(generation: first, snapshot: snapshot(), nowMs: now))
        XCTAssertFalse(try writer.publish(generation: first, snapshot: snapshot(value: 140, time: now - 30_000), nowMs: now))
        let anotherWriter = GlanceStore(directory: directory)
        try anotherWriter.configure(generation: second)
        XCTAssertNil(reader.snapshot(nowMs: now))
        XCTAssertFalse(try writer.publish(generation: first, snapshot: snapshot(), nowMs: now))
        XCTAssertTrue(try writer.publish(generation: second, snapshot: snapshot(), nowMs: now))
        try writer.clear(generation: first)
        XCTAssertNotNil(reader.snapshot(nowMs: now))
        try writer.configure(generation: nil)
        XCTAssertNil(reader.snapshot(nowMs: now))
        XCTAssertFalse(try writer.publish(generation: second, snapshot: snapshot(), nowMs: now))
    }
    func testTimelineTransitionsNeverExtendMeasurementAge() {
        let reading = snapshot()
        let date = Date(timeIntervalSince1970: Double(now) / 1000)
        let entries = GlanceTimelineEntry.entries(snapshot: reading, now: date)
        XCTAssertEqual(entries.map(\.state), [.fresh, .stale, .unavailable])
        XCTAssertEqual(entries[1].date, date.addingTimeInterval(420))
        XCTAssertEqual(entries[2].date, date.addingTimeInterval(1800))
        XCTAssertNil(entries[2].snapshot)
        let stale = GlanceTimelineEntry.entries(snapshot: reading, now: date.addingTimeInterval(600))
        XCTAssertEqual(stale.map(\.state), [.stale, .unavailable])
        XCTAssertEqual(stale[1].date, date.addingTimeInterval(1800))
    }

    func testWatchClearFencesLateTransfersAndExpires() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = GlanceWatchStore(directory: directory)
        let reader = GlanceWatchStore(directory: directory)
        let installation = UUID()
        let first = try GlanceWatchTransfer(installation: installation, revision: 1, snapshot: snapshot()).encoded()
        let clear = try GlanceWatchTransfer(installation: installation, revision: 2, snapshot: nil).encoded()
        XCTAssertTrue(try writer.receive(first, nowMs: now))
        XCTAssertEqual(reader.snapshot(nowMs: now)?.mgDl, 126)
        XCTAssertTrue(try writer.receive(clear, nowMs: now))
        XCTAssertFalse(try writer.receive(first, nowMs: now))
        XCTAssertNil(reader.snapshot(nowMs: now))
        let late = try GlanceWatchTransfer(installation: installation, revision: 3, snapshot: snapshot()).encoded()
        XCTAssertTrue(try writer.receive(late, nowMs: now + 1_800_000))
        XCTAssertNil(reader.snapshot(nowMs: now + 1_800_000))
        XCTAssertFalse(try writer.receive(clear, nowMs: now + 1_800_000))
    }

    func testWatchReplacementAndFutureSampleAreFenced() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = GlanceWatchStore(directory: directory)
        let first = UUID(), next = UUID()
        let old = try GlanceWatchTransfer(installation: first, revision: 900, snapshot: snapshot()).encoded()
        XCTAssertTrue(try writer.receive(old, nowMs: now))
        let replacement = try GlanceWatchTransfer(installation: next, revision: 1, snapshot: nil).encoded()
        XCTAssertTrue(try writer.receive(replacement, nowMs: now))
        XCTAssertFalse(try writer.receive(old, nowMs: now))
        let future = try GlanceWatchTransfer(installation: next, revision: 2, snapshot: snapshot()).encoded()
        XCTAssertTrue(try writer.receive(future, nowMs: now - 60_000))
        XCTAssertNil(writer.snapshot(nowMs: now - 60_000))
        XCTAssertFalse(try writer.receive(replacement, nowMs: now))
    }

}
