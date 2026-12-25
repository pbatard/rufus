#!/bin/bash
set -eu
file=$(mktemp "$PWD/virtual.XXXXXX")
mkfile -n 1g "$file"
id=$(hdiutil attach -nomount -imagekey diskimage-class=CRawDiskImage "$file" | awk 'NR==1{print $1}')
[[ "$id" =~ ^/dev/disk[0-9]+$ ]]
trap 'hdiutil detach "$id"' EXIT
for layout in MBRFormat GPTFormat; do
test "$(diskutil info -plist "$id" | plutil -extract VirtualOrPhysical raw -o - -)" = Virtual
diskutil eraseDisk FAT32 WINSETUP "$layout" "$id"
diskutil list "$id"
part=$(diskutil list -plist "$id" | python3 -c 'import plistlib,sys;print(next(p["DeviceIdentifier"] for p in plistlib.loads(sys.stdin.buffer.read())["AllDisksAndPartitions"][0]["Partitions"] if p.get("VolumeName")=="WINSETUP"))')
mount=$(diskutil info -plist "$part" | plutil -extract MountPoint raw -o - -)
test -n "$mount"
DEST="$mount" ./Tests --devices
done
