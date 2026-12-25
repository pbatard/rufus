#!/bin/bash
set -eu
cd "$(dirname "$0")"
for f in Tools/qemu-img Tools/libssh.4.dylib; do
chmod u+w "$f"
for path in $(otool -L "$f" | awk '/@@HOMEBREW_PREFIX@@/{print $1}'); do
case "$path" in
*/libssh.4.dylib) new='@loader_path/libssh.4.dylib';;
*) new=${path/@@HOMEBREW_PREFIX@@/\/opt\/homebrew};;
esac
install_name_tool -change "$path" "$new" "$f"
done
codesign -fs - "$f"
done
