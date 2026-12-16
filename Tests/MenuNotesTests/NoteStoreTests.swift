import Combine
import Foundation
import XCTest
@testable import MenuNotes

final class NoteStoreTests: XCTestCase {
    private var tempDir: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MenuNotesTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        suiteName = "io.github.menunotes.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.set(true, forKey: "hasLaunchedBefore")
    }

    override func tearDownWithError() throws {
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    private static let legacyPrefixPattern = try! NSRegularExpression(
        pattern: #"^[\s#>*+•-]*(\d+[.)]\s*)?(\[[ xX]\]\s*)?"#
    )

    private static func legacyTitle(from text: String) -> String {
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(raw)
            let ns = line as NSString
            let match = legacyPrefixPattern.firstMatch(in: line, range: NSRange(location: 0, length: ns.length))
            let stripped = ns.substring(from: match?.range.length ?? 0).trimmingCharacters(in: .whitespaces)
            if !stripped.isEmpty { return String(stripped.prefix(28)) }
        }
        return "Untitled"
    }

    private static func legacyStats(in text: String) -> (words: Int, chars: Int) {
        let words = text.split { $0.isWhitespace || $0.isNewline }.count
        return (words, text.count)
    }

    @MainActor
    private func makeStore(saveDelay: TimeInterval = 0.4, statsDelay: TimeInterval = 0.12) -> NoteStore {
        NoteStore(folder: tempDir, defaults: defaults, saveDelay: saveDelay, statsDelay: statsDelay)
    }

    // MARK: - Title Extraction Parity

    func testTitleMatchesLegacyAcrossEdgeCases() {
        let samples = [
            "",
            "\n\n\n",
            "   \t  \n  #  \n  - [ ]  \n",
            "# Welcome to MenuNotes\nBody line",
            "##   Heading with leading spaces",
            "> Quoted title\nSecond line",
            "- [ ] Task item",
            "- [x] Completed task",
            "- [X] Uppercase completed",
            "1. Numbered list item",
            "42) Paren numbered item",
            "* Bullet item",
            "+ Plus item",
            "• Unicode bullet",
            "\n\n   \n#   \nActual first non-empty line\nMore body text",
            "# A very long heading that definitely exceeds twenty-eight characters in length",
            "# Café naïve résumé 🚀🎉✨🌟💫🔥🌈🎯🏆🎸",
            "Plain title without newline",
            "Plain title with trailing newline\n",
        ]

        for sample in samples {
            XCTAssertEqual(
                Note.title(from: sample),
                Self.legacyTitle(from: sample),
                "Title mismatch for input: \(sample.debugDescription)"
            )
        }
    }

    // MARK: - Streaming Word & Character Counter Parity

    func testStreamingStatsMatchesSplitAcrossEdgeCases() {
        let samples = [
            "",
            " ",
            "   \t\n\r\n   ",
            "word",
            "  leading and trailing  ",
            "one\ttwo\nthree\r\nfour   five",
            "café\u{0301} 👋🏽 naïve\nmulti-line\ttext",
            Note.welcome,
            String(repeating: "alpha beta gamma\n", count: 500),
        ]

        for sample in samples {
            let actual = FooterState.countStats(in: sample)
            let expected = Self.legacyStats(in: sample)
            XCTAssertEqual(actual.words, expected.words, "Word count mismatch for: \(sample.prefix(40).debugDescription)")
            XCTAssertEqual(actual.chars, expected.chars, "Char count mismatch for: \(sample.prefix(40).debugDescription)")
        }
    }

    // MARK: - ObjectWillChange Isolation & Title Caching

    @MainActor
    func testBodyKeystrokesDoNotPublishNoteStoreChanges() {
        let store = makeStore()
        let id = store.selectedID
        store.update(id, text: "# Initial Title\nLine 1")

        var storeChangeCount = 0
        let cancellable = store.objectWillChange.sink { _ in
            storeChangeCount += 1
        }
        defer { cancellable.cancel() }

        for step in 1...25 {
            store.update(id, text: "# Initial Title\nLine 1\nTyped step \(step)")
        }

        XCTAssertEqual(storeChangeCount, 0, "Body edits outside the first non-empty line must not fire NoteStore.objectWillChange")
        XCTAssertEqual(store.tabs[0].title, "Initial Title")
        XCTAssertEqual(store.text(for: id), "# Initial Title\nLine 1\nTyped step 25")
        XCTAssertTrue(store.isSaving)
    }

    @MainActor
    func testFirstLineEditPublishesOnlyWhenDerivedTitleChanges() {
        let store = makeStore()
        let id = store.selectedID
        store.update(id, text: "# Hello\nBody")

        var storeChangeCount = 0
        let cancellable = store.objectWillChange.sink { _ in
            storeChangeCount += 1
        }
        defer { cancellable.cancel() }

        // Changing markdown prefix without changing derived title should not publish.
        store.update(id, text: "## Hello\nBody")
        XCTAssertEqual(storeChangeCount, 0)
        XCTAssertEqual(store.tabs[0].title, "Hello")

        // Changing derived title should publish once.
        store.update(id, text: "## Hello World\nBody")
        XCTAssertEqual(storeChangeCount, 1)
        XCTAssertEqual(store.tabs[0].title, "Hello World")

        // Editing past the 28-character limit keeps the same truncated title and should not publish.
        let longPrefix = String(repeating: "A", count: 28)
        store.update(id, text: "\(longPrefix)1\nBody")
        XCTAssertEqual(storeChangeCount, 2)
        XCTAssertEqual(store.tabs[0].title, longPrefix)

        store.update(id, text: "\(longPrefix)12345\nBody")
        XCTAssertEqual(storeChangeCount, 2)
        XCTAssertEqual(store.tabs[0].title, longPrefix)
    }

    // MARK: - External Reload & Revision Tracking

    @MainActor
    private func waitUntilNotSaving(_ store: NoteStore, timeout: TimeInterval = 5.0) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while store.isSaving && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(store.isSaving, "Timed out waiting for NoteStore.isSaving to become false")
    }

    @MainActor
    func testReloadFromDiskIncrementsExternalRevisionAndUpdatesStats() async throws {
        let store = makeStore()
        let id = store.selectedID
        store.update(id, text: "# Local\nhello world")
        store.flush()
        try await waitUntilNotSaving(store)

        XCTAssertEqual(store.externalRevision, 0)

        // No disk change: reloadFromDisk should not bump externalRevision.
        store.reloadFromDisk()
        await store.reloadTask?.value
        XCTAssertEqual(store.externalRevision, 0)

        // External edit on disk.
        let fileURL = tempDir.appendingPathComponent(id).appendingPathExtension("md")
        let externalText = "# External Edit\none two three four"
        try externalText.write(to: fileURL, atomically: true, encoding: .utf8)

        store.reloadFromDisk()
        await store.reloadTask?.value
        XCTAssertEqual(store.externalRevision, 1)
        XCTAssertEqual(store.text(for: id), externalText)
        XCTAssertEqual(store.tabs[0].title, "External Edit")
        XCTAssertEqual(store.footer.wordCount, 7)
        XCTAssertEqual(store.footer.charCount, externalText.count)
    }

    @MainActor
    func testReloadFromDiskSkippedWhileSavesArePending() throws {
        let store = makeStore(saveDelay: 10.0)
        let id = store.selectedID
        store.update(id, text: "# Unsaved Edit\nlocal text")

        let fileURL = tempDir.appendingPathComponent(id).appendingPathExtension("md")
        try "# Disk Edit\nexternal".write(to: fileURL, atomically: true, encoding: .utf8)

        store.reloadFromDisk()
        XCTAssertEqual(store.externalRevision, 0)
        XCTAssertEqual(store.text(for: id), "# Unsaved Edit\nlocal text")
        store.flushSynchronously()
    }

    // MARK: - Tab Lifecycle & Footer Stats

    @MainActor
    func testSelectionCreationDeletionRefreshFooterImmediately() {
        let store = makeStore()
        let firstID = store.selectedID
        store.update(firstID, text: "# First\none two")

        store.newNote()
        let secondID = store.selectedID
        XCTAssertNotEqual(firstID, secondID)
        XCTAssertEqual(store.footer.wordCount, 0)
        XCTAssertEqual(store.footer.charCount, 0)

        store.update(secondID, text: "# Second\nalpha beta gamma")
        store.select(firstID)
        XCTAssertEqual(store.selectedID, firstID)
        XCTAssertEqual(store.footer.wordCount, 4)
        XCTAssertEqual(store.footer.charCount, "# First\none two".count)

        store.delete(firstID)
        XCTAssertEqual(store.selectedID, secondID)
        XCTAssertEqual(store.footer.wordCount, 5)
        XCTAssertEqual(store.footer.charCount, "# Second\nalpha beta gamma".count)
    }

    // MARK: - Repeatable Benchmark (50 notes x 20,000 chars)

    @MainActor
    func testBenchmark50Notes20kCharsEliminatesQuadraticScaling() throws {
        let noteCount = 50
        let bodyChunk = String(repeating: "lorem ipsum dolor sit amet consectetur adipiscing elit\n", count: 365)
        XCTAssertGreaterThanOrEqual(bodyChunk.count, 20_000)

        var baselineNotes: [(id: String, text: String)] = []
        for i in 0..<noteCount {
            let id = String(format: "note-%03d", i)
            let content = "# Note \(i)\n\(bodyChunk)"
            let url = tempDir.appendingPathComponent(id).appendingPathExtension("md")
            try content.write(to: url, atomically: true, encoding: .utf8)
            baselineNotes.append((id: id, text: content))
        }

        let store = makeStore(saveDelay: 60.0, statsDelay: 60.0)
        XCTAssertEqual(store.tabs.count, noteCount)
        let targetID = store.tabs[noteCount - 1].id
        store.select(targetID)

        let iterations = 100
        let baseText = store.text(for: targetID)
        let edits = (0..<iterations).map { "\(baseText)x\($0)" }

        // Baseline: linear lookup + O(N * L) title recomputation + O(L) word-array split per keystroke.
        let baselineStart = CFAbsoluteTimeGetCurrent()
        var baselineSink = 0
        for edit in edits {
            if let idx = baselineNotes.firstIndex(where: { $0.id == targetID }) {
                baselineNotes[idx].text = edit
            }
            for note in baselineNotes {
                baselineSink &+= Self.legacyTitle(from: note.text).count
            }
            baselineSink &+= Self.legacyStats(in: edit).words
        }
        let baselineElapsed = CFAbsoluteTimeGetCurrent() - baselineStart

        // Post-fix: O(1) body write + single-line title scan + debounced stats (zero ContentView invalidation).
        let postFixStart = CFAbsoluteTimeGetCurrent()
        for edit in edits {
            store.update(targetID, text: edit)
        }
        let postFixElapsed = CFAbsoluteTimeGetCurrent() - postFixStart

        // Also benchmark streaming stats once (as executed after debounce).
        let streamingStats = FooterState.countStats(in: edits.last!)
        let legacyStats = Self.legacyStats(in: edits.last!)
        XCTAssertEqual(streamingStats.words, legacyStats.words)
        XCTAssertEqual(streamingStats.chars, legacyStats.chars)

        XCTAssertGreaterThan(baselineSink, 0)
        XCTAssertLessThan(
            postFixElapsed,
            baselineElapsed,
            "Expected post-fix update (\(postFixElapsed)s) to be faster than baseline (\(baselineElapsed)s)"
        )
        store.flushSynchronously()
    }
}
