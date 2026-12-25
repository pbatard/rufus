#!/bin/bash
# Optional rebuild of native filesystem programs using bundled release sources
set -eu
cd "$(dirname "$0")"
shasum -a 256 -c Vendor/SHA256
mkdir -p Tools
tar xf Vendor/ntfs.tgz
tar xf Vendor/mtools.tar.gz
tar xf Vendor/ext.tar.gz
(cd ntfs-3g_ntfsprogs-2022.10.3; ./configure --disable-ntfs-3g --disable-shared --enable-static --disable-crypto --disable-library --disable-ldconfig; make -j4)
(cd e2fsprogs-1.47.2; ./configure --disable-nls --disable-fuse2fs --disable-defrag --disable-uuidd --disable-tls; make -j4 libs; make -C misc -j4 mke2fs)
(cd mtools-4.0.50; ./configure --without-x --disable-floppyd; make -j4)
cp ntfs-3g_ntfsprogs-2022.10.3/ntfsprogs/{mkntfs,ntfscat} e2fsprogs-1.47.2/misc/mke2fs mtools-4.0.50/mtools Tools/
bash tree.sh
