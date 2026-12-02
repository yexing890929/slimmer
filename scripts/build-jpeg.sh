#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
archive="$root/.build/jpegsrc.v9f.tar.gz"
native="$root/.build/jpeg-$(uname -m)-macos14"
mkdir -p "$root/.build"
if [[ ! -f "$archive" ]]; then
  curl -fL --retry 2 https://www.ijg.org/files/jpegsrc.v9f.tar.gz -o "$archive.part"
  mv "$archive.part" "$archive"
fi
(cd .build && shasum -a 256 -c "$root/scripts/jpeg.sha256")
if [[ ! -f "$native/.libs/libjpeg.a" || ! -f "$native/.slimmer-target14" ]]; then
  mkdir -p "$native"
  tar -xzf "$archive" --strip-components 1 -C "$native"
  (cd "$native" && CFLAGS="-O2 -mmacosx-version-min=14.0" ./configure --disable-shared --enable-static &&
    make clean && make -j "${SLIMMER_BUILD_JOBS:-4}" && touch .slimmer-target14)
fi
clang -O2 -mmacosx-version-min=14.0 -I "$native" -c Sources/JPEGCodec.c -o "$native/SlimmerJPEG.o"
