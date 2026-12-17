#!/usr/bin/python3
"""
Card Erase Receipt
==================
Run this (one keyboard shortcut) while ParaShoot's "You are good to go" box is up.

It will:
  1. Screenshot the screen straight away (the visual record you already keep).
  2. Find the camera card(s) mounted (exFAT / FAT / UDF volumes).
  3. On every other mounted drive, find the roll folder Silverstack copied that
     card to, using the ASC MHL checksum record in its `ascmhl` folder.
  4. Check every file on the card, by name and exact byte size, against:
       - the copy on each drive, and
       - the checksum list (MHL) Silverstack wrote for that copy.
  5. Save the screenshot + a text receipt, named PASS or FAIL.
  6. Pop a notification (PASS) or a warning alert you must dismiss (FAIL).

Optional: --rehash re-reads every file on the card and compares its xxHash64
against Silverstack's MHL. Needs `xxhsum` (brew install xxhash). Slower: it
reads the whole card again.

Usage:
  card_receipt.py                 # auto-detect card(s)
  card_receipt.py C003CDVX        # a specific card volume
  card_receipt.py --rehash        # also re-hash the card against the MHL
  card_receipt.py --no-screenshot # text receipt only
  card_receipt.py --folder /Volumes/DJI/E001_ROLL   # check only that folder of the card
  card_receipt.py --source /path/to/folder --drive NAME  # check any folder (not a card)
"""

import datetime
import json
import fnmatch
import os
import plistlib
import re
import shutil
import subprocess
import sys
import unicodedata
import xml.etree.ElementTree as ET

# ---------------------------------------------------------------- settings ---
# Command-line default only (the app always passes --out-dir): a private folder in Documents.
RECEIPTS_DIR = os.path.expanduser("~/Documents/Card Receipts")
CARD_FILESYSTEMS = ("exfat", "msdos", "fat32", "fat16", "fat", "udf")  # camera/sound cards; UDF e.g. cinema camera media
SKIP_VOLUMES = {"Macintosh HD", "Macintosh HD - Data", "Recovery", "Preboot"}
SEARCH_DEPTH = 12          # how deep to look for ascmhl folders on each drive
# Files on the card that are never compared (system junk). The MHL's own
# ignore list is added on top of this.
DEFAULT_IGNORE = [".*", "ascmhl", "*.app", "System Volume Information",
                  "$RECYCLE.BIN", "Thumbs.db", "desktop.ini", "*.textClipping"]
# -----------------------------------------------------------------------------

NS = {"m": "urn:ASC:MHL:v2.0"}


def nfc(s):
    return unicodedata.normalize("NFC", s)


def human(n):
    for unit in ("bytes", "KB", "MB", "GB", "TB"):
        if n < 1000 or unit == "TB":
            return f"{n:,.0f} {unit}" if unit == "bytes" else f"{n:,.1f} {unit}"
        n /= 1000.0


def disk_info(path):
    try:
        out = subprocess.run(["diskutil", "info", "-plist", path],
                             capture_output=True, timeout=20).stdout
        return plistlib.loads(out) if out else {}
    except Exception:
        return {}


def mounted_volumes():
    vols = []
    for name in sorted(os.listdir("/Volumes")):
        p = os.path.join("/Volumes", name)
        if name in SKIP_VOLUMES or name.startswith(".") or not os.path.ismount(p):
            continue
        vols.append(name)
    return vols


def is_folder_dest(d):
    """A backup destination given as a folder path (e.g. ~/Backups) rather than a drive name."""
    return d.startswith("/") or d.startswith("~")


def drive_path(d):
    """Where a backup destination is: a drive name means /Volumes/<name>; a folder is its own path."""
    return os.path.abspath(os.path.expanduser(d)) if is_folder_dest(d) else os.path.join("/Volumes", d)


def tidy_dest(d):
    """A folder destination as shown on receipts: under the home folder it is written ~/…"""
    if not is_folder_dest(d):
        return d
    p, home = drive_path(d).rstrip("/") or "/", os.path.expanduser("~")
    return "~" + p[len(home):] if p == home or p.startswith(home + "/") else p


def not_there(d):
    return f"{d}: folder not found." if is_folder_dest(d) else f"{d}: drive is not mounted."


def split_dests(req, vols, exclude=None):
    """Picked destinations → (present, missing). Drives must be mounted; folders must exist.
    exclude: a folder being checked, so a destination that is it, inside it or around it is skipped."""
    present, missing = [], []
    ex = os.path.realpath(exclude) if exclude else None
    for d in req:
        if is_folder_dest(d):
            p = drive_path(d)
            if not os.path.isdir(p):
                missing.append(d)
                continue
            rp = os.path.realpath(p)
            if ex and (rp == ex or rp.startswith(ex + "/") or ex.startswith(rp + "/")):
                continue
            present.append(d)
        elif d in vols:
            present.append(d)
        else:
            missing.append(d)
    return present, missing


def is_card(name):
    info = disk_info(os.path.join("/Volumes", name))
    fs = (info.get("FilesystemType") or info.get("FilesystemName") or "").lower()
    return any(fs.startswith(f) for f in CARD_FILESYSTEMS), info


def ignored(name, patterns):
    return any(fnmatch.fnmatch(name, p) for p in patterns)


def walk_files(root, patterns):
    """{relative path (NFC): size} for every real file under root."""
    files = {}
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [d for d in dirnames if not ignored(d, patterns)]
        for f in filenames:
            if ignored(f, patterns):
                continue
            full = os.path.join(dirpath, f)
            try:
                st = os.lstat(full)
            except OSError:
                continue
            rel = nfc(os.path.relpath(full, root))
            files[rel] = st.st_size
    return files


def find_ascmhl_dirs(vol_root):
    found = []
    base_depth = vol_root.rstrip("/").count("/")
    for dirpath, dirnames, _ in os.walk(vol_root):
        if dirpath.count("/") - base_depth >= SEARCH_DEPTH:
            dirnames[:] = []
            continue
        keep = []
        for d in dirnames:
            if d.startswith("."):
                continue
            if d == "ascmhl":
                found.append(os.path.join(dirpath, d))
            else:
                keep.append(d)
        dirnames[:] = keep
    return found


