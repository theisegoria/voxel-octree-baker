import XCTest

final class VoxelScanUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    private func value(of identifier: String, in app: XCUIApplication) -> String {
        // The review is a lazy list: a row exists only once it has been scrolled into view.
        let element = app.descendants(matching: .any)[identifier].firstMatch
        scrollTo(element, in: app)
        return element.exists ? element.value as? String ?? "" : "missing"
    }

    @MainActor
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 {
            if element.waitForExistence(timeout: 2) { return }
            app.swipeUp(velocity: .slow)
        }
    }

    @MainActor
    func testPhotosExplainHardwareRequirementsOnSimulator() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchArguments = ["--reset-state"]
        app.launch()
        let firstRun = app.buttons["first-run.continue"]
        if firstRun.waitForExistence(timeout: 5) { firstRun.tap() }
        let object = app.descendants(matching: .any)["mode.object"].firstMatch
        XCTAssertTrue(object.waitForExistence(timeout: 15))
        object.tap()
        XCTAssertTrue(app.descendants(matching: .any)["object.unsupported"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["object.build"].exists)
        #endif
    }

    @MainActor
    func testTheSampleRoomReplaysIntoTheScanScreenAndExports() throws {
        let app = XCUIApplication()
        let session = ["--replay-session", UUID().uuidString]
        app.launchArguments = session + ["--replay-speed", "8"]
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

        let voxelise = app.descendants(matching: .any)["review.voxelise"].firstMatch
        XCTAssertTrue(voxelise.waitForExistence(timeout: 10))
        voxelise.tap()
        let preview = app.images["bake.preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 60))
        let first = value(of: "bake.count", in: app)
        XCTAssertFalse(first.isEmpty || first == "missing")
        let size = app.segmentedControls["bake.size"]
        size.buttons["50"].tap()
        let count = app.descendants(matching: .any)["bake.count"].firstMatch
        let changed = expectation(for: NSPredicate(format: "exists == true AND value != %@", first), evaluatedWith: count)
        wait(for: [changed], timeout: 60)
        XCTAssertTrue(preview.waitForExistence(timeout: 60))
        let viewpoint = app.segmentedControls["bake.viewpoint"]
        XCTAssertTrue(viewpoint.buttons["Inside"].isSelected)
        let baked = XCTAttachment(screenshot: app.screenshot())
        baked.name = "Inside the octree at 50 mm"
        baked.lifetime = .keepAlways
        add(baked)
        let current = count.value as? String
        viewpoint.buttons["Outside"].tap()
        XCTAssertTrue(preview.waitForExistence(timeout: 60))
        XCTAssertEqual(count.value as? String, current)
        scrollTo(app.buttons["bake.save"], in: app)
        XCTAssertTrue(app.buttons["bake.save"].exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.images["review.mesh"].waitForExistence(timeout: 20))
        XCTAssertEqual(value(of: "review.triangles", in: app), "2,456")
        XCTAssertEqual(value(of: "review.cell", in: app), "2 cm")
        XCTAssertEqual(value(of: "review.palette", in: app), "7 colours")

        let export = app.buttons["review.export"]
        scrollTo(export, in: app)
        XCTAssertTrue(export.exists)
        export.tap()
        XCTAssertTrue(app.descendants(matching: .any)["review.saved"].firstMatch.waitForExistence(timeout: 30))
        // Send replaces Export once the bundle is saved. A share link reports its title, and not always its identifier.
        let send = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "review.send", "Send")).firstMatch
        scrollTo(send, in: app)
        XCTAssertTrue(send.exists)

        // Reopen without the old in-memory session, camera or keyframes.
        app.terminate()
        app.launchArguments = session
        app.launch()
        let library = app.buttons["mode.library"]
        XCTAssertTrue(library.waitForExistence(timeout: 20))
        library.tap()
        XCTAssertTrue(app.descendants(matching: .any)["library.scan"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["library.empty"].exists)
        let reopen = app.descendants(matching: .any)["library.open"].firstMatch
        XCTAssertTrue(reopen.waitForExistence(timeout: 10))
        let libraryShot = XCTAttachment(screenshot: app.screenshot())
        libraryShot.name = "Saved room in Library"
        libraryShot.lifetime = .keepAlways
        add(libraryShot)
        reopen.tap()
        XCTAssertTrue(app.images["review.mesh"].waitForExistence(timeout: 30))
        let reopenedShot = XCTAttachment(screenshot: app.screenshot())
        reopenedShot.name = "Reopened room after relaunch"
        reopenedShot.lifetime = .keepAlways
        add(reopenedShot)
        let mesh = app.images["review.mesh"]
        let turn = app.sliders["review.turn"]
        XCTAssertTrue(turn.waitForExistence(timeout: 10))
        let previous = try XCTUnwrap(mesh.value as? String)
        turn.adjust(toNormalizedSliderPosition: 0.68)
        let selected = try XCTUnwrap(turn.value as? String)
        XCTAssertNotEqual(selected, previous)
        // Only a settled image carries review.mesh. Require the selected angle too.
        let settled = expectation(for: NSPredicate(format: "exists == true AND value == %@", selected), evaluatedWith: mesh)
        wait(for: [settled], timeout: 20)
        let rotated = XCTAttachment(screenshot: app.screenshot())
        rotated.name = "Reopened room after turning"
        rotated.lifetime = .keepAlways
        add(rotated)
        XCTAssertTrue(voxelise.waitForExistence(timeout: 10))
        voxelise.tap()
        XCTAssertTrue(preview.waitForExistence(timeout: 60))
        XCTAssertEqual(value(of: "bake.count", in: app), first)
        size.buttons["50"].tap()
        let matches = expectation(for: NSPredicate(format: "exists == true AND value == %@", current ?? "missing"), evaluatedWith: count)
        wait(for: [matches], timeout: 60)
        XCTAssertTrue(preview.waitForExistence(timeout: 60))
        // The sheet also exposes the underlying mode screen's toolbar.
        // Pop the visible bake, leaving the saved scan open for sharing.
        let back = app.navigationBars["Voxelise"].buttons["BackButton"]
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        back.tap()
        XCTAssertTrue(app.images["review.mesh"].waitForExistence(timeout: 20))
        let saved = app.descendants(matching: .any)["review.saved"].firstMatch
        scrollTo(saved, in: app)
        XCTAssertTrue(saved.exists)
        XCTAssertFalse(export.exists)
        XCTAssertTrue(send.waitForExistence(timeout: 10))
    }
}
