#!/bin/bash
# SPDX-License-Identifier: MIT
#
# sysmmu-i1.sh: WS-I step 1 (device/r0s/audio/PLAN.md, SPEC S9): why RDMA0
# never fetches from DRAM (runs 2057/2106: STATUS 0x80000000, STATUS_ADD =
# BUF_STR >> 4, no fault). Reads the audio SysMMU (sysmmu_d_aud,
# 0x18d50000) once the AUD domain is on, then puts it in bypass (mode=1)
# or enables it with a static identity map of 0x80000000-0xffffffff
# (mode=2), each followed by A2's s6 rerun.
#
# Runs on the phone as root, one stage per call, `dmesg -w` streamed to the
# laptop first, the phone above 50 % on the charger, the user nearby:
#
#   tools/phone-ssh 'STAGE=pre bash -s' < device/r0s/audio/tests/sysmmu-i1.sh
#
# Needs: a kernel with CONFIG_EXYNOS2200_SYSMMU_AUD=m (module
# exynos2200-sysmmu-aud; never loaded at boot, it has no module alias),
# the exynos2200-r0s-audio DTB (sysmmu_d_aud okay, samsung,masters =
# <&abox>), snd-soc-abox-lite and -tone as for abox-a2.sh, the amplifiers
# NOT loaded (snd_soc_cs35l41 absent: s6 then checks the data path only),
# WS-P's exynos2200-audtest not loaded.
#
# Stages, in order, one per call:
#   pre        read-only: modules, DT status, nothing loaded that conflicts
#   dump       mode=0 (reads only): load the SysMMU module read-only, then
#              tone stop_after=1 (ABOX enable, buffer; no DMA). The SysMMU
#              is dumped at power on ("state at power on") and again
#              ~1 s after the tone module is gone ("state before power
#              off"). No write to the SysMMU; its two clock gates are
#              enabled.
#   bypass     mode=1: reload the module; at the next power on it clears
#              CTRL.ENABLE/CTRL.BLOCK if set (one write, logged), then
#              tone stop_after=1 to see it happen. Then run A2's s6:
#                tools/phone-ssh 'STAGE=s6 SOUND=yes EXTRA="diag=1" bash -s' \
#                    < device/r0s/audio/tests/abox-a2.sh
#              and STAGE=result here.
#   translate  mode=2: only in a fresh boot (or after a passed bypass s6):
#              the vendor's __sysmmu_enable() with the static table; tone
#              stop_after=1; then A2's s6 as above and STAGE=result.
#   fault      mode=3, only in a fresh boot: as translate, but the table is
#              empty, so RDMA0's first fetch must fault on SPI 77. Then A2's
#              s6 as above and STAGE=result. A "fault: ... PAGE FAULT,
#              FAULT_VA 0xd1040000" line: the request reaches the SysMMU and
#              the blocker is behind it (S2MPU AUD or the NoC). No fault
#              line and INT_STATUS 0 in the dump before power off: the
#              request never leaves the ABOX.
#   window     mode=4, only in a fresh boot: as translate, but IOVA
#              0x91000000..0x91ffffff (stock IOVA_RDMA_BUFFER(0..15)) is
#              unmapped until the tone module maps its 1 MiB buffer there
#              (iova_window=1). tone stop_after=1 shows the enable; then:
#                tools/phone-ssh 'STAGE=s6 SOUND=yes EXTRA="diag=1 iova_window=1" bash -s' \
#                    < device/r0s/audio/tests/abox-a2.sh
#              and STAGE=result. Expected: "iova_window: buffer physical
#              0x..., IOVA 0x91000000", "map_window: IOVA 0x91000000..",
#              STATUS_ADD 0x89100000 (bit 31 | 0x91000000 >> 4) and either
#              the position advancing (the ABOX only forwards its DRAM
#              window) or a SysMMU fault / TLB entry for VPN 0x91000.
#   result     greps the SysMMU lines (dumps, writes, faults) since the
#              last stage
#   unload     rmmod the tone, the core and the SysMMU module
#
# Optional: TRACE=<ms> sets the module's trace_delay_ms (each SysMMU access
# announced "about to ..." and delayed), for a hang.
#
# Expected (pass) lines:
#   dump       "audio SysMMU at 0x0000000018d50000, mode 0 (read only), 2 clocks, qos 15, 5 TLB properties"
#              "supplier of 18c50000.abox"
#              "AUD domain on: resume, mode 0", "SysMMU <maj>.<min>.<rev>, ..."
#              read lines for VERSION, CAPA0, CAPA1, CTRL, CFG, STATUS,
#              FLPT_BASE, CTRL_VM0, CFG_VM0, INT_STATUS
#              "at power on: CTRL ENABLE x BLOCK y ... -> <verdict>"
#              (the finding: BLOCKING / translating / bypass)
#              "state before power off" with the same reads, "suspended"
#   bypass     "write 0x18d50000 CTRL = ..." with bits 1:0 clear, or "nothing
#              written" (then bypass is not the answer: go to translate)
#   translate  "page table 0x...: entries 0x800..0xfff = (pa >> 4) | 2",
#              the write sequence CTRL(+BLOCK), CFG, TLB_*, CFG, FLPT_BASE,
#              ALL_INV, CTRL(+ENABLE), CTRL_VM, then "translate: enabled"
#   s6 (A2)    position advancing, "<47500..48500> frames/s"
#   result     (modes 2/3) "state before power off" with INT_STATUS,
#              FAULT_VA_VM0, FAULT_TRANS_INFO, then "TLB dump: <n> valid
#              entries" and "SBB dump": in mode 2 a TLB entry with VPN
#              near 0x000d1040 means RDMA0's request was translated
#
# Stop condition (any of): no new dmesg line for 10 s after a stage started
# (a hang: hold the power key, capture pstore with r0s-cycle.sh, report the
# last "about to" / "read" / "write" line, rerun with TRACE=200); a
# "fault:" line from exynos2200-sysmmu-aud outside mode 3 (in mode 3 it is
# the expected finding; the driver masks SPI 77 after 8); an SError, "Internal error" or
# an S2MPU fault line; the A2 stop conditions on s6. A stalled RDMA0
# survives until reboot (~/omamobile-kernel/r0s-restart.sh): reboot before
# the next s6.
#
# Risk: dump only reads (plus two CMU_AUD gate enables); bypass writes CTRL
# once (bypass was never selected by the vendor: inferred from mainline
# exynos-iommu.c); translate makes the SysMMU fetch a page table from DRAM
# and translate the ABOX's traffic. A wrong table or an S2MPU that refuses
# the page-table walk shows as a SysMMU fault (logged, cleared, the master
# stalls) or as a silent stall again, not as an AP hang (inferred).

