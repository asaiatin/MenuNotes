import SwiftUI

struct ContentView: View {
    static let size = CGSize(width: 400, height: 480)

    @EnvironmentObject private var store: NoteStore
    @EnvironmentObject private var ui: UIState
    @AppStorage(Settings.fontSizeKey) private var fontSize = Settings.defaultFontSize
    @AppStorage(Settings.monospacedKey) private var monospaced = false
    @State private var launchAtLogin = LoginItem.isEnabled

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
            FooterView(state: store.footer)
        }
        .frame(width: Self.size.width, height: Self.size.height)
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
                }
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
        .frame(height: 40)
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
                .font(.system(size: 13, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: 26, height: 26)
        .help("More")
    }

}

// MARK: - Components

private struct FooterView: View {
    @ObservedObject var state: FooterState

    var body: some View {
        HStack {
            Text(state.statsText)
                .monospacedDigit()
            Spacer()
            HStack(spacing: 5) {
                Circle()
                    .fill(state.isSaving ? Color.orange : Color.green)
                    .frame(width: 5, height: 5)
                    .opacity(0.8)
                Text(state.isSaving ? "Saving" : "Saved")
            }
            .animation(.easeInOut(duration: 0.2), value: state.isSaving)
        }
        .font(.system(size: 11))
        .foregroundStyle(.tertiary)
        .padding(.horizontal, 14)
        .frame(height: 28)
    }
}

private struct TabPill: View {
    let title: String
    let isSelected: Bool
    let select: () -> Void
    let delete: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: select) {
            Text(title)
                .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 120)
                .foregroundStyle(isSelected ? .primary : .secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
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

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(active ? Color.accentColor : (hovering ? Color.primary : Color.secondary))
                .frame(width: 26, height: 26)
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
