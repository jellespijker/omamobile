#!/bin/bash
# SPDX-License-Identifier: MIT
#
# mic-a4.sh: gate A4 (device/r0s/audio/PLAN.md, WS-M): the three PDM
# microphones through the VTS pads, the Serial LIF (snd-soc-exynos2200-slif)
# and, once WS-A's WDMA path exists, ABOX UAIF6 -> WDMA0 into a capture PCM.
#
# Part 1 needs no ABOX and no card: the driver's debugfs self test runs the
# vendor's bring-up one stage per call (exynos2200-slif.c, stages 1-7) and
# reads the Serial LIF back. Part 2 (STAGE=rec) records with arecord.
#
# Runs on the phone as root, one stage per call, `dmesg -w` streamed to the
# laptop first, the phone above 50 % on the charger, the user nearby:
#
#   tools/phone-ssh 'STAGE=pre bash -s' < device/r0s/audio/tests/mic-a4.sh
#
# Needs: the exynos2200-r0s-audio DTB; A0 passed (pd_aud and pd_vts switch on
# and off, WS-P); WS-P's CMU_AUD and CMU_VTS gates and LDO26M (vdd_ldo26);
# snd-soc-exynos2200-slif blacklisted, so that only this script loads it; no
# sound card bound (part 1). TRACE=ms sets trace_delay_ms (default 200 for
# the first run, TRACE=0 once a stage has passed).
#
# Stages, in order, one per call (each makes one new kind of access):
#   pre     read-only: DT status, module present, nothing loaded
#   load    modprobe with trace_delay_ms; probe only, no hardware access.
#           Expect "probed: nothing powered"
#   s1      power: AUD domain, then VTS domain (genpd). "stage 1: power done"
#   s2      clocks: CMU_AUD muxes on, 73.728 MHz on the SLIF/DMIC sources.
#           "stage 2: clocks done"; three "clock ...: asked 73728000 Hz, now
#           73728000 Hz" lines (clk_slif_src, mux_dmic_aud, mux_serial_lif)
#   clk     clk_summary of the microphone clocks (only now: CMU_VTS is on)
#   s3      regs: the first Serial LIF writes, then a readback. Expect per
#           DMIC_AUDn: +0x04 0x8f2300cc (GAIN 57), +0x08 0x00001717, +0x10 0x00000085;
#           SLIF+0x138 0x73516420; SLIF+0x100 0x00000000; SLIF+0x104
#           0x00102010 (WS_MODE, bit 20, set from the start)
#   s4      pads: GPIO_VTS gpv0-0..5 to the DMIC function, microphone bias
#           (LDO26M) on. "stage 4: pads done", "test: microphone bias on";
#           vdd_ldo26 enabled in the regulator summary
#   s5      params (48 kHz, 16 bit, 4 slots): "clock dmic_aud: asked 12288000
#           Hz, now 12288000 Hz", dmic_aud_div2 3072000, serial_lif 3072000
#   s6      config: SYSREG_VTS SEL_PAD_AUD/SEL_PDM_REQ/SEL_PDM, SYSREG_AUD
#           0x520, PMU 0x30a0 bit 11. Readbacks "SYSREG_VTS+0x1010:
#           0x00000007", "+0x0944: 0x00000007", "+0x0940: 0x00000000"
#   s7      run: the decimators and the Serial LIF on; the bit clock to UAIF6
#           runs. Readback: SLIF+0x100 0x00000101, +0x104 0x0010200b,
#           +0x10c 0x00000011, +0x114 0x00000007, DMIC_AUDn+0x00 0xa0030000
#   levels  the readback five times, 1 s apart, with the MSIF FIFO words
#           (READ_FIFO=1, default): talk or tap near each microphone. Pass:
#           at least one of SLIF+0x110 (sample count, inferred) and the
#           FIFO words changes between reads; the FIFO words move more when
#           a microphone is tapped (inferred: the FIFO holds output samples)
#   stop    back to off (the vendor's dma_en(0) and shutdown order)
#   rec     part 2, needs the card (WS-A WDMA0 + UAIF6, WS-0 card enabled):
#           one microphone at a time, DMICn Capture Switch on, 5 s of
#           arecord, RMS and peak per TDM slot (slot 0 = DMIC1, 1 = DMIC2,
#           2 = DMIC3 with the stock channel map). CARD and DEV pick the
#           PCM (default: the card named S22, device 1)
#   diag    with the card bound: a 6 s arecord (4 s buffer) from hw:CARD,DEV with the
#           three DMIC switches on, and during it the Serial LIF readback,
#           the gpv0 pad functions, the LDO26M state, the S2MPU fault count
#           and the slif/UAIF6 log lines; then RMS, peak and non-zero
#           sample count per slot. Expect "clock mux_dmic_aud0: parent
#           gout_vts_aud_dmic0" and "mux_dmic_aud0: asked 12288000 Hz, now
#           12288000 Hz" (likewise mux_dmic_aud1 at 3072000), no S2MPU fault
#           Experiments, one per boot or per run: CM=0x100000 (SLIF
#           CONFIG_MASTER WS_MODE, as the vendor's VTS-side Serial LIF
#           reference 0x00102009), CM=0x10000 (BCLK_SEL), CTRL=0x10
#           (SLAVE_IF_EN). Pass: WDMA0 gets frames, arecord writes 6 s.
#           Result 2026-12-04: WS_MODE was the fix (now the default):
#           288000 frames in 6 s, slots 0-2 at -52, -52, -43 dBFS, slot 3
#           silent (channel map: slot 3 <- input 6, no fourth decimator).
#           Expect the same with no CM; slot 3 stays 0
#   voice   with the card bound: 5 s, 2 channels (DMIC1, DMIC2), per-0.5 s
#           RMS and the first 50 ms; GAIN=n and MUTE=ms override the
#           defaults (57, 250 ms) through the ALSA controls
#   unload  test 0, rmmod, parameters back
#
# Stop condition (any of): no new dmesg line for 10 s after a stage started
# (a hang: hold the power key for the forced reset, capture pstore with
# r0s-cycle.sh, report the last "trace:" line); "set_rate failed"; "power
# domain ... -<errno>"; "no pin control" / "pads:"; a register readback that
# differs from the values above, or reads 0xffffffff; a rate that is not the
# expected one (stop before s5/s7, not a hang); in rec, a slot that stays at
# 0, at full scale, or does not react to its microphone. Then STAGE=stop,
# STAGE=unload, and report the dmesg from "mic-a4:" on.
#
# Risk: a bus hang at the first access of s2 (CMU_VTS behind pd_vts), s3
# (the Serial LIF in pd_aud), s4 (GPIO_VTS) or s6 (SYSREG_VTS, PMU). Each
# stage makes one new kind of access in the vendor order. Nothing makes
# sound; the microphones only draw their bias (LDO26M, 1.8 V).

