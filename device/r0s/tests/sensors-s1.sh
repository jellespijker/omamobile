#!/bin/bash
# SPDX-License-Identifier: MIT
#
# sensors-s1.sh: sensors stage S1 (HARDWARE-REMAINING.md section 3, path A,
# corrected): the AP talks to the motion and environment sensors itself,
# with the sensor hub's CPU held in reset.
#
# What the evidence says (details in the kernel tree's
# arch/arm64/boot/dts/exynos/exynos2200-r0s-sensors.dts):
#  - The sensors are NOT on CMGP USI5 (hsi2c_34/35, spi_17): the hub
#    firmware's channel tables put them on CHUB's own blocks and pads, in
#    the CHUB power domain:
#      LSM6DSO (accel/gyro)  I3C_CHUB, pads gph4-0 (SCL) / gph4-1 (SDA)
#      AK09918C (mag) 0x0c   hub I2C channel 3 = 0x14980000, gph1-2/gph1-3
#      LPS22HH (baro) 0x5d   same bus
#      STK33915 (ALS/prox) 0x48  hub I2C channel 6 = 0x14990000, gph4-2/3
#      sensor supply switch  gph5-4 (CHUB pin 24), output, active high
#  - So this DTB switches the CHUB domain on from the AP (PMU, then the
#    CHUB TZPC SMC 0x82000710, then CMU_CHUB init), registers GPIO_CHUB
#    (0x149d0000) and bit-bangs I2C on those pads (LSM6DSO answers I2C on
#    its I3C pads until it gets an I3C dynamic address).
#
# Kernel: branch sensors/s1, DTB exynos2200-r0s-sensors.dtb; modules
# i2c-gpio, st_lsm6dsx_i2c, ak8975, st_pressure_i2c (kernel.config lines
# in the report). Runs on the phone as root, one stage per call, with
# `dmesg -w` streamed to the laptop first, the phone above 50 % on the
# charger, the user nearby:
#
#   tools/phone-ssh 'STAGE=pre bash -s' < device/r0s/tests/sensors-s1.sh
#
# Stages, in order, one per call (one boot; after a hang, reboot and go
# on from the stage that hung only once the cause is understood):
#   pre    read-only: DT nodes, parameters, PMU CHUB/CHUBVTS/CHUB_CPU
#          status (the PMU is always readable), deferred devices
#   pmu    chub_on_allowed=1 seq_stop_after=1: PMU only (CHUB_CONFIGURATION,
#          wait CHUB_STATUS, CHUB_OPTION bit 2 = 0, CHUB_OUT bit 11 = 1)
#   smc    seq_stop_after=2: + the TZPC SMC (SMC_CMD_CONN_IF, CHUB)
#   init   seq_stop_after=0: + chub_cmu_init (25 writes), "power on";
#          pinctrl_chub probes, the sensor supply goes on, three I2C buses
#   bus    one register read per chip over the bit-banged buses (no driver)
#   diag   read-only, domain on: PMU CHUB bits, GPIO_CHUB CON/DAT/PUD/DRV of
#          gph0-gph5 (the registers the hub firmware itself reads/writes),
#          SYSREG_CHUB 0x104/0x108 (vendor chub_save), the SDA/SCL levels
#          of the idle buses (debugfs gpio and the DAT bits)
#   io     S1 boot only (DTB without regulator-chub-sensors-io): drive
#          gph5-2 high as the hub's sensor power routine does (fw 0x3f6e/
#          0x3f76), wait 150 ms, repeat the bus reads; a holder process
#          keeps the line (/run/r0s-sensor-io.pid). With the S1b DTB the
#          regulator chub_sensor_io does this at init and `io` only checks
#   pulls  is the sensor side of the buses powered? Unbinds the three
#          i2c-gpio buses, then reads each bus pad as an input with the
#          internal pull off and pulled down, with gph5-2 low and high.
#          The hub keeps no internal pull on its I2C pads (fw 0x3f3e-
#          0x3f56), so the board has external pull-ups, normally to the
#          sensors' IO rail: a line that stays high against the internal
#          pull-down has a powered pull-up behind it. Rebinds the buses at
#          the end. Only GPIO reads and pull changes; gph5-4 stays high.
#   rail   RAIL=LDO19S|LDO22M|LDO27M|LDO29M: switch one rail stock keeps
#          always on (no consumer in its tree) but the bootloader leaves off
#          on at its stock voltage/mode (PMIC driver debugfs stock_on,
#          gated by allow_stock_on), then pulls and the bus reads. Rails
#          stay on until reboot (stock has them on all the time); go in
#          the order LDO19S, LDO22M, LDO27M, LDO29M and stop at the first
#          that makes the pads read 1 against the pull-down.
#   check  permanent kernel (sensors in the board file, CHUB on at boot):
#          pd_chub on, the rails, the three iio devices bound from DT, one
#          reading each
#   orient POSE=flat|up|left: mount-matrix check. Reads raw accel and
#          magnetometer, applies in_mount_matrix, compares with the
#          expected Linux/Android frame (x right, y up, z out of the
#          screen; at rest the accelerometer reads +g opposite gravity):
#            flat  face up on a table      accel (0, 0, +g); magn z < 0
#                                          (north of the equator)
#            up    portrait, upright,      accel (0, +g, 0)
#                  screen facing you
#            left  landscape, the phone's  accel (+g, 0, 0)
#                  left edge down
#          Prints a raw-axis -> device-axis row for each pose, from which
#          a wrong matrix can be rebuilt.
#   imu    st_lsm6dsx on the address `bus` found, in_accel_*_raw
#   mag    ak8975 (ak09918) at 0x0c, in_magn_*_raw
#   baro   st_pressure (lps22hh) at 0x5d, in_pressure_raw
#   unload remove the devices, parameters back to 0 (the domain stays on
#          until reboot: chub_off_allowed is never set here)
#
# Expected (pass) lines:
#   pre:  "power-domain@1b00: off at probe" (or "on"; either is fine),
#         CHUB_CPU_STATUS bit 0 = 0, CHUBVTS_STATUS bit 0 = 1,
#         "149d0000.pinctrl" in devices_deferred,
#         "power-on refused: chub_on_allowed is not set" in dmesg
#   pmu:  "CHUBVTS_STATUS 0x1, CHUB_CPU_STATUS 0x0" (bit 0 of each),
#         "on 1: CHUB_STATUS ...: wait for bits 0x1 == 0x1" without
#         "timed out", "on 3: CHUB_OUT", "stopping after the PMU as asked";
#         afterwards PMU CHUB_STATUS bit 0 = 1
#   smc:  "setting the access controller (SMC 0x82000710, 0x200000000, 0, 0)",
#         "SMC returned 0x0", "stopping after the SMC as asked"
#   init: "cmu_init 0: CLK_CON_MUX_MUX_CHUB_TIMER" .. "cmu_init 24: MEMCLK",
#         "power on", no pinctrl error, three i2c-gpio adapters
#   bus:  imu  0x6a or 0x6b reg 0x0f = 0x6c (LSM6DSO WHO_AM_I)
#         mag  0x0c reg 0x00 = 0x48, reg 0x01 = 0x0c (AK09918 WIA1/WIA2)
#         baro 0x5d reg 0x0f = 0xb3 (LPS22HH WHO_AM_I)
#         light 0x48 acks (STK33915; value only reported)
#   diag: CHUB_STATUS 1; gph1/gph4 CON per pin 0 (input, i2c-gpio idle)
#         or 1; SDA/SCL "in hi" (pull-ups present). Both low = no pull-up
#         or pads unpowered: stop, report.
#   pulls: per pad and condition "1"/"0". All 1 with pull-down, either
#         gph5-2 level: the bus is powered and pulled up, the chips are
#         there but silent (go to S1b's cold power order, then pin checks).
#         All 0 with pull-down: nothing powers the pull-ups (the sensors'
#         IO rail is off: supply hypothesis). Following gph5-2: gph5-2 is
#         that rail's enable.
#   io:   any chip answering after gph5-2 high (expect the same values as
#         bus). Still all NACK: report diag before and after.
#   imu:  lsm6dso_accel iio device; phone flat on the table: |z| about
#         16400 raw at the default 2 g scale (0.061 mg/LSB), x and y small
#   mag:  in_magn_[xyz]_raw nonzero and changing when the phone turns
#   baro: in_pressure_raw * in_pressure_scale about 95-105 (kPa)
#
# Stop conditions (any of):
#  - no new dmesg line for 10 s after a stage started: a bus hang (silent
#    reset likely). Hold the power key for the forced reset, collect pstore
#    with r0s-cycle.sh, report the last line. pmu/smc/init are the stages
#    that can hang the SoC; bus..baro only bit-bang GPIOs (no hang).
#  - pre: CHUB_CPU_STATUS bit 0 = 1 (the hub's CPU runs: it owns the
#    buses) or CHUBVTS_STATUS bit 0 = 0 (no path to CHUB)
#  - "timed out", "refused" (other than the expected pre line), "SMC
#    returned" anything but 0x0, "access controller SMC failed"
#  - bus: no chip answers on any bus (supply or pads wrong): stop, report
#    the gpio lines (stage bus prints them); do not go on to imu..baro
#
# Never, while pd_chub is off (before `init` passed): read
# /sys/kernel/debug/pinctrl/149d0000.pinctrl*, /sys/kernel/debug/regmap/
# *14800000* or *149e0000*, or suspend the phone (the CHUB pin controller's
# registers are in that domain).

