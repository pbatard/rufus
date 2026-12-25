#!/bin/bash
set -eu
id=$(hdiutil attach -nomount -readonly -imagekey diskimage-class=CRawDiskImage "$PWD/dos.img" | awk 'NR==1{print $1}')
[[ "$id" =~ ^/dev/disk[0-9]+$ ]]
trap 'hdiutil detach "$id"' EXIT
diskutil list "$id"
diskutil verifyVolume "${id}s1" || true
diskutil mount readOnly "${id}s1"
dir=$(diskutil info -plist "${id}s1" | plutil -extract MountPoint raw -o - -)
cmp Resources/KERNEL.SYS "$dir/KERNEL.SYS"
cmp Resources/COMMAND.COM "$dir/COMMAND.COM"
echo verified
