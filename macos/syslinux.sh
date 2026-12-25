#!/bin/bash
set -eu
cd "$(dirname "$0")"
cc -O2 Syslinux/{patch,fs,syslxmod,setadv}.c -o Tools/syslinux-patch