set -u
STAGE=${STAGE:-pre}
MOD=exynos2200-sysmmu-aud
MODP=/sys/module/exynos2200_sysmmu_aud/parameters
CORE=snd-soc-abox-lite
TONE=snd-soc-abox-lite-tone

say() { printf '%s\n' "$*"; }
die() { printf 'STOP: %s\n' "$*"; exit 1; }
mark() { echo "sysmmu-i1: $*" > /dev/kmsg; say "== $*"; }

dt_status() {
	local f
	f=$(find /proc/device-tree/ -maxdepth 4 -path "*$1/status" 2>/dev/null | head -n 1)
	[ -n "$f" ] && tr -d '\0' < "$f" || echo "missing ($1)"
}

since_mark() {
	dmesg | awk -v m="sysmmu-i1: $1" 'index($0, m) {p = 1; n = ""} p {n = n $0 "\n"} END {printf "%s", n}'
}

check_dmesg() {
	local bad
	bad=$(dmesg | grep -E 'sysmmu-aud|18d50000|abox|s2mpu|S2MPU' |
		grep -E 'Internal error|SError|enable failed|stage [0-9]: -[0-9]|clocks: -')
	[ -z "$bad" ] || { say "$bad"; return 1; }
}

load_sysmmu() {
	local m=$1
	lsmod | grep -qE '^snd_soc_abox_lite_tone' && rmmod snd_soc_abox_lite_tone
	if lsmod | grep -qE '^exynos2200_sysmmu_aud'; then
		say "waiting 2 s for the ABOX to go idle, then reloading $MOD"
		sleep 2
		rmmod exynos2200_sysmmu_aud || die "rmmod $MOD"
	fi
	mark "modprobe $MOD mode=$m trace_delay_ms=${TRACE:-0}"
	modprobe $MOD mode="$m" trace_delay_ms="${TRACE:-0}" || die "modprobe $MOD"
	[ "$(cat $MODP/mode)" = "$m" ] || die "mode is $(cat $MODP/mode), not $m"
	lsmod | grep -qE '^snd_soc_abox_lite ' || {
		modprobe $CORE || die "modprobe $CORE"
	}
}

