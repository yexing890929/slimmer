#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
build="$root/.build"
app="$root/dist/Slimmer.app"
version=1.6.0
archive="$build/libwebp-$version.tar.gz"
mkdir -p "$build" "$app/Contents/MacOS"
if [[ ! -f "$archive" ]]; then
  curl -fL --retry 2 "https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-$version.tar.gz" -o "$archive.part"
  mv "$archive.part" "$archive"
fi
(cd "$build" && shasum -a 256 -c "$root/scripts/libwebp.sha256")
native="$build/webp-$(uname -m)-macos14"
export MACOSX_DEPLOYMENT_TARGET=14.0
if [[ ! -f "$native/src/.libs/libwebp.a" || ! -f "$native/sharpyuv/.libs/libsharpyuv.a" ]]; then
  mkdir -p "$native"
  tar -xzf "$archive" --strip-components 1 -C "$native"
  (cd "$native" && ./configure --disable-shared --enable-static --disable-sdl --disable-gl --disable-png --disable-jpeg --disable-tiff --disable-gif --disable-wic && make -j "${SLIMMER_BUILD_JOBS:-4}")
fi
scripts/build-jpeg.sh
scripts/build-gif.sh
scripts/build-png.sh
jpeg="$build/jpeg-$(uname -m)-macos14"
cp Info.plist "$app/Contents/Info.plist"
compiler_options=()
if [[ "${SLIMMER_NESTED_SANDBOX:-0}" == 1 ]]; then
  compiler_options+=(-Xfrontend -disable-sandbox)
fi
swiftc ${compiler_options[@]+"${compiler_options[@]}"} -O -module-cache-path "$build/module-cache" -target "$(uname -m)-apple-macos14.0" -I "$native/src" -import-objc-header Sources/WebPBridge.h Sources/*.swift "$native/src/.libs/libwebp.a" "$native/sharpyuv/.libs/libsharpyuv.a" "$jpeg/SlimmerJPEG.o" "$jpeg/.libs/libjpeg.a" -o "$app/Contents/MacOS/Slimmer"
mkdir -p "$app/Contents/Resources"
# AppIcon.icns and Assets.car are compiled from icon/桌面图标.icon using Xcode's actool.
cp Resources/AppIcon.icns Resources/Assets.car "$app/Contents/Resources/"
cp -R Resources/Interface "$app/Contents/Resources/"
cp "$native/COPYING" "$app/Contents/Resources/libwebp-LICENSE"
cp "$native/PATENTS" "$app/Contents/Resources/libwebp-PATENTS"
cp Resources/Bloub-LICENSE "$app/Contents/Resources/"
cp "$jpeg/README" "$app/Contents/Resources/IJG-LICENSE"
gif="$build/gifsicle-$(uname -m)-macos14"
cp "$gif/src/gifsicle" "$app/Contents/MacOS/gifsicle"
cp "$gif/COPYING" "$app/Contents/Resources/Gifsicle-LICENSE"
cp "$build/gifsicle-1.96.tar.gz" "$app/Contents/Resources/"
codesign --force --sign - "$app/Contents/MacOS/gifsicle"
png="$build/png-$(uname -m)-macos14"
for tool in oxipng pngquant; do
  cp "$png/$tool" "$app/Contents/MacOS/$tool"
  codesign --force --sign - "$app/Contents/MacOS/$tool"
done
cp "$png/Oxipng-LICENSE" "$png/Pngquant-LICENSE" "$png/pngquant-source.tar.gz" "$app/Contents/Resources/"
codesign --force --sign - "$app"
echo "$app"
