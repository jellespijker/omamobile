#!/bin/bash
# SPDX-License-Identifier: MIT
#
# camera-c2.sh: camera stage C2 (CAMERAS.md): one raw frame from the front
# camera (Sony IMX374) through CSIS0 and the CSIS WDMA into DRAM, without
# the Samsung ISP.
#
# Kernel: branch camera/c2 work on camera/c1 (audio/integration merged),
# DTB exynos2200-r0s-camera-c2.dtb; modules s2mpb02-regulator,
# imx374 (CONFIG_VIDEO_IMX374=m), phy-gs201-mipi-dcphy-rx
# (CONFIG_PHY_GS201_MIPI_DCPHY=m), gs201-csis (CONFIG_VIDEO_GS201_CSIS=m).
# Needs v4l-utils (media-ctl, v4l2-ctl) on the phone:
#   pacman --config /var/tmp/pacman-noomamobile.conf -S v4l-utils
# Runs on the phone as root, one stage per call, `dmesg -w` streamed to the
# laptop first:
#
#   tools/phone-ssh 'STAGE=setup bash -s' < device/r0s/tests/camera-c2.sh
#
# Stages, in order (one boot; every stage only adds to the one before):
#   setup  writes /etc/modprobe.d/omamobile-r0s-camera-test.conf so none of
#          the camera modules autoloads; reboot once if one is loaded now
#   pre    read-only: DT nodes, PMU status of NOCL1C/CSIS/ALLCSIS, the
#          genpd summary, CMA free, v4l-utils present
#   pmic   s2mpb02-regulator: BB on at 3.4 V (always on), rails off
#   sensor imx374: powers the sensor, reads 0x0016 = 0x0374, registers the
#          subdev, powers it down after 1 s (runtime PM)
#   power  phy-gs201-mipi-dcphy-rx: its probe attaches pd_allcsis, which
#          powers pd_nocl1c (PMU 0x1a80, D_TZPC_NOCL1C SMC, nocl1c_cmu_init;
#          the bootloader leaves it off), pd_csis (PMU 0x0710, 0x1f00) and
#          pd_allcsis (PMU 0x2000,
#          D_TZPC_CSIS SMC, S2MPU CSIS_D0..D2 restore, allcsis_cmu_init);
#          then gates the PHY slaves. TRACE_MS= announces each domain step
#          (exynos_pm_domains trace_delay_ms) so a hang shows its register
#   csis   gs201-csis: reads the link version, builds the media graph
#          (imx374 -> CSIS link 0 -> gs201-csis-wdma0)
#   link   one stream with link_only=1: PHY + link + sensor, WDMA off (no
#          memory written); counts frame start/end for ~2 s. Staged, as the
#          first run reset the phone with nothing logged:
#            TRACE_MS=150    announce every register access of the PHY, the
#                            CSIS and the sensor's stream-on, each followed
#                            by a 150 ms wait so the line reaches the laptop
#            STOP_CSIS=N     the link's stream-on stops after step N:
#                            1 SYSREG_CSIS read, 2 PHY configured (no
#                            register), 3 PHY powered on, 4 link started
#            STOP_PHY=N      the PHY power-on (step 3 above) stops after:
#                            1 clock rates, 2 slave power gating off, 3 slave
#                            reset held, 4 analog reset, 5 common setfile,
#                            6 lane setfile (7 = all: reset released)
#            STOP_SENSOR=N   the sensor's stream-on stops after: 1 powered,
#                            2 global table, 3 mode table, 4 controls
#          First run: TRACE_MS=150 STOP_CSIS=1, then STOP_CSIS=3 STOP_PHY=1
#          .. 6, then STOP_CSIS=3, STOP_CSIS=4, then STOP_SENSOR=1 .. 4, then
#          none. A hang's last "about to ..." line names the access.
#   status read-outs while streaming (link_only, WDMA off; FRAME=1: with the
#          WDMA): starts an 8 s stream in the background and samples twice,
#          1 s apart, all read only:
#            sensor over I2C (its bus, 16-bit registers): 0x0100 mode_select
#              (1 = streaming), 0x0005 frame_count (must advance), 0x0016
#              model ID, 0x0114 lane mode (3 = 4 lanes), 0x0112 data format
#            CSIS (debugfs 17030000.csis/status, vendor register names):
#              PHY_STATUS (STOPSTATEDAT 0xf + STOPSTATECLK 1 = lanes idle in
#              LP-11, no HS), INT_SRC0 decoded (ERR_SKEW, ERR_SOT_HS, ...),
#              FS/FE sources, FRM_CNT_CH0, ISP_CONFIG/RESOL_CH0
#            the PHY's lane registers (debugfs 170f0000.phy/regs)
#            the CSIS interrupt line in /proc/interrupts
#          SKEW_CAL=0 runs it with the D-PHY skew calibration off (vendor
#          value for older CSIS; diagnosis only)
#   Link options for status/link/frame (each -1 = the vendor's value):
#          DESKEW_LEVEL=0..15  link CMN_CTRL DESKEW_LEVEL (vendor: never
#                              written; reads 5 after the soft reset. Before
#                              1189fda67 the driver wrote 4 by mistake)
#          SETTLE=0..255       D-PHY data lane settle count (vendor 4nm
#                              table: 8 at 1721 Mbps)
#          SETTLE_CLK=0|1      its clock select (vendor: 0 at >= 1500 Mbps)
#   pstore after a reset: the previous boot's console from ramoops
#   frame  one frame through the WDMA into a buffer, written to
#          /var/tmp/c2-frame.raw (packed RAW10, GRBG, 1824x1368, the
#          driver's stride); dram_check reports how much of the buffer the
#          WDMA wrote. Convert on the laptop:
#            python3 device/r0s/tests/raw10-to-png.py c2-frame.raw out.png \
#                    1824 1368 STRIDE
#          (STRIDE from this stage's "bytesperline" line)
#   unload rmmod in reverse (the power domains stay on: camera_off_allowed
#          is not set)
#
# Expected (pass) lines:
#   pre:    PMU status words printed (NOCL1C +1a84, CSIS +1f04, ALLCSIS
#           +2004: 0 = off before `power`, as in the first C2 run)
#   pmic:   "S2MPB02_BB 3400000 enabled"
#   sensor: dmesg "imx374 ...: switching the bus's pads (on_i2c/off_i2c)",
#           "IMX374 found (model ID 0x0374)", no "-6"/"-110"/"-121";
#           "subdev: /dev/v4l-subdevN"
#   power:  dmesg "power-domain@1a80 ... power on" (SMC returned 0, the
#           cmu_init steps), "power-domain@1f00 ... power on", "power-domain@2000:
#           restoring the access controller (SMC ...)", "S2MPU restore" with
#           no "failed", "cmu_init" steps, "power on"; PHY probe without error
#   csis:   dmesg "17030000.csis: link 0 version 0x08000000" (expected),
#           "link 0 -> WDMA context 0, 4 D-PHY data lanes";
#           "media: /dev/mediaN", "video: /dev/videoN"
#   link:   dmesg "link 0: 1721 Mbps: settle 8 ...", "link 0 on: ...";
#           stats frame_start and frame_end grow (about 30/s), link_errors 0
#           or a few at start; no ECC/CRC flood
#   frame:  "DRAM check, frame 0 at 0x...: X of Y bytes written (P%)" with
#           P near 100; wdma_done >= 1; the .raw file has stride*1368 bytes
#
# Stop conditions:
#  - no new dmesg line for 10 s in `power` (bus hang: forced reset, pstore)
#  - power: an SMC or S2MPU "failed", or "NOCL1C ... is off"
#  - csis: version 0x00000000 or 0xffffffff (block not powered/clocked)
#  - link: frame_start stays 0 (sensor not streaming or PHY wrong): report
#    stats, regs and the PHY regs (this stage prints them); do not go on
#  - frame: wdma_done > 0 but 0 % written = DMA not reaching DRAM (the audio
#    lesson): report, do not retry blindly; any S2MPU fault line: report

