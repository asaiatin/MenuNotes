import AppKit
import SwiftUI
import XCTest
@testable import MenuNotes

final class SmartTextViewTests: XCTestCase {
    private func makeConfiguredTextView(fontSize: CGFloat = 14, monospaced: Bool = false) -> SmartTextView {
        let tv = SmartTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 480))
        tv.baseFontSize = fontSize
        tv.monospaced = monospaced
        tv.linkDetectionDebounceInterval = 0.02
        tv.configure()
        tv.applyAppearance()
        return tv
    }

    func testInitialLoadPerformsSingleRestyle() throws {
        let note = """
        # Project Plan
        - [x] Finished task
        - [ ] Visit https://example.com
        > Quoted `inline` text
        """

        let editor = EditorView(
            noteID: "note-1",
            externalRevision: 0,
            fontSize: 14,
            monospaced: false,
            textForNote: { _ in note },
            onTextChange: { _ in },
            onEscape: {}
        )
        let coordinator = editor.makeCoordinator()
        let scroll = editor.makeScrollView(coordinator: coordinator)
        let tv = try XCTUnwrap(scroll.documentView as? SmartTextView)

        XCTAssertEqual(tv.restyleCount, 1, "Initial load should restyle the document exactly once")
        XCTAssertEqual(tv.string, note)
        XCTAssertNotNil(tv.styleCache)
    }

    func testEmptyInitialLoadSkipsRestyleAndSetsTypingAttributes() throws {
        let editor = EditorView(
            noteID: "empty-note",
            externalRevision: 0,
            fontSize: 15,
            monospaced: true,
            textForNote: { _ in "" },
            onTextChange: { _ in },
            onEscape: {}
        )
        let coordinator = editor.makeCoordinator()
        let scroll = editor.makeScrollView(coordinator: coordinator)
        let tv = try XCTUnwrap(scroll.documentView as? SmartTextView)

        XCTAssertEqual(tv.restyleCount, 0)
        let cache = try XCTUnwrap(tv.styleCache)
        XCTAssertEqual(cache.fontSize, 15)
        XCTAssertTrue(cache.monospaced)
        let typingFont = tv.typingAttributes[.font] as? NSFont
        XCTAssertTrue(typingFont === cache.bodyFont)
    }

    func testStyleCacheReusedAcrossEditsAndRebuiltOnAppearanceChange() throws {
        let tv = makeConfiguredTextView(fontSize: 14, monospaced: false)
        let initialCache = try XCTUnwrap(tv.styleCache)

        tv.string = "# Title\nBody `code`"
        tv.textStorage?.replaceCharacters(in: NSRange(location: (tv.string as NSString).length, length: 0), with: " more")
        tv.applyAppearance()

        let reusedCache = try XCTUnwrap(tv.styleCache)
        XCTAssertTrue(initialCache.bodyFont === reusedCache.bodyFont)
        XCTAssertTrue(initialCache.paragraphStyle === reusedCache.paragraphStyle)
        XCTAssertTrue(initialCache.inlineCodeFont === reusedCache.inlineCodeFont)
        XCTAssertTrue(initialCache.headingFonts[0] === reusedCache.headingFonts[0])

        let appliedParagraph = tv.textStorage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertTrue(appliedParagraph === initialCache.paragraphStyle)

        tv.baseFontSize = 18
        tv.applyAppearance()
        let resizedCache = try XCTUnwrap(tv.styleCache)
        XCTAssertEqual(resizedCache.fontSize, 18)
        XCTAssertFalse(resizedCache.bodyFont === initialCache.bodyFont)
        XCTAssertFalse(resizedCache.paragraphStyle === initialCache.paragraphStyle)

        tv.monospaced = true
        tv.applyAppearance()
        let monoCache = try XCTUnwrap(tv.styleCache)
        XCTAssertTrue(monoCache.monospaced)
        XCTAssertFalse(monoCache.bodyFont === resizedCache.bodyFont)
    }

    func testMarkdownStylingPreserved() throws {
        let tv = makeConfiguredTextView(fontSize: 14, monospaced: false)
        let note = """
        # Heading
        - [x] Done item
        - [ ] Open item
        > A quote
        Inline `code` here
        """
        tv.string = note
        let storage = try XCTUnwrap(tv.textStorage)
        let ns = storage.string as NSString
        let cache = try XCTUnwrap(tv.styleCache)

        let headingRange = ns.range(of: "# Heading")
        let headingFont = storage.attribute(.font, at: headingRange.location + 2, effectiveRange: nil) as? NSFont
        let hashColor = storage.attribute(.foregroundColor, at: headingRange.location, effectiveRange: nil) as? NSColor
        XCTAssertTrue(headingFont === cache.headingFont(forLevel: 1))
        XCTAssertEqual(hashColor, ThemeColors.headingMarkerNSColor)

        let doneRange = ns.range(of: "Done item")
        let strike = storage.attribute(.strikethroughStyle, at: doneRange.location, effectiveRange: nil) as? Int
        let doneColor = storage.attribute(.foregroundColor, at: doneRange.location, effectiveRange: nil) as? NSColor
        XCTAssertEqual(strike, NSUnderlineStyle.single.rawValue)
        XCTAssertEqual(doneColor, ThemeColors.completedTaskTextNSColor)

        let openBoxRange = ns.range(of: "[ ]")
        let openBoxColor = storage.attribute(.foregroundColor, at: openBoxRange.location, effectiveRange: nil) as? NSColor
        XCTAssertEqual(openBoxColor, NSColor.controlAccentColor)

        let quoteRange = ns.range(of: "> A quote")
        let quoteColor = storage.attribute(.foregroundColor, at: quoteRange.location + 2, effectiveRange: nil) as? NSColor
        XCTAssertEqual(quoteColor, NSColor.secondaryLabelColor)

        let codeRange = ns.range(of: "`code`")
        let codeFont = storage.attribute(.font, at: codeRange.location + 1, effectiveRange: nil) as? NSFont
        let codeBg = storage.attribute(.backgroundColor, at: codeRange.location + 1, effectiveRange: nil) as? NSColor
        XCTAssertTrue(codeFont === cache.inlineCodeFont)
        XCTAssertNotNil(codeBg)
    }

    func testDebouncedLinkStylingAppliesLinksAsynchronously() throws {
        let tv = makeConfiguredTextView()
        tv.linkDetectionDebounceInterval = 0.03

        let appliedExpectation = expectation(description: "Link detection applied")
        tv.onLinkDetectionResult = { _, applied in
            if applied { appliedExpectation.fulfill() }
        }

        tv.string = "Check https://example.com for details."
        let storage = try XCTUnwrap(tv.textStorage)
        let urlRange = (storage.string as NSString).range(of: "https://example.com")

        // Synchronous restyle must not run NSDataDetector on the main thread.
        XCTAssertNil(storage.attribute(.link, at: urlRange.location, effectiveRange: nil))

        wait(for: [appliedExpectation], timeout: 2.0)

        let link = storage.attribute(.link, at: urlRange.location, effectiveRange: nil) as? URL
        XCTAssertEqual(link, URL(string: "https://example.com"))
    }

    func testRapidEditsAcrossParagraphsCoalescePendingLinkRanges() throws {
        let tv = makeConfiguredTextView()
        tv.linkDetectionDebounceInterval = 0.05

        let initialApplied = expectation(description: "Initial link scan applied")
        tv.onLinkDetectionResult = { _, applied in
            if applied { initialApplied.fulfill() }
        }
        tv.string = "Line 1: https://first.example.com\nLine 2: plain\nLine 3: https://third.example.com"
        wait(for: [initialApplied], timeout: 2.0)

        let coalescedApplied = expectation(description: "Coalesced link scan applied")
        tv.onLinkDetectionResult = { _, applied in
            if applied { coalescedApplied.fulfill() }
        }

        let storage = try XCTUnwrap(tv.textStorage)
        // Edit line 1 (shifting subsequent offsets) and immediately edit line 3 within the debounce window.
        storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: ">> ")
        storage.replaceCharacters(in: NSRange(location: storage.length, length: 0), with: " tail")

        wait(for: [coalescedApplied], timeout: 2.0)

        let ns = storage.string as NSString
        let firstRange = ns.range(of: "https://first.example.com")
        let thirdRange = ns.range(of: "https://third.example.com")
        XCTAssertEqual(storage.attribute(.link, at: firstRange.location, effectiveRange: nil) as? URL,
                       URL(string: "https://first.example.com"))
        XCTAssertEqual(storage.attribute(.link, at: thirdRange.location, effectiveRange: nil) as? URL,
                       URL(string: "https://third.example.com"))
    }

    func testStaleInFlightLinkScanDiscardedAfterEdit() throws {
        let tv = makeConfiguredTextView()
        tv.linkDetectionDebounceInterval = 0.01

        let scanStarted = expectation(description: "Background scan started")
        let releaseScan = DispatchSemaphore(value: 0)
        var scanCount = 0

        tv.linkScanner = { slice in
            scanCount += 1
            if scanCount == 1 {
                scanStarted.fulfill()
                releaseScan.wait()
                return [(NSRange(location: 0, length: min(5, (slice as NSString).length)),
                         URL(string: "https://stale.example.com")!)]
            }
            return []
        }

        let staleDiscarded = expectation(description: "Stale scan discarded")
        let latestApplied = expectation(description: "Latest scan applied")
        tv.onLinkDetectionResult = { _, applied in
            if !applied {
                staleDiscarded.fulfill()
            } else {
                latestApplied.fulfill()
            }
        }

        tv.string = "https://stale.example.com"
        wait(for: [scanStarted], timeout: 2.0)

        // Mutate text while scan #1 is still in flight.
        tv.string = "Plain text without links"
        releaseScan.signal()

        wait(for: [staleDiscarded, latestApplied], timeout: 2.0)
        tv.onLinkDetectionResult = nil

        let storage = try XCTUnwrap(tv.textStorage)
        XCTAssertEqual(storage.string, "Plain text without links")
        XCTAssertNil(storage.attribute(.link, at: 0, effectiveRange: nil))
    }

    func testNoteSwitchAndDiskReloadInvalidateInFlightLinkScan() throws {
        let editorA = EditorView(
            noteID: "note-a",
            externalRevision: 0,
            fontSize: 14,
            monospaced: false,
            textForNote: { _ in "Old note https://old.example.com" },
            onTextChange: { _ in },
            onEscape: {}
        )
        let coordinator = editorA.makeCoordinator()
        let scroll = editorA.makeScrollView(coordinator: coordinator)
        let tv = try XCTUnwrap(scroll.documentView as? SmartTextView)
        tv.linkDetectionDebounceInterval = 0.01

        let scanStarted = expectation(description: "Old note scan started")
        let releaseScan = DispatchSemaphore(value: 0)
        var scanIndex = 0

        tv.linkScanner = { slice in
            scanIndex += 1
            if scanIndex == 1 {
                scanStarted.fulfill()
                releaseScan.wait()
                return [(NSRange(location: 0, length: min(4, (slice as NSString).length)),
                         URL(string: "https://old.example.com")!)]
            }
            return []
        }

        let staleDiscarded = expectation(description: "Old note scan discarded")
        let newNoteApplied = expectation(description: "New note scan applied")
        tv.onLinkDetectionResult = { _, applied in
            if !applied {
                staleDiscarded.fulfill()
            } else {
                newNoteApplied.fulfill()
            }
        }

        // Trigger scan #1 for note A.
        tv.applyAppearance()
        wait(for: [scanStarted], timeout: 2.0)

        // Switch to note B while note A's scan is still in flight.
        let editorB = EditorView(
            noteID: "note-b",
            externalRevision: 0,
            fontSize: 14,
            monospaced: false,
            textForNote: { _ in "New note plain text" },
            onTextChange: { _ in },
            onEscape: {}
        )
        editorB.updateScrollView(scroll, coordinator: coordinator)
        releaseScan.signal()

        wait(for: [staleDiscarded, newNoteApplied], timeout: 2.0)
        tv.onLinkDetectionResult = nil
        tv.linkScanner = nil

        let storage = try XCTUnwrap(tv.textStorage)
        XCTAssertEqual(storage.string, "New note plain text")
        XCTAssertNil(storage.attribute(.link, at: 0, effectiveRange: nil))

        // Verify disk reload for the same noteID also invalidates generation.
        let generationBeforeReload = tv.linkDetectionGeneration
        let editorBReloaded = EditorView(
            noteID: "note-b",
            externalRevision: 1,
            fontSize: 14,
            monospaced: false,
            textForNote: { _ in "Reloaded from disk" },
            onTextChange: { _ in },
            onEscape: {}
        )
        editorBReloaded.updateScrollView(scroll, coordinator: coordinator)
        XCTAssertGreaterThan(tv.linkDetectionGeneration, generationBeforeReload)
        XCTAssertEqual(tv.string, "Reloaded from disk")
    }

    // MARK: Checkbox Pointer Cancellation

    private func makeWindowedTextView(text: String) -> (NSWindow, SmartTextView) {
        let tv = makeConfiguredTextView()
        tv.string = text
        let window = NSWindow(
            contentRect: tv.frame,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = tv
        tv.layoutSubtreeIfNeeded()
        return (window, tv)
    }

    private func makeMouseEvent(
        type: NSEvent.EventType,
        viewPoint: NSPoint,
        in textView: SmartTextView,
        window: NSWindow,
        clickCount: Int = 1,
        modifiers: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        let windowPoint = textView.convert(viewPoint, to: nil)
        return try XCTUnwrap(
            NSEvent.mouseEvent(
                with: type,
                location: windowPoint,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: clickCount,
                pressure: type == .leftMouseDown ? 1.0 : 0.0
            )
        )
    }

    private func center(of range: NSRange, in textView: SmartTextView) throws -> NSPoint {
        XCTAssertNotEqual(range.location, NSNotFound)
        let rect = try XCTUnwrap(textView.viewRect(forCharacterRange: range))
        return NSPoint(x: rect.midX, y: rect.midY)
    }

    func testCheckboxMouseDownDoesNotToggleImmediately() throws {
        let (window, tv) = makeWindowedTextView(text: "- [ ] First task")
        let boxRange = (tv.string as NSString).range(of: "[ ]")
        let boxCenter = try center(of: boxRange, in: tv)

        let downEvent = try makeMouseEvent(type: .leftMouseDown, viewPoint: boxCenter, in: tv, window: window)
        tv.mouseDown(with: downEvent)

        XCTAssertEqual(tv.string, "- [ ] First task")
        XCTAssertTrue(window.firstResponder === tv)
    }

    func testCheckboxTogglesOnMouseUpInsideSameCheckbox() throws {
        let (window, tv) = makeWindowedTextView(text: "- [ ] First task")
        let boxRange = (tv.string as NSString).range(of: "[ ]")
        let boxCenter = try center(of: boxRange, in: tv)

        tv.mouseDown(with: try makeMouseEvent(type: .leftMouseDown, viewPoint: boxCenter, in: tv, window: window))
        XCTAssertEqual(tv.string, "- [ ] First task")

        tv.mouseUp(with: try makeMouseEvent(type: .leftMouseUp, viewPoint: boxCenter, in: tv, window: window))
        XCTAssertEqual(tv.string, "- [x] First task")

        let checkedRange = (tv.string as NSString).range(of: "[x]")
        let checkedCenter = try center(of: checkedRange, in: tv)
        tv.mouseDown(with: try makeMouseEvent(type: .leftMouseDown, viewPoint: checkedCenter, in: tv, window: window))
        XCTAssertEqual(tv.string, "- [x] First task")

        tv.mouseUp(with: try makeMouseEvent(type: .leftMouseUp, viewPoint: checkedCenter, in: tv, window: window))
        XCTAssertEqual(tv.string, "- [ ] First task")
    }

    func testCheckboxToggleCancelledWhenReleasedOutsideCheckbox() throws {
        let initial = "- [ ] First task\n- [ ] Second task"
        let (window, tv) = makeWindowedTextView(text: initial)
        let ns = tv.string as NSString

        let firstBoxRange = ns.range(of: "[ ]")
        let secondBoxRange = ns.range(of: "[ ]", options: .backwards)
        let textRange = ns.range(of: "First")

        let firstBoxCenter = try center(of: firstBoxRange, in: tv)
        let secondBoxCenter = try center(of: secondBoxRange, in: tv)
        let textCenter = try center(of: textRange, in: tv)

        // Drag off to adjacent text on the same line.
        tv.mouseDown(with: try makeMouseEvent(type: .leftMouseDown, viewPoint: firstBoxCenter, in: tv, window: window))
        tv.mouseUp(with: try makeMouseEvent(type: .leftMouseUp, viewPoint: textCenter, in: tv, window: window))
        XCTAssertEqual(tv.string, initial)

        // A subsequent stray mouseUp inside the checkbox must not toggle.
        tv.mouseUp(with: try makeMouseEvent(type: .leftMouseUp, viewPoint: firstBoxCenter, in: tv, window: window))
        XCTAssertEqual(tv.string, initial)

        // Drag off from the first checkbox onto a different checkbox.
        tv.mouseDown(with: try makeMouseEvent(type: .leftMouseDown, viewPoint: firstBoxCenter, in: tv, window: window))
        tv.mouseUp(with: try makeMouseEvent(type: .leftMouseUp, viewPoint: secondBoxCenter, in: tv, window: window))
        XCTAssertEqual(tv.string, initial)
    }

    func testCheckboxToggleCancelledWhenReleasedOutOfBounds() throws {
        let initial = "- [ ] First task"
        let (window, tv) = makeWindowedTextView(text: initial)
        let boxRange = (tv.string as NSString).range(of: "[ ]")
        let boxCenter = try center(of: boxRange, in: tv)

        let cancelPoints = [
            NSPoint(x: boxCenter.x, y: -10),
            NSPoint(x: boxCenter.x, y: tv.bounds.maxY + 10),
            NSPoint(x: -10, y: boxCenter.y),
            NSPoint(x: 2, y: boxCenter.y),
            NSPoint(x: boxCenter.x, y: tv.bounds.maxY - 10),
        ]

        for releasePoint in cancelPoints {
            tv.mouseDown(with: try makeMouseEvent(type: .leftMouseDown, viewPoint: boxCenter, in: tv, window: window))
            tv.mouseUp(with: try makeMouseEvent(type: .leftMouseUp, viewPoint: releasePoint, in: tv, window: window))
            XCTAssertEqual(tv.string, initial, "Release at \(releasePoint) should cancel checkbox toggle")
        }
    }

    func testCheckboxToggleCancelledByTextMutationBeforeRelease() throws {
        let (window, tv) = makeWindowedTextView(text: "- [ ] First task")
        let boxRange = (tv.string as NSString).range(of: "[ ]")
        let boxCenter = try center(of: boxRange, in: tv)

        tv.mouseDown(with: try makeMouseEvent(type: .leftMouseDown, viewPoint: boxCenter, in: tv, window: window))

        let storage = try XCTUnwrap(tv.textStorage)
        storage.replaceCharacters(in: NSRange(location: storage.length, length: 0), with: " updated")

        tv.mouseUp(with: try makeMouseEvent(type: .leftMouseUp, viewPoint: boxCenter, in: tv, window: window))
        XCTAssertEqual(tv.string, "- [ ] First task updated")
    }

    func testCheckboxToggleCancelledByFocusAndWindowLossBeforeRelease() throws {
        let initial = "- [ ] First task"
        let (window, tv) = makeWindowedTextView(text: initial)
        let boxRange = (tv.string as NSString).range(of: "[ ]")
        let boxCenter = try center(of: boxRange, in: tv)

        // Focus loss via resignFirstResponder() cancels pending press.
        tv.mouseDown(with: try makeMouseEvent(type: .leftMouseDown, viewPoint: boxCenter, in: tv, window: window))
        XCTAssertTrue(window.firstResponder === tv)
        window.makeFirstResponder(nil)
        tv.mouseUp(with: try makeMouseEvent(type: .leftMouseUp, viewPoint: boxCenter, in: tv, window: window))
        XCTAssertEqual(tv.string, initial)

        // Window removal via viewDidMoveToWindow() cancels pending press.
        let downEvent = try makeMouseEvent(type: .leftMouseDown, viewPoint: boxCenter, in: tv, window: window)
        let upEvent = try makeMouseEvent(type: .leftMouseUp, viewPoint: boxCenter, in: tv, window: window)
        tv.mouseDown(with: downEvent)
        tv.removeFromSuperview()
        window.contentView = tv
        tv.layoutSubtreeIfNeeded()
        tv.mouseUp(with: upEvent)
        XCTAssertEqual(tv.string, initial)
    }
}
