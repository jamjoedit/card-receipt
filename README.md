# Card Receipt

**A pre-erase safety check and paper trail for DITs, on macOS.**

Before a camera or sound card goes back to set to be erased, Card Receipt confirms that every file
on it is safely on each of your backup drives. It checks names, exact sizes and Silverstack's
ASC MHL checksum lists, then saves a dated **PASS** or **FAIL** receipt with a screenshot. It can
also catalogue whole backup drives, so you can browse and search them after they've been unplugged
or shipped.

Card Receipt only ever **reads** cards and drives. It never changes, moves or deletes anything on
them.

---

## Contents

- [How it works](#how-it-works)
- [Checking a card](#checking-a-card)
- [Checking any folder](#checking-any-folder-check-custom-location)
- [What gets checked](#what-gets-checked)
- [Receipts](#receipts)
- [Projects and days](#projects-and-days)
- [Drive catalogues](#drive-catalogues)
- [Silverstack automation](#silverstack-automation)
- [Settings](#settings)
- [Updates](#updates)
- [Privacy and safety](#privacy-and-safety)
- [Requirements](#requirements)
- [Command line](#command-line)
- [Building from source](#building-from-source)
- [Project layout](#project-layout)
- [Developer](#developer)

---

## How it works

1. Silverstack offloads a card to your backup drives and writes an ASC MHL checksum list for
   each copy.
2. ParaShoot (or you) is about to erase the card.
3. You press the **Check Card** shortcut (⌃⌥⌘E by default) from any app, or Silverstack triggers
   the check itself when the offload finishes.
4. Card Receipt finds the card, finds its copy on every drive you've ticked, and compares the two
   file by file.
5. A result card shows **PASS** (ready to erase) or **FAIL** with exactly which files and drives
   are the problem. A receipt and a screenshot are saved to the current project.

## Checking a card

- **One shortcut, from anywhere.** Press the global shortcut while ParaShoot's "You are good to
  go" box is up. The screen is captured first, so the receipt shows the confirmation exactly as it
  was.
- **Automatic card detection.** Mounted exFAT, FAT and UDF volumes are treated as cards (UDF is used by some cinema camera media). If several are
  inserted, you choose which to check, or check them all.
- **Check part of a card.** Pick only some of a card's folders to check, for example one camera's
  folder on a shared drone card. The receipt lists what was skipped.
- **Backup drives you choose.** Tick the drives that must hold every card in the **Backup Drives**
  panel. A card only passes if it's on *all* of them. A ticked drive that isn't plugged in is shown
  in red, and checks fail until it's back.
- **Backup folders.** A backup that lives in a folder rather than on a whole drive (for example a
  folder on this Mac) can be added with **Add Backup Folder…** under Backup Drives. It's ticked and
  required just like a drive, shown with its path, and only ever read. A ticked folder that has
  been moved or deleted is shown in red and checks fail. Removing it from the list deletes nothing.
- **Compact progress.** A small notification in the top-right corner shows progress while a check
  runs.
- **A clear result.** The result appears at the top of the receipts list, with verified, no-checksum
  and failed counts and a button to open the receipt. PASS plays a chime; FAIL plays an alert.

## Checking any folder (Check Custom Location)

Check any folder against the ticked drives in the same way as a card: a roll on a shuttle drive, a
sound folder, or a copy on this Mac.

- Choose a folder or drop one onto the panel. Recent folders are remembered.
- **Only check files exist:** turn this on to pass when every file is on each drive with the same
  name and size, without needing a checksum list. Use it for copies that were never made by
  Silverstack.
- With it off, files must match Silverstack's checksum list. Any files without one are found by name
  and size instead, and listed in an orange **Found, no checksum** section rather than failing.

## What gets checked

For every file on the card (or in the folder), on every ticked drive:

| Check | Meaning |
|---|---|
| **Present** | A file with the same path is in the copied roll folder |
| **Exact size** | The copy is exactly the same number of bytes |
| **In the checksum list** | Silverstack's ASC MHL for that roll lists the file, with the same size |
| **Re-hash** *(optional)* | Every file on the card is read again and its xxHash64 compared with the MHL |

**Matching details:**
- **Finding the roll:** the roll folder is found through its `ascmhl` folder. It works however
  deeply it's nested, and with any folder prefix Silverstack added.
- **Name case:** names are matched without regard to upper or lower case, as macOS and exFAT do.
  So `PRIVATE` on a card matches `private` on a drive.
- **Skipped files:** system clutter is never compared (`.DS_Store`, `._` files, `.Spotlight-V100`,
  `.Trashes`, `System Volume Information`, `$RECYCLE.BIN`, `Thumbs.db` and similar), plus anything
  in the MHL's own ignore list.

The result lists every file in sections: ❌ **Failed** with the reason per drive, ⚠️ **Found, no
checksum** in orange, and ✅ **Verified** in green. You see what's safe, not only what's wrong.

## Receipts

Every check saves a receipt into today's folder of the active project:

- **`… PASS.txt` / `… FAIL.txt`:** a readable report of the card, the drives, every file and the
  verdict.
- **`….json`:** the same information as data, which the app uses to show the receipt.
- **`….png`:** the screenshot taken when the check started, one per display.

In the app:
- **Browse:** receipts are grouped by day, with the card, time, file count, size and number of
  drives for each.
- **Search and filter:** search by card or drive name, or "FAIL". Switch between **All**,
  **Completed** and **Failed**.
- **Open a receipt:** you see the verdict, each drive's result, the per-file sections and the
  screenshot.
- **Tidy up:** drag a receipt onto another project, subfolder or day to move it. Move receipts to
  the Trash from the list; they can always be put back.

## Projects and days

- **Projects:** create one per job, with optional notes.
- **Subfolders:** add them inside a project, for example one per roll or shoot day.
- **Day folders:** each project or subfolder gets a `yyyy-mm-dd` folder per day, created
  automatically.
- **Where receipts go:** click **Save Here** on any project or subfolder to make it the active
  destination. The sidebar always shows where the next receipt will go.
- **Unfiled:** receipts made with no active project are listed under "Other".
- **Totals and warnings:** each project shows its cards, days and verified data, with a warning
  icon if any card failed.

## Drive catalogues

A catalogue is a saved list of every folder and file on a drive, with sizes and dates. You can
browse and search it long after the drive has been unplugged, shipped or wiped.

- **Catalogue a drive:** click the icon in the **CATALOGUE DRIVE** column of the Backup Drives
  panel, or use **Catalogue a Drive** in a project's Drive Catalogues. Scanning only reads folder
  listings, never file contents. It's fast: a drive holding over 100,000 files takes a few
  seconds.
- **Auto-catalogue:** turn on "Catalogue drives after each check" to refresh the ticked drives'
  catalogues in the background, at low priority, after every check.
- **Saved per project:** drives change from project to project, so catalogues are saved in the
  project (not the roll subfolder). Each project has a **Drive Catalogues** entry in the sidebar.
- **Browse offline:** a Finder-style view of any catalogued drive, with sizes and file counts for
  every folder. Switch between **Dropdowns** (open folders in place, like Finder's list view) and
  **Folders** (double-click into each folder). A path bar takes you back up.
- **Search every catalogue:** type a clip, roll or file name to see every drive that holds it and
  where it is. Double-click a result to jump to it.
- **Export CSV:** a spreadsheet of every folder and file, with sizes and dates, for production or
  the post house.
- **Show in Finder:** works when the drive is plugged in. A green dot marks catalogued drives that
  are plugged in right now.

Catalogues are stored as `<project>/Drive Catalogues/<DRIVE>.drivecatalog`: a short header (drive,
date, totals) followed by a compressed list of entries. A large drive's catalogue is usually a few
MB.

## Silverstack automation

Card Receipt can check each card automatically as soon as Silverstack Lab finishes offloading it.

1. In **Settings › Silverstack**, turn on *Check the card automatically when a Silverstack offload
   finishes*.
2. In Silverstack, open **Offload Wizard › Post Steps › Add Post Step › Lua Script** and choose
   **CardReceipt-PostStep**. Card Receipt installs it into Silverstack's Scripts folder for you.

When an offload finishes, the script tells Card Receipt which roll folders were written. Card
Receipt reads those rolls' MHL files to work out which card they came from. If that card is still
mounted, it checks it. The script only sends a message; it doesn't change anything.

## Settings

- **Receipts folder:** where this Mac keeps projects and receipts. You can move everything to a new
  folder, or switch and leave it all where it is.
- **Re-hash:** also re-read the card and compare checksums. Slower, and needs `xxhsum`
  (`brew install xxhash`).
- **Check Card shortcut:** click it and press a new combination. It needs at least two modifier keys
  or an F-key. **Reset** goes back to ⌃⌥⌘E.
- **Silverstack:** the automatic check after an offload, as described above.
- **Updates:** install updates automatically, or check now.
- **Screenshots:** check and test the Screen Recording permission that receipts need.

## Updates

Card Receipt updates itself. Each build is published to a shared Dropbox folder and as a GitHub
Release. Running copies check about once a minute and install a new build when no check is running.

An update is only installed if it's signed with the same certificate as the running app, so a
tampered download is refused. An update replaces only the app itself. Receipts, projects,
catalogues and settings are never touched.

## Privacy and safety

- **Read-only on cards and drives.** Checking and cataloguing only read folder listings, file sizes,
  dates and checksum lists, plus file contents when re-hashing. Card Receipt never writes to a card
  or backup drive, and refuses to save a catalogue onto the drive it describes.
- **It never erases anything.** It tells you whether it's safe to erase; ParaShoot or you do the
  erasing.
- **Your receipts stay on your Mac.** Receipts, projects and catalogues are never part of the app or
  this repository. They're plain folders in the receipts folder chosen in Settings (a new install
  uses `~/Documents/Card Receipts`).
- **Each Mac has its own folder.** Each Mac claims its receipts folder, and never shows or changes a
  folder another Mac has claimed, for example one synced through a shared Dropbox.
- **Deleting is always undoable.** Receipts and catalogues go to the Trash, never straight to
  deletion.

## Requirements

- **macOS:** 14 Sonoma or later, on Apple silicon.
- **Python 3:** the `/usr/bin/python3` included with Apple's Command Line Tools. macOS offers to
  install them the first time they're needed.
- **Screen Recording permission:** for the receipt screenshots. macOS asks on first launch.
- **Silverstack Lab:** optional, for offloads with ASC MHL checksum lists and the automatic check.
- **`xxhsum`:** optional, only for re-hashing.

## Command line

The checker works on its own, without the app:

```bash
python3 card_receipt.py                                   # find and check the inserted card(s)
python3 card_receipt.py E001_ROLL                         # check a specific card
python3 card_receipt.py --drive BACKUP_A --drive BACKUP_B # require these drives
python3 card_receipt.py --drive BACKUP_A --drive ~/Backups # a drive and a folder on this Mac
python3 card_receipt.py --folder /Volumes/CARD/DCIM       # check only one folder of the card
python3 card_receipt.py --source ~/Desktop/SOUND --exists-only  # check any folder, presence only
python3 card_receipt.py --rehash                          # also re-hash against the MHL
python3 card_receipt.py --no-screenshot --json            # text receipt only, JSON summary out
python3 card_receipt.py --list-volumes                    # list cards and drives as JSON
```

## Building from source

```bash
./build.sh            # build, sign, and publish the update to Dropbox and GitHub
./build.sh --install  # the same, and also replace ~/Applications/Card Receipt.app
```

`build.sh` compiles the Swift sources with `swiftc` (no Xcode project needed) and bundles
`card_receipt.py` and the Silverstack post-step script. It then signs the app and publishes the
build. Set release notes with `NOTES="…" ./build.sh`. The signing certificate and its password are
kept in `signing/`, which is never committed.

## Project layout

| Path | What it is |
|---|---|
| `card_receipt.py` | The checker: card and drive detection, MHL matching, receipts |
| `App/App.swift` | App entry point, menu bar, menus, About box |
| `App/Views.swift` | Main window: sidebar, projects, receipts, receipt detail, Settings |
| `App/Runner.swift` | Runs checks and shows the results; global hotkey |
| `App/Cards.swift` | Inserted cards, backup drives, card folder picker |
| `App/CustomLocation.swift` | Check Custom Location |
| `App/Library.swift` | Projects, days and receipts on disk; per-Mac receipts folder |
| `App/Catalogs.swift`, `App/CatalogViews.swift` | Drive catalogues: scanning, storage, browse, search, export |
| `App/OffloadTrigger.swift` | Silverstack automation |
| `App/Popup.swift` | Progress notification and result card |
| `App/Shortcut.swift` | Editable Check Card shortcut |
| `App/Updater.swift` | Self-updating from Dropbox and GitHub |
| `App/ReceiptsLocation.swift` | Choosing and moving the receipts folder |
| `App/Trash.swift`, `App/Thumbnails.swift` | Moving files to the Trash; screenshot previews |
| `silverstack/CardReceipt-PostStep.lua` | Silverstack Lab post-step script |
| `tools/make_icon.swift` | Generates the app icon |
| `build.sh` | Build, sign, publish |

## Developer

Developed by Joe Jamieson. © 2026 Joe Jamieson.
