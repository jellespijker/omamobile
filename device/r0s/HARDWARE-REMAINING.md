# r0s: the hardware that does not work yet (desk research, 2026-12-04)

Scope: Bluetooth, the motion and environment sensors, GNSS, the cameras,
USB host mode and USB-C headphones. Everything here comes from stock
material and source code. I did not run anything on the phone.

This file builds on the earlier scoping notes in
`~/android/reference/r0s-scope/sec-{wifi-bt,sensors,gnss,cameras}.md`
(cited as `scope/sec-*.md`). Those notes have the full register-level
citations. This file adds what is new since then:

- The hypervisor's firmware-verify calls work. HVC 0xC6000110/0xC6000111
  return 0 for G3D and ABOX with the phone's own stock firmware.
- The contents of the mounted stock vendor partition.
- A disassembly of the stock BT HAL.
- Strings from the sensor-hub firmware and from the GNSS daemon. They were
  read as data only.

Abbreviations:

- `B0` = `~/android/factory/r0s/ap/dts/base0.dts`
- `O7` = `~/android/factory/r0s/ap/dts/dtbo7.dts`
- `V` = `/mnt/r0s-vendor`
- `T` = `~/omamobile-kernel/wt/audio-integration`
- `S` = this session's scratchpad, `/tmp/claude-1000/-home-jelle-dev-jellespijker-phone/4a9501d1-6803-4364-92e3-d83423792cff/scratchpad`.
  It is session-temporary and holds the BT HAL disassembly `S/bthal/impl.dis`
  and the vendor sources `S/usbv`, `S/vendor-src`.

## Ranked recommendation

| # | Item | Verdict | Effort (team) | Cheapest proof |
|---|---|---|---|---|
| 1 | USB host mode + USB-C headphones (USB Audio Class only) | Doable now. The driver is written; nothing has been tested. | 1-3 days | `role_switch=1 vbus=1`, OTG adapter, `lsusb` shows a USB stick |
| 2 | Bluetooth | Blocked on one unknown (the patch is rejected), not on missing code | 1-3 days of experiments. Research if they all fail. | `hci0` reaches `UP RUNNING`, then `bluetoothctl scan on` |
| 3a | Sensors, path A: talk to the chips directly from the AP | Unproven hypothesis; cheap to test | 2-4 days to test, then about 1 week | An I2C/SPI scan of a free CMGP bus finds LSM6DSO (WHO_AM_I 0x6C) |
| 3b | Sensors, path B: the sensor hub (CHUB) | Real project. Less risky now that HVC verify works | 3-6 weeks | The hub boots our copy of `shub_pamir_rainbow.bin` and answers on the mailbox |
| 4 | Front camera, raw Bayer (IMX374) | Doable with a lot of driver work | 4-6 weeks for the first frame; about 1 week per extra sensor | IMX374 chip ID over hsi2c_7 @0x10 once the S2MPB02 rails are up |
| 5 | GNSS | Needs the closed `gpsd` blob. Kernel side: weeks | 3-5 weeks, high risk | Kepler core boots after `gpsd`'s code-load ioctl; later an NMEA line |
| - | Rear cameras through the ISP (Pablo); analog USB-C headphones | Not realistic / not supported by the hardware | - | - |

Suggested order: USB host first (it also unlocks USB GPS dongles, DACs and
keyboards as fallbacks). Then the Bluetooth experiments. Then the
sensor path-A probe, which costs about a day and decides between 3a and 3b.
Start the front camera as a long-running parallel stream. GNSS goes last.
A USB/BT NMEA receiver or GeoClue Wi-Fi location covers most of its value
cheaply.

---

## 1. USB host mode and USB-C headphones

**Hardware.**

- DWC3 controller at 0x10b00000, IRQ SPI 0x1e5. Stock `dr_mode =
  "peripheral"` with OTG handled by Samsung's notifier (B0:7519-7558).
- Combo USB PHY at 0x10aa0000 (B0:7561-7595).
- TI TUSB2E11 eUSB2 repeater at I2C 0x3e (O7:3007).
- MAX77705 PD/CC controller at 0x66 (O7:3167-3187).

**Tree state.**

