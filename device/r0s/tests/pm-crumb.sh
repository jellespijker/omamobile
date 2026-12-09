#!/bin/bash
# SPDX-License-Identifier: MIT
# r0s: find a reset-proof register for the PM breadcrumbs, and decode one
# (device/r0s/SUSPEND.md, section 12). Runs on the phone as root.
#
#   pm-crumb.sh read                 print the PMU INFORM block (0x15860800..)
#   pm-crumb.sh mark OFF [OFF...]    write 0xC0DE00<OFF> to those PMU offsets
#                                    (only 0x800-0x87c, never 0x80c/0x810)
#   pm-crumb.sh check OFF [OFF...]   after a reboot: which marks survived
#   pm-crumb.sh decode [VALUE]       decode a crumb (default: the one the
#                                    kernel logged at boot, crumb_last)
set -euo pipefail

PMU=0x15860000

devmem() {	# devmem OFFSET [VALUE]
  python3 - "$PMU" "$@" <<'EOF'
import mmap, os, struct, sys
base = int(sys.argv[1], 0); off = int(sys.argv[2], 0)
fd = os.open("/dev/mem", os.O_RDWR | os.O_SYNC)
m = mmap.mmap(fd, 4096, mmap.MAP_SHARED, mmap.PROT_READ | mmap.PROT_WRITE, offset=base)
if len(sys.argv) > 3:
    struct.pack_into("<I", m, off, int(sys.argv[3], 0))
print("%#010x" % struct.unpack_from("<I", m, off)[0])
EOF
}

allowed() {
  local o=$(( $1 ))
  (( o >= 0x800 && o <= 0x87c && o % 4 == 0 && o != 0x80c && o != 0x810 ))
}

case ${1:-} in
  read)
    for ((o = 0x800; o <= 0x87c; o += 4)); do printf '%#06x %s\n' $o "$(devmem $o)"; done ;;
  mark)
    shift
    for o in "$@"; do
      allowed "$o" || { echo "refusing $o (0x800-0x87c only, not 0x80c/0x810)"; exit 1; }
      [[ $(devmem "$o") == 0x00000000 ]] || { echo "$o is not 0 now: in use, skipped"; continue; }
      printf '%s <- %s\n' "$o" "$(devmem "$o" $(( 0xC0DE0000 | ($o & 0xffff) )))"
    done
    sync ;;
  check)
    shift
    for o in "$@"; do
      v=$(devmem "$o")
      want=$(printf '%#010x' $(( 0xC0DE0000 | ($o & 0xffff) )))
      [[ $v == "$want" ]] && echo "$o KEPT ($v)" || echo "$o lost ($v)"
    done ;;
  decode)
    v=${2:-$(cat /sys/module/pm/parameters/crumb_last 2>/dev/null || echo 0)}
    v=$(( v )); code=$(( v >> 24 )); hash=$(( v & 0xffffff ))
    # bit 31: the suspend watchdog (suspend.hang_reset_s) reset the phone
    wd=""; if (( code & 0x80 )); then wd=" [reset by the suspend watchdog: timers still ran]"; code=$(( code & 0x7f )); fi
    case $(( code & 0xf0 )) in
      16) ph="dpm_suspend" ;; 32) ph="suspend_late" ;; 48) ph="suspend_noirq" ;;
      64) ph="resume_noirq" ;; 80) ph="resume_early" ;; 96) ph="resume" ;;
      112) ph="step" ;; *) ph="none" ;;
    esac
    case $code in
      113) st="before wake IRQ arming" ;; 114) st="in suspend_device_irqs()" ;;
      115) st="noirq device callbacks starting" ;; 116) st="in resume_device_irqs()" ;;
      117) st="disarming wake IRQs" ;; 118) st="resume_noirq done" ;;
      119) st="in the TEST_PLATFORM delay" ;; 120) st="after the TEST_PLATFORM delay" ;;
      121) st="in s2idle_loop()" ;; 122) st="after s2idle_loop()" ;; 123) st="starting resume_noirq" ;;
      *) case $(( code & 0xf )) in 1) st="calling (stuck inside)" ;; 2) st="returned" ;; *) st="" ;; esac ;;
    esac
    printf 'value %#010x: %s, %s, device hash %06x%s\n' $v "$ph" "$st" $hash "$wd"
    if (( hash )); then
      find /sys/devices -name uevent -printf '%h\n' 2>/dev/null | python3 -c '
import sys, os, zlib
h = int(sys.argv[1], 0)
seen = set()
for p in sys.stdin:
    p = p.strip(); n = os.path.basename(p)
    if n in seen: continue
    seen.add(n)
    if zlib.crc32(n.encode()) & 0xffffff == h:
        print("  device:", n, "(" + p + ")")
' "$hash"
    fi ;;
  *) sed -n '2,12p' "$0"; exit 2 ;;
esac
