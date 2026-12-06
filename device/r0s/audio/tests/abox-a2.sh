#!/bin/bash
# SPDX-License-Identifier: MIT
#
# abox-a2.sh: gate A2 (device/r0s/audio/PLAN.md, WS-A): a quiet test tone
# through RDMA0 -> SPUS -> SIFS0 -> UAIF1 programmed by the AP alone, no
# ALSA, the ABOX DSP cores never powered. The project's go/no-go (SPEC
# ADR-1): RDMA0 PROGRESS set and its position advancing at 48000 frames/s.
#
# Runs on the phone as root, one stage per call, `dmesg -w` streamed to the
# laptop first, the phone above 50 % on the charger, the user nearby:
#
#   tools/phone-ssh 'STAGE=pre bash -s' < device/r0s/audio/tests/abox-a2.sh
#
# Needs: a kernel with A0 passed (WS-P: pd_aud, CMU_AUD, audif 73.728 MHz),
# the exynos2200-r0s-audio DTB, CONFIG_SND_SOC_SAMSUNG_ABOX_LITE=m and
# _TONE=m, snd-soc-abox-lite blacklisted (it has a device table and would
# load at boot), WS-P's exynos2200-audtest not loaded (it binds the same
# node).
#
# Stages, in order, one per call (each loads the tone module once with
# stop_after=N, which runs stages 1..N and undoes them, then removes it):
#   pre     read-only: DT status, modules, blacklist, amplifier boost
#   load    modprobe snd-soc-abox-lite: probe only, no hardware access
#   find    tone stop_after=0: finds RDMA0/UAIF1, no hardware access
#   s1      ABOX enable sequence + buffer. On a hang, rerun with INIT=1..6
#           (the core's init_stop_after: 1 clocks, 2 ACP, 3 pads, 4 SFR
#           defaults, 5 idle routes, 6 system power) and TRACE=200
#   s2      + UAIF1 clocks, pads, Q-channel, CTRL1/CTRL0 (no enable)
#   s3      + route registers
#   s4      + RDMA0 registers
#   s5      + RDMA0 enable with UAIF1 off, PROGRESS poll, 5 STATUS samples
#   s6      the tone: UAIF1 SPK_ENABLE, RDMA0 on for DURATION ms (default
#           1000, max 2000) at -20 dBFS in slot 1 (bottom loudspeaker);
#           needs SOUND=yes, said aloud to the user first. ERRATA=1 adds
#           the vendor's SIFS count sequence before the start; FMT=2x16
#           plays 2 x 16-bit from RDMA0 (SPUS converts) instead of 4 x 32
#   unload  rmmod both modules (the domain goes off after 1 s idle)
#
# Diagnosis of a stalled RDMA0 (run 2057: PROGRESS set, position 0):
# EXTRA="diag=1 <one fix>" on s5/s6 passes module parameters to the tone
# module. diag=1 dumps the path's registers (reads only) before the start,
# after it, at 500 ms and after the stop. Fix candidates, one per boot:
# fix_buf_update=1, fix_sidetone_width=1, fix_spus_flush=1,
# fix_axcache=<0-15>, fix_burst1=1, fix_qch_bus=1, fix_sifs_cnt=767,
# and for the ABOX-internal master path: fix_qch_acp=1, fix_acp_inactive=1,
# fix_buf_window=1, fix_cmu_qch=1. diag_cmu=1 (with diag=1) adds a
# read-only dump of CMU_AUD's master-path gates, Q-channels (with their
# DBG_NFO state) and memory power gating, and SYSREG_AUD 0x400/0x404.
# Reboot between s6 runs: the AUD domain is never switched off
# (audio_off_allowed=0), so a stalled RDMA0 stays stalled and taints the
# next run ("still in progress before start").
#
# Parking the DSP cores (abox-lite-cpu.c, experiment): CPU_PARK=1 with
# CPU_STOP=1 (WFI loop written to SRAM 0, no power), 2 (default: + core 0
# powered) or 3 (+ cores 1 and 2), on s5/s6. Both are on by default now
# (cpu_park=1, fw_verify=1: the hand-off runs once per boot, then the loop
# is written over the verified image's reset vectors).
#
# Optional on any stage: TRACE=<ms> sets snd_soc_abox_lite trace_delay_ms
# (every SFR/SYSREG/PMU/clock access is announced "about to ..." and
# delayed), SYSPOWER=0 skips the DRAM request, HOLD=1 keeps the state of
# s1..s5 until `STAGE=unload`.
#
# Sound: the amplifiers are not driven by this script or the tone module.
# The tone is heard only if WS-K's bring-up has an amplifier in playback
# on the ASP (slot 1, 32-bit slots, SCLK 6.144 MHz from UAIF1) with
# snd-soc-cs35l41 boost_en=0; otherwise s6 still decides the data path by
# PROGRESS and the frame rate. s6 refuses when snd_soc_cs35l41 is loaded
# with boost_en=Y.
#
# Expected (pass) lines, per stage:
#   load  "ABOX lite at 0x0000000018c50000: no hardware access until first use"
#         "UAIF1 with RDMA0", "UAIF6 with WDMA0"
#   find  "stage 0: RDMA0 and UAIF1 found; stop_after=0 ..."
#   s1    "enable: AUD domain on", "enable 1: clocks on, audif 73728000 Hz, ...",
#         "enable 2: SYSREG_AUD AINACT cleared", "enable 3: pad retention released",
#         "enable 4: SFR defaults written", "enable 5: routes idle",
#         "enable 6: system power requested" and no "SYSPOWER_STATUS ... not granted",
#         "stage 1: buffer 0x<below 0x100000000>, 245760 bytes (32 periods of 7680), 4 x 32 bit, -20 dBFS in slots 0x2"
#   s2    "audif clock: 73728000 Hz (asked 73728000): 0",
#         "UAIF1: mux 73728000 Hz, bclk 6144000 Hz (asked 6144000)",
#         "UAIF1: playback, 4 slots x 32 bit, 48000 Hz, bclk 6144000 Hz, ABOX clock provider",
#         "stage 2: done"
#   s3    "route RDMA0 -> SPUS -> SIFS0 -> UAIF1, 4 x 32 bit, 48000 Hz, no ASRC", "stage 3: done"
#   s4    "RDMA0: buffer ..., 245760 bytes, period 7680, 4 x 32 bit, to 32 bit", "stage 4: done"
#   s5    "RDMA0 enabled: STATUS 0x8......." (bit 31 PROGRESS), five "stage 5:" samples
#         (the position may stall with UAIF1 off: a finding, not a failure),
#         "RDMA0 disabled", "stage 5: done"
#   s6    "stage 6: UAIF1 SPK_ENABLE", "RDMA0 enabled: STATUS 0x8.......",
#         "stage 6: <t> ms: STATUS ..., position <p>" every 50 ms with p moving,
#         "stage 6: <n> bytes in <~1000000> us: <47500..48500> frames/s (48000 expected)",
#         "RDMA0 disabled", "stage 6: tone stopped", "undone: ..."
#
# Stop condition (any of): no new dmesg line for 10 s after a stage started
# (a hang: hold the power key for the forced reset, capture pstore with
# r0s-cycle.sh, report the last "about to" line; then rerun that stage with
# TRACE=200 and, for s1, INIT=1..6); "no PROGRESS"; "not granted";
# "bit clock off by more than 0.1%"; "disable timeout"; an error code from
# a stage ("stage N: -..."); a frame rate outside 47500..48500 at s6; an
# SError, "Internal error" or an S2MPU/SysMMU fault line. Then
# STAGE=unload and report.
#
# Risk: s1 makes new SFR writes (vendor defaults, SYSPOWER) after A0's
# proven sequence; s5/s6 start DMA from DRAM (a SysMMU or S2MPU that blocks
# it may fault or hang); s6 makes sound at -20 dBFS for at most 2 s.

