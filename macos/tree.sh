#!/bin/bash
set -eu
cd "$(dirname "$0")"
n=ntfs-3g_ntfsprogs-2022.10.3
cc -O2 -DHAVE_CONFIG_H -I"$n" -I"$n/include/ntfs-3g" ntree.c "$n/libntfs-3g/.libs/libntfs-3g.a" -framework CoreFoundation -o Tools/ntree
