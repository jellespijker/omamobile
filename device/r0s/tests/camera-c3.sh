#!/bin/bash
# SPDX-License-Identifier: MIT
#
# camera-c3.sh: camera stage C3 (CAMERAS.md "C3: rear cameras"): the C1/C2
# stages of camera-c2.sh for any camera the DTB describes, picked with
# SENSOR=. C1 (`sensor`): power the sensor and read its chip ID over I2C;
# C2 (`link`, `frame`): one raw frame through its CSIS link and the CSIS
# WDMA into DRAM, without the Samsung ISP.
#
#   SENSOR=tele   Samsung S5K3K1, rear 3x tele: hsi2c_17 @0x2d, CSIS3 /
#                 DC-PHY slave 3, D-PHY 4 lanes at 2304 Mbps, GBRG
#                 (default)
#   SENSOR=front  Sony IMX374 (the C2 path, as camera-c2.sh): hsi2c_7
#                 @0x10, CSIS0 / slave 0, D-PHY 4 lanes at 1721.6 Mbps, GRBG
#   SENSOR=ultrawide  Samsung S5K2LA, rear ultrawide (camera C4): hsi2c_30
#                 @0x10 (CMGP), CSIS1 / DC-PHY slave 1, C-PHY 3 trios at
#                 2329.6 Msps, 2016x1512 binned at 30 fps, GRBG
#   SENSOR=wide   Samsung S5KGN3, rear wide/main (camera C5): hsi2c_16
#                 @0x10, CSIS2 / DC-PHY slave 2, C-PHY 3 trios at 2585.6
#                 Msps, scrambled, LRTE, 2040x1532 binned at 30 fps, GBRG
#
# Kernel: branch camera/rear (usb/host2 + the tele), DTB
# exynos2200-r0s-camera-c3-hvc-usbhost.dtb (or -camera-c3.dtb); for
# SENSOR=ultrawide branch camera/uw, DTB
# exynos2200-r0s-camera-c4-hvc-usbhost.dtb (the c3 board plus the
# ultrawide; tele and front work on it too); for SENSOR=wide branch
# camera/wide, DTB exynos2200-r0s-camera-c5-hvc-usbhost.dtb (c4 plus the
# wide); modules
# s2mpb02-regulator, s5k3k1 (CONFIG_VIDEO_S5K3K1=m), s5k2la
# (CONFIG_VIDEO_S5K2LA=m), s5kgn3 (CONFIG_VIDEO_S5KGN3=m) or imx374,
# phy-gs201-mipi-dcphy-rx, gs201-csis. Needs v4l-utils (media-ctl,
# v4l2-ctl) on the phone. Runs on the phone as root, one stage per call,
# `dmesg -w` streamed to the laptop first:
#
#   tools/phone-ssh 'SENSOR=tele STAGE=setup bash -s' < device/r0s/tests/camera-c3.sh
#
# Stages, in order (one boot; every stage only adds to the one before; one
# SENSOR per boot):
#   setup  writes /etc/modprobe.d/omamobile-r0s-camera-test.conf so none of
#          the camera modules autoloads (imx374 and s5k3k1 included);
#          reboot once if one is loaded now
#   pre    read-only: the sensor's and its link's DT nodes, PMU status of
#          NOCL1C/CSIS/ALLCSIS, CMA free, v4l-utils present
#   pmic   s2mpb02-regulator: BB on at 3.4 V; then every described S2MPB02
#          output's voltage (as programmed at registration, still off) and
#          state checked against the stock values; STOP on any difference
#   sensor the sensor driver: powers the sensor, reads its chip ID, registers
#          the subdev, powers it down after 1 s (runtime PM)
#   power  phy-gs201-mipi-dcphy-rx (pd_nocl1c, pd_csis, pd_allcsis on)
#   csis   gs201-csis: both links' devices probe; the SENSOR's builds its
#          media graph (sensor -> CSIS link N -> gs201-csis-wdma0)
#   link   one stream with link_only=1 (WDMA off); TRACE_MS=, STOP_CSIS=,
#          STOP_PHY=, STOP_SENSOR= as in camera-c2.sh (the sensor's own
#          trace_delay_ms/stream_stop_after for s5k3k1 and s5k2la: 1
#          powered, 2 global setting, 3 mode table, 4 controls). STOP_PHY=
#          (the PHY's stop_after): 1 clocks logged, 2 power gating off and
#          the register clear, 3 slave reset held, 4 analog reset, 5 common
#          setfile, 6 lane (trio) setfile. STOP_CSIS=: 1 sysreg read, 2 PHY
#          mode and configuration (no register), 3 PHY powered, 4 link
#          started (sensor not streaming)
#   status read-outs while streaming (FRAME=1: with the WDMA), as camera-c2.sh;
#          the sensor's registers over I2C at its own address
#   frame  one frame through the WDMA into /var/tmp/c3-<SENSOR>-frame.raw
#          (packed RAW10, 1824x1368 or for the ultrawide 2016x1512, the
#          driver's stride). Convert on the
#          laptop:
#            python3 device/r0s/tests/raw10-to-png.py c3-tele-frame.raw out.png \
#                    1824 1368 STRIDE GBRG
#          (STRIDE from this stage's "Bytes per Line" line; GRBG for front
#          and ultrawide)
#   pattern (tele, ultrawide) like frame, with the sensor's colour bar test
#          pattern (V4L2 test_pattern 2, 0x0600 = 2; s5k2la also 0x6226 =
#          1): tells the receive path from the sensor's optics and exposure
#   pstore, unload as in camera-c2.sh
#
# Link options for status/link/frame (-1 = the vendor's value): SKEW_CAL=,
# DESKEW_LEVEL=, SETTLE=, SETTLE_CLK= (camera-c2.sh).
# Sensor controls for status/link/frame/pattern: EXPOSURE=, AGAIN=, DGAIN=,
# VBLANK= (v4l2 controls on the sensor subdev, set before the stream; the
# stage prints what the subdev then holds). The status stage reads the
# exposure, gain, frame and line length registers back over I2C while it
# streams, so a control that did not reach the sensor shows there.
#
# Expected (pass) lines for SENSOR=tele:
#   pre:    "nodes: camera@2d csis@17060000"; PMU words as in camera-c2.sh
#   pmic:   "S2MPB02_BB 3400000 enabled", "VDDD_1.05V_SUB 1050000 disabled",
#           "VDDIO_1.8V_SUB 1800000 disabled", "VDDIO_1.8V_CAM 1800000
#           disabled", "VDDA_2.8V_SUB 2800000 disabled", "rails: all as stock"
#   sensor: dmesg "s5k3k1 ...: switching the bus's pads (on_i2c/off_i2c)",
#           "S5K3K1 found (model ID 0x...., revision 0xa000)" (stock checks
#           0x0002 = 0xa000; the model ID is new information: note it), no
#           "-6"/"-110"/"-121"/"revision ... stock expects"
#   power:  as camera-c2.sh
#   csis:   dmesg "17060000.csis: link 3 version 0x08000000",
#           "link 3 -> WDMA context 0, 4 D-PHY data lanes";
#           "media: /dev/mediaN  video: /dev/videoN"
#   link:   dmesg "link 3: 2304 Mbps: settle 12 ...", "s5k3k1 ...: streaming";
#           stats frame_start and frame_end grow (about 30/s), link_errors 0
#           or a few at start
#   frame:  "DRAM check, frame 0 at 0x...: X of Y bytes written (P%)" with P
#           near 100; the .raw file has stride*1368 bytes
#
# Expected (pass) lines for SENSOR=ultrawide (DTB camera-c4-hvc-usbhost):
#   pre:    "nodes: camera@10 csis@17040000 (.../i2c@14f60000/camera@10)"
#   pmic:   as tele, plus "VDDD_1.05V_WIDESUB 1050000 disabled",
#           "VDDA_2.8V_WIDESUB 2800000 disabled", "rails: all as stock"
#   sensor: dmesg "s5k2la ...: switching the bus's pads (on_i2c/off_i2c)",
#           "S5K2LA found (model ID 0x...., revision 0xa202)" (note the model
#           ID); no "-6"/"-110"/"-121"/"revision ... stock expects"
#   power:  as camera-c2.sh, plus dmesg "170f0000.phy: link 1: C-PHY
#           setfile, 9 common and 17 lane entries"
#   csis:   dmesg "17040000.csis: link 1 version 0x08000000",
#           "link 1 -> WDMA context 0, 3 C-PHY trios"
#   link:   dmesg "link 1: C-PHY 2329 Msps: settle 7 (clock select 0), skew
#           calibration 1, skew delay 0", "link 1: C-PHY 3 trios at
#           2329600000 sps", "link 1 on: 2016x1512 DT 0x2b, 3 C-PHY trios;
#           CMN_CTRL 0x00205a01 PHY_CMN 0x0000001f" (CMN_CTRL: bit 21 C-PHY,
#           DESKEW_LEVEL 5 as reset, interleave 2, lane number 2, enable;
#           PHY_CMN: clock + 0xf, the vendor's three-trio value),
#           "s5k2la ...: streaming"; stats frame_start and frame_end grow
#           (about 30/s), link_errors 0 or a few at start
#   status: the sensor's regs: mode_select 0x01, frame_count growing,
#           frame_length 12080, line_length_pck 6168, x/y_output_size
#           2016/1512, op_pll_mult 0x00b6
#   frame:  "DRAM check ... (P%)" with P near 100; stride*1512 bytes
#
# First link run of the ultrawide (a new PHY mode: may hang the bus): one
# step a boot at a time, with TRACE_MS=50, each a separate `link` call,
# reading the last dmesg line before the next:
#   STOP_CSIS=2  (PHY configured, no register touched)
#   STOP_PHY=2   (slave 1 out of power gating, registers cleared)
#   STOP_PHY=4, STOP_PHY=5, STOP_PHY=6 (analog reset, bias, trios)
#   STOP_CSIS=3  (PHY fully on, reset released), STOP_CSIS=4 (link on)
#   STOP_SENSOR=2, 3, 4 (sensor global, mode, controls)
#   then TRACE_MS=0 and no STOP_*: the full stream.
#
# MODE= (wide): 50mp for 8160x6120 (kernel camera/50mp; stride 10240,
# 62.7 MB a frame; the EEPROM crosstalk calibration and golden table are
# written at each stream-on: dmesg "crosstalk calibration written (2637
# words)"; s5kgn3 xtc=0 skips them, FULL_FAST=1 at the sensor stage runs it
# at the vendor's 3046.4 Msps); 12mp for the 4080x3060 binned mode (kernel camera/modes;
# stride 5120, 15.7 MB a frame), else the 2040x1532 preview mode. The
# s5kgn3 parameter binned_fast=1 (at modprobe: BINNED_FAST=1 in the sensor
# stage) runs it at the vendor's 3315.2 Msps line instead of 2585.6.
# Wide options: MIPI_INDEX= (sensor stage: s5kgn3 mipi_index, 0 2585.6
# Msps default, 1 2547.2, 2 2483.2), DESCRAMBLE= (link/status/frame:
# gs201_csis descramble, -1 the DT's (on), 0 off, 1 on).
#
# Expected (pass) lines for SENSOR=wide (DTB camera-c5-hvc-usbhost):
#   pre:    "nodes: camera@10 csis@17050000 (.../i2c@10920000/camera@10)"
#   pmic:   as ultrawide, plus "VDDD_0.92V_CAM 925000 disabled",
#           "VDDPHY_0.92V_CAM 925000 disabled", "VDDA_2.2V_CAM 2200000
#           disabled", "VDDD_0.92V_CAM opmode fast" (BUCK1 forced PWM, as
#           stock), "rails: all as stock"
#   sensor: dmesg "s5kgn3 ...: switching the bus's pads (on_i2c/off_i2c)",
#           "S5KGN3 found (model ID 0x08e3, revision 0xa000)" (this phone;
#           stock rev_reg says 0xc000, both accepted), "C-PHY at 2585 Msps
#           (mipi_index 0)"; no "-6"/"-110"/"-121"/
#           "revision ... stock expects"
#   power:  dmesg "170f0000.phy: link 2: C-PHY setfile, 9 common and 17
#           lane entries" (and link 1's)
#   csis:   dmesg "17050000.csis: link 2 version 0x08000000",
#           "link 2 -> WDMA context 0, 3 C-PHY trios, LRTE packet
#           delimiters, descrambled"
#   link:   dmesg "s5kgn3 ...: writing the global setting (2888 registers)"
#           (about 0.5 s at 400 kHz), "link 2: C-PHY 2585 Msps: settle 7
#           (clock select 0), skew calibration 1, skew delay 0", "link 2:
#           C-PHY 3 trios at 2585600000 sps", "link 2 on: 2040x1532 DT 0x2b,
#           3 C-PHY trios; CMN_CTRL 0x00205a09 PHY_CMN 0x0000001f" (bit 3
#           descramble), "s5kgn3 ...: streaming"; stats frame_start and
#           frame_end about 30/s, link_errors 0 or a few at start
#   status: frame_length 6992, line_length_pck 9152, x/y_output_size
#           2040/1532, op_pll_mult 0x00ca, fast_change 0x00ff, frame_count
#           growing
#   frame:  "DRAM check ... (P%)" with P near 100; stride 2560, 2560*1532 bytes
#
# First link run of the wide: as the ultrawide's (TRACE_MS=50, then
# STOP_CSIS=2, STOP_PHY=2/4/5/6, STOP_CSIS=3/4, STOP_SENSOR=2/3/4, then the
# full stream). STOP_SENSOR=2 with TRACE_MS=50 announces 2898 writes:
# about 2.5 minutes, so use TRACE_MS=0 from STOP_SENSOR on unless a sensor
# write hangs the bus. If frame_start counts but every packet errs
# (ERR_CRC/ERR_CRC_PH, ERR_ID), try DESCRAMBLE=0 once; if frames come but
# short, MIPI_INDEX=2 (2483.2 Msps).
#
# Focus (camera/af, DTB exynos2200-r0s-camera-af; SENSOR=wide or tele;
# after the csis stage; module ak7375, CONFIG_VIDEO_AK7375=m):
#   afcal  the module EEPROM's AF calibration (stock rom_af_cal_addr
#          0x2d40 0x2d34 0x2d38 0x2d3c, s32 little endian) read over I2C
#          while the sensor streams (its rails power the bus pull-ups)
#   focus  loads ak7375, keeps the lens subdev open (powered) and takes one
#          frame per lens position (POSITIONS=, default "0 512 1024 1536
#          2048 2560 3072 3584 4095"; 0 is the lens at rest, the infinity
#          end), printing a sharpness figure of the frame's centre for each.
#          Run it once on a near object (10-20 cm) and once on a far one.
# Expected (pass) lines:
#   focus: dmesg "ak7375 N-000c: product ID 0x13 (register 0xf3)" (wide;
#          0x0e also fine, 0x00 stock lists too), "... N-000f ..." (tele);
#          "lens: ak7375 N-000c (/dev/v4l-subdevM), ancillary link to
#          s5kgn3 ..." (media-ctl shows the lens); "pos P sharpness S" per
#          position with S varying (best/worst > 1.3); the near object's best
#          position well above the far one's (the far one near 0-1000).
#          On failure "-121"/"-110" from ak7375: the actuator does not
#          answer (supplies or bus): report the dmesg and the regulators'
#          states (VDDAF_3.2V_CAM, VDDAF_2.8V_SUB).
#   afcal: four values, e.g. "afcal 0x2d40 N", plausible in 0..4095 (first
#          phone, wide: 0x2d40 2929, 0x2d34 975, 0x2d38 1475, 0x2d3c 1295).
#   lens   (diagnosis) the actuator's supplies and every access of its
#          power-up: STANDBY=1 stays in standby (no coil current),
#          LENS_STREAM=1 powers it while the sensor streams. Pass: "supply
#          vdd: on, 2800000 uV" (and vio, vdd2 on), "standby: 0 after 0
#          retries; product ID 0x13 (0)", "position N in standby: 0",
#          "active: 0; read back control 0 ...", "focus N: 0" per move;
#          S2MPS26 "LDO18S ctrl 0xed=0xe8 en 3 sel 0x28" while it is open.
#
# Stop conditions (as camera-c2.sh, plus):
#  - pmic: any "MISMATCH" line: a rail is not at its stock voltage; do not
#    load the sensor
#  - sensor: "failed to read the model ID" (-6/-121: no answer; check that
#    the pads switched and the rails are on) or "no sensor"; report, do not
#    retry with other rails
#  - link: frame_start stays 0: report stats, regs and the PHY regs (printed)

