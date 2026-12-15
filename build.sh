#!/bin/zsh
# Builds "Card Receipt.app", publishes it as an update to Dropbox › Card Receipt Updates
# (running copies of the app install it themselves within a minute), and installs it in
# ~/Applications if it isn't there yet.
#   NOTES="what changed" ./build.sh     add a note shown with the update
#   ./build.sh --install                also replace ~/Applications/Card Receipt.app directly
set -e
cd "${0:A:h}"
VERSION="1.0"
BUILD=$(( $(cat build-number.txt 2>/dev/null || echo 1) + 1 ))
echo $BUILD > build-number.txt
# Dropbox › Card Receipt Updates, wherever it's been moved to (top of Dropbox or a couple of folders down).
CHANNEL=$(find "$HOME/Library/CloudStorage/Dropbox" -maxdepth 3 -type d -name "Card Receipt Updates" -not -path "*/.*" 2>/dev/null | head -1)
[[ -n "$CHANNEL" ]] || CHANNEL="$HOME/Library/CloudStorage/Dropbox/Card Receipt Updates"
# GitHub repo ("owner/name") that also gets each build as a Release; empty = Dropbox only.
GITHUB_REPO=$(cat github-repo.txt 2>/dev/null || true)
GH=$(command -v gh || ls /usr/local/bin/gh /opt/homebrew/bin/gh 2>/dev/null | head -1 || true)
APP="build/Card Receipt.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -swift-version 5 -O -parse-as-library -target arm64-apple-macos14.0 \
  App/*.swift -o "$APP/Contents/MacOS/CardReceipt"

cp card_receipt.py "$APP/Contents/Resources/card_receipt.py"
cp silverstack/CardReceipt-PostStep.lua "$APP/Contents/Resources/CardReceipt-PostStep.lua"

# Icon
ICON=build/icon; rm -rf $ICON.iconset; mkdir -p $ICON.iconset
swift tools/make_icon.swift build/icon_1024.png
for s in 16 32 128 256 512; do
  sips -z $s $s build/icon_1024.png --out $ICON.iconset/icon_${s}x${s}.png >/dev/null
  sips -z $((s*2)) $((s*2)) build/icon_1024.png --out $ICON.iconset/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns $ICON.iconset -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Card Receipt</string>
  <key>CFBundleDisplayName</key><string>Card Receipt</string>
  <key>CFBundleIdentifier</key><string>local.dit.cardreceipt</string>
  <key>CFBundleExecutable</key><string>CardReceipt</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>© 2026 Joe Jamieson</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSAppleEventsUsageDescription</key><string>Card Receipt asks Finder to move receipts to the Trash when macOS refuses to do it directly.</string>
  <key>CardReceiptGitHubRepo</key><string>$GITHUB_REPO</string>
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>local.dit.cardreceipt.trigger</string>
    <key>CFBundleURLSchemes</key><array><string>cardreceipt</string></array>
  </dict></array>
</dict></plist>
PLIST

# Signing.
# 1. Apple Developer ID (Joe Jamieson, team JB9DT624CU) + Apple notarisation, when both the
#    certificate and the notarytool profile "cardreceipt-notary" are on this Mac: opens on any Mac
#    with no warning.
# 2. Otherwise the private "Card Receipt Local Signing" certificate (trusted on this Mac only).
# 3. Otherwise ad-hoc.
# LOCAL_SIGN=1 ./build.sh forces 2.
TEAM="JB9DT624CU"
NOTARY_PROFILE="cardreceipt-notary"
DEVID=$(security find-identity -p codesigning -v | awk -F'"' -v t="($TEAM)" 'index($2, "Developer ID Application:") && index($2, t) {print $2; exit}')
HAVE_NOTARY=""
[[ -n "$DEVID" ]] && xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 && HAVE_NOTARY=1
KC="$HOME/Library/Keychains/cardreceipt-signing.keychain-db"
PWFILE="signing/keychain-password.txt"
if [[ -n "$DEVID" && -n "$HAVE_NOTARY" && "${LOCAL_SIGN:-}" != 1 ]]; then
  echo "Signing with $DEVID (hardened runtime)…"
  codesign --force --options runtime --timestamp --entitlements App/CardReceipt.entitlements \
    -s "$DEVID" "$APP" || { echo "Signing failed"; exit 1; }
  codesign --verify --strict --verbose=1 "$APP" || { echo "Signature check failed"; exit 1; }
  echo "Sending to Apple for notarisation (usually 1–5 minutes)…"
  NZIP="build/notarise.zip"
  rm -f "$NZIP"; ditto -c -k --keepParent "$APP" "$NZIP"
  xcrun notarytool submit "$NZIP" --keychain-profile "$NOTARY_PROFILE" --wait --timeout 30m > build/notary.log 2>&1
  cat build/notary.log | grep -E "id:|status:" | head -4
  if ! grep -q "status: Accepted" build/notary.log; then
    SUB=$(awk '/^  id:/ {print $2; exit}' build/notary.log)
    [[ -n "$SUB" ]] && xcrun notarytool log "$SUB" --keychain-profile "$NOTARY_PROFILE" build/notary-errors.json >/dev/null 2>&1
    echo "Apple didn't accept the build: see build/notary.log and build/notary-errors.json. Nothing was published."
    exit 1
  fi
  xcrun stapler staple "$APP" || { echo "Stapling failed"; exit 1; }
  spctl -a -vv "$APP" 2>&1 | head -2
  rm -f "$NZIP"