set -u
STAGE=${STAGE:-pre}
TRACE_MS=${TRACE_MS:-0}
STOP_CSIS=${STOP_CSIS:-0}
STOP_PHY=${STOP_PHY:-0}
STOP_SENSOR=${STOP_SENSOR:-0}
FRAME=${FRAME:-0}
SKEW_CAL=${SKEW_CAL:--1}
DESKEW_LEVEL=${DESKEW_LEVEL:--1}
SETTLE=${SETTLE:--1}
SETTLE_CLK=${SETTLE_CLK:--1}
CONF=/etc/modprobe.d/omamobile-r0s-camera-test.conf
OUT=${OUT:-/var/tmp/c2-frame.raw}
W=1824
H=1368
MODS="exynos2200_camtest gs201_csis phy_gs201_mipi_dcphy_rx imx374 s2mpb02_regulator"

say() { printf '%s\n' "$*"; }
die() { printf 'STOP: %s\n' "$*"; exit 1; }
mark() { echo "camera-c2: $*" > /dev/kmsg; say "== $*"; }
loaded() { grep -q "^$1 " /proc/modules; }

since_mark() {
	dmesg | awk -v m="camera-c2: $1" 'index($0, m) {p = 1; n = ""} p {n = n $0 "\n"} END {printf "%s", n}'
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

reg_state() {	# reg_state NAME: "<microvolts> <state>" of a named regulator
	local d
	for d in /sys/class/regulator/regulator.*; do
		[ "$(cat "$d/name" 2>/dev/null)" = "$1" ] &&
			{ echo "$(cat "$d/microvolts") $(cat "$d/state")"; return; }
	done
}

media_dev() {
	local m
	for m in /dev/media*; do
		media-ctl -d "$m" -p 2>/dev/null | grep -q 'gs201-csis' && { echo "$m"; return; }
	done
}

video_dev() {
	local v
	for v in /sys/class/video4linux/video*; do
		[ "$(cat "$v/name")" = "gs201-csis-wdma0" ] && { echo "/dev/$(basename "$v")"; return; }
	done
}

sensor_name() {	# the imx374 subdev's entity name, "imx374 B-0010"
	local v
	for v in /sys/class/video4linux/v4l-subdev*; do
		case "$(cat "$v/name")" in imx374*) cat "$v/name"; return;; esac
	done
}

