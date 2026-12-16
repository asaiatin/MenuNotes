import AppKit
import Combine
import ServiceManagement

/// Lightweight tab metadata published to SwiftUI.
struct NoteTab: Identifiable, Equatable {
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

/// Keeps notes as plain `.md` files in
/// ~/Library/Application Support/MenuNotes/Notes and saves them as you type.
@MainActor
final class NoteStore: ObservableObject {
    @Published private(set) var tabs: [NoteTab] = []
    @Published private(set) var selectedID: String = ""
    @Published private(set) var externalRevision: Int = 0

    let footer: FooterState
    let folder: URL

    private var bodies: [String: String] = [:]
    private var indexByID: [String: Int] = [:]
    private var pendingSaves: [String: DispatchWorkItem] = [:]
    private let fm = FileManager.default
    private let defaults: UserDefaults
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
        statsDelay: TimeInterval = 0.12
    ) {
        self.defaults = defaults
        self.saveDelay = saveDelay
        self.footer = FooterState(statsDelay: statsDelay)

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
        cancelSave(id)
        let targetURL = url(for: id)
        enqueueDiskOperation {
            try? FileManager.default.trashItem(at: targetURL, resultingItemURL: nil)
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

    /// Picks up files that were added or edited outside the app.
    func reloadFromDisk() {
        guard pendingSaves.isEmpty, inFlightOperations == 0 else { return }
        let (loadedTabs, loadedBodies) = readNotesFromDisk()
        guard !loadedTabs.isEmpty else { return }

        let tabsChanged = loadedTabs != tabs
        let bodiesChanged = loadedBodies != bodies
        guard tabsChanged || bodiesChanged else { return }

        bodies = loadedBodies
        if tabsChanged {
            tabs = loadedTabs
            rebuildIndex()
        }
        if indexByID[selectedID] == nil {
            selectedID = tabs[0].id
        }
        externalRevision &+= 1
        footer.updateStatsImmediately(for: text(for: selectedID))
    }

    private func load() {
        let (loadedTabs, loadedBodies) = readNotesFromDisk()
        tabs = loadedTabs
        bodies = loadedBodies
        rebuildIndex()
    }

    private func readNotesFromDisk() -> ([NoteTab], [String: String]) {
        let urls = (try? fm.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles]
        )) ?? []

        var loadedTabs: [NoteTab] = []
        var loadedBodies: [String: String] = [:]

        for url in urls where url.pathExtension.lowercased() == "md" {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let id = url.deletingPathExtension().lastPathComponent
            let created = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            loadedTabs.append(NoteTab(id: id, title: Note.title(from: text), created: created))
            loadedBodies[id] = text
        }

        let order = defaults.stringArray(forKey: Keys.order) ?? []
        loadedTabs.sort { a, b in
            let ia = order.firstIndex(of: a.id) ?? .max
            let ib = order.firstIndex(of: b.id) ?? .max
            return ia != ib ? ia < ib : a.created < b.created
        }
        return (loadedTabs, loadedBodies)
    }

    private func rebuildIndex() {
        var map: [String: Int] = Dictionary(minimumCapacity: tabs.count)
        for (i, tab) in tabs.enumerated() {
            map[tab.id] = i
        }
        indexByID = map
    }

    private func createNote(text: String) {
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
        cancelSave(id)
        let targetURL = url(for: id)
        enqueueDiskOperation {
            try? FileManager.default.removeItem(at: targetURL)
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
        guard let text = bodies[id] else { return }
        let destination = url(for: id)
        enqueueDiskOperation(isWrite: true) {
            do {
                try text.write(to: destination, atomically: true, encoding: .utf8)
            } catch {
                NSLog("MenuNotes: failed to save \(id): \(error)")
            }
        }
    }

    private func enqueueDiskOperation(isWrite: Bool = false, _ operation: @escaping @Sendable () -> Void) {
        inFlightOperations += 1
        if isWrite {
            inFlightWrites += 1
            updateIsSaving()
        }
        ioQueue.async { [weak self] in
            operation()
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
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
