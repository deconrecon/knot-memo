#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

if [[ -z "${SDKROOT:-}" ]]; then
  SDK_DIR="/Library/Developer/CommandLineTools/SDKs"
  if [[ -d "$SDK_DIR" ]]; then
    best_sdk=""
    best_ver=-1
    shopt -s nullglob
    for candidate in "$SDK_DIR"/MacOSX26*.sdk; do
      base="$(basename "$candidate")"
      if [[ "$base" =~ ^MacOSX26\.([0-9]+)\.sdk$ ]]; then
        minor="${BASH_REMATCH[1]}"
        if (( minor > best_ver )); then
          best_ver="$minor"
          best_sdk="$candidate"
        fi
      elif [[ "$base" == "MacOSX26.sdk" && -z "$best_sdk" ]]; then
        best_sdk="$candidate"
      fi
    done
    shopt -u nullglob
    if [[ -n "$best_sdk" ]]; then
      export SDKROOT="$best_sdk"
    fi
  fi
fi

if [[ -n "${SDKROOT:-}" ]]; then
  echo "Using SDKROOT=$SDKROOT"
else
  echo "Warning: No MacOSX26*.sdk found under /Library/Developer/CommandLineTools/SDKs; using default SDK" >&2
fi

swift build -c release --product Flytrap
swift build -c release --product knot-mcp
BIN_DIR="$(swift build -c release --show-bin-path)"
BINARY_PATH="$BIN_DIR/Flytrap"
MCP_BINARY_PATH="$BIN_DIR/knot-mcp"

if [[ ! -f "$BINARY_PATH" ]]; then
  echo "Error: built binary not found at $BINARY_PATH" >&2
  exit 1
fi

if [[ ! -f "$MCP_BINARY_PATH" ]]; then
  echo "Error: built MCP binary not found at $MCP_BINARY_PATH" >&2
  exit 1
fi

APP_DIR="$REPO_ROOT/build/Knot.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources/zh-Hans.lproj"
mkdir -p "$APP_DIR/Contents/Resources/en.lproj"

cp "$BINARY_PATH" "$APP_DIR/Contents/MacOS/Knot"
chmod +x "$APP_DIR/Contents/MacOS/Knot"
cp "$MCP_BINARY_PATH" "$APP_DIR/Contents/MacOS/knot-mcp"
chmod +x "$APP_DIR/Contents/MacOS/knot-mcp"
cp "$REPO_ROOT/packaging/Info.plist" "$APP_DIR/Contents/Info.plist"
# App icon; regenerate with the developer gallery (Knot.iconset) and `iconutil -c icns`.
cp "$REPO_ROOT/packaging/Knot.icns" "$APP_DIR/Contents/Resources/Knot.icns"
cp "$REPO_ROOT/packaging/zh-Hans.lproj/InfoPlist.strings" "$APP_DIR/Contents/Resources/zh-Hans.lproj/InfoPlist.strings"
cp "$REPO_ROOT/packaging/en.lproj/InfoPlist.strings" "$APP_DIR/Contents/Resources/en.lproj/InfoPlist.strings"

plutil -lint "$APP_DIR/Contents/Info.plist"
plutil -lint "$APP_DIR/Contents/Resources/zh-Hans.lproj/InfoPlist.strings"
plutil -lint "$APP_DIR/Contents/Resources/en.lproj/InfoPlist.strings"

# Sign with a stable local identity when one exists, so macOS privacy grants (such as
# Documents folder access) survive rebuilds; otherwise fall back to ad-hoc signing.
# Create the identity once with scripts/create-local-signing-identity.sh.
SIGN_IDENTITY="${KNOT_SIGN_IDENTITY:-Knot Local Signing}"
if security find-identity -p codesigning 2>/dev/null | grep -Fq "\"$SIGN_IDENTITY\""; then
  echo "Signing with local identity \"$SIGN_IDENTITY\""
else
  echo "No \"$SIGN_IDENTITY\" signing identity found; using ad-hoc signing (macOS will ask for privacy permissions again after each rebuild)"
  SIGN_IDENTITY="-"
fi

codesign --force --sign "$SIGN_IDENTITY" "$APP_DIR/Contents/MacOS/knot-mcp"
codesign --force --sign "$SIGN_IDENTITY" "$APP_DIR"

echo "Built app bundle: $APP_DIR"
