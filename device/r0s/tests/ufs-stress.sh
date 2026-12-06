#!/bin/bash
# SPDX-License-Identifier: MIT
#
# ufs-stress.sh: reproduce the UFS "system bus fatal error" (IS.SBFES,
# saved_err 0x20000) without risking the root filesystem.
#
# The resets so far came with buffered I/O spread over a large page cache
# (pacman -Qkk, pacman -Syu, a big write, a six-job build), while 48 GB of
# O_DIRECT reads into one reused buffer were clean. So the stages below vary
# WHERE in physical memory the UFS host writes the data, using only reads:
#
#   pre    read-only facts: kernel and ufs_exynos parameters, the probe lines
#          (DMA mask, coherency, sysreg 0x700), memory zones and swiotlb,
#          the PMU reset status of the previous reset, pstore, battery
#   low    ufs-exynos-dmatest: buffers below 4 GiB (ZONE_DMA), sorted by
#          address, two passes (second in reverse order, checksums compared)
#   high   the same with buffers at or above 4 GiB
#   mixed  buffers anywhere, plus a buffered and an O_DIRECT dd of the same
#          partition running at once (page cache all over RAM, deep queue)
#   split  the low zone in four physical ranges, one dmatest each, swept to
#          the end; the summary gives host fatal errors per 16 MiB
#   mif    read-only: the MIF PLL registers (rate) and the clk_acpm floors
#   cache  page cache only: drop caches, then buffered reads of the whole
#          source partition, twice (what pacman -Qkk does to the page cache)
#   all    pre, low, high, mixed, cache; stops at the first failure
#
# Source: the stock `super` partition, found by PARTNAME in
# /sys/class/block/*/uevent, or SRC=/dev/sdXN (unused by Linux; read-only through
# the omamobile ufs-ro guard). The script refuses a source that is writable,
# mounted, or the root's device. Nothing is written to the UFS on purpose:
# logs go to /run (tmpfs), journald is moved to /run for the run
# (journalctl --relinquish-var; flushed back at exit). Other programs can
# still write: run it over SSH with the desktop idle.
#
# Kernel: branch ufs/fix (CONFIG_SCSI_UFS_EXYNOS_DMATEST=m). Parameters on
# the kernel command line select the candidate fixes (see the report):
#   ufs_exynos.dma_bits=32    DMA below 4 GiB only (swiotlb bounces the rest)
#   ufs_exynos.coherent=0     non-coherent DMA, IOCC sysreg bits cleared
#   ufs_exynos.wlu=0          no AXI WriteLineUnique
#   ufs_exynos.sbfes_panic=1  panic after the first SBFES dump (pstore test)
#
# Run as root on the phone, with `dmesg -w` streamed to the laptop first and
# the phone on the charger (stage results are also in /run/ufs-stress):
#
#   tools/phone-ssh 'STAGE=pre bash -s' < device/r0s/tests/ufs-stress.sh
#   tools/phone-ssh 'STAGE=low bash -s' < device/r0s/tests/ufs-stress.sh
#
# Variables: STAGE (pre), PARTNAME (super) or SRC, PHYS_MIN/PHYS_MAX (buffer
# range for low/high/mixed), STOP_ON_ERROR (1), MB (buffer
# MiB per dmatest run; default per stage), PASSES (2), SECONDS_MIXED (300),
# CACHE_ROUNDS (2), RST_STAT=0 to skip the PMU read.

set -u
STAGE=${STAGE:-pre}
PARTNAME=${PARTNAME:-super}
SRC=${SRC:-}
PASSES=${PASSES:-2}
SECONDS_MIXED=${SECONDS_MIXED:-300}
CACHE_ROUNDS=${CACHE_ROUNDS:-2}
RST_STAT=${RST_STAT:-1}
OUT=/run/ufs-stress
TS=$(date +%Y%m%d-%H%M%S)
LOG=$OUT/$STAGE-$TS.log
DMESG_MARK=""

mkdir -p "$OUT"
exec > >(tee -a "$LOG") 2>&1

say() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*"; }
die() { say "ABORT: $*"; exit 2; }

[ "$(id -u)" = 0 ] || die "run as root"

# Kernel log lines that mean the stage failed
BAD_RE='SBFES|saved_err|ufshcd_err_handler|eh_fatal|S2MPU .*fault|ufs-dmatest: .*(FAIL|ERROR|MISMATCH)|I/O error|SError|Internal error|Oops'