class CIDict(dict):
    """A dict of file paths that ignores upper/lower case (and Unicode normalisation) on lookup,
    like macOS drives and exFAT cards do. A card folder called PRIVATE is the same folder as the
    "private" Silverstack wrote in its copy and checksum list. Keys keep their original spelling."""
    def __init__(self, *a, **k):
        super().__init__()
        self._fold = {}
        self.update(*a, **k)

    @staticmethod
    def _f(k):
        return nfc(k).casefold() if isinstance(k, str) else k

    def _real(self, k):
        return self._fold.get(self._f(k))

    def __setitem__(self, k, v):
        f = self._f(k)
        old = self._fold.get(f)
        if old is not None and old != k:
            super().__delitem__(old)
        self._fold[f] = k
        super().__setitem__(k, v)

    def __getitem__(self, k):
        r = self._real(k)
        if r is None:
            raise KeyError(k)
        return super().__getitem__(r)

    def __contains__(self, k):
        return self._real(k) is not None

    def get(self, k, default=None):
        r = self._real(k)
        return default if r is None else super().__getitem__(r)

    def update(self, *a, **k):
        for key, v in dict(*a, **k).items():
            self[key] = v


def read_mhl(path):
    """Parse one ASC MHL v2 file."""
    root = ET.parse(path).getroot()
    created = root.findtext("m:creatorinfo/m:creationdate", "", NS)
    tool = root.find("m:creatorinfo/m:tool", NS)
    comment = root.findtext("m:creatorinfo/m:comment", "", NS)
    ignore = [p.text for p in root.findall("m:processinfo/m:ignore/m:pattern", NS) if p.text]
    hashes = CIDict()
    for h in root.findall("m:hashes/m:hash", NS):
        p = h.find("m:path", NS)
        if p is None or p.text is None:
            continue
        # Silverstack leaves "size" off empty (0-byte) files, so treat it as unknown.
        entry = {"size": int(p.get("size")) if p.get("size") not in (None, "") else None}
        for child in h:
            tag = child.tag.split("}")[-1]
            if tag != "path" and child.text:
                entry.setdefault("hash", (tag, child.text.strip().lower(), child.get("action", "")))
        hashes[nfc(p.text)] = entry
    return {
        "file": path, "created": created, "comment": comment, "ignore": ignore,
        "tool": f"{tool.text} {tool.get('version', '')}".strip() if tool is not None else "",
        "hashes": hashes,
    }


def under(rel, prefix):
    """rel with prefix stripped, or None if rel isn't inside prefix ("" = card root)."""
    if not prefix:
        return rel
    return rel[len(prefix) + 1:] if rel.startswith(prefix + "/") else None


def best_prefix(card_files, hashes):
    """Silverstack can copy a whole card or just one folder of it (e.g. /Volumes/DJI/E001_ROLL/,
    whose clips then sit at the roll's root). Find the card folder the roll mirrors."""
    prefixes = {""}
    for rel in card_files:
        parts = rel.split("/")[:-1]
        for i in range(1, len(parts) + 1):
            prefixes.add("/".join(parts[:i]))
    best = ("", 0)
    for p in sorted(prefixes, key=len):
        n = sum(1 for r in card_files if (m := under(r, p)) is not None and m in hashes)
        if n > best[1]:
            best = (p, n)
    return best


def find_backups_on_drive(vol, card, card_files=None, source_root=None):
    """Roll folders on this drive whose MHL says they are copies of /Volumes/<card>/.
    A card can hold several rolls that were offloaded separately, so every roll that
    covers some of the card's files is returned, biggest overlap first. Cards with generic
    names (DJI, Untitled) get reused, so rolls that match none of the card's files are dropped.
    source_root: a custom folder rather than a card. Every roll on the drive is a candidate
    (whatever its MHL says it was copied from); only rolls holding the folder's files, by name
    and size, count, and the folder itself (or a roll around it) is never its own backup."""
    needle = None if source_root else f"/Volumes/{card}/"
    src_real = os.path.realpath(source_root) if source_root else None
    cands = []
    for adir in find_ascmhl_dirs(drive_path(vol)):
        if src_real:
            roll_real = os.path.realpath(os.path.dirname(adir))
            if (roll_real == src_real or src_real.startswith(roll_real + "/")
                    or roll_real.startswith(src_real + "/")):
                continue   # the folder being checked, not a copy of it
        try:
            mhls = sorted(f for f in os.listdir(adir) if f.endswith(".mhl"))
        except OSError:
            continue
        gens = []
        for f in mhls:
            fp = os.path.join(adir, f)
            try:
                with open(fp, "r", encoding="utf-8", errors="ignore") as fh:
                    head = fh.read(4096)
                if needle and needle not in head:
                    continue
                gens.append(read_mhl(fp))
            except Exception:
                continue
        if not gens:
            continue
        merged, ignore = CIDict(), set()
        for g in sorted(gens, key=lambda g: g["created"]):
            merged.update(g["hashes"])
            ignore.update(g["ignore"])
        rprefix = ""
        if source_root:
            prefix, rprefix, overlap = best_folder_match(card_files or {}, merged)
        else:
            prefix, overlap = best_prefix(card_files, merged) if card_files else ("", 0)
        cands.append({"roll": os.path.dirname(adir), "created": max(g["created"] for g in gens),
                      "overlap": overlap, "prefix": prefix, "rprefix": rprefix,
                      "mhls": gens, "hashes": merged, "ignore": sorted(ignore)})
    if not cands:
        return []
    if not card_files:
        return [] if source_root else [max(cands, key=lambda c: c["created"])]
    if not any(c["overlap"] for c in cands):
        return []   # rolls from another card with the same name (DJI, Untitled…), not this one
    chosen, covered = [], set()
    for c in sorted(cands, key=lambda c: (c["overlap"], c["created"]), reverse=True):
        if not c["overlap"]:
            continue
        cov = {r for r in card_files if (m := key_in_roll(r, c)) is not None and m in c["hashes"]}
        if cov - covered:
            chosen.append(c)
            covered |= cov
    return chosen


