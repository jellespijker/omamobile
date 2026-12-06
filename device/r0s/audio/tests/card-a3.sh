#!/bin/bash
# SPDX-License-Identifier: MIT
#
# card-a3.sh: gates A3 (ALSA playback through the sound card to both
# CS35L41s) and A4 (capture from the three microphones), device/r0s/audio/
# PLAN.md, WS-A. The card is audio-graph-card2 ("Galaxy S22"): PCM 0 =
# RDMA0 -> SIFS0 -> UAIF1 (dsp_a, 4 x 32-bit slots, ABOX clock provider) ->
# cs35l41 Left (slot 0, earpiece) and Right (slot 1, bottom loudspeaker);
# PCM 1 = Serial LIF (clock provider, dsp_a, 4 x 16 bit) -> UAIF6 -> WDMA0.
# ABOX DSP core 0 is parked in a WFI loop at every ABOX enable
# (snd_soc_abox_lite cpu_park=1, default): without it no DMA moves (A2).
#
# Runs on the phone as root, one stage per call, `dmesg -w` streamed to the
# laptop first, the phone above 50 % on the charger, the user nearby:
#
#   tools/phone-ssh 'STAGE=pre bash -s' < device/r0s/audio/tests/card-a3.sh
#
# Needs: the exynos2200-r0s-audio DTB with the sound node enabled
# (&sound { status = "okay"; }), CONFIG_SND_AUDIO_GRAPH_CARD2=m,
# /etc/modprobe.d/omamobile-r0s-audio-test.conf without the blacklist lines
# for snd_soc_cs35l41*, snd_soc_abox_lite and snd_soc_exynos2200_slif but
# with "options snd_soc_cs35l41 boost_en=0"; alsa-utils and python3.
#
# Stages, in order:
#   pre     read-only: DT status, modules, modprobe.d, boost_en option
#   probe   modprobe the drivers and the card; the card registers. The
#           first ABOX enable of the boot (at card probe) makes the
#           firmware hand-off once (snd_soc_abox_lite fw_verify=1, default)
#           and then parks DSP core 0. Expect, in this order:
#           "fw: stage 1: calliope_sram.bin, 165120 bytes", "fw: stage 2:
#           ... sha256 matches", "fw: stage 3: HVC verify returned 0",
#           "fw: stage 4: HVC stage 2 returned 0: ABOX stage-2 access
#           allowed", "cpu: parking ... firmware hand-off: verified, stage 2
#           allowed", "cpu: AP write to SRAM 0 after the hypervisor verify",
#           "cpu 1: WFI loop at SRAM ... read back", "cpu 2: core 0 powered".
#           A hang right after "AP write to SRAM 0" means the hypervisor
#           protects SRAM after the verify (report it; fw_verify=0 is the
#           way back: playback only). Without the image: one "cannot load
#           calliope_sram.bin" line, then parking as before.
#           Expect: aplay -l "card N: S22 [Galaxy S22], device 0: ...",
#           arecord -l "device 1: ...", dmesg "UAIF1 with RDMA0",
#           "UAIF6 with WDMA0", both "cs35l41 ...: Cirrus Logic CS35L41
#           (35a40), Revision: A0", no "ASoC: ... failed" / "deferred" left
#   mixer   the minimum safe amplifier path, both amplifiers:
#             "<side> PCM Source" = ASP (no amplifier DSP: stock dev-handset
#               sets "Left PCM Source" ASP, mixer_paths.xml; speaker paths
#               use DSP with the protection firmware, which we don't run)
#             "<side> DSP1 Preload Switch" = off (stock sets 1 for DSP)
#             "<side> Analog PCM Volume" = 5 (mainline cs35l41.c
#               amp_gain_tlv, 0-20; stock gain-media-speaker 18, the
#               Pixel's no-protection media stage 10, AGENTS.md)
#             "<side> Digital PCM Volume" = 737 (the Pixel's media stage;
#               stock 817; mainline dig_vol_tlv)
#           Slot positions come from the card (set_tdm_slot: Left slot 0,
#           Right slot 1, as stock "ASPRX1 Slot Position"). Boost stays off
#           through the module option (boost_en=0).
#           Expect: amixer cget readback of each value
#   silent  aplay 1 s of digital silence, 2 x S16_LE, 48 kHz, to PCM 0:
#           DMA, routes, hw_params and the amplifiers' power-up without a
#           signal. Expect exit 0, no "underrun"/"xrun", dmesg
#           "UAIF1: format 0x..., ABOX clock provider" (at card probe),
#           "UAIF1: playback, 4 slots x 32 bit, 48000 Hz, bclk 6144000 Hz,
#           ABOX clock provider", "UAIF1: mux 73728000 Hz, bclk 6144000 Hz",
#           no "Enable(1) failed" from cs35l41, "route RDMA0 -> SPUS -> SIFS0 -> UAIF1,
#           4 x 32 bit, 48000 Hz, no ASRC", "RDMA0: buffer ..., 2 x 16 bit,
#           to 32 bit", "cpu 2: core 0 powered", no cs35l41 fault line
#   tone    SOUND=yes required (tell the user first): a 1 s 1 kHz sine at
#           -20 dBFS in the right channel only (slot 1, bottom
#           loudspeaker), left silent, played once with aplay. Expect a
#           quiet tone from the bottom speaker, same dmesg as silent
#   rec     A4: all three "DMICn Capture Switch" on, arecord 3 s, 4 x
#           S16_LE, 48 kHz from PCM 1, RMS/peak/DC per channel. Expect
#           dmesg "UAIF6: capture, 4 slots x 16 bit, 48000 Hz, ...,
#           ABOX clock consumer", "UAIF6: mux 100000000 Hz, bclk 100000000 Hz", "route UAIF6 -> NSRC0 -> SPUM -> SIFM0
#           -> WDMA0, 4 x 16 bit"; slots 0-2 (DMIC1-3, SLIF+0x138 map)
#           above -70 dBFS, slot 3 near silence, none stuck at 0 or 32767;
#           no new "S2MPU s2mpu-aud" fault line (the count before/after is
#           printed; after 32 faults the reporting interrupt is disabled
#           for the rest of the boot, so test writes on a fresh boot)
#   recdiag A4 diagnosis: snd_soc_abox_lite pcm_diag=1, then 1 s of
#           arecord (4 x S16_LE, 48 kHz, PCM 1) with all three DMICs on;
#           pcm_diag dumps WDMA0 (CTRL, BUF_*, STATUS, STATUS_ADD), UAIF6
#           CTRL0-2 and STATUS, the routes and SYSREG_AUD 0x400/0x520 at the
#           start, after 100 ms and at the stop. Read: WDMA0 STATUS bit 31
#           (PROGRESS) and STATUS_ADD moving = the engine runs; UAIF6
#           STATUS bit 1 = microphone FIFO error; "UAIF6: mux ... from <p>"
#           names the mux parent (must be the IOCLK_AUDIOCDCLK6 pad clock).
#           An arecord "read error: Input/output error" is ALSA's timeout
#           (pcm_lib.c wait_for_avail(): max(100 ms, buffer x 1.1 s / rate),
#           about 190 ms here) when the position never moves.
#   unload  rmmod the card and the drivers (the AUD domain stays on while
#           audio_off_allowed=0)
#
# Stop condition (any of): no new dmesg line for 10 s after a stage started
# (a hang: hold the power key, capture pstore, report the last line);
# "RDMA0 disable timeout", "PROGRESS still set after stop"; an
# "underrun"/"xrun"; a cs35l41 fault line ("Amp short error", "LBST error",
# "VBST Over Voltage", "DCM VBST Under Voltage", "Over temperature"); any
# "ASoC: error"/"failed" from the card; "fw_verify is set: cores not
# parked"; an SError or oops. Then STAGE=unload and report; after an RDMA
# stall, ~/omamobile-kernel/r0s-restart.sh before the next test.
#
# Risk: tone makes sound at -20 dBFS through the bottom loudspeaker with
# the boost converter off and a low analog gain; no protection firmware
# runs (SPEC ADR-2). Nothing here raises a volume above the mixer stage.

