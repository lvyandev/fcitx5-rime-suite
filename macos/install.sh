#!/usr/bin/env bash
# Idempotent macOS installer for fcitx5-rime-suite companion stack
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

mkdir -p \
  "$HOME/.local/bin" \
  "$HOME/.config/fcitx5-suite" \
  "$HOME/.local/share/fcitx5/www/plugin/dict-assist/dist" \
  "$HOME/.local/share/fcitx5/theme-presets/theme" \
  "$HOME/.local/share/fcitx5/data/quickphrase.d" \
  "$HOME/Applications/Fcitx5Helper.app/Contents/MacOS" \
  "$HOME/Library/LaunchAgents"

echo "==> 1/5 Installing helper CLI scripts into ~/.local/bin ..."
for s in fcitx5-ai-bridge rime-sync fcitx5-safe-restart fcitx5-theme; do
  cp "$SCRIPT_DIR/scripts/$s" "$HOME/.local/bin/$s"
  chmod +x "$HOME/.local/bin/$s"
done

echo "==> 2/5 Installing WebPanel CSS, dict-assist plugin, themes, quickphrase, and app rules ..."
cp "$SCRIPT_DIR/webpanel/custom.css" "$HOME/.local/share/fcitx5/www/custom.css"
cp "$SCRIPT_DIR/webpanel/dict-assist/index.js" "$HOME/.local/share/fcitx5/www/plugin/dict-assist/dist/index.js"
cp "$SCRIPT_DIR/webpanel/themes/"*.conf "$HOME/.local/share/fcitx5/theme-presets/theme/"
cp "$SCRIPT_DIR/quickphrase/dev.mb" "$HOME/.local/share/fcitx5/data/quickphrase.d/dev.mb"
if [[ ! -f "$HOME/.config/fcitx5-app-rules.conf" ]]; then
  cp "$SCRIPT_DIR/config/fcitx5-app-rules.conf" "$HOME/.config/fcitx5-app-rules.conf"
fi
if [[ ! -f "$HOME/.config/fcitx5-hotkeys.conf" ]]; then
  cp "$SCRIPT_DIR/config/fcitx5-hotkeys.conf" "$HOME/.config/fcitx5-hotkeys.conf"
fi
if [[ ! -f "$HOME/.config/fcitx5-suite/suite.env" ]]; then
  cp "$SCRIPT_DIR/config/suite.env.example" "$HOME/.config/fcitx5-suite/suite.env"
  chmod 600 "$HOME/.config/fcitx5-suite/suite.env"
  echo "    Created ~/.config/fcitx5-suite/suite.env (edit with your WebDAV & AI credentials)"
fi

echo "==> 3/5 Building Fcitx5Helper.app ..."
APP_DIR="$HOME/Applications/Fcitx5Helper.app"
swiftc -O \
  -framework AppKit -framework Carbon -framework ApplicationServices -framework AVFoundation -framework Speech -framework IOKit -framework CryptoKit -framework Vision \
  "$SCRIPT_DIR/helper/Fcitx5Helper.swift" \
  -o "$APP_DIR/Contents/MacOS/Fcitx5Helper"

cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>Fcitx5Helper</string>
  <key>CFBundleIdentifier</key>
  <string>org.fcitx5suite.helper</string>
  <key>CFBundleName</key>
  <string>Fcitx5Helper</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>3.3</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>Fcitx5Helper uses the microphone for local voice dictation (Ctrl+Opt+V).</string>
  <key>NSSpeechRecognitionUsageDescription</key>
  <string>Fcitx5Helper uses Apple Speech Recognition for voice input.</string>
</dict>
</plist>
PLIST

# Sign with user's Apple Development identity if provided via CODESIGN_IDENTITY, otherwise ad-hoc
SIGN_ID="${CODESIGN_IDENTITY:--}"
codesign --force --deep --sign "$SIGN_ID" "$APP_DIR"

echo "==> 4/5 Installing LaunchAgents (edit credentials in suite.env before loading rime-sync) ..."
for name in org.fcitx5suite.ai-bridge org.fcitx5suite.helper org.fcitx5suite.rime-sync; do
  sed "s|__HOME__|$HOME|g" "$SCRIPT_DIR/launchd/${name}.plist.example" \
    > "$HOME/Library/LaunchAgents/${name}.plist"
done

echo "==> 5/5 Done!"
echo "Next steps:"
echo "  1. Edit ~/.config/fcitx5-suite/suite.env (chmod 600) with your WebDAV & OpenAI-compatible API keys."
echo "  2. Copy $ROOT_DIR/rime/ files into ~/.local/share/fcitx5/rime/ and redeploy Rime."
echo "  3. Grant Accessibility permission to ~/Applications/Fcitx5Helper.app (for Ctrl+Opt+E/R/W/B)."
echo "  4. Load LaunchAgents:"
echo "     launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/org.fcitx5suite.ai-bridge.plist"
echo "     launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/org.fcitx5suite.helper.plist"
echo "     launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/org.fcitx5suite.rime-sync.plist"