set -u
STAGE=${STAGE:-pre}
SENSOR=${SENSOR:-tele}
TRACE_MS=${TRACE_MS:-0}
STOP_CSIS=${STOP_CSIS:-0}
STOP_PHY=${STOP_PHY:-0}
STOP_SENSOR=${STOP_SENSOR:-0}
FRAME=${FRAME:-0}
SKEW_CAL=${SKEW_CAL:--1}
DESKEW_LEVEL=${DESKEW_LEVEL:--1}
SETTLE=${SETTLE:--1}
SETTLE_CLK=${SETTLE_CLK:--1}
# Sensor controls set on the subdev before each stream (empty: as they are):
# EXPOSURE= (lines), AGAIN= (s5k3k1 0x20 = 1x .. 0x200 = 16x; imx374 code),
# DGAIN= (0x100 = 1x), VBLANK= (lines; FLL = 1368 + VBLANK, raises the
# exposure limit to FLL - 19 for s5k3k1)
EXPOSURE=${EXPOSURE:-}
AGAIN=${AGAIN:-}
DGAIN=${DGAIN:-}
VBLANK=${VBLANK:-}
DESCRAMBLE=${DESCRAMBLE:--1}
MIPI_INDEX=${MIPI_INDEX:-0}
POSITIONS=${POSITIONS:-0 512 1024 1536 2048 2560 3072 3584 4095}
CONF=/etc/modprobe.d/omamobile-r0s-camera-test.conf
MODS="exynos2200_camtest gs201_csis phy_gs201_mipi_dcphy_rx imx374 s5k3k1 s5k2la s5kgn3 ak7375 s2mpb02_regulator"
W=1824
H=1368
NODE_GLOB=""	# find -path pattern of the sensor's node, when its name is not unique
LENS_ADDR=""; EEPROM_ADDR=""; AF_BUS=""	# focus actuator and module EEPROM

