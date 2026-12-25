#!/bin/bash
set -eu
cd "$(dirname "$0")"
bash build.sh
cp 'Rufus for Mac.app/Contents/MacOS/wimlib-imagex' .
mkdir sample payload
mkdir -p sample/efi/boot sample/sources
echo boot > sample/efi/boot/bootx64.efi
echo test > sample/sources/boot.wim
for i in 1 2 3; do head -c 800000 /dev/urandom > payload/file$i; done
./wimlib-imagex capture payload sample/sources/install.wim --compress=none
hdiutil makehybrid -iso -joliet -o sample.iso sample
for t in Tests RawTest LabelTest Check MediaTest MoreTests; do
swiftc -module-cache-path "$PWD/modules" Engine.swift Options.swift Media.swift Deployment.swift "$t.swift" -o "$t"
"./$t"
done

bash deployment-test.sh
bash linux-test.sh

bash release-test.sh
