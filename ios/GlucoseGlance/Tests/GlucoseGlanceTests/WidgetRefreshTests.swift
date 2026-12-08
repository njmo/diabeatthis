import XCTest
@testable import GlucoseGlance

final class WidgetRefreshTests: XCTestCase {
    private let now: Int64 = 1_800_000_000_000
    private func fixture() -> GlanceWidgetCredentials {
        GlanceWidgetCredentials(generation: UUID(), sourceURL: "https://example.invalid/ns", sourceToken: "synthetic-read-only",
                                grant: String(repeating:"a",count:43), expiresAtMs:now+60_000)
    }
    private func samples() -> Data {
        try! JSONSerialization.data(withJSONObject:[
            ["type":"sgv","sgv":142,"date":now,"direction":"FortyFiveUp"],
            ["type":"sgv","sgv":140,"date":now-300_000,"direction":"Flat"],
            ["type":"mbg","sgv":999,"date":now],
            ["type":"sgv","sgv":true,"date":now+10_000],
        ])
    }
    func testStrictSourceAndMeasurementHistory() {
        let reading=GlanceSnapshot.fromNightscout(samples(),nowMs:now)
        XCTAssertEqual(reading?.mgDl,142); XCTAssertEqual(reading?.delta,2)
        XCTAssertEqual(reading?.direction,"FortyFiveUp")
        XCTAssertEqual(reading?.history.count,2)
        let conflicted=try! JSONSerialization.data(withJSONObject:[["sgv":80,"date":now],["sgv":200,"date":now]])
        XCTAssertNil(GlanceSnapshot.fromNightscout(conflicted,nowMs:now))
        XCTAssertNil(GlanceSnapshot.fromNightscout(samples(),nowMs:now+420_000))
        XCTAssertEqual(fixture().nightscoutRequest()?.url?.host,"example.invalid")
        for url in ["http://example.invalid","https://user@example.invalid","https://example.invalid?token=bad","https://example.invalid#fragment"] {
            let invalid=GlanceWidgetCredentials(generation:UUID(),sourceURL:url,sourceToken:"synthetic",grant:String(repeating:"a",count:43),expiresAtMs:now+60_000)
            XCTAssertFalse(invalid.valid(nowMs:now))
        }
    }
    func testPreAndPostAdmissionWithExactlyOneSourceRead() async {
        let credential=fixture();var calls:[URLRequest]=[];var received:GlanceSnapshot?;var denied=false
        let worker=GlanceWidgetRefresh(request:{ request in
            calls.append(request)
            return request.httpMethod=="POST" ? .init(status:200,data:Data("{\"allowed\":true}".utf8)) : .init(status:200,data:self.samples())
        },nowMs:{self.now})
        await worker.run(credential:credential,stillCurrent:{true},publish:{received=$0;return true},onDenied:{denied=true})
        XCTAssertEqual(calls.map(\.httpMethod),["POST","GET","POST"])
        XCTAssertEqual(calls[0].url,GlanceWidgetRefresh.admissionURL)
        XCTAssertEqual(calls[0].value(forHTTPHeaderField:"Authorization"),"Bearer "+credential.grant)
        XCTAssertNil(calls[1].value(forHTTPHeaderField:"Authorization"))
        XCTAssertEqual(received?.mgDl,142);XCTAssertFalse(denied)
    }
    func testDeniedAfterReadAndGenerationChangeCannotPublish() async {
        let credential=fixture();var checks=0;var published=false;var denied=false
        let worker=GlanceWidgetRefresh(request:{request in
            if request.httpMethod=="GET" {return .init(status:200,data:self.samples())}
            checks+=1;return .init(status:checks==1 ? 200 : 403,data:Data("{\"allowed\":true}".utf8))
        },nowMs:{self.now})
        await worker.run(credential:credential,stillCurrent:{true},publish:{_ in published=true;return true},onDenied:{denied=true})
        XCTAssertFalse(published);XCTAssertTrue(denied)
        var current=true;checks=0;denied=false
        let revoked=GlanceWidgetRefresh(request:{request in
            if request.httpMethod=="GET" {current=false;return .init(status:200,data:self.samples())}
            checks+=1;return .init(status:200,data:Data("{\"allowed\":true}".utf8))
        },nowMs:{self.now})
        await revoked.run(credential:credential,stillCurrent:{current},publish:{_ in published=true;return true},onDenied:{denied=true})
        XCTAssertFalse(published);XCTAssertFalse(denied);XCTAssertEqual(checks,1)
    }
    func testCredentialRevisionFencesRevocationRotationAndLateDenial() throws {
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let store=GlanceStore(directory:directory), secondStore=GlanceStore(directory:directory)
        let generation=UUID(), first=UUID(), second=UUID()
        let reading=GlanceSnapshot.fromNightscout(samples(),nowMs:now)!
        try store.configure(generation:generation)
        XCTAssertTrue(try store.installWidgetCredential(generation:generation,revision:first,install:{}))
        XCTAssertTrue(try secondStore.publishWidget(generation:generation,revision:first,snapshot:reading,nowMs:now))
        try store.clearWidgetCredential(generation:generation,clear:{})
        XCTAssertFalse(try secondStore.publishWidget(generation:generation,revision:first,snapshot:reading,nowMs:now))
        XCTAssertTrue(try store.installWidgetCredential(generation:generation,revision:second,install:{}))
        try secondStore.invalidateWidgetSnapshot(generation:generation,revision:first)
        XCTAssertEqual(store.snapshot(nowMs:now)?.mgDl,142)
        XCTAssertTrue(try secondStore.publishWidget(generation:generation,revision:second,snapshot:reading,nowMs:now))
        try store.clear(generation:generation)
        XCTAssertFalse(try secondStore.publishWidget(generation:generation,revision:second,snapshot:reading,nowMs:now))
    }


    func testStagingProjectCannotSendProductionGrant() async {
        var requests = 0
        let staging = "synthetic-staging"
        let wrong = GlanceWidgetRefresh(request: { _ in
            requests += 1
            return .init(status: 200, data: Data())
        }, project: staging, nowMs: {self.now})
        await wrong.run(credential: fixture(), stillCurrent: {true},
            publish: {_ in XCTFail("Cross-project publication");return false}, onDenied: {})
        XCTAssertEqual(requests, 0)
        XCTAssertNil(GlanceWidgetRefresh.admissionURL(project: "evil.example"))
        XCTAssertEqual(GlanceWidgetRefresh.admissionURL(project: staging)?.host,
            "europe-west1-synthetic-staging.cloudfunctions.net")
        let credential = GlanceWidgetCredentials(generation:UUID(),sourceURL:"https://example.invalid",
            sourceToken:"synthetic",grant:String(repeating:"a",count:43),expiresAtMs:now+60_000,project:staging)
        let worker = GlanceWidgetRefresh(request: { request in
            requests += 1
            XCTAssertEqual(request.url,GlanceWidgetRefresh.admissionURL(project:staging))
            return .init(status:403,data:Data())
        }, project:staging,nowMs:{self.now})
        await worker.run(credential:credential,stillCurrent:{true},publish:{_ in false},onDenied:{})
        XCTAssertEqual(requests,1)
    }
}
