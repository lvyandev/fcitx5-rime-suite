#!/usr/bin/env bash
# Apply fcitx5-rime-suite customizations onto an upstream fcitx5-android v0.1.3 checkout
set -euo pipefail

TARGET="${1:?Usage: ./apply.sh /path/to/fcitx5-android-0.1.3}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ ! -f "$TARGET/settings.gradle.kts" ]]; then
  echo "Error: $TARGET does not look like an fcitx5-android checkout" >&2
  exit 1
fi

echo "==> 1/2 Applying patch fcitx5-android-0.1.3.patch ..."
git -C "$TARGET" apply --check "$SCRIPT_DIR/patches/fcitx5-android-0.1.3.patch"
git -C "$TARGET" apply "$SCRIPT_DIR/patches/fcitx5-android-0.1.3.patch"

echo "==> 2/2 Copying standalone Kotlin modules, vector drawables, and fonts ..."
cp -R "$SCRIPT_DIR/overlay/." "$TARGET/"

echo "==> Done! Next steps:"
echo "  1. Download sherpa-onnx AAR (v2.0.4) into $TARGET/app/libs/sherpa-onnx-2.0.4.aar"
echo "  2. Build APK: cd \"$TARGET\" && ./gradlew :app:assembleRelease"
echo "  3. See $SCRIPT_DIR/README.md for optional prebuilt-jniLibs fast build & WebDAV/AI setup."
