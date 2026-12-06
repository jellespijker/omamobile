# Galaxy S22 (r0s) cameras

What the four cameras are, how they are wired, what the open path to raw
frames looks like, and a staged plan. Written 2026-12-05 for the camera
stream (milestone C1 runs alongside).

**Abbreviations used for sources**

- `O7` = `~/android/factory/r0s/ap/dts/dtbo7.dts` (this phone's overlay:
  `R0S_EUR_OPENX`, hw_rev 0x1b-0x20, O7:5-10)
- `B0` = `~/android/factory/r0s/ap/dts/base0.dts`
- `XT` = ExtremeXT/android_kernel_samsung_s5e9925 (GPL vendor source),
  https://github.com/ExtremeXT/android_kernel_samsung_s5e9925; `CAM` =
  `XT/drivers/media/platform/exynos/camera`
- `VS` = `~/omamobile-kernel/vendor-s5e9925` (read-only)
- `T` = our kernel tree (`~/omamobile-kernel/wt/camera-c1`, branch
  camera/c1 = audio/integration)

The stock module node and the CIS node for each camera are separate. The
CIS node (on its I2C bus) gives the real bus and address. The module node
gives the power sequence, MCLK and position.

## 1. The four cameras

| | Rear wide (50 MP) | Ultrawide (12 MP) | Tele 3x (10 MP) | Front (10 MP) |
|---|---|---|---|---|
| Sensor | Samsung S5KGN3 (O7:7769) | Samsung S5K2LA (O7:8744) | Samsung S5K3K1 (O7:9182) | Sony IMX374 (O7:9763) |
| Full size | 8160x6120 (O7 mode0) | 4032x3024 | 3648x2736 | 3648x2736 (3968x2232 for 4K) |
| CIS I2C | hsi2c_16 @0x10, gpp8-0/1 (O7:10579-10600) | hsi2c_30 @0x10, gpm6-0/1 (O7:10746-10770) | hsi2c_17 @0x2D, gpp8-2/3 (O7:10607-10630) | hsi2c_7 @0x10, gpp3-2/3 (O7:10551-10577) |
| Link | C-PHY, 3 trios, 3046 Msps, scrambled | C-PHY, 3 trios, 1446 Msps | D-PHY, 4 lanes, 2303 Mbps | D-PHY, 4 lanes, 1721 Mbps |
| CSIS / PHY | CSIS2 @0x17050000, DC-PHY csi2 @0x170F2300 (O7:10269 is_sensor0) | CSIS1 @0x17040000, DC-PHY csi1 @0x170F1B00 (O7:10324 is_sensor4) | CSIS3 @0x17060000, DC-PHY csi3 @0x170F2B00 (O7:10300 is_sensor2) | CSIS0 @0x17030000, DC-PHY csi0 @0x170F1300 (O7:10286 is_sensor1) |
| MCLK | CIS_CLK2, gpg1-2 fn2, 19.2 MHz | CIS_CLK1, gpg1-1, 19.2 MHz | CIS_CLK3, gpg1-3, 19.2 MHz | CIS_CLK0, gpg1-0, 19.2 MHz |
| Reset | gpc0-0 (O7:8099+) | gpc0-1 (O7:8926+) | gpp7-3 (O7:9333+) | gpg0-1 (O7:9976+) |
| AF | AK737x @0x0C on hsi2c_14 (O7:10651) | none (fixed focus) | AK737x @0x0F on hsi2c_6 (O7:10509) | AK737x @0x0C on hsi2c_31 (O7:10708) |
| EEPROM (cal) | 0x50 on hsi2c_14, 32 KiB | 0x51 on hsi2c_30, 16 KiB | 0x52 on hsi2c_6, 16 KiB | 0x51 on hsi2c_31, 16 KiB |
| OIS | OIS MCU (shared, see §2) | no | OIS MCU | no |

**Notes on the table**

- The link lane count is the `CSI_DATA_LANES_n` field of each module's
  mode0 `common` cell. The enum is 0..3 = 1..4 lanes
  (`XT/include/dt-bindings/camera/exynos_is_dt.h:139-142`). The C-PHY/D-PHY
  choice is `use_cphy` in the is_sensorN node (O7:10269-10340).
- MCLK: `mclk_ch` and `mclk_freq = 0x4b00` (19200 kHz) are in each module
  node. The pins are `sensor_mclkN_fn` = gpg1-N function 2 (B0:1994-2041).
  The clock is CMU_TOP `DOUT_DIV_CLKCMU_CIS_CLKN` plus the DMYQCH gate
  `GATE_DFTMUX_CMU_QCH_CIS_CLKN` (B0:15243;
  `VS/drivers/soc/samsung/cal-if/s5e9925/cmucal/cmucal-sfr.c:174,638,1289,3232`).
  The mux parent is OSCCLK 76.8 MHz or SHARED2_D2, so 19.2 MHz = OSCCLK/4.
  T already has the mux and divider (`T/drivers/clk/samsung/clk-exynos2200.c:1419,1730`)
  but has no gate clock for 0x2030 and no DMYQCH gate for 0x3004.
- The stock code holds every reset low at parse time
  (`CAM/is-dt.c:1355-1362`).
- AF: the product-ID register 0xF3 reads 0x0E, 0x13 or 0x00
  (`vendor_product_id`, O7). The vendor driver is
  `CAM/sensor/module_framework/actuator/is-actuator-ak737x.c`. Mainline
  `drivers/media/i2c/ak7375.c` knows only AK7345 and AK7375
  (T:ak7375.c:369-373), so this part needs a new chipdef once the exact
  part is known.
- EEPROM: these are plain I2C EEPROMs (`rom_size`, O7). Mainline `at24`
  (`atmel,24c128` / `24c256`) can read them read-only. The calibration
  layout is in each eeprom node (`crc_check_list`, `rom_af_cal_addr`, ...).

**Open sensor drivers**

- None of the four (GN3, 2LA, 3K1, IMX374) has a mainline or other open
  V4L2 driver. T has s5kgn1, s5kjn1, s5k3m5 and imx3xx relatives, but none
  of these four.
- GPL vendor CIS drivers with full register tables exist for all four:
  `CAM/sensor/module_framework/cis/is-cis-{gn3,2la,3k1,imx374}.c` plus
  `*-setA-19p2.h`. Those are the porting sources.
- IMX374 model ID: 16-bit register 0x0000
  (`is-cis-imx374.c:245` "model_id"). Stock also reads a revision byte at
  0x0A1E (`rev_reg = <0xa1e 0x01 0x40>`, O7:10574). The Samsung sensors
  check 0x0002 (`rev_reg <0x02 0x02 ...>`, O7:10601,10629,10769).

### Power rails and stock order

**The two PMICs**

- S2MPB02 camera PMIC: on `i3c_2` @0x59, legacy-I2C device
  (`reg = <0x59 0 0x10>`, O7:7584-7745), pads gpc2-0/1 (B0:1922).
  - Mainline has no Samsung I3C (`exynos-i3c-hci`) driver. Use `i2c-gpio`
    on gpc2-0/1. C1 adds a minimal S2MPB02 regulator driver.
  - Voltages: LDO1-5 = 0.6 V + 12.5 mV x sel; LDO6-18 = 0.6 V + 25 mV x sel;
    BUCK1/2 = 0.4 V + 6.25 mV x sel; BB = 2.6 V + 12.5 mV x sel
    (`XT/include/linux/mfd/samsung/s2mpb02-regulator.h`,
    `XT/drivers/regulator/s2mpb02-regulator.c:298-342`).
- Two rails come from the S2MPS26 sub-PMIC (ACPM): `VDDOIS_2.8V_SUB` =
  S2MPS26 LDO14 and `VDDAF_2.8V_SUB` = S2MPS26 LDO18, both 2.8 V
  (O7:3465, 3501).

**Rails**