set -u
STAGE=${STAGE:-pre}
CARD=${CARD:-S22}
PLAY=${PLAY:-0}
CAP=${CAP:-1}
CONF=/etc/modprobe.d/omamobile-r0s-audio-test.conf
AMPS="Left Right"
W=/tmp/card-a3

say() { printf '%s\n' "$*"; }
die() { printf 'STOP: %s\n' "$*"; exit 1; }
mark() { echo "card-a3: $*" > /dev/kmsg; say "== $*"; }

dt_status() {
	local f
	f=$(find /proc/device-tree/ -maxdepth 3 -path "*$1/status" 2>/dev/null | head -n 1)
	[ -n "$f" ] && tr -d '\0' < "$f" || echo "missing ($1)"
}

card_index() {
	awk -v c="$CARD" '$0 ~ c && $1 ~ /^[0-9]+$/ {print $1; exit}' /proc/asound/cards
}

need_card() {
	c=$(card_index)
	[ -n "$c" ] || die "no card matching $CARD in /proc/asound/cards (STAGE=probe)"
}

check_dmesg() {
	local bad
	bad=$(dmesg | grep -E 'abox|cs35l41|slif|asoc|ASoC|audio-graph' |
		grep -E 'Enable\(1\) failed|event failed|off by more than|clock role|disable timeout|PROGRESS still set|Amp short error|LBST error|VBST Over Voltage|DCM VBST Under|Over temperature|ASoC: error|cores not parked|not granted|NOT in standby|Internal error|SError')
	[ -z "$bad" ] || { say "$bad"; return 1; }
}

