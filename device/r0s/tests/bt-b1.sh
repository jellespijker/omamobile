#!/bin/bash
# SPDX-License-Identifier: MIT
#
# bt-b1.sh: gate B1 (device/r0s/HARDWARE-REMAINING.md section 2): why the
# QCA6490 (WCN6855 2.1, product 0x13, ROM 0x0201) Bluetooth half refuses
# the patch download, one experiment per boot. Kernel branch bt/b1
# (worktree ~/omamobile-kernel/wt/bt-b1, output ~/omamobile-kernel/out-bt).
#
# Runs on the phone as root, one stage per call, `dmesg -w` streamed to the
# laptop first:
#
#   tools/phone-ssh 'STAGE=pre bash -s' < device/r0s/tests/bt-b1.sh
#
# Needs: the bt/b1 kernel and its FULL module tarball installed (never two
# .ko files alone), the exynos2200-r0s-bt DTB (Wi-Fi off) or -radio DTB
# (Wi-Fi on, only for STAGE=wifi-on), hci_uart not loaded yet in this boot
# (each stage loads it once; a second load in the same boot is not a clean
# experiment, FORCE=1 overrides). Firmware: qca/wcnhpbtfw21.tlv and
# qca/hpbtfw21.tlv (r0s-firmware-wifi-bt.sh stages the stock file under both
# names; RAMPATCH=<name under qca/> picks another, NVM=<name> likewise).
#
# What the decode found (STAGE=base shows it on the phone): the reply to a
# patch segment is a Command Complete for 0xfc00 with parameters "00 1e 03".
# The stock HAL (PatchDLManager::GetVsHciEvent / HandleEdlCmdResEvt /
# DownloadAndCmdExeStatus in android.hardware.bluetooth@1.0-impl-qti.so) is
# in its "unified HCI" mode once the version reply came as a Command
# Complete, and then takes the TLV status from the Command Complete status
# byte (00 = success) and ignores the third byte. 0x03 is its
# SIGNATURE_ERROR only in the Vendor Specific Event layout. Mainline expects
# exactly two bytes and fails on the length. So the cheapest experiment is
# to accept the reply as stock does and see whether the patch version moves.
#
# Stages, cheapest first, one per boot (after `pre`):
#   pre       read-only: kernel, DT, modules and their new parameters,
#             firmware headers, loaded radio modules, pwrseq state
#   base      today's behaviour, with the new decode lines only
#             (log_replies=3): records the failing reply and its two readings
#   lenient   E4/E0: btqca tlv_reply_lenient=1 reread_version=2
#             log_replies=3 last_seg_wait_ms=${LAST_WAIT:-5000}
#             rampatch=hpbtfw21-r0s-stock.tlv nvm=hpnv21.bab (RAMPATCH=,
#             NVM= to change; empty for the driver's choice);
#             stock_post_nvm=1 (STOCK=0 drops it) and hci_uart log_ibs=1;
#             IBS=0 adds nvm_ibs=0 and hci_uart ibs_off=1 (no in-band
#             sleep on either side, as stock with its GPIO sleep).
#             PROBE=1 (default) adds post_nvm_probe=1; NVM_BAUD=0x11|0x0e
#             adds nvm_baud=; OPER=3000000 runs setup at 3 Mbaud
#             (oper_speed=). The UART counters are sampled every second.
#             RESET_FIRST=1 adds post_nvm_reset=1; ORDER=1 adds
#             stock_order=1; REREAD=0|1|2 sets reread_version (default 2).
#             SCAN=<speeds> adds post_nvm_scan= (after the probe, a version
#             read at each host speed); SCAN_PAUSE=<ms> the pause before it.
#             SLEEP=stock adds nvm_stock_sleep=1 (tag 27 as the stock HAL
#             writes it: out-of-band sleep) and implies IBS=0.
#             PRE=1 adds pre_patch_probe=1; WAKE=0|1|2 adds hci_uart
#             bt_wake= (2 = stock toggling); HOSTWAKE=1 adds log_host_wake=1.
#             WAKE/HOSTWAKE need the bt/b1 DTB (r0s,bt-wake-gpios).
#             NVM_PATCH=<tag:offset=value,...> adds nvm_patch= (the stock
#             XML's NVM overrides; tag 36 is the power configuration).
#             NVM_FILE=<name> adds nvm_patch_file= (from bt-nvm-xml2patch.py
#             patch); DUMP=1 adds nvm_dump=1; MAXBAUD=3200000 sets
#             samsung_tty max_baud first. The kernel logs "NVM as sent: N
#             bytes, crc32 X": compare with bt-nvm-xml2patch.py stock.
#             HONOUR=1 adds honour_dnld_mode=1 (no per-segment waits for
#             the patch, as stock at 3.2 Mbaud).
#             BDADDR=1 adds nvm_bdaddr_file=r0s-bdaddr (no CRC is logged
#             then); STOCKBAUD=1|2 adds stock_baud_switch= (2: the speed
#             change itself as stock); LOGBAUD=1 sets
#             samsung_tty log_baud. The btmon trace holds the NVM, and with
#             BDADDR=1 the address: keep it private. Lenient also waits for every segment's
#             reply (run 1 on 2026-12-05 showed the chip answers each one
#             and that not waiting desynchronises every later command)
#   cold      E1: hci_uart cold_cycle_ms=${COLD_MS:-1500} cold_cycle_probe=1,
#             btqca ack_each_segment=1 log_replies=3, pwrseq verbose=1.
#             Run it with the -bt DTB and ath11k not loaded, so the supply
#             switch really drops. LENIENT=1 adds tlv_reply_lenient=1;
#             RETRY_COLD=1 adds cold_cycle_retries=1 (cycle before each retry)
#   pcfg      E2: btqca patch_config=${PCFG:-1} ack_each_segment=1
#             log_replies=3 (EDL 0x28 "28 01 00 00 00" before the patch).
#             Expected to change nothing: stock sends it only before an
#             ELF patch (file starts 7f 45 4c 46), never before a TLV one
#   wlanen    E3a: pwrseq wlan_en_for_bt=1 (WLAN_EN up with BT_EN, as on
#             stock where the Wi-Fi driver raised it first), Wi-Fi driver
#             not loaded. Same btqca options as `cold` without the cycle
#   wifi-on   E3b: -radio DTB, ath11k_pci loaded and its firmware up
#             (wlan0 present) before hci_uart loads; btqca options as cold
#   up        after a stage that reached "QCA setup on UART is completed":
#             power the adapter on and scan for 10 s (bluetoothctl)
#   bdaddr    read-only: the stock Bluetooth address from efs
#             (/bluetooth/bt_addr, via debugfs on the read-only partition)
#             into /usr/lib/firmware/qca/r0s-bdaddr (0600, never printed)
#   collect   print this boot's BT lines again
#
# Any stage takes EXTRA_BTQCA="k=v ..." and EXTRA_HCI="k=v ..." for more
# module parameters.
#
# Expected (pass) lines, per stage:
#   pre      "btqca parameters: ... tlv_reply_lenient ...",
#            "hci_uart parameters: ... cold_cycle_ms ...",
#            "pwrseq parameters: ... wlan_en_for_bt ...",
#            firmware header lines "product 0x0013 rom 0x0201"
#   base     "QCA Product ID   :0x00000013", "QCA ROM Version  :0x00000201",
#            "QCA r0s: segment N reply (3 bytes): 00 1e 03" (or 2 bytes:
#            then the chip changed and the old analysis must be redone),
#            "Command Complete status 0x00 (stock HAL: success), extra byte
#            0x03 (SIGNATURE_ERROR only in the VSE layout)"
#   lenient  "QCA r0s: patch file ... / NVM file qca/hpnv21.bab (module parameter)",
#            "QCA r0s: waiting for every segment's reply (file download mode 3)",
#            "QCA r0s: segment 0 reply (3 bytes): 00 1e 03" (also 1, 2, last),
#            "QCA r0s: segment 0 accepted as the stock HAL does: status
#            0x00, extra byte 0x03 ignored", about 20-30 s of download,
#            "QCA r0s: last segment 805 (... bytes) sent without a wait;
#            sleeping 5000 ms", "QCA r0s: event while watching (7 bytes):
#            ff 05 00 00 00 13 01" (run 3: the chip's answer ~140 ms after
#            the last segment), "done waiting after the last segment
#            (vendor event seen)",
#            "QCA r0s: qca/hpbtfw21-r0s-stock.tlv sent; 805 segment replies ...",
#            "QCA r0s: version reply (N bytes): 00 19 ...",
#            "QCA r0s: qca/....tlv sent; N segment replies carried an extra byte",
#            "QCA r0s: patch version after the patch download 0x687c
#            (before 0x....): patch applied" (0x687c = stock file; 0x8674 =
#            linux-firmware wcnhpbtfw21.tlv; 0x3a98 = linux-firmware
#            hpbtfw21.tlv), the NVM download with the same vendor event,
#            "QCA r0s: NVM tag 17 file 15 11 22 00 2e 00, baud byte set to
#            0x00, in-band sleep bit set|as in the file",
#            "QCA r0s: stock GetBuildInfoReq reply (N bytes): 00 20 ...",
#            "... GetAddOnFeatureList reply ...", "... GetOTPBytesInfo reply ...",
#            any "r0s: controller sent in-band SLEEP_IND (0xfe)" (then the
#            controller sleeps and HCI_Reset needs a wake: run IBS=0),
#            "QCA r0s: sent 0xfc17 00 00 as the stock HAL does, no wait (0)",
#            no "tx timeout", "QCA r0s: patch version after setup 0x687c",
#            "QCA setup on UART is completed", then hci0 in
#            `btmgmt info` / `bluetoothctl list`
#   cold     "r0s cold cycle: CTS 1 before, powering off for 1500 ms",
#            "r0s: BT_EN 0", "r0s: supplies off" (absent = Wi-Fi holds them),
#            "r0s cold cycle: no answer while off (-110): the power control
#            reaches the controller" with "command 0xfc00 tx timeout",
#            "r0s cold cycle: CTS 0 after 1500 ms off",
#            "r0s: supplies on (0), off for ~1500 ms before",
#            "r0s: BT_EN 1 after ... ms low; WLAN_EN 0; cold (supplies were off) start",
#            "QCA r0s: segment 0 reply (3 bytes): ..." (the very first
#            segment's reply after a cold start)
#   pcfg     "QCA r0s: sending patch config 28 01 00 00 00",
#            "QCA r0s: patch config reply (N bytes): 00 28 ..."
#   wlanen   "r0s: WLAN_EN 1 for Bluetooth (wlan_en_for_bt)",
#            "r0s: BT_EN 1 after ... ms low; WLAN_EN 1; ..."
#   wifi-on  "r0s: BT_EN 1 ... WLAN_EN 1; warm (supplies stayed on) start"
#   up       "Powered: yes", devices in the scan
#
# Reading the result:
#   - lenient reaches "patch applied" and "setup ... completed": the
#     rejection was only mainline's length check. Next: a proper patch
#     (accept a longer reply for WCN6855), NVM choice (stock hpnv21.bab).
#   - lenient accepts every segment but the patch version stays "unchanged"
#     or HCI_RESET / the NVM fails: the extra byte is a real refusal; then
#     cold, pcfg, wlanen and wifi-on in that order.
#   - cold: "the controller answered while off" means BT_EN and the supply
#     switch do not reach the chip (s2mps26 GPIO or gpm10-1): fix that
#     first, every other result is from a chip that was never reset.
#   - a "segment 0 reply" that differs from later ones after a cold start
#     means the chip latched a failure in an earlier attempt.
#
# Stop condition: no new BT line for 30 s after a stage started with the
# module still loading (`ps` shows modprobe in D state): leave it, do not
# rmmod (the UART close can wait on a controller that holds its RTS);
# reboot. Also stop on an oops or "Internal error". The phone's other
# functions do not depend on any of this.
#
# Rollback: reboot. Nothing persists: the stages write no file outside
# /tmp, no module option file, and send nothing to the chip beyond what
# hci_qca sends at setup (plus one version query while it is off in cold).
#
# Risk: low. Patch RAM only; the chip has no flash to write. The power
# experiments switch the chip's own supply and enables, as setup does.

