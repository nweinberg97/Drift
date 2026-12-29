#!/usr/bin/env bash
# Checks the app's Swift sound generator against scapes.c, sample for sample,
# for the music sounds. Needs a C compiler and Swift (CI runs it on Linux with
# Swift 5.10, which also proves that compiler accepts the audio code).
#
#   tools/soundscapes/parity.sh [seconds]
set -euo pipefail
cd "$(dirname "$0")"
SECS="${1:-20}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

CC="${CC:-$(command -v cc || command -v clang)}"
"$CC" -O2 -o "$WORK/scapes" scapes.c -lm
GAINS="1.06 0.73 1.97 1.65 1.19 1.12 1.28 1.84 1.61 1.83 2.03 2.4"   # Soundscape.gain, in scapes.c's order
(cd "$WORK" && RESEED=1 ONLY="late cafe piano guitar bfocus bcalm bdeep" ./scapes "$SECS" $GAINS >/dev/null)

SRC=../../Sources/Drift/Audio/FocusSound.swift
{
  echo 'import Foundation'
  awk '/^enum Soundscape/,/^}$/' "$SRC"
  # the generator, minus its CoreAudio entry point
  awk '/^final class SoundGenerator/,0' "$SRC" | awk '
    /func render\(frameCount: Int, into list: UnsafeMutablePointer<AudioBufferList>\)/ { skip = 1 }
    skip { if ($0 == "    }") skip = 0; next }
    { print }'
  grep -v '^import Foundation' parity-main.swift
} > "$WORK/main.swift"
swiftc -O -o "$WORK/gen" "$WORK/main.swift"
"$WORK/gen" "$WORK" "$SECS"
