#!/bin/bash
# SPDX-License-Identifier: MIT
#
# fw-f1.sh: WS-F, the ABOX firmware-verification hand-off. abox-lite places
# the phone's own signed calliope_sram.bin in ABOX SRAM (0x02100000) and
# makes the two hypervisor calls the stock kernel makes on every cold ABOX
# enable (V abox/abox_core.c abox_imgloader_verify_fw()):
#   HVC 0xc6000110 (fw-id 0 << 32 | subsystem 2 "ABOX", 0x02100000,
#                   0x28500, 0x29000)              verify
#   HVC 0xc6000111 (2)                            stage-2 access for ABOX
# The aim is the side effect on the AUD S2MPU that RDMA0's DRAM reads need
# (A2 run 2057: STATUS_ADD stuck at BUF_STR >> 4). The DSP cores are never
# powered (no PMU 0x36c0/0x3700/0x3880 write, no bootargs, no
# calliope_dram.bin, no ABOX GIC); the kernel logs the cores' power bits
# before and after as a witness.
#
# Runs on the phone as root, one stage per call, `dmesg -w` streamed to the
# laptop first, the phone above 50 % on the charger:
#
#   tools/phone-ssh 'STAGE=pre bash -s' < device/r0s/audio/tests/fw-f1.sh
#
# First, on the laptop (once per phone; the blob is Samsung's, never commit
# it; ~/omamobile-kernel/r0s-audio-fw-extract.sh makes it):
#
#   scp -i ~/.ssh/omamobile_ed25519 \
#       ~/android/reference/r0s-audio-fw/stock/calliope_sram.bin \
#       root@172.16.42.1:/usr/lib/firmware/calliope_sram.bin
#   ssh -i ~/.ssh/omamobile_ed25519 root@172.16.42.1 \
#       'chmod 0644 /usr/lib/firmware/calliope_sram.bin; sha256sum /usr/lib/firmware/calliope_sram.bin'
#   (expect 786ae058d4c439c01edf856abb52184a92e8d25e90b1b748e380186bed84796d)
#
# Needs: a kernel from audio/wsf-fw (abox-lite with abox-lite-fw.c), the
# exynos2200-r0s-audio DTB (abox reg-names ends in "sram"), A2 s1-s4
# passing, the amplifier driver NOT loaded (s6 here checks the data path
# only), and snd-soc-abox-lite loaded by abox-a2.sh STAGE=load.
#
# ONE VERIFY PER BOOT. On the GPU the hypervisor accepted only the first
# verify of a boot. f3 and f4 spend it; a failed verify needs a reboot. The
# kernel remembers the state only while snd-soc-abox-lite stays loaded: do
# not run abox-a2.sh STAGE=unload (or rmmod the core) between f3/f4 and s6.
#
# Stages, in order, one per call; each sets the core's fw_verify=1 and
# fw_stop_after=N, then makes one ABOX enable (the tone module with
# stop_after=1: enable sequence + buffer, then undone):
#   pre   read-only: the firmware file and its sha256, the DT, the module
#         parameters, whether a verify was already made in this boot
#   f1    request_firmware only (repeatable)
#   f2    + clear SRAM, copy the image, read back, compare sha256 (repeatable)
#   f3    + HVC verify (spends this boot's verify)
#   f4    + HVC stage 2 (after a passing f3: the stage-2 call alone; without
#         f3 in this boot: verify and stage 2 back to back, as stock)
#   s6    hand-off: run abox-a2.sh with fw_verify still 1, from the laptop:
#           tools/phone-ssh 'STAGE=s6 SOUND=yes EXTRA="diag=1" bash -s' \
#               < device/r0s/audio/tests/abox-a2.sh
#         (amplifiers not loaded: no sound, the data path decides)
#
# Expected (pass) lines (prefix "exynos2200-abox-lite 18c50000.abox: "):
#   f1  "fw: stages 1..1 for calliope_sram.bin (the DSP cores are never powered)"
#       "fw: stage 1: calliope_sram.bin, 165120 bytes (0x28500), sha256 786ae058d4c439c0..."
#       "fw: stopped after stage 1 (fw_stop_after=1)"
#   f2  as f1, then
#       "fw: before the copy: core power PMU 0x36c0 0x0 0x3700 0x0 0x3880 0x0 (bit 0 must stay 0), SYSREG_AUD 0x400 ..."
#       "fw: stage 2: 165120 bytes in SRAM 0x0000000002100000 + 0x0 (rest of the 0x40000-byte SRAM cleared), read back, sha256 matches"
#       "fw: stopped after stage 2 (fw_stop_after=2)"
#   f3  as f2, then
#       "fw: stage 3: HVC 0xc6000110(0x2, 0x0000000002100000, 0x28500, 0x29000): verify ABOX fw-id 0 (subsystem index 2)"
#       "fw: stage 3: HVC verify returned 0: ABOX fw-id 0 verified"
#       "fw: after the verify: core power ... 0x0 ... 0x0 ... 0x0 ..."
#       "fw: stopped after stage 3 (fw_stop_after=3); ..."
#   f4  "fw: verify already made in this boot (returned 0); SRAM left alone, stage 2 now"
#       "fw: stage 4: HVC 0xc6000111(2): ABOX stage-2 access"
#       "fw: stage 4: HVC stage 2 returned 0: ABOX stage-2 access allowed"
#       "fw: after stage 2: core power ... (bit 0 must stay 0) ..."
#   s6  "fw: already done in this boot: verified, stage 2 allowed (verify 0x0, stage 2 0x0); ..."
#       then abox-a2.sh's s6 lines: PASS means RDMA0's position moves and
#       "stage 6: <n> bytes in <~1000000> us: <47500..48500> frames/s"; the
#       diag=1 dumps show STATUS_ADD advancing past BUF_STR >> 4.
#
# Findings that are results, not stops: verify != 0 (log the code; 0x5106a
# was a rejected signature on the GPU); stage 2 != 0; s6 still stalled with
# stage 2 allowed (then the AUD S2MPU was not the blocker, or stage 2 opens
# only the firmware's own DRAM).
#
# Stop condition (any of): no new dmesg line for 10 s after a stage started
# (hang: forced reset, pstore, report the last "about to" line; rerun with
# TRACE=200); "core ... power bit is SET" (the DSP was started: reboot at
# once, report); "read-back differs"; an SError, "Internal error", or an
# S2MPU/SysMMU fault line. Then reboot (the verify is spent anyway).
#
# Rollback: echo 0 > /sys/module/snd_soc_abox_lite/parameters/fw_verify, or
# reboot; nothing persists. Risk: f2 writes the DSP SRAM (new hardware
# writes); f3/f4 are new hypervisor calls for subsystem ABOX (the GPU's
# calls were accepted); s6 as abox-a2.sh.

