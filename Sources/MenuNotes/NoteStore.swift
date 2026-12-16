import AppKit
import Combine
import Darwin
import ServiceManagement

/// Lightweight tab metadata published to SwiftUI.
struct NoteTab: Identifiable, Equatable, Sendable {
    let id: String
    var title: String
    var created: Date
}

enum Note {
    private static let prefixPattern = try! NSRegularExpression(
        pattern: #"^[\s#>*+•-]*(\d+[.)]\s*)?(\[[ xX]\]\s*)?"#
    )

    /// First non-empty line, stripped of Markdown markers.
    /// Scans line by line without splitting the full document.
    static func title(from text: String) -> String {
        var lineStart = text.startIndex
        let end = text.endIndex

        while lineStart < end {
            let lineEnd = text[lineStart..<end].firstIndex(of: "\n") ?? end
            if lineStart < lineEnd {
                let line = String(text[lineStart..<lineEnd])
                let ns = line as NSString
                let match = prefixPattern.firstMatch(in: line, range: NSRange(location: 0, length: ns.length))
                let stripped = ns.substring(from: match?.range.length ?? 0)
                    .trimmingCharacters(in: .whitespaces)
                if !stripped.isEmpty {
                    return String(stripped.prefix(28))
                }
            }
            guard lineEnd < end else { break }
            lineStart = text.index(after: lineEnd)
        }
        return "Untitled"
    }

    static func isBlank(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { CharacterSet.whitespacesAndNewlines.contains($0) }
    }
}

/// Lightweight observable state isolated to FooterView so stats and save-indicator
/// updates never invalidate ContentView or the tab bar.
@MainActor
final class FooterState: ObservableObject {
    @Published private(set) var wordCount: Int = 0
    @Published private(set) var charCount: Int = 0
    @Published private(set) var isSaving: Bool = false

    private var statsWork: DispatchWorkItem?
    private let statsDelay: TimeInterval

    init(statsDelay: TimeInterval = 0.12) {
        self.statsDelay = statsDelay
    }

    var statsText: String {
        "\(wordCount) \(wordCount == 1 ? "word" : "words") · \(charCount) chars"
    }

    /// Zero-allocation streaming word and character counter.
    /// Matches `text.split { $0.isWhitespace || $0.isNewline }.count` and `text.count`.
    nonisolated static func countStats(in text: String) -> (words: Int, chars: Int) {
        var words = 0
        var chars = 0
        var inWord = false

        for ch in text {
            chars += 1
            if ch.isWhitespace || ch.isNewline {
                inWord = false
            } else if !inWord {
                words += 1
                inWord = true
            }
        }
        return (words, chars)
    }

    func updateStatsImmediately(for text: String) {
        statsWork?.cancel()
        statsWork = nil
        applyStats(for: text)
    }

    func scheduleStatsUpdate(textProvider: @escaping () -> String) {
        statsWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.statsWork = nil
            self.applyStats(for: textProvider())
        }
        statsWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + statsDelay, execute: work)
    }

    func setSaving(_ saving: Bool) {
        if isSaving != saving {
            isSaving = saving
        }
    }

    private func applyStats(for text: String) {
        let (words, chars) = Self.countStats(in: text)
        if wordCount != words { wordCount = words }
        if charCount != chars { charCount = chars }
    }
}

/// Keeps notes as plain `.md` files in the app's sandboxed Application Support
/// container (`~/Library/Containers/<BUNDLE_ID>/Data/Library/Application Support/MenuNotes/Notes`)
/// and saves them as you type.
@MainActor
final class NoteStore: ObservableObject {
    private struct FileSignature: Equatable, Sendable {
        let modified: Date
        let size: Int
        let created: Date?
    }

    private struct ReloadResult: Sendable {
        let tabs: [NoteTab]
        let bodies: [String: String]
        let signatures: [String: FileSignature]
    }

    @Published private(set) var tabs: [NoteTab] = []
    @Published private(set) var selectedID: String = ""
    @Published private(set) var externalRevision: Int = 0

    let footer: FooterState
    let folder: URL