set -u
STAGE=${STAGE:-pre}
PD=/sys/module/exynos_pm_domains/parameters
PCTL=149d0000.pinctrl

say() { printf '%s\n' "$*"; }
die() { printf 'STOP: %s\n' "$*"; exit 1; }
mark() { echo "sensors-s1: $*" > /dev/kmsg; say "== $*"; }

# Read PMU registers (0x15860000 + offset) through /dev/mem
pmu() {
	python3 - "$@" <<'EOF'
import mmap, os, struct, sys
fd = os.open("/dev/mem", os.O_RDONLY | os.O_SYNC)
m = mmap.mmap(fd, 0x4000, mmap.MAP_SHARED, mmap.PROT_READ, offset=0x15860000)
for a in sys.argv[1:]:
    name, off = a.split("=")
    print("%-24s 0x%04x = 0x%08x" % (name, int(off, 16),
          struct.unpack_from("<I", m, int(off, 16))[0]))
EOF
}

pmu_all() {
	pmu CHUB_CONFIGURATION=1b00 CHUB_STATUS=1b04 CHUB_STATES=1b08 \
	    CHUB_OPTION=1b0c CHUB_OUT=1b20 CHUB_CPU_CONFIGURATION=3840 \
	    CHUB_CPU_STATUS=3844 CHUBVTS_STATUS=2184
}