dmesg_mark() {
	DMESG_MARK=$(dmesg | tail -n 1 | sed -n 's/^\[ *\([0-9.]*\)\].*/\1/p')
}

# Kernel lines since the last mark
dmesg_since() {
	dmesg | awk -v m="${DMESG_MARK:-0}" '
		{ t = $0; sub(/^\[ */, "", t); sub(/\].*/, "", t) }
		(t + 0) > (m + 0)'
}

check_dmesg() {
	local hits
	hits=$(dmesg_since | grep -E "$BAD_RE")
	if [ -n "$hits" ]; then
		say "FAIL: kernel reported:"
		printf '%s\n' "$hits" | head -n 80
		return 1
	fi
	return 0
}

# --- safety -----------------------------------------------------------------

# The phone has no /dev/disk/by-partlabel: find PARTNAME in the uevents
resolve_source() {
	local u name
	[ -n "$SRC" ] && return 0
	for u in /sys/class/block/*/uevent; do
		name=$(sed -n 's/^PARTNAME=//p' "$u")
		if [ "$name" = "$PARTNAME" ]; then
			SRC=/dev/$(sed -n 's/^DEVNAME=//p' "$u")
			return 0
		fi
	done
	die "no partition named $PARTNAME"
}

check_source() {
	local dev root_src root_disk src_disk
	resolve_source
	[ -b "$SRC" ] || die "$SRC is not a block device"
	dev=$(readlink -f "$SRC")
	[ "$(blockdev --getro "$dev")" = 1 ] ||
		die "$dev is writable; this test only runs on a read-only source"
	if findmnt -rn -S "$dev" >/dev/null 2>&1; then
		die "$dev is mounted"
	fi
	root_src=$(findmnt -rn -o SOURCE /)
	[ "$(readlink -f "$root_src")" != "$dev" ] || die "$dev is the root"
	src_disk=$(lsblk -no PKNAME "$dev" 2>/dev/null)
	root_disk=$(lsblk -no PKNAME "$(readlink -f "$root_src")" 2>/dev/null)
	say "source $SRC -> $dev ($(blockdev --getsize64 "$dev") bytes, read-only; disk $src_disk; root on $root_disk)"
}

JOURNAL_MOVED=0
prepare_io() {
	check_source
	battery
	sync
	if command -v journalctl >/dev/null &&
	   journalctl --relinquish-var >/dev/null 2>&1; then
		JOURNAL_MOVED=1
		say "journald writes to /run for this run"
	fi
	sync
	echo 3 > /proc/sys/vm/drop_caches
	dmesg_mark
}

cleanup() {
	local j
	for j in $(jobs -p); do kill "$j" 2>/dev/null; done
	if [ "$JOURNAL_MOVED" = 1 ]; then
		journalctl --flush >/dev/null 2>&1
	fi
	say "log: $LOG"
}
trap cleanup EXIT

# --- facts ------------------------------------------------------------------

battery() {
	local b
	for b in /sys/class/power_supply/*; do
		[ -r "$b/capacity" ] || continue
		say "power: $(basename "$b") capacity $(cat "$b/capacity")% status $(cat "$b/status" 2>/dev/null)"
	done
}

# PMU RST_STAT (PMU base 0x15860000 + 0x404): EXYNOS5_RST_STAT_REG_OFFSET in
# the vendor drivers/watchdog/s3c2410_wdt.c (s5e9925 data), bit names from
# dword_regs_bit[] of drivers/samsung/debug/sec_debug_reset_reason.c (that
# table is labelled Exynos 2100 in the s5e9925 tree; the bootloader may
# clear the register, so 0 proves nothing).
# One aligned 32-bit read of a physical address through /dev/mem
devmem_read() {
	local a=$1
	if command -v busybox >/dev/null && busybox devmem "$a" 32 2>/dev/null; then
		return 0
	fi
	command -v python3 >/dev/null || return 1
	python3 -I -c '
import ctypes, mmap, os, sys
a = int(sys.argv[1], 0)
fd = os.open("/dev/mem", os.O_RDONLY | os.O_SYNC)
m = mmap.mmap(fd, 4096, mmap.MAP_SHARED, mmap.PROT_READ, offset=a & ~4095)
o = a & 4095
print(hex(ctypes.c_uint32.from_buffer_copy(m[o:o + 4]).value))' "$a"
}

rst_stat() {
	local v
	v=$(devmem_read 0x15860404) || { say "RST_STAT: no busybox or python3"; return; }
	say "PMU RST_STAT = $v"
	local names=(CLUSTER0_DBGRSTREQ0 CLUSTER0_DBGRSTREQ1 CLUSTER0_DBGRSTREQ2
		CLUSTER0_DBGRSTREQ3 CLUSTER1_DBGRSTREQ0 CLUSTER1_DBGRSTREQ1
		CLUSTER2_DBGRSTREQ0 CLUSTER2_DBGRSTREQ1 RSVD8 RSVD9 RSVD10 RSVD11
		RSVD12 RSVD13 CLUSTER2_WARMRSTREQ0 CLUSTER2_WARMRSTREQ1 PINRESET
		RSVD17 RSVD18 RSVD19 APM_CPU_WDTRESET APM_CPU_SYSRESET
		VTS_CPU_WDTRESET CHUB_WDTRESET CLUSTER0_WDTRESET CLUSTER2_WDTRESET
		AUD_CPU0_WDTRESET SSS_WDTRESET DBGCORE_CPU_WDTRESET WRESET SWRESET
		PORESET)
	local i n=$((v)) set=""
	for i in $(seq 0 31); do
		(( (n >> i) & 1 )) && set="$set ${names[$i]}"
	done
	say "RST_STAT bits:${set:- none}"
}

stage_pre() {
	say "kernel $(uname -r); cmdline: $(cat /proc/cmdline)"
	local p
	for p in /sys/module/ufs_exynos/parameters/*; do
		[ -r "$p" ] && say "ufs_exynos.$(basename "$p") = $(cat "$p")"
	done
	say "--- probe and memory lines"
	dmesg | grep -E 'exynos-ufshc|ufshcd|software IO TLB|swiotlb|Zone ranges|  (DMA|DMA32|Normal) |Memory:|reserved mem:.*(ramoops|s2mpu)|ramoops|pstore|S2MPU|SBFES' | head -n 80
	say "--- System RAM"
	grep -i 'System RAM' /proc/iomem
	say "--- zones (pages)"
	awk '/^Node/ { z = $4 } /^ +pages free/ { f = $3 } /^ +managed/ { print "zone " z ": free " f " managed " $2 }' /proc/zoneinfo
	grep -E 'MemTotal|MemFree|MemAvailable|^Cached|Dirty|Writeback' /proc/meminfo
	if [ -d /sys/kernel/debug/swiotlb ]; then
		for p in /sys/kernel/debug/swiotlb/*; do say "swiotlb $(basename "$p") = $(cat "$p")"; done
	fi
	say "--- pstore"
	ls -la /sys/fs/pstore 2>/dev/null
	for p in /sys/fs/pstore/*; do
		[ -f "$p" ] || continue
		say "== $p (last 40 lines)"
		tail -n 40 "$p"
	done
	[ "$RST_STAT" = 1 ] && rst_stat
	battery
	for p in /sys/class/thermal/thermal_zone*; do
		[ -r "$p/temp" ] && say "thermal $(cat "$p/type" 2>/dev/null) $(( $(cat "$p/temp") / 1000 )) C"
	done
	check_source
}

# One dmatest run; $1 = zone, $2 = MiB
dmatest() {
	local zone=$1 mb=$2 dev rc
	dev=$(readlink -f "$SRC")
	say "dmatest zone=$zone mb=$mb passes=$PASSES on $dev"
	modprobe -r ufs-exynos-dmatest 2>/dev/null
	modprobe ufs-exynos-dmatest dev="$dev" zone="$zone" mb="$mb" \
		passes="$PASSES" phys_min="${PHYS_MIN:-0}" phys_max="${PHYS_MAX:-0}" \
		stop_on_error="${STOP_ON_ERROR:-1}"
	rc=$?
	modprobe -r ufs-exynos-dmatest 2>/dev/null
	dmesg_since | grep 'ufs-dmatest' | grep -v 'buffer [ 0-9]* at' | tail -n 120
	[ $rc = 0 ] || { say "dmatest exit $rc"; return 1; }
	check_dmesg
}

zone_free_mb() {
	awk -v z="$1" '/^Node/ { cur = $4 } cur == z && /^ +pages free/ { print int($3 * 4 / 1024); exit }' /proc/zoneinfo
}

stage_low() {
	prepare_io
	local free mb
	free=$(zone_free_mb DMA)
	mb=${MB:-$(( free / 2 > 1024 ? 1024 : free / 2 ))}
	say "ZONE_DMA (below 4 GiB) free ${free} MiB"
	dmatest low "$mb"
}

stage_high() {
	prepare_io
	say "ZONE_NORMAL (at or above 4 GiB) free $(zone_free_mb Normal) MiB"
	dmatest high "${MB:-2048}"
}

stage_mixed() {
	prepare_io
	local dev pids=() rc=0
	dev=$(readlink -f "$SRC")
	say "buffered and O_DIRECT dd of $dev for ${SECONDS_MIXED}s, dmatest alongside"
	timeout "$SECONDS_MIXED" sh -c "while :; do dd if=$dev of=/dev/null bs=1M status=none || exit; done" &
	pids+=($!)
	timeout "$SECONDS_MIXED" sh -c "while :; do dd if=$dev of=/dev/null bs=4M iflag=direct status=none || exit; done" &
	pids+=($!)
	dmatest any "${MB:-1024}" || { rc=1; kill "${pids[@]}" 2>/dev/null; }
	wait "${pids[@]}"
	check_dmesg || rc=1
	return $rc
}

# The low zone in four physical ranges, one dmatest each, each swept to the
# end (STOP_ON_ERROR=0). The first reproduction (2026-12-05) met fatal
# errors only once the buffers passed about 0xb6c00000: this tells a range
# of memory from sustained load.
stage_split() {
	local r lo hi rc=0
	for r in 0x80000000:0xa0000000 0xa0000000:0xb6000000 \
		 0xb6000000:0xb6c00000 0xb6c00000:0xc0000000; do
		lo=${r%:*} hi=${r#*:}
		prepare_io
		say "===== range [$lo-$hi)"
		PHYS_MIN=$lo PHYS_MAX=$hi STOP_ON_ERROR=0 dmatest low "${MB:-512}" || rc=1
	done
	return $rc
}

# Read-only: the MIF PLLs (CMU_MIF 0x1c000000, PLL_CON3_PLL_MIF_MAIN 0x10c
# and PLL_CON3_PLL_MIF_SUB 0x14c; ENABLE 31, STABLE 29, M 25:16, P 13:8,
# S 2:0, from s5e9925/cmucal/cmucal-sfr.c; rate = 153.6 MHz * M / (P << S),
# which reproduces pll_mif_main_rate_table in cmucal-node.c: 4266, 3080,
# 1690, 842 MHz). The ACPM firmware answers FREQ_GET for MIF with zero, so
# this is the only way to see the MIF rate. Opt-in: it reads a CMU the
# kernel has no driver for (the vendor kernel reads these in its clock code).
stage_mif() {
	local off v m p s en st q
	for off in 0x10c 0x14c; do
		v=$(devmem_read $((0x1c000000 + off))) || { say "read failed"; return 1; }
		m=$(( (v >> 16) & 0x3ff )) p=$(( (v >> 8) & 0x3f )) s=$(( v & 7 ))
		en=$(( (v >> 31) & 1 )) st=$(( (v >> 29) & 1 ))
		if [ "$p" -gt 0 ]; then
			say "CMU_MIF+$off = $v: enable $en stable $st M $m P $p S $s -> $(( 1536 * m / (p << s) / 10 )) MHz"
		else
			say "CMU_MIF+$off = $v"
		fi
	done
	for q in /sys/module/clk_acpm/parameters/exynos2200_*floor_khz; do
		[ -r "$q" ] && say "$(basename "$q") = $(cat "$q")"
	done
	dmesg | grep -E 'acpm-clocks.*(mif|int)' | tail -n 30
}

stage_cache() {
	prepare_io
	local dev r t0
	dev=$(readlink -f "$SRC")
	for r in $(seq 1 "$CACHE_ROUNDS"); do
		echo 3 > /proc/sys/vm/drop_caches
		t0=$(date +%s)
		say "round $r: buffered read of $dev"
		dd if="$dev" of=/dev/null bs=1M status=none || { say "dd failed"; return 1; }
		say "round $r: $(( $(date +%s) - t0 )) s; $(grep -E '^Cached' /proc/meminfo)"
		check_dmesg || return 1
	done
}

case $STAGE in
pre)	stage_pre ;;
low)	stage_low ;;
split)	stage_split ;;
mif)	stage_mif ;;
high)	stage_high ;;
mixed)	stage_mixed ;;
cache)	stage_cache ;;
all)
	stage_pre || exit 1
	for s in low high mixed cache; do
		say "===== $s"
		"stage_$s" || { say "stage $s FAILED; stopping"; exit 1; }
	done
	;;
*)	die "unknown STAGE=$STAGE" ;;
esac
rc=$?
say "stage $STAGE: $([ $rc = 0 ] && echo PASS || echo FAIL)"
exit $rc