def key_in_roll(rel, b):
    """Where source file rel sits in roll b (roll-relative path), or None if outside b's folder."""
    m = under(rel, b["prefix"])
    if m is None:
        return None
    return f"{b['rprefix']}/{m}" if b.get("rprefix") else m


def best_folder_match(src_files, hashes):
    """For a custom folder (not a card): the copy can be the folder itself, a folder inside it,
    or the folder can be a sub-folder of what was offloaded. Count a file only if the MHL lists
    it with the same size. Returns (source prefix, roll prefix, files matched)."""
    def score(p, rp):
        n = 0
        for rel, size in src_files.items():
            m = under(rel, p)
            if m is None:
                continue
            e = hashes.get(f"{rp}/{m}" if rp else m)
            if e is not None and (e["size"] is None or e["size"] == size):
                n += 1
        return n
    sprefixes, rprefixes = {""}, {""}
    for rel in src_files:
        parts = rel.split("/")[:-1]
        for i in range(1, len(parts) + 1):
            sprefixes.add("/".join(parts[:i]))
    for key in hashes:
        parts = key.split("/")[:-1]
        for i in range(1, len(parts) + 1):
            rprefixes.add("/".join(parts[:i]))
    best = ("", "", 0)
    for p in sorted(sprefixes, key=len):
        n = score(p, "")
        if n > best[2]:
            best = (p, "", n)
    for rp in sorted(rprefixes, key=len):
        if rp:
            n = score("", rp)
            if n > best[2]:
                best = ("", rp, n)
    return best


def roll_for(rel, rolls):
    """Which of this drive's rolls should hold card file rel: the one whose MHL lists it,
    else the one whose folder it sits in (longest match). None if no roll covers it."""
    for b in rolls:
        m = key_in_roll(rel, b)
        if m is not None and m in b["hashes"]:
            return b, m
    inside = [b for b in rolls if under(rel, b["prefix"]) is not None]
    if inside:
        b = max(inside, key=lambda b: len(b["prefix"]))
        return b, key_in_roll(rel, b)
    return None, None


def in_folders(rel, folders):
    return not folders or any(rel == f or rel.startswith(f + "/") for f in folders)


def xxh64_of(path):
    exe = shutil.which("xxhsum") or "/opt/homebrew/bin/xxhsum"
    out = subprocess.run([exe, "-H1", path], capture_output=True, text=True)
    m = re.match(r"([0-9a-fA-F]{16})", out.stdout.strip())
    return m.group(1).lower() if m else None


def notify(title, text, alert=False):
    t = title.replace('"', "'")
    x = text.replace('"', "'")
    if alert:
        script = f'display alert "{t}" message "{x}" as critical buttons {{"OK"}} default button 1'
    else:
        script = f'display notification "{x}" with title "{t}" sound name "Glass"'
    subprocess.run(["osascript", "-e", script], capture_output=True)


ALL_CARDS = "All cards"


def pick_card(cards):
    """Ask which card is being erased. Returns a card name, ALL_CARDS, or None if cancelled."""
    def q(s):
        return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'
    items = ", ".join(q(c) for c in cards + [ALL_CARDS])
    script = (f'activate\nchoose from list {{{items}}} with title "Card Receipt" '
              f'with prompt "{len(cards)} cards are in. Which card are you about to erase?" '
              f'default items {{{q(cards[0])}}} OK button name "Check" cancel button name "Cancel"')
    out = subprocess.run(["osascript", "-e", script], capture_output=True, text=True).stdout.strip()
    return None if not out or out == "false" else out


def screenshot(base):
    paths = [f"{base}.png", f"{base}_display2.png", f"{base}_display3.png"]
    subprocess.run(["screencapture", "-x"] + paths, capture_output=True)
    return [p for p in paths if os.path.exists(p) and os.path.getsize(p) > 0]


def failed_files(drive_results, exists_only=False):
    """{file: [reason, ...]} for every file that failed on some drive."""
    def rel(x):
        return x.rsplit(" (", 1)[0] if x.endswith(")") and " (" in x else x
    bad = {}
    for dr in drive_results:
        unlisted = set(dr["not_in_mhl"])
        for m in dr["missing"]:
            why = dr.get("status") or ("no Silverstack copy found (not in any checksum list)"
                                       if m in unlisted else "missing")
            bad.setdefault(m, []).append(f"{dr['drive']}: {why}")
        if not exists_only:
            for w in dr["wrong_size"]:
                bad.setdefault(rel(w), []).append(f"{dr['drive']}: different size")
        miss = set(dr["missing"])
        for m in dr["not_in_mhl"]:
            if m not in miss:
                bad.setdefault(m, []).append(f"{dr['drive']}: not in checksum list")
        for w in dr["mhl_size"]:
            bad.setdefault(rel(w), []).append(f"{dr['drive']}: checksum list size differs")
    return bad


def file_sections(files, drive_results, exists_only=False, what="ON CARD"):
    """FAILED and VERIFIED file lists for the text receipt (one FILES list when all passed)."""
    bad = failed_files(drive_results, exists_only)
    loose = {}
    for dr in drive_results:
        for r in dr.get("exists_only") or []:
            if r not in bad:
                loose.setdefault(r, []).append(dr["drive"])
    if not drive_results:   # nothing to check against: never show files as verified
        return [f"FILES {what}  (NOT verified: no backup checked)"] + [f"  ·  {files[r]:>18,}  {r}" for r in sorted(files)] + [""]
    if not bad and not loose:
        return [f"FILES {what}  (all verified)"] + [f"  ✅ {files[r]:>18,}  {r}" for r in sorted(files)] + [""]
    out = []
    if bad:
        out += [f"❌ FAILED  ({sum(1 for r in files if r in bad)} files)"]
        for r in sorted(files):
            if r in bad:
                out.append(f"  ❌ {files[r]:>18,}  {r}")
                out += [f"        {why}" for why in bad[r]]
        out.append("")
    if loose:
        out += [f"⚠️ FOUND, NO CHECKSUM  ({len(loose)} files: exist on the drive by name and size, "
                f"but no Silverstack checksum list covers them)"]
        for r in sorted(loose):
            out.append(f"  ⚠️ {files[r]:>18,}  {r}   ({', '.join(loose[r])})")
        out.append("")
    good = [r for r in sorted(files) if r not in bad and r not in loose]
    if good:
        out += [f"✅ VERIFIED  ({len(good)} files, {human(sum(files[r] for r in good))})"]
        out += [f"  ✅ {files[r]:>18,}  {r}" for r in good]
    return out + [""]


