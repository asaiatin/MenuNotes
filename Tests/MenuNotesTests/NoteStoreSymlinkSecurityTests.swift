import Darwin
import Foundation
import XCTest
@testable import MenuNotes

final class NoteStoreSymlinkSecurityTests: XCTestCase {
    private var rootTempDir: URL!
    private var notesFolder: URL!
    private var externalFolder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        rootTempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MenuNotesSecurityTests-\(UUID().uuidString)", isDirectory: true)
        notesFolder = rootTempDir.appendingPathComponent("Notes", isDirectory: true)
        externalFolder = rootTempDir.appendingPathComponent("External", isDirectory: true)
        try FileManager.default.createDirectory(at: notesFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalFolder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let rootTempDir {
            try? FileManager.default.removeItem(at: rootTempDir)
        }
        try super.tearDownWithError()
    }

    @discardableResult
    private func seedRegularNote(id: String, text: String, in folder: URL? = nil) throws -> URL {
        let dir = folder ?? notesFolder!
        let url = dir.appendingPathComponent(id).appendingPathExtension("md")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @MainActor
    func testLoadIgnoresSymlinkedMarkdownFiles() throws {
        try seedRegularNote(id: "regular-note", text: "safe content")

        let secretFile = externalFolder.appendingPathComponent("secret.txt")
        try "TOP SECRET".write(to: secretFile, atomically: true, encoding: .utf8)

        let symlinkURL = notesFolder.appendingPathComponent("exfil.md")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: secretFile)

        let store = NoteStore(folder: notesFolder, saveDelay: 0.1)

        XCTAssertEqual(store.notes.map(\.id), ["regular-note"])
        XCTAssertEqual(store.text(for: "regular-note"), "safe content")
        XCTAssertNil(NoteStore.readRegularUTF8File(at: symlinkURL))
    }

    @MainActor
    func testLoadIgnoresBrokenSymlink() throws {
        try seedRegularNote(id: "valid-note", text: "still loads")

        let missingTarget = externalFolder.appendingPathComponent("does-not-exist.md")
        let brokenSymlink = notesFolder.appendingPathComponent("broken.md")
        try FileManager.default.createSymbolicLink(at: brokenSymlink, withDestinationURL: missingTarget)

        let store = NoteStore(folder: notesFolder, saveDelay: 0.1)

        XCTAssertEqual(store.notes.map(\.id), ["valid-note"])
        XCTAssertEqual(store.text(for: "valid-note"), "still loads")
    }

    @MainActor
    func testLoadIgnoresDirectoryAndFIFO() throws {
        try seedRegularNote(id: "normal-note", text: "hello")

        let dirWithMDExt = notesFolder.appendingPathComponent("folder-note.md", isDirectory: true)
        try FileManager.default.createDirectory(at: dirWithMDExt, withIntermediateDirectories: true)

        let fifoURL = notesFolder.appendingPathComponent("named-pipe.md")
        let mkfifoResult = fifoURL.withUnsafeFileSystemRepresentation { cPath -> Int32 in
            guard let cPath else { return -1 }
            return Darwin.mkfifo(cPath, 0o600)
        }
        XCTAssertEqual(mkfifoResult, 0, "Failed to create FIFO for test")

        let store = NoteStore(folder: notesFolder, saveDelay: 0.1)

        XCTAssertEqual(store.notes.map(\.id), ["normal-note"])
        XCTAssertNil(NoteStore.readRegularUTF8File(at: dirWithMDExt))
        XCTAssertNil(NoteStore.readRegularUTF8File(at: fifoURL))
    }

    @MainActor
    func testLoadIgnoresOversizedFile() throws {
        try seedRegularNote(id: "small-note", text: "small")

        let oversizedURL = notesFolder.appendingPathComponent("huge-note.md")
        XCTAssertTrue(FileManager.default.createFile(atPath: oversizedURL.path, contents: nil))
        let handle = try FileHandle(forWritingTo: oversizedURL)
        try handle.truncate(atOffset: UInt64(NoteStore.maxNoteFileSize + 1))
        try handle.close()

        let store = NoteStore(folder: notesFolder, saveDelay: 0.1)

        XCTAssertEqual(store.notes.map(\.id), ["small-note"])
        XCTAssertNil(NoteStore.readRegularUTF8File(at: oversizedURL))

        let smallURL = notesFolder.appendingPathComponent("small-note.md")
        XCTAssertNil(NoteStore.readRegularUTF8File(at: smallURL, maxSize: 2))
        XCTAssertEqual(NoteStore.readRegularUTF8File(at: smallURL, maxSize: 16), "small")
    }

