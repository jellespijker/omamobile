#!/bin/bash
# SPDX-License-Identifier: MIT
#
# camera-c1.sh: camera stage C1 (HARDWARE-REMAINING.md section 5,
# CAMERAS.md): power the front camera (Sony IMX374, hsi2c_7 @ 0x10) up in
# the stock order and read its chip ID. No sensor driver, no CSIS.
#
# Kernel: branch camera/c1 (on audio/integration), DTB
# exynos2200-r0s-camera.dtb; modules s2mpb02-regulator (CONFIG_REGULATOR_
# S2MPB02=m), exynos2200-camtest (CONFIG_EXYNOS2200_CAMTEST=m), i2c-gpio,
# i2c-dev. Runs on the phone as root, one stage per call, with `dmesg -w`
# streamed to the laptop first:
#
#   tools/phone-ssh 'STAGE=setup bash -s' < device/r0s/tests/camera-c1.sh
#
# Stages, in order:
#   setup  writes /etc/modprobe.d/omamobile-r0s-camera-test.conf so neither
#          module autoloads (both would otherwise bind from the DT at boot;
#          the PMIC driver writes the stock voltages when it binds). Reboot
#          once after it if either module is loaded now.
#   pre    read-only: DT nodes, the bit-banged PMIC bus answers at 0x59,
#          a dump of S2MPB02 registers 0x00-0x32 (bootloader state) with
#          the five front-camera rails decoded and compared with stock,
#          CMU_TOP CIS_CLK0 registers. Nothing is written anywhere.
#   pmic   modprobe s2mpb02-regulator: it logs every described output as
#          the bootloader left it, then the regulator core applies the
#          stock voltages (outputs stay as they were). BB is set to 3.4 V
#          but stays off: this phone runs stock dtbo 7 (getprop
#          ro.boot.dtbo_idx 7, ro.boot.revision 28), where BB is 3.4 V.
#          Checks /sys/class/regulator against stock.
#   step   STOP=N (1-11): modprobe exynos2200-camtest bind=1 stop_after=N
#          [HOLD_MS=, TRACE_MS=], check its lines, then rmmod (it powers
#          down in stock order at the end of the load unless KEEP=1).
#          Go up one step at a time the first time: 1 2 3 ... 11.
#            1 voltages checked (read only)      7 on_i2c (hsi2c_7 pads)
#            2 BUCK2 1.30 V on                   8 reset released (gpg0-1)
#            3 LDO16 VDDAF 2.80 V on             9 MCLK pad CIS_CLK0
#            4 LDO15 VDDA  2.80 V on            10 MCLK 19.2 MHz, 11.5 ms
#            5 LDO9  VDDIO 1.80 V on            11 chip ID reads
#            6 LDO5  VDDD  1.05 V on
#   id     = step STOP=11 (the C1 result)
#   otp    STOP=12 with otp_rev=1: the stock driver's OTP revision read
#          (writes 0x0a02=0x5f, 0x0a00=0x01, reads 0x0a1e; stock accepts
#          0x40). Optional.
#   unload rmmod exynos2200-camtest s2mpb02-regulator
#
# Diagnosis (after the first C1 run: every ID read got no ACK, -ENXIO):
#   step/id take BB=1 (switch the S2MPB02 buck-boost on at its stock 3.4 V
#          before BUCK2; stock has it always on from boot), MCLK_FIRST=1
#          (clock before reset), ID_DELAY_MS=, ID_ADDR=0x1a (another 7-bit
#          address), ID_RETRIES= (default 5, 10 ms apart, as stock)
#   diag   with the sensor held powered (an earlier `id ... KEEP=1`):
#          PMIC registers, CMU_TOP CIS_CLK0, gpg1/gpp3/gpg0 pads, USI03
#          mode, read-only. Then `scan`, then `unload`
#   scan   with the sensor held powered: every 7-bit address 0x08-0x77 on
#          hsi2c_7 with a 16-bit register read of 0x0000 (I2C_RDWR, works
#          next to the bound test device), prints the ones that ACK
#
# Expected (pass) lines:
#   setup: "modprobe.d written"; "not loaded: s2mpb02_regulator",
#          "not loaded: exynos2200_camtest" (else: reboot, run setup again)
#   pre:   "i2c-campmic is bus N"; "pmic 0x59 reg 0x00 = 0x.." (an ACK; a
#          NACK on every read = SCL/SDA swapped or no pull-up: STOP);
#          rail lines "buck2 ... stock 0x90", "ldo5 ... stock 0x24",
#          "ldo9 ... stock 0x30", "ldo15 ... stock 0x58",
#          "ldo16 ... stock 0x58", "bb ON ... 3300000 or 3400000 uV" (BB
#          off: report; LDO15/16 may need it as input) (a "differs" mark is
#          information: the driver writes the stock value in `pmic`; a
#          rail reading ON at a non-stock voltage is a STOP: report);
#          CMU_TOP +1080/+18e0/+2030/+3004 printed
#   pmic:  dmesg "s2mpb02-regulator ...: ID 0x.., BST_CTRL2 0x.." and six
#          "... at boot: ctrl[...]" lines; regulator lines
#          "S2MPB02_BUCK2 1300000", "VDDD_1.05V_VT 1050000",
#          "VDDIO_1.8V_VT 1800000", "VDDA_2.8V_VT 2800000",
#          "VDDAF_2.8V_VT 2800000", "S2MPB02_BB 3400000 disabled"
#   step:  "exynos2200-camtest <bus>-0010: step K: ..." for K = 1..N,
#          "stopped after step N", no "not at the stock voltage", no
#          "failed"; step >= 2: "<rail> on" lines and, at the end, the
#          matching "<rail> off" lines in the order VDDAF, VDDD, VDDA,
#          VDDIO, BUCK2 and "powered down"; step 10: "mclk on at 19200000
#          Hz" and "CMU_TOP mclk on: ... QCH 0x...2|6" (CLOCK_REQ set,
#          ENABLE clear)
#   id:    "read 0x0000 model_id ... = 0x0374" (expected from Sony's model
#          numbering; the stock driver logs this register as model_id
#          without checking it: any value that is not 0x0000/0xffff and
#          the same on two runs passes C1), "read 0x0002 revision_number =
#          0x..". A failed read (-ENXIO/-EREMOTEIO) = no ACK: report.
#
# Stop conditions:
#  - any rail not at its stock voltage (camtest refuses on its own too)
#  - pre: the PMIC does not answer, or a front-camera rail is ON at boot
#    at a non-stock voltage
#  - no new dmesg line for 10 s during a step (SoC hang: forced reset,
#    collect pstore with r0s-cycle.sh)
#  - step 10 rate other than 19200000, or a CMU error
#
# Danger notes: a wrong rail voltage can damage the sensor. The voltages
# are checked three times: the DT constraints (exynos2200-r0s-camera.dts),
# camtest's own stock table before step 1 and again right before each
# rail goes on, and here in `pre`/`pmic`.

