import AppKit
import Carbon.HIToolbox
import SwiftUI

@main
enum MenuNotesApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory) // menu bar only, no Dock icon
        withExtendedLifetime(delegate) { app.run() }
    }
}

/// Small bit of UI state shared between AppKit and SwiftUI.
@MainActor
final class UIState: ObservableObject {
    @Published var pinned = false { didSet { onPinChange?(pinned) } }
    @Published var launchAtLogin = LoginItem.isEnabled
    @Published var popoverSize: NSSize = Settings.defaultPopoverSize
    var onPinChange: ((Bool) -> Void)?
    var onResize: ((NSSize) -> Void)?
    var close: () -> Void = {}

    func setLaunchAtLogin(_ enabled: Bool) {
        LoginItem.set(enabled)
        launchAtLogin = LoginItem.isEnabled
    }

    func toggleLaunchAtLogin() {
        setLaunchAtLogin(!launchAtLogin)
    }

    func adjustPopoverSize(steps: CGFloat) {
        let delta = NSSize(
            width: Settings.popoverResizeStep.width * steps,
            height: Settings.popoverResizeStep.height * steps
        )
        let next = Settings.adjustedPopoverSize(from: popoverSize, delta: delta)
        onResize?(next)
    }

    func resetPopoverSize() {
        onResize?(Settings.defaultPopoverSize)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let store = NoteStore()
    let ui = UIState()
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var hotKey: HotKey?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.build(store: store, ui: ui, closePopover: { [weak self] in self?.closePopover() })

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "note.text", accessibilityDescription: "MenuNotes")
            button.image?.isTemplate = true
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        let initialSize = Settings.savedPopoverSize(within: activeVisibleFrame)
        popover.behavior = .transient
        syncPopoverAnimation()
        popover.delegate = self
        popover.contentSize = initialSize
        ui.popoverSize = initialSize
        popover.contentViewController = NSHostingController(
            rootView: ContentView().environmentObject(store).environmentObject(ui)
        )

        ui.close = { [weak self] in self?.closePopover() }
        ui.onPinChange = { [weak self] pinned in
            self?.popover.behavior = pinned ? .applicationDefined : .transient
        }
        ui.onResize = { [weak self] size in
            self?.applyPopoverSize(size, persist: true)
        }

        // ⌥⌘N toggles the popover from anywhere.
        hotKey = HotKey(keyCode: UInt32(kVK_ANSI_N), modifiers: UInt32(cmdKey | optionKey)) { [weak self] in
            self?.togglePopover()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.flushSynchronously()
    }

    // MARK: Popover

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        popover.isShown ? closePopover() : showPopover()
    }

    private var activeVisibleFrame: NSRect? {
        (popover.contentViewController?.view.window?.screen
            ?? statusItem?.button?.window?.screen
            ?? NSScreen.main)?.visibleFrame
    }

    private func applyPopoverSize(_ size: NSSize, persist: Bool) {
        let clamped = persist
            ? Settings.savePopoverSize(size, within: activeVisibleFrame)
            : Settings.clampedPopoverSize(size, within: activeVisibleFrame)
        popover.contentSize = clamped
        ui.popoverSize = clamped
    }

    private func syncPopoverAnimation() {
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func showPopover() {
        guard let button = statusItem.button else { return }
        syncPopoverAnimation()
        applyPopoverSize(Settings.savedPopoverSize(within: activeVisibleFrame), persist: false)
        ui.launchAtLogin = LoginItem.isEnabled
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        DispatchQueue.main.async { SmartTextView.active?.focus() }
        store.reloadFromDisk()
    }

    private func closePopover() {
        syncPopoverAnimation()
        popover.performClose(nil)
    }

    func popoverWillClose(_ notification: Notification) {
        syncPopoverAnimation()
    }

    func popoverDidClose(_ notification: Notification) {
        store.flush()
    }

    private func showContextMenu() {
        let menu = NSMenu()
        menu.addItem(ActionMenuItem("New Note") { [weak self] in
            self?.store.newNote()
            self?.showPopover()
        })
        menu.addItem(ActionMenuItem("Show Notes in Finder") { [weak self] in
            self?.store.revealInFinder()
        })
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit MenuNotes", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }
}

/// NSMenuItem that runs a closure.
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = .command, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        keyEquivalentModifierMask = modifiers
        target = self
    }

    required init(coder: NSCoder) { fatalError("not supported") }

    @objc private func fire() { handler() }
}
