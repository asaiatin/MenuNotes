import AppKit
import SwiftUI

/// Bridges SmartTextView into SwiftUI.
struct EditorView: NSViewRepresentable {
    @Binding var text: String
    let noteID: String
    let fontSize: Double
    let monospaced: Bool
    let onEscape: () -> Void

    private func appearanceState(from environment: EnvironmentValues) -> AppearanceState {
        AppearanceState(
            colorScheme: environment.colorScheme,
            contrast: environment.colorSchemeContrast,
            reduceTransparency: environment.accessibilityReduceTransparency
        )
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        makeScrollView(
            coordinator: context.coordinator,
            appearance: appearanceState(from: context.environment)
        )
    }

    func makeScrollView(coordinator: Coordinator, appearance: AppearanceState? = nil) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay

        let tv = SmartTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.baseFontSize = fontSize
        tv.monospaced = monospaced
        tv.onEscape = onEscape
        tv.configure()
        tv.delegate = coordinator
        tv.applyAppearance()
        tv.string = text
        tv.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))

        coordinator.noteID = noteID
        coordinator.appearanceState = appearance
        scroll.documentView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        updateScrollView(
            scroll,
            coordinator: context.coordinator,
            appearance: appearanceState(from: context.environment)
        )
    }

    func updateScrollView(_ scroll: NSScrollView, coordinator: Coordinator, appearance: AppearanceState? = nil) {
        coordinator.parent = self
        guard let tv = scroll.documentView as? SmartTextView else { return }
        tv.onEscape = onEscape

        let appearanceChanged = appearance != nil && coordinator.appearanceState != appearance
        if tv.baseFontSize != fontSize
            || tv.monospaced != monospaced
            || appearanceChanged
        {
            tv.baseFontSize = fontSize
            tv.monospaced = monospaced
            if let appearance {
                coordinator.appearanceState = appearance
            }
            tv.applyAppearance()
        }

        if coordinator.noteID != noteID {
            // Switched notes: load fresh text, reset undo, put cursor at the end.
            coordinator.noteID = noteID
            tv.invalidateLinkDetection()
            tv.string = text
            tv.refreshCheckboxAccessibilityElements(resetExisting: true)
            tv.undoManager?.removeAllActions()
            let end = NSRange(location: (text as NSString).length, length: 0)
            tv.setSelectedRange(end)
            tv.scrollRangeToVisible(end)
            tv.focus()
        } else if tv.string != text {
            // Changed on disk while not being edited.
            let sel = tv.selectedRange()
            tv.invalidateLinkDetection()
            tv.string = text
            tv.refreshCheckboxAccessibilityElements(resetExisting: true)
            tv.undoManager?.removeAllActions()
            tv.setSelectedRange(NSRange(location: min(sel.location, (text as NSString).length), length: 0))
        }
    }

    struct AppearanceState: Equatable {
        let colorScheme: ColorScheme
        let contrast: ColorSchemeContrast
        let reduceTransparency: Bool
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: EditorView
        var noteID = ""
        var appearanceState: AppearanceState?
        var openURL: (URL) -> Void = { _ = NSWorkspace.shared.open($0) }

        init(_ parent: EditorView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            let url: URL?
            if let linkURL = link as? URL {
                url = linkURL
            } else if let linkString = link as? String {
                url = URL(string: linkString)
            } else {
                url = nil
            }
            if let url, Markdown.isAllowedLinkURL(url) {
                openURL(url)
            }
            return true
        }
    }
}