set -u
STAGE=${STAGE:-pre}
STOP=${STOP:-11}
HOLD_MS=${HOLD_MS:-0}
BB=${BB:-0}
MCLK_FIRST=${MCLK_FIRST:-0}
ID_DELAY_MS=${ID_DELAY_MS:-0}
ID_ADDR=${ID_ADDR:-0}
ID_RETRIES=${ID_RETRIES:-5}
TRACE_MS=${TRACE_MS:-0}
KEEP=${KEEP:-0}
CONF=/etc/modprobe.d/omamobile-r0s-camera-test.conf

say() { printf '%s\n' "$*"; }
die() { printf 'STOP: %s\n' "$*"; exit 1; }
mark() { echo "camera-c1: $*" > /dev/kmsg; say "== $*"; }

since_mark() {	# dmesg lines since the last mark $1
	dmesg | awk -v m="camera-c1: $1" 'index($0, m) {p = 1; n = ""} p {n = n $0 "\n"} END {printf "%s", n}'
}

loaded() { grep -q "^$1 " /proc/modules; }

bus_of() {	# bus number of the I2C adapter whose DT node is named $1
	local d
	for d in /sys/bus/i2c/devices/i2c-*; do
		[ "$(basename "$(readlink -f "$d/of_node" 2>/dev/null)")" = "$1" ] &&
			{ basename "$d" | sed 's/i2c-//'; return; }
	done
}

