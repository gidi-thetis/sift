# Sift

A native macOS file browser with a Windows Explorer feel: column filters, glob/regex filtering,
a preview pane, and thumbnail navigation that wraps from the end of one row to the start of the next.

## Build & run

```sh
scripts/build_app.sh          # release build → build/Sift.app
open build/Sift.app
```

Requires macOS 14+ and Xcode / Swift 6 toolchain. The app is ad-hoc signed, so the first time you
open Desktop/Documents/Downloads macOS asks for access (again after each rebuild). To show the Trash,
Sift needs Full Disk Access (System Settings → Privacy & Security → Full Disk Access); without it,
the Trash view offers to open the Trash in Finder instead.

## Filtering

| Where | What |
|---|---|
| **Filter box** (⌘F) | Live name filter. Mode switch: **Glob**, **Regex**, **Text**; **Aa** = case sensitive. |
| **Column headers** (Details view) | Click the **▾** on any header for a filter: checkboxes with counts (extension, type, size groups, date groups, first letter) plus ranges (size min/max, date from/to). Click elsewhere on the header to sort. Right-click a header to show/hide columns. |
| **Filters button** (⇧⌘F) | Same filters in tabs, usable from the thumbnail view too. |
| **Chips** | Each active filter shows as a chip under the address bar; click to edit, ✕ to remove. |
| **Right-click a file** | “Show Only .jpg Files”, “Hide .jpg Files”, “Show Only Images”. |
| **Subfolders** (⇧⌘R) | Flattens everything below the current folder, so filters search the whole tree. |

Counts in each checkbox list reflect the *other* active filters (faceted search).
By default folders stay visible while filtering so you can keep navigating (Options ▸ Always Show Folders).
Filters reset when you change folder unless Options ▸ Keep Filters When Changing Folder is on.

### Glob syntax

```
*.jpg                     extension
*.jpg;*.png;*.heic        any of several (; separates)
*.{jpg,png}               alternatives
IMG_????.*                ? = one character
[a-f]*  [!0-9]*           character sets
*.jpg;!thumb*             ! excludes
**/src/*.swift            with Subfolders on: match the relative path
invoice                   no wildcards → “contains”
```

Regex mode uses ICU regular expressions, matched anywhere in the name (`^IMG_\d{4}\.(jpe?g|heic)$`).
A pattern containing `/` is matched against the path relative to the current folder.

## Copying and moving

- **Progress window.** Copies and moves (⌘V, ⌥⌘V, drag & drop) run in the background. If one takes
  more than a moment, a small window shows the item being copied, how many items and bytes are done,
  the speed and the time remaining. It doesn't take the keyboard, so you can keep browsing.
  **Cancel** (or closing the window) stops after removing the half-copied item. What was already
  copied stays, and ⌘Z undoes it.
- **Name already taken.** When an item with the same name exists in the destination, Sift asks:
  **Keep Both** (the default; the new item is named `name (2).ext`, `name (3).ext`, …),
  **Replace** (the old item goes to the Trash, so ⌘Z brings it back), **Skip**, or **Stop** (Esc)
  to cancel the whole transfer. With several clashes, **Apply to all** answers them all at once.
  Pasting into the same folder still makes `name copy.ext` without asking.
- Copies clone files on APFS (instant, no extra space). Items are copied under a hidden temporary
  name and renamed into place when complete, so a cancelled or failed copy never leaves a broken
  file under the real name.

## Keyboard

| Key | Action |
|---|---|
| Arrows | Move. In thumbnails, ←/→ continue onto the next/previous row |
| Shift + arrows, Home, End, PgUp/PgDn | Extend selection / jump |
| Shift-click / ⌘-click / ⌘⇧-click | Select a range (in thumbnails it runs across rows) / add or remove one / add a range |
| Type letters | Jump to name (repeat a letter to cycle) |
| Return, ⌘↓, double-click | Open (folders open in place) |
| Space, ⌘Y | Quick Look — arrows keep moving through the folder in display order |
| ⌘↑, ⌥↑ | Parent folder |
| ⇧⌘T | Trash (also in the sidebar; drop files on it there to trash them) |
| ⌘[ ⌘] or ⌥← ⌥→ | Back / Forward |
| F2 | Rename |
| ⌫ (delete), ⌘⌫ or fn⌫ | Move to Trash (⌘Z to undo) |
| ⌘C / ⌘V / ⌥⌘V | Copy files / paste copies / move here |
| ⌥⌘C | Copy path |
| ⌘1 / ⌘2 | Thumbnails / Details |
| ⌘+ / ⌘− | Thumbnail size |
| ⇧⌘P | Preview pane |
| ⇧⌘. | Hidden files |
| ⌘L, ⇧⌘G | Type a path (or click empty space in the address bar) |
| ⌘T / ⌘N | New tab / window |
| F5, ⌘R | Refresh |

## Tests

```sh
swift test                    # core: globs, filters, sorting, grid navigation, loading,
                              #       BrowserModel (history, watcher, errors), file operations + undo
scripts/ui_tests.sh           # end-to-end, in a real window (~1 min); rebuilds build/Sift.app as debug
scripts/ui_tests.sh rename    # only the UI tests whose name contains "rename"
```

The UI tests (`Sources/Sift/UITests.swift`) drive the app with key presses, clicks, simulated drops
and popover checkboxes, then check the window and the disk. They cover:
- rename (F2), new folder, Trash, copy/paste and move-here, each with undo
- name conflicts (Keep Both, Replace, Skip, Stop, Apply to all) and the progress window with Cancel
- drag & drop onto list rows, thumbnails and the sidebar
- the column header ▾ popovers and their checkboxes, filter chips, sorting by header click
- the filter box, the sidebar (including the Trash), the address bar, history and the folder watcher
- hidden files, subfolders mode, view switching, thumbnail row wrapping and Shift-click ranges,
  Quick Look, new windows and tabs

They run in a temporary folder with a stand-in Trash, a private clipboard and a separate defaults
domain, so your files, Trash, clipboard and settings are not touched. Keyboard shortcuts need Sift to
be the active app: if macOS won't switch while you're typing elsewhere, the run prints `WAITING`
until you click its window.

## Layout

```
Sources/SiftCore/   model & logic (no UI): FileItem/loader, NameMatcher (glob/regex),
                    FilterState/FilterSnapshot/Facets, sorting, GridNavigator, BrowserModel,
                    FileOperations (rename/trash + undo), Transfers (copy/move plans, conflicts,
                    TransferJob with progress and cancel) and DropPolicy
Sources/Sift/       AppKit UI: window/menus (App.swift), BrowserViewController (coordinator),
                    ListViewController (details + filter headers), GridViewController (thumbnails),
                    FilterPanel.swift (SwiftUI filter popovers), Bars, Sidebar, PreviewPane, FileOps,
                    TransferUI (conflict sheets, progress window),
                    UITests.swift (end-to-end runner, `--ui-tests DIR`)
Tests/SiftCoreTests/
```

`Sift --open DIR --mode grid --keys "right right down space" --print-selection --snapshot out.png --quit`
drives the UI from the command line (see `Automation.swift`), which is handy for scripted checks.