- `T/drivers/usb/typec/max77705-usbc.c` (commit 4717e5d88) is a minimal
  CC-status, role-switch and OTG-VBUS driver. Its `role_switch` and `vbus`
  module parameters are off by default (lines 145-156). DT:
  `T/arch/arm64/boot/dts/exynos/exynos2200-r0s.dts:700-721`.
- dwc3 is already `dr_mode = "otg"` with `usb-role-switch` and high-speed
  only (r0s.dts:525-530).
- The tree has a TUSB2E11 repeater driver (b9ef387a7, used on zumapro). If
  host mode misbehaves on the eUSB2 link, wire it up. Gadget mode works
  without it, so the bootloader's repeater setup is good enough for HS.

**Headphones.** Analog headphones (Audio Adapter Accessory Mode) are not
supported by this hardware. Stock enables Ra/Ra detection
(`max77705,support-audio`, O7:3176 → `max77705_usbc_enable_audio`,
`S/usbv/drivers/usb/typec/maxim/max77705_usbc.c:266-280`). On detection it
only marks the accessory `PDIC_DOCK_UNSUPPORTED_AUDIO`
(`S/usbv/drivers/usb/typec/maxim/max77705_cc.c:733-739`). There is no
SBU/analog switch (no fsa4480-type part) anywhere in O7. So only USB Audio
Class devices work: USB-C dongles with a DAC, and Samsung's own USB-C buds,
which have a DAC. Mainline `snd-usb-audio` covers them once host mode works.
The stock `exynos-usb-audio-offloading` (ABOX offload, B0:7515) is not
needed.

**Firmware / secure world:** none.

**Effort:** 1-3 days, mostly testing. Steps:

1. Load `max77705-usbc role_switch=1 vbus=1`.
2. Plug in an OTG adapter or a powered hub.
3. Check that VBUS comes from the charger's OTG boost, that dwc3 switches to
   host, and that a USB stick enumerates.
4. Then try a USB-C DAC and run `aplay -l`.

Risks: the VBUS boost current limit, and switching back to gadget mode
without losing the NCM link. Keep a way back over Wi-Fi SSH.

## 2. Bluetooth (QCA6490 = WCN6855, UART)

**Hardware and state.**

- BT runs over `serial@10840000` with `qcom,wcn6855-bt` and the power
  sequencer, at `max-speed = <115200>` (`T/.../exynos2200-r0s.dts:1403-1446`).
- The overlay `exynos2200-r0s-bt.dts` enables it.
- The chip answers version queries: product 0x13, SoC 0x400c0210, ROM 0x201.
  Mainline therefore asks for `qca/hpbtfw21.tlv`
  (`T/drivers/bluetooth/btqca.c:800-827`; `get_soc_ver`, btqca.h:51).
- Every TLV segment, even a 32-byte header-only one, comes back as VSE
  `00 1e 03`. The stock HAL calls this SIGNATURE_ERROR (memory notes,
  2026-12-04 10:50).

**Stock firmware set on `V/firmware/`:**

- Patches: `hpbtfw20.tlv`, `hpbtfw21.tlv`, `htbtfw20.tlv`.
- NVM: `hpnv20.bin`, `hpnv21.bab`, `hpnv21g.bab`, `htnv20.bin`.
- XML overrides: `bt_nvm_loading{,_2nd}.xml`. `Chipset value="WCN6856_2.1"`,
  `Target value="R0"`.

There is no XMEM patch (`hpbtxm.tlv`). The stock HAL would use one only
through its XMEM/"secure bridge" path (`EnableSecureBridge`, EDL subcommand
0x29, is called only from `IsXmemDownload`: `S/bthal/impl.dis:22761`). So
that path does not apply here.

**TLV headers compared** (`od`, offsets 0x08-0x17):

| File | Header (0x08-0x17) | Patch version |
|---|---|---|
| Stock `hpbtfw21.tlv` | `01 00 03 00 13 00 01 02 7c 68` | 0x687c |
| linux-firmware `hpbtfw21.tlv` | same | 0x3a98 |

The fields are format 1, signature 0, `download_mode 3`, product 0x0013 and
ROM build 0x0201. Both files carry the same entry point (0x25b50). The
header matches the chip, so a wrong file name or a wrong ROM is ruled out.

**Stock HAL sequence vs mainline.** Disassembly of
`V/lib64/hw/android.hardware.bluetooth@1.0-impl-qti.so`, as `S/bthal/impl.dis`.