    private var bodies: [String: String] = [:]
    private var indexByID: [String: Int] = [:]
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
        defaults: UserDefaults = .standard,
        saveDelay: TimeInterval = 0.4,
        statsDelay: TimeInterval = 0.12,
        fileReader: @escaping @Sendable (URL) -> String? = { NoteStore.readRegularUTF8File(at: $0, maxSize: NoteStore.maxNoteFileSize) }
    ) {
        self.defaults = defaults
        self.saveDelay = saveDelay
        self.footer = FooterState(statsDelay: statsDelay)
        self.fileReader = fileReader

        if let folder {
            self.folder = folder
        } else {
            let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.folder = support.appendingPathComponent("MenuNotes/Notes", isDirectory: true)
        }
        try? fm.createDirectory(at: self.folder, withIntermediateDirectories: true)

        load()
        if tabs.isEmpty {
            let first = !defaults.bool(forKey: Keys.launched)
            createNote(text: first ? Note.welcome : "")
            defaults.set(true, forKey: Keys.launched)
        }
        let saved = defaults.string(forKey: Keys.selected) ?? ""
        selectedID = indexByID[saved] != nil ? saved : tabs[0].id
        footer.updateStatsImmediately(for: text(for: selectedID))
    }

    var selected: NoteTab? {
        guard let i = indexByID[selectedID], tabs.indices.contains(i) else { return nil }
        return tabs[i]
    }

    var isSaving: Bool { footer.isSaving }

    // MARK: Editing

    func text(for id: String) -> String {
        bodies[id] ?? ""
    }

    func update(_ id: String, text: String) {
        guard let i = indexByID[id] else { return }
        invalidateReloads()
        bodies[id] = text
        let newTitle = Note.title(from: text)
        if tabs[i].title != newTitle {
            tabs[i].title = newTitle
        }
        if id == selectedID {
            footer.scheduleStatsUpdate { [weak self] in
                self?.bodies[id] ?? ""
            }
        }
        scheduleSave(id)
    }

    func newNote() {
        // Don't pile up blank tabs: reuse the current one if it's empty.
        if let current = selected, Note.isBlank(text(for: current.id)) { return }
        createNote(text: "")
    }

    func select(_ id: String) {
        guard id != selectedID, indexByID[id] != nil else { return }
        let previous = selectedID
        selectedID = id
        defaults.set(id, forKey: Keys.selected)
        discardIfBlank(previous)
        footer.updateStatsImmediately(for: text(for: selectedID))
    }

    func select(index: Int) {
        guard tabs.indices.contains(index) else { return }
        select(tabs[index].id)
    }

    func selectAdjacent(_ offset: Int) {
        guard let i = indexByID[selectedID], tabs.count > 1 else { return }
        select(tabs[(i + offset + tabs.count) % tabs.count].id)
    }

    /// Moves the note's file to the Trash so it can be recovered.
    func delete(_ id: String) {
        guard let i = indexByID[id] else { return }
        invalidateReloads()
        cancelSave(id)
        fileSignatures.removeValue(forKey: id)
        if Self.isValidNoteID(id) {
            let folderURL = folder
            enqueueDiskOperation {
                guard let targetURL = Self.validatedNoteURL(for: id, in: folderURL) else {
                    NSLog("MenuNotes: refusing to delete %@: unsafe target path", id)
                    return
                }
                try? FileManager.default.trashItem(at: targetURL, resultingItemURL: nil)
            }
        }
        tabs.remove(at: i)
        bodies.removeValue(forKey: id)
        rebuildIndex()
        saveOrder()
        if tabs.isEmpty {
            createNote(text: "")
        } else if selectedID == id {
            selectedID = tabs[min(i, tabs.count - 1)].id
            defaults.set(selectedID, forKey: Keys.selected)
            footer.updateStatsImmediately(for: text(for: selectedID))
        }
    }

    func copyToClipboard(_ id: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text(for: id), forType: .string)
    }

    func revealInFinder() {
        flush()
        let selectedID = selected?.id
        let folderURL = folder
        ioQueue.async {
            let targetURL = selectedID.flatMap { Self.validatedNoteURL(for: $0, in: folderURL) }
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
        let cachedTabs = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        let cachedBodies = bodies
        let cachedSignatures = fileSignatures
        let order = defaults.stringArray(forKey: Keys.order) ?? []
        let fileReader = self.fileReader

        reloadTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result = Self.scanDisk(
                folder: folder,
                cachedTabs: cachedTabs,
                cachedBodies: cachedBodies,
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

        guard !result.tabs.isEmpty else { return }

        fileSignatures = result.signatures

        let tabsChanged = result.tabs != tabs
        let bodiesChanged = result.bodies != bodies
        guard tabsChanged || bodiesChanged else { return }

        bodies = result.bodies
        if tabsChanged {
            tabs = result.tabs
            rebuildIndex()
        }
        if indexByID[selectedID] == nil {
            selectedID = tabs[0].id
        }
        externalRevision &+= 1
        footer.updateStatsImmediately(for: text(for: selectedID))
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
            cachedTabs: [:],
            cachedBodies: [:],
            cachedSignatures: [:],
            order: order,
            fileReader: fileReader
        )
        fileSignatures = result.signatures
        tabs = result.tabs
        bodies = result.bodies
        rebuildIndex()
    }

    private nonisolated static func fileSignature(for url: URL) -> FileSignature? {
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .creationDateKey,
            .contentModificationDateKey,
            .fileSizeKey
        ]
        guard let values = try? url.resourceValues(forKeys: keys),
              values.isSymbolicLink != true,
              values.isRegularFile == true,
              let modified = values.contentModificationDate,
              let size = values.fileSize else {
            return nil
        }
        return FileSignature(modified: modified, size: size, created: values.creationDate)
    }

    private nonisolated static func scanDisk(
        folder: URL,
        cachedTabs: [String: NoteTab],
        cachedBodies: [String: String],
        cachedSignatures: [String: FileSignature],
        order: [String],
        fileReader: @Sendable (URL) -> String?
    ) -> ReloadResult {
        let fm = FileManager()
        let canonicalFolder = canonicalFolderURL(for: folder)
        let resourceKeys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .creationDateKey,
            .contentModificationDateKey,
            .fileSizeKey
        ]
        let urls = (try? fm.contentsOfDirectory(
            at: canonicalFolder,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles]
        )) ?? []

        var loadedTabs: [NoteTab] = []
        var loadedBodies: [String: String] = [:]
        var signatures: [String: FileSignature] = [:]

        for url in urls where url.pathExtension.lowercased() == "md" {
            if Task.isCancelled { return ReloadResult(tabs: [], bodies: [:], signatures: [:]) }

            let id = url.deletingPathExtension().lastPathComponent
            guard isValidNoteID(id) else { continue }
            guard let values = try? url.resourceValues(forKeys: resourceKeys),
                  values.isSymbolicLink != true,
                  values.isRegularFile == true else {
                continue
            }
            if let fileSize = values.fileSize, fileSize > maxNoteFileSize {
                continue
            }

            let signature: FileSignature?
            if let modified = values.contentModificationDate, let size = values.fileSize {
                signature = FileSignature(modified: modified, size: size, created: values.creationDate)
            } else {
                signature = nil
            }

            if let signature,
               let cachedSig = cachedSignatures[id],
               cachedSig == signature,
               let cachedTab = cachedTabs[id],
               let cachedBody = cachedBodies[id] {
                loadedTabs.append(cachedTab)
                loadedBodies[id] = cachedBody
                signatures[id] = signature
                continue
            }

            guard let text = fileReader(url) else { continue }
            let created = values.creationDate ?? .distantPast
            loadedTabs.append(NoteTab(id: id, title: Note.title(from: text), created: created))
            loadedBodies[id] = text
            if let signature {
                signatures[id] = signature
            }
        }
        Self.sortNotes(&loadedTabs, order: order)
        return ReloadResult(tabs: loadedTabs, bodies: loadedBodies, signatures: signatures)
    }

    nonisolated static func sortNotes(_ notes: inout [NoteTab], order: [String]) {
        let orderIndex = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        notes.sort { a, b in
            let ia = orderIndex[a.id] ?? .max
            let ib = orderIndex[b.id] ?? .max
            return ia != ib ? ia < ib : a.created < b.created
        }
    }

    private func rebuildIndex() {
        var map: [String: Int] = Dictionary(minimumCapacity: tabs.count)
        for (i, tab) in tabs.enumerated() {
            map[tab.id] = i
        }
        indexByID = map
    }

    private func createNote(text: String) {
        invalidateReloads()
        let id = Self.makeID()
        let tab = NoteTab(id: id, title: Note.title(from: text), created: Date())
        bodies[id] = text
        tabs.append(tab)
        indexByID[id] = tabs.count - 1
        write(id)
        saveOrder()
        let previous = selectedID
        selectedID = id
        defaults.set(id, forKey: Keys.selected)
        discardIfBlank(previous)
        footer.updateStatsImmediately(for: text)
    }

    private func discardIfBlank(_ id: String) {
        guard tabs.count > 1,
              let i = indexByID[id],
              Note.isBlank(bodies[id] ?? "") else { return }
        invalidateReloads()
        cancelSave(id)
        fileSignatures.removeValue(forKey: id)
        if Self.isValidNoteID(id) {
            let folderURL = folder
            enqueueDiskOperation {
                guard let targetURL = Self.validatedNoteURL(for: id, in: folderURL) else {
                    NSLog("MenuNotes: refusing to discard %@: unsafe target path", id)
                    return
                }
                try? FileManager.default.removeItem(at: targetURL)
            }
        }
        tabs.remove(at: i)
        bodies.removeValue(forKey: id)
        rebuildIndex()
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
        guard let text = bodies[id], Self.isValidNoteID(id) else { return }
        let folderURL = folder
        enqueueDiskOperation(
            isWrite: true,
            operation: { () -> FileSignature? in
                guard let destination = Self.validatedNoteURL(for: id, in: folderURL) else {
                    NSLog("MenuNotes: refusing to save %@: unsafe target path", id)
                    return nil
                }
                do {
                    try text.write(to: destination, atomically: true, encoding: .utf8)
                    return Self.fileSignature(for: destination)
                } catch {
                    NSLog("MenuNotes: failed to save %@: %@", id, String(describing: error))
                    return nil
                }
            },
            completion: { [weak self] signature in
                guard let self else { return }
                if let signature, self.bodies[id] == text {
                    self.fileSignatures[id] = signature
                } else if self.bodies[id] == nil || signature == nil {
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
        footer.setSaving(!pendingSaves.isEmpty || inFlightWrites > 0)
    }

    private func saveOrder() {
        defaults.set(tabs.map(\.id), forKey: Keys.order)
    }

    nonisolated static let maxNoteFileSize = 10 * 1024 * 1024

    nonisolated static func isValidNoteID(_ id: String) -> Bool {
        guard !id.isEmpty, id != ".", id != ".." else { return false }
        return !id.contains("/") && !id.contains("\\") && !id.contains("\0")
    }

    nonisolated static func canonicalFolderURL(for folder: URL) -> URL {
        folder.resolvingSymlinksInPath().standardizedFileURL
    }

    nonisolated static func validatedNoteURL(for id: String, in folder: URL) -> URL? {
        guard isValidNoteID(id) else { return nil }

        let canonicalFolder = canonicalFolderURL(for: folder)
        var folderStat = stat()
        let folderStatus = canonicalFolder.withUnsafeFileSystemRepresentation { cPath -> Int32 in
            guard let cPath else {
                errno = EINVAL
                return -1
            }
            return Darwin.lstat(cPath, &folderStat)
        }
        guard folderStatus == 0, (folderStat.st_mode & S_IFMT) == S_IFDIR else {
            return nil
        }

        let candidate = canonicalFolder
            .appendingPathComponent(id, isDirectory: false)
            .appendingPathExtension("md")
            .standardizedFileURL

        guard candidate.lastPathComponent == "\(id).md",
              candidate.deletingLastPathComponent().standardizedFileURL.path == canonicalFolder.path else {
            return nil
        }

        var entryStat = stat()
        let (entryStatus, entryErrno) = candidate.withUnsafeFileSystemRepresentation { cPath -> (Int32, Int32) in
            guard let cPath else {
                return (-1, EINVAL)
            }
            let status = Darwin.lstat(cPath, &entryStat)
            return (status, status == 0 ? 0 : errno)
        }

        if entryStatus == 0 {
            guard (entryStat.st_mode & S_IFMT) == S_IFREG else {
                return nil
            }
            return candidate
        }

        if entryErrno == ENOENT {
            return candidate
        }

        return nil
    }

    nonisolated static func readRegularUTF8File(at url: URL, maxSize: Int = maxNoteFileSize) -> String? {
        guard maxSize >= 0 else { return nil }

        let fd = url.withUnsafeFileSystemRepresentation { cPath -> Int32 in
            guard let cPath else { return -1 }
            return Darwin.open(cPath, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        }
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var st = stat()
        guard Darwin.fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size >= 0,
              st.st_size <= Int64(maxSize) else {
            return nil
        }

        var data = Data()
        if st.st_size > 0 {
            data.reserveCapacity(Int(st.st_size))
        }

        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let (bytesRead, readErrno) = buffer.withUnsafeMutableBytes { rawBuffer -> (ssize_t, Int32) in
                guard let baseAddress = rawBuffer.baseAddress else { return (-1, EINVAL) }
                let count = Darwin.read(fd, baseAddress, rawBuffer.count)
                return (count, count < 0 ? errno : 0)
            }
            if bytesRead > 0 {
                if data.count + bytesRead > maxSize {
                    return nil
                }
                data.append(contentsOf: buffer[0..<bytesRead])
            } else if bytesRead == 0 {
                break
            } else if readErrno == EINTR {
                continue
            } else {
                return nil
            }
        }

        return String(data: data, encoding: .utf8)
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
            NSLog("MenuNotes: launch at login failed: %@", String(describing: error))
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
    - ⇧⌘P  pin or unpin window
    - ⇧⌘C  copy note, ⇧⌘R  show in Finder, ⌘⌫  delete note
    - ⇧⌘M  monospaced font, ⇧⌘L  launch at login
    - ⌘+ and ⌘−  text size
    - ⌘F  find, Esc  close
    - ⌃Tab / ⌃⇧Tab  move focus out of editor to header controls

    Notes are plain Markdown files. Open ··· → Show in Finder to see them.
    """
}
