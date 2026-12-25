#!/bin/bash
set -eu
cd "$(dirname "$0")"
echo "84221a3abd5b91228f15f8e6065c335a336237b5738197b75bf419eea561a194  wimlib-1.14.5.tar.gz" | shasum -a 256 -c -
tar xf wimlib-1.14.5.tar.gz
cd wimlib-1.14.5
PKG_CONFIG=/usr/bin/true ./configure --without-fuse --without-ntfs-3g --disable-shared
make -j4