stats() { cat /sys/kernel/debug/17030000.csis/stats 2>/dev/null; }

link_params() {	# the options above; every one -1 unless given
	echo "$SKEW_CAL" > /sys/module/phy_gs201_mipi_dcphy_rx/parameters/skew_cal
	echo "$SETTLE" > /sys/module/phy_gs201_mipi_dcphy_rx/parameters/settle
	echo "$SETTLE_CLK" > /sys/module/phy_gs201_mipi_dcphy_rx/parameters/settle_clk
	echo "$DESKEW_LEVEL" > /sys/module/gs201_csis/parameters/deskew_level
	say "options: skew_cal $SKEW_CAL settle $SETTLE settle_clk $SETTLE_CLK deskew_level $DESKEW_LEVEL"
}

setup_formats() {
	local m s
	m=$(media_dev); [ -n "$m" ] || die "no gs201-csis media device"
	s=$(sensor_name); [ -n "$s" ] || die "no imx374 subdev"
	media-ctl -d "$m" -V "'$s':0 [fmt:SGRBG10_1X10/${W}x${H}]" || die "sensor format"
	media-ctl -d "$m" -V "'gs201-csis link 0':0 [fmt:SGRBG10_1X10/${W}x${H}]" || die "CSIS format"
	media-ctl -d "$m" -p | grep -E "entity|fmt:|->" | head -30
	v4l2-ctl -d "$(video_dev)" --set-fmt-video=width=$W,height=$H,pixelformat=pgAA || die "video format"
	v4l2-ctl -d "$(video_dev)" --get-fmt-video | grep -E "Width|Pixel|Bytes per Line|Size Image"
}

case $STAGE in
setup)
	mark setup
	{
		echo "# camera-c2.sh: no camera module binds at boot"
		for m in $MODS; do echo "blacklist $m"; done
	} > "$CONF"
	say "modprobe.d written: $CONF"
	for m in $MODS; do loaded "$m" && say "LOADED: $m (reboot, then run setup again)"; done
	;;
