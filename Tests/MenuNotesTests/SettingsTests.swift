import AppKit
import XCTest
@testable import MenuNotes

final class SettingsTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "MenuNotesTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testAdjustFontSizeClampsToMinAndMaxBounds() {
        // Starts from defaultFontSize (14.0)
        Settings.adjustFontSize(+1, defaults: defaults)
        XCTAssertEqual(defaults.double(forKey: Settings.fontSizeKey), 15.0)

        // Clamps at upper bound (36.0)
        Settings.adjustFontSize(+100, defaults: defaults)
        XCTAssertEqual(defaults.double(forKey: Settings.fontSizeKey), Settings.maxFontSize)
        XCTAssertEqual(Settings.maxFontSize, 36.0)

        // Clamps at lower bound (10.0)
        Settings.adjustFontSize(-100, defaults: defaults)
        XCTAssertEqual(defaults.double(forKey: Settings.fontSizeKey), Settings.minFontSize)
        XCTAssertEqual(Settings.minFontSize, 10.0)
    }

    func testResetFontSizeRestoresDefault() {
        Settings.adjustFontSize(+12, defaults: defaults)
        XCTAssertEqual(defaults.double(forKey: Settings.fontSizeKey), 26.0)

        Settings.resetFontSize(defaults: defaults)
        XCTAssertEqual(defaults.double(forKey: Settings.fontSizeKey), Settings.defaultFontSize)
    }

    func testClampedPopoverSizeRespectsMinimumAndScreenBounds() {
        let screen = NSRect(x: 0, y: 0, width: 800, height: 600)

        // Below minimum clamps up to minPopoverSize
        let tooSmall = Settings.clampedPopoverSize(NSSize(width: 100, height: 150), within: screen)
        XCTAssertEqual(tooSmall, Settings.minPopoverSize)

        // Above visibleFrame clamps down to screen bounds
        let tooLarge = Settings.clampedPopoverSize(NSSize(width: 1200, height: 900), within: screen)
        XCTAssertEqual(tooLarge, NSSize(width: 800, height: 600))

        // Within range stays unchanged
        let valid = Settings.clampedPopoverSize(NSSize(width: 520, height: 540), within: screen)
        XCTAssertEqual(valid, NSSize(width: 520, height: 540))

        // Nil visibleFrame still enforces minimum without capping maximum
        let unbounded = Settings.clampedPopoverSize(NSSize(width: 1200, height: 900), within: nil)
        XCTAssertEqual(unbounded, NSSize(width: 1200, height: 900))

        // Non-finite inputs fall back to defaultPopoverSize (clamped to screen)
        let nonFinite = Settings.clampedPopoverSize(NSSize(width: .nan, height: .infinity), within: screen)
        XCTAssertEqual(nonFinite, Settings.defaultPopoverSize)
    }

    func testPopoverSizePersistenceAndReclampingForSmallerScreen() {
        // Default size when nothing is persisted
        XCTAssertEqual(Settings.savedPopoverSize(within: nil, defaults: defaults), Settings.defaultPopoverSize)

        // Save a larger size on a large display
        let largeScreen = NSRect(x: 0, y: 0, width: 1920, height: 1080)
        let saved = Settings.savePopoverSize(NSSize(width: 720, height: 840), within: largeScreen, defaults: defaults)
        XCTAssertEqual(saved, NSSize(width: 720, height: 840))
        XCTAssertEqual(Settings.savedPopoverSize(within: largeScreen, defaults: defaults), NSSize(width: 720, height: 840))

        // Reading on a smaller display clamps to that display's visibleFrame
        let smallScreen = NSRect(x: 0, y: 0, width: 640, height: 500)
        XCTAssertEqual(Settings.savedPopoverSize(within: smallScreen, defaults: defaults), NSSize(width: 640, height: 500))
    }

    func testAdjustedPopoverSizeStepsAndClampsWithinBounds() {
        let screen = NSRect(x: 0, y: 0, width: 800, height: 600)
        let grow = Settings.popoverResizeStep
        let shrink = NSSize(width: -Settings.popoverResizeStep.width, height: -Settings.popoverResizeStep.height)

        // Step growth from default size
        let grown = Settings.adjustedPopoverSize(from: Settings.defaultPopoverSize, delta: grow, within: screen)
        XCTAssertEqual(
            grown,
            NSSize(
                width: Settings.defaultPopoverSize.width + Settings.popoverResizeStep.width,
                height: Settings.defaultPopoverSize.height + Settings.popoverResizeStep.height
            )
        )

        // Step shrinkage from default size
        let shrunk = Settings.adjustedPopoverSize(from: Settings.defaultPopoverSize, delta: shrink, within: screen)
        XCTAssertEqual(
            shrunk,
            NSSize(
                width: Settings.defaultPopoverSize.width - Settings.popoverResizeStep.width,
                height: Settings.defaultPopoverSize.height - Settings.popoverResizeStep.height
            )
        )

        // Lower clamping at minPopoverSize
        let nearMin = NSSize(width: Settings.minPopoverSize.width + 10, height: Settings.minPopoverSize.height + 10)
        XCTAssertEqual(
            Settings.adjustedPopoverSize(from: nearMin, delta: shrink, within: screen),
            Settings.minPopoverSize
        )
        XCTAssertEqual(
            Settings.adjustedPopoverSize(from: Settings.minPopoverSize, delta: shrink, within: screen),
            Settings.minPopoverSize
        )

        // Upper clamping at visibleFrame
        let nearMax = NSSize(width: 780, height: 580)
        XCTAssertEqual(
            Settings.adjustedPopoverSize(from: nearMax, delta: grow, within: screen),
            NSSize(width: 800, height: 600)
        )
        XCTAssertEqual(
            Settings.adjustedPopoverSize(from: NSSize(width: 800, height: 600), delta: grow, within: screen),
            NSSize(width: 800, height: 600)
        )

        // Oversized starting size clamps before applying shrink step
        XCTAssertEqual(
            Settings.adjustedPopoverSize(from: NSSize(width: 1000, height: 800), delta: shrink, within: screen),
            NSSize(
                width: 800 - Settings.popoverResizeStep.width,
                height: 600 - Settings.popoverResizeStep.height
            )
        )

        // Non-finite delta leaves clamped base size unchanged
        XCTAssertEqual(
            Settings.adjustedPopoverSize(from: Settings.defaultPopoverSize, delta: NSSize(width: .nan, height: .infinity), within: screen),
            Settings.defaultPopoverSize
        )
    }

    func testResetPopoverSizeRestoresDefault() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let resized = Settings.adjustedPopoverSize(
            from: Settings.defaultPopoverSize,
            delta: Settings.popoverResizeStep,
            within: screen
        )
        Settings.savePopoverSize(resized, within: screen, defaults: defaults)
        XCTAssertEqual(Settings.savedPopoverSize(within: screen, defaults: defaults), resized)

        let reset = Settings.savePopoverSize(Settings.defaultPopoverSize, within: screen, defaults: defaults)
        XCTAssertEqual(reset, Settings.defaultPopoverSize)
        XCTAssertEqual(Settings.savedPopoverSize(within: screen, defaults: defaults), Settings.defaultPopoverSize)
    }
}