case $SENSOR in
tele)
	DRV=s5k3k1; MOD=s5k3k1; ADDR=0x2d; ADDR_HEX=002d
	CSIS=17060000; LINK=3; NODE=camera@2d
	MBUS=SGBRG10_1X10; PIXFMT=pGAA; ORDER=GBRG	# V4L2 SGBRG10P
	FOUND="S5K3K1 found"
	LENS_ADDR=000f; EEPROM_ADDR=0x52; AF_BUS=11d60000	# hsi2c_6
	;;
front)
	DRV=imx374; MOD=imx374; ADDR=0x10; ADDR_HEX=0010
	CSIS=17030000; LINK=0; NODE=camera@10
	MBUS=SGRBG10_1X10; PIXFMT=pgAA; ORDER=GRBG	# V4L2 SGRBG10P
	FOUND="IMX374 found"
	;;
ultrawide)
	DRV=s5k2la; MOD=s5k2la; ADDR=0x10; ADDR_HEX=0010
	CSIS=17040000; LINK=1; NODE=camera@10; NODE_GLOB="*i2c@14f60000/camera@10"
	MBUS=SGRBG10_1X10; PIXFMT=pgAA; ORDER=GRBG	# V4L2 SGRBG10P
	FOUND="S5K2LA found"
	W=2016; H=1512
	;;