pre)
	mark pre
	[ -f "$CONF" ] || die "run STAGE=setup first"
	for m in $MODS; do loaded "$m" && die "$m is loaded: reboot first"; done
	find /proc/device-tree/ -maxdepth 3 -name 'csis@17030000' | grep -q . || die "no csis@17030000: wrong DTB (need -camera-c2)"
	say "PMU NOCL1C/CSIS/ALLCSIS/DCPHY: $(mem_rd 15860000 1a84 1f04 2004 0714)"
	# CMU_TOP CSIS clocks: MUX/DIV/GATE (bit 21 = open) of DCPHY, NOC, OIS_MCU
	say "CMU_TOP CSIS DCPHY/NOC/OIS mux: $(mem_rd 1a320000 10c4 10c8 10cc)"
	say "CMU_TOP CSIS DCPHY/NOC/OIS div: $(mem_rd 1a320000 1820 1824 1828)"
	say "CMU_TOP CSIS DCPHY/NOC/OIS gate: $(mem_rd 1a320000 2084 2088 208c)"
	grep -E "csis|allcsis" /sys/kernel/debug/pm_genpd/pm_genpd_summary 2>/dev/null
	grep -E "CmaTotal|CmaFree" /proc/meminfo
	if ! command -v media-ctl >/dev/null || ! command -v v4l2-ctl >/dev/null; then die "install v4l-utils"; fi
	;;
pmic)
	mark pmic
	modprobe s2mpb02-regulator || die "modprobe s2mpb02-regulator"
	sleep 2
	say "S2MPB02_BB $(reg_state S2MPB02_BB)"
	[ "$(reg_state S2MPB02_BB)" = "3400000 enabled" ] || die "BB is not on at 3.4 V"
	;;
sensor)
	mark sensor
	loaded s2mpb02_regulator || die "run STAGE=pmic first"
	modprobe imx374 || die "modprobe imx374"
	sleep 3
	since_mark sensor | grep -iE "imx374|2-0010"
	since_mark sensor | grep -qE "imx374.*(-6|-121|failed|error)" && die "imx374 probe problem (above)"
	since_mark sensor | grep -q "IMX374 found" || die "the sensor was not identified"
	say "identified (its subdev appears once gs201-csis has bound)"
	;;
power)
	mark power
	loaded imx374 || die "run STAGE=sensor first"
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
	since_mark csis | grep -E "17030000|csis"
	say "media: $(media_dev)  video: $(video_dev)"
	[ -n "$(video_dev)" ] || die "no video node"
	;;
link)
	mark link
	loaded gs201_csis || die "run STAGE=csis first"
	echo 1 > /sys/module/gs201_csis/parameters/link_only
	echo "$TRACE_MS" > /sys/module/gs201_csis/parameters/trace_delay_ms
	echo "$TRACE_MS" > /sys/module/phy_gs201_mipi_dcphy_rx/parameters/trace_delay_ms
	echo "$TRACE_MS" > /sys/module/imx374/parameters/trace_delay_ms
	echo "$STOP_CSIS" > /sys/module/gs201_csis/parameters/stream_stop_after
	echo "$STOP_PHY" > /sys/module/phy_gs201_mipi_dcphy_rx/parameters/stop_after
	echo "$STOP_SENSOR" > /sys/module/imx374/parameters/stream_stop_after
	say "trace ${TRACE_MS} ms, stop CSIS $STOP_CSIS PHY $STOP_PHY sensor $STOP_SENSOR"
	say "CMU_TOP CSIS DCPHY/NOC/OIS gate: $(mem_rd 1a320000 2084 2088 208c)"
	link_params
	setup_formats
	say "-- streaming 2 s with the WDMA off"
	# long enough for a traced run (hundreds of accesses x TRACE_MS)
	timeout $((3 + TRACE_MS * 2)) v4l2-ctl -d "$(video_dev)" --stream-mmap --stream-count=1 --stream-to=/dev/null
	echo 0 > /sys/module/gs201_csis/parameters/link_only
	for f in gs201_csis/parameters/trace_delay_ms phy_gs201_mipi_dcphy_rx/parameters/trace_delay_ms \
		 imx374/parameters/trace_delay_ms gs201_csis/parameters/stream_stop_after \
		 phy_gs201_mipi_dcphy_rx/parameters/stop_after imx374/parameters/stream_stop_after; do
		echo 0 > "/sys/module/$f"
	done
	since_mark link | grep -E "stopped after|stream-on" | tail -5
	stats
	since_mark link | grep -E "17030000|170f0000|imx374" | tail -30
	if stats | grep -qx "frame_start 0"; then
		say "WARNING: no frame start: the link registers and the PHY's follow"
		cat /sys/kernel/debug/17030000.csis/regs 2>/dev/null
		head -60 /sys/kernel/debug/170f0000.phy/regs 2>/dev/null
	fi
	;;