set -u
STAGE=${STAGE:-pre}
P_SEQ=/sys/module/pwrseq_qcom_wcn/parameters
LOG=/tmp/bt-b1-$STAGE-$(date +%H%M%S)

say() { printf '%s\n' "$*"; }
die() { printf 'STOP: %s\n' "$*"; exit 1; }
mark() { echo "bt-b1: $*" > /dev/kmsg; say "== $*"; }

dt_status() {
	local f
	f=$(find /proc/device-tree/ -maxdepth 5 -path "*$1/status" 2>/dev/null | head -n 1)
	[ -n "$f" ] && tr -d '\0' < "$f" || echo "missing ($1)"
}

fw_header() {
	# TLV patch header: type at 0, product at 0x10, ROM at 0x12, patch
	# version at 0x14 (little endian)
	local f=/usr/lib/firmware/qca/$1 b
	if [ -r "$f" ]; then
		b=$(od -A n -t x1 -N 24 "$f" | tr -s ' \n' ' ')
	elif [ -r "$f.zst" ]; then
		b=$(zstd -dc "$f.zst" | od -A n -t x1 -N 24 | tr -s ' \n' ' ')
		f=$f.zst
	else
		say "$1: missing"
		return
	fi
	# shellcheck disable=SC2086
	set -- $b
	say "$f: type 0x$1 product 0x${18}${17} rom 0x${20}${19} patch 0x${22}${21} download_mode 0x${15}"
}

