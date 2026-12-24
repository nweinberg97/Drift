#!/usr/bin/env bash
# Temro installer — builds from source on your Mac and installs to /Applications.
#
#   curl -fsSL https://raw.githubusercontent.com/nweinberg97/Drift/main/scripts/install.sh | bash
#
# Why build from source? Apps you compile yourself aren't quarantined, so macOS
# opens Temro without the "unidentified developer" warning — no paid Apple
# account needed, and you're running exactly the code in the repository.
set -euo pipefail

REPO="https://github.com/nweinberg97/Drift.git"
DEST="/Applications/Temro.app"
OLD="/Applications/Drift.app"   # the app's name before it became Temro

say() { printf "\033[1m›\033[0m %s\n" "$1"; }

if [[ "$(uname)" != "Darwin" ]]; then
  echo "Temro is a macOS app." >&2; exit 1
fi

major="$(sw_vers -productVersion | cut -d. -f1)"
if (( major < 13 )); then
  echo "Temro needs macOS 13 Ventura or newer." >&2; exit 1
fi

if ! xcode-select -p >/dev/null 2>&1 || ! command -v swift >/dev/null 2>&1; then
  say "Temro needs Apple's free Command Line Tools to build."
  say "A macOS window will open — click Install, wait for it to finish, then run this command again."
  xcode-select --install || true
  exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Always build the latest code from GitHub, wherever Terminal happens to be.
# (To build a local checkout instead, run it with TEMRO_LOCAL=1 from that folder.)
if [[ "${TEMRO_LOCAL:-}" == "1" && -f "./Package.swift" ]] && grep -q 'name: "Drift"' ./Package.swift; then
  say "Building from this folder…"
  SRC="$(pwd)"
else
  say "Downloading source…"
  git clone --depth 1 --quiet "$REPO" "$WORK/Drift"
  SRC="$WORK/Drift"
fi

say "Building (a minute or two the first time)…"
LOG="$WORK/build.log"
if ! (cd "$SRC" && ./scripts/build-app.sh) >"$LOG" 2>&1; then
  echo
  echo "Build failed. Last lines of the log:" >&2
  grep -v "could not determine XCTest paths\|unable to lookup item 'PlatformPath'" "$LOG" | tail -40 >&2
  echo >&2
  echo "Your setup: macOS $(sw_vers -productVersion), $(swift --version 2>/dev/null | head -1)" >&2
  echo "Please share the lines above so it can be fixed." >&2
  exit 1
fi

say "Installing to /Applications…"
# Quit the running Temro and wait until it's really gone, so the new version
# is the one that opens.
if pgrep -x Drift >/dev/null 2>&1; then
  say "Closing the running Temro…"
  osascript -e 'tell application id "com.nweinberg.drift" to quit' >/dev/null 2>&1 || true
  for _ in $(seq 1 20); do pgrep -x Drift >/dev/null 2>&1 || break; sleep 0.25; done
  if pgrep -x Drift >/dev/null 2>&1; then pkill -x Drift || true; sleep 1; fi
fi
if [[ -w /Applications ]]; then
  rm -rf "$DEST" "$OLD"
  ditto "$SRC/build/Temro.app" "$DEST"
else
  sudo rm -rf "$DEST" "$OLD"
  sudo ditto "$SRC/build/Temro.app" "$DEST"
fi

say "Launching Temro…"
open "$DEST"
COMMIT="$(cd "$SRC" && git rev-parse --short HEAD 2>/dev/null || echo unknown)"
printf "\n\033[1mTemro is running.\033[0m Look top-left of your screen and in the menu bar.\n"
printf "Press ⌥ Space anywhere to start a timer. Your timers, plans and settings carried over.\n"
printf "Installed version: %s\n" "$COMMIT"