set -u
STAGE=${STAGE:-pre}
CORE=snd-soc-abox-lite
TONE=snd-soc-abox-lite-tone
P=/sys/module/snd_soc_abox_lite/parameters
DURATION=${DURATION:-1000}
FMT=${FMT:-4x32}

say() { printf '%s\n' "$*"; }
die() { printf 'STOP: %s\n' "$*"; exit 1; }
mark() { echo "abox-a2: $*" > /dev/kmsg; say "== $*"; }

dt_status() {
	local f
	f=$(find /proc/device-tree/ -maxdepth 4 -path "*$1/status" 2>/dev/null | head -n 1)
	[ -n "$f" ] && tr -d '\0' < "$f" || echo "missing ($1)"
}

check_dmesg() {
	local bad
	bad=$(dmesg | grep -E 'abox|exynos2200-abox' |
		grep -E 'no PROGRESS|not granted|off by more than|disable timeout|stage [0-9]: -[0-9]|enable failed|Internal error|SError')
	[ -z "$bad" ] || { say "$bad"; return 1; }
}

params() {
	[ -d $P ] || die "$CORE not loaded: STAGE=load first"
	echo "${TRACE:-0}" > $P/trace_delay_ms
	echo "${INIT:-0}" > $P/init_stop_after
	if [ "${SYSPOWER:-1}" = 0 ]; then echo N > $P/syspower; else echo Y > $P/syspower; fi
	say "trace_delay_ms=$(cat $P/trace_delay_ms) init_stop_after=$(cat $P/init_stop_after) syspower=$(cat $P/syspower)"
	if [ -n "${CPU_PARK:-}" ]; then
		[ -e $P/cpu_park ] || die "kernel without abox-lite-cpu.c"
		echo "${CPU_STOP:-2}" > $P/cpu_stop_after
		echo "$CPU_PARK" > $P/cpu_park
		say "cpu_park=$(cat $P/cpu_park) cpu_stop_after=$(cat $P/cpu_stop_after)"
		# The parameters act at the next enable: wait for the ABOX to suspend
		rs=/sys/bus/platform/devices/18c50000.abox/power/runtime_status
		for _ in 1 2 3 4 5 6 7 8 9 10; do
			[ "$(cat $rs 2>/dev/null)" = suspended ] && break
			sleep 1
		done
		say "abox runtime_status: $(cat $rs 2>/dev/null)"
	fi
}