pmu_bit() {	# pmu_bit OFFSET BIT -> 0/1
	local v
	v=$(pmu x="$1" | sed 's/.*= //')
	echo $(( (v >> $2) & 1 ))
}

dt_has() { [ -d "/proc/device-tree/$1" ] || find /proc/device-tree/ -maxdepth 3 -name "$1" | grep -q .; }

check_dmesg() {
	local bad
	bad=$(dmesg | grep -E 'power-domain@1b00|149d0000\.pinctrl|i2c-chub|chub_sensor' |
		grep -E 'timed out|failed|refused: the|SMC returned 0x[1-9a-f]|error|-110')
	[ -z "$bad" ] || { say "$bad"; return 1; }
}

since_mark() {	# dmesg lines since the last mark of this stage
	dmesg | awk -v m="sensors-s1: $1" 'index($0, m) {p = 1; n = ""} p {n = n $0 "\n"} END {printf "%s", n}'
}

retry_probe() {
	echo $PCTL > /sys/bus/platform/drivers_probe 2>/dev/null
	sleep 2
}

# Bus number of the i2c-gpio adapter of DT node $1
bus_of() {
	local d
	for d in /sys/bus/i2c/devices/i2c-*; do
		[ "$(basename "$(readlink -f "$d/of_node" 2>/dev/null)")" = "$1" ] &&
			{ basename "$d" | sed 's/i2c-//'; return; }
	done
}

# i2c_read BUS ADDR REG: one byte, write-reg + repeated-start read
i2c_read() {
	python3 - "$@" <<'EOF'
import ctypes, fcntl, os, sys
bus, addr, reg = int(sys.argv[1]), int(sys.argv[2], 0), int(sys.argv[3], 0)
class msg(ctypes.Structure):
    _fields_ = [("addr", ctypes.c_uint16), ("flags", ctypes.c_uint16),
                ("len", ctypes.c_uint16), ("buf", ctypes.c_void_p)]
class rdwr(ctypes.Structure):
    _fields_ = [("msgs", ctypes.POINTER(msg)), ("nmsgs", ctypes.c_uint32)]
w = (ctypes.c_uint8 * 1)(reg); r = (ctypes.c_uint8 * 1)()
msgs = (msg * 2)(msg(addr, 0, 1, ctypes.addressof(w)),
                 msg(addr, 1, 1, ctypes.addressof(r)))
fd = os.open("/dev/i2c-%d" % bus, os.O_RDWR)
try:
    fcntl.ioctl(fd, 0x0707, rdwr(msgs, 2))
    print("0x%02x" % r[0])
except OSError as e:
    print("nack (%s)" % e.strerror)
EOF
}

expect_reg() {	# expect_reg LABEL BUS ADDR REG WANT
	local v
	v=$(i2c_read "$2" "$3" "$4")
	say "$1: bus $2 addr $3 reg $4 = $v (expect $5)"
	[ "$v" = "$5" ]
}

