#!/usr/bin/env bash
# Ensures generated Asset Catalogs, LaunchScreen.storyboard, and libpoki_launcher.a exist before Xcode compiles/links Poki.
# - In GitHub Actions (where previous steps already ran make-assets.sh and built libpoki_launcher.a), this finishes in <10ms.
# - In local Xcode builds (opening PokiExternal.xcodeproj / Poki.xcodeproj directly on a Mac), this automatically generates
#   missing asset catalogs and compiles libpoki_launcher.a so linking (-lpoki_launcher) never fails.
set -euo pipefail

export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
export CMAKE_POLICY_VERSION_MINIMUM="${CMAKE_POLICY_VERSION_MINIMUM:-3.5}"

IOS_APP_DIR="$(cd "$(dirname "$0")/.." && pwd)"
REPO_ROOT="$(cd "$IOS_APP_DIR/../.." && pwd)"
TARGET="${1:-${POKI_CODEX_RUST_TARGET:-aarch64-apple-ios}}"

if [ ! -f "$IOS_APP_DIR/Poki/Assets.xcassets/AppIcon.appiconset/Contents.json" ] || \
   [ ! -f "$IOS_APP_DIR/PokiWidgets/Assets.xcassets/Bear.imageset/Contents.json" ] || \
   [ ! -f "$IOS_APP_DIR/Poki/LaunchScreen.storyboard" ]; then
  echo "[Poki Prereqs] Generating Asset Catalogs and LaunchScreen.storyboard..."
  /bin/bash "$IOS_APP_DIR/scripts/make-assets.sh"
fi

LAUNCHER_LIB="$REPO_ROOT/native/launcher/target/$TARGET/release/libpoki_launcher.a"
if [ ! -s "$LAUNCHER_LIB" ]; then
  echo "[Poki Prereqs] Building PokiLauncher static library for $TARGET..."
  if ! command -v cargo >/dev/null 2>&1; then
    echo "error: Rust (cargo/rustup) is required to build libpoki_launcher.a. Install via https://rustup.rs or build on GitHub Actions." >&2
    exit 1
  fi
  /bin/bash "$REPO_ROOT/native/launcher/fetch-idevice.sh"
  if command -v rustup >/dev/null 2>&1; then
    if ! rustup target list --installed 2>/dev/null | grep -Fxq "$TARGET"; then
      rustup target add "$TARGET"
    fi
  fi
  cargo build --release --locked --target "$TARGET" --manifest-path "$REPO_ROOT/native/launcher/Cargo.toml"
fi