| Rail (stock name) | Source | V | Used by |
|---|---|---|---|
| S2MPB02_BUCK2 | S2MPB02 BUCK2 | 1.30 | all (shared, first) |
| VDDD_0.92V_CAM | BUCK1 | 0.92 | wide core |
| VDDPHY_0.92V_CAM | LDO1 | 0.92 | wide |
| VDDD_1.05V_SUB | LDO3 | 1.05 | tele core |
| VDDD_1.05V_WIDESUB | LDO4 | 1.05 | ultrawide core |
| VDDD_1.05V_VT | LDO5 | 1.05 | front core |
| VDDIO_1.8V_SUB | LDO6 | 1.8 | wide, UW, tele IO |
| VDDIO_1.8V_CAM | LDO7 | 1.8 | wide, tele IO |
| VDDIO_1.8V_VT | LDO9 | 1.8 | front IO (+ EEPROM read) |
| VDDD_1.8V_OIS | LDO10 | 1.8 | OIS (wide, tele) |
| VDDD_3.2V_OIS | LDO11 | 3.2 | OIS (wide, tele) |
| VDDA_2.8V_WIDESUB | LDO12 | 2.8 | ultrawide analog |
| VDDAF_3.2V_CAM | LDO13 | 3.2 | wide/tele AF |
| VDDA_2.2V_CAM | LDO14 | 2.2 | wide analog |
| VDDA_2.8V_VT | LDO15 | 2.8 | front analog |
| VDDAF_2.8V_VT | LDO16 | 2.8 | front AF |
| VDDA_2.8V_SUB | LDO17 | 2.8 | tele analog |
| S2MPB02_BB | buck-boost | 3.4 (3.3 on dtbo-hw_rev <= 0x17, dtbo0-3) | always-on, boot-on; C1 leaves it as the bootloader set it |

LDO2 (1.0 V) and LDO18 (3.3 V, proximity LED) are not used by any camera.
BUCK1 is FPWM (`regulator-initial-mode = 1`).

**Power-on order** (`scenario_normal_on`; delays are microseconds after the
step, executed by `udelay(delay)` in `CAM/ischain/setup-is-module.c:382`)

- Wide (O7:8099+): BUCK2, rst low, VDDA_2.2 (300), VDDIO_CAM, VDDIO_SUB,
  VDDPHY, VDDD_0.92 (1), VDDAF_3.2 (1), VDDAF_2.8_SUB, VDDD_3.2_OIS (100),
  VDDOIS_2.8_SUB, VDDD_1.8_OIS, I2C pins on, MCLK pin fn, MCLK on (1500),
  rst high (3000).
- Ultrawide (O7:8926+): BUCK2, rst low, VDDA_2.8_WIDESUB, VDDD_1.05_WIDESUB,
  VDDIO_SUB, I2C on (1000), rst high (2240), MCLK pin fn, MCLK on (2500).
- Tele (O7:9333+): BUCK2, VDDAF_2.8_SUB, VDDAF_3.2 (1), VDDIO_SUB,
  VDDIO_CAM, VDDA_2.8_SUB (300), VDDD_3.2_OIS (100), VDDOIS_2.8_SUB,
  VDDD_1.05_SUB (1000), VDDD_1.8_OIS, I2C on (10), rst high, MCLK pin fn,
  MCLK on (9000).
- Front (O7:9976+): BUCK2, VDDAF_2.8_VT, VDDA_2.8_VT, VDDIO_1.8_VT,
  VDDD_1.05_VT (1), I2C on, rst high, MCLK pin fn, MCLK on (11500).
- Power-off is the reverse: MCLK off, MCLK pin to output with pull-down,
  rst low, I2C pins to input, rails off, BUCK2 last.
- "I2C on" switches the bus pads from `hsiN_bus_in` (input, no pull) to
  the I2C function (e.g. O7:10425, 10560-10565). The pads stay floating
  while the sensor is off, so the AP's pull-ups never back-power an
  unpowered sensor. Our DT must keep that.

## 2. Shared pipeline

**Receivers and PHYs**

- Seven CSIS links are present: CSIS0-6 @0x17030000 + 0x10000·n (B0:15681-15770).
- Each sits behind a Samsung DC-PHY slave, "m0s4s4s4s4s4s4_s22"
  (B0:15597-15673, 0x170F1300 + 0x800·n). Its reset is in
  `sysreg_csis_reset` @0x17020500 (B0:15591).
- Vendor link code: `CAM/csi/is-hw-csi-v8_0.c` (CSIS v8.0).
- T has `drivers/media/platform/samsung/gs201-csis/` (gs201 and zumapro)
  and `drivers/phy/samsung/phy-gs201-mipi-dcphy-rx.c`. HARDWARE-REMAINING §5
  found the same link register layout. gs201-csis already handles D-PHY
  and C-PHY links (gs201-csis.c:1-23).
- s5e9925 differences: the WDMA context offsets, the per-context mux words
  in the CSIS sysreg (`mux` @0x17020520 + 4·ctx, B0:15516-15530), and
  10 link channels.

**Raw DMA without the ISP: yes, through "CSIS WDMA" (camif-wdma)**

- Stock has `camif-wdma-module@17140000` with five contexts
  `camif-wdma@1714n000` (B0:15507-15560). Each context has a ctl page and
  4 VC pages, and its own IRQ (SPI 0x111+).
- The vendor drivers are `CAM/is-device-camif-dma.c` and
  `CAM/csi/is-hw-csi-v8_0.c:230` (`csi_hw_s_config_dma`), `:617`
  (`csi_hw_s_dma_addr`) and `:725` (`csi_hw_s_output_dma`).
- This WDMA writes the link's packed CSI-2 payload (RAW10) straight to
  DRAM. The sensor VC video node of Pablo uses it. PDP (phase-detect),
  CSTAT (statistics) and BYRP onward are optional OTF/VOTF consumers, and
  we leave them off.
