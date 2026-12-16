import Foundation
import XCTest
@testable import MenuNotes

final class NoteStoreSortTests: XCTestCase {
    private func makeNote(_ id: String, createdOffset: TimeInterval) -> NoteTab {
        NoteTab(id: id, title: "Content for \(id)", created: Date(timeIntervalSince1970: 1_700_000_000 + createdOffset))
    }

    /// Reference implementation matching the previous `order.firstIndex(of:)` comparator.
    private func baselineSortNotes(_ notes: inout [NoteTab], order: [String]) {
        notes.sort { a, b in
            let ia = order.firstIndex(of: a.id) ?? .max
            let ib = order.firstIndex(of: b.id) ?? .max
            return ia != ib ? ia < ib : a.created < b.created
        }
    }

    func testSortsBySavedOrder() {
        var notes = [
            makeNote("note-a", createdOffset: 10),
            makeNote("note-b", createdOffset: 20),
            makeNote("note-c", createdOffset: 30),
            makeNote("note-d", createdOffset: 40),
        ]
        let order = ["note-c", "note-a", "note-d", "note-b"]

        NoteStore.sortNotes(&notes, order: order)

        XCTAssertEqual(notes.map(\.id), ["note-c", "note-a", "note-d", "note-b"])
    }

    func testDuplicateIDsUseFirstOccurrence() {
        var notes = [
            makeNote("note-a", createdOffset: 100),
            makeNote("note-b", createdOffset: 200),
            makeNote("note-c", createdOffset: 300),
        ]
        // "note-b" appears at index 0 and again at index 2; it must stay at index 0.
        let order = ["note-b", "note-c", "note-b", "note-a", "note-c"]

        var expected = notes
        baselineSortNotes(&expected, order: order)

        NoteStore.sortNotes(&notes, order: order)

        XCTAssertEqual(notes.map(\.id), ["note-b", "note-c", "note-a"])
        XCTAssertEqual(notes, expected)
    }

    func testStaleIDsAreIgnoredSafely() {
        var notes = [
            makeNote("note-a", createdOffset: 30),
            makeNote("note-b", createdOffset: 10),
            makeNote("note-c", createdOffset: 20),
        ]
        let order = ["deleted-1", "note-c", "deleted-2", "note-a", "deleted-3", "note-b", "deleted-4"]

        var expected = notes
        baselineSortNotes(&expected, order: order)

        NoteStore.sortNotes(&notes, order: order)

        XCTAssertEqual(notes.map(\.id), ["note-c", "note-a", "note-b"])
        XCTAssertEqual(notes, expected)
    }

    func testUnorderedNotesSortByCreatedAscendingAfterOrderedNotes() {
        var notes = [
            makeNote("unordered-late", createdOffset: 300),
            makeNote("ordered-2", createdOffset: 500),
            makeNote("unordered-early", createdOffset: 100),
            makeNote("ordered-1", createdOffset: 600),
            makeNote("unordered-mid", createdOffset: 200),
        ]
        let order = ["ordered-1", "ordered-2"]

        var expected = notes
        baselineSortNotes(&expected, order: order)

        NoteStore.sortNotes(&notes, order: order)

        XCTAssertEqual(
            notes.map(\.id),
            ["ordered-1", "ordered-2", "unordered-early", "unordered-mid", "unordered-late"]
        )
        XCTAssertEqual(notes, expected)
    }

    func testEmptyOrderSortsAllNotesByCreatedAscending() {
        var notes = [
            makeNote("note-3", createdOffset: 30),
            makeNote("note-1", createdOffset: 10),
            makeNote("note-2", createdOffset: 20),
        ]

        NoteStore.sortNotes(&notes, order: [])

        XCTAssertEqual(notes.map(\.id), ["note-1", "note-2", "note-3"])
    }

    func testEmptyNotesRemainsEmpty() {
        var notes: [NoteTab] = []
        NoteStore.sortNotes(&notes, order: ["stale-1", "stale-2"])
        XCTAssertTrue(notes.isEmpty)
    }

    func testMixedDuplicatesStaleAndUnorderedMatchesBaseline() {
        var notes = [
            makeNote("u-3", createdOffset: 30),
            makeNote("o-2", createdOffset: 90),
            makeNote("u-1", createdOffset: 10),
            makeNote("o-1", createdOffset: 80),
            makeNote("u-2", createdOffset: 20),
            makeNote("o-3", createdOffset: 70),
        ]
        let order = ["stale-a", "o-1", "o-2", "stale-b", "o-1", "o-3", "o-2", "stale-c"]

        var expected = notes
        baselineSortNotes(&expected, order: order)

        NoteStore.sortNotes(&notes, order: order)

        XCTAssertEqual(notes, expected)
        XCTAssertEqual(notes.map(\.id), ["o-1", "o-2", "o-3", "u-1", "u-2", "u-3"])
    }

    func testBenchmark500Notes() {
        runBenchmark(noteCount: 500)
    }

    func testBenchmark2000Notes() {
        runBenchmark(noteCount: 2_000)
    }

    private func runBenchmark(noteCount: Int) {
        // Build notes in reverse of the saved order, with some stale IDs and unordered notes.
        let orderedCount = (noteCount * 4) / 5
        let baseNotes: [NoteTab] = (0..<noteCount).map { i in
            makeNote("note-\(i)", createdOffset: TimeInterval(noteCount - i))
        }
        let order: [String] = (0..<orderedCount).reversed().map { "note-\($0)" } + ["stale-1", "stale-2"]

        let clock = ContinuousClock()

        var baselineNotes = baseNotes
        let baselineDuration = clock.measure {
            baselineSortNotes(&baselineNotes, order: order)
        }

        var optimizedNotes = baseNotes
        let optimizedDuration = clock.measure {
            NoteStore.sortNotes(&optimizedNotes, order: order)
        }

        XCTAssertEqual(optimizedNotes, baselineNotes)
        XCTAssertLessThan(
            optimizedDuration,
            baselineDuration,
            "Expected precomputed order index sort (\(optimizedDuration)) to be faster than linear firstIndex sort (\(baselineDuration)) for \(noteCount) notes"
        )
    }
}
