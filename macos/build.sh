#!/bin/bash
set -eu
cd "$(dirname "$0")"
if [ ! -x wimlib-1.14.5/wimlib-imagex ]; then bash wim.sh; fi
app="${1:-Rufus for Mac.app}"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp Info.plist "$contents/"
cp Tools/* "$contents/MacOS/"
for binary in "$contents"/MacOS/*; do codesign --force -s - "$binary"; done
cp wimlib-1.14.5/wimlib-imagex "$contents/MacOS/"
cp Resources/* wimlib-1.14.5/COPYING* wimlib-1.14.5.tar.gz "$contents/Resources/"
swiftc -module-cache-path "$PWD/modules" -O Engine.swift Options.swift Media.swift Deployment.swift Catalog.swift CatalogUI.swift Update.swift UpdateUI.swift App.swift -o "$contents/MacOS/RufusMac"
codesign --force -s - "$contents/MacOS/wimlib-imagex"
codesign --force -s - "$app"
codesign --verify --deep --strict "$app"
