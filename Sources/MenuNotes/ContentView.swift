import AppKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var store: NoteStore
    @EnvironmentObject private var ui: UIState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(Settings.fontSizeKey) private var fontSize = Settings.defaultFontSize
    @AppStorage(Settings.monospacedKey) private var monospaced = false
    @ScaledMetric(relativeTo: .callout) private var headerMinHeight: CGFloat = 40
    @ScaledMetric(relativeTo: .callout) private var iconButtonSize: CGFloat = 26

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.6)
            if let tab = store.selected {
                EditorView(
                    noteID: tab.id,
                    externalRevision: store.externalRevision,
                    fontSize: fontSize,
                    monospaced: monospaced,
                    textForNote: { store.text(for: $0) },
                    onTextChange: { store.update(tab.id, text: $0) },
                    onEscape: ui.close
                )
            }
            FooterView(
                state: store.footer,
                popoverSize: ui.popoverSize,
                onResize: { ui.onResize?($0) },
                onStepResize: { ui.adjustPopoverSize(steps: $0) },
                onResetSize: { ui.resetPopoverSize() }
            )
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
                        ForEach(store.tabs) { tab in
                            TabPill(
                                title: tab.title,
                                isSelected: tab.id == store.selectedID,
                                select: { store.select(tab.id) },
                                delete: { store.delete(tab.id) }
                            )
                            .id(tab.id)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                }
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: store.selectedID) { id in
                    if reduceMotion {
                        proxy.scrollTo(id)
                    } else {
                        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id) }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Notes")

            IconButton(
                symbol: "plus",
                label: "New Note",
                help: "New Note (⌘N)"
            ) {
                store.newNote()
                DispatchQueue.main.async { SmartTextView.active?.focus() }
            }
            IconButton(
                symbol: ui.pinned ? "pin.fill" : "pin",
                label: "Pin popover",
                help: ui.pinned ? "Unpin (⇧⌘P) — closes when you click away" : "Pin (⇧⌘P) — stay open",
                isToggled: ui.pinned
            ) {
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
                Button("Copy Note (⇧⌘C)") { store.copyToClipboard(note.id) }
                Button("Show in Finder (⇧⌘R)") { store.revealInFinder() }
                Button("Delete Note (⌘⌫)") { store.delete(note.id) }
                Divider()
            }
            Toggle("Monospaced Font (⇧⌘M)", isOn: $monospaced)
            Button("Bigger Text (⌘+)") { Settings.adjustFontSize(+1) }
            Button("Smaller Text (⌘−)") { Settings.adjustFontSize(-1) }
            Divider()
            Button("Larger Window (⌥⌘+)") { ui.adjustPopoverSize(steps: 1) }
            Button("Smaller Window (⌥⌘−)") { ui.adjustPopoverSize(steps: -1) }
            Button("Default Window Size (⌥⌘0)") { ui.resetPopoverSize() }
            Divider()
            Toggle("Launch at Login (⇧⌘L)", isOn: Binding(
                get: { ui.launchAtLogin },
                set: { ui.setLaunchAtLogin($0) }
            ))
            Divider()
            Button("Quit MenuNotes (⌘Q)") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: "ellipsis")
                .font(.callout.weight(.medium))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(minWidth: iconButtonSize, minHeight: iconButtonSize)
        .focusRing(RoundedRectangle(cornerRadius: 6))
        .help("More")
        .accessibilityLabel("More options")
        .accessibilityHint("Shows note, display, and app options")
    }

}

// MARK: - Components

private struct FooterView: View {
    @ObservedObject var state: FooterState
    let popoverSize: NSSize
    let onResize: (NSSize) -> Void
    let onStepResize: (CGFloat) -> Void
    let onResetSize: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var announcementWork: DispatchWorkItem?
    @State private var isFooterVisible = false
    @ScaledMetric(relativeTo: .caption) private var footerMinHeight: CGFloat = 28
    @ScaledMetric(relativeTo: .caption) private var statusDotSize: CGFloat = 5

    private var footerForeground: Color {
        ThemeColors.color(
            for: .footerMetadata,
            colorScheme: colorScheme,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(state.statsText)
                .monospacedDigit()
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                Circle()
                    .fill(state.isSaving ? Color.orange : Color.green)
                    .frame(width: statusDotSize, height: statusDotSize)
                    .opacity(colorSchemeContrast == .increased ? 1.0 : 0.8)
                    .accessibilityHidden(true)
                Text(state.isSaving ? "Saving" : "Saved")
            }
            .fixedSize()
            .accessibilityElement(children: .combine)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: state.isSaving)
            ResizeHandle(
                popoverSize: popoverSize,
                restColor: footerForeground,
                onResize: onResize,
                onStepResize: onStepResize,
                onResetSize: onResetSize
            )
        }
        .font(.caption)
        .foregroundStyle(footerForeground)
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 2)
        .frame(minHeight: footerMinHeight)
        .onAppear { isFooterVisible = true }
        .onDisappear {
            isFooterVisible = false
            cancelSaveAnnouncement()
        }
        .onChange(of: state.isSaving) { isSaving in
            if isSaving {
                cancelSaveAnnouncement()
            } else {
                scheduleSaveAnnouncement()
            }
        }
    }

    private func scheduleSaveAnnouncement() {
        cancelSaveAnnouncement()
        guard isFooterVisible else { return }
        let work = DispatchWorkItem {
            guard self.isFooterVisible, !self.state.isSaving else { return }
            NSAccessibility.post(
                element: NSApplication.shared,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: "Saved",
                    .priority: NSAccessibilityPriorityLevel.low.rawValue
                ]
            )
            self.announcementWork = nil
        }
        announcementWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func cancelSaveAnnouncement() {
        announcementWork?.cancel()
        announcementWork = nil
    }
}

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
        .buttonStyle(AccessibleButtonStyle())
        .focusRing(Capsule())
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Delete Note", action: delete)
        }
        .accessibilityLabel(title)
        .accessibilitySelected(isSelected)
        .accessibilityAction(named: "Delete Note", delete)
    }
}