new_dev() {	# new_dev BUS NAME ADDR
	echo "$2 $3" > "/sys/bus/i2c/devices/i2c-$1/new_device" || return 1
	sleep 1
}

iio_by_name() {
	local d
	for d in /sys/bus/iio/devices/iio:device*; do
		[ "$(cat "$d/name" 2>/dev/null)" = "$1" ] && { echo "$d"; return; }
	done
}

# Read 32-bit registers: mem_rd BASE OFF... (one block known powered)
mem_rd() {
	python3 - "$@" <<'EOF2'
import mmap, os, struct, sys
base = int(sys.argv[1], 16)
fd = os.open("/dev/mem", os.O_RDONLY | os.O_SYNC)
m = mmap.mmap(fd, 0x1000, mmap.MAP_SHARED, mmap.PROT_READ, offset=base)
print(" ".join("+%03x=%08x" % (int(o, 16), struct.unpack_from("<I", m, int(o, 16))[0])
               for o in sys.argv[2:]))
EOF2
}

# gpiochip device of a GPIO_CHUB bank, from debugfs (gpiochipN: ... gph5:)
chip_of() {
	sed -n "s/^\(gpiochip[0-9]*\): .*149d0000\.pinctrl, $1:.*/\1/p" /sys/kernel/debug/gpio
}

# hold_high CHIP LINE: request the line as output 1 (GPIO v2 uAPI) and keep
# it in a detached holder process; its pid goes to /run/r0s-sensor-io.pid
hold_high() {
	python3 - "$@" <<'EOF2'
import fcntl, os, struct, sys, time
chip, line = sys.argv[1], int(sys.argv[2])
OUTPUT, PULL_UP = 1 << 3, 1 << 8
req = bytearray(592)
struct.pack_into("<I", req, 0, line)                       # offsets[0]
req[256:256 + 17] = b"r0s-sensor-io-en\0"                  # consumer
struct.pack_into("<QI", req, 288, OUTPUT | PULL_UP, 1)      # flags, num_attrs
struct.pack_into("<IIQQ", req, 288 + 32, 2, 0, 1, 1)        # OUTPUT_VALUES 1, mask 1
struct.pack_into("<II", req, 288 + 272, 1, 0)               # num_lines, ev buf
fd = os.open("/dev/" + chip, os.O_RDWR)
fcntl.ioctl(fd, 0xC250B407, req)                           # GPIO_V2_GET_LINE
lfd = struct.unpack_from("<i", req, 588)[0]
pid = os.fork()
if pid:
    open("/run/r0s-sensor-io.pid", "w").write("%d\n" % pid)
    print("gph5-2 driven high, held by pid %d" % pid)
    sys.exit(0)
os.setsid()
for f in (0, 1, 2):
    os.close(f)
while True:
    time.sleep(3600)
EOF2
}

diag() {
	local b
	pmu_all
	[ "$(pmu_bit 1b04 0)" = 1 ] || die "CHUB_STATUS bit 0 clear: the CHUB block is off, no reads"
	for b in 0 1 2 3 4 5; do
		# shellcheck disable=SC2046 # four offsets, split on purpose
		say "gph$b CON/DAT/PUD/DRV: $(mem_rd 149d0000 $(printf '%x %x %x %x' $((b * 0x20)) $((b * 0x20 + 4)) $((b * 0x20 + 8)) $((b * 0x20 + 12))))"
	done
	say "SYSREG_CHUB: $(mem_rd 149e0000 104 108)"
	say "-- gpio lines (SDA/SCL idle: in hi = pulled up):"
	awk '/^gpiochip/ {p = /149d0000\.pinctrl/} p' /sys/kernel/debug/gpio
}

bus_reads() {
	local imu mb li ok=0
	imu=$(bus_of i2c-chub-imu); mb=$(bus_of i2c-chub-magbaro); li=$(bus_of i2c-chub-light)
	[ -n "$imu" ] && [ -n "$mb" ] && [ -n "$li" ] || die "run STAGE=init first"
	expect_reg imu "$imu" 0x6a 0x0f 0x6c && { ok=1; echo 0x6a > /run/r0s-imu-addr; }
	expect_reg imu "$imu" 0x6b 0x0f 0x6c && { ok=1; echo 0x6b > /run/r0s-imu-addr; }
	expect_reg mag "$mb" 0x0c 0x00 0x48 && ok=1
	expect_reg mag "$mb" 0x0c 0x01 0x0c
	expect_reg baro "$mb" 0x5d 0x0f 0xb3 && ok=1
	expect_reg baro-alt "$mb" 0x5c 0x0f 0xb3
	say "light: bus $li addr 0x48 reg 0x3e = $(i2c_read "$li" 0x48 0x3e) (STK3A9x PDT_ID; reported only)"
	say "light: bus $li addr 0x48 reg 0x00 = $(i2c_read "$li" 0x48 0x00)"
	[ $ok = 1 ]
}