def empty_drive(d, status, card_files):
    return {"drive": d, "ok": False, "status": status, "folder": "", "folders": [], "card_folders": [],
            "matched": 0, "bytes": 0, "mhl_ok": 0, "mhl_files": [], "copied_by": "", "copied_at": "",
            "missing": card_files, "wrong_size": [], "not_in_mhl": [], "mhl_size": []}


def check_card(card, info, drives, rehash, card_root=None, folders=None, required=False, unmounted=(),
               source=False):
    """folders: card-relative folders to check (None/empty = the whole card).
    required: every drive in `drives` must hold a backup of the card (drives picked in the app);
    unmounted: picked drives that aren't plugged in (each one is a problem).
    source: card_root is a custom folder, not a card (see find_backups_on_drive)."""
    card_root = card_root or os.path.join("/Volumes", card)
    folders = [f.strip("/") for f in (folders or []) if f.strip("/")]
    lines, problems = [], []
    drive_results = []
    backups = {}
    exists_drives = []   # folder checks: drives with no checksum list where every file was found

    def card_walk(patterns):
        every = walk_files(card_root, patterns)
        return every, {r: s for r, s in every.items() if in_folders(r, folders)}

    _, card_files = card_walk(DEFAULT_IGNORE)
    for d in drives:
        rolls = find_backups_on_drive(d, card, card_files, source_root=card_root if source else None)
        if rolls:
            backups[d] = rolls

    ignore = list(DEFAULT_IGNORE)
    for rolls in backups.values():
        for b in rolls:
            ignore += b["ignore"]
    every_file, card_files = card_walk(ignore)
    card_bytes = sum(card_files.values())

    # What was left out when only some folders were picked (by top-level item).
    skipped = {}
    for rel, size in every_file.items():
        if rel not in card_files:
            top = rel.split("/")[0] if "/" in rel else rel
            n, b = skipped.get(top, (0, 0))
            skipped[top] = (n + 1, b + size)

    if source:
        lines.append(f"FOLDER: {card}")
        lines.append(f"  Location:   {card_root}")
        lines.append(f"  On:         {info.get('VolumeName') or 'this Mac'} ({info.get('DeviceIdentifier', '?')}, "
                     f"{info.get('FilesystemName', '?')})")
    else:
        lines.append(f"CARD: {card}")
        lines.append(f"  Device:     {info.get('DeviceIdentifier', '?')}   Format: {info.get('FilesystemName', '?')}")
        lines.append(f"  Card ID:    {info.get('VolumeUUID', '?')}")
    if folders:
        lines.append(f"  Checked:    ONLY {', '.join(folders)}")
        for top, (n, b) in sorted(skipped.items()):
            lines.append(f"  NOT checked: {top}  ({n} files, {human(b)})")
    lines.append(f"  Files:      {len(card_files)}")
    lines.append(f"  Total:      {card_bytes:,} bytes ({human(card_bytes)})")
    lines.append("")

    if not card_files:
        problems.append("No files found in the chosen folders." if folders
                        else "No files found in the folder." if source else "No files found on the card.")
    if not backups and not required:
        problems.append(f"No Silverstack (ASC MHL) backup of {card} found on any mounted drive.")
    if required:
        for d in unmounted:
            problems.append(not_there(d))
            drive_results.append(empty_drive(d, "Not found" if is_folder_dest(d) else "Not mounted", list(card_files)))
        for d in drives:
            if d not in backups:
                what = "folder" if source else "card"
                if source and card_files:
                    where, used = find_on_drive(drive_path(d), card_root, card_files)
                    found = sorted(r for r, (_, size) in where.items() if size == card_files[r])
                    if found:
                        miss = sorted(r for r in card_files if r not in set(found))
                        r_ = empty_drive(d, None, miss)
                        r_.update({"ok": not miss, "folder": used[0] if used else "", "folders": used[:20],
                                   "matched": len(found), "bytes": sum(card_files[r] for r in found),
                                   "exists_only": found, "not_in_mhl": [], "missing": miss})
                        drive_results.append(r_)
                        for m in miss:
                            problems.append(f"{d}: MISSING on drive: {m}")
                        lines.append(f"{'⚠️' if not miss else '❌'} {d}  (no Silverstack checksum list; exists check)")
                        lines.append(f"  Files:      {len(found)}/{len(card_files)} found by name and size")
                        lines.append("")
                        if not miss:
                            exists_drives.append(d)
                        continue
                problems.append(f"{d}: no Silverstack backup of {card} on this drive.")
                drive_results.append(empty_drive(d, f"No backup of this {what} found", list(card_files)))

    rehash_ok = None
    if rehash and backups:
        if not (shutil.which("xxhsum") or os.path.exists("/opt/homebrew/bin/xxhsum")):
            problems.append("--rehash asked for but xxhsum is not installed (brew install xxhash).")
        else:
            rehash_ok = {}
            ref = next(iter(backups.values()))
            for rel in sorted(card_files):
                b, m = roll_for(rel, ref)
                e = b["hashes"].get(m) if b else None
                if not e or "hash" not in e or e["hash"][0] != "xxh64":
                    rehash_ok[rel] = "no xxh64 in MHL"
                    continue
                got = xxh64_of(os.path.join(card_root, rel))
                rehash_ok[rel] = "OK" if got == e["hash"][1] else f"MISMATCH ({got})"
                if rehash_ok[rel] != "OK":
                    problems.append(f"Re-hash: {rel} does not match the MHL checksum.")

    for d, rolls in backups.items():
        dest = {b["roll"]: CIDict(walk_files(b["roll"], ignore)) for b in rolls}
        missing, wrong_size, not_in_mhl, mhl_size = [], [], [], []
        dest_bytes = 0
        for rel, size in card_files.items():
            b, m = roll_for(rel, rolls)
            if b is None:
                missing.append(rel)
                not_in_mhl.append(rel)
                continue
            got = dest[b["roll"]].get(m)
            if got is None:
                missing.append(rel)
            elif got != size:
                wrong_size.append(f"{rel} (card {size:,} vs drive {got:,})")
            dest_bytes += got or 0
            e = b["hashes"].get(m)
            if e is None:
                not_in_mhl.append(rel)
            elif e["size"] is not None and e["size"] != size:
                mhl_size.append(f"{rel} (card {size:,} vs MHL {e['size']:,})")
        mhl_ok = len(card_files) - len(not_in_mhl) - len(mhl_size)
        exists_only, exists_folders = [], []
        if source and (not_in_mhl or missing):
            # No usable checksum for these (none at all, or the checksum list puts the file somewhere
            # it no longer is): retry with an exists-only search, shown in orange.
            bad_size = {x.rsplit(" (", 1)[0] for x in mhl_size + wrong_size}
            retry = {r: card_files[r] for r in set(not_in_mhl) | set(missing) if r not in bad_size}
            where, exists_folders = find_on_drive(drive_path(d), card_root, retry)
            for rel, (p, size) in where.items():
                if size == card_files[rel]:
                    exists_only.append(rel)
                    if rel in missing:
                        dest_bytes += size
            fb = set(exists_only)
            missing = [r for r in missing if r not in fb]
            not_in_mhl = [r for r in not_in_mhl if r not in fb]
        matched = len(card_files) - len(missing) - len(wrong_size)
        ok = not (missing or wrong_size or not_in_mhl or mhl_size)
        newest = max(rolls, key=lambda b: b["created"])
        mhl_files = [os.path.basename(m["file"]) for b in rolls for m in b["mhls"]]
        drive_results.append({
            "drive": d, "ok": ok, "folder": rolls[0]["roll"],
            "folders": [b["roll"] for b in rolls],
            "card_folders": [b["prefix"] or ("(whole folder)" if source else "(whole card)") for b in rolls],
            "matched": matched, "bytes": dest_bytes,
            "mhl_ok": mhl_ok, "exists_only": sorted(exists_only),
            "mhl_files": mhl_files,
            "copied_by": newest["mhls"][-1]["tool"], "copied_at": newest["created"],
            "missing": missing, "wrong_size": wrong_size,
            "not_in_mhl": not_in_mhl, "mhl_size": mhl_size})
        lines.append(f"{'✅' if ok else '❌'} {d}")
        for b in rolls:
            src = f"   ({'folder' if source else 'card folder'} {b['prefix']})" if b["prefix"] else ""
            if b.get("rprefix"):
                src += f"   (inside the roll at {b['rprefix']})"
            lines.append(f"  Folder:     {b['roll']}{src}")
        lines.append(f"  Files:      {matched}/{len(card_files)} match by name + exact size")
        lines.append(f"  Bytes:      {dest_bytes:,}")
        lines.append(f"  MHL:        {mhl_ok}/{len(card_files)} files checksummed, "
                     f"{', '.join(mhl_files)}")
        if exists_only:
            lines.append(f"  Exists only: {len(exists_only)} file(s) had no checksum but were found on the drive "
                         f"by name and size")
            for f in exists_folders[:20]:
                lines.append(f"     found in: {f}")
        lines.append(f"  Copied by:  {newest['mhls'][-1]['tool']} at {newest['created']}")
        for label, items in (("MISSING on drive", missing), ("SIZE DIFFERENT", wrong_size),
                             ("NOT in MHL", not_in_mhl), ("MHL size differs", mhl_size)):
            for i in items:
                lines.append(f"     {label}: {i}")
                problems.append(f"{d}: {label}: {i}")
        lines.append("")

    lines += file_sections(card_files, drive_results, what="IN FOLDER" if source else "ON CARD")
    if rehash_ok:
        lines.append("RE-HASH")
        for rel in sorted(card_files):
            lines.append(f"  {rehash_ok[rel]:<10} {rel}")
        lines.append("")
    extra = {"drives": drive_results, "rehash": rehash_ok, "folders": folders,
             "skipped": [{"path": t, "files": n, "bytes": b} for t, (n, b) in sorted(skipped.items())],
             "card_files": [{"path": r, "size": card_files[r]} for r in sorted(card_files)]}
    return lines, problems, len(card_files), card_bytes, list(backups) + exists_drives, extra


