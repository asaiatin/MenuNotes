import AppKit

/// A menu bar app has no visible main menu, but AppKit still routes key
/// equivalents (⌘C, ⌘V, ⌘Z, ⌘N…) through it, so we build one.
@MainActor
enum MainMenu {
    static func build(store: NoteStore, ui: UIState, closePopover: @escaping () -> Void) -> NSMenu {
        let main = NSMenu()

        // App
        let app = NSMenu()
        app.addItem(NSMenuItem(title: "Quit MenuNotes", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        add(app, to: main)

        // Edit
        let edit = NSMenu(title: "Edit")
        edit.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        edit.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        edit.addItem(.separator())
        let find = NSMenuItem(title: "Find…", action: #selector(NSTextView.performFindPanelAction(_:)), keyEquivalent: "f")
        find.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        edit.addItem(find)
        let findNext = NSMenuItem(title: "Find Next", action: #selector(NSTextView.performFindPanelAction(_:)), keyEquivalent: "g")
        findNext.tag = Int(NSFindPanelAction.next.rawValue)
        edit.addItem(findNext)
        add(edit, to: main)

        // Notes
        let notes = NSMenu(title: "Notes")
        notes.addItem(ActionMenuItem("New Note", key: "n") { store.newNote(); focusEditor() })
        notes.addItem(ActionMenuItem("Close", key: "w") { closePopover() })
        notes.addItem(ActionMenuItem("Previous Note", key: "[") { store.selectAdjacent(-1); focusEditor() })
        notes.addItem(ActionMenuItem("Next Note", key: "]") { store.selectAdjacent(1); focusEditor() })
        for i in 1...9 {
            notes.addItem(ActionMenuItem("Note \(i)", key: "\(i)") { store.select(index: i - 1); focusEditor() })
        }
        notes.addItem(.separator())
        notes.addItem(ActionMenuItem("Pin Window", key: "p", modifiers: [.command, .shift]) { ui.pinned.toggle() })
        notes.addItem(ActionMenuItem("Copy Note", key: "c", modifiers: [.command, .shift]) {
            if let note = store.selected { store.copyToClipboard(note.id) }
        })
        notes.addItem(ActionMenuItem("Show in Finder", key: "r", modifiers: [.command, .shift]) { store.revealInFinder() })
        notes.addItem(ActionMenuItem("Delete Note", key: String(UnicodeScalar(NSBackspaceCharacter)!)) {
            if let note = store.selected { store.delete(note.id) }
        })
        notes.addItem(.separator())
        notes.addItem(ActionMenuItem("Monospaced Font", key: "m", modifiers: [.command, .shift]) { Settings.toggleMonospaced() })
        notes.addItem(ActionMenuItem("Bigger Text", key: "=") { Settings.adjustFontSize(+1) })
        notes.addItem(ActionMenuItem("Bigger Text", key: "+") { Settings.adjustFontSize(+1) })
        notes.addItem(ActionMenuItem("Smaller Text", key: "-") { Settings.adjustFontSize(-1) })
        notes.addItem(ActionMenuItem("Default Text Size", key: "0") { Settings.resetFontSize() })
        notes.addItem(.separator())
        notes.addItem(ActionMenuItem("Larger Window", key: "=", modifiers: [.command, .option]) { ui.adjustPopoverSize(steps: 1) })
        notes.addItem(ActionMenuItem("Larger Window", key: "+", modifiers: [.command, .option]) { ui.adjustPopoverSize(steps: 1) })
        notes.addItem(ActionMenuItem("Smaller Window", key: "-", modifiers: [.command, .option]) { ui.adjustPopoverSize(steps: -1) })
        notes.addItem(ActionMenuItem("Default Window Size", key: "0", modifiers: [.command, .option]) { ui.resetPopoverSize() })
        notes.addItem(.separator())
        notes.addItem(ActionMenuItem("Launch at Login", key: "l", modifiers: [.command, .shift]) { ui.toggleLaunchAtLogin() })
        add(notes, to: main)

        return main
    }

    private static func add(_ submenu: NSMenu, to main: NSMenu) {
        let item = NSMenuItem()
        item.submenu = submenu
        main.addItem(item)
    }

    private static func focusEditor() {
        DispatchQueue.main.async { SmartTextView.active?.focus() }
    }
}

enum Settings {
    static let fontSizeKey = "fontSize"
    static let monospacedKey = "monospaced"
    static let popoverWidthKey = "popoverWidth"
    static let popoverHeightKey = "popoverHeight"

    static let defaultFontSize = 14.0
    static let minFontSize = 10.0
    static let maxFontSize = 36.0

    static let defaultPopoverSize = NSSize(width: 400, height: 480)
    static let minPopoverSize = NSSize(width: 320, height: 360)
    static let popoverResizeStep = NSSize(width: 40, height: 48)

    static func clampedFontSize(_ size: Double) -> Double {
        let value = size.isFinite ? size : defaultFontSize
        return min(maxFontSize, max(minFontSize, value))
    }

    static func adjustFontSize(_ delta: Double, defaults: UserDefaults = .standard) {
        let current = defaults.object(forKey: fontSizeKey) as? Double ?? defaultFontSize
        defaults.set(clampedFontSize(current + delta), forKey: fontSizeKey)
    }

    static func resetFontSize(defaults: UserDefaults = .standard) {
        defaults.set(defaultFontSize, forKey: fontSizeKey)
    }

    static func clampedPopoverSize(_ size: NSSize, within visibleFrame: NSRect? = nil) -> NSSize {
        let rawWidth = size.width.isFinite ? size.width : defaultPopoverSize.width
        let rawHeight = size.height.isFinite ? size.height : defaultPopoverSize.height
        let maxWidth = visibleFrame.map { max(minPopoverSize.width, floor($0.width)) } ?? .greatestFiniteMagnitude
        let maxHeight = visibleFrame.map { max(minPopoverSize.height, floor($0.height)) } ?? .greatestFiniteMagnitude
        return NSSize(
            width: min(maxWidth, max(minPopoverSize.width, rawWidth)),
            height: min(maxHeight, max(minPopoverSize.height, rawHeight))
        )
    }

    static func adjustedPopoverSize(
        from size: NSSize,
        delta: NSSize,
        within visibleFrame: NSRect? = nil
    ) -> NSSize {
        let base = clampedPopoverSize(size, within: visibleFrame)
        let deltaWidth = delta.width.isFinite ? delta.width : 0
        let deltaHeight = delta.height.isFinite ? delta.height : 0
        return clampedPopoverSize(
            NSSize(width: base.width + deltaWidth, height: base.height + deltaHeight),
            within: visibleFrame
        )
    }

    static func savedPopoverSize(within visibleFrame: NSRect? = nil, defaults: UserDefaults = .standard) -> NSSize {
        let width = defaults.object(forKey: popoverWidthKey) as? Double ?? Double(defaultPopoverSize.width)
        let height = defaults.object(forKey: popoverHeightKey) as? Double ?? Double(defaultPopoverSize.height)
        return clampedPopoverSize(NSSize(width: CGFloat(width), height: CGFloat(height)), within: visibleFrame)
    }

    @discardableResult
    static func savePopoverSize(_ size: NSSize, within visibleFrame: NSRect? = nil, defaults: UserDefaults = .standard) -> NSSize {
        let clamped = clampedPopoverSize(size, within: visibleFrame)
        defaults.set(Double(clamped.width), forKey: popoverWidthKey)
        defaults.set(Double(clamped.height), forKey: popoverHeightKey)
        return clamped
    }

    static func toggleMonospaced() {
        let current = UserDefaults.standard.bool(forKey: monospacedKey)
        UserDefaults.standard.set(!current, forKey: monospacedKey)
    }
}
