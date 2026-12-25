#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later

# Runs inside the emulated arm64 Ubuntu (run.ps1), as root: makes the firmware from the IPSW on the
# second disk and boots iOS once for each set of jobs. What it says goes to the serial port, which is
# results.txt on the PC; the logs go through a second port to logs.txt.
set -u
K=/opt/kit; W=/var/idroid; mkdir -p "$W"
say() { echo "@@ $(date +%H:%M) $*" > /dev/ttyAMA0; }
logs() { { echo "##### $1"; tail -c "${3:-400000}" "$2"; echo; } > /dev/virtio-ports/logs 2>/dev/null; }
end() { say "$1"; sync; sleep 3; poweroff; exit; }
size="$(cat $K/ipsw-size)"
say "started: $(uname -r), $(nproc) CPUs, $(free -g | awk '/Mem:/{print $2}') GB"
if [ ! -f $W/swap ]; then fallocate -l 8G $W/swap && chmod 600 $W/swap && mkswap -q $W/swap; fi
swapon $W/swap 2>/dev/null || say "no swap"
export IKERNEL=$K/ikernel FWPREP=$K/fwprep IDROID_LOCAL_DIR=$W/local
if [ ! -f $W/clean/.done ]; then
  if [ "$(stat -c %s $W/fw.ipsw 2>/dev/null)" != "$size" ]; then say "copying iOS in"; head -c "$size" /dev/vdb > $W/fw.ipsw; fi
  [ "$(stat -c %s $W/fw.ipsw)" = "$size" ] || end "FAILED: the iOS file could not be read"
  # The images are encrypted: fwprep asks Apple for each one's key as it goes.
  keys=wkms-public.apple.com
  for _ in $(seq 60); do timeout 20 bash -c "exec 3<>/dev/tcp/$keys/443" 2>/dev/null && break; sleep 5; done
  timeout 20 bash -c "exec 3<>/dev/tcp/$keys/443" 2>/dev/null || end "FAILED: no internet in the emulator: $(ip -br addr | tr '\n' ';')"
  say "internet works; installing iOS (the long part)"
  rm -rf $W/clean; mkdir -p $W/clean
  ( while sleep 300; do say "still installing: $(tail -c 300 $W/install.log | tr '\r' '\n' | tail -n 1 | cut -c1-120)"; done ) & beat=$!
  $FWPREP install -local-ipsw -firmware $W/clean/firmware -root $W/clean/root -ikernel $IKERNEL < $W/fw.ipsw > $W/install.log 2>&1
  s=$?; kill $beat
  logs install $W/install.log
  [ $s = 0 ] || end "FAILED: iOS did not install: $(tail -n 1 $W/install.log | cut -c1-200)"
  rm -f $W/fw.ipsw; touch $W/clean/.done
fi
limit_s=3600
for c in full:0: ui28:28:ui,noappex shell28:28:shell,noappex core28:28:core,noappex; do
  IFS=: read -r name limit jobs <<< "$c"
  [ ! -f "$W/done-$name" ] || continue
  say "booting iOS: $name (up to $((limit_s / 60)) min)"
  # cp, not rsync: the Data volume has a sparse file of 128 GB, and the guest's modes and owners are xattrs.
  rm -rf $W/local; cp -a --sparse=always $W/clean $W/local 2> $W/copy.log || end "FAILED: copy of the system: $(tail -n 1 $W/copy.log) $(df -h / | tail -n 1)"
  LOG=$W/ikernel-$name.log IDROID_LOOK=3 IDROID_STANDARD_JOBS=$jobs $K/src/scripts/test-standard-mode.sh "$limit" $limit_s > $W/boot-$name.txt 2>&1 \
    && r=PASSED || r=FAILED
  say "RESULT $name: $r. $(grep -aE '^(Home Screen|no Home|limit |ended for|picture:|launchd ended|no picture)' $W/boot-$name.txt | tr '\n' ';')"
  logs "boot-$name" $W/boot-$name.txt; logs "ikernel-$name" $W/ikernel-$name.log
  # What the emulation takes for a boot without a limit says how long to wait for the others.
  home=$(sed -n 's/^Home Screen after \([0-9]*\) s$/\1/p' $W/boot-$name.txt)
  [ "$name" != full ] || [ -z "$home" ] || limit_s=$((home * 3 > 1200 ? home * 3 : 1200))
  touch "$W/done-$name"
done
rm -rf $W/local; fstrim / 2>/dev/null
end "ALL DONE"
