#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source=".build/webp-$(uname -m)-macos14"
jpeg=".build/jpeg-$(uname -m)-macos14"
swiftc -O -module-cache-path .build/module-cache -I "$source/src" -import-objc-header Sources/WebPBridge.h Sources/Compression.swift Sources/PNGCompression.swift Tests/Smoke.swift \
  "$source/src/.libs/libwebp.a" "$source/sharpyuv/.libs/libsharpyuv.a" "$jpeg/SlimmerJPEG.o" "$jpeg/.libs/libjpeg.a" -o .build/slimmer-smoke
.build/slimmer-smoke "$PWD/dist/Slimmer.app"