tone_s1() {
	mark "modprobe $TONE stop_after=1"
	modprobe $TONE stop_after=1
	sleep 1
	rmmod snd_soc_abox_lite_tone
	# the ABOX autosuspends 1 s after its last user: the second dump
	sleep 2
	since_mark "modprobe $MOD"
	check_dmesg || die "error lines above"
}

case $STAGE in
pre)
	mark "I1 pre: read-only checks"
	say "sysmmu_d_aud: $(dt_status iommu@18d50000)"
	say "abox: $(dt_status abox@18c50000)"
	m=$(find /proc/device-tree/ -maxdepth 4 -path '*iommu@18d50000/samsung,masters' 2>/dev/null | head -n 1)
	[ -n "$m" ] && say "samsung,masters present" || say "WARN: no samsung,masters: old DTB?"
	modinfo -n $MOD >/dev/null 2>&1 || die "$MOD not installed"
	modinfo -n $CORE >/dev/null 2>&1 || die "$CORE not installed"
	modinfo -n $TONE >/dev/null 2>&1 || die "$TONE not installed"
	lsmod | grep -E '^exynos2200_audtest' && die "WS-P's audtest is loaded: rmmod it first"
	lsmod | grep -E '^snd_soc_cs35l41' && say "WARN: the amplifiers are loaded; this run wants them absent"
	lsmod | grep -E '^exynos2200_sysmmu_aud' && say "NOTE: $MOD already loaded (mode $(cat $MODP/mode))"
	if dmesg | grep -q 'RDMA0 disable timeout'; then
		say "NOTE: RDMA0 stalled earlier in this boot: reboot before any s6"
	fi
	dmesg | grep -E 'S2MPU.*(aud|domain number 1)' | tail -n 3
	;;
dump)
	load_sysmmu 0
	tone_s1
	say "Finding: the 'at power on: CTRL ...' line above"
	;;
bypass)
	load_sysmmu 1
	tone_s1
	say "Now: STAGE=s6 SOUND=yes EXTRA=\"diag=1\" with abox-a2.sh, then STAGE=result here"
	;;
translate|fault|window)
	if dmesg | grep -q 'RDMA0 disable timeout'; then
		die "RDMA0 stalled earlier in this boot: reboot (r0s-restart.sh) first"
	fi
	case $STAGE in
	fault) load_sysmmu 3 ;;
	window) load_sysmmu 4 ;;
	*) load_sysmmu 2 ;;
	esac
	tone_s1
	if [ "$STAGE" = window ]; then
		say "Now: STAGE=s6 SOUND=yes EXTRA=\"diag=1 iova_window=1\" with abox-a2.sh, then STAGE=result here"
	else
		say "Now: STAGE=s6 SOUND=yes EXTRA=\"diag=1\" with abox-a2.sh, then STAGE=result here"
	fi
	;;
result)
	mark "I1 result"
	# a stalled RDMA0 never lets the ABOX suspend before the tone module
	# is gone: give the 1 s autosuspend time, then show the last dump
	sleep 2
	dmesg | grep -E 'exynos2200-sysmmu-aud|sysmmu-i1:|abox-a2:|frames/s|STATUS_ADD|iova_window|S2MPU' | tail -n 120
	if dmesg | grep -q 'exynos2200-sysmmu-aud.*fault:'; then
		say "SysMMU fault seen: the request reaches the SysMMU (see FAULT_VA)"
	fi
	check_dmesg || say "(error lines above; expected in mode 3)"
	;;
unload)
	mark "I1 unload"
	rmmod snd_soc_abox_lite_tone 2>/dev/null
	rmmod snd_soc_abox_lite 2>/dev/null
	sleep 2
	rmmod exynos2200_sysmmu_aud 2>/dev/null
	lsmod | grep -E '^(snd_soc_abox_lite|exynos2200_sysmmu_aud)' && say "WARN: still loaded"
	dmesg | grep -E 'exynos2200-sysmmu-aud' | tail -n 5
	;;
*) die "unknown STAGE=$STAGE" ;;
esac
