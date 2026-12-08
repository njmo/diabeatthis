import XCTest

final class LabUITests: XCTestCase {
    func testLocalSyntheticActivityStartsAndEnds() throws {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.staticTexts["SYNTHETIC — not for treatment"].waitForExistence(timeout: 10))
        app.buttons["End activities"].tap()
        let status = app.staticTexts["lab-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["lab-start-local"].exists)
        app.switches["lab-enable-activity"].tap()
        app.buttons["lab-start-local"].tap()
        let active = NSPredicate(format: "label == %@", "Local synthetic activity active")
        expectation(for: active, evaluatedWith: status)
        waitForExpectations(timeout: 10)
        app.buttons["End activities"].tap()
        let ended = NSPredicate(format: "label == %@", "Synthetic activities ended")
        expectation(for: ended, evaluatedWith: status)
        waitForExpectations(timeout: 10)
    }
}

final class LabPresentationTests: XCTestCase {
    func testSyntheticTimingSeriesAndDelta() {
        let date = Date(timeIntervalSince1970: 15_000)
        let reading = LabReading.synthetic(at: date)
        XCTAssertEqual(reading.value, 150)
        XCTAssertEqual(reading.syntheticHistory, [144, 145, 146, 147, 148, 149, 150])
        XCTAssertEqual(reading.delta, 1)
        XCTAssertEqual(reading.demoTrendSymbol, "arrow.right")
        XCTAssertNotNil(LabReading.validatedSynthetic(value: 150, measuredAt: date, now: date))
        XCTAssertNil(LabReading.validatedSynthetic(value: 151, measuredAt: date, now: date))
        XCTAssertNil(LabReading.validatedSynthetic(value: 150, measuredAt: date.addingTimeInterval(1), now: date))
        XCTAssertNil(LabReading.validatedSynthetic(value: 150, measuredAt: date, now: date.addingTimeInterval(420)))
        XCTAssertNotNil(LabReading.validatedSynthetic(value: 150, measuredAt: date,
            now: date.addingTimeInterval(420), allowStale: true))
        XCTAssertNil(LabReading.validatedSynthetic(value: 151, measuredAt: date,
            now: date.addingTimeInterval(420), allowStale: true))
        XCTAssertNil(LabReading.validatedSynthetic(value: 150, measuredAt: date,
            now: date.addingTimeInterval(1800), allowStale: true))
    }

    func testExplicitVisualDemosDoNotAlterTimingFixture() {
        let date = Date(timeIntervalSince1970: 15_000)
        let normal = LabReading.presentationDemo(.inRange, at: date)
        let above = LabReading.presentationDemo(.above, at: date)
        let below = LabReading.presentationDemo(.below, at: date)
        XCTAssertEqual(normal.displayRange, .inRange)
        XCTAssertEqual(normal.delta, 7)
        XCTAssertEqual(above.displayRange, .above)
        XCTAssertEqual(above.delta, 12)
        XCTAssertEqual(below.displayRange, .below)
        XCTAssertEqual(below.delta, -9)
        XCTAssertEqual(below.demoTrendSymbol, "arrow.down.right")
        XCTAssertNil(LabReading.validatedSynthetic(value: above.value, measuredAt: date, now: date))
        XCTAssertEqual(LabReading.presentationDemo(.timing, at: date), LabReading.synthetic(at: date))
    }
}