wide)
	DRV=s5kgn3; MOD=s5kgn3; ADDR=0x10; ADDR_HEX=0010
	CSIS=17050000; LINK=2; NODE=camera@10; NODE_GLOB="*i2c@10920000/camera@10"
	MBUS=SGBRG10_1X10; PIXFMT=pGAA; ORDER=GBRG	# V4L2 SGBRG10P
	FOUND="S5KGN3 found"
	W=2040; H=1532
	# MODE=12mp: the 4080x3060 binned mode (s5kgn3 camera/modes)
	[ "${MODE:-}" = 12mp ] && { W=4080; H=3060; }
	# MODE=50mp: 8160x6120, on-sensor remosaic (s5kgn3 camera/50mp)
	[ "${MODE:-}" = 50mp ] && { W=8160; H=6120; }
	LENS_ADDR=000c; EEPROM_ADDR=0x50; AF_BUS=10900000	# hsi2c_14
	;;
*)
	printf 'STOP: unknown SENSOR=%s (tele, front, ultrawide, wide)\n' "$SENSOR"; exit 1
	;;
esac
OUT=${OUT:-/var/tmp/c3-$SENSOR-frame.raw}

say() { printf '%s\n' "$*"; }
die() { printf 'STOP: %s\n' "$*"; exit 1; }
mark() { echo "camera-c3 $SENSOR: $*" > /dev/kmsg; say "== $SENSOR: $*"; }
loaded() { grep -q "^$1 " /proc/modules; }

since_mark() {
	dmesg | awk -v m="camera-c3 $SENSOR: $1" 'index($0, m) {p = 1; n = ""} p {n = n $0 "\n"} END {printf "%s", n}'
}

mem_rd() {	# mem_rd BASE OFF...: 32-bit reads through /dev/mem
	python3 - "$@" <<'PYEOF'
import mmap, os, struct, sys
base = int(sys.argv[1], 16)
fd = os.open("/dev/mem", os.O_RDONLY | os.O_SYNC)
m = mmap.mmap(fd, 0x4000, mmap.MAP_SHARED, mmap.PROT_READ, offset=base)
print(" ".join("+%04x=%08x" % (int(o, 16), struct.unpack_from("<I", m, int(o, 16))[0])
               for o in sys.argv[2:]))
PYEOF
}

reg_attr() {	# reg_attr NAME ATTR: one sysfs attribute of a named regulator
	local d
	for d in /sys/class/regulator/regulator.*; do
		[ "$(cat "$d/name" 2>/dev/null)" = "$1" ] &&
			{ cat "$d/$2" 2>/dev/null; return; }
	done
}

reg_state() {	# reg_state NAME: "<microvolts> <state>" of a named regulator
	local d
	for d in /sys/class/regulator/regulator.*; do
		[ "$(cat "$d/name" 2>/dev/null)" = "$1" ] &&
			{ echo "$(cat "$d/microvolts") $(cat "$d/state")"; return; }
	done
}

media_dev() {	# the media device of this SENSOR's link
	local m
	for m in /dev/media*; do
		media-ctl -d "$m" -p 2>/dev/null | grep -q "gs201-csis link $LINK" && { echo "$m"; return; }
	done
}

video_dev() {
	local m
	m=$(media_dev); [ -n "$m" ] || return
	media-ctl -d "$m" -e gs201-csis-wdma0 2>/dev/null
}

sensor_name() {	# the sensor subdev's entity name, e.g. "s5k3k1 5-002d"
	local v
	for v in /sys/class/video4linux/v4l-subdev*; do
		case "$(cat "$v/name")" in "$DRV "*) cat "$v/name"; return;; esac
	done
}

dbg() { echo "/sys/kernel/debug/$CSIS.csis/$1"; }
stats() { cat "$(dbg stats)" 2>/dev/null; }

link_params() {	# the options above; every one -1 unless given
	echo "$SKEW_CAL" > /sys/module/phy_gs201_mipi_dcphy_rx/parameters/skew_cal
	echo "$SETTLE" > /sys/module/phy_gs201_mipi_dcphy_rx/parameters/settle
	echo "$SETTLE_CLK" > /sys/module/phy_gs201_mipi_dcphy_rx/parameters/settle_clk
	echo "$DESKEW_LEVEL" > /sys/module/gs201_csis/parameters/deskew_level
	echo "$DESCRAMBLE" > /sys/module/gs201_csis/parameters/descramble
	say "options: skew_cal $SKEW_CAL settle $SETTLE settle_clk $SETTLE_CLK deskew_level $DESKEW_LEVEL descramble $DESCRAMBLE"
}

subdev_dev() {	# /dev/v4l-subdevN of the sensor
	local v
	for v in /sys/class/video4linux/v4l-subdev*; do
		case "$(cat "$v/name")" in "$DRV "*) echo "/dev/$(basename "$v")"; return;; esac
	done
}

set_ctrls() {	# the EXPOSURE/AGAIN/DGAIN/VBLANK options, then what the subdev holds
	local sd c=""
	sd=$(subdev_dev); [ -n "$sd" ] || die "no $DRV subdev"
	# vertical_blanking on its own first: it sets the exposure's limit,
	# which a batch would check against the old one
	if [ -n "$VBLANK" ]; then
		v4l2-ctl -d "$sd" -c vertical_blanking="$VBLANK" || die "vertical_blanking"
	fi
	[ -n "$EXPOSURE" ] && c="$c -c exposure=$EXPOSURE"
	[ -n "$AGAIN" ] && c="$c -c analogue_gain=$AGAIN"
	[ -n "$DGAIN" ] && c="$c -c digital_gain=$DGAIN"
	# shellcheck disable=SC2086
	[ -n "$c" ] && { v4l2-ctl -d "$sd" $c || die "controls"; }
	say "controls ($sd): $(v4l2-ctl -d "$sd" -C vertical_blanking,exposure,analogue_gain,digital_gain,test_pattern 2>&1 | tr '\n' ' ')"
}

setup_formats() {
	local m s v
	m=$(media_dev); [ -n "$m" ] || die "no media device with gs201-csis link $LINK"
	s=$(sensor_name); [ -n "$s" ] || die "no $DRV subdev"
	v=$(video_dev); [ -n "$v" ] || die "no video node on $m"
	media-ctl -d "$m" -V "'$s':0 [fmt:$MBUS/${W}x${H}]" || die "sensor format"
	media-ctl -d "$m" -V "'gs201-csis link $LINK':0 [fmt:$MBUS/${W}x${H}]" || die "CSIS format"
	media-ctl -d "$m" -p | grep -E "entity|fmt:|->" | head -30
	say "video node $v (media $m)"
	v4l2-ctl -d "$v" --set-fmt-video=width=$W,height=$H,pixelformat=$PIXFMT || die "video format"
	# v4l2-ctl exits 0 on a fourcc it does not know: check what the node took
	v4l2-ctl -d "$v" --get-fmt-video | grep -E "Width|Pixel|Bytes per Line|Size Image"
	v4l2-ctl -d "$v" --get-fmt-video | grep -q "Width/Height *: $W/$H" ||
		die "video node is not ${W}x${H}"
	v4l2-ctl -d "$v" --get-fmt-video | grep -q "Pixel Format *: '$PIXFMT'" ||
		die "video node is not '$PIXFMT'"
	set_ctrls
}