def opt(name, default=None):
    """Value of --name VALUE on the command line."""
    if name in sys.argv:
        i = sys.argv.index(name)
        if i + 1 < len(sys.argv):
            return sys.argv[i + 1]
    return default


def opts(name):
    vals, a = [], sys.argv
    for i, x in enumerate(a):
        if x == name and i + 1 < len(a):
            vals.append(a[i + 1])
    return vals


def list_cards():
    out = []
    for v in mounted_volumes():
        card, info = is_card(v)
        if card:
            out.append({"name": v, "device": info.get("DeviceIdentifier", ""),
                        "format": info.get("FilesystemName", ""),
                        "size": info.get("TotalSize") or info.get("Size") or 0})
    return out


def list_volumes():
    cards, drives = [], []
    for v in mounted_volumes():
        card, info = is_card(v)
        item = {"name": v, "device": info.get("DeviceIdentifier", ""),
                "format": info.get("FilesystemName", ""),
                "size": info.get("TotalSize") or info.get("Size") or 0,
                "free": info.get("APFSContainerFree") or info.get("FreeSpace") or 0}
        (cards if card else drives).append(item)
    return {"cards": cards, "drives": drives}


def main():
    # Options used by the Card Receipt app (all optional for the command line):
    #   --list-cards           print the inserted cards as JSON and stop
    #   --card NAME            check this card only (repeatable; no picker)
    #   --out-dir DIR          save receipts in DIR (the app's project/day folder)
    #   --screenshot PATH      use an existing screenshot instead of taking one (repeatable)
    #   --project NAME         project name, written into the receipt
    #   --json                 print the result as JSON on the last line
    #   --quiet                no notifications or pickers (the app shows its own)
    #   --folder PATH          check only this folder of a card, e.g. /Volumes/DJI/E001_ROLL
    #                          (repeatable; also picks that card, so --card isn't needed)
    #   --drive NAME|PATH      a backup drive, or a folder (e.g. ~/Backups), that MUST hold the card (repeatable). Only these
    #                          drives are checked; a picked drive missing or without the backup fails.
    #   --list-volumes         print {"cards": [...], "drives": [...]} as JSON and stop
    #   --source PATH          check any folder instead of a card (repeatable). It passes if every
    #                          file in it is on the --drive drives (name, size and MHL checksum).
    #                          The drive the folder itself is on is left out.
    #   --exists-only          with --source: only check the files exist on each drive (same
    #                          place in a folder of the same name, else same name + size anywhere)
    valued = {"--card", "--out-dir", "--screenshot", "--project", "--folder", "--drive", "--source"}
    flags = {"--list-cards", "--list-volumes", "--json", "--quiet", "--rehash", "--exists-only", "--no-screenshot"}
    if "--help" in sys.argv or "-h" in sys.argv:
        print(main.__doc__ or __doc__ or "")
        return 0
    unknown = [a for a in sys.argv[1:] if a.startswith("-") and a not in valued | flags]
    if unknown:
        print(f"Unknown option: {' '.join(unknown)}  (use --help)", file=sys.stderr)
        return 2
    args, skip = [], False
    for a in sys.argv[1:]:
        if skip:
            skip = False
            continue
        if a in valued:
            skip = True
            continue
        if not a.startswith("--"):
            args.append(a)
    args += opts("--card")
    folders = {}
    for f in opts("--folder"):
        f = f[len("/Volumes/"):] if f.startswith("/Volumes/") else f.lstrip("/")
        c, _, rel = f.partition("/")
        if c:
            folders.setdefault(c, [])
            if rel.strip("/"):
                folders[c].append(rel.strip("/"))
            if c not in args:
                args.append(c)
    rehash = "--rehash" in sys.argv
    quiet = "--quiet" in sys.argv
    as_json = "--json" in sys.argv
    project = opt("--project", "")

    if "--list-cards" in sys.argv:
        print(json.dumps(list_cards()))
        return 0
    if "--list-volumes" in sys.argv:
        print(json.dumps(list_volumes()))
        return 0
    req = [tidy_dest(d) for d in opts("--drive")]   # drive names, or folder paths (~/…)

    now = datetime.datetime.now()
    day_dir = opt("--out-dir") or os.path.join(RECEIPTS_DIR, now.strftime("%Y-%m-%d"))
    os.makedirs(day_dir, exist_ok=True)
    stamp = now.strftime("%Y-%m-%d_%H%M%S")

    # Screenshot first, so ParaShoot's box is captured exactly as it is now.
    given_shots = [s for s in opts("--screenshot") if os.path.exists(s)]
    tmp_base = os.path.join(day_dir, f".{stamp}_pending")
    if given_shots:
        shots = given_shots
    elif "--no-screenshot" not in sys.argv:
        shots = screenshot(tmp_base)
    else:
        shots = []

    def cleanup():
        if not given_shots:
            for s in shots:
                if os.path.exists(s):
                    os.remove(s)

    vols = mounted_volumes()
    sources = [os.path.abspath(os.path.expanduser(x)).rstrip("/") or "/" for x in opts("--source")]
    if sources:
        return check_sources(sources, req, vols, rehash, quiet, as_json, project, day_dir, stamp, now,
                             shots, cleanup, exists_only="--exists-only" in sys.argv)
    cards, drives, infos = [], [], {}
    for v in vols:
        card, info = is_card(v)
        infos[v] = info
        if args and v in args:
            cards.append(v)
        elif req:
            if v in req:
                pass   # added below, in the order picked
            elif card and not args:
                cards.append(v)
        elif args:
            if not card:
                drives.append(v)
        else:
            (cards if card else drives).append(v)
    if req:
        drives, unmounted = split_dests(req, vols)
    else:
        unmounted = []

    results = []
    if not cards:
        cleanup()
        msg = "No camera card found (no exFAT, FAT or UDF volume mounted)."
        if not quiet:
            notify("Card Receipt", msg, alert=True)
        print("No card found. Mounted:", ", ".join(vols))
        if as_json:
            print(json.dumps({"error": msg, "results": []}))
        return 2

    # More than one card in: ask which one is being erased (screenshot is
    # already taken, so the picker doesn't cover ParaShoot's box).
    if len(cards) > 1 and not args and not quiet:
        picked = pick_card(cards)
        if not picked:
            cleanup()
            print("Cancelled.")
            return 3
        if picked != ALL_CARDS:
            cards = [picked]

    all_ok = True
    for card in cards:
        lines, problems, n, total, found_on, extra = check_card(card, infos[card], drives, rehash,
                                                                folders=folders.get(card),
                                                                required=bool(req), unmounted=unmounted)
        ok = not problems
        all_ok &= ok
        verdict = "PASS" if ok else "FAIL"
        header = [
            f"CARD ERASE RECEIPT  —  {verdict}",
            f"{now.strftime('%A %d %B %Y, %H:%M:%S')}   on {os.uname().nodename}",
        ]
        if project:
            header.append(f"Project: {project}")
        header += [f"Drives checked: {', '.join(drives) or 'none'}"
                   + ("   (picked in Card Receipt; all required)" if req else ""), ""]
        if problems:
            header += ["PROBLEMS:"] + [f"  - {p}" for p in problems] + [""]
        elif extra["folders"]:
            header += [f"OK: every file in {', '.join(extra['folders'])} on {card} is on {len(found_on)} drive(s) "
                       f"with matching size and an MHL checksum.",
                       "PARTIAL CHECK: only the folder(s) above were checked. Not checked: "
                       + (", ".join(f"{s['path']} ({s['files']} files)" for s in extra["skipped"]) or "nothing else on the card")
                       + ".", ""]
        else:
            header += [f"OK TO ERASE: every file on {card} is on {len(found_on)} drive(s) "
                       f"with matching size and an MHL checksum.", ""]
        if rehash:
            header += ["Re-hash of card against MHL: done (see per-file column).", ""]

        base = os.path.join(day_dir, f"{stamp}_{card}_{verdict}")
        with open(base + ".txt", "w", encoding="utf-8") as fh:
            fh.write("\n".join(header + lines))
        shot_files = []
        for i, s in enumerate(shots):
            dst = base + (".png" if i == 0 else f"_display{i + 1}.png")
            shutil.copy2(s, dst)
            shot_files.append(os.path.basename(dst))
        info = infos[card]
        record = {
            "version": 1, "card": card, "verdict": verdict, "ok": ok,
            "date": now.isoformat(timespec="seconds"), "project": project,
            "host": os.uname().nodename, "files": n, "bytes": total,
            "device": info.get("DeviceIdentifier", ""), "format": info.get("FilesystemName", ""),
            "card_uuid": info.get("VolumeUUID", ""), "drives_checked": drives + unmounted,
            "drives_required": bool(req),
            "found_on": found_on, "problems": problems, "rehash": rehash,
            "screenshots": shot_files, "receipt": os.path.basename(base + ".txt"),
            "folders": extra["folders"], "skipped": extra["skipped"],
            "detail": extra,
        }
        with open(base + ".json", "w", encoding="utf-8") as fh:
            json.dump(record, fh, indent=2)
        record["json_path"] = base + ".json"
        results.append(record)
        print("\n".join(header + lines))
        print(f"Saved: {base}.txt")

        if not quiet:
            if ok:
                notify(f"✅ {card} — OK to erase" + (" (chosen folders only)" if extra["folders"] else ""),
                       f"{n} files, {total:,} bytes match on {len(found_on)} drives: {', '.join(found_on)}")
            else:
                notify(f"❌ {card} — DO NOT ERASE",
                       f"{len(problems)} problem(s). First: {problems[0]}\n\nReceipt saved.",
                       alert=True)

    cleanup()
    if as_json:
        print(json.dumps({"results": [{k: v for k, v in r.items() if k != "detail"} for r in results]}))
    return 0 if all_ok else 1