# pad_read CHIP LINE BIAS: request as input (BIAS = off|down|up), wait
# 20 ms, print the level, release
pad_read() {
	python3 - "$@" <<'EOF2'
import fcntl, os, struct, sys, time
chip, line, bias = sys.argv[1], int(sys.argv[2]), sys.argv[3]
INPUT = 1 << 2
B = {"up": 1 << 8, "down": 1 << 9, "off": 1 << 10}[bias]
req = bytearray(592)
struct.pack_into("<I", req, 0, line)
req[256:256 + 15] = b"r0s-sensor-pad\0"
struct.pack_into("<QI", req, 288, INPUT | B, 0)
struct.pack_into("<II", req, 288 + 272, 1, 0)
fd = os.open("/dev/" + chip, os.O_RDWR)
fcntl.ioctl(fd, 0xC250B407, req)
lfd = struct.unpack_from("<i", req, 588)[0]
time.sleep(0.02)
vals = bytearray(struct.pack("<QQ", 0, 1))
fcntl.ioctl(lfd, 0xC010B40E, vals)                  # GPIO_V2_LINE_GET_VALUES
print(struct.unpack_from("<Q", vals, 0)[0] & 1)
os.close(lfd); os.close(fd)
EOF2
}

# set_out CHIP LINE VALUE: drive a free line, hold it in a detached process
# (pid in /run/r0s-sensor-io.pid, as hold_high)
set_out() {
	python3 - "$@" <<'EOF2'
import fcntl, os, struct, sys, time
chip, line, v = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
req = bytearray(592)
struct.pack_into("<I", req, 0, line)
req[256:256 + 17] = b"r0s-sensor-io-en\0"
struct.pack_into("<QI", req, 288, (1 << 3) | (1 << 8), 1)
struct.pack_into("<IIQQ", req, 288 + 32, 2, 0, v, 1)
struct.pack_into("<II", req, 288 + 272, 1, 0)
fd = os.open("/dev/" + chip, os.O_RDWR)
fcntl.ioctl(fd, 0xC250B407, req)
pid = os.fork()
if pid:
    open("/run/r0s-sensor-io.pid", "w").write("%d\n" % pid)
    sys.exit(0)
os.setsid()
for f in (0, 1, 2):
    os.close(f)
while True:
    time.sleep(3600)
EOF2
}

release_io() {
	[ -e /run/r0s-sensor-io.pid ] && kill "$(cat /run/r0s-sensor-io.pid)" 2>/dev/null
	rm -f /run/r0s-sensor-io.pid
	sleep 0.2
}

pulls() {
	local c1 c4 c5 io levels line p n
	[ "$(pmu_bit 1b04 0)" = 1 ] || die "CHUB_STATUS bit 0 clear: run init first"
	c1=$(chip_of gph1); c4=$(chip_of gph4); c5=$(chip_of gph5)
	[ -n "$c1" ] && [ -n "$c4" ] && [ -n "$c5" ] || die "no gpiochip for gph1/gph4/gph5"
	if grep -c chub_sensor_io /sys/kernel/debug/regulator/regulator_summary >/dev/null 2>&1; then
		levels="reg"	# gph5-2 belongs to the chub_sensor_io regulator (on)
	else
		levels="1 0 1"
	fi
	for n in i2c-chub-imu i2c-chub-magbaro i2c-chub-light; do
		[ -e /sys/bus/platform/drivers/i2c-gpio/$n ] &&
			echo $n > /sys/bus/platform/drivers/i2c-gpio/unbind
	done
	sleep 0.5
	for io in $levels; do
		if [ "$io" != reg ]; then
			release_io
			set_out "$c5" 2 "$io" || die "could not drive gph5-2"
			sleep 0.2
		fi
		line="gph5-2=$io:"
		for p in "$c1 2 magbaro-scl" "$c1 3 magbaro-sda" "$c4 0 imu-scl" \
			 "$c4 1 imu-sda" "$c4 2 light-scl" "$c4 3 light-sda"; do
			# shellcheck disable=SC2086 # chip, line, label
			set -- $p
			line="$line $3 off=$(pad_read "$1" "$2" off) down=$(pad_read "$1" "$2" down)"
		done
		say "$line"
	done
	for p in "$c1 2" "$c1 3" "$c4 0" "$c4 1" "$c4 2" "$c4 3"; do
		# shellcheck disable=SC2086
		set -- $p; pad_read "$1" "$2" up >/dev/null
	done
	for n in i2c-chub-imu i2c-chub-magbaro i2c-chub-light; do
		echo $n > /sys/bus/platform/drivers/i2c-gpio/bind 2>/dev/null
	done
	sleep 1
	for n in i2c-chub-imu i2c-chub-magbaro i2c-chub-light; do say "$n: i2c-$(bus_of $n)"; done
}