- `SocInit`: PatchVerReq, then path selection, then (for two specific chip
  IDs only) GetAppVer, then SetBaudRate, DownloadTlvFile, GetBuildInfo, and
  so on (impl.dis:18959-19271).
- `TlvDnldSegment` builds the same frame as mainline:
  `01 | 00 fc | len+2 | 1e | len | data`, 243-byte segments
  (impl.dis:21903-22018).
- `DownloadTlvFile` sends `PatchConfigReq` = EDL command 0x28 (9-byte frame,
  impl.dis:20203-20309) before the patch, but only when its SoC-type field
  is 6 (impl.dis:23460-23487). Mainline sends 0x28 only for WCN6750.

So the host side of mainline matches stock. The rejection must come from the
chip's state or from something that happens before the download.

**Experiments, cheapest first.** Each is one boot.

1. **True cold start.** Turn every PMU rail of the sequencer, BT_EN and
   WLAN_EN off for at least 1 s. Then make the first segment the first thing
   sent after the version query. Record whether the very first response is
   also `03`. If only later ones are, the chip latched a failure.
2. **Send EDL 0x28 (patch config) before the download for WCN6855.** This
   is a one-line change in `qca_uart_setup`.
3. **Do the download without Wi-Fi.** Keep ath11k unloaded and WLAN_EN low
   (and the reverse, with amss booted). The QCA6490 shares its PMU and
   possibly its patch RAM. Stock powers WLAN first.
4. **Read the HAL's error table.** Find the SIGNATURE_ERROR string user
   (strings line 2344) and check whether `03` sits in the field that the
   HAL treats as the TLV status. The other choice is a "mode" byte, which
   points at the chip being in the wrong mode (EDL / `BT_MODE_ERRO`).

If all four fail, Bluetooth needs a stock-Android trace. Stock Android no
longer boots, so getting one means a flash, which needs the user's yes.
Cheapest milestone: the patch download completes and `hci0` comes up.

## 3. Motion and environment sensors

**Hardware.**

- The sensors are behind the in-SoC sensor hub "CHUB": `samsung,exynos-nanohub`
  with a mailbox at 0x14cc0000, 1.5 MiB SRAM at 0x02800000, IRQs SPI
  0x2a/0x130, BAAW at 0x15530000/0x15540000, and PMU `CHUB_OUT` 0x15861b20
  (B0:16645-16663).
- Firmware: `sensorhub/shub_pamir_rainbow.bin`, 929 560 bytes, in
  `V/firmware/sensorhub/` (O7:4220).
- Vendor driver: `drivers/staging/nanohub` with Samsung's SSP layer over
  "CIPC" (scope/sec-sensors.md §1.1-1.4).
- Android side: `V/lib64/sensors.sensorhub.so` behind the multihal
  (`V/etc/init/android.hardware.sensors@2.0-service-multihal.rc`).

**The chips.** Their names come from strings in the firmware image (read as
data):

| Chip | Function | Firmware string | Mainline driver |
|---|---|---|---|
| ST LSM6DSO | accel + gyro | `Accel_LSM6DSO_Register_RW`, `Gyroscope_LSM6DSO_…` | `st_lsm6dsx` (I2C/SPI/I3C) |
| AKM AK09918C | magnetometer | `AK09918C`, `GeoMagnetic_AK09916_…` | `ak8975` (supports AK09918) |
| ST LPS22HH | barometer | `LPS22HH`, `Barometer_LPS22Hx.c` | `st_pressure` |
| Sensortek STK33915 / STK3A9x | front light + proximity | `light_stk33915_reg_rw`, `stk3a9x_check_device_id` | none (`stk3310` is a different family) |

So every motion and environment chip except the light/proximity sensor
already has a mainline driver. The firmware also contains I2C, I3C and SPI
master code, `cmgp.c` and an `Invalid USI channel` check. This suggests the
hub drives the sensors through **CMGP USI blocks**. The CHUB's BAAW window
`0x14e00…0x15200` (B0:16653) covers CMGP, which starts at 0x14E2_2000
(USI) and 0x14F0_0000 (I2C).

### Path A: talk to the sensors directly from the AP

