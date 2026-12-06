#!/bin/bash
# SPDX-License-Identifier: MIT
#
# amp-a1.sh: gate A1 (device/r0s/audio/PLAN.md, WS-K): probe both CS35L41
# amplifiers on hsi2c_21 without a sound card and read back their ID, the
# boost configuration (SPEC.md ADR-2, HW.md 7.3-7.4) and the interrupt
# state. No sound, no ALSA card, the amplifier never gets GLOBAL_EN, so the
# boost converter never switches.
#
# Runs on the phone as root, one stage per call, with `dmesg -w` streamed
# to the laptop first:
#
#   tools/phone-ssh 'STAGE=pre bash -s' < device/r0s/audio/tests/amp-a1.sh
#   tools/phone-ssh 'STAGE=probe bash -s' < ...    # loads the driver, boost_en=0
#   tools/phone-ssh 'STAGE=regs bash -s' < ...     # single-register reads over i2c-dev
#   tools/phone-ssh 'STAGE=irq bash -s' < ...      # interrupt count over 5 s
#   tools/phone-ssh 'STAGE=unload bash -s' < ...   # rollback: unbind, reset asserted
#
# Optional second pass, only after the first passed in full:
#   STAGE=unload, then BOOST_EN=1 STAGE=probe, STAGE=regs: PWR_CTRL2 BST_EN
#   reads 2 (armed; still no GLOBAL_EN, so nothing switches).
#
# Needs: the exynos2200-r0s-audio DTB (usi10_i2c, hsi2c_21, cs35l41_r/l
# enabled), WS-P's LDO3M regulator (vdd_ldo3), snd-soc-cs35l41{,-i2c}
# blacklisted so nothing loads them at boot, CONFIG_I2C_CHARDEV, python3.
#
# Stop condition (any of): a probe error in dmesg ("OTP_BOOT_DONE", "Device
# ID", "OTP Boot error", "OTP Unpack failed", "Invalid boost", "errata
# patch"), any fault line ("Amp short error", "LBST error", "VBST Over
# Voltage", "DCM VBST Under Voltage", "Over temperature"), a boost register
# that differs from the table below, or more than 10 cs35l41 interrupts in
# 5 s (a storm on the shared level-low line). Then STAGE=unload and report.
#
# Risk: low. Reads only, apart from the driver's own probe writes (errata,
# OTP trims, boost loop at 2500 mA, masks); VP is the battery rail and is
# always present, VA is the always-on LDO3M.
#
# Read errors on a register mean nothing on their own: never read the
# regmap debugfs "registers" file of these amplifiers (it walks into the
# DSP memories, AGENTS.md).

set -u
STAGE=${STAGE:-pre}
BOOST_EN=${BOOST_EN:-0}
BUS_NODE=i2c@10970000
AMPS="40 41"

say() { printf '%s\n' "$*"; }
die() { printf 'STOP: %s\n' "$*"; exit 1; }

find_bus() {
	local a n
	for a in /sys/bus/i2c/devices/i2c-*; do
		n=$(readlink -f "$a/of_node" 2>/dev/null) || continue
		case $n in */$BUS_NODE) echo "${a##*/i2c-}"; return 0 ;; esac
	done
	return 1
}

dt_status() {
	local f
	f=$(find /proc/device-tree/ -path "*/$BUS_NODE/amplifier@$1/status" 2>/dev/null | head -n 1)
	[ -n "$f" ] && tr -d '\0' < "$f" || echo missing
}

check_dmesg() {
	local bad
	bad=$(dmesg | grep -E 'cs35l41' | grep -E 'OTP_BOOT_DONE|Device ID|OTP Boot error|OTP Unpack|OTP Map|Invalid boost|errata patch|Amp short error|LBST error|VBST Over Voltage|DCM VBST Under|Over temperature|Failed to request IRQ|Set pdata failed')
	if [ -n "$bad" ]; then
		say "$bad"
		return 1
	fi
	return 0
}

