#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
archive="$root/.build/gifsicle-1.96.tar.gz"
native="$root/.build/gifsicle-$(uname -m)-macos14"
mkdir -p "$root/.build"
if [[ ! -f "$archive" ]]; then
  curl -fL --retry 2 https://www.lcdf.org/gifsicle/gifsicle-1.96.tar.gz -o "$archive.part"
  mv "$archive.part" "$archive"
fi
(cd .build && shasum -a 256 -c "$root/scripts/gifsicle.sha256")
if [[ ! -x "$native/src/gifsicle" ]]; then
  mkdir -p "$native"
  tar -xzf "$archive" --strip-components 1 -C "$native"
  (cd "$native" && CFLAGS="-O2 -mmacosx-version-min=14.0" ./configure --disable-gifview --disable-gifdiff &&
    make -j "${SLIMMER_BUILD_JOBS:-4}")
fi