set -u
STAGE=${STAGE:-pre}
TRACE=${TRACE:-200}
READ_FIFO=${READ_FIFO:-1}
MOD=snd-soc-exynos2200-slif
P=/sys/module/snd_soc_exynos2200_slif/parameters
D=/sys/kernel/debug/exynos2200-slif
CARD=${CARD:-S22}
DEV=${DEV:-1}

say() { printf '%s\n' "$*"; }
die() { printf 'STOP: %s\n' "$*"; exit 1; }
mark() { echo "mic-a4: $*" > /dev/kmsg; say "== $*"; }

dt_status() {
	local f
	f=$(find /proc/device-tree/ -maxdepth 4 -path "*$1*/status" 2>/dev/null | head -n 1)
	[ -n "$f" ] && tr -d '\0' < "$f" || echo "missing ($1)"
}

since_mark() {
	dmesg | awk -v m="mic-a4: $1" 'index($0, m) {p = 1; n = ""} p {n = n $0 "\n"} END {printf "%s", n}'
}

check_dmesg() {
	local bad
	bad=$(dmesg | grep -E 'exynos2200-slif|18f50000\.codec' |
		grep -E 'failed|power domain .*: -|no pin control|pads: -|not supported|no "active"')
	[ -z "$bad" ] || { say "$bad"; return 1; }
}

