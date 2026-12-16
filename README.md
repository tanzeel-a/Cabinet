# Cabinet

A fast, native file manager for macOS that works like Windows File Explorer.

![Cabinet showing a folder in the details view, with the Quick access sidebar, breadcrumb address bar and command bar](docs/screenshot.png)

Cabinet is a small (about 1.3 MB) AppKit app with no dependencies. It reads folders straight from the file system (`getattrlistbulk`) and copies with APFS cloning, so big folders open instantly and same-disk copies take no time at all.

## What it does

- **Cut, Copy, Paste**: real *cut* for files. Cut items are dimmed until you paste, and pasting moves them. Esc cancels a cut.
- **Explorer layout**: Back / Forward / Up buttons, a clickable breadcrumb address bar (click › to jump to a sibling folder, click the empty part or press ⌘L to type a path), a command bar, a navigation pane with Quick access and drives, a details view, and a status bar with selection size and free space.
- **Name clashes**: Keep both, Replace or Skip, with "do this for all conflicts". Pasting into the same folder makes `name - Copy.ext`, as Windows does.
- **Progress window** for long copies, with speed, time left and Cancel.
- **Undo / Redo** (⌘Z / ⇧⌘Z) for moves, renames, new items, copies and Move to Trash.
- **Rename in place** with F2. Only the name is selected, not the extension.
- **New folder / New text document**, **Duplicate**, **Compress to ZIP**, **Extract All**.
- **Search**: typing filters the current folder instantly. Press Return to search all sub-folders. Wildcards work (`*.pdf`, `IMG_??.jpg`).
- **Tabs and windows**: native tabs (⌘T), open folders in a new tab or window, and drag files between them.
- **Preview pane** (⌥⌘P) and **Quick Look** (Space).
- **Properties** (⌘I): size, size on disk, file and folder counts, dates.
- **Natural sorting** (`Chapter 2` comes before `Chapter 10`), folders first, sort by any column, and choose which columns to show.
- Open with…, Share, Copy path, Open in Terminal, Show in Finder, Pin to Quick access, Show hidden items (⇧⌘.), Show file extensions.
- The list updates live when files change on disk.

## Install

You need macOS 13 or later and the Xcode command-line tools (`xcode-select --install`).

```bash
git clone https://github.com/tanzeel-a/Cabinet.git
cd Cabinet
./build.sh install      # builds build/Cabinet.app and copies it to /Applications
```

`./build.sh` alone only builds, and `./build.sh run` builds and opens the app. The app is signed ad-hoc on the Mac that builds it, so it needs no developer account. If you copy the app to another Mac, build it there instead.

To see every folder (Mail, Messages, other apps' data, and so on), give Cabinet **Full Disk Access** in System Settings › Privacy & Security. Cabinet shows a button that takes you there when a folder can't be opened.

## Keyboard shortcuts

| Action | Keys |
| --- | --- |
| Open | Return, ⌘↓, ⌘O |
| Back / Forward | Backspace or ⌘[ / ⌘] (mouse buttons 4/5 work too) |
| Up one folder | ⌘↑ or ⌥↑ |
| Cut / Copy / Paste | ⌘X / ⌘C / ⌘V |
| Rename | F2 |
| Move to Trash | Delete, or ⌘⌫ |
| Delete permanently | ⇧Delete, or ⌥⌘⌫ |
| Undo / Redo | ⌘Z / ⇧⌘Z |
| New folder / New text document | ⇧⌘N / ⌥⌘N |
| Duplicate | ⌘D |
| Quick Look | Space |
| Properties | ⌘I |
| Copy path | ⌥⌘C |
| Edit address / Go to folder | ⌘L / ⇧⌘G |
| Search | ⌘F, then Return to search sub-folders |
| New tab / New window / Close | ⌘T / ⌘N / ⌘W |
| Open in new tab / new window | ⌃⌘O / ⌥⌘O |
| Show hidden items | ⇧⌘. |
| Navigation pane / Preview pane | ⌥⌘S / ⌥⌘P |
| Refresh | ⌘R |

## Notes

- Copy and Paste use the normal macOS clipboard, so you can copy in Cabinet and paste in Finder, or the other way round. A *cut* only means "move" inside Cabinet: if you paste a Cabinet cut in Finder, Finder copies. Use ⌥⌘V there to move.
- Replace sends the old item to the Trash, so you can get it back.
- Cabinet can be used next to Finder. It doesn't change any system settings.

## Project layout

```
Sources/CabinetCore   file system engine: fast listing, sorting, naming, copy/move, search (unit-tested)
Sources/Cabinet       the AppKit app: window, address bar, sidebar, file list, operations, menus
Tests/                XCTest suite for CabinetCore (run with `swift test`)
Scripts/make-icon.swift  draws the app icon
build.sh              builds, bundles and signs Cabinet.app
```
