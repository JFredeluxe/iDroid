#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later

# Puts the PC test together: make-kit.sh IKERNEL FWPREP OUT, both programs static arm64 Linux ones.
# OUT is a folder for a Windows PC; START.bat in it does everything.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; repo="$(cd "$here/../.." && pwd)"
ik="$(readlink -f "$1")"; fw="$(readlink -f "$2")"; mkdir -p "$3"; out="$(readlink -f "$3")"
t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT
size="${IPSW_SIZE:-11435790353}"
cp "$here"/{user-data,meta-data,network-config,guest.sh} "$t/"
# cloud-init reads a changed kit only as another instance's.
sed -i "s/kitid/$(date +%s)/" "$t/meta-data"
cp "$ik" "$t/ikernel"; cp "$fw" "$t/fwprep"; echo "$size" > "$t/ipsw-size"
tar -czf "$t/src.tgz" -C "$repo" scripts/test-standard-mode.sh scripts/panel-look.py tools/panel.py
xorriso -as mkisofs -quiet -o "$out/seed.iso" -V cidata -J -r "$t"
echo "$size" > "$out/ipsw-size.txt"
echo ebff2c5b5f11cf3d77fae9e1e3d245548e46b741cfc39d121ba1f1e87f56f854 > "$out/ipsw-sha256.txt"
echo 'https://updates.cdn-apple.com/2026FallFCS/c88fcdd7-5c0b-4f57-81f3-42fc081327fc/iPhone14,7_27.2.1_24B156_Restore.ipsw' > "$out/ipsw-url.txt"
cp "$here"/{START.bat,run.ps1} "$out/"
sed -i 's/$/\r/' "$out/run.ps1"