lines() {
	# This boot's kernel lines since the stage's mark
	dmesg | awk -v m="bt-b1: $1" 'index($0, m) {p = 1; n = ""} p {n = n $0 "\n"} END {printf "%s", n}' |
		grep -E 'bt-b1|Bluetooth|hci0|QCA|qca|r0s|pwrseq|wcn6855|serial@10840000|10840000|tx timeout|Internal error|Oops'
}

modparams() {
	# $1 module, $2 parameter that must exist
	modinfo -p "$1" 2>/dev/null | cut -d: -f1 | tr '\n' ' '
}

require_fresh() {
	if lsmod | grep -qE '^hci_uart '; then
		[ "${FORCE:-0}" = 1 ] || die "hci_uart already loaded in this boot: reboot (or FORCE=1)"
		say "FORCE=1: hci_uart already loaded; this is not a clean experiment"
	fi
}

load_base() {
	# The pieces under hci_uart, in order; modprobe by name ignores the
	# bring-up blacklist
	local m
	for m in gpio_s2mps26_acpm exynos_usi; do
		modprobe "$m" 2>/dev/null || say "note: modprobe $m failed (built in?)"
	done
	if lsmod | grep -qE '^pwrseq_qcom_wcn '; then
		echo "${SEQ_VERBOSE:-1}" > $P_SEQ/verbose
		echo "${WLAN_EN_FOR_BT:-0}" > $P_SEQ/wlan_en_for_bt
		[ -n "${BT_OFF_MS:-}" ] && echo "$BT_OFF_MS" > $P_SEQ/bt_off_ms
	else
		# shellcheck disable=SC2086
		modprobe pwrseq_qcom_wcn verbose="${SEQ_VERBOSE:-1}" \
			wlan_en_for_bt="${WLAN_EN_FOR_BT:-0}" ${BT_OFF_MS:+bt_off_ms=$BT_OFF_MS} ||
			die "modprobe pwrseq_qcom_wcn"
	fi
	say "pwrseq: verbose=$(cat $P_SEQ/verbose) wlan_en_for_bt=$(cat $P_SEQ/wlan_en_for_bt) bt_off_ms=$(cat $P_SEQ/bt_off_ms)"
}

