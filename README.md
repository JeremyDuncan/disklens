# DiskLens

A native Mac app that shows what is using your disk and helps you clean it up. Think WinDirStat, built for macOS.

![The disk map, with every file drawn as a block sized by the space it uses](docs/screenshots/disk-map.png)

- **See** every file and folder as a zoomable map, colored by type
- **Free up space** from old caches, duplicates, forgotten files, unused apps and code projects
- **Protect your privacy** by clearing browser traces and finding sensitive files
- **Stay safe**: you confirm before anything is removed, and almost everything goes to the Trash first

It runs entirely on your Mac and makes no network connections.

*The screenshots use made-up files and apps.*

## Contents

[Build and run](#build-and-run) · [Disk Map](#disk-map) · [Free up space](#free-up-space) · [Privacy](#privacy) ·
[Tools](#tools) · [What the sizes mean](#what-the-sizes-mean) · [Code](#code)

## Build and run

Needs macOS 15 or later and the full Xcode app, from the
[Mac App Store](https://apps.apple.com/app/xcode/id497799835). The Command Line Tools alone aren't enough: they can lack
the SwiftUI macro plugin the build needs.

After installing Xcode, select it and finish its setup (once):

```sh
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
sudo xcodebuild -license accept
sudo xcodebuild -runFirstLaunch
```

Then build and open the app:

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

## Disk Map

Choose a disk or folder to scan. Bigger blocks use more space. Double-click to zoom in.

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

### Highlight a file type

![The map with only video files highlighted, next to totals for each file type](docs/screenshots/file-types.png)

### Preview with the spacebar

![A Quick Look preview of a picture on top of the map](docs/screenshots/quick-look.png)

### Delete several items at once

![Three folders selected, with a confirmation listing what will move to the Trash](docs/screenshots/delete-several.png)

## Free up space

### Clean

Finds old app caches, logs, Xcode build data, developer caches, installers and device backups. Only the first three
start out selected, and only items unchanged for 30 days. It leaves out macOS's own caches and any folder holding
JetBrains Local History, which is undo history for your code.

![Clean, with groups of old caches, logs and build data](docs/screenshots/clean.png)

### Duplicates

Files of 1 MB and up with identical contents, compared with SHA-256. Sort by size, then select every extra copy at once,
keeping the oldest or newest. You can also select every copy, after a warning. Files are checked again for changes before
removal. Copies that share storage (APFS clones) are counted as freeing nothing.

![Duplicates, with the extra copies of each file selected](docs/screenshots/duplicates.png)

### Large & Old Files

Files over 100 MB, by the last time they were opened, changed or added.

![Large files that haven't been used for over a year](docs/screenshots/large-old-files.png)

### Stale Data

Old downloads, installers, screenshots, Messages and Mail attachments, and device backups, by last use.

![Stale Data, grouped by kind](docs/screenshots/stale-data.png)

### Code Projects

`node_modules`, `target`, `venv`, `Pods` and similar, only where the file that recreates them is present.

![Rebuildable folders in projects that have been idle for months](docs/screenshots/code-projects.png)

Duplicates, Large & Old Files, and Code Projects skip hidden folders, `Library`, apps, and packages such as photo libraries.

### Uninstall Apps

An app plus its files in your Library, matched by its unique ID. Files outside your home folder, such as in `/Library`,
aren't included.

![An app selected together with its caches, settings and data](docs/screenshots/uninstall-apps.png)

### App Leftovers

Files that seem to belong to apps you've already removed, and startup entries whose program is gone.

![Files left behind by removed apps](docs/screenshots/app-leftovers.png)

### Trash

Lists what is in the Trash, including on other disks, and empties it after you confirm. This is the only place DiskLens
deletes your files permanently. It needs Full Disk Access. Files trashed from iCloud Drive may need to be emptied in Finder.

![The Trash screen with an Empty Trash button](docs/screenshots/trash.png)

## Privacy

### Privacy Cleaner

Clears history, cookies, website data and saved tabs for Chrome, Arc, Edge, Brave, Vivaldi and Chromium (Firefox: all but
history, which shares a file with bookmarks). Also clears recent items, macOS's download log, Terminal history and saved
file previews.

The browser must be closed. Passwords, bookmarks and autofill are never touched. Everything goes to the Trash except file
previews, which macOS clears at once. Clear Safari in Safari.

![Privacy Cleaner, listing traces for each browser profile](docs/screenshots/privacy-cleaner.png)

### Sensitive Files

Finds passwords, private keys, identity and tax documents, by name and inside text files up to 1 MB. It doesn't read inside
PDFs, Office files or photos, and it skips `Library`, hidden folders and downloaded packages, so an empty list is not a
guarantee.

![Sensitive Files, with the reason each file was listed](docs/screenshots/sensitive-files.png)

### Wipe Free Space

Fills free space with random data and releases it. The fill file has no name on disk, so the space comes back even
after a crash. It keeps 2 GB free (2% on small disks) until a brief last step.

It makes recovery much harder but can't guarantee it: APFS holds back some space, and SSDs have spare blocks no app
can reach. FileVault is the real protection for deleted data on an SSD.

![Wipe Free Space, explaining what a wipe can and can't do](docs/screenshots/wipe-free-space.png)

## Tools

### What Changed

Each finished scan saves the sizes of folders over 5 MB in `~/Library/Application Support/DiskLens` (the last 20 per
location, only on this Mac). Compare any of them with the latest scan.

![Folders that grew or shrank since an earlier scan](docs/screenshots/what-changed.png)

### Low Space Alert

Shows free space in the menu bar and can notify you when it runs low. While the menu bar item is on, closing the window
leaves DiskLens running.

![Low Space Alert settings](docs/screenshots/low-space-alert.png)

### Protected

Files and folders on this list are left out of the cleanup tools and refused by every Move to Trash, including anything
inside them and any folder that contains them. Finder and other apps can still delete them.

![The Protected list with two folders on it](docs/screenshots/protected.png)

## What the sizes mean

- Sizes are space allocated on disk, like `du`, so cloud-only files count as about zero.
- Hard-linked files count once. APFS clones count in full each time, so deleting one may free less than shown.
- A scan stays on one disk. After a whole-disk scan, "used but not shown" covers snapshots, virtual memory, other
  macOS volumes, and unreadable folders.

## Code

- `Sources/DiskLensCore`: scanner (`getattrlistbulk` on several threads), in-memory tree, treemap layout, cleanup rules, Trash handling, wiper
- `Sources/DiskLens`: SwiftUI app
- `Tests`: run with `swift test`