case $STAGE in
pre)
	say "== A1 pre: read-only checks"
	for a in $AMPS; do say "amplifier@$a status: $(dt_status "$a")"; done
	lsmod | grep -E '^snd_soc_cs35l41' && die "cs35l41 modules already loaded"
	grep -rqsE 'blacklist +snd[-_]soc[-_]cs35l41' /etc/modprobe.d /usr/lib/modprobe.d ||
		say "WARN: snd-soc-cs35l41 is not blacklisted"
	r=$(grep -lx vdd_ldo3 /sys/class/regulator/regulator.*/name 2>/dev/null | head -n 1)
	[ -n "$r" ] || die "no vdd_ldo3 regulator (WS-P LDO3M missing): the amplifiers would defer"
	d=${r%/name}
	say "vdd_ldo3: state=$(cat "$d/state" 2>/dev/null) microvolts=$(cat "$d/microvolts" 2>/dev/null)"
	b=$(find_bus) || die "no I2C adapter for $BUS_NODE (exynos_usi bound? hsi2c_21 enabled?)"
	say "hsi2c_21 is i2c-$b"
	say "Expect: both amplifier@40/41 okay, vdd_ldo3 enabled at 1800000"
	;;
probe)
	say "== A1 probe: boost_en=$BOOST_EN"
	b=$(find_bus) || die "no I2C adapter for $BUS_NODE"
	modprobe snd-soc-cs35l41 boost_en="$BOOST_EN" || die "modprobe snd-soc-cs35l41"
	modprobe snd-soc-cs35l41-i2c || die "modprobe snd-soc-cs35l41-i2c"
	sleep 2
	dmesg | grep -E "cs35l41 $b-00(40|41)" | tail -n 20
	check_dmesg || die "probe or fault lines above"
	for a in $AMPS; do
		[ -e "/sys/bus/i2c/drivers/cs35l41/$b-00$a" ] || die "$b-00$a not bound"
	done
	say "Expect per amp: 'Cirrus Logic CS35L41 (35a40), Revision: A0',"
	say "  'Subsystem ID: r0s', and with boost_en=0 'boost converter off: output stage from VP'"
	;;
regs)
	b=$(find_bus) || die "no I2C adapter for $BUS_NODE"
	modprobe i2c-dev 2>/dev/null
	[ -e "/dev/i2c-$b" ] || die "/dev/i2c-$b missing (CONFIG_I2C_CHARDEV)"
	say "== A1 regs: i2c-$b, boost_en=$BOOST_EN"
	BUS=$b BOOST_EN=$BOOST_EN AMPS="$AMPS" python3 -I - <<'PY' || exit 1
import fcntl, os, struct, ctypes

I2C_RDWR, I2C_M_RD = 0x0707, 0x0001
bus = int(os.environ["BUS"])
bst_en = 2 if os.environ["BOOST_EN"] not in ("0", "n", "N") else 0

# addr: (name, mask, expected or None for report only), mainline
# include/sound/cs35l41.h; boost values from HW.md 7.4.
REGS = [
    (0x00000, "DEVID", 0xFFFFFFFF, 0x35A40),
    (0x00004, "REVID", 0xFF, 0xA0),          # stock dmesg: Revision A0
    (0x00010, "OTPID", 0xF, None),
    (0x02014, "PWR_CTRL1 GLOBAL_EN", 0x1, 0),
    (0x02018, "PWR_CTRL2 BST_EN", 0x30, bst_en << 4),
    (0x0242C, "GPIO_PAD_CONTROL GPIO2", 0x07000000, 2 << 24),
    (0x03800, "BSTCVRT_VCTRL1", 0xFF, 0x00),
    (0x03804, "BSTCVRT_VCTRL2", 0x1, 0x1),
    (0x03808, "BSTCVRT_PEAK_CUR", 0x7F, 0x22),       # 2500 mA
    (0x03810, "BSTCVRT_COEFF", 0xFFFF, 0x2424),      # 1000 nH, 0-19 uF
    (0x03814, "BSTCVRT_SLOPE_LBST", 0xFF03, 0x7500), # 1000 nH
    (0x04820, "SP_FRAME_RX_SLOT", 0x3F3F, None),
    (0x04C00, "DAC_PCM1_SRC", 0xFF, 0x08),           # ASPRX1: no DSP
    (0x06C04, "AMP_GAIN_CTRL", 0xFFFFFFFF, None),
    (0x10010, "IRQ1_STATUS1 faults", 0x800281C0, 0),
    (0x10014, "IRQ1_STATUS2", 0xFFFFFFFF, None),
    (0x10018, "IRQ1_STATUS3", 0xFFFFFFFF, None),
    (0x1001C, "IRQ1_STATUS4", 0xFFFFFFFF, None),
    (0x10110, "IRQ1_MASK1", 0xFFFFFFFF, 0x7FFCFE3F),
]
BOOST = {0x03808, 0x03810, 0x03814}