case $STAGE in
pre)
	mark "S1 pre: read-only checks"
	for n in power-domain@1b00 pinctrl@149d0000 i2c-chub-imu i2c-chub-magbaro \
		 i2c-chub-light regulator-chub-sensors; do
		dt_has "$n" && say "dt: $n present" || die "dt: $n missing: not the -sensors DTB"
	done
	for p in chub_on_allowed chub_off_allowed seq_stop_after trace_delay_ms; do
		[ -e $PD/$p ] || die "$PD/$p missing: kernel without sensors/s1"
		say "$p=$(cat $PD/$p)"
	done
	pmu_all
	[ "$(pmu_bit 3844 0)" = 0 ] || die "CHUB_CPU_STATUS bit 0 set: the hub's CPU runs"
	[ "$(pmu_bit 2184 0)" = 1 ] || die "CHUBVTS_STATUS bit 0 clear: no bus to CHUB"
	[ -e /sys/bus/platform/devices/$PCTL/driver ] && die "$PCTL already bound"
	grep -E "$PCTL|i2c-chub|regulator-chub" /sys/kernel/debug/devices_deferred 2>/dev/null
	dmesg | grep -E 'power-domain@1b00' | tail -n 5
	;;
pmu)
	mark "S1 pmu: PMU steps only"
	echo 200 > $PD/trace_delay_ms
	echo 1 > $PD/seq_stop_after
	echo 1 > $PD/chub_on_allowed
	retry_probe
	# Back to refusing before any other deferred-probe pass runs it again
	echo 0 > $PD/chub_on_allowed
	echo 0 > $PD/seq_stop_after
	since_mark "S1 pmu" | grep -E 'power-domain@1b00'
	pmu_all
	[ "$(pmu_bit 1b04 0)" = 1 ] || die "CHUB_STATUS bit 0 clear after the PMU steps"
	check_dmesg || die "error lines above"
	;;
smc)
	mark "S1 smc: PMU + TZPC SMC"
	echo 200 > $PD/trace_delay_ms
	echo 2 > $PD/seq_stop_after
	echo 1 > $PD/chub_on_allowed
	retry_probe
	echo 0 > $PD/chub_on_allowed
	echo 0 > $PD/seq_stop_after
	since_mark "S1 smc" | grep -E 'power-domain@1b00'
	since_mark "S1 smc" | grep -q 'SMC returned 0x0' || die "no 'SMC returned 0x0'"
	check_dmesg || die "error lines above"
	;;
init)
	mark "S1 init: full power-on, pinctrl_chub, supply, buses"
	echo 200 > $PD/trace_delay_ms
	echo 0 > $PD/seq_stop_after
	echo 1 > $PD/chub_on_allowed
	retry_probe
	echo 0 > $PD/trace_delay_ms
	modprobe i2c-gpio
	modprobe i2c-dev 2>/dev/null
	sleep 3
	since_mark "S1 init" | grep -E 'power-domain@1b00|149d0000|i2c-chub|chub_sensor|i2c-gpio'
	[ -e /sys/bus/platform/devices/$PCTL/driver ] || die "$PCTL not bound"
	grep -q chub_sensor_ldo /sys/kernel/debug/regulator/regulator_summary 2>/dev/null &&
		grep chub_sensor_ldo /sys/kernel/debug/regulator/regulator_summary
	for n in i2c-chub-imu i2c-chub-magbaro i2c-chub-light; do
		b=$(bus_of $n); say "$n: i2c-${b:-MISSING}"
		[ -n "$b" ] || die "$n has no adapter"
	done
	check_dmesg || die "error lines above"
	;;
bus)
	mark "S1 bus: one register per chip"
	bus_reads || die "no chip answered: supply (gph5-4/gph5-2) or pads wrong"
	;;
diag)
	mark "S1 diag: CHUB pads, read-only"
	diag
	;;