CMGP USIs and pins are also visible to the AP. The AP already uses
hsi2c_24, 27, 28, 30, 31, 32, 36 and 38 there (O7 targets). CMGP USI5
(`hsi2c_34`@14FA0000 on gpm10, `hsi2c_35`@14FB0000 on gpm11,
`spi_17`@14FA0000) is disabled in stock and claimed by no AP overlay
(B0:4152-4196, 4640-4654). Banks gpm0-5, 8 and 11-24 carry no AP function
in O7. These are the likely hub-owned buses.

Our kernel never starts the hub, so the AP may simply drive those buses with
mainline drivers.

- **Test**, read-mostly:
  1. Enable `usi_05_cmgp` in I2C mode and run `i2cdetect` on hsi2c_34/35.
     Look for 0x6a/0x6b (LSM6DSO), 0x0c (AK09918), 0x5c/0x5d (LPS22HH) and
     0x47/0x48 (STK).
  2. If nothing answers, try SPI mode and read register 0x0F, expecting
     0x6C.
  3. Then try the other free CMGP USIs.
- **Unknowns:**
  - Sensor supplies. No sensor rail appears in the AP tree, so they may be
    always-on, or switched by the hub (scope/sec-sensors.md §3).
  - Whether some sensors sit on I3C. The firmware has I3C code, and the tree
    has no Exynos I3C driver.
- **Effort:** 2-4 days to answer yes or no. If yes, about 1 week for DT and
  driver glue for accel, gyro, mag and baro, giving auto-rotate through
  iio-sensor-proxy. Light and proximity would need a new small IIO driver
  for the STK3A9x, about 1 week.

### Path B: port the hub

This needs the following, all described in GPL source (scope/sec-sensors.md
§1.4, §5.3):

- TZPC SMC.
- BAAW programming.
- PMU release sequences.
- Copying the firmware into SRAM.
- **HVC verify "CHUB" + stage-2**: the same calls that already work for ABOX
  and G3D. This was the largest unknown in the earlier report and is now
  de-risked.
- The CIPC transport, roughly 2-3 k lines.
- SSP to IIO.

It also brings the hub's virtual sensors (step counter, rotation vector,
pocket detection) and works with the proximity sensor's calibration.

- **Effort:** 3-6 weeks.
- **Cheapest proof:** the firmware boots and answers SSP `who-am-I` (0x0F)
  or firmware revision (0xF0) through the mailbox.
- **Caveat:** paths A and B are exclusive. Once the hub runs, it owns the
  buses.

Separately, the rear TSL2510 light sensor and the hall sensors already work.
The grip sensor ISG6320 is not worth doing.

## 4. GNSS

**Hardware.**

- The receiver is in the SoC: Samsung S.LSI's "Kepler" core. Interface:
  `samsung,exynos-gnss`, mailbox 0x14c70000, 6 MiB reserved memory at
  0x8_a160_0000, IPC queues in shared memory (scope/sec-gnss.md §1).
- The RF chip is a separate S5520 (`gnss_rfic_chip_id=55200001`,
  `V/etc/gnss/gps.cfg`).
- It is not in the Shannon modem and not on a UART.

**Firmware.** No file in `V/firmware`. The Kepler image is embedded in the
daemon `V/bin/hw/gpsd`, 4.4 MB (strings `create_embedded_patch`,
`get_kepler_patch`, `BCMD to codeload Kepler`, `failure reading Kepler
firmware`). The daemon loads it through `/dev/gnss_ipc` ioctls. The kernel
then runs HVC verify "GNSS" + stage-2, the same mechanism that already works
for ABOX and G3D (scope/sec-gnss.md §1.3).

**Userspace.** `gpsd` is closed. The whole receiver logic runs on the host:
its strings show SiRF heritage (OSP messages, SGEE ephemeris) and it emits
NMEA itself (`SllGnssNmeaEncode`, `gnss_nmea_%4d…txt`, `NmeaBitmask` in
gps.cfg). It links only bionic core libraries: libc, libc++, libm, libdl,
liblog, libssl, libcrypto, libz and libandroid_net, with no HIDL. The HAL
service and the daemon are separate (`V/etc/init/init.gps.rc`, `gps.sh`).

The tree has a sibling kernel driver, `drivers/soc/google/gnssif_spi`
(Pixel 9a Kepler over SPI); see scope/sec-gnss.md §2.