class Msg(ctypes.Structure):
    _fields_ = [("addr", ctypes.c_uint16), ("flags", ctypes.c_uint16),
                ("len", ctypes.c_uint16), ("buf", ctypes.c_void_p)]

class RdWr(ctypes.Structure):
    _fields_ = [("msgs", ctypes.POINTER(Msg)), ("nmsgs", ctypes.c_uint32)]

fd = os.open("/dev/i2c-%d" % bus, os.O_RDWR)

def rd(dev, reg):
    out = ctypes.create_string_buffer(struct.pack(">I", reg), 4)
    inp = ctypes.create_string_buffer(4)
    msgs = (Msg * 2)(Msg(dev, 0, 4, ctypes.addressof(out)),
                      Msg(dev, I2C_M_RD, 4, ctypes.addressof(inp)))
    fcntl.ioctl(fd, I2C_RDWR, RdWr(ctypes.cast(msgs, ctypes.POINTER(Msg)), 2))
    return struct.unpack(">I", inp.raw)[0]

stop = False
for a in os.environ["AMPS"].split():
    dev = int(a, 16)
    print("-- amplifier 0x%02x (%s)" % (dev, "right/bottom" if dev == 0x40 else "left/earpiece"))
    for reg, name, mask, exp in REGS:
        try:
            v = rd(dev, reg)
        except OSError as e:
            print("  %05x %-24s read error %s" % (reg, name, e))
            stop = stop or reg in BOOST or reg == 0
            continue
        if exp is None:
            res = "info"
        elif v & mask == exp:
            res = "PASS"
        else:
            res = "FAIL (expect 0x%x under mask 0x%x)" % (exp, mask)
            if reg in BOOST or reg in (0x00000, 0x02014, 0x10010):
                stop = True
        print("  %05x %-24s 0x%08x %s" % (reg, name, v, res))
os.close(fd)
if stop:
    print("STOP: ID, GLOBAL_EN, fault or boost register mismatch: run STAGE=unload")
    raise SystemExit(1)
print("A1 regs: PASS (REVID/GPIO/IRQ FAIL lines above, if any, are findings, not a stop)")
PY
	;;
irq)
	say "== A1 irq: cs35l41 interrupts over 5 s (shared, level low on gpa1-4)"
	c0=$(awk '/cs35l41/ {s=0; for (i=2; i<=NF && $i ~ /^[0-9]+$/; i++) s+=$i; print s; exit}' /proc/interrupts)
	[ -n "$c0" ] || die "no cs35l41 line in /proc/interrupts"
	grep cs35l41 /proc/interrupts
	sleep 5
	c1=$(awk '/cs35l41/ {s=0; for (i=2; i<=NF && $i ~ /^[0-9]+$/; i++) s+=$i; print s; exit}' /proc/interrupts)
	say "count: $c0 -> $c1"
	[ $((c1 - c0)) -le 10 ] || die "interrupt storm ($((c1 - c0)) in 5 s)"
	check_dmesg || die "fault lines above"
	say "Expect: count stays put (0-2 from OTP_BOOT_DONE at probe)"
	;;
unload)
	say "== A1 unload"
	rmmod snd_soc_cs35l41_i2c 2>/dev/null
	rmmod snd_soc_cs35l41 2>/dev/null
	lsmod | grep -E '^snd_soc_cs35l41' && say "WARN: still loaded"
	dmesg | grep cs35l41 | tail -n 5
	say "Expect: modules gone; the driver's remove asserted both resets and released VA"
	;;
*)
	die "unknown STAGE=$STAGE (pre, probe, regs, irq, unload)"
	;;
esac
