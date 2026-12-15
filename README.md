# Card Receipt

A Mac menu-bar app for DITs. Before a camera card is erased, it checks every file on the card
against the Silverstack (ASC MHL) backups on the drives you pick, by name, exact size and checksum
list, then saves a PASS/FAIL receipt with a screenshot into project/day folders.

- `card_receipt.py`: the checker (also works on its own from the command line).
- `App/`: the SwiftUI app.
- `build.sh`: builds, signs with the local private certificate, and publishes the update to
  Dropbox and (if `github-repo.txt` is set and the GitHub CLI is logged in) a GitHub Release.

Updates are only installed if they're signed with the owner's private certificate, which is
never stored in this repository.

## Your receipts stay on your Mac

Receipts and projects are never part of the app or this repository. They're plain folders in the
receipts folder chosen in Settings (a new install uses `~/Documents/Card Receipts`). Each Mac
claims its folder, and never shows or changes a folder another Mac has claimed (for example one
synced through a shared Dropbox). An update
replaces only `Card Receipt.app`, so every Mac keeps its own receipts, projects and settings.

## Developer

Developed by Joe Jamieson. © 2026 Joe Jamieson.