set -u
STAGE=${STAGE:-pre}
CORE=snd-soc-abox-lite
TONE=snd-soc-abox-lite-tone
P=/sys/module/snd_soc_abox_lite/parameters
FW=/usr/lib/firmware/calliope_sram.bin
SHA=786ae058d4c439c01edf856abb52184a92e8d25e90b1b748e380186bed84796d

say() { printf '%s\n' "$*"; }
die() { printf 'STOP: %s\n' "$*"; exit 1; }
mark() { echo "fw-f1: $*" > /dev/kmsg; say "== $*"; }

dev_dir() {
	local d
	for d in /sys/bus/platform/devices/*18c50000.abox*; do
		[ -d "$d" ] && { echo "$d"; return; }
	done
}

# Last dmesg line number matching a pattern (0: none)
last_line() {
	dmesg | grep -n -E "$1" | tail -n 1 | cut -d: -f1 | grep -E '^[0-9]+$' || echo 0
}

# Error lines since this stage's mark only (an earlier fault test of the
# same boot must not stop a later stage)
check_dmesg() {
	local bad
	bad=$(dmesg | awk -v m="fw-f1: $1:" 'index($0, m) {p = 1; n = ""} p {n = n $0 "\n"} END {printf "%s", n}' |
		grep -E 'power bit is SET|read-back differs|Internal error|SError|[Ff]ault')
	[ -z "$bad" ] || { say "$bad"; return 1; }
}

# Guard the one verify per boot: the kernel's memory of it dies with the module
verify_guard() {
	local v p
	v=$(last_line 'fw: stage 3: HVC 0xc6000110')
	p=$(last_line 'ABOX lite at .*no hardware access')
	if [ "$v" -gt 0 ] && [ "$p" -gt "$v" ]; then
		die "snd-soc-abox-lite was reloaded after this boot's verify: its state is lost; reboot first"
	fi
	if [ "$1" = f3 ] && [ "$v" -gt 0 ]; then
		die "a verify was already made in this boot: f4 (stage 2 alone) or reboot"
	fi
	if [ "$1" = f4 ] && [ "$v" -gt 0 ] &&
	   [ "$(last_line 'fw: stage 3: HVC verify returned 0')" -lt "$v" ]; then
		die "this boot's verify failed: reboot first"
	fi
}

wait_suspended() {
	local d s
	d=$(dev_dir)
	[ -n "$d" ] || die "no 18c50000.abox device"
	for _ in 1 2 3 4 5 6 7 8 9 10; do
		s=$(cat "$d/power/runtime_status" 2>/dev/null)
		[ "$s" = suspended ] && return 0
		sleep 1
	done
	die "ABOX device not runtime-suspended (status $s): the next enable would not run the stages"
}

fw_stage() {
	local n=$1
	[ -w $P/fw_verify ] || die "$CORE without fw_verify: wrong kernel, or not loaded (abox-a2.sh STAGE=load)"
	lsmod | grep -E '^snd_soc_cs35l41' && die "amplifier driver loaded: rmmod it for these stages"
	verify_guard "f$n"
	wait_suspended
	echo "${TRACE:-0}" > $P/trace_delay_ms
	echo 0 > $P/init_stop_after
	echo 1 > $P/fw_verify
	echo "$n" > $P/fw_stop_after
	rmmod snd_soc_abox_lite_tone 2>/dev/null
	mark "f$n: fw_verify=1 fw_stop_after=$n, enable via $TONE stop_after=1"
	modprobe $TONE stop_after=1 || die "modprobe $TONE"
	sleep 1
	dmesg | awk -v m="fw-f1: f$n:" 'index($0, m) {p = 1; n = ""} p {n = n $0 "\n"} END {printf "%s", n}'
	rmmod snd_soc_abox_lite_tone
	check_dmesg "f$n" || die "error lines above"
}

case $STAGE in
pre)
	mark "F1 pre: read-only checks"
	if [ -r $FW ]; then
		s=$(sha256sum $FW | cut -d' ' -f1)
		say "firmware: $FW $(stat -c %s $FW) bytes, sha256 $s"
		[ "$s" = $SHA ] || die "not the stock S901BXXSIFYI3 calliope_sram.bin"
	else
		die "$FW missing: copy it from the laptop (see the header)"
	fi
	f=$(find /proc/device-tree/ -maxdepth 4 -path '*abox@18c50000/reg-names' 2>/dev/null | head -n 1)
	[ -n "$f" ] || die "no abox@18c50000 in the device tree"
	say "abox reg-names: $(tr '\0' ' ' < "$f")"
	tr '\0' ' ' < "$f" | grep -c sram >/dev/null || die "DTB without the sram reg: wrong DTB"
	if [ -d $P ]; then
		say "fw_verify=$(cat $P/fw_verify 2>/dev/null || echo missing) fw_stop_after=$(cat $P/fw_stop_after 2>/dev/null || echo missing)"
	else
		say "NOTE: $CORE not loaded yet (abox-a2.sh STAGE=load)"
	fi
	lsmod | grep -E '^snd_soc_cs35l41' && say "WARN: amplifier driver loaded: rmmod before f1"
	if [ "$(last_line 'fw: stage 3: HVC 0xc6000110')" -gt 0 ]; then
		say "NOTE: a verify was already made in this boot:"
		dmesg | grep -E 'fw: stage [34]' | tail -n 4
	else
		say "no verify in this boot yet"
	fi
	;;
f1) fw_stage 1 ;;
f2) fw_stage 2 ;;
f3) fw_stage 3 ;;
f4) fw_stage 4 ;;
*) die "unknown STAGE=$STAGE (pre, f1..f4; s6 is abox-a2.sh)" ;;
esac
