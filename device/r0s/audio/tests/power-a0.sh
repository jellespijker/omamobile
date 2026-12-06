#!/bin/bash
# SPDX-License-Identifier: MIT
#
# power-a0.sh: gate A0 (device/r0s/audio/PLAN.md, WS-P): the AUD power
# domain on, the CMU_AUD clocks, one ABOX register (ABOX_VERSION), the
# domain off and on again; the VTS domain off and on alone. No sound, no
# ALSA, the ABOX DSP cores stay unpowered.
#
# Runs on the phone as root, one stage per call, `dmesg -w` streamed to the
# laptop first, the phone above 50 % on the charger, the user nearby:
#
#   tools/phone-ssh 'STAGE=pre bash -s' < device/r0s/audio/tests/power-a0.sh
#
# Two boots, each with its own DTB (WS-0 / integrator):
#
#  Boot 1, DTB with pd_aud and the abox node enabled but cmu_aud DISABLED,
#  so that nothing switches pd_aud on at boot. Stages, in order, one per call:
#    pre      read-only: device tree status, parameters, PMU via the module's
#             stage 0 (exynos2200-audtest stop_after=0, binds nothing)
#    pmu      exynos_pm_domains.seq_stop_after=1: PMU on only. Expected
#             "stopping after the PMU as asked"; the module's probe fails
#             (-ECANCELED -> deferred). AUD_STATUS reads 1 afterwards.
#    smc      seq_stop_after=2: TZPC restore SMC + S2MPU HVC. Expected
#             "S2MPU: domain number N" (N = 0 is the prediction, HW.md 2.3)
#             and "stopping after the SMC as asked".
#    init     seq_stop_after=0: the full power-on, aud_cmu_init with every
#             write logged ("cmu_init 0: SPARE_CTRL ..." to "cmu_init 37:
#             MEMCLK"), then "power on" and the module's "stage 1: holding".
#  Boot 2, the full -audio DTB (cmu_aud enabled): the domain goes on at boot
#  when CMU_AUD probes (optionally exynos_pm_domains.trace_delay_ms=200 on
#  the command line). Stages:
#    clk      clk_summary of the audio clocks (holds the domain via CMU_AUD)
#    clocks   module stop_after=2: ABOX clocks on, rates logged
#    acp      stop_after=3: SYSREG_AUD 0x404 AINACT cleared
#    pads     stop_after=4: PMU 0x18a0 bit 11 set
#    version  stop_after=5: ABOX_VERSION read ONCE
#    sysmmu   stop_after=5 read_sysmmu=1: also the SysMMU CTRL
#    cycle    audio_off_allowed=1, cycles=1: off, on (restore path), version
#    vts      audio_off_allowed=1, vts_cycles=1: VTS off and on alone
#    unload   rmmod the module, audio_off_allowed=0
#
# Expected (pass) lines:
#   "power-domain@1880: on at probe" or "off at probe" (boot 1: off)
#   "on 1: AUD_STATUS ...: wait for bits 0x1 == 0x1" with no "timed out"
#   "restoring the access controller (SMC 0x82000410, 1, 0x18d10204, 2)"
#   "S2MPU: domain number <N>, domains with one <bitmap>"
#   "cmu_init 1: SPARE_CTRL ...: wait for bits 0x40 == 0x0" with no timeout
#   "power on"
#   audtest "stage 2: clock audif on, 73728000 Hz" (73.728 MHz: SHARED4 / 9)
#   audtest "stage 5: ABOX_VERSION 0x040001xx: version 0x040001"
#   cycle: "saved 146 registers", "power off", then "restored 146 registers",
#          "power on", a second ABOX_VERSION line equal to the first
#
# Stop condition (any of): no new dmesg line for 10 s after a stage started
# (a hang: hold the power key for the forced reset, capture pstore with
# r0s-cycle.sh, report the last line); "timed out"; "SMC after power-on
# failed"; "S2MPU restore failed"; an S2MPU fault line; ABOX_VERSION reading
# 0x0 or 0xffffffff; an audif rate that is not 73728000 (stop before A2, not
# a hang); "refused" on a stage that should switch. Then STAGE=unload.
#
# Risk: a bus hang (silent reset) at the first access of a stage. Every
# stage makes one new kind of access, in the vendor order.

