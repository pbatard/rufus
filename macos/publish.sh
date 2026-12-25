#!/bin/bash
set -eu
cd "$(dirname "$0")"
key=$1
dir=$2
mkdir -p "$dir"
codesign --verify --deep --strict 'Rufus for Mac.app'
cmp Resources/Update.pub 'Rufus for Mac.app/Contents/Resources/Update.pub'
cmp Info.plist 'Rufus for Mac.app/Contents/Info.plist'
ditto -c -k --keepParent --norsrc 'Rufus for Mac.app' "$dir/Rufus.zip"
swift -module-cache-path "$PWD/modules" Release/sign.swift "$key" Resources/Update.pub "$dir"
