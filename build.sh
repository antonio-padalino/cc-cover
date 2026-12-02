#!/bin/zsh
# Builds CCCover.app into ~/Applications. Pass --login to also install the
# LaunchAgent that starts it at login and restarts it if it ever quits.
set -euo pipefail
cd "${0:A:h}"

APP="$HOME/Applications/CCCover.app"
mkdir -p "$APP/Contents/MacOS"

swiftc -O main.swift -o "$APP/Contents/MacOS/CCCover"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.cccover</string>
  <key>CFBundleName</key><string>CCCover</string>
  <key>CFBundleExecutable</key><string>CCCover</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST

# Sign with the stable self-signed identity if present, so macOS keeps the
# Accessibility permission across rebuilds. Falls back to ad-hoc signing.
IDENTITY="CCCover Local Signing"
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
  codesign --force --sign "$IDENTITY" --identifier local.cccover "$APP"
else
  echo "warning: '$IDENTITY' not in keychain; ad-hoc signing (permission resets on rebuild)"
  codesign --force --sign - "$APP"
fi
echo "Built $APP"

if [[ "${1:-}" == "--login" ]]; then
  AGENT="$HOME/Library/LaunchAgents/local.cccover.plist"
  cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>local.cccover</string>
  <key>ProgramArguments</key><array><string>$APP/Contents/MacOS/CCCover</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardErrorPath</key><string>$HOME/Library/Logs/CCCover.log</string>
</dict></plist>
PLIST
  launchctl bootout "gui/$(id -u)/local.cccover" 2>/dev/null || true
  # bootout is asynchronous; wait until the old job is gone before reloading.
  for _ in {1..20}; do
    launchctl print "gui/$(id -u)/local.cccover" >/dev/null 2>&1 || break
    sleep 0.25
  done
  launchctl bootstrap "gui/$(id -u)" "$AGENT"
  echo "Login agent installed and started"
fi
