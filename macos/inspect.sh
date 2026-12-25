#!/bin/bash
set -eu
for mode in winnt winfat linux ext2 ext3 ext4 UDF NTFS; do
  file="$1/$mode/media.img"
  id=$(hdiutil attach -nomount -readonly -imagekey diskimage-class=CRawDiskImage "$file" | awk 'NR==1{print $1}')
  [[ "$id" =~ ^/dev/disk[0-9]+$ ]]
  trap 'hdiutil detach "$id"' EXIT
  diskutil list "$id"
  if [[ "$mode" == winfat || "$mode" == linux ]]; then diskutil verifyVolume "${id}s1" |tail -5; fi
  hdiutil detach "$id"
  trap - EXIT
done
