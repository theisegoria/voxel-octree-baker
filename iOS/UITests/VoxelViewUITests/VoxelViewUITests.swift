import XCTest

final class VoxelViewUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testFirstRunThenTheAqueductRendersAlongTheReplayPath() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-state", "--replay-speed", "2"]
        app.launch()

        XCTAssertTrue(app.staticTexts["Files you add stay on this iPhone. Nothing is sent anywhere, and there is no account."].waitForExistence(timeout: 20))
        app.buttons["first-run.continue"].tap()

        XCTAssertTrue(app.staticTexts["No octrees yet. Add an .svo file baked on your Mac with Add, AirDrop or the Files app."].waitForExistence(timeout: 10))
        let aqueduct = app.descendants(matching: .any)["open.item.Aqueduct"].firstMatch
        XCTAssertTrue(aqueduct.waitForExistence(timeout: 10))
        aqueduct.tap()

        XCTAssertTrue(app.images["view.image"].waitForExistence(timeout: 30))
        let cells = app.descendants(matching: .any)["view.stats.cells"].firstMatch
        XCTAssertTrue(cells.waitForExistence(timeout: 10))
        XCTAssertEqual(cells.value as? String, "1,799")
        XCTAssertEqual(app.descendants(matching: .any)["view.stats.generation"].firstMatch.value as? String, "None")

        // The picture keeps changing: the frame count goes up.
        let frames = app.descendants(matching: .any)["view.stats.frames"].firstMatch
        let first = Int(frames.value as? String ?? "") ?? 0
        let moved = expectation(for: NSPredicate { _, _ in (Int(frames.value as? String ?? "") ?? 0) >= first + 5 }, evaluatedWith: nil)
        wait(for: [moved], timeout: 60)

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Aqueduct on the replay path"
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    func testTheLiveCubeShowsItsGeneration() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-state", "--replay-speed", "2"]
        app.launch()
        app.buttons["first-run.continue"].tap()
        let cube = app.descendants(matching: .any)["open.item.CubeLive.gen2"].firstMatch
        XCTAssertTrue(cube.waitForExistence(timeout: 10))
        cube.tap()
        let generation = app.descendants(matching: .any)["view.stats.generation"].firstMatch
        XCTAssertTrue(generation.waitForExistence(timeout: 30))
        XCTAssertEqual(generation.value as? String, "2")
        XCTAssertEqual(app.descendants(matching: .any)["view.stats.cells"].firstMatch.value as? String, "8,532")
    }
}