io)
	mark "S1 io: gph5-2 high (the hub's second sensor enable)"
	[ "$(pmu_bit 1b04 0)" = 1 ] || die "CHUB_STATUS bit 0 clear: run init first"
	if grep -c chub_sensor_io /sys/kernel/debug/regulator/regulator_summary >/dev/null 2>&1; then
		say "regulator chub_sensor_io present (S1b DTB): not touching gph5-2"
		grep chub_sensor_io /sys/kernel/debug/regulator/regulator_summary
	elif [ -e /run/r0s-sensor-io.pid ] && kill -0 "$(cat /run/r0s-sensor-io.pid)" 2>/dev/null; then
		say "gph5-2 already held by pid $(cat /run/r0s-sensor-io.pid)"
	else
		chip=$(chip_of gph5); [ -n "$chip" ] || die "no gpiochip for gph5"
		hold_high "$chip" 2 || die "could not drive gph5-2"
		sleep 0.2
	fi
	diag
	bus_reads || die "still no chip answers with gph5-2 high"
	;;
pulls)
	mark "S1 pulls: is the sensor side of the buses powered?"
	pulls
	;;
rail)
	# RAIL=LDO19S|LDO22M|LDO27M|LDO29M: one stock always-on rail on, at
	# its stock voltage and mode, through the PMIC driver's debugfs
	mark "S1 rail ${RAIL:-?}: stock rail on, then pulls and bus"
	case ${RAIL:-} in
	LDO19S) pm=pmic-2 ;;
	LDO22M|LDO27M|LDO29M) pm=pmic-1 ;;
	*) die "RAIL must be LDO19S, LDO22M, LDO27M or LDO29M" ;;
	esac
	f=$(ls -d /sys/kernel/debug/*"$pm"*/stock_on 2>/dev/null | head -n 1)
	[ -n "$f" ] || die "no stock_on for $pm: kernel without 6494ff14d?"
	grep -E "^${RAIL} " "${f%/stock_on}/ldos"
	echo 1 > /sys/module/s2mps25_acpm_regulator/parameters/allow_stock_on
	echo "$RAIL" > "$f" || { echo 0 > /sys/module/s2mps25_acpm_regulator/parameters/allow_stock_on; die "stock_on $RAIL failed"; }
	echo 0 > /sys/module/s2mps25_acpm_regulator/parameters/allow_stock_on
	grep -E "^${RAIL} " "${f%/stock_on}/ldos"
	since_mark "S1 rail" | grep -E "$RAIL"
	sleep 0.2
	pulls
	bus_reads || say "no chip answers with $RAIL on"
	;;
check)
	mark "S3 check: permanent sensors"
	pmu_all
	[ "$(pmu_bit 1b04 0)" = 1 ] || die "CHUB_STATUS 0: pd_chub not on (chub_on_allowed=0?)"
	grep -E "vdd_ldo(19s|22|27|29)|chub_sensor" /sys/kernel/debug/regulator/regulator_summary
	dmesg | grep -E "LDO(19S|22M|27M|29M)|selector 0x" | tail -n 8
	for n in lsm6dso_accel lsm6dso_gyro ak09918 lps22hh; do
		d=$(iio_by_name $n); [ -n "$d" ] || die "no $n iio device"
		say "$n: $d $(cat "$d/in_mount_matrix" 2>/dev/null)"
	done
	d=$(iio_by_name lsm6dso_accel); say "accel raw: $(cat $d/in_accel_x_raw) $(cat $d/in_accel_y_raw) $(cat $d/in_accel_z_raw) scale $(cat $d/in_accel_scale)"
	d=$(iio_by_name ak09918); say "magn raw: $(cat $d/in_magn_x_raw) $(cat $d/in_magn_y_raw) $(cat $d/in_magn_z_raw)"
	d=$(iio_by_name lps22hh); say "pressure: $(awk -v r="$(cat $d/in_pressure_raw)" -v s="$(cat $d/in_pressure_scale)" 'BEGIN {print r * s}') kPa"
	;;
orient)
	mark "S3 orient ${POSE:-?}"
	a=$(iio_by_name lsm6dso_accel); m=$(iio_by_name ak09918)
	[ -n "$a" ] && [ -n "$m" ] || die "no lsm6dso_accel/ak09918 iio device"
	python3 - "${POSE:-}" "$a" "$m" <<'EOF2'
import sys, time
pose, a, m = sys.argv[1:4]
def rd(d, ch):
    return [float(open(f"{d}/in_{ch}_{x}_raw").read()) for x in "xyz"]
def mat(d):
    t = open(f"{d}/in_mount_matrix").read().strip()
    return [[float(v) for v in r.split(",")] for r in t.split(";")]
def avg(d, ch, n=10):
    s = [0.0, 0.0, 0.0]
    for _ in range(n):
        for i, v in enumerate(rd(d, ch)): s[i] += v / n
        time.sleep(0.05)
    return s