private struct IconButton: View {
    let symbol: String
    let label: String
    let help: String
    var hint: String? = nil
    var isToggled: Bool? = nil
    let action: () -> Void
    @State private var hovering = false
    @ScaledMetric(relativeTo: .callout) private var buttonSize: CGFloat = 26

    private var isActive: Bool { isToggled ?? false }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.callout.weight(.medium))
                .foregroundStyle(isActive ? Color.accentColor : (hovering ? Color.primary : Color.secondary))
                .frame(minWidth: buttonSize, minHeight: buttonSize)
                .background(
                    RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(hovering ? 0.06 : 0))
                )
                .contentShape(Rectangle())
                .accessibilityHidden(true)
        }
        .buttonStyle(AccessibleButtonStyle())
        .focusRing(RoundedRectangle(cornerRadius: 6))
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(label)
        .accessibilityHint(hint ?? help)
        .modifier(ToggleAccessibilityModifier(isToggled: isToggled))
    }
}

private struct ToggleAccessibilityModifier: ViewModifier {
    let isToggled: Bool?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let isToggled {
            content
                .accessibilityValue(isToggled ? "On" : "Off")
                .accessibilitySelected(isToggled)
        } else {
            content
        }
    }
}

private extension View {
    @ViewBuilder
    func accessibilitySelected(_ isSelected: Bool) -> some View {
        if isSelected {
            accessibilityAddTraits(.isSelected)
        } else {
            accessibilityRemoveTraits(.isSelected)
        }
    }
}

private struct ResizeHandle: View {
    let popoverSize: NSSize
    let restColor: Color
    let onResize: (NSSize) -> Void
    let onStepResize: (CGFloat) -> Void
    let onResetSize: () -> Void

    @State private var hovering = false
    @State private var dragStartSize: NSSize?
    @State private var dragStartMouse: NSPoint?
    @ScaledMetric(relativeTo: .caption) private var handleSize: CGFloat = 24

    private var isActive: Bool { hovering || dragStartSize != nil }

    private var accessibilitySizeValue: String {
        "\(Int(popoverSize.width.rounded())) by \(Int(popoverSize.height.rounded())) points"
    }

    var body: some View {
        Path { path in
            let s = handleSize
            path.move(to: CGPoint(x: s * 0.46, y: s * 0.83))
            path.addLine(to: CGPoint(x: s * 0.83, y: s * 0.46))
            path.move(to: CGPoint(x: s * 0.65, y: s * 0.83))
            path.addLine(to: CGPoint(x: s * 0.83, y: s * 0.65))
        }
        .stroke(style: StrokeStyle(lineWidth: 1.25, lineCap: .round))
        .foregroundStyle(isActive ? Color.primary : restColor)
        .frame(width: handleSize, height: handleSize)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(Color.primary.opacity(isActive ? 0.06 : 0))
        )
        .contentShape(Rectangle())
        .focusable(true)
        .focusRing(RoundedRectangle(cornerRadius: 4))
        .onHover { hovering = $0 }
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { _ in
                    let mouse = NSEvent.mouseLocation
                    if dragStartSize == nil {
                        dragStartSize = popoverSize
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
        .help("Drag to resize (⌥⌘+ / ⌥⌘− / ⌥⌘0)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Resize popover")
        .accessibilityValue(accessibilitySizeValue)
        .accessibilityHint("Drag to resize, or adjust to change popover size. Shortcuts: Option-Command-Plus, Minus, and Zero.")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                onStepResize(1)
            case .decrement:
                onStepResize(-1)
            @unknown default:
                break
            }
        }
        .accessibilityAction(named: "Reset popover size", onResetSize)
    }
}

private struct AccessibleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

private struct FocusRingModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .focused($isFocused)
            .overlay(
                shape
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .opacity(isFocused ? 1 : 0)
                    .allowsHitTesting(false)
            )
    }
}

private extension View {
    func focusRing<S: InsettableShape>(_ shape: S) -> some View {
        modifier(FocusRingModifier(shape: shape))
    }
}
