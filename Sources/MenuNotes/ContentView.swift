import AppKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var store: NoteStore
    @EnvironmentObject private var ui: UIState
    @AppStorage(Settings.fontSizeKey) private var fontSize = Settings.defaultFontSize
    @AppStorage(Settings.monospacedKey) private var monospaced = false
    @State private var launchAtLogin = LoginItem.isEnabled
    @ScaledMetric(relativeTo: .callout) private var headerMinHeight: CGFloat = 40
    @ScaledMetric(relativeTo: .callout) private var iconButtonSize: CGFloat = 26
    @ScaledMetric(relativeTo: .caption) private var footerMinHeight: CGFloat = 28
    @ScaledMetric(relativeTo: .caption) private var statusDotSize: CGFloat = 5

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.6)
            if let note = store.selected {
                EditorView(
                    text: Binding(
                        get: { store.text(for: note.id) },
                        set: { store.update(note.id, text: $0) }
                    ),
                    noteID: note.id,
                    fontSize: fontSize,
                    monospaced: monospaced,
                    onEscape: ui.close
                )
            }
            footer
        }
        .frame(minWidth: Settings.minPopoverSize.width, minHeight: Settings.minPopoverSize.height)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 4) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(store.notes) { note in
                            TabPill(
                                title: note.title,
                                isSelected: note.id == store.selectedID,
                                select: { store.select(note.id) },
                                delete: { store.delete(note.id) }
                            )
                            .id(note.id)
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: store.selectedID) { id in
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id) }
                }
            }

            IconButton(symbol: "plus", help: "New Note (⌘N)") {
                store.newNote()
                DispatchQueue.main.async { SmartTextView.active?.focus() }
            }
            IconButton(symbol: ui.pinned ? "pin.fill" : "pin",
                       help: ui.pinned ? "Unpin (closes when you click away)" : "Pin (stay open)",
                       active: ui.pinned) {
                ui.pinned.toggle()
            }
            optionsMenu
        }
        .padding(.leading, 2)
        .padding(.trailing, 8)
        .padding(.vertical, 4)
        .frame(minHeight: headerMinHeight)
    }

    private var optionsMenu: some View {
        Menu {
            if let note = store.selected {
                Button("Copy Note") { store.copyToClipboard(note.id) }
                Button("Show in Finder") { store.revealInFinder() }
                Button("Delete Note") { store.delete(note.id) }
                Divider()
            }
            Toggle("Monospaced Font", isOn: $monospaced)
            Button("Bigger Text") { Settings.adjustFontSize(+1) }
            Button("Smaller Text") { Settings.adjustFontSize(-1) }
            Divider()
            Toggle("Launch at Login", isOn: Binding(
                get: { launchAtLogin },
                set: { LoginItem.set($0); launchAtLogin = LoginItem.isEnabled }
            ))
            Divider()
            Button("Quit MenuNotes") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: "ellipsis")
                .font(.callout.weight(.medium))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(minWidth: iconButtonSize, minHeight: iconButtonSize)
        .help("More")
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            Text(stats)
                .monospacedDigit()
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                Circle()
                    .fill(store.isSaving ? Color.orange : Color.green)
                    .frame(width: statusDotSize, height: statusDotSize)
                    .opacity(0.8)
                Text(store.isSaving ? "Saving" : "Saved")
            }
            .fixedSize()
            .animation(.easeInOut(duration: 0.2), value: store.isSaving)
            ResizeHandle(currentSize: { ui.popoverSize }) { newSize in
                ui.onResize?(newSize)
            }
        }
        .font(.caption)
        .foregroundStyle(.tertiary)
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        .frame(minHeight: footerMinHeight)
    }

    private var stats: String {
        let text = store.selected?.text ?? ""
        let words = text.split { $0.isWhitespace || $0.isNewline }.count
        return "\(words) \(words == 1 ? "word" : "words") · \(text.count) chars"
    }
}

// MARK: - Components

private struct TabPill: View {
    let title: String
    let isSelected: Bool
    let select: () -> Void
    let delete: () -> Void
    @State private var hovering = false
    @ScaledMetric(relativeTo: .callout) private var maxTabWidth: CGFloat = 120
    @ScaledMetric(relativeTo: .callout) private var horizontalPadding: CGFloat = 10
    @ScaledMetric(relativeTo: .callout) private var verticalPadding: CGFloat = 5

    var body: some View {
        Button(action: select) {
            Text(title)
                .font(.callout.weight(isSelected ? .medium : .regular))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: maxTabWidth)
                .foregroundStyle(isSelected ? .primary : .secondary)
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, verticalPadding)
                .background(
                    Capsule().fill(Color.primary.opacity(isSelected ? 0.09 : (hovering ? 0.05 : 0)))
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Delete Note", action: delete)
        }
    }
}

private struct IconButton: View {
    let symbol: String
    let help: String
    var active = false
    let action: () -> Void
    @State private var hovering = false
    @ScaledMetric(relativeTo: .callout) private var buttonSize: CGFloat = 26

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.callout.weight(.medium))
                .foregroundStyle(active ? Color.accentColor : (hovering ? Color.primary : Color.secondary))
                .frame(minWidth: buttonSize, minHeight: buttonSize)
                .background(
                    RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(hovering ? 0.06 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

private struct ResizeHandle: View {
    let currentSize: () -> NSSize
    let onResize: (NSSize) -> Void

    @State private var hovering = false
    @State private var dragStartSize: NSSize?
    @State private var dragStartMouse: NSPoint?
    @ScaledMetric(relativeTo: .caption) private var handleSize: CGFloat = 16

    var body: some View {
        Path { path in
            let s = handleSize
            path.move(to: CGPoint(x: s * 0.35, y: s * 0.85))
            path.addLine(to: CGPoint(x: s * 0.85, y: s * 0.35))
            path.move(to: CGPoint(x: s * 0.62, y: s * 0.85))
            path.addLine(to: CGPoint(x: s * 0.85, y: s * 0.62))
        }
        .stroke(style: StrokeStyle(lineWidth: 1.25, lineCap: .round))
        .foregroundStyle(.secondary)
        .opacity(hovering || dragStartSize != nil ? 0.9 : 0.45)
        .frame(width: handleSize, height: handleSize)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { _ in
                    let mouse = NSEvent.mouseLocation
                    if dragStartSize == nil {
                        dragStartSize = currentSize()
                        dragStartMouse = mouse
                    }
                    guard let startSize = dragStartSize, let startMouse = dragStartMouse else { return }
                    let dx = mouse.x - startMouse.x
                    let dy = startMouse.y - mouse.y
                    onResize(NSSize(width: startSize.width + dx, height: startSize.height + dy))
                }
                .onEnded { _ in
                    dragStartSize = nil
                    dragStartMouse = nil
                }
        )
        .help("Drag to resize")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Resize popover")
        .accessibilityHint("Drag to resize the popover")
    }
}