since_mark() {
	dmesg | awk -v m="card-a3: $1" 'index($0, m) {p = 1; n = ""} p {n = n $0 "\n"} END {printf "%s", n}' |
		grep -E 'abox|cs35l41|slif|UAIF|RDMA|WDMA|route|cpu|ASoC|audio-graph'
}

# PipeWire/WirePlumber open and probe the card's PCMs: a test needs them idle
busy_check() {
	local pids
	pids=$(for f in /proc/[0-9]*/fd/*; do
		case $(readlink "$f" 2>/dev/null) in
		/dev/snd/pcmC"$c"D*) f=${f#/proc/}; echo "${f%%/*}" ;;
		esac
	done | sort -u | tr '\n' ' ')
	[ -z "$pids" ] || die "card $c in use by pid(s) $pids ($(for p in $pids; do cat /proc/"$p"/comm; done | tr '\n' ' ')): stop PipeWire/WirePlumber for the session first"
}

boost_check() {
	local b=/sys/module/snd_soc_cs35l41/parameters/boost_en
	[ -r $b ] || die "snd_soc_cs35l41 not loaded"
	case $(cat $b) in
	N|0) say "amplifier boost off (boost_en=$(cat $b))" ;;
	*) die "boost_en=$(cat $b): reload snd_soc_cs35l41 with boost_en=0" ;;
	esac
}

case $STAGE in
pre)
	mark "A3 pre: read-only checks"
	say "sound: $(dt_status /sound)"
	say "abox: $(dt_status abox@18c50000)  slif: $(dt_status codec@18f50000)"
	for m in snd-soc-abox-lite snd-soc-exynos2200-slif snd-soc-cs35l41-i2c snd-soc-audio-graph-card2; do
		if modinfo -n $m >/dev/null 2>&1; then say "module $m: present"; else die "module $m missing"; fi
	done
	lsmod | grep -E '^snd_soc_(abox_lite|exynos2200_slif|cs35l41|audio_graph_card2)' || say "none of the audio modules loaded"
	if [ -r $CONF ]; then
		grep -nE 'blacklist +snd[-_]soc[-_](cs35l41|abox[-_]lite|exynos2200[-_]slif)' $CONF &&
			die "$CONF still blacklists these modules"
		grep -qE 'options +snd[-_]soc[-_]cs35l41 .*boost_en=0' $CONF ||
			die "$CONF lacks 'options snd_soc_cs35l41 boost_en=0'"
		say "$CONF: no blacklist for the card modules, boost_en=0 kept"
	else
		die "no $CONF"
	fi
	if [ -e /lib/firmware/calliope_sram.bin ] || [ -e /usr/lib/firmware/calliope_sram.bin ]; then
		say "calliope_sram.bin present: the firmware hand-off opens the AUD S2MPU for writes"
	else
		say "WARN: no calliope_sram.bin in /lib/firmware: capture DMA writes will fault (playback works)"
	fi
	if ! command -v aplay >/dev/null || ! command -v arecord >/dev/null; then die "alsa-utils missing"; fi
	command -v python3 >/dev/null || die "python3 missing"
	say "Expect: sound okay, abox and slif okay, all four modules present"
	;;
probe)
	mark "A3 probe: drivers and card"
	modprobe snd-soc-cs35l41-i2c || die "modprobe snd-soc-cs35l41-i2c"
	modprobe snd-soc-abox-lite || die "modprobe snd-soc-abox-lite"
	modprobe snd-soc-exynos2200-slif || die "modprobe snd-soc-exynos2200-slif"
	modprobe snd-soc-audio-graph-card2 || die "modprobe snd-soc-audio-graph-card2"
	sleep 3
	boost_check
	say "cpu_park=$(cat /sys/module/snd_soc_abox_lite/parameters/cpu_park) fw_verify=$(cat /sys/module/snd_soc_abox_lite/parameters/fw_verify) (Y Y expected)"
	dmesg | grep -E 'abox-lite.*(fw: |cpu: |cpu [12]: )' | head -n 20
	cat /proc/asound/cards
	aplay -l
	arecord -l
	need_card
	amixer -c "$c" controls
	grep -E 'abox|amplifier|codec|sound' /sys/kernel/debug/devices_deferred 2>/dev/null && say "WARN: deferred devices above"
	check_dmesg || die "error lines above"
	;;
mixer)
	need_card
	mark "A3 mixer: ASP source, no DSP, low gain"
	boost_check
	for a in $AMPS; do
		amixer -q -c "$c" cset name="$a PCM Source" ASP || die "$a PCM Source"
		amixer -q -c "$c" cset name="$a DSP1 Preload Switch" off 2>/dev/null ||
			say "note: no $a DSP1 Preload Switch"
		amixer -q -c "$c" cset name="$a Analog PCM Volume" 5 || die "$a Analog PCM Volume"
		amixer -q -c "$c" cset name="$a Digital PCM Volume" 737 || die "$a Digital PCM Volume"
		for n in "PCM Source" "Analog PCM Volume" "Digital PCM Volume"; do
			say "$a $n: $(amixer -c "$c" cget name="$a $n" | sed -n 's/.*: values=//p')"
		done
	done
	;;
silent)
	need_card
	busy_check
	boost_check
	mark "A3 silent: 1 s of silence to hw:$c,$PLAY"
	aplay -D "hw:$c,$PLAY" -t raw -f S16_LE -c 2 -r 48000 -d 1 /dev/zero 2>&1 | tee $W.aplay
	grep -qiE 'underrun|xrun' $W.aplay && die "xrun"
	sleep 1
	since_mark "A3 silent"
	check_dmesg || die "error lines above"
	;;
tone)
	need_card
	busy_check
	[ "${SOUND:-}" = yes ] || die "tone makes sound: tell the user, then rerun with SOUND=yes"
	boost_check
	python3 -I - "$W-tone.wav" <<'EOF' || die "tone file"
import math, struct, sys, wave
rate, n, amp = 48000, 48000, 0.1          # 1 s, -20 dBFS peak
w = wave.open(sys.argv[1], 'wb')
w.setnchannels(2); w.setsampwidth(2); w.setframerate(rate)
fr = bytearray()
for i in range(n):
    v = int(round(amp * 32767 * math.sin(2 * math.pi * 1000 * i / rate)))
    fr += struct.pack('<hh', 0, v)       # left (earpiece) silent, right (bottom)
w.writeframes(bytes(fr)); w.close()
EOF
	mark "A3 tone: 1 s 1 kHz -20 dBFS, right channel, hw:$c,$PLAY"
	aplay -D "hw:$c,$PLAY" "$W-tone.wav" 2>&1 | tee $W.aplay
	grep -qiE 'underrun|xrun' $W.aplay && die "xrun"
	sleep 1
	since_mark "A3 tone"
	check_dmesg || die "error lines above"
	say "Heard from the bottom speaker? ask the user"
	;;
rec)
	need_card
	busy_check
	for n in 1 2 3; do
		amixer -q -c "$c" cset name="DMIC$n Capture Switch" on || die "no DMIC$n Capture Switch"
	done
	f0=$(dmesg | grep -c 'S2MPU s2mpu-aud.*fault')
	say "S2MPU s2mpu-aud fault lines before: $f0; $(grep -i 's2mpu' /proc/interrupts | grep -i aud | tr -s ' ')"
	mark "A4 rec: 3 s, 4 x S16_LE, hw:$c,$CAP"
	arecord -D "hw:$c,$CAP" -f S16_LE -c 4 -r 48000 -d 3 "$W-rec.wav" 2>&1 | tee $W.arecord
	grep -qiE 'overrun|xrun' $W.arecord && die "xrun"
	for n in 1 2 3; do amixer -q -c "$c" cset name="DMIC$n Capture Switch" off; done
	python3 -I - "$W-rec.wav" <<'EOF' || die "analysis"
import math, struct, sys, wave
w = wave.open(sys.argv[1])
n, ch = w.getnframes(), w.getnchannels()
d = struct.unpack('<%dh' % (n * ch), w.readframes(n))
print('%d frames, %d channels' % (n, ch))
for c in range(ch):
    s = d[c::ch][n // 6:]               # skip the first 0.5 s (bias, HPF)
    rms = math.sqrt(sum(x * x for x in s) / max(len(s), 1))
    peak = max((abs(x) for x in s), default=0)
    dc = sum(s) / max(len(s), 1)
    db = 20 * math.log10(rms / 32768) if rms else float('-inf')
    print('slot %d (%s): rms %.1f dBFS peak %d dc %.0f' %
          (c, 'DMIC%d' % (c + 1) if c < 3 else 'unused', db, peak, dc))
EOF
	since_mark "A4 rec"
	f1=$(dmesg | grep -c 'S2MPU s2mpu-aud.*fault')
	say "S2MPU s2mpu-aud fault lines after: $f1; $(grep -i 's2mpu' /proc/interrupts | grep -i aud | tr -s ' ')"
	[ "$f1" = "$f0" ] || die "WDMA0 writes faulted at the AUD S2MPU (firmware hand-off missing or not enough)"
	check_dmesg || die "error lines above"
	;;
recdiag)
	need_card
	busy_check
	pd=/sys/module/snd_soc_abox_lite/parameters/pcm_diag
	[ -e $pd ] || die "kernel without pcm_diag"
	for n in 1 2 3; do
		amixer -q -c "$c" cset name="DMIC$n Capture Switch" on || die "no DMIC$n Capture Switch"
	done
	echo Y > $pd
	mark "A4 recdiag: 1 s, 4 x S16_LE, hw:$c,$CAP, pcm_diag on"
	arecord -D "hw:$c,$CAP" -f S16_LE -c 4 -r 48000 -d 1 "$W-recdiag.wav" 2>&1 | tee $W.arecord
	echo N > $pd
	for n in 1 2 3; do amixer -q -c "$c" cset name="DMIC$n Capture Switch" off; done
	sleep 1
	dmesg | awk -v m="card-a3: A4 recdiag" 'index($0, m) {p = 1; n = ""} p {n = n $0 "\n"} END {printf "%s", n}' |
		grep -E 'diag|UAIF6|WDMA0|route|slif|cpu'
	check_dmesg || die "error lines above"
	;;
unload)
	mark "A3 unload"
	rmmod snd_soc_audio_graph_card2 2>/dev/null
	rmmod snd_soc_exynos2200_slif 2>/dev/null
	rmmod snd_soc_abox_lite_tone 2>/dev/null
	rmmod snd_soc_abox_lite 2>/dev/null
	rmmod snd_soc_cs35l41_i2c snd_soc_cs35l41 2>/dev/null
	lsmod | grep -E '^snd_soc_(abox_lite|exynos2200_slif|cs35l41|audio_graph_card2)' && say "WARN: still loaded"
	;;
*) die "unknown STAGE=$STAGE" ;;
esac