loaded() { [ -d $P ]; }

# Run up to stage $1 and show what it logged
stage() {
	loaded || die "module not loaded: STAGE=load first"
	echo "$TRACE" > $P/trace_delay_ms
	mark "s$1"
	echo "$1" > $D/test || die "test $1 refused"
	since_mark "s$1"
	check_dmesg || die "error lines above"
	[ "$(cat $D/test)" = "$1" ] || die "held at stage $(cat $D/test), not $1"
}

regs() {
	echo "$READ_FIFO" > $P/read_fifo
	cat $D/regs
}

# Compare one register line of the readback with its expected value
expect() {
	local got
	got=$(printf '%s\n' "$1" | awk -v r="$2:" '$1 == r {print $2}')
	if [ "$got" = "$3" ]; then
		say "ok   $2 $got"
	else
		say "FAIL $2 $got, expected $3"
		return 1
	fi
}

case $STAGE in
pre)
	mark "A4 pre: read-only checks"
	say "slif: $(dt_status codec@18f50000)"
	say "pd_aud: $(dt_status power-domain@1880)"
	say "pd_vts: $(dt_status power-domain@3080)"
	say "ldo26m: $(dt_status ldo26)"
	modinfo -n $MOD >/dev/null 2>&1 || die "$MOD not installed: CONFIG_SND_SOC_SAMSUNG_EXYNOS2200_SLIF=m"
	loaded && die "$MOD is loaded already (blacklist it)"
	grep -q . /proc/asound/cards 2>/dev/null && cat /proc/asound/cards
	dmesg | grep -E 'power-domain@(1880|3080)' | tail -n 5
	;;
load)
	mark "load $MOD trace_delay_ms=$TRACE"
	modprobe $MOD trace_delay_ms="$TRACE" || die "modprobe failed"
	sleep 1
	since_mark "load"
	check_dmesg || die "error lines above"
	[ -e $D/test ] || die "no $D/test: driver not bound (deferred? see dmesg)"
	;;
s1|s2|s4|s5|s6) stage "${STAGE#s}" ;;
clk)
	mark "A4 clk: clock summary (VTS on)"
	[ "$(cat $D/test)" -ge 2 ] || die "only with the test held at stage 2 or later"
	grep -E 'vts_dmic|clkvts_aud_dmic|clkvts_dmic_pad|aud_dmic|serial_lif|glue_dmic_aud|audif0' \
		/sys/kernel/debug/clk/clk_summary
	;;
s3)
	stage 3
	out=$(regs)
	say "$out"
	fail=0
	for d in 0 1 2; do
		expect "$out" "DMIC_AUD$d+0x04" 0x8f2300cc || fail=1
		expect "$out" "DMIC_AUD$d+0x08" 0x00001717 || fail=1
		expect "$out" "DMIC_AUD$d+0x10" 0x00000085 || fail=1
	done
	expect "$out" "SLIF+0x138" 0x73516420 || fail=1
	expect "$out" "SLIF+0x100" 0x00000000 || fail=1
	expect "$out" "SLIF+0x104" 0x00102010 || fail=1
	[ $fail = 0 ] || die "readback differs"
	;;
