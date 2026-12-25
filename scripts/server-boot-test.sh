#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later

# standard-mode-boot.yml's boots, one after another, on an arm64 Ubuntu 24.04 server of your own (12 GB
# of memory, 100 GB of disk). It builds ikernel there with GCC, as the Dockerfile does, and makes the
# firmware from Apple's servers. Runs in the background: closing the terminal does not stop it.
#   bash server-boot-test.sh          start it, or show how far it is if it runs or has run
#   bash server-boot-test.sh again    get the newest source and boot again
set -u
W="$HOME/idroid-test"
SELF="$(readlink -f "$0")"
BRANCH=standard-mode
IPSW_URL=https://updates.cdn-apple.com/2026FallFCS/c88fcdd7-5c0b-4f57-81f3-42fc081327fc/iPhone14,7_27.2.1_24B156_Restore.ipsw
# name, places (0: no limit), jobs (tools/fwprep/standard_jobs.go)
CASES="full:0: ui28:28:ui,noappex shell28:28:shell core28:28:core shell200:200:shell ui200:200:ui"

show() {
  if [ -f "$W/pid" ] && kill -0 "$(cat "$W/pid")" 2>/dev/null; then echo "RUNNING. Now: $(tail -n 1 "$W/steps")"
  else echo "NOT RUNNING. Last: $(tail -n 1 "$W/steps" 2>/dev/null)"; fi
  [ ! -f "$W/results" ] || cat "$W/results"
}

work() {
  exec > "$W/log" 2>&1
  step() { echo "$(date +%H:%M) $*" | tee -a "$W/steps"; }
  die() { step "FAILED: $*"; tail -n 25 "$W/log" >> "$W/results"; exit 1; }
  : > "$W/steps"; : > "$W/results"
  [ "$(uname -m)" = aarch64 ] || die "this server is $(uname -m), not ARM"
  step "installing tools"
  sudo cloud-init status --wait >/dev/null 2>&1
  sudo apt-get -o DPkg::Lock::Timeout=600 update -q || die "apt update"
  sudo DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 install -y -q git cmake ninja-build \
    g++ aria2 patch zlib1g-dev python3 curl || die "apt install"
  if [ ! -x "$W/go/bin/go" ]; then
    v=$(curl -fsSL 'https://go.dev/VERSION?m=text' | head -1) && curl -fsSL "https://go.dev/dl/$v.linux-arm64.tar.gz" | tar -xz -C "$W" || die "Go"
  fi
  export PATH="$W/go/bin:$PATH"
  step "getting the source"
  if [ -d "$W/src/.git" ]; then
    git -C "$W/src" fetch -q --depth=1 origin "$BRANCH" && git -C "$W/src" reset -q --hard FETCH_HEAD || die "source"
  else
    git clone -q --depth=1 -b "$BRANCH" https://github.com/JFredeluxe/iDroid.git "$W/src" || die "source"
  fi
  cd "$W/src" || die "source"
  step "building"
  cmake -S . -B build/linux -G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo && cmake --build build/linux || die "ikernel"
  scripts/build-fwprep.sh host || die "fwprep"
  export IKERNEL="$W/src/build/linux/ikernel" IDROID_LOCAL_DIR="$W/local"
  if [ ! -f "$W/clean/.done" ]; then
    step "downloading iOS (10 GB)"
    mkdir -p "$W/fw"
    aria2c -c -x 8 -s 8 -k 16M --file-allocation=none --console-log-level=warn --summary-interval=0 \
      -d "$W/fw" -o fw.ipsw "$IPSW_URL" || die "iOS download"
    step "installing iOS"
    rm -rf "$W/clean"; mkdir -p "$W/clean"
    build/host/fwprep install -local-ipsw -firmware "$W/clean/firmware" -root "$W/clean/root" -ikernel "$IKERNEL" \
      < "$W/fw/fw.ipsw" > "$W/install.log" 2>&1 || { tail -n 15 "$W/install.log"; die "iOS install"; }
    rm -rf "$W/fw"; touch "$W/clean/.done"
  fi
  uname -r; grep -m1 Features /proc/cpuinfo; free -g
  for c in $CASES; do
    IFS=: read -r name limit jobs <<< "$c"
    step "booting: $name"
    # Every boot from the same untouched system.
    # cp, not rsync: the Data volume has a sparse file of 128 GB, and the guest's modes and owners are xattrs.
    rm -rf "$W/local"; cp -a --sparse=always "$W/clean" "$W/local" || die "copy of the system"
    LOG="$W/ikernel-$name.log" IDROID_STANDARD_JOBS="$jobs" scripts/test-standard-mode.sh "$limit" 900 > "$W/boot-$name.txt" 2>&1
    s=$?
    { echo "== $name (limit $limit): $([ $s = 0 ] && echo PASSED || echo FAILED)"
      grep -aE '^(Home Screen|no Home|limit |ended for|picture:|launchd ended|no picture)' "$W/boot-$name.txt"; } >> "$W/results"
  done
  step "ALL DONE"
}

mkdir -p "$W"
case "${1:-}" in
  --work) work ;;
  again) [ ! -f "$W/pid" ] || ! kill -0 "$(cat "$W/pid")" 2>/dev/null || { show; exit 0; }
         rm -f "$W/pid" ;;&
  again|'')
    if [ -f "$W/pid" ]; then show; exit 0; fi
    setsid nohup bash "$SELF" --work > /dev/null 2>&1 < /dev/null &
    echo $! > "$W/pid"
    echo "Started. Run the same command again to see how far it is." ;;
esac