# Every S2MPB02 output the DTB describes, with its stock voltage (dtbo7.dts
# _ldoN_reg/_buckN_reg) and the state it must have before a sensor loads
RAILS="S2MPB02_BB:3400000:enabled
VDD_PROXY_LED_3P3:3300000:enabled
S2MPB02_BUCK2:1300000:disabled
VDDD_1.05V_SUB:1050000:disabled
VDDD_1.05V_VT:1050000:disabled
VDDIO_1.8V_SUB:1800000:disabled
VDDIO_1.8V_CAM:1800000:disabled
VDDIO_1.8V_VT:1800000:disabled
VDDA_2.8V_VT:2800000:disabled
VDDAF_2.8V_VT:2800000:disabled
VDDA_2.8V_SUB:2800000:disabled
VDDD_1.05V_WIDESUB:1050000:disabled
VDDA_2.8V_WIDESUB:2800000:disabled
VDDD_0.92V_CAM:925000:disabled
VDDPHY_0.92V_CAM:925000:disabled
VDDA_2.2V_CAM:2200000:disabled"

check_rails() {
	local bad=0 line name uv st got
	while IFS= read -r line; do
		IFS=: read -r name uv st <<<"$line"
		got=$(reg_state "$name")
		if [ -z "$got" ]; then
			case $name in
			VDDD_1.05V_SUB|VDDA_2.8V_SUB)
				[ "$SENSOR" = tele ] && { say "MISMATCH $name: not registered (wrong DTB?)"; bad=1; } ;;
			VDDIO_1.8V_CAM)
				case $SENSOR in tele|wide) say "MISMATCH $name: not registered (wrong DTB?)"; bad=1;; esac ;;
			VDDD_0.92V_CAM|VDDPHY_0.92V_CAM|VDDA_2.2V_CAM)
				[ "$SENSOR" = wide ] && { say "MISMATCH $name: not registered (wrong DTB?)"; bad=1; } ;;
			VDDIO_1.8V_SUB)
				[ "$SENSOR" != front ] && { say "MISMATCH $name: not registered (wrong DTB?)"; bad=1; } ;;
			VDDD_1.05V_WIDESUB|VDDA_2.8V_WIDESUB)
				[ "$SENSOR" = ultrawide ] && { say "MISMATCH $name: not registered (wrong DTB?)"; bad=1; } ;;
			esac
			continue
		fi
		say "$name $got"
		[ "$got" = "$uv $st" ] || { say "MISMATCH $name: want $uv $st"; bad=1; }
	done <<<"$RAILS"
	# BUCK1 forced PWM, as stock (regulator-initial-mode 1)
	got=$(reg_attr VDDD_0.92V_CAM opmode)
	if [ -n "$got" ]; then
		say "VDDD_0.92V_CAM opmode $got"
		[ "$got" = fast ] || { say "MISMATCH VDDD_0.92V_CAM: want opmode fast (forced PWM)"; bad=1; }
	fi
	[ $bad = 0 ] && say "rails: all as stock" || die "a rail is not as stock (above)"
}

i2c_regs() {	# i2c_regs BUS: the sensor's registers, read only
	python3 - "$1" "$ADDR" "$SENSOR" <<'PYEOF'
import ctypes, fcntl, os, sys
bus, addr, which = int(sys.argv[1]), int(sys.argv[2], 16), sys.argv[3]
class msg(ctypes.Structure):
    _fields_ = [("addr", ctypes.c_uint16), ("flags", ctypes.c_uint16),
                ("len", ctypes.c_uint16), ("buf", ctypes.c_void_p)]
class rdwr(ctypes.Structure):
    _fields_ = [("msgs", ctypes.POINTER(msg)), ("nmsgs", ctypes.c_uint32)]
fd = os.open("/dev/i2c-%d" % bus, os.O_RDWR)
def rd(reg, n):
    w = (ctypes.c_uint8 * 2)(reg >> 8, reg & 0xff); r = (ctypes.c_uint8 * 2)()
    m = (msg * 2)(msg(addr, 0, 2, ctypes.addressof(w)), msg(addr, 1, n, ctypes.addressof(r)))
    try:
        fcntl.ioctl(fd, 0x0707, rdwr(m, 2))
    except OSError as e:
        return "nack (%s)" % e.strerror
    return "0x%02x" % r[0] if n == 1 else "0x%02x%02x" % (r[0], r[1])
# Read without touching the page register: the drivers leave 0xFCFC at
# 0x4000 (s5k3k1), where these SMIA registers live
if which == "wide":
    regs = ((0x0100, 1, "mode_select"), (0x0101, 1, "orientation"),
            (0x0005, 1, "frame_count"), (0x0000, 2, "model_id"),
            (0x0002, 2, "revision"), (0x0104, 1, "grouped_hold"),
            (0x0112, 2, "csi_data_format"),
            (0x0202, 2, "coarse_int_time"), (0x0204, 2, "analogue_gain"),
            (0x020e, 2, "digital_gain"), (0x0340, 2, "frame_length"),
            (0x0342, 2, "line_length_pck"), (0x034c, 2, "x_output_size"),
            (0x034e, 2, "y_output_size"), (0x0310, 2, "op_pll_mult"),
            (0x0900, 2, "binning"), (0x0702, 1, "fll_shift"),
            (0x0704, 1, "cit_shift"), (0x0b30, 2, "fast_change"),
            (0x0600, 2, "test_pattern"), (0x0620, 2, "test_pattern2"),
            (0xfcfc, 2, "page"))
elif which == "ultrawide":
    regs = ((0x0100, 1, "mode_select"), (0x0101, 1, "orientation"),
            (0x0005, 1, "frame_count"), (0x0000, 2, "model_id"),
            (0x0002, 2, "revision"), (0x0104, 1, "grouped_hold"),
            (0x0202, 2, "coarse_int_time"), (0x0204, 2, "analogue_gain"),
            (0x020e, 2, "digital_gain"), (0x021e, 2, "wdr"),
            (0x0340, 2, "frame_length"), (0x0342, 2, "line_length_pck"),
            (0x034c, 2, "x_output_size"), (0x034e, 2, "y_output_size"),
            (0x0310, 2, "op_pll_mult"), (0x0312, 2, "op_pll_div"),
            (0x0702, 1, "fll_shift"), (0x0704, 2, "cit_shift"),
            (0x0600, 2, "test_pattern"), (0x6226, 2, "test_pattern_en"),
            (0xfcfc, 2, "page"))
elif which == "tele":
    regs = ((0x0100, 1, "mode_select"), (0x0101, 1, "orientation"),
            (0x0005, 1, "frame_count"), (0x0000, 2, "model_id"),
            (0x0002, 2, "revision"), (0x0114, 1, "csi_lane_mode"),
            (0x0112, 2, "csi_data_format"), (0x0104, 1, "grouped_hold"),
            (0x0202, 2, "coarse_int_time"), (0x0204, 2, "analogue_gain"),
            (0x020e, 2, "digital_gain"), (0x0340, 2, "frame_length"),
            (0x0342, 2, "line_length_pck"), (0x0702, 1, "fll_shift"),
            (0x0704, 1, "cit_shift"), (0x0705, 1, "cit_shift+1"),
            (0x0600, 2, "test_pattern"), (0xfcfc, 2, "page"))
else:
    regs = ((0x0100, 1, "mode_select"), (0x0005, 1, "frame_count"),
            (0x0016, 2, "model_id"), (0x0114, 1, "csi_lane_mode"),
            (0x0112, 2, "csi_data_format"), (0x0104, 1, "grouped_hold"),
            (0x0202, 2, "coarse_int_time"), (0x0204, 2, "analogue_gain"),
            (0x020e, 2, "digital_gain"), (0x0340, 2, "frame_length"),
            (0x0342, 2, "line_length_pck"), (0x3100, 1, "cit_shift"))
for reg, n, name in regs:
    print("sensor 0x%04x %-16s %s" % (reg, name, rd(reg, n)))
PYEOF
}