s7)
	stage 7
	sleep 0.4	# INPUT_EN follows after "VTS INIT MUTE MS" (250 ms)
	out=$(regs)
	say "$out"
	fail=0
	expect "$out" "SLIF+0x100" 0x00000101 || fail=1
	expect "$out" "SLIF+0x104" 0x0010200b || fail=1
	expect "$out" "SLIF+0x10c" 0x00000011 || fail=1
	expect "$out" "SLIF+0x114" 0x00000007 || fail=1
	for d in 0 1 2; do
		expect "$out" "DMIC_AUD$d+0x00" 0xa0030000 || fail=1
	done
	[ $fail = 0 ] || die "readback differs"
	;;
levels)
	[ "$(cat $D/test)" = 7 ] || die "only with the test held at stage 7"
	echo 0 > $P/trace_delay_ms
	mark "A4 levels: talk or tap near each microphone"
	for i in 1 2 3 4 5; do
		say "-- read $i"
		regs | grep -E 'SLIF\+0x(110|150|2[0-1][0-9a-f])'
		sleep 1
	done
	;;
stop)
	mark "A4 stop"
	loaded && echo 0 > $D/test
	since_mark "A4 stop"
	;;
rec)
	command -v arecord >/dev/null || die "no arecord (alsa-utils)"
	command -v python3 >/dev/null || die "no python3"
	[ "$(cat $D/test 2>/dev/null || echo 0)" = 0 ] || die "the self test holds the hardware: STAGE=stop"
	card=$(awk -v c="$CARD" '$0 ~ c {print $1; exit}' /proc/asound/cards)
	[ -n "$card" ] || die "no card matching $CARD in /proc/asound/cards"
	for m in 1 2 3; do
		for n in 1 2 3; do
			v=off; [ $n = $m ] && v=on
			amixer -q -c "$card" cset name="DMIC$n Capture Switch" $v ||
				die "no DMIC$n Capture Switch"
		done
		mark "A4 rec: DMIC$m alone, talk or tap near it for 5 s"
		f=/tmp/mic-a4-dmic$m.wav
		arecord -q -D "hw:$card,$DEV" -f S16_LE -r 48000 -c 4 -d 5 "$f" ||
			die "arecord failed"
		python3 - "$f" "$m" <<'EOF'
