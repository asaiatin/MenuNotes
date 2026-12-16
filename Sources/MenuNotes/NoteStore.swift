import AppKit
import ServiceManagement

struct Note: Identifiable, Equatable, Sendable {
    let id: String
    var text: String
    var created: Date

    private static let prefixPattern = try! NSRegularExpression(
        pattern: #"^[\s#>*+•-]*(\d+[.)]\s*)?(\[[ xX]\]\s*)?"#
    )

    /// First non-empty line, stripped of Markdown markers.
    var title: String {
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(raw)
            let ns = line as NSString
            let match = Note.prefixPattern.firstMatch(in: line, range: NSRange(location: 0, length: ns.length))
            let stripped = ns.substring(from: match?.range.length ?? 0).trimmingCharacters(in: .whitespaces)
            if !stripped.isEmpty { return String(stripped.prefix(28)) }
        }
        return "Untitled"
    }

    var isBlank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// Keeps notes as plain `.md` files in
/// ~/Library/Application Support/MenuNotes/Notes and saves them as you type.
@MainActor
final class NoteStore: ObservableObject {
    private struct FileSignature: Equatable, Sendable {
        let modified: Date
        let size: Int
        let created: Date?
    }

    private struct ReloadResult: Sendable {
        let notes: [Note]
        let signatures: [String: FileSignature]
    }

    @Published private(set) var notes: [Note] = []
    @Published private(set) var selectedID: String = ""
    @Published private(set) var isSaving = false

    let folder: URL
    private var pendingSaves: [String: DispatchWorkItem] = [:]
    private var fileSignatures: [String: FileSignature] = [:]
    private var reloadGeneration: UInt64 = 0
    private(set) var reloadTask: Task<Void, Never>?
    private let fm = FileManager.default
    private let defaults: UserDefaults
    private let fileReader: @Sendable (URL) -> String?
    private let saveDelay: TimeInterval
    private let ioQueue = DispatchQueue(label: "io.github.menunotes.notestore.io", qos: .utility)
    private var inFlightOperations = 0
    private var inFlightWrites = 0

    private enum Keys {
        static let order = "noteOrder"
        static let selected = "selectedNote"
        static let launched = "hasLaunchedBefore"
    }

    init(
        folder: URL? = nil,
        saveDelay: TimeInterval = 0.4,
        defaults: UserDefaults = .standard,
        fileReader: @escaping @Sendable (URL) -> String? = { try? String(contentsOf: $0, encoding: .utf8) }
    ) {
        self.saveDelay = saveDelay
        self.defaults = defaults
        self.fileReader = fileReader
        if let folder {
            self.folder = folder
        } else {
            let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.folder = support.appendingPathComponent("MenuNotes/Notes", isDirectory: true)
        }
        try? fm.createDirectory(at: self.folder, withIntermediateDirectories: true)

        load()
        if notes.isEmpty {
            let first = !defaults.bool(forKey: Keys.launched)
            createNote(text: first ? Note.welcome : "")
            defaults.set(true, forKey: Keys.launched)
        }
        let saved = defaults.string(forKey: Keys.selected) ?? ""
        selectedID = notes.contains { $0.id == saved } ? saved : notes[0].id
    }

    var selected: Note? { notes.first { $0.id == selectedID } }

    // MARK: Editing

    func text(for id: String) -> String {
        notes.first { $0.id == id }?.text ?? ""
    }

    func update(_ id: String, text: String) {
        guard let i = notes.firstIndex(where: { $0.id == id }), notes[i].text != text else { return }
        invalidateReloads()
        notes[i].text = text
        scheduleSave(id)
    }

    func newNote() {
        // Don't pile up blank tabs: reuse the current one if it's empty.
        if let current = selected, current.isBlank { return }
        createNote(text: "")
    }

    func select(_ id: String) {
        guard id != selectedID, notes.contains(where: { $0.id == id }) else { return }
        let previous = selectedID
        selectedID = id
        defaults.set(id, forKey: Keys.selected)
        discardIfBlank(previous)
    }

    func select(index: Int) {
        guard notes.indices.contains(index) else { return }
        select(notes[index].id)
    }

    func selectAdjacent(_ offset: Int) {
        guard let i = notes.firstIndex(where: { $0.id == selectedID }), notes.count > 1 else { return }
        select(notes[(i + offset + notes.count) % notes.count].id)
    }