grab() {	# grab: one frame into $OUT
	link_params
	setup_formats
	rm -f "$OUT"
	timeout 10 v4l2-ctl -d "$(video_dev)" --stream-mmap --stream-count=1 --stream-skip=2 --stream-to="$OUT"
	stats
	since_mark "$1" | grep -E "DRAM check|WDMA|stopped|S2MPU|fault|$DRV" | tail -20
	ls -l "$OUT" 2>/dev/null || die "no frame written"
	v4l2-ctl -d "$(video_dev)" --get-fmt-video | grep -E "Bytes per Line"
	say "convert: raw10-to-png.py $(basename "$OUT") out.png $W $H STRIDE $ORDER"
}

af_bus() {	# the I2C bus number of the module's AF/EEPROM adapter
	local d
	for d in /sys/bus/i2c/devices/i2c-*; do
		case "$(readlink -f "$d/of_node" 2>/dev/null)" in
		*"i2c@$AF_BUS") basename "$d" | cut -d- -f2; return;;
		esac
	done
}

lens_subdev() {	# /dev/v4l-subdevN of the lens
	local v
	for v in /sys/class/video4linux/v4l-subdev*; do
		case "$(cat "$v/name")" in "ak7375 "*"-$LENS_ADDR") echo "/dev/$(basename "$v")"; return;; esac
	done
}

sharpness() {	# sharpness FILE STRIDE: same-colour gradient energy of the centre
	python3 - "$1" "$2" "$W" "$H" <<'PYEOF'
import sys
f, stride, w, h = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
data = open(f, "rb").read()
# MIPI RAW10: 4 pixels in 5 bytes, the first 4 the 8 MSBs; the centre 512x512
y0, x0 = (h // 2 - 256) & ~1, (w // 2 - 256) & ~3
rows = []
for y in range(y0, y0 + 512):
    b = data[y * stride + x0 * 5 // 4: y * stride + (x0 + 512) * 5 // 4]
    rows.append([b[i] for i in range(len(b)) if i % 5 != 4])
e = t = 0
for y in range(0, 510):
    r, r2 = rows[y], rows[y + 2]
    for x in range(0, 510):
        e += abs(r[x] - r[x + 2]) + abs(r[x] - r2[x])
        t += r[x]
print("%.4f mean %.1f" % (e / max(t, 1), t / (510 * 510)))
PYEOF
}

case $STAGE in
setup)
	mark setup
	{
		echo "# camera-c3.sh: no camera module binds at boot"
		for m in $MODS; do echo "blacklist $m"; done
	} > "$CONF"
	say "modprobe.d written: $CONF"
	for m in $MODS; do loaded "$m" && say "LOADED: $m (reboot, then run setup again)"; done
	;;
pre)
	mark pre
	[ -f "$CONF" ] || die "run STAGE=setup first"
	grep -q "^blacklist $MOD$" "$CONF" || die "$CONF does not list $MOD: run STAGE=setup again"
	for m in $MODS; do loaded "$m" && die "$m is loaded: reboot first"; done
	if [ -n "$NODE_GLOB" ]; then
		n1=$(find /proc/device-tree/ -path "$NODE_GLOB" | head -1)
	else
		n1=$(find /proc/device-tree/ -name "$NODE" | head -1)
	fi
	n2=$(find /proc/device-tree/ -maxdepth 3 -name "csis@$CSIS" | head -1)
	[ -n "$n1" ] && [ -n "$n2" ] || die "no $NODE or csis@$CSIS: wrong DTB (need -camera-c3, -camera-c4 for the ultrawide)"
	say "nodes: $NODE csis@$CSIS ($n1)"
	say "PMU NOCL1C/CSIS/ALLCSIS/DCPHY: $(mem_rd 15860000 1a84 1f04 2004 0714)"
	grep -E "CmaTotal|CmaFree" /proc/meminfo
	if ! command -v media-ctl >/dev/null || ! command -v v4l2-ctl >/dev/null; then die "install v4l-utils"; fi
	;;
pmic)
	mark pmic
	loaded s2mpb02_regulator || modprobe s2mpb02-regulator || die "modprobe s2mpb02-regulator"
	sleep 2
	say "S2MPB02_BB $(reg_state S2MPB02_BB)"
	[ "$(reg_state S2MPB02_BB)" = "3400000 enabled" ] || die "BB is not on at 3.4 V"
	check_rails
	;;