def find_named_dirs(vol_root, name, skip_real=None):
    """Folders called `name` on this drive (up to SEARCH_DEPTH deep), skipping hidden ones."""
    found = []
    base_depth = vol_root.rstrip("/").count("/")
    for dirpath, dirnames, _ in os.walk(vol_root):
        if dirpath.count("/") - base_depth >= SEARCH_DEPTH:
            dirnames[:] = []
            continue
        dirnames[:] = [d for d in dirnames if not d.startswith(".")]
        for d in dirnames:
            if nfc(d) == nfc(name):
                full = os.path.join(dirpath, d)
                if not skip_real or os.path.realpath(full) != skip_real:
                    found.append(full)
    return found


def find_on_drive(vol, src_root, files):
    """Where files ({rel: size} under src_root) are on this drive, without using checksum lists:
    at the same place inside a folder named like src_root, else anywhere by name + exact size.
    Returns ({rel: (path, size)}, [folders used])."""
    src_real = os.path.realpath(src_root)

    def inside_src(p):
        rp = os.path.realpath(p)
        return rp == src_real or rp.startswith(src_real + "/")
    cands = [c for c in find_named_dirs(vol, os.path.basename(src_root)) if not inside_src(c)]
    where, used = {}, []
    for c in sorted(cands, key=lambda c: -sum(os.path.exists(os.path.join(c, r)) for r in files)):
        hit = False
        for rel in files:
            if rel in where:
                continue
            p = os.path.join(c, rel)
            try:
                st = os.stat(p)
            except OSError:
                continue
            where[rel] = (p, st.st_size)
            hit = True
        if hit:
            used.append(c)
        if len(where) == len(files):
            break
    left = {nfc(os.path.basename(r)): r for r in files if r not in where}
    if left:   # look anywhere on the drive by file name + exact size
        for dirpath, dirnames, filenames in os.walk(vol):
            dirnames[:] = [x for x in dirnames if not x.startswith(".")]
            if inside_src(dirpath):
                dirnames[:] = []
                continue
            for f in filenames:
                rel = left.get(nfc(f))
                if rel is None:
                    continue
                p = os.path.join(dirpath, f)
                try:
                    size = os.stat(p).st_size
                except OSError:
                    continue
                if size == files[rel]:
                    where[rel] = (p, size)
                    del left[nfc(f)]
                    if os.path.dirname(p) not in used:
                        used.append(os.path.dirname(p))
            if not left:
                break
    return where, used