def apply(M, v): return [sum(M[r][c] * v[c] for c in range(3)) for r in range(3)]
ar, mr = avg(a, "accel"), avg(m, "magn")
sc = float(open(f"{a}/in_accel_scale").read())
A, Mm = mat(a), mat(m)
ad, md = apply(A, ar), apply(Mm, mr)
g = [x * sc for x in ad]
print("accel raw %s -> device %s m/s^2 (matrix %s)" % ([round(x) for x in ar], [round(x, 2) for x in g], A))
print("magn  raw %s -> device %s (matrix %s)" % ([round(x) for x in mr], [round(x) for x in md], Mm))
big = max(range(3), key=lambda i: abs(ar[i]))
print("raw accel axis %s carries gravity, sign %+d" % ("xyz"[big], 1 if ar[big] > 0 else -1))
want = {"flat": 2, "up": 1, "left": 0}.get(pose)
if want is None:
    sys.exit("POSE must be flat, up or left")
ok = g[want] > 7 and all(abs(g[i]) < 3 for i in range(3) if i != want)
print("device %s = %+.2f m/s^2: %s" % ("xyz"[want], g[want], "PASS" if ok else "FAIL"))
print("matrix row %s (device %s) should be: %+d on raw %s" % (want, "xyz"[want], 1 if ar[big] > 0 else -1, "xyz"[big]))
if pose == "flat":
    print("magn device z %s (north of the equator expect < 0): %s" % (round(md[2]), "PASS" if md[2] < 0 else "FAIL"))
EOF2
	;;
imu)
	mark "S1 imu: st_lsm6dsx"
	b=$(bus_of i2c-chub-imu); a=$(cat /run/r0s-imu-addr 2>/dev/null) ||
		die "no IMU address: run STAGE=bus first"
	modprobe st_lsm6dsx_i2c || die "no st_lsm6dsx_i2c module"
	new_dev "$b" lsm6dso "$a" || die "new_device failed"
	d=$(iio_by_name lsm6dso_accel); [ -n "$d" ] || die "no lsm6dso_accel iio device"
	for c in x y z; do say "accel $c: $(cat $d/in_accel_${c}_raw)"; done
	say "accel scale: $(cat $d/in_accel_scale 2>/dev/null)"
	g=$(iio_by_name lsm6dso_gyro)
	[ -n "$g" ] && for c in x y z; do say "gyro $c: $(cat $g/in_anglvel_${c}_raw)"; done
	since_mark "S1 imu" | grep -E 'st_lsm6dsx|lsm6dso|i2c'
	;;
mag)
	mark "S1 mag: ak8975 (ak09918)"
	b=$(bus_of i2c-chub-magbaro)
	modprobe ak8975 || die "no ak8975 module"
	new_dev "$b" ak09918 0x0c || die "new_device failed"
	d=$(iio_by_name ak09918); [ -n "$d" ] || die "no ak09918 iio device"
	for _ in 1 2 3; do
		say "magn: $(cat $d/in_magn_x_raw) $(cat $d/in_magn_y_raw) $(cat $d/in_magn_z_raw)"
		sleep 1
	done
	since_mark "S1 mag" | grep -E 'ak8975|ak09918|i2c'
	;;
baro)
	mark "S1 baro: st_pressure (lps22hh)"
	b=$(bus_of i2c-chub-magbaro)
	modprobe st_pressure_i2c || die "no st_pressure_i2c module"
	new_dev "$b" lps22hh 0x5d || die "new_device failed"
	d=$(iio_by_name lps22hh); [ -n "$d" ] || die "no lps22hh iio device"
	r=$(cat $d/in_pressure_raw); s=$(cat $d/in_pressure_scale)
	say "pressure raw $r scale $s = $(awk -v r="$r" -v s="$s" 'BEGIN {print r * s}') kPa (expect 95-105)"
	say "temp raw: $(cat $d/in_temp_raw 2>/dev/null)"
	since_mark "S1 baro" | grep -E 'st_press|lps22hh|i2c'
	;;
unload)
	mark "S1 unload"
	[ -e /run/r0s-sensor-io.pid ] && kill "$(cat /run/r0s-sensor-io.pid)" 2>/dev/null &&
		rm -f /run/r0s-sensor-io.pid
	for n in i2c-chub-imu i2c-chub-magbaro; do
		b=$(bus_of $n); [ -n "$b" ] || continue
		for a in 0x6a 0x6b 0x0c 0x5d; do
			[ -e /sys/bus/i2c/devices/$b-00${a#0x} ] &&
				echo $a > /sys/bus/i2c/devices/i2c-$b/delete_device
		done
	done
	echo 0 > $PD/chub_on_allowed
	echo 0 > $PD/seq_stop_after
	echo 0 > $PD/trace_delay_ms
	;;
*) die "unknown STAGE=$STAGE" ;;
esac
