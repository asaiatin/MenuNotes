import Foundation
import XCTest
@testable import MenuNotes

final class NoteStorePersistenceTests: XCTestCase {
    private var tempFolder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempFolder = FileManager.default.temporaryDirectory
            .appendingPathComponent("MenuNotesTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempFolder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempFolder {
            try? FileManager.default.removeItem(at: tempFolder)
        }
        try super.tearDownWithError()
    }

    private func noteURL(_ id: String) -> URL {
        tempFolder.appendingPathComponent(id).appendingPathExtension("md")
    }

    @discardableResult
    private func seedNote(id: String, text: String) throws -> URL {
        let url = noteURL(id)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @MainActor
    private func waitUntilNotSaving(_ store: NoteStore, timeout: TimeInterval = 5.0) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while store.isSaving && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(store.isSaving, "Timed out waiting for NoteStore.isSaving to become false")
    }

    @MainActor
    func testDebouncedAutosaveAndIsSavingTransitions() async throws {
        let fileURL = try seedNote(id: "note-debounce", text: "initial")
        let store = NoteStore(folder: tempFolder, saveDelay: 0.08)

        XCTAssertFalse(store.isSaving)

        store.update("note-debounce", text: "updated content")
        XCTAssertTrue(store.isSaving, "isSaving should be true while debounced save is pending")

        try await waitUntilNotSaving(store)

        XCTAssertFalse(store.isSaving)
        let saved = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertEqual(saved, "updated content")
    }

    @MainActor
    func testFIFOWriteThenDeleteOrdering() async throws {
        let fileA = try seedNote(id: "note-a", text: "original")
        try seedNote(id: "note-b", text: "keep")
        let store = NoteStore(folder: tempFolder, saveDelay: 0.2)

        let payload = String(repeating: "x", count: 512 * 1024)
        store.update("note-a", text: payload)
        store.flush()
        store.delete("note-a")

        store.flushSynchronously()

        XCTAssertFalse(store.notes.contains(where: { $0.id == "note-a" }))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: fileA.path),
            "FIFO ordering must ensure delete runs after the earlier queued write"
        )
    }

    @MainActor
    func testPendingSaveCancelledByDeleteDoesNotRecreateFile() async throws {
        let fileA = try seedNote(id: "note-a", text: "original")
        try seedNote(id: "note-b", text: "keep")
        let store = NoteStore(folder: tempFolder, saveDelay: 0.06)

        store.update("note-a", text: "unsaved edit")
        XCTAssertTrue(store.isSaving)

        store.delete("note-a")
        store.flushSynchronously()

        // Sleep past saveDelay to verify the cancelled timer never fires.
        try await Task.sleep(nanoseconds: 150_000_000)

        XCTAssertFalse(store.isSaving)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileA.path))
    }

    @MainActor
    func testDiscardBlankNoteRemovesFileAsynchronously() async throws {
        try seedNote(id: "note-a", text: "keep me")
        let store = NoteStore(folder: tempFolder, saveDelay: 0.1)

        store.newNote()
        let blankID = store.selectedID
        XCTAssertNotEqual(blankID, "note-a")

        store.select("note-a")
        store.flushSynchronously()

        XCTAssertFalse(store.notes.contains(where: { $0.id == blankID }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: noteURL(blankID).path))
    }

    @MainActor
    func testReloadFromDiskSkipsDuringPendingAndInFlightIO() async throws {
        try seedNote(id: "note-reload", text: "disk original")
        let store = NoteStore(folder: tempFolder, saveDelay: 0.2)

        // 1. Guarded while pendingSaves is non-empty.
        store.update("note-reload", text: "in-memory edit")
        try seedNote(id: "note-external", text: "added externally")
        store.reloadFromDisk()
        XCTAssertEqual(store.text(for: "note-reload"), "in-memory edit")
        XCTAssertFalse(
            store.notes.contains(where: { $0.id == "note-external" }),
            "reloadFromDisk should skip while pendingSaves is non-empty"
        )

        // 2. Guarded while pendingSaves is empty but an ioQueue write is in flight.
        store.flush()
        XCTAssertTrue(store.isSaving)
        store.reloadFromDisk()
        XCTAssertFalse(
            store.notes.contains(where: { $0.id == "note-external" }),
            "reloadFromDisk should skip while inFlightOperations > 0"
        )

        // 3. Succeeds once background writes complete and counters drain on MainActor.
        try await waitUntilNotSaving(store)
        store.reloadFromDisk()
        await store.reloadTask?.value
        XCTAssertTrue(store.notes.contains(where: { $0.id == "note-external" }))
        XCTAssertEqual(store.text(for: "note-external"), "added externally")
    }

    @MainActor
    func testFlushSynchronouslyGuaranteesDurability() throws {
        let fileURL = try seedNote(id: "note-durable", text: "before")
        let store = NoteStore(folder: tempFolder, saveDelay: 10.0)

        store.update("note-durable", text: "durable payload")
        store.flushSynchronously()

        let onDisk = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertEqual(onDisk, "durable payload")
    }

    @MainActor
    func testMainThreadLatencyForLargeNoteMutations() throws {
        let oneMB = String(repeating: "a", count: 1_024 * 1_024)
        let updatedOneMB = String(repeating: "b", count: 1_024 * 1_024)
        try seedNote(id: "note-large", text: oneMB)
        let store = NoteStore(folder: tempFolder, saveDelay: 10.0)

        store.update("note-large", text: updatedOneMB)

        let flushStart = CFAbsoluteTimeGetCurrent()
        store.flush()
        let flushDuration = CFAbsoluteTimeGetCurrent() - flushStart

        let newNoteStart = CFAbsoluteTimeGetCurrent()
        store.newNote()
        let newNoteDuration = CFAbsoluteTimeGetCurrent() - newNoteStart

        let deleteStart = CFAbsoluteTimeGetCurrent()
        store.delete("note-large")
        let deleteDuration = CFAbsoluteTimeGetCurrent() - deleteStart

        // Drain queued background work before tearDown removes tempFolder.
        store.flushSynchronously()

        XCTAssertLessThan(flushDuration, 0.05, "flush() blocked main thread for \(flushDuration)s")
        XCTAssertLessThan(newNoteDuration, 0.05, "newNote() blocked main thread for \(newNoteDuration)s")
        XCTAssertLessThan(deleteDuration, 0.05, "delete() blocked main thread for \(deleteDuration)s")
    }

    @MainActor
    func testWriteFailureWithPercentSpecifiersInFilenameDoesNotCrash() async throws {
        let noteIDs = ["%x-%x", "%@-%s-%n"]
        var fileURLs: [String: URL] = [:]
        for noteID in noteIDs {
            fileURLs[noteID] = try seedNote(id: noteID, text: "initial")
        }

        let store = NoteStore(folder: tempFolder, saveDelay: 10.0)
        for noteID in noteIDs {
            XCTAssertTrue(store.notes.contains(where: { $0.id == noteID }))
        }

        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempFolder.path)
            for fileURL in fileURLs.values {
                try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileURL.path)
            }
        }

        for fileURL in fileURLs.values {
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: fileURL.path)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: tempFolder.path)

        for noteID in noteIDs {
            store.update(noteID, text: "updated")
        }
        store.flushSynchronously()
        try await waitUntilNotSaving(store)

        for (noteID, fileURL) in fileURLs {
            let onDisk = try String(contentsOf: fileURL, encoding: .utf8)
            XCTAssertEqual(
                onDisk,
                "initial",
                "Expected write failure for \(noteID) so the NSLog error path is exercised"
            )
        }
    }
}