tone() {
	local n=$1 extra=""
	shift
	params
	rmmod snd_soc_abox_lite_tone 2>/dev/null
	[ "${HOLD:-0}" = 1 ] && extra="hold=1"
	mark "modprobe $TONE stop_after=$n $extra $*"
	# shellcheck disable=SC2086
	modprobe $TONE stop_after="$n" $extra "$@"
	sleep 1
	dmesg | awk -v m="abox-a2: modprobe $TONE" 'index($0, m) {p = 1; n = ""} p {n = n $0 "\n"} END {printf "%s", n}'
	[ "${HOLD:-0}" = 1 ] || rmmod snd_soc_abox_lite_tone
	check_dmesg || die "error lines above"
}

case $STAGE in
pre)
	mark "A2 pre: read-only checks"
	say "abox: $(dt_status abox@18c50000)"
	say "rdma0: $(dt_status dma@18c51000)"
	say "uaif1: $(dt_status dai@18c50c20)"
	say "cmu_aud: $(dt_status clock-controller@18c00000)"
	lsmod | grep -E '^exynos2200_audtest' && die "WS-P's audtest is loaded: rmmod it first"
	lsmod | grep -E '^snd_soc_abox_lite' && say "NOTE: $CORE already loaded"
	grep -rqsE 'blacklist +snd[-_]soc[-_]abox[-_]lite' /etc/modprobe.d /usr/lib/modprobe.d ||
		say "WARN: $CORE is not blacklisted: it loads at boot with the -audio DTB"
	modinfo -n $CORE >/dev/null 2>&1 || die "$CORE not installed"
	modinfo -n $TONE >/dev/null 2>&1 || die "$TONE not installed"
	if [ -r /sys/module/snd_soc_cs35l41/parameters/boost_en ]; then
		say "snd_soc_cs35l41 boost_en=$(cat /sys/module/snd_soc_cs35l41/parameters/boost_en)"
	else
		say "snd_soc_cs35l41 not loaded: s6 can only check the data path (no sound)"
	fi
	grep -E ' (mout_aud_audif0_user|dout_aud_uaif1|mout_aud_uaif1|dout_aud_noc|dout_aud_cnt) ' \
		/sys/kernel/debug/clk/clk_summary 2>/dev/null
	say "Expect: abox, rdma0, uaif1, cmu_aud okay; audif 73728000 once A0 passed"
	;;
load)
	mark "A2 load: modprobe $CORE"
	modprobe $CORE || die "modprobe $CORE"
	sleep 1
	dmesg | grep -E 'abox' | tail -n 10
	params
	;;
find) tone 0 ;;
s1) tone 1 ;;
s2) tone 2 ;;
s3) tone 3 ;;
s4) tone 4 ;;
s5)
	# shellcheck disable=SC2086
	tone 5 ${EXTRA:-}
	;;
s6)
	[ "${SOUND:-}" = yes ] || die "s6 makes sound: tell the user, then rerun with SOUND=yes"
	b=/sys/module/snd_soc_cs35l41/parameters/boost_en
	if [ -r $b ]; then
		case $(cat $b) in
		N|0) say "amplifier boost off (boost_en=$(cat $b))" ;;
		*) die "snd_soc_cs35l41 boost_en=$(cat $b): reload it with boost_en=0 first" ;;
		esac
	else
		say "WARN: snd_soc_cs35l41 not loaded: data path only, expect no sound"
	fi
	case $FMT in
	4x32) f="channels=4 width=32" ;;
	2x16) f="channels=2 width=16" ;;
	*) die "FMT=4x32 or 2x16" ;;
	esac
	if [ "$DURATION" -lt 100 ] || [ "$DURATION" -gt 2000 ]; then die "DURATION 100..2000"; fi
	if dmesg | grep -c 'RDMA0 disable timeout' >/dev/null; then
		die "an earlier run left RDMA0 stalled in this boot: reboot first"
	fi
	# shellcheck disable=SC2086
	tone 6 duration_ms="$DURATION" level_db=20 slot_mask=0x2 errata="${ERRATA:-0}" $f ${EXTRA:-}
	r=$(dmesg | sed -n 's/.*stage 6: [0-9]* bytes in [0-9]* us: \([0-9]*\) frames\/s.*/\1/p' | tail -n 1)
	[ -n "$r" ] || die "no frame rate line"
	say "measured $r frames/s"
	if [ "$r" -lt 47500 ] || [ "$r" -gt 48500 ]; then die "frame rate $r outside 47500..48500"; fi
	say "A2 data path: PASS (heard from the bottom speaker? ask the user)"
	;;
unload)
	mark "A2 unload"
	rmmod snd_soc_abox_lite_tone 2>/dev/null
	rmmod snd_soc_abox_lite 2>/dev/null
	lsmod | grep -E '^snd_soc_abox_lite' && say "WARN: still loaded"
	dmesg | grep -E 'abox' | tail -n 5
	;;
*) die "unknown STAGE=$STAGE" ;;
esac
