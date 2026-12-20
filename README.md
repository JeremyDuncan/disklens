# DiskLens

A native Mac app that shows what is using your disk, as a zoomable treemap. Think WinDirStat, built for macOS.

## Build and run

Needs macOS 15 or later and Xcode.

```sh
./scripts/build-app.sh
open build/DiskLens.app
```

To keep it, drag `build/DiskLens.app` into Applications. To work on it in Xcode, open `Package.swift`.

### Full Disk Access

Without it, macOS hides some folders and asks about others one at a time. Add DiskLens in
**System Settings > Privacy & Security > Full Disk Access**, then reopen the app.

The build is signed ad hoc by default, so macOS may treat each rebuild as a new app and need the permission
again. To avoid that, sign with a certificate: `CODESIGN_IDENTITY="Apple Development: …" ./scripts/build-app.sh`

## Using it

| Action | How |
|---|---|
| Select | Click a block or row |
| Select several | ⌘-click blocks or rows; ⇧-click for a range in lists |
| Zoom in / out | Double-click / ⌘↑ or the breadcrumbs |
| Highlight a file type | Types tab, then click a type |
| Preview | Space (↑ and ↓ step through the list while it is open), or ⌘Y |
| Reveal in Finder | ⇧⌘R |
| Move to Trash (asks first) | Trash icon on a row or block, or ⌘⌫ |
| Scan a folder / rescan | ⌘O / ⌘R |

`DiskLens.app/Contents/MacOS/DiskLens --scan <folder>` starts scanning at launch.

## Clean

Finds old app caches, logs, Xcode build data, developer caches, installers and device backups. Only the first three
start out selected, and only items unchanged for 30 days. Everything goes to the Trash. It leaves out macOS's own
caches and any folder holding JetBrains Local History, which is undo history for your code.

## More ways to free space

- **Duplicates**: files of 1 MB and up with identical contents, compared with SHA-256. Selecting the extras
  keeps one copy; you can also select every copy, after a warning. Files are checked again for changes before removal. Copies that share storage (APFS clones) are counted as freeing nothing.
- **Large & Old Files**: files over 100 MB, by the last time they were opened, changed or added.
- **Code Projects**: `node_modules`, `target`, `venv`, `Pods` and similar, only where the file that recreates them is present.
- **Uninstall Apps**: an app plus its files in your Library, matched by its unique ID. Files outside your home
  folder, such as in `/Library`, aren't included.
- **App Leftovers**: files that seem to belong to removed apps, and startup entries whose program is gone.
- **Stale Data**: old downloads, installers, screenshots, Messages and Mail attachments, and device backups, by last use.

Duplicates, Large & Old Files, and Code Projects skip hidden folders, `Library`, apps, and packages such as photo libraries.

## Privacy

- **Privacy Cleaner**: history, cookies, website data and saved tabs for Chrome, Arc, Edge, Brave, Vivaldi and Chromium
  (Firefox: all but history, which shares a file with bookmarks), plus recent items, macOS's download log, Terminal history
  and saved file previews. The browser must be closed. Passwords, bookmarks and autofill are never touched. Everything goes
  to the Trash except file previews, which macOS clears at once. Clear Safari in Safari.
- **Sensitive Files**: passwords, private keys, identity and tax documents, found by name and inside text files up to 1 MB.
  It doesn't read inside PDFs, Office files or photos, and it skips `Library`, hidden folders and downloaded packages.

## Protected

Files and folders on this list are left out of the cleanup tools and refused by every Move to Trash, including anything
inside them and any folder that contains them. Finder and other apps can still delete them.

## What Changed

Each finished scan saves the sizes of folders over 5 MB in `~/Library/Application Support/DiskLens` (the last 20 per
location, only on this Mac). Compare any of them with the latest scan.

## Low Space Alert

Shows free space in the menu bar and can notify you when it runs low. While the menu bar item is on, closing the window
leaves DiskLens running.

## Trash

Lists what is in the Trash, including on other disks, and empties it after you confirm. This is the only place DiskLens
deletes files permanently. It needs Full Disk Access. Files trashed from iCloud Drive may need to be emptied in Finder.

## Wipe Free Space

Fills free space with random data and releases it. The fill file has no name on disk, so the space comes back even
after a crash. It keeps 2 GB free (2% on small disks) until a brief last step.

It makes recovery much harder but can't guarantee it: APFS holds back some space, and SSDs have spare blocks no app
can reach. FileVault is the real protection for deleted data on an SSD.

## What the sizes mean

- Sizes are space allocated on disk, like `du`, so cloud-only files count as about zero.
- Hard-linked files count once. APFS clones count in full each time, so deleting one may free less than shown.
- A scan stays on one disk. After a whole-disk scan, "used but not shown" covers snapshots, virtual memory, other
  macOS volumes, and unreadable folders.

## Code

- `Sources/DiskLensCore`: scanner (`getattrlistbulk` on several threads), in-memory tree, treemap layout, cleanup rules, Trash handling, wiper
- `Sources/DiskLens`: SwiftUI app
- `Tests`: run with `swift test`