set -u
STAGE=${STAGE:-pre}
PD=/sys/module/exynos_pm_domains/parameters
MOD=exynos2200-audtest
DBG=/sys/kernel/debug/clk

say() { printf '%s\n' "$*"; }
die() { printf 'STOP: %s\n' "$*"; exit 1; }
mark() { echo "power-a0: $*" > /dev/kmsg; say "== $*"; }

dt_status() {
	local f
	f=$(find /proc/device-tree/ -maxdepth 4 -path "*$1*/status" 2>/dev/null | head -n 1)
	[ -n "$f" ] && tr -d '\0' < "$f" || echo "missing ($1)"
}

check_dmesg() {
	local bad
	bad=$(dmesg | grep -E 'power-domain@(1880|3080)|exynos2200-audtest|S2MPU' |
		grep -E 'timed out|failed|refused: not a|S2MPU .* fault|no PMU|no ABOX')
	[ -z "$bad" ] || { say "$bad"; return 1; }
}

load() {
	rmmod $MOD 2>/dev/null
	mark "modprobe $MOD $*"
	modprobe $MOD "$@"
	sleep 1
	dmesg | awk -v m="power-a0: modprobe $MOD" 'index($0, m) {p = 1; n = ""} p {n = n $0 "\n"} END {printf "%s", n}'
}

case $STAGE in
pre)
	mark "A0 pre: read-only checks"
	say "pd_aud: $(dt_status power-domain@1880)"
	say "pd_vts: $(dt_status power-domain@3080)"
	say "cmu_aud: $(dt_status clock-controller@18c00000)"
	say "abox: $(dt_status abox@18c50000)"
	lsmod | grep -E '^snd_soc_.*abox|^abox' && die "an ABOX driver is loaded"
	for p in seq_stop_after trace_delay_ms audio_off_allowed; do
		[ -e $PD/$p ] || die "$PD/$p missing: kernel without WS-P"
		say "$p=$(cat $PD/$p)"
	done
	dmesg | grep -E 'power-domain@(1880|3080)' | tail -n 20
	load stop_after=0
	check_dmesg || die "error lines above"
	;;
pmu)
	echo 200 > $PD/trace_delay_ms
	echo 1 > $PD/seq_stop_after
	load bind=1 stop_after=1
	# The probe is deferred: unload before the parameter goes back to 0,
	# or a later deferred-probe pass runs the full power-on
	rmmod $MOD
	echo 0 > $PD/seq_stop_after
	;;
smc)
	echo 200 > $PD/trace_delay_ms
	echo 2 > $PD/seq_stop_after
	load bind=1 stop_after=1
	# The probe is deferred: unload before the parameter goes back to 0,
	# or a later deferred-probe pass runs the full power-on
	rmmod $MOD
	echo 0 > $PD/seq_stop_after
	;;
init)
	echo 200 > $PD/trace_delay_ms
	echo 0 > $PD/seq_stop_after
	load bind=1 stop_after=1 keep_on=1
	check_dmesg || die "error lines above"
	;;
clk)
	mark "A0 clk: clock summary"
	grep -E 'fout_shared[34]_pll|dout_shared4_div1|aud|vts_dmic' $DBG/clk_summary
	;;
clocks) load bind=1 stop_after=2 ;;
acp) load bind=1 stop_after=3 ;;
pads) load bind=1 stop_after=4 ;;
version)
	load bind=1 stop_after=5
	check_dmesg || die "error lines above"
	;;
sysmmu) load bind=1 stop_after=5 read_sysmmu=1 ;;
cycle)
	echo 1 > $PD/audio_off_allowed
	load bind=1 stop_after=5 cycles=1
	echo 0 > $PD/audio_off_allowed
	check_dmesg || die "error lines above"
	;;
vts)
	# Nothing may read CMU_VTS or GPIO_VTS while VTS is off: no clk_summary
	echo 1 > $PD/audio_off_allowed
	load vts_cycles=1
	echo 0 > $PD/audio_off_allowed
	check_dmesg || die "error lines above"
	;;
unload)
	mark "A0 unload"
	rmmod $MOD 2>/dev/null
	echo 0 > $PD/audio_off_allowed
	echo 0 > $PD/seq_stop_after
	echo 0 > $PD/trace_delay_ms
	;;
*) die "unknown STAGE=$STAGE" ;;
esac