    /// Moves the note's file to the Trash so it can be recovered.
    func delete(_ id: String) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        invalidateReloads()
        cancelSave(id)
        fileSignatures.removeValue(forKey: id)
        let targetURL = url(for: id)
        enqueueDiskOperation {
            try? FileManager.default.trashItem(at: targetURL, resultingItemURL: nil)
        }
        notes.remove(at: i)
        saveOrder()
        if notes.isEmpty {
            createNote(text: "")
        } else if selectedID == id {
            selectedID = notes[min(i, notes.count - 1)].id
            defaults.set(selectedID, forKey: Keys.selected)
        }
    }

    func copyToClipboard(_ id: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text(for: id), forType: .string)
    }

    func revealInFinder() {
        flush()
        let targetURL = selected.map { url(for: $0.id) }
        let folderURL = folder
        ioQueue.async {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let targetURL {
                        NSWorkspace.shared.activateFileViewerSelecting([targetURL])
                    } else {
                        NSWorkspace.shared.open(folderURL)
                    }
                }
            }
        }
    }

    // MARK: Persistence

    func flush() {
        let pending = pendingSaves
        pendingSaves.removeAll()
        for (id, work) in pending {
            work.cancel()
            write(id)
        }
        updateIsSaving()
    }

    /// Flushes pending edits and blocks until all queued disk mutations complete.
    func flushSynchronously() {
        flush()
        ioQueue.sync {}
    }

    /// Picks up files that were added or edited outside the app without blocking the main thread.
    func reloadFromDisk() {
        guard pendingSaves.isEmpty, inFlightOperations == 0 else { return }

        invalidateReloads()
        let generation = reloadGeneration
        let folder = self.folder
        let cachedNotes = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        let cachedSignatures = fileSignatures
        let order = defaults.stringArray(forKey: Keys.order) ?? []
        let fileReader = self.fileReader

        reloadTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result = Self.scanDisk(
                folder: folder,
                cachedNotes: cachedNotes,
                cachedSignatures: cachedSignatures,
                order: order,
                fileReader: fileReader
            )
            guard !Task.isCancelled else { return }
            await self?.applyReload(result, generation: generation)
        }
    }

    private func applyReload(_ result: ReloadResult, generation: UInt64) {
        guard generation == reloadGeneration, pendingSaves.isEmpty, inFlightOperations == 0 else { return }
        reloadTask = nil

        guard !result.notes.isEmpty else { return }

        fileSignatures = result.signatures
        if notes != result.notes {
            notes = result.notes
        }
        if !notes.contains(where: { $0.id == selectedID }) {
            selectedID = notes[0].id
        }
    }

    private func invalidateReloads() {
        reloadGeneration &+= 1
        reloadTask?.cancel()
        reloadTask = nil
    }

    private func load() {
        let order = defaults.stringArray(forKey: Keys.order) ?? []
        let result = Self.scanDisk(
            folder: folder,
            cachedNotes: [:],
            cachedSignatures: [:],
            order: order,
            fileReader: fileReader
        )
        fileSignatures = result.signatures
        if notes != result.notes {
            notes = result.notes
        }
    }

    private nonisolated static func fileSignature(for url: URL) -> FileSignature? {
        let keys: Set<URLResourceKey> = [
            .creationDateKey,
            .contentModificationDateKey,
            .fileSizeKey
        ]
        guard let values = try? url.resourceValues(forKeys: keys),
              let modified = values.contentModificationDate,
              let size = values.fileSize else {
            return nil
        }
        return FileSignature(modified: modified, size: size, created: values.creationDate)
    }

    private nonisolated static func scanDisk(
        folder: URL,
        cachedNotes: [String: Note],
        cachedSignatures: [String: FileSignature],
        order: [String],
        fileReader: @Sendable (URL) -> String?
    ) -> ReloadResult {
        let fm = FileManager()
        let directoryKeys: [URLResourceKey] = [
            .creationDateKey,
            .contentModificationDateKey,
            .fileSizeKey
        ]
        let urls = (try? fm.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: directoryKeys,
            options: [.skipsHiddenFiles]
        )) ?? []

        var loaded: [Note] = []
        var signatures: [String: FileSignature] = [:]

        for url in urls where url.pathExtension.lowercased() == "md" {
            if Task.isCancelled { return ReloadResult(notes: [], signatures: [:]) }

            let id = url.deletingPathExtension().lastPathComponent
            let signature = fileSignature(for: url)

            if let signature,
               let cachedSig = cachedSignatures[id],
               cachedSig == signature,
               let cachedNote = cachedNotes[id] {
                loaded.append(cachedNote)
                signatures[id] = signature
                continue
            }

            guard let text = fileReader(url) else { continue }
            let created = signature?.created
                ?? (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate)
                ?? .distantPast
            loaded.append(Note(id: id, text: text, created: created))
            if let signature {
                signatures[id] = signature
            }
        }

        var orderIndex: [String: Int] = [:]
        orderIndex.reserveCapacity(order.count)
        for (index, id) in order.enumerated() where orderIndex[id] == nil {
            orderIndex[id] = index
        }

        loaded.sort { a, b in
            let ia = orderIndex[a.id] ?? .max
            let ib = orderIndex[b.id] ?? .max
            return ia != ib ? ia < ib : a.created < b.created
        }

        return ReloadResult(notes: loaded, signatures: signatures)
    }

    private func createNote(text: String) {
        invalidateReloads()
        let note = Note(id: Self.makeID(), text: text, created: Date())
        notes.append(note)
        write(note.id)
        saveOrder()
        let previous = selectedID
        selectedID = note.id
        defaults.set(note.id, forKey: Keys.selected)
        discardIfBlank(previous)
    }

    private func discardIfBlank(_ id: String) {
        guard notes.count > 1, let i = notes.firstIndex(where: { $0.id == id }), notes[i].isBlank else { return }
        invalidateReloads()
        cancelSave(id)
        fileSignatures.removeValue(forKey: id)
        let targetURL = url(for: id)
        enqueueDiskOperation {
            try? FileManager.default.removeItem(at: targetURL)
        }
        notes.remove(at: i)
        saveOrder()
    }

    private func scheduleSave(_ id: String) {
        pendingSaves[id]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pendingSaves[id] = nil
                self.write(id)
                self.updateIsSaving()
            }
        }
        pendingSaves[id] = work
        updateIsSaving()
        DispatchQueue.main.asyncAfter(deadline: .now() + saveDelay, execute: work)
    }

    private func cancelSave(_ id: String) {
        pendingSaves[id]?.cancel()
        pendingSaves[id] = nil
        updateIsSaving()
    }

    private func write(_ id: String) {
        guard let note = notes.first(where: { $0.id == id }) else { return }
        let text = note.text
        let destination = url(for: id)
        enqueueDiskOperation(
            isWrite: true,
            operation: { () -> FileSignature? in
                do {
                    try text.write(to: destination, atomically: true, encoding: .utf8)
                    return Self.fileSignature(for: destination)
                } catch {
                    NSLog("MenuNotes: failed to save \(id): \(error)")
                    return nil
                }
            },
            completion: { [weak self] signature in
                guard let self else { return }
                if let signature,
                   self.notes.first(where: { $0.id == id })?.text == text {
                    self.fileSignatures[id] = signature
                } else if self.notes.first(where: { $0.id == id }) == nil || signature == nil {
                    self.fileSignatures.removeValue(forKey: id)
                }
            }
        )
    }

    private func enqueueDiskOperation(
        isWrite: Bool = false,
        _ operation: @escaping @Sendable () -> Void
    ) {
        enqueueDiskOperation(isWrite: isWrite, operation: operation, completion: { (_: Void) in })
    }

    private func enqueueDiskOperation<T: Sendable>(
        isWrite: Bool = false,
        operation: @escaping @Sendable () -> T,
        completion: @escaping @MainActor (T) -> Void
    ) {
        invalidateReloads()
        inFlightOperations += 1
        if isWrite {
            inFlightWrites += 1
            updateIsSaving()
        }
        ioQueue.async { [weak self] in
            let result = operation()
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    completion(result)
                    self.inFlightOperations = max(0, self.inFlightOperations - 1)
                    if isWrite {
                        self.inFlightWrites = max(0, self.inFlightWrites - 1)
                        self.updateIsSaving()
                    }
                }
            }
        }
    }

    private func updateIsSaving() {
        isSaving = !pendingSaves.isEmpty || inFlightWrites > 0
    }

    private func saveOrder() {
        defaults.set(notes.map(\.id), forKey: Keys.order)
    }

    private func url(for id: String) -> URL {
        folder.appendingPathComponent(id).appendingPathExtension("md")
    }

    private static func makeID() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let suffix = UUID().uuidString.prefix(4).lowercased()
        return "note-\(f.string(from: Date()))-\(suffix)"
    }
}

enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("MenuNotes: launch at login failed: \(error)")
        }
    }
}

extension Note {
    static let welcome = """
    # Welcome to MenuNotes

    A tiny scratchpad that lives in your menu bar. Everything saves as you type.

    ## Smart editing
    - Lists continue when you press Return
    - Press Return on an empty item to end the list
    - Tab / Shift-Tab indents list items
    - [ ] Type [] and a space to make a checkbox
    - [x] Click a box (or press ⌘↩) to tick it off
    - Links like https://github.com are clickable

    ## Shortcuts
    - ⌥⌘N  show or hide from anywhere
    - ⌘N  new note, ⌘1–9 jump to a note
    - ⌘[ and ⌘]  previous and next note
    - ⌘+ and ⌘−  text size
    - ⌘F  find, Esc  close

    Notes are plain Markdown files. Open ··· → Show in Finder to see them.
    """
}