import math, struct, sys, wave
w = wave.open(sys.argv[1])
ch = w.getnchannels()
raw = w.readframes(w.getnframes())
n = len(raw) // (2 * ch)           # a short file: count what is there
d = struct.unpack('<%dh' % (n * ch), raw[:n * ch * 2])
for c in range(ch):
    s = d[c::ch][n // 10:] or [0]   # skip the first 0.5 s (bias, HPF settling)
    rms = math.sqrt(sum(x * x for x in s) / max(len(s), 1))
    peak = max((abs(x) for x in s), default=0)
    dc = sum(s) / max(len(s), 1)
    db = 20 * math.log10(rms / 32768) if rms else float('-inf')
    print('DMIC%s on: slot %d rms %.1f dBFS peak %d dc %.0f' % (sys.argv[2], c, db, peak, dc))
EOF
	done
	for n in 1 2 3; do amixer -q -c "$card" cset name="DMIC$n Capture Switch" off; done
	say "Pass: in each run, the slot of the microphone that was on (slot m-1) is"
	say "above -70 dBFS and reacts to tapping; slots 0-2 never sit at 0 or 32767;"
	say "slot 3 is always 0 (channel map: slot 3 <- input 6, no fourth decimator)."
	;;
diag)
	# During a real card recording (the card loaded, card-a3.sh probe done):
	# the Serial LIF, its clocks' Q-channels, the pads and the bias read back
	# while the stream runs. A 4 s ALSA buffer keeps arecord's read timeout
	# at ~4.4 s, so a stream without frames still lives long enough to read;
	# the driver also logs the readback 20 and 160 ms after stage 7.
	command -v arecord >/dev/null || die "no arecord (alsa-utils)"
	loaded || die "module not loaded"
	[ "$(cat $D/test)" = 0 ] || die "the self test holds the hardware: STAGE=stop"
	card=$(awk -v c="$CARD" '$0 ~ c {print $1; exit}' /proc/asound/cards)
	[ -n "$card" ] || card=0
	for n in 1 2 3; do
		amixer -q -c "$card" cset name="DMIC$n Capture Switch" on ||
			die "no DMIC$n Capture Switch"
	done
	echo 0 > $P/trace_delay_ms
	echo "$READ_FIFO" > $P/read_fifo
	echo 20 > $P/dump_ms
	# Experiments (default 0 = the vendor's values): CM ORs into
	# CONFIG_MASTER (0x100000 WS_MODE, 0x10000 BCLK_SEL), CTRL into CTRL
	echo "${CM:-0}" > $P/config_master_or
	echo "${CTRL:-0}" > $P/ctrl_or
	say "experiment: config_master_or=${CM:-0} ctrl_or=${CTRL:-0}"
	mark "A4 diag: 6 s from hw:$card,$DEV, talk or tap near the microphones"
	f=/tmp/mic-a4-diag.wav
	rm -f "$f"
	arecord -D "hw:$card,$DEV" -f S16_LE -r 48000 -c 4 -d 6 \
		--buffer-time=4000000 --period-time=100000 "$f" > /tmp/mic-a4-arecord.log 2>&1 &
	rec=$!
	sleep 0.5
	say "-- readback 0.5 s in (expect +0x100 0x101, +0x104 0x0010200b, +0x10c 0x11,"
	say "   +0x114 0x7, +0x138 0x73516420, DMIC_AUDn+0x00 0xa0030000)"
	cat $D/regs
	sleep 1
	say "-- 1.5 s in: what changed (sample count +0x110, DBG +0x150, FIFO, Q-channels)"
	cat $D/regs | grep -E 'SLIF\+0x(1[0-3][0-9a-f]|150|2[0-1][0-9a-f])|DBG_NFO|micbias'
	say "-- pads gpv0-0..5 while streaming (expect a mux owner and CON 0x2)"
	for p in /sys/kernel/debug/pinctrl/15320000.pinctrl*; do
		grep -E 'gpv0-[0-5]' "$p/pinmux-pins" "$p/pins" 2>/dev/null
	done
	say "-- microphone bias while streaming (expect vdd_ldo26 use count 1)"
	grep -E 'ldo26' /sys/kernel/debug/regulator/regulator_summary
	wait $rec
	echo 0 > $P/config_master_or
	echo 0 > $P/ctrl_or
	say "-- arecord: $(tr '\n' ' ' < /tmp/mic-a4-arecord.log)"
	for n in 1 2 3; do amixer -q -c "$card" cset name="DMIC$n Capture Switch" off; done
	say "-- log since the start (S2MPU faults expected 0)"
	since_mark "A4 diag" | grep -c 'S2MPU s2mpu-aud fault' || true
	since_mark "A4 diag" | grep -E 'slif|UAIF6|WDMA0|microphone bias|experiment'
	[ -s "$f" ] || die "no recording written"
	python3 - "$f" <<'EOF2'
import math, struct, sys, wave
try:
    w = wave.open(sys.argv[1])
    ch = w.getnchannels()
    raw = w.readframes(w.getnframes())
except Exception as e:          # header only, or cut short
    print('recording unreadable: %s' % e)
    sys.exit(0)
n = len(raw) // (2 * ch)
print('%d frames (%.2f s), %d channels' % (n, n / 48000.0, ch))
if not n:
    sys.exit(0)
