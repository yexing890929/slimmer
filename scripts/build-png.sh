#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
build="$PWD/.build"
arch=$(uname -m)
native="$build/png-$arch-macos14"
mkdir -p "$native"
case "$arch" in
  arm64) target=aarch64; digest=7039fcfc78e8aa1ed2b57d848057a0296f082e92b3e1807ac65402d10d926764 ;;
  x86_64) target=x86_64; digest=111883bbe42b25e01cb1ca41f39f8094e4830b173f0e42be342ecc4ca48f3131 ;;
  *) echo "Unsupported architecture: $arch" >&2; exit 1 ;;
esac
archive="oxipng-10.2.1-$target-apple-darwin.tar.gz"
if [[ ! -f "$build/$archive" ]]; then
  curl -fL --retry 2 "https://github.com/oxipng/oxipng/releases/download/v10.2.1/$archive" -o "$build/$archive.part"
  mv "$build/$archive.part" "$build/$archive"
fi
(cd "$build" && echo "$digest  $archive" | shasum -a 256 -c)
if [[ ! -x "$native/oxipng" ]]; then
  tar -xzf "$build/$archive" --strip-components 1 -C "$native"
  mv "$native/LICENSE" "$native/Oxipng-LICENSE"
fi

if [[ -x "$native/pngquant" && -f "$native/pngquant-source.tar.gz" ]]; then exit 0; fi
sources="$build/png-source"
mkdir -p "$sources"
if [[ ! -d "$sources/libpng/.git" ]]; then
  git clone --depth 1 --branch v1.6.55 https://github.com/pnggroup/libpng.git "$sources/libpng"
fi
if [[ ! -d "$sources/pngquant/.git" ]]; then
  git clone --depth 1 --branch 2.17.0 --recurse-submodules --shallow-submodules https://github.com/kornelski/pngquant.git "$sources/pngquant"
fi
[[ $(git -C "$sources/libpng" rev-parse HEAD) == c3e304954a9cfd154bc0dfbfea2b01cd61d6546d ]]
[[ $(git -C "$sources/pngquant" rev-parse HEAD) == 7bc73591f4de8517f01a54d8f475fea2df193b7c ]]
[[ $(git -C "$sources/pngquant/lib" rev-parse HEAD) == a6cc4ade66710ec799ca41297f6d2c2b4070d0ff ]]

# The upstream configure script tokenizes dependency paths on whitespace.
scratch=$(mktemp -d /tmp/slimmer-build-png.XXXXXX)
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/source/libpng" "$scratch/source/pngquant/lib"
git -C "$sources/libpng" archive HEAD | tar -xf - -C "$scratch/source/libpng"
git -C "$sources/pngquant" archive HEAD | tar -xf - -C "$scratch/source/pngquant"
git -C "$sources/pngquant/lib" archive HEAD | tar -xf - -C "$scratch/source/pngquant/lib"
cp "$0" "$scratch/source/build-png.sh"
tar -czf "$native/pngquant-source.tar.gz" -C "$scratch" source

export MACOSX_DEPLOYMENT_TARGET=14.0
jobs="${SLIMMER_BUILD_JOBS:-4}"
(cd "$scratch/source/libpng" && ./configure --disable-shared --enable-static --prefix="$scratch/deps" &&
  make -j "$jobs" && make install)
cat > "$scratch/sdk-pkg-config" <<'PKG_CONFIG'
#!/bin/bash
[[ "$2" == zlib ]] || exit 1
case "$1" in
  --exists|--cflags) ;;
  --libs) echo -lz ;;
  *) exit 1 ;;
esac
PKG_CONFIG
chmod +x "$scratch/sdk-pkg-config"
(cd "$scratch/source/pngquant" &&
  PKG_CONFIG="$scratch/sdk-pkg-config" ./configure --with-libpng="$scratch/deps" --without-lcms2 --without-cocoa &&
  make -j "$jobs")
cp "$scratch/source/pngquant/COPYRIGHT" "$native/Pngquant-LICENSE"
cp "$scratch/source/pngquant/pngquant" "$native/pngquant"