**Route:**

1. Port the shared-memory link, mailbox and PMU/TZPC/BAAW control into a
   `gnssif` variant, which gives `/dev/gnss_ipc`. About 1-2 weeks.
2. Run the stock `gpsd` in a minimal bionic chroot. The linker and libraries
   come from the stock `system.img` in `~/android/factory/r0s/ap/super/`.
   Feed its NMEA output to Linux gpsd or GeoClue. About 1-2 weeks, with
   uncertain blockers: properties, `/data/vendor/gps` paths, and a HAL
   client socket it may wait for.

- **Cheapest proof:** with our kernel driver in place, `gpsd`'s code-load
  BCMD succeeds and the core raises its mailbox interrupt. NMEA follows.
- This route depends on a closed binary. Alternative: a USB GNSS dongle once
  host mode works, about a day.

## 5. Cameras

The sensors, buses, lanes and rails are fully mapped in scope/sec-cameras.md
§1.

| Camera | Sensor | Link |
|---|---|---|
| Rear wide | S5KGN3 | C-PHY 3 trios, scrambled |
| Ultrawide | S5K2LA | C-PHY |
| Tele | S5K3K1 | D-PHY 4 lanes |
| Front | Sony IMX374 | D-PHY 4 lanes, 1721 Mbps, hsi2c_7 @0x10 |

- Nearly all rails come from the S2MPB02 camera PMIC on `i3c_2` @0x59
  (O7:7584-7594).
- The receiver (CSIS v8.0 + DC-PHY) has the same register layout as the
  tree's `gs201-csis` and `phy-gs201-mipi-dcphy-rx` drivers.

**Firmware.**

- The raw path needs none: the sensor register tables and PHY values are in
  GPL source and the stock DT.
- The ISP needs closed blobs: `V/firmware/is_lib.bin`, `is_rta.bin`,
  `is_mcu_fw.bin` (the OIS/ISP MCU), and `setfile_{gn3,2la,3k1,imx374}.bin`.
  It also needs `camera.s5e9925.so` / `libexynoscamera3.so`. The Pablo path
  is not realistic.

**What has changed since that report:**

- `exynos-pm-domains` now has pmucal-sequence domains for exynos2200 (HSI1,
  G3D, AUD, VTS; `T/drivers/pmdomain/samsung/exynos-pm-domains.c:724-747,
  1921-1933`). Adding `pd_csis` / `pd_allcsis` follows the same pattern.
- `clk-exynos2200.c` now has 97 `GATE(` entries; the earlier report found
  none.
- Calling the S2MPU HVC is a solved pattern, from the HSI1 work.

**Gaps that remain:**

- An S2MPB02 regulator driver: try `i2c-gpio` on gpc2-0/1 first.
- The IMX374 sensor driver, ported from the vendor's `is-cis-imx374.c` and
  its setA-19p2 tables.
- An s5e9925 variant of csis and the PHY: WDMA context offsets, per-context
  mux words at sysreg 0x520+, 10 link channels, per-slave PMU isolation.
- The MCLK gate.

**Effort and milestones:**

- About 1 week to the chip-ID read, which is the cheapest proof.
- 3-5 weeks more to the first raw frame through link 0 and WDMA. The
  S2MPU/IOMMU behaviour for CSIS DMA is the open risk.
- About 1 week per further D-PHY sensor. GN3 (C-PHY at about 3 Gsps,
  descrambling) is the hardest.
- Output: RAW10 on V4L2, handed to libcamera's simple pipeline with software
  debayer. Without OIS power, rear stills will be soft.

## Notes

- I read the vendor binaries only as data: `strings`, `od` and an existing
  objdump listing. I executed nothing from `/mnt/r0s-vendor`, and I modified
  no repository.
- `/mnt/r0s-vendor/bin` cannot be listed by my user. Files with known names
  can be read.
- Sources: the stock DTs (B0, O7), `V/firmware/*`, `V/etc/init/*.rc`,
  `V/etc/gnss/gps.cfg`, `V/bin/hw/gpsd` (strings),
  `V/lib64/hw/android.hardware.bluetooth@1.0-impl-qti.so` (disassembly), the
  tree `T`, the vendor USB/max77705 sources in `S/usbv`, and the earlier
  scope notes.