d = struct.unpack('<%dh' % (n * ch), raw[:n * ch * 2])
for c in range(ch):
    s = d[c::ch][n // 10:] or d[c::ch]
    rms = math.sqrt(sum(x * x for x in s) / len(s))
    db = 20 * math.log10(rms / 32768) if rms else float('-inf')
    print('slot %d: rms %.1f dBFS, peak %d, nonzero %d of %d' %
          (c, db, max(abs(x) for x in s), sum(1 for x in s if x), len(s)))
EOF2
	;;
voice)
	# A 5 s voice recording as PipeWire would take it: 2 channels (slots 0
	# and 1: DMIC1, DMIC2) from hw:CARD,DEV. Talk normally at about 30 cm.
	# GAIN=n sets "VTS CONTROL DMIC AUD GAIN0..2" (default 57 = 43 dB,
	# inferred 6 dB coarse + 1 dB fine), MUTE=ms "VTS INIT MUTE MS"
	# (default 250). Pass: the first 50 ms are all 0 (muted), no clipped
	# sample, speech at -35 to -20 dBFS per 0.5 s, silence below -55 dBFS.
	command -v arecord >/dev/null || die "no arecord (alsa-utils)"
	card=$(awk -v c="$CARD" '$0 ~ c {print $1; exit}' /proc/asound/cards)
	[ -n "$card" ] || card=0
	for n in 1 2 3; do
		amixer -q -c "$card" cset name="DMIC$n Capture Switch" on ||
			die "no DMIC$n Capture Switch"
	done
	if [ -n "${GAIN:-}" ]; then
		for n in 0 1 2; do
			amixer -q -c "$card" cset name="VTS CONTROL DMIC AUD GAIN$n" "$GAIN"
		done
	fi
	[ -n "${MUTE:-}" ] && amixer -q -c "$card" cset name="VTS INIT MUTE MS" "$MUTE"
	say "gain $(amixer -c "$card" cget name='VTS CONTROL DMIC AUD GAIN0' | sed -n 's/.*: values=//p'), mute $(amixer -c "$card" cget name='VTS INIT MUTE MS' | sed -n 's/.*: values=//p') ms"
	mark "A4 voice: 5 s, speak normally at 30 cm"
	f=/tmp/mic-a4-voice.wav
	rm -f "$f"
	arecord -q -D "hw:$card,$DEV" -f S16_LE -r 48000 -c 2 -d 5 "$f" || die "arecord failed"
	for n in 1 2 3; do amixer -q -c "$card" cset name="DMIC$n Capture Switch" off; done
	since_mark "A4 voice" | grep -E 'slif.*(initial mute|stage 7)'
	python3 - "$f" <<'EOF2'
import math, struct, sys, wave
w = wave.open(sys.argv[1])
ch, r = w.getnchannels(), w.getframerate()
raw = w.readframes(w.getnframes())
n = len(raw) // (2 * ch)
d = struct.unpack('<%dh' % (n * ch), raw[:n * ch * 2])
db = lambda v: 20 * math.log10(v / 32768) if v else float('-inf')
print('%d frames (%.2f s), %d channels' % (n, n / r, ch))
for c in range(ch):
    s = d[c::ch]
    clip = sum(1 for x in s if abs(x) >= 32767)
    head = s[:r // 20]
    print('ch%d: %d clipped samples; first 50 ms: min %d max %d nonzero %d; first 16: %s'
          % (c, clip, min(head or [0]), max(head or [0]),
             sum(1 for x in head if x), list(s[:16])))
    for k in range(0, r // 20, r // 100):
        b = s[k:k + r // 100] or [0]
        print('  %2d ms: rms %.1f dBFS' % (k * 1000 // r, db(math.sqrt(sum(x * x for x in b) / len(b)))))
    for k in range(0, n, r // 2):
        b = s[k:k + r // 2]
        rms = math.sqrt(sum(x * x for x in b) / len(b))
        print('  %.1f s: rms %6.0f (%.1f dBFS) peak %5d' % (k / r, rms, db(rms), max(map(abs, b))))
EOF2
	;;
unload)
	mark "A4 unload"
	if loaded; then
		echo 0 > $D/test
		echo 0 > $P/trace_delay_ms
		echo 0 > $P/stop_after
	fi
	rmmod $MOD 2>/dev/null
	since_mark "A4 unload"
	;;
*) die "unknown STAGE=$STAGE" ;;
esac