def check_exists(name, info, drives, src_root, required, unmounted):
    """--exists-only: is every file in the folder somewhere on each drive? No checksum list needed.
    Each drive is searched for folders with the same name as the one being checked; a file counts
    if it's at the same place inside one of them. Files still not found are looked for anywhere on
    the drive by name and exact size. Size differences are noted but don't fail the check."""
    lines, problems, drive_results = [], [], []
    src_files = walk_files(src_root, DEFAULT_IGNORE + ["ascmhl"])
    total = sum(src_files.values())
    src_real = os.path.realpath(src_root)
    lines += [f"FOLDER: {name}", f"  Location:   {src_root}",
              f"  On:         {info.get('VolumeName') or 'this Mac'} ({info.get('DeviceIdentifier', '?')}, "
              f"{info.get('FilesystemName', '?')})",
              f"  Files:      {len(src_files)}", f"  Total:      {total:,} bytes ({human(total)})",
              "  Check:      files exist on each drive (not compared by checksum)", ""]
    if not src_files:
        problems.append("No files found in the folder.")
    for d in unmounted:
        problems.append(not_there(d))
        drive_results.append(empty_drive(d, "Not found" if is_folder_dest(d) else "Not mounted", list(src_files)))
    found_on = []
    for d in drives:
        vol = drive_path(d)
        where, used = find_on_drive(vol, src_root, src_files)
        sizes_differ = []
        missing = sorted(r for r in src_files if r not in where)
        for rel, (p, size) in where.items():
            if size != src_files[rel]:
                sizes_differ.append(f"{rel} (folder {src_files[rel]:,} vs drive {size:,})")
        ok = not missing
        if ok:
            found_on.append(d)
        dest_bytes = sum(size for _, size in where.values())
        drive_results.append({
            "drive": d, "ok": ok, "status": None if where or not src_files else "No copy of this folder found",
            "folder": used[0] if used else "", "folders": used[:20], "card_folders": [],
            "matched": len(where), "bytes": dest_bytes, "mhl_ok": 0, "mhl_files": [],
            "copied_by": "", "copied_at": "", "missing": missing, "wrong_size": sizes_differ,
            "not_in_mhl": [], "mhl_size": []})
        lines.append(f"{'✅' if ok else '❌'} {d}")
        for u in used[:20]:
            lines.append(f"  Folder:     {u}")
        lines.append(f"  Files:      {len(where)}/{len(src_files)} found")
        lines.append(f"  Bytes:      {dest_bytes:,}")
        for m in missing:
            lines.append(f"     MISSING on drive: {m}")
            problems.append(f"{d}: MISSING on drive: {m}")
        for w in sizes_differ:
            lines.append(f"     note, size differs: {w}")
        lines.append("")
    lines += file_sections(src_files, drive_results, exists_only=True, what="IN FOLDER")
    extra = {"drives": drive_results, "rehash": None, "folders": [], "skipped": [],
             "card_files": [{"path": r, "size": src_files[r]} for r in sorted(src_files)]}
    return lines, problems, len(src_files), total, found_on, extra