    @MainActor
    func testSymlinkedNotesDirectoryStillWorksWhileRejectingEntrySymlinks() throws {
        let realCloudDir = externalFolder.appendingPathComponent("CloudNotes", isDirectory: true)
        try FileManager.default.createDirectory(at: realCloudDir, withIntermediateDirectories: true)
        try seedRegularNote(id: "synced-note", text: "initial cloud text", in: realCloudDir)

        let secretFile = externalFolder.appendingPathComponent("private.txt")
        try "PRIVATE".write(to: secretFile, atomically: true, encoding: .utf8)
        let entrySymlink = realCloudDir.appendingPathComponent("sneaky.md")
        try FileManager.default.createSymbolicLink(at: entrySymlink, withDestinationURL: secretFile)

        let symlinkedFolder = rootTempDir.appendingPathComponent("NotesLink", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkedFolder, withDestinationURL: realCloudDir)

        let store = NoteStore(folder: symlinkedFolder, saveDelay: 0.1)
        XCTAssertEqual(store.notes.map(\.id), ["synced-note"])
        XCTAssertEqual(store.text(for: "synced-note"), "initial cloud text")

        store.update("synced-note", text: "updated cloud text")
        store.flushSynchronously()

        let savedText = try String(contentsOf: realCloudDir.appendingPathComponent("synced-note.md"), encoding: .utf8)
        XCTAssertEqual(savedText, "updated cloud text")
    }

    func testValidatedNoteURLRejectsPathSeparatorsAndTraversal() {
        let invalidIDs = [
            "",
            ".",
            "..",
            "../outside",
            "sub/note",
            "sub\\note",
            "bad\0id"
        ]
        for id in invalidIDs {
            XCTAssertFalse(NoteStore.isValidNoteID(id), "Expected invalid note ID: \(id.debugDescription)")
            XCTAssertNil(
                NoteStore.validatedNoteURL(for: id, in: notesFolder),
                "Expected nil URL for invalid note ID: \(id.debugDescription)"
            )
        }

        let validURL = NoteStore.validatedNoteURL(for: "note-20260101-000000-abcd", in: notesFolder)
        XCTAssertNotNil(validURL)
        XCTAssertEqual(
            validURL?.deletingLastPathComponent().standardizedFileURL.path,
            NoteStore.canonicalFolderURL(for: notesFolder).path
        )
    }

    @MainActor
    func testWriteRefusesToOverwriteSymlink() throws {
        let noteURL = try seedRegularNote(id: "swap-write", text: "original")
        let store = NoteStore(folder: notesFolder, saveDelay: 0.1)

        let outsideFile = externalFolder.appendingPathComponent("victim.txt")
        try "DO NOT OVERWRITE".write(to: outsideFile, atomically: true, encoding: .utf8)

        try FileManager.default.removeItem(at: noteURL)
        try FileManager.default.createSymbolicLink(at: noteURL, withDestinationURL: outsideFile)

        store.update("swap-write", text: "attacker payload")
        store.flushSynchronously()

        XCTAssertEqual(try String(contentsOf: outsideFile, encoding: .utf8), "DO NOT OVERWRITE")
        let values = try noteURL.resourceValues(forKeys: [.isSymbolicLinkKey])
        XCTAssertEqual(values.isSymbolicLink, true, "Symlink should not have been replaced by write")
    }

    @MainActor
    func testDeleteRefusesToRemoveSymlink() throws {
        let noteURL = try seedRegularNote(id: "swap-delete", text: "original")
        try seedRegularNote(id: "keep", text: "keep")
        let store = NoteStore(folder: notesFolder, saveDelay: 0.1)

        let outsideFile = externalFolder.appendingPathComponent("victim-delete.txt")
        try "DO NOT DELETE".write(to: outsideFile, atomically: true, encoding: .utf8)

        try FileManager.default.removeItem(at: noteURL)
        try FileManager.default.createSymbolicLink(at: noteURL, withDestinationURL: outsideFile)

        store.delete("swap-delete")
        store.flushSynchronously()

        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideFile.path))
        let values = try noteURL.resourceValues(forKeys: [.isSymbolicLinkKey])
        XCTAssertEqual(values.isSymbolicLink, true, "Symlink should not have been trashed by delete")
    }

    @MainActor
    func testDiscardIfBlankRefusesToRemoveSymlink() throws {
        try seedRegularNote(id: "keep", text: "keep")
        let store = NoteStore(folder: notesFolder, saveDelay: 0.1)

        store.newNote()
        store.flushSynchronously()
        let blankID = store.selectedID
        let blankURL = notesFolder.appendingPathComponent(blankID).appendingPathExtension("md")

        let outsideFile = externalFolder.appendingPathComponent("victim-discard.txt")
        try "DO NOT DISCARD".write(to: outsideFile, atomically: true, encoding: .utf8)

        try FileManager.default.removeItem(at: blankURL)
        try FileManager.default.createSymbolicLink(at: blankURL, withDestinationURL: outsideFile)

        store.select("keep")
        store.flushSynchronously()

        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideFile.path))
        let values = try blankURL.resourceValues(forKeys: [.isSymbolicLinkKey])
        XCTAssertEqual(values.isSymbolicLink, true, "Symlink should not have been removed by discardIfBlank")
    }
}
