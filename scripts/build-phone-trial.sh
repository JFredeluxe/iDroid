#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later

# Puts tools/phonetrial into an APK that is built already, for tries on a phone. No NDK needed.
#   scripts/build-phone-trial.sh IN.apk OUT.apk KEYSTORE   (its password in the file KEYSTORE.pass)
# Only for a phone of your own: a build you hand on needs a name of its own (TRADEMARKS.md).
set -euo pipefail
cd "$(dirname "$0")/.."
in="$(readlink -f "$1")"; out="$(readlink -m "$2")"; key="$(readlink -f "$3")"
t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT
mkdir -p "$t/src" "$t/lib/arm64-v8a"
cp tools/phonetrial/{main.go,go.mod,go.sum} "$t/src/"
cp tools/fwprep/standard.go tools/fwprep/standard_jobs.go "$t/src/"
(cd "$t/src" && GOFLAGS=-mod=mod CGO_ENABLED=0 GOOS=android GOARCH=arm64 go build -trimpath -ldflags='-s -w' -o "$t/lib/arm64-v8a/libfwprep.so" .)
unzip -p "$in" lib/arm64-v8a/libfwprep.so > "$t/lib/arm64-v8a/libfwprep0.so"
cp "$in" "$t/a.apk"
zip -q -d "$t/a.apk" 'META-INF/*' lib/arm64-v8a/libfwprep.so
(cd "$t" && zip -q a.apk lib/arm64-v8a/libfwprep.so lib/arm64-v8a/libfwprep0.so)
zipalign -f -p 4 "$t/a.apk" "$t/b.apk"
apksigner sign --ks "$key" --ks-pass "file:$key.pass" --out "$out" "$t/b.apk"
apksigner verify "$out"