# pmic_dump BUS: read S2MPB02 registers 0x00-0x32 one by one (8-bit
# register address, repeated-start read), print them, decode the rails
pmic_dump() {
	python3 - "$1" <<'EOF'
import ctypes, fcntl, os, sys
bus = int(sys.argv[1])
class msg(ctypes.Structure):
    _fields_ = [("addr", ctypes.c_uint16), ("flags", ctypes.c_uint16),
                ("len", ctypes.c_uint16), ("buf", ctypes.c_void_p)]
class rdwr(ctypes.Structure):
    _fields_ = [("msgs", ctypes.POINTER(msg)), ("nmsgs", ctypes.c_uint32)]
fd = os.open("/dev/i2c-%d" % bus, os.O_RDWR)
def rd(reg):
    w = (ctypes.c_uint8 * 1)(reg); r = (ctypes.c_uint8 * 1)()
    m = (msg * 2)(msg(0x59, 0, 1, ctypes.addressof(w)),
                  msg(0x59, 1, 1, ctypes.addressof(r)))
    fcntl.ioctl(fd, 0x0707, rdwr(m, 2))
    return r[0]
try:
    print("pmic 0x59 reg 0x00 = 0x%02x" % rd(0))
except OSError as e:
    print("pmic 0x59 reg 0x00: nack (%s)" % e.strerror); sys.exit(2)
regs = {r: rd(r) for r in range(0x33)}
for base in range(0, 0x33, 8):
    print("  %02x: %s" % (base, " ".join("%02x" % regs[r]
          for r in range(base, min(base + 8, 0x33)))))
# name, enable reg, enable mask, vsel reg, vsel mask, min uV, step uV,
# stock vsel (vendor s2mpb02-regulator.h/.c; stock uV from dtbo7.dts)
rails = [
    ("buck2", 0x0d, 0xc0, 0x0e, 0xff, 400000, 6250, 0x90),
    ("ldo5", 0x22, 0x80, 0x22, 0x7f, 600000, 12500, 0x24),
    ("ldo9", 0x26, 0x80, 0x26, 0x7f, 600000, 25000, 0x30),
    ("ldo15", 0x2c, 0x80, 0x2c, 0x7f, 600000, 25000, 0x58),
    ("ldo16", 0x2d, 0x80, 0x2d, 0x7f, 600000, 25000, 0x58),
]
bb_on = (regs[0x0f] & 0xc0) == 0xc0
print("bb     %s vsel 0x%02x = %7d uV (stock 0x38 = 3300000 on hw_rev <= 0x17, "
      "0x40 = 3400000 on >= 0x18 = this phone; on only with bb=1)" %
      ("ON " if bb_on else "off", regs[0x10], 2600000 + regs[0x10] * 12500))
bad = 0
for n, er, em, vr, vm, mn, st, stock in rails:
    sel = regs[vr] & vm
    on = (regs[er] & em) == em
    flag = "" if sel == stock else "  differs"
    print("%-6s %s vsel 0x%02x = %7d uV, stock 0x%02x = %7d uV%s" %
          (n, "ON " if on else "off", sel, mn + sel * st, stock, mn + stock * st, flag))
    if on and sel != stock:
        bad += 1
print("BST_CTRL2 0x1d = 0x%02x (vendor: 0x90 = rev 1)" % regs[0x1d])
sys.exit(1 if bad else 0)
EOF
}

mem_rd() {	# mem_rd BASE OFF...: 32-bit reads through /dev/mem
	python3 - "$@" <<'EOF'
import mmap, os, struct, sys
base = int(sys.argv[1], 16)
fd = os.open("/dev/mem", os.O_RDONLY | os.O_SYNC)
m = mmap.mmap(fd, 0x4000, mmap.MAP_SHARED, mmap.PROT_READ, offset=base)
print(" ".join("+%04x=%08x" % (int(o, 16), struct.unpack_from("<I", m, int(o, 16))[0])
               for o in sys.argv[2:]))
EOF
}

reg_check() {	# reg_check NAME UV: /sys/class/regulator entry with that name
	local d
	for d in /sys/class/regulator/regulator.*; do
		[ "$(cat "$d/name" 2>/dev/null)" = "$1" ] || continue
		say "$1 $(cat "$d/microvolts") $(cat "$d/state" 2>/dev/null)"
		[ "$(cat "$d/microvolts")" = "$2" ] || die "$1 at $(cat "$d/microvolts") uV, stock $2"
		return 0
	done
	die "no regulator named $1"
}

check_step_log() {	# check_step_log MARK N
	local log
	log=$(since_mark "$1")
	say "$log" | grep -E 'exynos2200-camtest|s2mpb02'
	say "$log" | grep -qE 'not at the stock voltage|failed|not enabling|error' &&
		die "camtest reported an error (above)"
	say "$log" | grep -q "stopped after step $2" || die "no 'stopped after step $2'"
}

case $STAGE in
setup)
	mark setup
	printf '%s\n' "# camera-c1.sh: keep the C1 modules from binding at boot" \
		"blacklist s2mpb02_regulator" "blacklist exynos2200_camtest" > "$CONF"
	say "modprobe.d written: $CONF"
	for m in s2mpb02_regulator exynos2200_camtest; do
		if loaded $m; then say "LOADED: $m (reboot, then run setup again)"; else say "not loaded: $m"; fi
	done
	;;
pre)
	mark pre
	[ -f "$CONF" ] || die "run STAGE=setup first"
	loaded s2mpb02_regulator && die "s2mpb02_regulator already loaded: reboot first"
	find /proc/device-tree/ -maxdepth 2 -name 'i2c-campmic' | grep -q . || die "no i2c-campmic: wrong DTB"
	modprobe i2c-gpio; modprobe i2c-dev; sleep 1
	B=$(bus_of i2c-campmic); [ -n "$B" ] || die "i2c-campmic has no adapter"
	say "i2c-campmic is bus $B"
	pmic_dump "$B"; rc=$?
	[ $rc = 2 ] && die "the PMIC does not answer: check SCL/SDA order (gpc2-0/1) and pull-ups"
	[ $rc = 1 ] && die "a front-camera rail is ON at a non-stock voltage: report"
	say "CMU_TOP CIS_CLK0: $(mem_rd 1a320000 1080 18e0 2030 3004)"
	B7=$(bus_of i2c@11d70000); say "hsi2c_7 is bus ${B7:-missing}"
	;;