run() {
	# $1 label; BTQCA and HCI hold the module parameters
	local label=$1
	require_fresh
	load_base
	[ -n "${RAMPATCH:-}" ] && BTQCA="$BTQCA rampatch=$RAMPATCH"
	[ -n "${NVM:-}" ] && BTQCA="$BTQCA nvm=$NVM"
	BTQCA="$BTQCA ${EXTRA_BTQCA:-}"
	HCI="$HCI ${EXTRA_HCI:-}"
	if command -v btmon >/dev/null; then
		btmon -w "$LOG.snoop" >/dev/null 2>&1 &
		BTMON=$!
		sleep 1
	fi
	# The Bluetooth UART's counters (tx, rx, framing/overrun/parity errors,
	# breaks) once a second: a speed mismatch shows as rx bytes with fe:
	(
		while :; do
			printf '%s ' "$(cut -d' ' -f1 /proc/uptime)"
			grep -h 10840000 /proc/tty/driver/* 2>/dev/null | head -n 1
			sleep 1
		done
	) > "$LOG.uart" 2>&1 &
	UARTMON=$!
	mark "$label: modprobe btqca $BTQCA; modprobe hci_uart $HCI"
	# shellcheck disable=SC2086
	modprobe btqca $BTQCA || die "modprobe btqca"
	# shellcheck disable=SC2086
	modprobe hci_uart $HCI || die "modprobe hci_uart"
	# Setup runs at registration; give it the cold cycle, the probe's 2 s
	# timeout and a full download at 115200 baud (~20 s for 196 KiB)
	sleep "${WAIT:-60}"
	[ -n "${BTMON:-}" ] && kill "$BTMON" 2>/dev/null
	kill "$UARTMON" 2>/dev/null
	lines "$label" | tee "$LOG.log"
	say "-- UART counters (first, every change of fe/oe/pe/brk, last):"
	awk '{ e = ""; for (i = 1; i <= NF; i++) if ($i ~ /^(fe|oe|pe|brk):/) e = e " " $i }
	     NR == 1 || e != pe { print; pe = e } { last = $0 } END { print last }' "$LOG.uart" | tee -a "$LOG.log"
	say "-- saved $LOG.log${BTMON:+ and $LOG.snoop (btmon -r)}"
	verdict "$LOG.log"
}

verdict() {
	local f=$1
	grep -q 'answered while off' "$f" && say "VERDICT: power control does not reach the chip"
	grep -q 'patch applied' "$f" && say "VERDICT: patch applied"
	grep -q 'patch version .* unchanged' "$f" && say "VERDICT: download accepted but patch version unchanged"
	grep -q 'QCA setup on UART is completed' "$f" && say "VERDICT: setup completed; next STAGE=up"
	grep -qE 'size mismatch|stopped at segment' "$f" && say "VERDICT: download refused (see the reply lines)"
	grep -qE 'Internal error|Oops' "$f" && say "VERDICT: STOP, kernel error"
	return 0
}

case $STAGE in
pre)
	mark "B1 pre: read-only checks"
	say "kernel: $(uname -r)"
	say "bluetooth node: $(dt_status serial@10840000/bluetooth)"
	say "wcn6855-pmu: $(dt_status wcn6855-pmu)"
	say "regulator-wlan: $(dt_status regulator-wlan)"
	say "pcie (Wi-Fi): $(dt_status pcie@113b0000)"
	say "btqca parameters: $(modparams btqca)"
	say "hci_uart parameters: $(modparams hci_uart)"
	say "pwrseq parameters: $(modparams pwrseq_qcom_wcn)"
	modinfo -p btqca 2>/dev/null | grep -q tlv_reply_lenient ||
		die "btqca without the B1 parameters: install the bt/b1 kernel and its modules"
	for f in wcnhpbtfw21.tlv hpbtfw21.tlv; do fw_header "$f"; done
	say "(linux-firmware: wcnhpbtfw21 patch 0x8674, hpbtfw21 0x3a98; stock 0x687c)"
	say "NVM files: $(cd /usr/lib/firmware/qca 2>/dev/null && echo hpnv21* wcnhpnv21*)"
	empty=$(find /usr/lib/firmware/qca -maxdepth 1 -name '*hpnv21*' -size 0 2>/dev/null | tr '\n' ' ')
	[ -n "$empty" ] && say "WARN: 0-byte NVM files (the driver fails them with -22): $empty"
	if [ -s /usr/lib/firmware/qca/hpbtfw21-r0s-stock.tlv ]; then
		fw_header hpbtfw21-r0s-stock.tlv
		say "stock patch: $(sha256sum /usr/lib/firmware/qca/hpbtfw21-r0s-stock.tlv | cut -c1-16)... (expect 00d250cddddbf62e)"
	else
		say "WARN: qca/hpbtfw21-r0s-stock.tlv missing: the lenient stage uses it"
	fi
	if [ -s /usr/lib/firmware/qca/hpnv21.bab ]; then
		say "stock NVM: $(sha256sum /usr/lib/firmware/qca/hpnv21.bab | cut -c1-16)... (expect 66bbfd26f80dc4c4)"
	else
		say "WARN: qca/hpnv21.bab missing or empty: the lenient stage uses it"
	fi
	lsmod | grep -E '^(hci_uart|btqca|ath11k|ath11k_pci|pwrseq_qcom_wcn|pci_pwrctrl_pwrseq) ' ||
		say "no radio module loaded"
	[ -r /sys/kernel/debug/pwrseq ] && cat /sys/kernel/debug/pwrseq
	# BT_WAKE (gpc8-1, peric2) and HOST_WAKE (gpa0-3, alive). Opt-in
	# (PINS=1): reading a controller's pinconf reads every pin's
	# registers, and a read across all controllers once reset the phone;
	# this reads two, one at a time
	[ "${PINS:-0}" = 1 ] && for c in 11c30000 15850000; do
		d=$(ls -d /sys/kernel/debug/pinctrl/*"$c"* 2>/dev/null | head -n 1)
		[ -n "$d" ] || { say "pinctrl $c: not in debugfs"; continue; }
		grep -E 'gpc8-1|gpa0-3' "$d/pins" 2>/dev/null | head -n 2
		grep -E 'gpc8-1|gpa0-3' "$d/pinconf-pins" 2>/dev/null | head -n 2
	done
	ip -br link 2>/dev/null | grep -E '^wl' || say "no wlan interface"
	say "Expect: bluetooth node and wcn6855-pmu okay; the three parameter lists;"
	say "product 0x0013 rom 0x0201 in the patch headers; hci_uart not loaded"
	;;
base)
	BTQCA="log_replies=3" HCI="" run "B1 base"
	;;
lenient)
	# lenient waits for every segment's reply by itself; stock's NVM for a
	# non-GlobalFoundries 2.1 chip is hpnv21.bab (the HAL's patch map)
	NVM=${NVM-hpnv21.bab}
	# the phone's own stock patch (0x687c), staged under a name no
	# package owns; RAMPATCH= (empty) for the driver's choice
	RAMPATCH=${RAMPATCH-hpbtfw21-r0s-stock.tlv}
	BTQCA="tlv_reply_lenient=1 reread_version=${REREAD:-2} log_replies=3 last_seg_wait_ms=${LAST_WAIT:-5000}"
	# RESET_FIRST=1: HCI_Reset first after the NVM; ORDER=1: stock order
	# (board ID read after the patch, no 0xfc17; use with REREAD=1 PROBE=0)
	[ "${RESET_FIRST:-0}" = 1 ] && BTQCA="$BTQCA post_nvm_reset=1"
	[ "${ORDER:-0}" = 1 ] && BTQCA="$BTQCA stock_order=1"
	# SCAN="115200,3000000,...": after the probe, read the version at each
	# host speed (needs PROBE=1, which takes the one answered command);
	# SCAN_PAUSE=<ms> waits before it (default 300)
	if [ -n "${SCAN:-}" ]; then
		BTQCA="$BTQCA post_nvm_scan=$SCAN post_nvm_scan_pause_ms=${SCAN_PAUSE:-300}"
	fi
	# the stock HAL's commands between the NVM and HCI_Reset (STOCK=0: off)
	[ "${STOCK:-1}" = 1 ] && BTQCA="$BTQCA stock_post_nvm=1"
	# IBS=0: in-band sleep off on both sides, as stock (GPIO sleep)
	LHCI="log_ibs=1"
	# PROBE=1 (default): version read right after the NVM, then at the
	# NVM speed; NVM_BAUD=<code> writes that baud code into NVM tag 17
	# (0x11 = stock 3.2M, 0x0e = 3M); OPER=<baud> runs setup at that speed
	[ "${PROBE:-1}" = 1 ] && BTQCA="$BTQCA post_nvm_probe=1"
	[ -n "${NVM_BAUD:-}" ] && BTQCA="$BTQCA nvm_baud=$NVM_BAUD"
	[ -n "${OPER:-}" ] && LHCI="$LHCI oper_speed=$OPER"
	# PRE=1: board ID, build info and HCI_Read_Local_Version before the
	# patch; WAKE=-1|0|1|2: BT_WAKE left/low/high/stock toggling;
	# HOSTWAKE=1: log HOST_WAKE edges
	[ "${PRE:-0}" = 1 ] && BTQCA="$BTQCA pre_patch_probe=1"
	# NVM_PATCH="tag:offset=value,...": NVM byte overrides, e.g. stock's
	# bt_nvm_loading.xml tag 36 (external power configuration):
	# NVM_PATCH=36:12=0x40,36:13=0x04
	[ -n "${NVM_PATCH:-}" ] && BTQCA="$BTQCA nvm_patch=$NVM_PATCH"
	# NVM_FILE=<name under qca/>: overrides from bt-nvm-xml2patch.py;
	# DUMP=1 logs the NVM as sent; MAXBAUD=<baud> lifts the serial
	# driver's 3000000 limit (samsung_tty max_baud), for SCAN=...,3200000
	[ -n "${NVM_FILE:-}" ] && BTQCA="$BTQCA nvm_patch_file=$NVM_FILE"
	[ "${DUMP:-0}" = 1 ] && BTQCA="$BTQCA nvm_dump=1"
	# BDADDR=1: the phone's address (STAGE=bdaddr) into NVM tag 2;
	# STOCKBAUD=1: wait for the vendor event after the speed change as
	# stock does; LOGBAUD=1: log the serial divider for every rate change
	[ "${BDADDR:-0}" = 1 ] && BTQCA="$BTQCA nvm_bdaddr_file=r0s-bdaddr"
	# HONOUR=1: send the patch without waiting per segment, as stock does
	# after its speed change (the file's download mode 3)
	[ "${HONOUR:-0}" = 1 ] && BTQCA="$BTQCA honour_dnld_mode=1"
	[ "${STOCKBAUD:-0}" != 0 ] && LHCI="$LHCI stock_baud_switch=$STOCKBAUD"
	# TTYTRACE=1: samsung_tty trace (UFSTAT/UMCON/UMSTAT, i.e. FIFO, RTS
	# and CTS, and the tx/rx counts at every termios change and flush)
	if [ "${TTYTRACE:-0}" = 1 ]; then
		echo 1 > /sys/module/samsung_tty/parameters/trace ||
			die "samsung_tty without trace"
	fi
	if [ "${LOGBAUD:-0}" = 1 ]; then
		echo 1 > /sys/module/samsung_tty/parameters/log_baud ||
			die "samsung_tty without log_baud"
	fi
	if [ -n "${MAXBAUD:-}" ]; then
		echo "$MAXBAUD" > /sys/module/samsung_tty/parameters/max_baud ||
			die "samsung_tty without max_baud"
		say "samsung_tty max_baud=$(cat /sys/module/samsung_tty/parameters/max_baud)"
	fi
	[ -n "${WAKE:-}" ] && LHCI_WAKE="bt_wake=$WAKE"
	[ "${HOSTWAKE:-0}" = 1 ] && LHCI_WAKE="${LHCI_WAKE:-} log_host_wake=1"
	# SLEEP=stock: NVM tag 27 as stock writes it (out-of-band sleep on
	# chip GPIOs 9/8), with in-band sleep off on both sides (implies IBS=0)
	if [ "${SLEEP:-}" = stock ]; then
		BTQCA="$BTQCA nvm_stock_sleep=1"
		IBS=0
	fi
	if [ "${IBS:-1}" = 0 ]; then
		BTQCA="$BTQCA nvm_ibs=0"
		LHCI="$LHCI ibs_off=1"
	fi
	HCI="$LHCI ${LHCI_WAKE:-}" run "B1 lenient"
	;;
cold)
	lsmod | grep -qE '^ath11k' && say "WARN: ath11k loaded: the supplies stay on, only BT_EN cycles"
	BTQCA="ack_each_segment=1 log_replies=3"
	[ "${LENIENT:-0}" = 1 ] && BTQCA="$BTQCA tlv_reply_lenient=1 reread_version=2"
	HCI="cold_cycle_ms=${COLD_MS:-1500} cold_cycle_probe=1"
	[ "${RETRY_COLD:-0}" = 1 ] && HCI="$HCI cold_cycle_retries=1"
	HCI="$HCI" run "B1 cold"
	;;
pcfg)
	BTQCA="patch_config=${PCFG:-1} ack_each_segment=1 log_replies=3"
	[ "${LENIENT:-0}" = 1 ] && BTQCA="$BTQCA tlv_reply_lenient=1 reread_version=2"
	HCI="" run "B1 pcfg"
	;;
wlanen)
	lsmod | grep -qE '^ath11k' && die "ath11k loaded: wlanen is for Wi-Fi off; use wifi-on"
	BTQCA="ack_each_segment=1 log_replies=3"
	[ "${LENIENT:-0}" = 1 ] && BTQCA="$BTQCA tlv_reply_lenient=1 reread_version=2"
	WLAN_EN_FOR_BT=1 HCI="" run "B1 wlanen"
	;;
wifi-on)
	ip -br link | grep -qE '^wl' || die "no wlan interface: boot the -radio DTB with ath11k_pci loaded"
	BTQCA="ack_each_segment=1 log_replies=3"
	[ "${LENIENT:-0}" = 1 ] && BTQCA="$BTQCA tlv_reply_lenient=1 reread_version=2"
	HCI="" run "B1 wifi-on"
	;;
bdaddr)
	# Read-only: the stock address file from the efs partition, with
	# debugfs (opens the device read-only; nothing is mounted), into a
	# root-only file the kernel reads as qca/r0s-bdaddr. Never printed.
	dev=""
	for u in /sys/class/block/*/uevent; do
		grep -qx 'PARTNAME=efs' "$u" && dev=/dev/$(sed -n 's/^DEVNAME=//p' "$u")
	done
	[ -n "$dev" ] || die "no efs partition"
	[ "$(cat "/sys/class/block/${dev#/dev/}/ro")" = 1 ] || die "$dev is not read-only: not touching it"
	command -v debugfs >/dev/null || die "debugfs (e2fsprogs) missing"
	umask 077
	out=/usr/lib/firmware/qca/r0s-bdaddr
	debugfs -R 'cat /bluetooth/bt_addr' "$dev" 2>/dev/null > "$out.tmp" || die "debugfs failed"
	n=$(tr -cd '0-9A-Fa-f' < "$out.tmp" | wc -c)
	[ "$n" -ge 12 ] || { rm -f "$out.tmp"; die "no address read ($n hex digits)"; }
	mv "$out.tmp" "$out"
	chmod 0600 "$out"
	say "address stored in $out (root only, $n hex digits; not shown)"
	;;
up)
	lsmod | grep -qE '^hci_uart ' || die "hci_uart not loaded: run a stage first"
	mark "B1 up: power on and scan"
	if command -v hciconfig >/dev/null; then
		hciconfig hci0 up
		hciconfig hci0 | sed -E 's/([0-9A-F]{2}:){5}[0-9A-F]{2}/<addr>/g'
	fi
	timeout 20 bluetoothctl power on
	timeout 20 bluetoothctl --timeout 10 scan on
	timeout 10 bluetoothctl show | grep -E 'Powered|Name|Address' | sed -E 's/([0-9A-F]{2}:){5}[0-9A-F]{2}/<addr>/g'
	lines "B1 up"
	;;
collect)
	dmesg | grep -E 'bt-b1|Bluetooth|hci0|QCA|r0s: |r0s cold|tx timeout'
	;;
*)
	die "unknown STAGE=$STAGE"
	;;
esac