frame)
	mark frame
	loaded gs201_csis || die "run STAGE=csis first"
	link_params
	setup_formats
	rm -f "$OUT"
	timeout 10 v4l2-ctl -d "$(video_dev)" --stream-mmap --stream-count=1 --stream-skip=2 --stream-to="$OUT"
	stats
	since_mark frame | grep -E "DRAM check|WDMA|stopped|S2MPU|fault" | tail -20
	ls -l "$OUT" 2>/dev/null || die "no frame written"
	v4l2-ctl -d "$(video_dev)" --get-fmt-video | grep -E "Bytes per Line"
	;;
status)
	mark status
	loaded gs201_csis || die "run STAGE=csis first"
	echo $(( FRAME ? 0 : 1 )) > /sys/module/gs201_csis/parameters/link_only
	link_params
	setup_formats
	b=$(basename "$(readlink -f /sys/bus/i2c/drivers/imx374/*-0010)" | cut -d- -f1)
	[ -n "$b" ] || die "no imx374 device"
	say "imx374 is on I2C bus $b; skew_cal $SKEW_CAL; link_only $(( FRAME ? 0 : 1 ))"
	timeout 8 v4l2-ctl -d "$(video_dev)" --stream-mmap --stream-count=1 --stream-to=/dev/null &
	vpid=$!
	sleep 2
	for n in 1 2; do
		say "-- sample $n"
		python3 - "$b" <<'PYEOF'
import ctypes, fcntl, os, sys
bus = int(sys.argv[1])
class msg(ctypes.Structure):
    _fields_ = [("addr", ctypes.c_uint16), ("flags", ctypes.c_uint16),
                ("len", ctypes.c_uint16), ("buf", ctypes.c_void_p)]
class rdwr(ctypes.Structure):
    _fields_ = [("msgs", ctypes.POINTER(msg)), ("nmsgs", ctypes.c_uint32)]
fd = os.open("/dev/i2c-%d" % bus, os.O_RDWR)
def rd(reg, n):
    w = (ctypes.c_uint8 * 2)(reg >> 8, reg & 0xff); r = (ctypes.c_uint8 * 2)()
    m = (msg * 2)(msg(0x10, 0, 2, ctypes.addressof(w)), msg(0x10, 1, n, ctypes.addressof(r)))
    try:
        fcntl.ioctl(fd, 0x0707, rdwr(m, 2))
    except OSError as e:
        return "nack (%s)" % e.strerror
    return "0x%02x" % r[0] if n == 1 else "0x%02x%02x" % (r[0], r[1])
for reg, n, name in ((0x0100, 1, "mode_select"), (0x0005, 1, "frame_count"),
                     (0x0016, 2, "model_id"), (0x0114, 1, "csi_lane_mode"),
                     (0x0112, 2, "csi_data_format")):
    print("sensor 0x%04x %-16s %s" % (reg, name, rd(reg, n)))
PYEOF
		cat /sys/kernel/debug/17030000.csis/status
		grep -E "csis|17030000" /proc/interrupts
		sleep 1
	done
	say "-- PHY lane registers"
	head -40 /sys/kernel/debug/170f0000.phy/regs 2>/dev/null
	wait "$vpid"
	echo 0 > /sys/module/gs201_csis/parameters/link_only
	echo -1 > /sys/module/phy_gs201_mipi_dcphy_rx/parameters/skew_cal
	stats
	;;
pstore)
	ls -l /sys/fs/pstore/
	for f in /sys/fs/pstore/console-ramoops* /sys/fs/pstore/dmesg-ramoops*; do
		[ -f "$f" ] && { say "== $f"; tail -60 "$f"; }
	done
	;;
unload)
	mark unload
	for m in gs201_csis phy_gs201_mipi_dcphy_rx imx374; do loaded "$m" && rmmod "$m"; done
	say "unloaded (s2mpb02-regulator kept: BB stays on)"
	;;
*)
	die "unknown STAGE=$STAGE"
	;;
esac