pmic)
	mark pmic
	modprobe s2mpb02-regulator || die "modprobe failed"
	sleep 2
	since_mark pmic | grep s2mpb02
	reg_check S2MPB02_BUCK2 1300000
	reg_check VDDD_1.05V_VT 1050000
	reg_check VDDIO_1.8V_VT 1800000
	reg_check VDDA_2.8V_VT 2800000
	reg_check VDDAF_2.8V_VT 2800000
	reg_check S2MPB02_BB 3400000
	;;
step|id|otp)
	[ "$STAGE" = id ] && STOP=11
	extra=""
	[ "$STAGE" = otp ] && { STOP=12; extra="otp_rev=1"; }
	loaded s2mpb02_regulator || die "run STAGE=pmic first"
	loaded exynos2200_camtest && rmmod exynos2200_camtest
	mark "step $STOP"
	# shellcheck disable=SC2086 # $extra is empty or one word
	modprobe exynos2200-camtest bind=1 stop_after="$STOP" hold_ms="$HOLD_MS" \
		trace_delay_ms="$TRACE_MS" keep="$KEEP" bb="$BB" mclk_first="$MCLK_FIRST" \
		id_delay_ms="$ID_DELAY_MS" id_addr="$ID_ADDR" id_retries="$ID_RETRIES" \
		$extra || die "modprobe failed"
	sleep 1
	check_step_log "step $STOP" "$STOP"
	[ "$KEEP" = 1 ] || rmmod exynos2200_camtest
	;;
diag)
	mark diag
	loaded exynos2200_camtest || die "hold the sensor powered first: STAGE=id KEEP=1"
	B=$(bus_of i2c-campmic); [ -n "$B" ] || die "i2c-campmic has no adapter"
	pmic_dump "$B"
	say "CMU_TOP CIS_CLK0: $(mem_rd 1a320000 1080 18e0 2030 3004)"
	say "gpg1 (MCLK0 = pin 0, fn 2): $(mem_rd 10430000 100 104 108 10c)"
	say "gpp3 (hsi2c_7 = pins 2/3, fn 3): $(mem_rd 11c30000 60 64 68 6c)"
	say "gpg0 (reset = pin 1, DAT bit 1 = 1 running): $(mem_rd 11c30000 1c0 1c4 1c8 1cc)"
	say "SYSREG_PERIC2 USI03_I2C mode: $(mem_rd 11c20000 201c)"
	dmesg | grep -iE '11d70000|i2c-2:|exynos5-hsi2c|hsi2c' | tail -10
	;;
scan)
	mark scan
	loaded exynos2200_camtest || die "hold the sensor powered first: STAGE=id KEEP=1"
	B7=$(bus_of i2c@11d70000); [ -n "$B7" ] || die "hsi2c_7 has no adapter"
	say "hsi2c_7 is bus $B7"
	python3 - "$B7" <<'PYEOF'
import ctypes, fcntl, os, sys
bus = int(sys.argv[1])
class msg(ctypes.Structure):
    _fields_ = [("addr", ctypes.c_uint16), ("flags", ctypes.c_uint16),
                ("len", ctypes.c_uint16), ("buf", ctypes.c_void_p)]
class rdwr(ctypes.Structure):
    _fields_ = [("msgs", ctypes.POINTER(msg)), ("nmsgs", ctypes.c_uint32)]
fd = os.open("/dev/i2c-%d" % bus, os.O_RDWR)
found = 0
for a in range(0x08, 0x78):
    w = (ctypes.c_uint8 * 2)(0, 0); r = (ctypes.c_uint8 * 2)()
    m = (msg * 2)(msg(a, 0, 2, ctypes.addressof(w)), msg(a, 1, 2, ctypes.addressof(r)))
    try:
        fcntl.ioctl(fd, 0x0707, rdwr(m, 2))
        print("ACK 0x%02x: reg 0x0000 = 0x%02x%02x" % (a, r[0], r[1])); found += 1
    except OSError:
        pass
print("%d address(es) answered" % found)
PYEOF
	;;
unload)
	mark unload
	loaded exynos2200_camtest && rmmod exynos2200_camtest
	loaded s2mpb02_regulator && rmmod s2mpb02_regulator
	say "unloaded"
	;;
*)
	die "unknown STAGE=$STAGE"
	;;
esac