elif [[ -f "$KC" && -f "$PWFILE" ]]; then
  [[ -n "$DEVID" && -z "$HAVE_NOTARY" ]] && echo "Developer ID found but no notarisation profile \"$NOTARY_PROFILE\": using the local certificate."
  security unlock-keychain -p "$(cat $PWFILE)" "$KC"
  ID=$(security find-identity -p codesigning "$KC" | awk '/Card Receipt Local Signing/ {print $2; exit}')
  ORIG=("${(@f)$(security list-keychains -d user | tr -d '" ')}")
  security list-keychains -d user -s "${ORIG[@]}" "$KC"
  codesign --force --deep -s "$ID" "$APP" || SIGNFAIL=1
  security list-keychains -d user -s "${ORIG[@]}"
  [[ -z "$SIGNFAIL" ]] || { echo "Signing failed"; exit 1; }
else
  echo "No signing certificate found: signing ad-hoc (Screen Recording resets each build)."
  codesign --force --deep -s - "$APP"
fi
# Publish the update: zip first, then latest.json (so the notice never points at a missing zip).
mkdir -p "$CHANNEL"
ZIP="Card Receipt $VERSION ($BUILD).zip"
ditto -c -k --keepParent "$APP" "$CHANNEL/$ZIP"
/usr/bin/python3 - "$CHANNEL" "$VERSION" "$BUILD" "$ZIP" "${NOTES:-}" <<'PY'
import json, sys, datetime, os
ch, ver, build, zf, notes = sys.argv[1:]
tmp = os.path.join(ch, ".latest.json.tmp")
json.dump({"version": ver, "build": int(build), "file": zf, "notes": notes,
           "date": datetime.datetime.now().isoformat(timespec="seconds")}, open(tmp, "w"), indent=2)
os.replace(tmp, os.path.join(ch, "latest.json"))
PY
# Keep only the 3 newest update zips.
ls -t "$CHANNEL"/Card\ Receipt\ *.zip 2>/dev/null | tail -n +4 | while read -r old; do rm -f "$old"; done
echo "Published: build $BUILD to Dropbox › Card Receipt Updates"

# GitHub Release (tag build-N) with the zip and its own latest.json.
if [[ -n "$GITHUB_REPO" && -n "$GH" ]] && "$GH" auth status >/dev/null 2>&1; then
  REL=build/release; rm -rf $REL; mkdir -p $REL
  ASSET="CardReceipt-$VERSION-$BUILD.zip"
  cp "$CHANNEL/$ZIP" "$REL/$ASSET"
  /usr/bin/python3 - "$REL/latest.json" "$VERSION" "$BUILD" "$ASSET" "${NOTES:-}" <<'PY'
import json, sys, datetime
out, ver, build, zf, notes = sys.argv[1:]
json.dump({"version": ver, "build": int(build), "file": zf, "notes": notes,
           "date": datetime.datetime.now().isoformat(timespec="seconds")}, open(out, "w"), indent=2)
PY
  "$GH" release create "build-$BUILD" "$REL/$ASSET" "$REL/latest.json" --repo "$GITHUB_REPO" \
      --title "Card Receipt $VERSION" --notes "${NOTES:-Build $BUILD}" --latest >/dev/null \
    && echo "Published: build $BUILD to GitHub $GITHUB_REPO" \
    || echo "GitHub release failed (Dropbox update still published)."
elif [[ -n "$GITHUB_REPO" ]]; then
  echo "GitHub skipped: GitHub CLI not installed or not logged in (Dropbox update still published)."
fi

if [[ "$1" == "--install" || ! -d ~/Applications/"Card Receipt.app" ]]; then
  mkdir -p ~/Applications
  rm -rf ~/Applications/"Card Receipt.app"
  cp -R "$APP" ~/Applications/
  echo "Installed: ~/Applications/Card Receipt.app"
fi
