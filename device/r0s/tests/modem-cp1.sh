#!/bin/sh
# SPDX-License-Identifier: MIT
# r0s modem (CP, Shannon 5133AP) boot test runner, device/r0s/MODEM.md
# section 4. Runs on the phone as root, POSIX sh. Needs the modem/cp1 kernel
# (exynos2200-cp module) and the exynos2200-r0s-modem DTB.
#
#   modem-cp1.sh check        read-only: kernel, DT node, module, partitions
#                             read-only, no modem stack, charger, free RAM
#   modem-cp1.sh prep         copy the radio partition and efs nv_data.bin
#                             (read-only, debugfs -c) into /run/r0s-modem
#                             (tmpfs, 0700); point the firmware loader there
#   modem-cp1.sh load-module  modprobe exynos2200-cp (touches no hardware)
#   modem-cp1.sh stage NAME   NAME = power | load | auth | release | online
#                             (each runs the earlier ones first)
#   modem-cp1.sh status       driver status + the CP boot log's safe lines
#   modem-cp1.sh wipe         remove /run/r0s-modem (the NV copy)
#
# Privacy: /run/r0s-modem holds the phone's NV (identity data) and the CP
# boot log holds the chip's lot ID. Neither is ever printed, copied off the
# phone or committed; "status" greps only fixed, identifier-free lines.
set -u

R=/run/r0s-modem
D=/sys/devices/platform/soc@0/15940000.modem
log() { echo "modem-cp1: $*"; echo "modem-cp1: $*" > /dev/kmsg 2>/dev/null; }

part() {	# kernel name of the partition labelled $1
  f=$(grep -lx "PARTNAME=$1" /sys/class/block/*/uevent 2>/dev/null | head -1)
  [ -n "$f" ] && basename "$(dirname "$f")"
}

devdir() {
  for d in /sys/bus/platform/devices/*.modem; do
    [ -e "$d/stage" ] && { echo "$d"; return 0; }
  done
  [ -e "$D/stage" ] && { echo "$D"; return 0; }
  return 1
}

case "${1:-}" in
check)
  ok=0
  echo "kernel $(uname -r)"
  grep -qa "samsung,exynos2200-cp" /proc/device-tree/soc@0/modem@15940000/compatible 2>/dev/null \
    && echo "DT node: ok" || { echo "DT node: MISSING (boot the -modem DTB)"; ok=1; }
  modinfo exynos2200-cp >/dev/null 2>&1 && echo "module: present" \
    || { echo "module: MISSING"; ok=1; }
  a=$(modinfo -F alias exynos2200-cp 2>/dev/null)
  [ -z "$a" ] && echo "module alias: none (never autoloads)" || { echo "module alias: $a (UNEXPECTED)"; ok=1; }
  lsmod | grep -q '^exynos2200_cp ' && echo "module: already loaded"
  for p in efs sec_efs cpefs radio persistent; do
    d=$(part $p)
    if [ -z "$d" ]; then echo "partition $p: not found"; continue; fi
    ro=$(cat /sys/class/block/$d/ro)
    m=$(grep -c "^/dev/$d " /proc/mounts)
    echo "partition $p: /dev/$d ro=$ro mounted=$m"
    [ "$ro" = 1 ] && [ "$m" = 0 ] || ok=1
  done
  pgrep -l 'cbd|rild|rfsd' && { echo "a modem daemon runs: STOP"; ok=1; }
  B=/sys/class/power_supply
  for s in $B/*; do [ -r $s/online ] && [ "$(cat $s/online)" = 1 ] && echo "supply online: ${s##*/}"; done
  echo "battery $(cat $B/max170xx_battery/capacity 2>/dev/null)%"
  echo "MemAvailable $(awk '/MemAvailable/{print $2}' /proc/meminfo) kB (need > 400000)"
  grep -E 'cp-rmem|cp_rmem' /proc/iomem >/dev/null 2>&1 && grep -iE 'cp' /proc/iomem | head -3
  dmesg | grep -cE 'ufshcd.*(err|fatal)|SBFES' | sed 's/^/UFS error lines this boot: /'
  [ $ok = 0 ] && echo "CHECK PASS" || echo "CHECK FAIL"
  exit $ok
  ;;
prep)
  set -e
  mkdir -p $R; chmod 700 $R
  r=$(part radio); e=$(part efs)
  [ "$(cat /sys/class/block/$r/ro)" = 1 ] && [ "$(cat /sys/class/block/$e/ro)" = 1 ]
  # radio: the stock TOC image, 80 MiB partition, read with O_DIRECT
  dd if=/dev/$r of=$R/modem.bin bs=1M iflag=direct status=none
  # efs: one file out of the ext4 image, catastrophic (read-only) mode
  debugfs -c -R "dump /nv_data.bin $R/nv_data.bin" /dev/$e >/dev/null 2>&1
  chmod 600 $R/modem.bin $R/nv_data.bin
  [ "$(stat -c %s $R/nv_data.bin)" = 1048576 ] || { log "nv_data.bin is not 1 MiB"; exit 1; }
  head -c 4 $R/modem.bin | grep -q TOC || { log "radio image has no TOC"; exit 1; }
  printf %s /run > /sys/module/firmware_class/parameters/path
  log "prep: $R/modem.bin ($(stat -c %s $R/modem.bin) bytes) and nv_data.bin (1 MiB) ready; firmware path /run"
  ;;
load-module)
  modprobe exynos2200-cp && log "module loaded" && dmesg | grep exynos2200-cp | tail -2
  ;;
stage)
  d=$(devdir) || { log "no exynos2200-cp device"; exit 1; }
  log "stage ${2:?NAME} (now $(cat $d/stage))"
  if echo "$2" > $d/stage; then log "stage $2: ok"; else log "stage $2: FAILED"; fi
  cat $d/status
  ;;
status)
  d=$(devdir) || { log "no exynos2200-cp device"; exit 1; }
  cat $d/status
  echo "-- CP boot log, fixed lines only"
  tr -c '[:print:]\n' '\n' < $d/cp_bootlog 2>/dev/null \
    | grep -aoE 'Mode=[0-9A-F]+|#Boot_SIPC|Ready => FIN|^Run$|nvStatus [0-9]+|Un_compress ok|UpTimer Init: Complete|SSS SB complete' \
    | sort | uniq -c
  echo "-- kernel"
  dmesg | grep -E 'exynos2200-cp' | tail -30
  grep -E 'cp_mbox_irq_0|cp_wdt' /proc/interrupts
  ;;
wipe)
  rm -f $R/nv_data.bin $R/modem.bin; rmdir $R 2>/dev/null
  printf '' > /sys/module/firmware_class/parameters/path
  log "wiped $R; firmware path reset"
  ;;
*)
  sed -n '3,20p' "$0"; exit 2
  ;;
esac