sensor)
	mark sensor
	loaded s2mpb02_regulator || die "run STAGE=pmic first"
	check_rails
	# With the -camera-af DTB the sensor names its lens (lens-focus) and
	# its subdev waits for it: load the lens driver first
	# (the DT unit address has no leading zeros: 000c -> camera-lens@c)
	lens_node=
	[ -n "$LENS_ADDR" ] && lens_node="camera-lens@$(printf %x "$((16#$LENS_ADDR))")"
	if [ -n "$lens_node" ] &&
	   [ -n "$(find /proc/device-tree/ -name "$lens_node" | head -1)" ]; then
		loaded ak7375 || modprobe ak7375 || die "modprobe ak7375"
		loaded ak7375 || die "ak7375 not loaded"
		say "lens driver loaded ($lens_node in the DT)"
	fi
	if [ "$SENSOR" = wide ]; then
		modprobe "$MOD" mipi_index="$MIPI_INDEX" binned_fast="${BINNED_FAST:-0}" \
			full_fast="${FULL_FAST:-0}" || die "modprobe $MOD"
	else
		modprobe "$MOD" || die "modprobe $MOD"
	fi
	sleep 3
	since_mark sensor | grep -iE "$DRV|-$ADDR_HEX"
	since_mark sensor | grep -qE "$DRV.*(-6|-121|-110|failed|error|no sensor)" && die "$DRV probe problem (above)"
	since_mark sensor | grep -q "$FOUND" || die "the sensor was not identified"
	say "identified (its subdev appears once gs201-csis has bound)"
	sleep 1
	check_rails	# runtime PM: the sensor powered down again
	;;
power)
	mark power
	loaded "$MOD" || die "run STAGE=sensor first"
	echo "$TRACE_MS" > /sys/module/exynos_pm_domains/parameters/trace_delay_ms 2>/dev/null
	modprobe phy-gs201-mipi-dcphy-rx || die "modprobe phy"
	sleep 2
	echo 0 > /sys/module/exynos_pm_domains/parameters/trace_delay_ms 2>/dev/null
	since_mark power | grep -E "power-domain@(1a80|1f00|2000)|170f0000|S2MPU"
	since_mark power | grep -qE "power-domain@(1a80|1f00|2000).*(failed|is off|timed out)" && die "domain problem (above)"
	say "PMU NOCL1C/CSIS/ALLCSIS/DCPHY: $(mem_rd 15860000 1a84 1f04 2004 0714)"
	;;
csis)
	mark csis
	loaded phy_gs201_mipi_dcphy_rx || die "run STAGE=power first"
	modprobe gs201-csis || die "modprobe gs201-csis"
	sleep 2
	since_mark csis | grep -E "csis"
	say "media: $(media_dev)  video: $(video_dev)"
	[ -n "$(video_dev)" ] || die "no video node for link $LINK"
	;;
link)
	mark link
	loaded gs201_csis || die "run STAGE=csis first"
	echo 1 > /sys/module/gs201_csis/parameters/link_only
	echo "$TRACE_MS" > /sys/module/gs201_csis/parameters/trace_delay_ms
	echo "$TRACE_MS" > /sys/module/phy_gs201_mipi_dcphy_rx/parameters/trace_delay_ms
	echo "$TRACE_MS" > "/sys/module/$MOD/parameters/trace_delay_ms"
	echo "$STOP_CSIS" > /sys/module/gs201_csis/parameters/stream_stop_after
	echo "$STOP_PHY" > /sys/module/phy_gs201_mipi_dcphy_rx/parameters/stop_after
	echo "$STOP_SENSOR" > "/sys/module/$MOD/parameters/stream_stop_after"
	say "trace ${TRACE_MS} ms, stop CSIS $STOP_CSIS PHY $STOP_PHY sensor $STOP_SENSOR"
	link_params
	setup_formats
	say "-- streaming 2 s with the WDMA off"
	timeout $((3 + TRACE_MS * 2)) v4l2-ctl -d "$(video_dev)" --stream-mmap --stream-count=1 --stream-to=/dev/null
	echo 0 > /sys/module/gs201_csis/parameters/link_only
	for f in gs201_csis/parameters/trace_delay_ms phy_gs201_mipi_dcphy_rx/parameters/trace_delay_ms \
		 "$MOD/parameters/trace_delay_ms" gs201_csis/parameters/stream_stop_after \
		 phy_gs201_mipi_dcphy_rx/parameters/stop_after "$MOD/parameters/stream_stop_after"; do
		echo 0 > "/sys/module/$f"
	done
	since_mark link | grep -E "stopped after|stream-on|streaming" | tail -6
	stats
	since_mark link | grep -E "$CSIS|170f0000|$DRV" | tail -30
	if stats | grep -qx "frame_start 0"; then
		say "WARNING: no frame start: the link registers and the PHY's follow"
		cat "$(dbg regs)" 2>/dev/null
		head -60 /sys/kernel/debug/170f0000.phy/regs 2>/dev/null
	fi
	;;
frame)
	mark frame
	loaded gs201_csis || die "run STAGE=csis first"
	grab frame
	;;
pattern)
	mark pattern
	[ "$SENSOR" != front ] || die "the pattern stage is for SENSOR=tele or ultrawide"
	loaded gs201_csis || die "run STAGE=csis first"
	s=$(sensor_name); [ -n "$s" ] || die "no $DRV subdev"
	sd=$(grep -l "^$s\$" /sys/class/video4linux/v4l-subdev*/name | head -1 | xargs dirname | xargs basename)
	v4l2-ctl -d "/dev/$sd" --set-ctrl test_pattern=2 || die "test pattern"
	OUT=/var/tmp/c3-$SENSOR-pattern.raw
	grab pattern
	v4l2-ctl -d "/dev/$sd" --set-ctrl test_pattern=0
	;;
status)
	mark status
	loaded gs201_csis || die "run STAGE=csis first"
	echo $(( FRAME ? 0 : 1 )) > /sys/module/gs201_csis/parameters/link_only
	link_params
	setup_formats
	b=$(basename "$(readlink -f /sys/bus/i2c/drivers/$DRV/*-$ADDR_HEX)" | cut -d- -f1)
	DBG_REGS=/sys/kernel/debug/$DRV-$(basename "$(readlink -f /sys/bus/i2c/drivers/$DRV/*-$ADDR_HEX)")/regs
	[ -n "$b" ] || die "no $DRV device"
	say "$DRV is on I2C bus $b; skew_cal $SKEW_CAL; link_only $(( FRAME ? 0 : 1 ))"
	# A count no 8 s stream reaches: with FRAME=1 the WDMA completes buffers,
	# and a count of 1 ended the stream (and powered the sensor off, its bus
	# pads with it) before the samples
	timeout 8 v4l2-ctl -d "$(video_dev)" --stream-mmap --stream-count=100000 --stream-to=/dev/null &
	vpid=$!
	sleep 2
	for n in 1 2; do
		say "-- sample $n"
		[ -f "$DBG_REGS" ] && cat "$DBG_REGS"
		i2c_regs "$b"
		cat "$(dbg status)"
		grep -E "csis|$CSIS" /proc/interrupts
		sleep 1
	done
	say "-- PHY lane registers"
	head -40 /sys/kernel/debug/170f0000.phy/regs 2>/dev/null
	wait "$vpid"
	echo 0 > /sys/module/gs201_csis/parameters/link_only
	echo -1 > /sys/module/phy_gs201_mipi_dcphy_rx/parameters/skew_cal
	stats
	;;
afcal)
	mark afcal
	[ -n "$EEPROM_ADDR" ] || die "the afcal stage is for SENSOR=wide or tele"
	loaded gs201_csis || die "run STAGE=csis first"
	bus=$(af_bus); [ -n "$bus" ] || die "no I2C adapter for i2c@$AF_BUS (wrong DTB? need -camera-af)"
	link_params
	setup_formats
	timeout 5 v4l2-ctl -d "$(video_dev)" --stream-mmap --stream-count=100000 --stream-to=/dev/null &
	vpid=$!
	sleep 2
	python3 - "$bus" "$EEPROM_ADDR" <<'PYEOF'