- gs201-csis already implements this exact model ("CSIS WDMA contexts
  write a link's frames straight to memory ... the rest of the ISP is not
  involved", gs201-csis.c:3-9).

**Power, clocks and protection**

- Power domains: `pd_csis` (cal 0xb1380004, parent pd_nocl1c, B0:12105),
  then `pd_allcsis` (cal 0xb1380006, `need_smc = 0x17010204`, B0:12128).
  `pd_cstat` is not needed for raw capture.
- pd_csis and pd_allcsis are **not yet** in T: no csis in
  `exynos-pm-domains.c` or the DTs. They follow the HSI1/AUD pmucal pattern.
- SysMMU: `sysmmu_d0/d1/d2_csis` @0x17170000 / 0x171A0000 / 0x171D0000
  (samsung,sysmmu-v8, in pd_allcsis, B0:366-410). The is_sensor nodes use
  d0+d1 (B0:15692).
- S2MPU: instances `CSIS_D0..D2` under subsystem "CAMERA" (B0:9547-9553).
  After each pd_allcsis power-on, the S2MPU must be restored with the HVC
  `0xc6000108` (backup/restore) that T already calls for HSI1
  (`T/drivers/pmdomain/samsung/exynos-pm-domains.c:36-45`). Otherwise the
  S2MPU blocks DMA by default.
- No firmware hand-off: the raw path loads no firmware, so there is no
  0xC6000110/111 verify (that is for ABOX/G3D firmware). Pablo's only SMCs
  are `SMC_SECCAM_PREPARE/UNPREPARE` for the secure (iris) scenario
  (`CAM/is-core.c:189-203`), which we don't use. The S2MPU disable code in
  `is-hw-chain.c:1235` is ZEBU-emulator only.
- Open risk (from the audio lesson): whether CSIS WDMA traffic reaches DRAM
  once the domain, S2MPU and SysMMU are set up. Start with the SysMMU in
  bypass, or identity-mapped, before using a real IOMMU domain.

**Shared OIS**

- The rear OIS is not an I2C chip. It is an MCU inside the camera block:
  `ois_mcu@173F0000`, which owns its own I2C and SPI and lives in
  pd_allcsis (O7:10252-10266).
- It needs the closed `is_mcu_fw.bin`.
- Flash and torch come from S2MPB02 (`samsung,sensor-flash-s2mpb02`,
  torch gpc4-0, O7:10243, 10801-10830).

**Userspace**

- libcamera's `simple` pipeline handler with the Software ISP (in
  libcamera since v0.3) does debayering, AWB and AGC on raw Bayer
  (https://libcamera.org/).
- It needs a media graph sensor → CSIS subdev → video node, as gs201-csis
  provides.
- The sensor driver must expose the standard controls (exposure,
  analogue gain, vblank/hblank, pixel rate, link frequency) and RAW10
  formats.

## 3. Staged plan and effort

| Milestone | Work | Estimate |
|---|---|---|
| C1 chip ID (front) | S2MPB02 over i2c-gpio + regulator driver; MCLK gates (CIS_CLK0 gate 0x2030, DMYQCH 0x3004, OSCCLK/4); reset gpg0-1; hsi2c_7 with bus_in/on pinctrl; read IMX374 0x0000 | ~1 week (in progress) |
| C2 one raw frame (front) | pd_csis/pd_allcsis + S2MPU restore; SysMMU (bypass first); `samsung,exynos2200-csis` variant of gs201-csis (WDMA offsets, mux words); DC-PHY variant (D-PHY 4 lanes, 1721 Mbps; settle from stock `dphy_setfile`); imx374 V4L2 driver from `is-cis-imx374.c` + setA-19p2 (one 4-lane RAW10 mode) | 3-5 weeks |
| C3 preview | libcamera simple + soft ISP; sensor controls; tuning file; a camera app (e.g. a GNOME/Qt app over PipeWire) | 1-2 weeks |
| C4 other cameras | Tele 3K1 (D-PHY, closest to front) ~1 week; ultrawide 2LA (C-PHY; S2MPB02 rails only) ~1-2 weeks; wide GN3 (C-PHY 3 Gsps, scrambling, many rails incl. S2MPS26 LDO18/14) ~2-3 weeks | 4-6 weeks |
| C5 AF / OIS | AK737x chipdef in ak7375.c + EEPROM cal via at24 + libcamera AF (contrast) ~1-2 weeks. OIS: MCU firmware blob plus an undocumented protocol, likely out of reach (rear stills soft without it) | 1-2 weeks (AF only) |

**Out of reach, realistically**

- Samsung ISP quality: Pablo is closed blobs (`is_lib.bin`, `is_rta.bin`,
  `setfile_*.bin`), so we get no ISP-grade NR, sharpening or lens shading
  from tuning data.
- Sensor HDR modes: the stock IMX374 modes are mostly HDR_MODE3; we use the
  NML modes. Staggered/DOL HDR is out.
- PDAF (the tail-PDAF virtual channels, PDP), MFNR/night, and remosaic of
  GN3's full 50 MP mode. Use its binned 12.5 MP mode instead.
- OIS (see C5).

## C3: rear cameras

Written 2026-12-05 for the rear stage. Kernel branch `camera/rear`
(= `usb/host2` + the tele), worktree `~/omamobile-kernel/wt/camera-rear`,
output `~/omamobile-kernel/out-rear`, DTB
`exynos2200-r0s-camera-c3-hvc-usbhost` (= `-camera-c2-hvc-usbhost` + the
tele; `-camera-c3` = `-camera-c2` + the tele). Test:
`device/r0s/tests/camera-c3.sh` with `SENSOR=tele|front`.

Extra source abbreviations: `BR2` = the stock bug report taken while the
stock camera app used every lens
(`~/android/reference/r0s-stock-capture/br2/dumpstate-*.txt`), `DS` =
`~/android/reference/r0s-stock-capture/dumpsys-media.camera.txt`, `RSV` =
`XT/drivers/media/platform/exynos/camera/vendor/mcd/rsv/` (r0s builds with
`CONFIG_CAMERA_RSV_V01`, `XT/arch/arm64/configs/r0s.config:57`).

### C3.1 The rear sensors

| | Wide 50 MP | Ultrawide 12 MP | Tele 10 MP 3x |
|---|---|---|---|
| Sensor | Samsung **S5KGN3** (`sensor_name`, module `is_sensor_gn3` O7:7756) | Samsung **S5K2LA** (`is_sensor_2la` O7:8731) | Samsung **S5K3K1** (`is_sensor_3k1` O7:~9170) |
| Android | camera 0 / physical 5: 5.4 mm, 4080x3060 output (binned), AF min 10 cm (DS:145-407) | camera 2: 2.2 mm, 4032x3024, fixed focus (min focus 0) (DS:3302-3561) | physical 6: 7.0 mm, 3648x2736, AF (DS:1748-1985); BR2 "TELE 3K1", "UW 2LA" |
| Active array | 8160x6120 (`active_width/height`) | 4032x3024 | 3840x2880 (3648x2736 used) |
| CIS I2C | hsi2c_16 @**0x10**, gpp8-0/1 (fragment@95) | hsi2c_30 @**0x10**, gpm6-0/1, CMGP (fragment@99) | hsi2c_17 @**0x2D**, gpp8-2/3, USI08 SPI_I2C in PERIC1 (fragment@96) |
| Revision check | 0x0002 (16-bit) = 0xc000 | 0x0002 = 0xa202 | 0x0002 = 0xa000; model ID 0x0000 = **0x30b1** (read on the phone 2026-12-05, kernel g3d6162662628; stock never compares it) |
| CSIS / PHY | CSIS2 @0x17050000 (SPI 0x10c), DC-PHY slave 2 0x170F2300, reset bit 2, PG 0xa90 (is_sensor0) | CSIS1 @0x17040000 (SPI 0x10b), slave 1 0x170F1B00, reset bit 1, PG 0xa8c (is_sensor4) | CSIS3 @0x17060000 (SPI 0x10d), slave 3 0x170F2B00, reset bit 3, PG 0xa94 (is_sensor2) |
| PHY type | **C-PHY**, 3 trios, scrambled (`use_cphy 1`, `scramble 1`), `cphy_gn3_setfile` (O7:11618) | **C-PHY**, 3 trios (`use_cphy 1`), `cphy_2la_setfile` (O7:11654) | **D-PHY**, 4 lanes (`use_cphy 0`), the base `dphy_setfile`: the same one the front camera uses |
| Link rate | 3046 Msps full (0xbe6), 3315 Msps 4080x3060 (0xcf3), 2585 (0xa19) | 1446 Msps (0x5a6), 2329 Msps at 2016x1134 (0x919) | 2303 Mbps every mode (0x8ff); mode table PLL 19.2/3*180 = 1152 MHz = 2304 Mbps |
| Easy mode | 4080x3060 binned RAW10 at 60 fps (mode5) | 4032x3024 30 fps (mode0) | **1824x1368 30 fps (mode5)**, 2x2 binned, the front camera's size |
| MCLK | CIS_CLK2, gpg1-2 fn 2, 19.2 MHz | CIS_CLK1, gpg1-1, 19.2 MHz | CIS_CLK3, gpg1-3, 19.2 MHz (gate 0x203c, DMYQCH 0x3010) |
| Reset | gpc0-0 | gpc0-1 | gpp7-3 (sleep: output low, `tele_rst_sleep`) |
| AF | AK737x @0x0C on hsi2c_14 | none (fixed focus) | AK737x @0x0F on hsi2c_6 |
| OIS | OIS MCU `ois_mcu@173F0000` (closed firmware) | no | OIS MCU (shared with the wide) |
| EEPROM | 0x50 on hsi2c_14, 32 KiB | 0x51 on hsi2c_30, 16 KiB | 0x52 on hsi2c_6, 16 KiB |
| Bayer | (GN3 not checked) | (2LA not checked) | GB/RG: r0s sets `CAMERA_3K1_MIRROR_FLIP` (RSV `is-vendor-config_rsv_v01.h:35`), so stock streams with 0x0100 = 0x0103 (orientation 3) |
| Vendor CIS | `CAM/sensor/module_framework/cis/is-cis-gn3.c` (4216 lines) + `-setA-19p2.h` | `is-cis-2la.c` + `-setA-19p2.h` | `is-cis-3k1.c` + `is-cis-3k1-setA-19p2.h` ("S5K3K1_EVT0_v2.4", MIPI table "R0_G0_EUR_Tele_Adaptive ... 210915") |
| Mainline driver | none | none | none (T has s5kgn1/s5kjn1/s5k3m5, not these) |

WDMA: stock routes whichever link streams into WDMA context 0 (BR2:
"[CSI0][D0]" for the front, "[CSI2][D0]" for the wide), so every camera can
use context 0 (mux word 0x17020520 = link number) as long as one streams at
a time.

### C3.2 Rails (stock power_seq, dtbo7; voltages the same in dtbo4-7)

All S2MPB02 unless noted. Only the sensor's own rails (bold) are needed for
chip ID and streaming; AF/OIS rails feed devices on other buses.

| Rail | Source | V | Wide | UW | Tele |
|---|---|---|---|---|---|
| S2MPB02_BUCK2 | BUCK2 | 1.30 | **yes** | **yes** | **yes** (also front) |
| VDDD_0.92V_CAM | BUCK1 (FPWM) | 0.92 | **core** | | |
| VDDPHY_0.92V_CAM | LDO1 | 0.92 | **PHY** | | |
| VDDD_1.05V_SUB | LDO3 | 1.05 | | | **core** |
| VDDD_1.05V_WIDESUB | LDO4 | 1.05 | | **core** | |
| VDDIO_1.8V_SUB | LDO6 | 1.80 | **IO** | **IO** | **IO** |
| VDDIO_1.8V_CAM | LDO7 | 1.80 | **IO** | | **IO** |
| VDDA_2.8V_WIDESUB | LDO12 | 2.80 | | **analog** | |
| VDDA_2.2V_CAM | LDO14 | 2.20 | **analog** | | |
| VDDA_2.8V_SUB | LDO17 | 2.80 | | | **analog** |
| VDDAF_3.2V_CAM | LDO13 | 3.20 | AF | | AF |
| VDDAF_2.8V_SUB | S2MPS26 LDO18 (ACPM) | 2.80 | AF | | AF |
| VDDD_3.2V_OIS | LDO11 | 3.20 | OIS | | OIS |
| VDDOIS_2.8V_SUB | S2MPS26 LDO14 (ACPM) | 2.80 | OIS | | OIS |
| VDDD_1.8V_OIS | LDO10 | 1.80 | OIS | | OIS |

Power-on orders (O7 `scenario_normal_on`, delays in us after the step):

- Tele: BUCK2, VDDAF_2.8_SUB, VDDAF_3.2 (1), VDDIO_SUB, VDDIO_CAM,
  VDDA_2.8_SUB (300), VDDD_3.2_OIS (100), VDDOIS_2.8_SUB, VDDD_1.05_SUB
  (1000), VDDD_1.8_OIS, on_i2c (10), rst high, MCLK pin fn, MCLK on (9000).
  Off: MCLK, pins, rst low, off_i2c (100), AF rails, VDDD, VDDA, VDDIO_CAM,
  VDDIO_SUB (10), OIS rails, BUCK2 last.
- Ultrawide and wide: see §1 "Power-on order".

### C3.3 Which one first: the tele, not the ultrawide

The ultrawide looks easiest on paper (fixed focus, no OIS, S2MPB02 rails
only), but its link is C-PHY, and the C-PHY path is not written for this
SoC: `phy-gs201-mipi-dcphy-rx.c` has no Exynos 2200 C-PHY settings ("C-PHY
is not described for this SoC yet"; it errors "no C-PHY settings for this
SoC"), and C-PHY on the gs201-csis side has never run on this phone. The
tele's link is D-PHY with the same `dphy_setfile` and the same 4-lane slave
type as the front camera's, which works since C2 (commits 4600aa068 and
6c6a4a652), at a rate (2304 Mbps) inside the settle table that's already
there (settle 12). Its sensor rails are four S2MPB02 LDOs at stock
voltages. So the tele reuses the most proven path, and leaves one new
thing per step: hsi2c_17, CIS_CLK3, the sensor driver, then CSIS3/slave 3.

What C3 adds (branch `camera/rear`):

- `clk: samsung: exynos2200: add the CIS_CLK3 gate and Q-channel clock
  request` (gate 0x203c bit 21, DMYQCH 0x3010 CLOCK_REQ).
- `media: i2c: add a driver for the Samsung S5K3K1`: the imx374 structure;
  the vendor global setting (3 writes, 5 ms, 310 writes) and the
  1824x1368_30fps table verbatim (all 16-bit), EMB off (0x0118), the
  stand-alone dual-sync setting and 0x0100 = 0x0103 at stream-on, GBRG,
  link 1152 MHz, pixel rate 796.61 MHz, FLL 0x2baa, LLP 0x0947. Controls:
  exposure 0x0202 (6 .. FLL-19), analog gain 0x0204 (0x20-0x200), digital
  gain 0x020e (0x100-0x1000), vblank, test pattern 0x0600 (0/1, and 2 colour
  bars). Chip ID: model 0x0000 logged, revision 0x0002 checked against
  stock's 0xa000 (warn only, as stock). Same `trace_delay_ms` and
  `stream_stop_after` parameters as imx374.
- `arm64: dts: exynos2200-r0s: add camera-c3 boards with the tele camera`:
  `exynos2200-r0s-camera-c3.dtsi` (S2MPB02 LDO3/6/7/17, hsi2c_17 with
  bus_in/on states, MCLK3 pads, the sensor, CSIS3 -> WDMA context 0) on
  top of `-camera-c2` and `-camera-c2-hvc-usbhost`. The existing DTBs do
  not change.

### C3.4 Risks

- **Shared rails.** LDO6 (VDDIO_1.8V_SUB) is shared by stock with the wide
  and the ultrawide, LDO7 with the wide; BUCK2 with every camera, the
  front included. None of those sensors is described on this branch, so
  nothing else switches them; the regulator core counts the users if the
  front and the tele are both loaded. No non-camera consumer of LDO3/6/7/17
  in the stock tree.
- **Voltages.** All four are fixed (min = max) at the stock dtbo4-7 values;
  the regulator core programs them at registration, while off, and the
  test's `pmic` stage reads every described S2MPB02 rail back and stops on
  a mismatch before any sensor loads.
- **AF/OIS rails left off.** If the actuator's or OIS's I2C pull-ups are on
  VDDIO_1.8V_CAM/SUB, their unpowered inputs see 1.8 V through the pull-up
  resistors (microamps; stock's vision scenario never does this, so it is
  unmeasured). Their buses (hsi2c_6, the OIS MCU) are not enabled. The tele
  lens rests at its mechanical stop (likely near infinity focus); OIS
  unpowered means the lens floats.
- **Model ID.** Stock never compares it; the driver accepts any value
  except 0x0000/0xffff and logs it. The first run read 0x30b1 (revision
  0xa000), so the driver can require 0x30b1 in a later change.
- **2304 Mbps** is 34 % faster than the front's 1721.6 Mbps: the settle
  (12, from the vendor table), the skew delay select (2 for 2000-3000 Mbps,
  where the front uses 3; skew calibration is on for both) and the CAM DVFS
  vote (400 MHz) are untested at that rate. The `status` stage's PHY/CSIS
  read-outs are the first place to look; `SETTLE=` and `SKEW_CAL=` vary it.
- **hsi2c_17** (USI08's SPI_I2C channel) has not run on this phone yet; it
  is wired as hsi2c_21 (USI10, the amplifiers), which works.

### C3.5 Estimate for the other two

- **Ultrawide S5K2LA** (~1-2 weeks): C1 is a day (copy of the tele driver
  with LDO12/LDO4/LDO6, hsi2c_30 in CMGP, CIS_CLK1 gate/QCH, reset gpc0-1).
  C2 needs Exynos 2200 C-PHY in the PHY driver: the `cphy_2la_setfile`
  (O7:11654, same table format as the D-PHY one, 9 comm + 17 lane entries
  for 3 trios), the vendor's C-PHY settle table, and gs201-csis's C-PHY mode
  on CSIS1. 1446 Msps per trio.
- **Wide S5KGN3** (~2-3 weeks after the ultrawide): C-PHY at 3046-3315
  Msps with scrambling, BUCK1 (FPWM) and LDO1 for the core and PHY, LDO14
  2.2 V, and two S2MPS26 (ACPM) rails for AF/OIS; a 4216-line vendor driver
  with remosaic modes. Reuses the C-PHY work of the ultrawide.

### C3.6 Tele results (2026-12-05, `7.3.0-rc6-omamobile-push1-g3d6162662628`, DTB camera-c3-hvc-usbhost)

Logs: `~/android/reference/r0s-camera/tele-*.log`, `tele-dmesg-w.log`.

- pmic: "rails: all as stock". sensor: "S5K3K1 found (model ID 0x30b1,
  revision 0xa000)" (C1 passed). power: no errors. csis: "17060000.csis:
  link 3 version 0x08000000", "link 3 -> WDMA context 0, 4 D-PHY data
  lanes"; link 0 (front) probed too.
- link: VIDIOC_STREAMON -EPIPE. The script asked for pixel format `pgGA`,
  which is no V4L2 fourcc (SGBRG10P is `pGAA`); v4l2-ctl printed "The
  pixelformat 'pgGA' is invalid" and exited 0, so the video node stayed at
  640x480 `pRAA` and gs201-csis refused the stream ("video node format
  640x480 0x300f differs from CSIS source 1824x1368 0x300e"). The media
  device and sensor/CSIS pad formats were right. Fixed in camera-c3.sh
  (`pGAA`, and the stage now stops unless the node reports 1824x1368 and
  that fourcc); no kernel change.
- link/frame after the fix: 86 FS/FE in 2 s, frames 98 % written; the
  colour bar pattern (0x0600 = 2) is right in GBRG/MIPI layout. Real scene
  (floor at 0.5 m, room light) at black level: exposure 5000/gain 0x20
  p1-p99 63-65 DN; exposure 11000/gain 0x200 mean +1-2 DN, noise p1-p99
  59-73. The gain is applied (noise grows ~7x); the signal is ~100x below a
  rough estimate for that light. Driver review found the writes in place:
  0x0202 in lines of LLP 0x947 at 796.61 MHz (vendor
  sensor_3k1_cis_set_exposure_time), 0x0204 0x20 = 1x, written after the
  mode table (which sets neither) with the group hold released, FLL 0x2baa
  leaving 11159 lines. Open: readback while streaming (status stage now
  reads 0x0202/0x0204/0x020e/0x0340/0x0342/0x0702/0x0704) and a torch-on-
  lens test, to tell "not applied" from "no light reaching the pixels".

## C4: the ultrawide (S5K2LA) and C-PHY

Written 2026-12-05. Kernel branch `camera/uw` (= `camera/rear` + the
ultrawide), worktree `~/omamobile-kernel/wt/camera-uw`, output
`~/omamobile-kernel/out-uw`, DTB `exynos2200-r0s-camera-c4-hvc-usbhost`
(= `-camera-c3-hvc-usbhost` + the ultrawide; the front and tele are
unchanged on it). Test: `device/r0s/tests/camera-c3.sh` with
`SENSOR=ultrawide` (run `STAGE=setup` again first: it now also blacklists
s5k2la).

Extra source abbreviation: `PHY` = `XT/drivers/phy/samsung/phy-exynos-mipi.c`
(identical to `CAM/hardware/phy-exynos-mipi.c`), `HWPHY` =
`CAM/csi/is-hw-phy.c`.

### C4.1 What the vendor does for C-PHY

- **Mode select.** `csi_hw_s_phy_set()` passes PPI type 0xC (C-PHY) or
  0xD (D-PHY) to `set_phy_cfg_dcphy()` (HWPHY:159-216). The C-PHY path
  differs only in: `reset_analog_logic()` clears only the trios' GNR_CON0,
  not the clock lane (HWPHY:74-90); `get_settle_clk_sel()` switches at 500
  Msps (`CPHY_REF_SPEED`) instead of 1500 Mbps; `get_skew_delay_sel()`
  returns 0; the settle count comes from `is_csi_settle_table_cphy`
  (is-hw-settle-4nm-lpe.h:658-1252: **8 for 80-990 Msps, 7 for
  1000-6000**). The trios are the slave's first three data lane blocks
  (`regs_lane = regs + 0x100`, PHY:1114).
- **Setfile.** Per sensor, the is_sensorN `phy_setfile` (O7:10335
  `cphy_2la_setfile`, O7:11654): comm = nine bias/PLL words (all index 5;
  0x1010 = 0x240 and 0x1118 = 0x10 where D-PHY has 0x200 and 0x8e), lane
  = 17 entries for trios 0-2 (max lane 3): GNR_CON1 0x3d40, ANA_CON0 0x77,
  ANA_CON1 0x9f41, ANA_CON2 0x05, ANA_CON3-7, TIME_CON0 settle (index 1)
  and clock select (index 2), TIME_CON1 0x34, CRC_DLY_CON0 0x1000,
  CRC_CON1/2, CRC_DLY_CON3, GNR_CON0 = 1 last. The GN3's differs in three
  analog words (0xf3, 0xb749, 0x00).
- **Clear at power-on.** `__set_phy_state()` (PHY:520-546) picks the
  register list by slave type (reset bit 4: D-PHY-only, else combo), not
  by mode, so the C-PHY clear is the one 4600aa068 already does.
- **CSIS.** `csi_hw_enable()` sets PHY_SEL (CMN_CTRL bit 21) for C-PHY;
  `csi_hw_s_lane()` writes LANE_NUMBER = trios - 1 and its own C-PHY
  ENABLE_DAT table: 0x3 for one or two trios, **0xf for three**
  (is-hw-csi-v8_0.c:81-137). LRTE (EPD_EN) and DESCRAMBLE_EN come from the
  sensor mode and the is_sensor node (is-device-csi_v4.c:2897-2898).

### C4.2 What C4 adds (branch `camera/uw`)

- `clk: samsung: exynos2200: add the CIS_CLK1 gate and Q-channel clock
  request` (gate 0x2034 bit 21, DMYQCH 0x3008 CLOCK_REQ).
- `phy: samsung: gs201-mipi-dcphy-rx: C-PHY receive on the Exynos 2200`:
  per-link C-PHY setfiles from `link@N` child nodes of the PHY, the C-PHY
  settle/clock-select/skew rules above, no clock lane reset in C-PHY mode,
  C-PHY refused on the D-PHY-only slave. D-PHY unchanged.
- `media: gs201-csis: the vendor's data lane enables for an Exynos 2200
  C-PHY link` (ENABLE_DAT 0xf for three trios).
- `media: i2c: add a driver for the Samsung S5K2LA`: the vendor initial
  sequence (soft reset, 30 ms, host interface, 10 ms), global setting,
  the **2016x1512 binned mode** (setfile mode 6, "2016x1512_120fps",
  module node mode8: 2329.6 Msps, LRTE off) at **30 fps** by a frame
  length of 12080 lines (4 x 0x0bcc), LLP 0x1818, pclk 2235.7 MHz, link
  frequency 1164.8 MHz (symbol rate / 2), GRBG (stock HAL camera 2
  colorFilterArrangement; no mirror/flip config for the 2LA). Stream-on as
  `sensor_2la_cis_stream_on()`: hold, stand-alone dual setting,
  0x0100 = 0x0100, hold off. Controls: exposure 0x0202 (0x10 .. FLL-0x20),
  analog gain 0x0204 (0x20-0x200), digital gain 0x020e (0x100-0x1000),
  vblank, test pattern (0x6226/0xb004/0x0600; 2 colour bars). debugfs
  `s5k2la-<dev>/regs`.
- `arm64: dts: exynos2200-r0s: add a camera-c4 board with the ultrawide
  camera`: S2MPB02 LDO4 (1.05 V) and LDO12 (2.8 V), LDO6 shared with the
  tele (each driver its own consumer, so the regulator core keeps it on
  while either holds it), CMGP USI3 as I2C with hsi2c_30's bus_in/on
  states, MCLK1 pads, reset gpc0-1, the PHY's `link@1` with
  `cphy_2la_setfile`, CSIS1 (SPI 267) -> WDMA context 0, C-PHY endpoint
  (bus-type 1, data-lanes 1-3).

Why the binned mode and not 4032x3024: stock has no binned mode at the
full modes' 1446.4 Msps, and the full modes send LRTE packet delimiters
(module node LRTE_ENABLE), which gs201-csis enables only from a DT property
of the link, not per mode. The PHY programming is the same at both rates
(settle 7, clock select 0); only the signal rate differs.

### C4.3 Build and test

Build `7.3.0-rc6-omamobile-push1-g58b4a10f68b1` (branch camera/uw at
58b4a10f6), DTB `out-uw/arch/arm64/boot/dts/exynos/exynos2200-r0s-camera-c4-hvc-usbhost.dtb`,
modules `out-uw/modules-7.3.0-rc6-omamobile-push1-g58b4a10f68b1.tar.zst`.
checkpatch --strict, W=1, dt_binding_check and CHECK_DTBS clean (no new
warnings against c3-hvc-usbhost). The staged sequence and pass lines are in
the header of `tests/camera-c3.sh` ("SENSOR=ultrawide", "First link run of
the ultrawide"). Not run on the phone yet.

### C4.4 Ultrawide results (2026-12-05, `7.3.0-rc6-omamobile-push1-g58b4a10f68b1`, DTB camera-c4-hvc-usbhost)

Logs: `~/android/reference/r0s-camera/uw-*.log`. As reported by the
session that ran it.

- C1: "S5K2LA found (model ID 0x20ca, revision 0xa202)". The model ID is
  0x20ca (stock never compares it); the driver can require it later.
- Staged first link run (STOP_CSIS/STOP_PHY/STOP_SENSOR, TRACE_MS): every
  step returned, no hang.
- Full link: "C-PHY 2329 Msps: settle 7", 86 frame_start / 86 frame_end
  in 2 s, link_errors 0. **C-PHY receive works first time** with the
  vendor's setfile, settle table and ENABLE_DAT 0xf.
- pattern: the 8 colour bars, right in GRBG, 2016x1512, stride 2560, 98 %
  written. Real frames dark only because the back faced a shadowed floor
  (rear TSL2510 raw 1), as with the tele.

## C5: the wide (S5KGN3), scrambled C-PHY

Written 2026-12-05. Kernel branch `camera/wide` (= `camera/uw` + the
wide), worktree `~/omamobile-kernel/wt/camera-wide`, output
`~/omamobile-kernel/out-wide`, DTB `exynos2200-r0s-camera-c5-hvc-usbhost`
(= c4 + the wide). Test: `tests/camera-c3.sh` with `SENSOR=wide` (run
`STAGE=setup` again: it now blacklists s5kgn3 too). Vendor source:
`XT/.../cis/is-cis-gn3.c`, `is-cis-gn3.h`, `is-cis-gn3-setA-19p2.h`
("GN3_EVT0_Setfile_ver4.6").

### C5.1 Mode, rate, LRTE, scrambling

- **Mode**: setfile mode 18 `2040x1532_30fps` (module node mode23:
  2040x1532 30 fps, CSI_DATA_LANES_3, 0xa19 = 2585 Msps, interleave
  VC_DT, LRTE on), 4x4 binned, pclk 1920 MHz, FLL 0x1b50, LLP 0x23c0
  (native 30.0 fps). Integration min 8, margin 0x18, step 4; again
  0x20-0x800, dgain 0x100-0xc00 (`sensor_gn3_common/spec_mode_attr[18]`).
- **Rate**: 2585.6 Msps is the lowest any stock GN3 mode uses (the others:
  3046-3315). Its "8k_A2A2" adaptive MIPI set also has 2547.2 (0x0310 =
  0xc7) and 2483.2 Msps (0xc2); `s5kgn3 mipi_index=1|2` picks them.
  C-PHY settle 7 at all three.
- **LRTE**: every stock GN3 mode has LRTE_ENABLE; the CSIS node sets
  `google,lrte-packet-delimiters` (EPD_EN, as csi_hw_s_control).
- **Scrambling**: stock is_sensor0 `scramble = 1` -> CSIS DESCRAMBLE_EN
  (CMN_CTRL bit 3). The vendor's GN3 driver writes no scrambling register,
  so the sensor's tables enable it; the driver copies them verbatim. New
  CSIS property `samsung,descramble`, parameter `gs201_csis descramble`.
- **Interleave**: stock uses VC_DT (3) for the GN3, gs201-csis VC_ONLY
  (2) on v8. The PDAF data is on map 2 (VC 2), so VC_ONLY on VC 0 takes
  only the image; if not, `cmn_ctrl_extra=0x400` makes it 3.
- **Not done**: EEPROM XTC and golden calibration (remosaic modes),
  retention, dual sync pin choice (EEPROM-dependent, irrelevant alone),
  AEB, PDAF.

### C5.2 Rails (dtbo4-7 identical)

| Rail | Source | V | Shared |
|---|---|---|---|
| VDDD_0.92V_CAM | BUCK1, **forced PWM** (initial-mode 1, allowed 1 2) | 0.925 | no |
| VDDPHY_0.92V_CAM | LDO1 | 0.925 | no |
| VDDA_2.2V_CAM | LDO14 | 2.20 | no |
| VDDIO_1.8V_CAM | LDO7 | 1.80 | tele |
| VDDIO_1.8V_SUB | LDO6 | 1.80 | tele, ultrawide |
| S2MPB02_BUCK2 | BUCK2 | 1.30 | all |

The 0.92 V rails are 0.925 V (0xe1d48), not 0.92. dtbo0-3 (older
hw_rev) give 0.925-1.05 V ranges on some. BUCK1 forced PWM: stock
builds `CONFIG_SEC_PM` (s5e9925_defconfig), so the vendor's
`s2m_set_buck_mode()` applies the initial mode: bits 3:2 of 0x0b = 3.
The regulator driver now does the same (`regulator: s2mpb02: the bucks'
forced PWM mode`). AF/OIS rails (LDO13, LDO11, LDO10, S2MPS26 LDO18/14)
left out: **the sensor needs nothing from the S2MPS26**.

Power-on order differs from the other three modules: the clock starts
(1.5 ms) **before** reset is released (3 ms).

### C5.3 Commits (camera/wide)

- `clk: samsung: exynos2200: add the CIS_CLK2 gate and Q-channel clock request` (0x2038, 0x300c)
- `regulator: s2mpb02: the bucks' forced PWM mode`
- `media: gs201-csis: descramble an Exynos 2200 C-PHY link`
- `media: i2c: add a driver for the Samsung S5KGN3`
- `arm64: dts: exynos2200-r0s: add a camera-c5 board with the wide camera`
  (hsi2c_16 / USI08 PERIC1 SPI 682, MCLK2 gpg1-2, reset gpc0-0, CSIS2
  SPI 268, PHY link@2 = cphy_gn3_setfile, LRTE + descramble)

### C5.4 Build

`7.3.0-rc6-omamobile-push1-g71e786531492` (camera/wide at 71e786531), DTB
`out-wide/arch/arm64/boot/dts/exynos/exynos2200-r0s-camera-c5-hvc-usbhost.dtb`,
modules `out-wide/modules-7.3.0-rc6-omamobile-push1-g71e786531492.tar.zst`.
checkpatch --strict, W=1, dt_binding_check and CHECK_DTBS clean (no new
warnings against c4). Staged sequence and pass lines: header of
`tests/camera-c3.sh` ("SENSOR=wide"). Not run on the phone yet.

### C5.5 First wide run (2026-12-05, `g71e786531492`, DTB camera-c5-hvc-usbhost)

Logs: `~/android/reference/r0s-camera/wide-*.log`, `wide-dmesg-w.log`.

- pre, pmic ("VDDD_0.92V_CAM opmode fast": BUCK1 in forced PWM, "rails:
  all as stock"), power ("link 2: C-PHY setfile, 9 common and 17 lane
  entries") passed.
- sensor: "S5KGN3 found (model ID 0x08e3, revision 0xa000)". **Revision
  0xa000 on this phone, stock rev_reg says 0xc000**: both recorded; the
  driver now accepts both (commit ab3ecd34b). Model ID 0x08e3.
- csis: CSIS2 failed to probe, "samsung,descramble needs an Exynos 2200
  C-PHY link" (-EINVAL): the check ran in probe before
  gs201_csis_parse_dt() had read the endpoint's bus type. Fixed in
  d71424195 (the check moved into gs201_csis_parse_dt()). CSIS1 probed
  on the same boot.

## C6: autofocus (wide S5KGN3, tele S5K3K1)

Written 2026-12-06. Kernel branch `camera/af` (= `phone/daily2` +
AF), worktree `~/omamobile-kernel/wt/camera-af`, output
`~/omamobile-kernel/out-af`, DTB `exynos2200-r0s-camera-af` (= the daily
`exynos2200-r0s-modem` + the two actuators). Vendor:
`CAM/sensor/module_framework/actuator/is-actuator-ak737x.{c,h}`,
`CAM/vendor/mcd/is-ois-mcu.c`, `CAM/is-i2c-config.c`.

### C6.1 Hardware and power (stock dtbo7, dtbo4-7 identical)

| | Wide | Tele |
|---|---|---|
| Actuator | AK737x @0x0C on hsi2c_14 (USI07 PERIC1, SPI 680) | AK737x @0x0F on hsi2c_6 (USI03 PERIC2, SPI 710) |
| Product ID (reg 0xF3) | 0x0E (AK7374) or 0x13 (AK7377) or 0x00 | same |
| EEPROM on the bus | 0x50, 32 KiB | 0x52, 16 KiB |
| AF rails (power_seq) | VDDAF_3.2V_CAM = S2MPB02 LDO13 3.2 V, VDDAF_2.8V_SUB = **S2MPS26 LDO18** 2.8 V (ACPM) | same two (shared, SHARED_PIN4/5) |
| Bus pull-ups (read_rom) | VDDIO_1.8V_CAM (LDO7) | VDDIO_1.8V_SUB (LDO6) |
| GPIO enables | none | none |

- Stock waits `actuator_i2c_delay` 10 ms after VDDAF_3.2V before the
  first actuator access.
- **OIS MCU not needed.** `ois_mcu` has `mcu_ctrl_actuator = <0 1>`
  (tele by the MCU), but that only takes effect with
  `USE_TELE_OIS_AF_COMMON_INTERFACE`, which r0s's `rsv_v01` config does not
  define: stock drives both actuators from the AP over I2C
  (is-device-sensor_v2.c:2176, is-ois-mcu.c:4131). OIS rails (LDO10, LDO11,
  S2MPS26 LDO14) left off; the lens floats without OIS but focuses.
- S2MPS26: our ACPM regulator driver (`s2mps25-acpm-regulator.c`) had
  LDO17S/19S; LDO18S added (ctrl 0xED, 1.8 V + 25 mV, 2.8 V = sel 40,
  mode 3 = the full enable field).
- Stock's `on_i2c` also switches the actuator bus's pads (is_i2c_pin_control,
  refcounted per bus). Here they stay in the I2C function (open drain, the
  pull-ups on the module rails the lens driver powers as `vio`).

### C6.2 Register interface

`is-actuator-ak737x.c`: 12-bit position, 0x00 = pos >> 4, 0x01 = (pos &
0xf) << 4; CONT1 0x02: active 0x00, standby 0x40, sleep 0x20. Direction
INF_TO_MAC (0 = infinity end). Stock first position 2000 (0x7d0), 2 ms;
soft landing 640 then 64, 30 ms each. Mainline `ak7375.c`'s AK7375 chip
definition is the same layout: new compatible `asahi-kasei,ak7377` on it
(+ product ID logged), optional `vdd2-supply` for the second AF rail.

EEPROM AF calibration: `rom_af_cal_addr = <0x2d40 0x2d34 0x2d38 0x2d3c>`,
each an s32 little endian (is-sysfs.c `rear_afcal`). Read by the `afcal`
stage; candidates for the AF algorithm's `range` and a hyperfocal default.

### C6.3 libcamera

Our libcamera 0.7.2 patches already have a contrast AF in the soft IPA
(0005, 0007, 0024-0026, 0035, 0040; 0057 enables it for the Pixel 9a's
main camera) and the simple pipeline drives the sensor's `focusLens()`
(found through the ancillary link that `lens-focus` creates). What is
missing is only the `Af:` block in `s5kgn3.yaml` and `s5k3k1.yaml` (both
say "No autofocus"):

    - Af:
        coarseSteps: 8
        fineSteps: 32
        # range: [ <infinity>, <macro> ]   once the EEPROM values are known

Recommendation: contrast AF (it exists and is tuned on two other Samsung
modules), not a fixed hyperfocal position. Fallback without libcamera
changes: the lens at rest (0) is the infinity end, so far scenes are
already nearly sharp once the actuator is powered.

### C6.4 Commits (camera/af on phone/daily2 525f9d410)

- `media: gs201-csis: count only enabled link errors in link_errors`
  (ERR_WRONG_CONFIG from the wide's PDAF VC 2 no longer counts)
- `media: i2c: ak7375: add the AK7377 and an optional second supply`
- `regulator: s2mps25-acpm: add S2MPS26 LDO18S, the cameras' AF supply`
- `arm64: dts: exynos2200-r0s: add a board with the rear cameras' focus actuators`

### C6.5 Build and test

`7.3.0-rc6-omamobile-push1-g76068428d637` (camera/af at 76068428d), DTB
`out-af/arch/arm64/boot/dts/exynos/exynos2200-r0s-camera-af.dtb`, modules
`out-af/modules-7.3.0-rc6-omamobile-push1-g76068428d637.tar.zst`.
checkpatch, W=1, dt_binding_check and CHECK_DTBS clean. Tests:
`tests/camera-c3.sh` stages `afcal` and `focus` (SENSOR=wide|tele), see its
header. Not run on the phone yet.

### C6.6 First AF run and the fix (2026-12-06, g76068428d637)

Logs: `~/android/reference/r0s-camera/af-*.log`, `af2-*.log`.

- The sensor's subdev waits for its lens (lens-focus): with ak7375
  blacklisted the graph had no subdevs. The sensor stage now loads ak7375
  first when the DT has the lens.
- afcal (wide, while streaming): 0x2d40 2929, 0x2d34 975, 0x2d38 1475,
  0x2d3c 1295. The EEPROM answers on hsi2c_14, so bus and pull-ups work.
- ak7375 0-000c: the first write (control = active) was accepted, then
  the product ID read gave -ENXIO and three ramp writes -6 over ~60 ms;
  the sweep's later focus_absolute writes did not fail. The sweep's frames
  were all at the black level (mean 16.0): no conclusion about movement.
- Fix (4b95eef0d): the vendor's order for the AK7377 (standby, ID,
  position, active, then wait up to 200 ms for it to answer), with every
  supply's PMIC state and every access logged (vcm_debug), and
  stay_standby for diagnosis. New script stage `lens`.
- Build `7.3.0-rc6-omamobile-push1-g4b95eef0d269`.

### C6.7 AF result (2026-12-06, g4b95eef0d269)

- Wide (ak7375 0-000c): AF works; all moves return 0, sharpness ratio
  1.34 over the sweep. Rear rotation 270 (bfc7e3c24, c3/c4/c5; front 90).
- Tele (ak7375 9-000f): "standby: 0 ... product ID 0x00 (-6)",
  "position 0 in standby: -6", "VCM not answering (-6)". See C7.

## C7: more modes (camera/modes)

Written 2026-12-06. Branch `camera/modes` from `camera/af` bfc7e3c24,
worktree `~/omamobile-kernel/wt/camera-modes`, out
`~/omamobile-kernel/out-modes`, DTB `exynos2200-r0s-camera-af` (unchanged).

### C7.1 Wide 4080x3060 (12.5 MP binned)

| Setfile | Size | Msps (0x0310) | LLP | FLL | fps | Note |
|---|---|---|---|---|---|---|
| 18 2040x1532_30fps | 2040x1532 | 2585.6 (0xca) | 0x23c0 | 0x1b50 | 30 | preview, proven |
| 5 4080x3060_60fps_R10 | 4080x3060 binned 2x2 | 3315.2 (0x103) | 0x1560 | 0x16d4 | 60 | stock photo mode |
| 30 4080x3060_30fps_CROP_R10 | 4080x3060 centre crop, full res | 2585.6 (0xca) | 0x2ac0 | 0x16d0 | 30 | 2x zoom crop |
| 0 8160x6120_27fps | 8160x6120 remosaic | 3046.4 (full10b) | 0x2ac0 | 0x1960 | 27 | 50 MP |

All modes: pclk 1920 MHz. The new mode = setfile 5 with setfile 30's line
(0x0342 = 0x2ac0) and 0x0310 = 0xca, FLL 0x16d4: 30.0 fps, 4080 px per
5.7 us (~715 Mpx/s, as the ultrawide's proven 730), 40.8 kbit per line in
2.3 us of the 2585.6 Msps link. `binned_fast=1`: the vendor's 0x1560 line
at 3315.2 Msps, FLL doubled for 30 fps: 1.43 Gpx/s per line (2x proven).
Limits (attr[5]): integration 4 .. FLL-0x24 step 2; again <= 0x800,
dgain <= 0xc00. WDMA: 5100 bytes/line -> stride 5120 (64-byte aligned),
15.7 MB/frame; CMA 384 MB (355 MB free). LRTE and descrambling as the
preview mode (every GN3 mode has LRTE; scramble is per link).

### C7.2 Ultrawide 4032x3024: deferred

The 2LA's full modes (1446.4 Msps) send LRTE delimiters, its binned mode
does not; gs201-csis takes EPD from the link's DT property, not per mode.
Needed: per-mode LRTE (the CSIS asking the sensor at stream-on, e.g. a
frame-descriptor flag or a private control), or a test that EPD-on also
receives the binned mode. Manual test possible with
`gs201_csis lrte_config=0xffff7fff` once the mode exists.

### C7.3 Tele AF NACK

Both modules' AK7377 fail only the product ID read (write + repeated-start
read, -ENXIO); every write passes. The tele's position write right after
the failed read failed too. Now: no ID read unless `ak7375 read_id=1`,
power-up writes retried 4x 5 ms apart.

### C7.4 50 MP full resolution (assessment)

- The GN3 remosaics on the sensor: `sensor_gn3_cis_mode_change()` writes
  0x2000eb60 = 0x0200 ("Remosaic on - Bayer Pattern") for every mode but
  EX_AI_REMOSAIC (0x0000, tetra out for the ISP's AI remosaic). So setfile
  0 (8160x6120_27fps) gives regular Bayer directly, our tail already
  writes 0x0200.
- Quality needs the EEPROM crosstalk (XTC) calibration written to the
  sensor (`sensor_gn3_cis_set_cal()`: rom_xtc_cal_data_addr_list
  0x3000-0x4499 burst-written; PDXTC 0x0D0B, GGC 0x0D0A, NonaXTC 0x0B00)
  and the golden calibration table (214 writes). Without them expect
  remosaic artefacts (maze/colour noise).
- Rate: 3046.4 Msps (above the proven 2585.6). With LLP 0x2ac0 a line is
  81.6 kbit per 5.7 us = 14.3 Gbps; 2585.6 Msps C-PHY carries ~17.7 Gbps,
  so 8160x6120 at 0xca and ~27 fps may also fit (80 % of the link) -
  untested. 8160 px per 5.7 us = 1.43 Gpx/s into the CSIS (as binned_fast).
- Buffers: stride 10240, 62.7 MB a frame; soft ISP several seconds.
- Effort: ~2-3 days (table, XTC/golden cal from the EEPROM via the at24 or
  the driver, the rate/throughput tests, libcamera still config).

### C7.5 Build

`7.3.0-rc6-omamobile-push1-g35c396ab016b` (camera/modes at 35c396ab0: the
ak7375 tele fix d97af6391 and the s5kgn3 4080x3060 mode), DTB
`out-modes/arch/arm64/boot/dts/exynos/exynos2200-r0s-camera-af.dtb`, modules
`out-modes/modules-7.3.0-rc6-omamobile-push1-g35c396ab016b.tar.zst`.
W=1 and checkpatch clean. Not run on the phone yet.

### C7.6 12.5 MP results (2026-12-06, g35c396ab016b, now the daily)

Logs: `~/android/reference/r0s-camera/m12-*.log`, `m12b-*.log`. MODE=12mp:
"C-PHY 2585 Msps", "link 2 on: 4080x3060", 66 FS/FE in 2 s, link_errors
0; colour bars right at 4080x3060, stride 5120, 99 % written. libcamera
`cam -c 3 -s role=still,width=4080,height=3060 --capture=3`: 30 fps,
50135040-byte buffers, 37 MB PPMs, no WDMA errors. The script's lens load
missed (`camera-lens@0c` searched; fixed to `camera-lens@c`).

## C8: wide 50 MP (camera/50mp)

Written 2026-12-06. Branch `camera/50mp` from `camera/modes` 35c396ab0,
worktree `~/omamobile-kernel/wt/camera-50mp`, out
`~/omamobile-kernel/out-50mp`, DTB `exynos2200-r0s-camera-af`.

- Mode: setfile 0 `8160x6120_27fps` (no binning, 0x0900 = 0x0011),
  remosaic to Bayer on the sensor (0x2000eb60 = 0x0200, the mode tail),
  0x2ac0 line at 2585.6 Msps (0x0310 = 0xca; `full_fast=1`: 0xee,
  3046.4 Msps), FLL 0x2db0 = 15.0 fps by default (VBLANK down to the
  table's 0x1960, 27 fps). Line: 81.6 kbit in 5.7 us = 14.3 Gbps of the
  link's ~17.7 (81 %); 8160 px per 5.7 us = 1.43 Gpx/s into the CSIS
  (twice the proven 715-730). attr[0]: integration 8 .. FLL-0x48 step 1,
  analogue gain <= 0x200 (the controls follow the mode).
- Calibration, as `sensor_gn3_cis_set_global_setting_internal()` (here
  only for this mode): pre-XTC (stream off, 5 ms, 0x2000da60.., 0x6004 =
  1 auto-increment, indirect 0x20028320), the EEPROM's 0x3000-0x4499
  (5274 bytes, big-endian words as stored) as one I2C burst to 0x6f12,
  post-XTC (0x6004 = 0, 0xfe4a = 0xa1), then the 214-write golden table.
  The EEPROM (hsi2c_14 @0x50, `samsung,cal-eeprom`) is read once, while
  the sensor is powered (its VDDIO_1.8V_CAM pulls the bus up).
- WB gains for the remosaic (0x0d82/84/86, 1024 = 1x): V4L2 red/blue
  balance, default unity, written only in this mode.
- Buffers: stride 10240, 62.7 MB a raw frame. CMA 384 MB (355 free):
  v4l2-ctl's 4 buffers = 251 MB fit. libcamera's simple pipeline queues 4
  raw buffers (251 MB) and the soft ISP allocates its 4 output buffers
  (8160x6144 XRGB, ~200 MB each) from the CMA dma-heap it prefers
  (software_isp.cpp: CmaHeap | SystemHeap | UDmaBuf): ~1 GB, so a
  full-size libcamera capture fails on allocation with today's CMA. Fix in
  userspace: the soft ISP's output from the system heap (it needs no
  contiguous memory; the GPU imports it), or a larger CMA (`cma=` in the
  bootargs; it has to stay below 4 GiB for the WDMA).

### C8.1 Build

- camera/50mp (585836e85 on camera/modes): `7.3.0-rc6-omamobile-push1-g585836e8594b`,
  DTB `out-50mp/arch/arm64/boot/dts/exynos/exynos2200-r0s-camera-af.dtb`,
  modules `out-50mp/modules-7.3.0-rc6-omamobile-push1-g585836e8594b.tar.zst`.
- camera/50mp-clean (2e943cfd0 = r0s/clean 1e4fc1f96 + the two commits,
  cherry-picked without conflicts; s5kgn3.c, its binding and the
  camera-af dtsi identical to camera/50mp): build into `out-50mp-clean`
  interrupted (host low on memory) after the kernel step started.