def check_sources(sources, req, vols, rehash, quiet, as_json, project, day_dir, stamp, now, shots, cleanup,
                  exists_only=False):
    """--source: check custom folders (not cards) against the picked drives."""
    results, all_ok = [], True
    for src in sources:
        name = os.path.basename(src) or src
        if not os.path.isdir(src):
            msg = f"Folder not found: {src}"
            print(msg)
            if as_json:
                print(json.dumps({"error": msg, "results": []}))
            cleanup()
            return 2
        own = src[len("/Volumes/"):].split("/")[0] if src.startswith("/Volumes/") else ""
        info = disk_info(os.path.join("/Volumes", own) if own else "/")
        if req:
            drives, unmounted = split_dests([d for d in req if d != own], vols, exclude=src)
        else:
            drives, unmounted = [v for v in vols if v != own and not is_card(v)[0]], []
        if exists_only:
            lines, problems, n, total, found_on, extra = check_exists(name, info, drives, src, bool(req), unmounted)
        else:
            lines, problems, n, total, found_on, extra = check_card(
                name, info, drives, rehash, card_root=src, required=bool(req), unmounted=unmounted, source=True)
        if req and not drives and not unmounted:
            problems.append("Nothing to check against: every picked backup is this folder itself (or holds it).")
        ok = not problems
        all_ok &= ok
        verdict = "PASS" if ok else "FAIL"
        header = [f"FOLDER {'EXISTS' if exists_only else 'BACKUP'} RECEIPT  —  {verdict}",
                  f"{now.strftime('%A %d %B %Y, %H:%M:%S')}   on {os.uname().nodename}"]
        if project:
            header.append(f"Project: {project}")
        header.append(f"Folder: {src}")
        header.append(f"Drives checked: {', '.join(drives) or 'none'}"
                      + ("   (picked in Card Receipt; all required)" if req else ""))
        if own and own in req:
            header.append(f"Not checked against {own}: the folder itself is on that drive.")
        header.append("")
        if problems:
            header += ["PROBLEMS:"] + [f"  - {p}" for p in problems] + [""]
        else:
            loose = {r for dr in extra["drives"] for r in (dr.get("exists_only") or [])}
            if loose and not exists_only:
                header += [f"BACKED UP: every file in {name} is on {len(found_on)} drive(s). "
                           f"{len(loose)} file(s) had no Silverstack checksum and were found by name "
                           f"and size instead (FOUND, NO CHECKSUM below).", ""]
            else:
                header += [f"FILES EXIST: every file in {name} was found on {len(found_on)} drive(s). "
                           f"Not compared by checksum." if exists_only else
                           f"BACKED UP: every file in {name} is on {len(found_on)} drive(s) "
                           f"with matching size and an MHL checksum.", ""]
        safe = re.sub(r"[^\w.\- ]+", "_", name).strip() or "folder"
        base = os.path.join(day_dir, f"{stamp}_{safe}_{verdict}")
        with open(base + ".txt", "w", encoding="utf-8") as fh:
            fh.write("\n".join(header + lines))
        shot_files = []
        for i, s in enumerate(shots):
            dst = base + (".png" if i == 0 else f"_display{i + 1}.png")
            shutil.copy2(s, dst)
            shot_files.append(os.path.basename(dst))
        record = {
            "version": 1, "card": name, "verdict": verdict, "ok": ok, "kind": "folder", "source": src,
            "exists_only": exists_only,
            "date": now.isoformat(timespec="seconds"), "project": project,
            "host": os.uname().nodename, "files": n, "bytes": total,
            "device": info.get("DeviceIdentifier", ""), "format": info.get("FilesystemName", ""),
            "card_uuid": "", "drives_checked": drives + unmounted,
            "drives_required": bool(req), "found_on": found_on, "problems": problems, "rehash": rehash,
            "screenshots": shot_files, "receipt": os.path.basename(base + ".txt"),
            "folders": [], "skipped": [], "detail": extra,
        }
        with open(base + ".json", "w", encoding="utf-8") as fh:
            json.dump(record, fh, indent=2)
        record["json_path"] = base + ".json"
        results.append(record)
        print("\n".join(header + lines))
        print(f"Saved: {base}.txt")
        if not quiet:
            notify(f"{'✅' if ok else '❌'} {name} — {'backed up' if ok else 'NOT fully backed up'}",
                   f"{n} files on {len(found_on)} drives" if ok else problems[0], alert=not ok)
    cleanup()
    if as_json:
        print(json.dumps({"results": [{k: v for k, v in r.items() if k != "detail"} for r in results]}))
    return 0 if all_ok else 1


if __name__ == "__main__":
    sys.exit(main())
