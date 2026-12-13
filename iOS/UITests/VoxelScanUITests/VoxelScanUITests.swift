import XCTest

final class VoxelScanUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    private func value(of identifier: String, in app: XCUIApplication) -> String {
        // The review is a lazy list: a row exists only once it has been scrolled into view.
        let element = app.descendants(matching: .any)[identifier].firstMatch
        for _ in 0..<8 where !element.waitForExistence(timeout: 2) { app.swipeUp(velocity: .slow) }
        return element.exists ? element.value as? String ?? "" : "missing"
    }

    @MainActor
    func testTheSampleRoomReplaysIntoTheScanScreenAndExports() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-state", "--replay-speed", "8"]
        app.launch()

        // The first-run note says a room scan is personal data before anything else can be done.
        XCTAssertTrue(app.staticTexts["A scan of a room is personal data: it is a map of your home. Scans are kept on this iPhone, locked with it."].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["A scan leaves this iPhone only when you share it. Camera pictures are not part of a scan, and no location is recorded."].exists)
        app.buttons["first-run.continue"].tap()

        // The library starts empty.
        app.buttons["mode.library"].tap()
        XCTAssertTrue(app.staticTexts["library.empty"].waitForExistence(timeout: 10))
        app.buttons["library.done"].tap()

        app.buttons["mode.room"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["scan.replay"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.images["scan.frame"].waitForExistence(timeout: 20))

        // The replay plays all 30 keyframes, then Finish says it has ended.
        let finish = app.buttons["scan.finish"]
        let ended = expectation(for: NSPredicate(format: "label == %@", "Finish: the replay has ended"), evaluatedWith: finish)
        wait(for: [ended], timeout: 60)
        XCTAssertEqual(app.descendants(matching: .any)["scan.keyframes"].firstMatch.value as? String, "30")
        let triangles = app.descendants(matching: .any)["scan.triangles"].firstMatch.value as? String ?? ""
        XCTAssertTrue(triangles.hasSuffix("of 1,000,000"), triangles)
        let scanning = XCTAttachment(screenshot: app.screenshot())
        scanning.name = "Scan screen after the replay"
        scanning.lifetime = .keepAlways
        add(scanning)
        finish.tap()

        // Review: four walls, floor, ceiling and table make seven colours.
        XCTAssertTrue(app.images["review.mesh"].waitForExistence(timeout: 60))
        let review = XCTAttachment(screenshot: app.screenshot())
        review.name = "Review"
        review.lifetime = .keepAlways
        add(review)
        XCTAssertEqual(value(of: "review.triangles", in: app), "2,456")
        XCTAssertEqual(value(of: "review.cell", in: app), "2 cm")
        XCTAssertEqual(value(of: "review.palette", in: app), "7 colours")

        let export = app.buttons["review.export"]
        for _ in 0..<8 where !export.waitForExistence(timeout: 2) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(export.exists)
        export.tap()
        XCTAssertTrue(app.descendants(matching: .any)["review.saved"].firstMatch.waitForExistence(timeout: 30))
        // Send replaces Export once the bundle is saved. A share link reports its title, and not always its identifier.
        let send = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "review.send", "Send")).firstMatch
        for _ in 0..<4 where !send.waitForExistence(timeout: 2) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(send.exists)

        // The scan is in the library.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["mode.library"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["library.scan"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["library.empty"].exists)
    }
}