import ctypes, fcntl, os, struct, sys
bus, addr = int(sys.argv[1]), int(sys.argv[2], 16)
class msg(ctypes.Structure):
    _fields_ = [("addr", ctypes.c_uint16), ("flags", ctypes.c_uint16),
                ("len", ctypes.c_uint16), ("buf", ctypes.c_void_p)]
class rdwr(ctypes.Structure):
    _fields_ = [("msgs", ctypes.POINTER(msg)), ("nmsgs", ctypes.c_uint32)]
fd = os.open("/dev/i2c-%d" % bus, os.O_RDWR)
def rd(reg, n):
    w = (ctypes.c_uint8 * 2)(reg >> 8, reg & 0xff); r = (ctypes.c_uint8 * n)()
    m = (msg * 2)(msg(addr, 0, 2, ctypes.addressof(w)), msg(addr, 1, n, ctypes.addressof(r)))
    fcntl.ioctl(fd, 0x0707, rdwr(m, 2))
    return bytes(r)
try:
    for reg in (0x2d40, 0x2d34, 0x2d38, 0x2d3c):
        v = struct.unpack("<i", rd(reg, 4))[0]
        print("afcal 0x%04x %d" % (reg, v))
    print("eeprom 0x0040: %s" % rd(0x40, 16).hex())
except OSError as e:
    print("STOP: EEPROM read: %s" % e.strerror)
PYEOF
	wait "$vpid" || true	# timeout's 124 ends the stream as meant
	;;
lens)
	# Diagnosis of the actuator: its supplies as the PMICs hold them, and
	# every access of its power-up and of a few moves (ak7375 vcm_debug).
	# STANDBY=1: stay in standby (no coil current) at power-up;
	# LENS_STREAM=1: power it while the sensor streams (all module rails on)
	mark lens
	[ -n "$LENS_ADDR" ] || die "the lens stage is for SENSOR=wide or tele"
	loaded gs201_csis || die "run STAGE=csis first"
	loaded ak7375 || modprobe ak7375 || die "modprobe ak7375"
	lsd=$(lens_subdev); [ -n "$lsd" ] || die "no ak7375 subdev at $LENS_ADDR"
	say "lens $(cat /sys/class/video4linux/"$(basename "$lsd")"/name) ($lsd): of_node $(readlink -f /sys/bus/i2c/devices/*-"$LENS_ADDR"/of_node | grep camera-lens)"
	echo 1 > /sys/module/ak7375/parameters/vcm_debug
	echo "${STANDBY:-0}" > /sys/module/ak7375/parameters/stay_standby
	vpid=
	if [ "${LENS_STREAM:-0}" = 1 ]; then
		link_params
		setup_formats
		timeout 8 v4l2-ctl -d "$(video_dev)" --stream-mmap --stream-count=100000 --stream-to=/dev/null &
		vpid=$!
		sleep 2
		say "-- sensor streaming"
	fi
	exec 3<"$lsd"
	sleep 0.5
	for r in VDDAF_3.2V_CAM VDDAF_2.8V_SUB VDDIO_1.8V_CAM VDDIO_1.8V_SUB; do
		say "$r $(reg_state "$r") users $(reg_attr "$r" num_users)"
	done
	l=$(find /sys/kernel/debug -maxdepth 2 -name ldos -exec grep -h "LDO18S" {} + 2>/dev/null)
	say "S2MPS26 ${l:-LDO18S: no ldos debugfs}"
	r=$(find /sys/kernel/debug/regmap -maxdepth 1 -name '*-0059' | head -1)
	[ -n "$r" ] && say "S2MPB02 LDO13 0x2a, LDO7 0x24, LDO6 0x23: $(grep -E '^(2a|24|23):' "$r/registers" | tr '\n' ' ')"
	if [ "${STANDBY:-0}" != 1 ]; then
		for p in 1024 2048 3072 2048 1024; do
			v4l2-ctl -d "$lsd" -c focus_absolute="$p" || say "focus_absolute=$p failed"
			sleep 0.2
		done
	fi
	exec 3<&-
	echo 0 > /sys/module/ak7375/parameters/stay_standby
	[ -n "$vpid" ] && { wait "$vpid" || true; }
	since_mark lens | grep -E "ak7375|s2mps|LDO18" | tail -30
	;;
focus)
	mark focus
	[ -n "$LENS_ADDR" ] || die "the focus stage is for SENSOR=wide or tele"
	loaded gs201_csis || die "run STAGE=csis first"
	loaded ak7375 || modprobe ak7375 || die "modprobe ak7375"
	sleep 2
	lsd=$(lens_subdev); [ -n "$lsd" ] || die "no ak7375 subdev at $LENS_ADDR (wrong DTB? need -camera-af)"
	m=$(media_dev)
	say "lens: $(cat /sys/class/video4linux/"$(basename "$lsd")"/name) ($lsd), media $m"
	media-ctl -d "$m" -p | grep -E -A4 "entity.*ak7375" || die "the lens is not in the media graph (no lens-focus link?)"
	# Held open so it stays powered between the captures (runtime PM)
	exec 3<"$lsd"
	since_mark focus | grep -E "ak7375|product ID"
	link_params
	setup_formats
	stride=$(v4l2-ctl -d "$(video_dev)" --get-fmt-video | sed -n 's/.*Bytes per Line *: *//p')
	for p in $POSITIONS; do
		v4l2-ctl -d "$lsd" -c focus_absolute="$p" || die "focus_absolute=$p"
		sleep 0.3
		f=/var/tmp/c3-$SENSOR-focus-$p.raw
		rm -f "$f"
		timeout 10 v4l2-ctl -d "$(video_dev)" --stream-mmap --stream-count=1 --stream-skip=4 --stream-to="$f" >/dev/null 2>&1
		[ -s "$f" ] || { say "pos $p: no frame"; continue; }
		say "pos $p sharpness $(sharpness "$f" "$stride")"
	done
	say "focus now: $(v4l2-ctl -d "$lsd" -C focus_absolute 2>&1)"
	exec 3<&-
	since_mark focus | grep -E "ak7375" | tail -5
	;;
pstore)
	ls -l /sys/fs/pstore/
	for f in /sys/fs/pstore/console-ramoops* /sys/fs/pstore/dmesg-ramoops*; do
		[ -f "$f" ] && { say "== $f"; tail -60 "$f"; }
	done
	;;
unload)
	mark unload
	for m in ak7375 gs201_csis phy_gs201_mipi_dcphy_rx imx374 s5k3k1 s5k2la s5kgn3; do loaded "$m" && rmmod "$m"; done
	say "unloaded (s2mpb02-regulator kept: BB stays on)"
	;;
*)
	die "unknown STAGE=$STAGE"
	;;
esac
