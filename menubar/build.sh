#!/usr/bin/env bash
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
app="${1:-$HOME/Applications/SessionFinder.app}"
script="$here/../mod/scripts/focus.applescript"

if [[ ! -f "$script" ]]; then
  echo "Missing $script: the mod folder must sit next to menubar/." >&2
  exit 1
fi

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swift build -c release --package-path "$here"
cp "$here/.build/release/SessionFinder" "$app/Contents/MacOS/SessionFinder"
cp "$script" "$app/Contents/Resources/focus.applescript"
cp "$here/terminals.applescript" "$app/Contents/Resources/terminals.applescript"
cat >"$app/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Session Finder</string>
  <key>CFBundleIdentifier</key><string>local.session-finder</string>
  <key>CFBundleExecutable</key><string>SessionFinder</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSUIElement</key><true/>
  <key>NSAppleEventsUsageDescription</key>
  <string>Session Finder asks Ghostty to list its tabs and focus the one you pick.</string>
</dict>
</plist>
EOF
codesign --force --sign - "$app"
# Place the icon near the clock so a full menu bar does not hide it behind the notch.
# Cmd-drag the icon to move it; macOS then keeps the new spot.
if ! defaults read local.session-finder "NSStatusItem Preferred Position SessionFinder" >/dev/null 2>&1; then
  defaults write local.session-finder "NSStatusItem Preferred Position SessionFinder" -float 260
fi
echo "Built $app"
