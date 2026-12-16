# MenuNotes

A tiny, fast scratchpad that lives in your Mac menu bar. Click the icon (or press **⌥⌘N** anywhere), type, and close. It saves as you type.

- **Lives in the menu bar.** No Dock icon and no windows to manage.
- **Saves as you type.** Notes are written to disk moments after you stop typing, and again when you close the popover or quit.
- **Plain Markdown files.** Your notes are ordinary `.md` files in the app's sandbox container at `~/Library/Containers/io.github.menunotes/Data/Library/Application Support/MenuNotes/Notes` (using your `BUNDLE_ID` if customized; open **··· → Show in Finder** to jump straight there). Sync, back up or grep them however you like. Changes made outside the app show up the next time you open it.
- **Smart editing**
  - `-`, `*`, `1.` and `- [ ]` lists continue when you press Return. Return on an empty item ends the list.
  - Tab / Shift-Tab indents and outdents list items or any selected lines.
  - Type `[]` + space to make a checkbox. Click it or press **⌘↩** to tick it off (finished items get struck through).
  - Light Markdown styling for headings, checkboxes, quotes, `inline code` and clickable links. The file stays plain text.
- **Multiple notes** as tabs. Blank notes tidy themselves away when you switch.
- **Clean UI** using native materials, with light and dark mode.

## Shortcuts

| Keys | Action |
| --- | --- |
| ⌥⌘N | Show / hide from anywhere |
| ⌘N | New note |
| ⌘1 … ⌘9 | Jump to note |
| ⌘[ / ⌘] | Previous / next note |
| ⌘↩ | Toggle checkbox on current line |
| ⌘+ / ⌘− / ⌘0 | Text size |
| ⌘F | Find |
| Esc / ⌘W | Close |

Right-click the menu bar icon for a quick menu. Use the 📌 button to keep the popover open while you work in other apps.

## Install

Requires macOS 13 Ventura or later and Xcode command line tools.

```sh
git clone https://github.com/asaiatin/MenuNotes.git
cd MenuNotes
make install     # builds MenuNotes.app and copies it to /Applications
```

Other targets: `make run` (build and launch from ./build), `make universal` (arm64 + x86_64), `make clean`. To sign with a Developer ID certificate instead of ad-hoc signing, set `SIGN_IDENTITY="Developer ID Application: ..."` when running `make` or `scripts/build-app.sh`.

Turn on **··· → Launch at Login** to start it automatically.

### Upgrading from an unsandboxed build

MenuNotes runs with macOS Hardened Runtime and App Sandbox enabled, so notes are stored inside its sandbox container rather than `~/Library/Application Support/MenuNotes/Notes`. If you are upgrading from an earlier unsandboxed build, copy your existing `.md` files once (replace `io.github.menunotes` if you built with a custom `BUNDLE_ID`):

```sh
mkdir -p ~/Library/Containers/io.github.menunotes/Data/Library/Application\ Support/MenuNotes/Notes
cp -n ~/Library/Application\ Support/MenuNotes/Notes/*.md \
  ~/Library/Containers/io.github.menunotes/Data/Library/Application\ Support/MenuNotes/Notes/
```

## Project layout

```
Sources/MenuNotes/
  MenuNotesApp.swift   app entry, status item, popover
  ContentView.swift    SwiftUI UI (tabs, footer, options menu)
  EditorView.swift     SwiftUI ↔ NSTextView bridge
  SmartTextView.swift  smart lists, checkboxes, Markdown styling
  NoteStore.swift      notes on disk + debounced autosave
  MainMenu.swift       keyboard shortcuts
  HotKey.swift         global hotkey (Carbon, no permissions needed)
Resources/MenuNotes.entitlements  App Sandbox entitlements
scripts/build-app.sh              builds and signs the .app bundle (Hardened Runtime + App Sandbox)
```

No third-party dependencies.

## Contributing

Issues and PRs are welcome. Please keep the app small and simple.

## License

MIT
