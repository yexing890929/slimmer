#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build.sh

venv="$PWD/.build/dmg-env"
if [[ ! -x "$venv/bin/dmgbuild" ]]; then
  python3 -m venv "$venv"
  "$venv/bin/python" -m pip install 'dmgbuild==1.6.5' 'ds-store==1.3.1' 'mac-alias==2.2.2'
fi

app="$PWD/dist/Slimmer.app"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
output="$PWD/dist/Slimmer-$version-$(uname -m).dmg"
staging="$(mktemp -d "$PWD/dist/.dmg-build.XXXXXX")"
trap 'rm -rf "$staging"' EXIT

swift -module-cache-path .build/module-cache scripts/dmg-background.swift "$staging"
"$venv/bin/python" scripts/package-dmg.py "$app" "$staging/Installer.png" "$staging/Slimmer.dmg"
hdiutil verify "$staging/Slimmer.dmg"
mv -f "$staging/Slimmer.dmg" "$output"
echo "$output"
