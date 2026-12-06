#!/bin/zsh
# Builds Agent Usage Bar.app into ./build. With --install, copies it to
# ~/Applications and launches it.
set -euo pipefail
cd "$(dirname "$0")"

APP="Agent Usage Bar"
EXE="AgentUsageBar"
BUNDLE_ID="local.agentusagebar"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/$EXE"

# Assemble and sign outside ~/Desktop: iCloud/File Provider xattrs there
# break codesign.
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
CONTENTS="$STAGE/$APP.app/Contents"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
cp "$BIN" "$CONTENTS/MacOS/$EXE"

# Each agent's real icon, taken from its own app (missing ones fall back to
# the installed app at runtime).
RES="$CONTENTS/Resources"
CLAUDE_RES="/Applications/Claude.app/Contents/Resources"
for s in "" "@2x" "@3x"; do
  [[ -f "$CLAUDE_RES/TrayIconTemplate$s.png" ]] && cp "$CLAUDE_RES/TrayIconTemplate$s.png" "$RES/claude-menubarTemplate$s.png"
done
# Codex's menu bar glyph: the Codex mark (mono), kept in Resources/icons (see SOURCES.txt).
cp Resources/icons/codex-menubarTemplate*.png "$RES/"
[[ -f Resources/icons/codex-color.png ]] && cp Resources/icons/codex-color.png "$RES/"
[[ -f Resources/icons/antigravity-color.png ]] && cp Resources/icons/antigravity-color.png "$RES/"
[[ -f Resources/icons/AppIcon.icns ]] && cp Resources/icons/AppIcon.icns "$RES/AppIcon.icns"
# Antigravity's menu bar glyph lives inside its app.asar; Resources/icons keeps a copy.
ASAR=/Applications/Antigravity.app/Contents/Resources/app.asar
if [[ -f "$ASAR" ]]; then
  python3 -I - "$ASAR" "Resources/icons" <<'PY' || true
import json, struct, sys, os
f = open(sys.argv[1], 'rb'); h = f.read(16)
n = struct.unpack('<I', h[4:8])[0]; size = struct.unpack('<I', h[12:16])[0]
files = json.loads(f.read(size).decode())['files']
for name, out in [('trayTemplate.png', 'antigravity-menubarTemplate.png'), ('trayTemplate@2x.png', 'antigravity-menubarTemplate@2x.png')]:
    entry = files[name]; f.seek(8 + n + int(entry['offset'])); data = f.read(entry['size'])
    if data[:4] == b'\x89PNG': open(os.path.join(sys.argv[2], out), 'wb').write(data)
PY
fi
cp Resources/icons/antigravity-menubarTemplate*.png "$RES/" 2>/dev/null || true
for app in /Applications/Codex.app /Applications/ChatGPT.app; do
  if [[ -f "$app/Contents/Resources/icon-codex-light.png" ]]; then
    sips -Z 64 "$app/Contents/Resources/icon-codex-light.png" --out "$RES/codex-light.png" >/dev/null
    sips -Z 64 "$app/Contents/Resources/icon-codex-dark-color.png" --out "$RES/codex-dark.png" >/dev/null
    break
  fi
done
[[ -f /Applications/Antigravity.app/Contents/Resources/icon.icns ]] && \
  sips -s format png -Z 64 /Applications/Antigravity.app/Contents/Resources/icon.icns --out "$RES/antigravity.png" >/dev/null
cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP</string>
  <key>CFBundleDisplayName</key><string>$APP</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>$EXE</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
xattr -cr "$STAGE/$APP.app"
codesign --force --sign - "$STAGE/$APP.app"

mkdir -p build
rm -rf "build/$APP.app"
ditto "$STAGE/$APP.app" "build/$APP.app"
echo "Built: $(pwd)/build/$APP.app"

if [[ "${1:-}" == "--install" ]]; then
  mkdir -p "$HOME/Applications"
  pkill -x "$EXE" 2>/dev/null || true
  rm -rf "$HOME/Applications/$APP.app"
  ditto "$STAGE/$APP.app" "$HOME/Applications/$APP.app"
  open "$HOME/Applications/$APP.app"
  echo "Installed and launched: $HOME/Applications/$APP.app"
fi
