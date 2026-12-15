#!/usr/bin/env bash
set -euo pipefail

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

# With only the Command Line Tools installed, the Swift Build engine sometimes fails to
# hand the swift-testing macro plugin to the compiler ("plugin for module 'TestingMacros'
# not found"), on clean and incremental builds alike. Point the compiler at it explicitly.
extra_flags=()
plugin_dir="$(dirname "$(dirname "$(xcrun --find swift)")")/lib/swift/host/plugins/testing"
if [[ -d "$plugin_dir" ]]; then
  extra_flags=(-Xswiftc -plugin-path -Xswiftc "$plugin_dir")
fi

exec swift test ${extra_flags[@]+"${extra_flags[@]}"} "$@"
