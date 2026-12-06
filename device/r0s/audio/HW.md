<!-- SPDX-License-Identifier: MIT -->
# Audio on the Galaxy S22 (r0s): hardware facts

Status: research, 2026-12-04. Companion to [SPEC.md](SPEC.md) and
[PLAN.md](PLAN.md). Read-only facts; nothing here was measured on the phone.

Sources, abbreviated below:

- **DT**: the stock SoC device tree, decompiled,
  `~/android/factory/r0s/ap/dts/base0.dts` (`DT:<line>`); board overlay
  `dtbo7.dts` (`DTBO7:<line>`).
- **V**: the Samsung vendor kernel for s5e9925,
  `~/omamobile-kernel/vendor-s5e9925`. `abox/` = `sound/soc/samsung/abox/`;
  `cal-if/` = `drivers/soc/samsung/cal-if/`. `samsung-iommu.c` is
  `drivers/iommu/samsung-iommu.c` of the same tree (fetched single file).
- **VND**: the stock vendor partition, `/mnt/r0s-vendor` (`etc/mixer_paths.xml`
  as `MP:<line>`, `firmware/`).
- **ML**: our kernel, `~/omamobile-kernel/wt/integration` (branch `gpu/integration`).

Every fact carries its source. **Inferred** marks what is reasoned, not read.
The stock board config is ABOX `CONFIG_SND_SOC_SAMSUNG_ABOX_VERSION=0x40001`,
`CONFIG_SND_SOC_SAMSUNG_ABOX_V4=y` (V `arch/arm64/configs/s5e9925_defconfig:4725-4727`),
so `abox_soc.h:52-55` includes `abox_soc_4.h` and every `#if (ABOX_SOC_VERSION(4,0,0) <
CONFIG_…)` in it takes the 4.0.1 branch. SLIF is version 0x10102 (`:4740`).

## 1. Topology

```
 RDMA0 ─▶ SPUS FC0 ─▶ SIFS0 ─▶ ROUTE UAIF1_SPK ─▶ UAIF1 (TDM, 4×32 bit, 48 kHz, ABOX master)
                                                    │ gpb1-0..3
                                    ┌───────────────┴────────────────┐
                              CS35L41 @0x41 "rcv" (left)       CS35L41 @0x40 "bot" (right)
                              earpiece / top speaker           bottom loudspeaker
 DMIC1..3 ─PDM─▶ VTS pads gpv0-0..5 ─▶ SLIF dmic_aud0..2 ─▶ Serial LIF ─▶ UAIF6 (TDM, SLIF master)
          ─▶ ROUTE NSRCx ─▶ SPUM ─▶ SIFMx ─▶ WDMA0 ─▶ DRAM
```

There is no analog codec; the two amplifiers are the only codecs on the
card (`samsung,codec = <&cs35l41_l>, <&cs35l41_r>`, DTBO7 card node). Stock
board connections are listed in `MP:4-11` ("UAIF1 - Speaker/RCV AMP",
"UAIF6 - DMIC through Serial LIF").

## 2. Power domain `pd_aud` (and `pd_vts`)

`PMU.h` below is V `cal-if/s5e9925/pmucal/flexpmu_cal_local_s5e9925.h`;
`MLPD` is ML `drivers/pmdomain/samsung/exynos-pm-domains.c`.

### 2.1 Stock nodes

| Property | `pd_aud` (DT:12069-12079) | `pd_vts` (DT:12277-12287) |
|---|---|---|
| reg | 0x15861880, 0x20 (AUD_CONFIGURATION / AUD_STATUS 0x15861884) | 0x15863080, 0x20 (VTS_CONFIGURATION / STATUS 0x15863084) |
| cal_id | 0xb1380000 (pmucal PD 0 = PD_AUD, `PMU.h:2738`) | 0xb1380017 (PD 23 = PD_VTS, `PMU.h:2761`) |
| need_smc | **0x18d10204** = D_TZPC_AUD 0x18d10000 + 0x204 (same pattern as HSI1 0x11210204, G3D 0x16c10204; the TZPC name is **inferred**, CMU_AUD has a D_TZPC_AUD PCLK gate at 0x18c02098) | **0x15322000**: does *not* follow the +0x204 pattern; 0x15320000 is GPIO_VTS (`pinctrl_vts`). Owner **unknown** |
| cmu_id | 0x18c00000 (CMU_AUD) | 0x15300000 (CMU_VTS) |
| power-down-ok | 1 (`!abox_is_on()`) | 2 (`!vts_is_on()`) (V `exynos-pd/exynos-pd.c:280-324`) |
| parent, pd-boot-on | none, none | none, none |
| users | `sysmmu_d_aud`, `abox`, `vts_s_lif` (SLIF), `devfreq_aud` | `vts` |

There is no parent link or ordering between the two (V `exynos-pd.c:496-515`),
but SLIF (in `pd_aud`) gets its DMIC clocks from CMU_VTS (in `pd_vts`):
**capture needs both domains, playback only `pd_aud`.** GPIO_VTS (the PDM
pads) is probably inside `pd_vts` too (its QCH register is in `vts_save`,
`PMU.h:2354-2442`; **inferred**); ML's `cmu_vts` and `pinctrl_vts`
(`exynos2200.dtsi:1948-1958`) have no `power-domains`.

### 2.2 Vendor sequences (EVT1; no chip-revision variant for AUD/VTS, `cal_data.c:235-249`)

Order (V `pmucal/pmucal_local.c:18-175`): **on** = `on` list → TZPC restore
SMC → `cmu_init` on the first power-on, else restore of the `save` list.
**off** = save list → TZPC save SMC → `off` list.

- `aud_on` (`PMU.h:45-48`): AUD_CONFIGURATION 0x15861880 bit 0 = 1; wait
  AUD_STATUS 0x15861884 bit 0 == 1.
- `aud_off` (`PMU.h:275-281`): MUX_CLK_AUD_UAIF6 0x18c01038 [1:0] = 0 (OSC);
  CMU_AUD CONTROLLER_OPTION 0x18c00800 bit 24 = 0; PLL_CON0_PLL_AUD 0x18c00100
  bit 4 = 0 (PLL_AUD mux to OSC); 0x15861880 bit 0 = 0; wait 0x15861884 bit 0 == 0.
- `aud_cmu_init` (`PMU.h:3-43`), first power-on:
  1. PMU SPARE_CTRL 0x15863c14: atomic set 0x6 (set alias `reg | 0xc000`),
     then wait bit 6 == 0 (200 ms). A PMU handshake shared with another
     master (**inferred**).
  2. CMU_AUD muxes: DSIF 0x1008 = 2, PCMC 0x1010 = 0, SCLK 0x1014 = 1
     (AUDIF0_USER), SERIAL_LIF 0x1018 = 1, SERIAL_LIF_CORE 0x101c = 0,
     UAIF0..6 0x1020-0x1038 = 2 (AUDIF1_USER, the 44.1 kHz family).
  3. Dividers: HSI0_NOC 0x1800 = 7, CPU_ACP 0x1804 = 1, MCLK 0x1808 = 0,
     CNT 0x1810 = 0, DSIF 0x1824 = 2, PCMC 0x1830 = 0, SERIAL_LIF 0x1838 = 0,
     SERIAL_LIF_CORE 0x183c = 8, UAIF0..6 0x1840-0x1858 = 2.
  4. USER muxes (PLL_CON0 bit 4): AUDIF0 0x600 = 1, AUDIF1 0x610 = 1,
     RCO 0x660 = 1, CP_PCMC 0x670 = 0, VTS DMIC0/1 0x640/0x650 = 0.
  5. CONTROLLER_OPTION 0x800 [31:24] = 0xf1 (= mainline's
     `CMU_OPT_GLOBAL_EN_AUTO_GATING`), HCHGEN 0x850 bit 0 = 1.
  6. SYSREG_AUD 0x18c10104 = 0xffffffff (bus DRCG enable), 0x18c10108 bit 0 = 0.
- `aud_save` (`PMU.h:50-269`): PLL_AUD, all CMU_AUD MUX/DIV/USER registers,
  QCH_CON 0x3000-0x317c, MEMPG 0x3018-0x3064, CONTROLLER_OPTION, SYSREG
  0x104/0x108. ML's arm64 CMU code does the same for a CMU node that has
  `power-domains` (runtime-PM save/restore of `clk_regs`).
- `vts_on`/`vts_off` (`PMU.h:2349-2352, 2448-2452`): 0x15863080 bit 0, wait
  0x15863084; off first clears CMU_VTS CONTROLLER_OPTION 0x15300800 bit 24.
  `vts_cmu_init` (`PMU.h:2329-2347`): CMU_VTS DMIC1 mux 0x1000 = 0, NOC mux
  0x1004 = 0, DMIC_PAD 0x100c = 1, DIV DMIC0 0x1800 = 1, DMIC1 0x1804 = 7,
  CPU 0x1808 = 0, DMIC_IF 0x1814 = 3, DMIC_IF_DIV2 0x1818 = 1, NOC 0x181c = 0,
  SERIAL_LIF 0x1820 = 0, SERIAL_LIF_CORE 0x1824 = 7, USER muxes
  0x600/0x610/0x620 bit 4 = 1, OPTION 0x800 = 0xf1<<24, SYSREG_VTS
  0x15310104 = 0xffffffff, 0x15310108 bit 0 = 0.

### 2.3 TZPC and S2MPU calls (as HSI1)

V `exynos-pd/exynos-pd_el3.c:19-47`, `exynos-s2mpu.c:656-692, 769-781`:

1. After power-on: `SMC 0x82000410 (1, 0x18d10204, 2)`; the S2MPU domain
   number is returned in **`res.a1`** (not in the DT).
2. If bit *id* is set in the bitmap from `HVC 0xc6000109`:
   `HVC 0xc6000108 (1 = restore, id)`.
3. Before power-off: `SMC 0x82000410 (0, 0x18d10204, 2)`, `HVC 0xc6000108 (0, id)`.

MLPD already implements this for HSI1 and G3D:
`exynos_pd_access_controller_power_id()` (`:273-291`), `exynos_pd_s2mpu()`
(`:305-330`, logs "S2MPU: domain number"), `exynos_pd_power_seq()`
(`:478-551`), `exynos_pd_run_ops()` (`:729`, WRITE/WAIT/COND_WRITE/
SET_ATOMIC/DELAY, used by G3D). **`aud_cmu_init` cannot use the HSI1
`on_seq` path** (`exynos_pd_run_seq()` writes only CMU/SYSREG regmaps),
because of the PMU atomic set and wait in step 1; use the G3D-style ops.
The AUD domain id is expected to be 0 if EL3 numbers domains in the order of
the `exynos-bcmdbg` `pd-name` list (DT:16539, with `pd_trex` dropped, which
gives the observed HSI1 = 11; **inferred**, the G3D id in an existing log
should read 6 if so). The S2MPU instance for ABOX DMA is "AUD" (§6.2).

## 3. ABOX SFR map for the DSP-less path (v4.0.1)

### 3.1 The ABOX node (DT:5314-5343)

| Property | Stock value | Meaning |
|---|---|---|
| reg `sfr` | 0x18c50000, 0x40000 | ABOX registers; offsets below are from here |
| reg `sysreg` | 0x18c10000, 0x10000 | SYSREG_AUD |
| reg `sram` | 0x02100000, 0x40000 | DSP SRAM (firmware only) |
| reg `timer` | 0x18ce0000, 0x10000 | ABOX timer (firmware time base) |
| reg `mailbox_apm`, `cmu_top` | 0x14c90000, 0x1a320000 | only mapped into the DSP's IOMMU (`abox.c:4046-4054`) |
| iommus | `<&sysmmu_d_aud>` | §6 |
| memory-region | `abox_rmem` = 0x8_8d800000, 0x2800000 (DT:32-35) | DSP DRAM firmware area; above 4 GiB. ML already reserves it (`exynos2200-r0s.dts:292`) |
| power-domains | `<&pd_aud>` | §2 |
| clocks / names | 0x8ab `pll`, 0x8aa `pll1`, 0x8a0 `audif`, 0xe2 `bus`, 0xe3 `cnt`, 0xd3 `sclk`, 0xdb `cp_pcmc`, 0xd2 `aud_pcmc` | §5 |
| samsung,quirks | "try to asrc off", "silent reset" | silent reset = PMU 0x188c bit 2 (§4) |
| samsung,sys_acp_con | `<0x404 0x10000>` | SYSREG_AUD 0x404 bit 16, ACP AINACT (§4) |
| samsung,uaif-max-div | 0x200 | UAIF BCLK divider limit |
| samsung,pm-qos-aud | 1209600 … 200000 (kHz) | ABOX CPU DVFS levels (firmware only) |
| samsung,abox-gic | `<&abox_gic>` | §3.8 |

DSP cores (DT:5345-5392): `abox-core@18c55000/080/100`, type CA32,
`samsung,pmu_power` = PMU 0x36c0 / 0x3700 / 0x3880 bit 0, standby bits in
SYSREG_AUD 0x400. Firmware children only on core 0: `calliope_sram.bin`
(`samsung,fw-signed`, fw-id 0) and `calliope_dram.bin`.

### 3.2 Block offsets (V `abox/abox_soc_4.h`)

| Block | Offset | Stride | Lines |
|---|---|---|---|
| IP_INDEX / VERSION | 0x0000 / 0x0004 (VERSION bits 31:8) | | 18-19, 43-45 |
| SYSPOWER_CTRL / STATUS | 0x0010 / 0x0014 | | 20-21, 46-56 |
| SYSTEM_CONFIG0/1, REMAP_MASK/ADDR | 0x0020-0x002c | | 22-25 |
| DYN_CLOCK_OFF 0..2 | 0x0030-0x0038 | | 26-28 |
| QCHANNEL_DISABLE | 0x0048 (one bit per Q-channel) | | 29, 62-66 |
| TICK_DIV_RATIO / TICK_GEN | 0x0050 / 0x0054 | | 30-31 |
| ROUTE_CTRL0..6, ROUTE_CTRL_CONNECT, ROUTE_UDMA_SIFM | 0x0060-0x00b0 | | 32-40 |
| SPUS_CTRL (FC0-5, SIFS_SEL0/1, MIXP_FORMAT, SIFS_CH_CTRL, FLUSH, ASRC_ID, SIFS_CH_SEL, SIFS_CNT0-6, LATENCY_CTRL0-3) | 0x0200-0x02dc | | 117-146 |
| SPUS_SBANK (RDMA, ASRC, MIXP, …) | 0x0300-0x03d0 | 4 | 298-317 |
| SPUM_CTRL (FC0-5, SIFS_SEL, TUNE_SEL, FLUSH, SIFM_CH_CTRL, ASRC_ID, SIFM_CH_SEL) | 0x0400-0x0498 | | 321-338 |
| SPUM_SBANK (NSRC, ASRC, …) | 0x0500-0x05d0 | 4 | 404-420 |
| TIMER | 0x0600 | 0x20 | 1792-1793 |
| UAIF0..6 | 0x0c00 | **0x20** (4.0.1; 0x10 on 4.0.0) | 435-440 |
| DSIF | 0x0de0 (4.0.1; 0x0cf0 on 4.0.0) | | 569-575 |
| SPDYIF | 0x0e00 | | 595 |
| RDMA0..11 | 0x1000 | 0x100 | 602-619 |
| SPUS ASRC | 0x2000 | 0x100 | 647-656 |
| WDMA0..11 (+ DUAL at +0x80) | 0x3000 | 0x100 | 659-683 |
| SPUM ASRC | 0x4000 | 0x100 | 837-848 |
| CA32 core GPRs / status | 0x5000 / 0x5200 | 0x80 | 925-945 |
| WDMA_DEBUG | 0x6000 (4.0.1; 0x3800 on 4.0.0) | 0x100 | 704-720 |
| SIDETONE | 0xb000 | | 985-1018 |
| UDMA | 0xc000-0xcd00 | | 1111-1192 |
| ATUNE | 0x30000 | | 1206 |

**Cross-check against the stock DT:** `abox-uaif@18c50c20` (UAIF1),
`@18c50cc0` (UAIF6), `abox-dsif@18c50de0`, `abox-rdma@18c51000`,
`abox-wdma@18c53000`, `abox-dual@18c53080`, `abox-ddma@18c56000` (DT:5394-5988)
all match the 4.0.1 branch and not the 4.0.0 one. **[V]**

### 3.3 RDMA / WDMA registers (per DMA, base + 0x100·n)

| Off | RDMA name | Fields (`abox_soc_4.h:620-834`) |
|---|---|---|
| 0x00 | CTRL0 | AXCACHE 31:28, AXUSER 27:25, SYNC_MODE 24, BURST_LEN 22:19, FUNC 18:16 (0 normal, 1 pending), AUTO_FADE_IN 15, PACKED 14, FORMAT 12:8 (`((width/8-1)<<3)|(ch-1)`, `abox.h:599-602`), BUF_TYPE 4, DUMMY_START 1, ENABLE 0 |
| 0x04 | BUF_CTRL | BUF_UPDATE / RESTART bit 0 |
| 0x08 | BUF_STR | bits 31:4 (32-bit bus address, 16-byte aligned) |
| 0x0c | BUF_END | bits 31:4 |
| 0x10 | BUF_OFFSET | bits 15:4: period size in bytes |
| 0x14 | STR_POINT | bits 31:4: start pointer |
| 0x18/0x1c | VOL_FACTOR / VOL_CHANGE | 23:0 |
| 0x20 | SBANK_LIMIT | 13:4 |
| 0x24 | BIT_CTRL | DST_BIT_WIDTH 17:16, DITHER_TYPE 1:0 |
| 0x2c | RAW_CNT (RDMA) | 15:0 |
| 0x30 | STATUS | PROGRESS 31, BUF_OFFSET_CNT 27:20 (period index), BUF_CNT 19:0 (bytes within period) |
| 0x38 | STATUS_ADD | current address 30:0 |

WDMA has the same layout (`:659-701`) plus a DUAL set at +0x80..+0xb8.

The AP-side programming of exactly these registers exists in V
`abox/abox_dma.c: abox_dma_hw_params` (BUF_STR = iova, BUF_END = iova +
buffer bytes, BUF_OFFSET = period bytes, STR_POINT = iova, CTRL WIDTH/PACKED/
CHANNELS; `:364-411`) and `abox_dma_trigger` (CTRL ENABLE, FUNC; `:477-523`),
used on stock for the DBG/DUAL/UDMA DMAs. The normal RDMA front end instead
hands buffer setup to the firmware (`abox_rdma.c:1522-1544`, IPC
`PCM_SET_BUFFER`, `PCM_PLTDAI_HW_PARAMS`) and only sets BURST_LEN itself
(`:1517-1521`, 4, or 1 for small SBANK/sync mode). The pointer is computed by
the AP from `RDMA_STATUS` (`abox_rdma.c:1692-1705`).

### 3.4 SPUS (playback router) and routing

- `SPUS_CTRL_FC_SRC(n)` = 16 bits per RDMA *n* in FC0..FC5 (`:148-177`,
  helper `:280-281`): OUT 4:1 selects the SIFS (`SPUS_OUT(x) = x ? x<<1 : 1`,
  `abox_cmpnt.c:5168-5176`: SIFS0 = 0x1, SIFS*k* = 2k), IN 6:5, ASRC bit 0,
  MIXP bit 1, BQF/USG/DRC/DSG enables bits 7-10.
- `SPUS_CTRL_SIFS_OUT_SEL(k)` (k ≥ 1) in SIFS_SEL0/1, 8 bits each
  (`:178-183`, `:284-285`): which RDMA feeds mux SIFS*k*. SIFS0 is the mixer
  (MIXP) and needs no select.
- `SPUS_CTRL_MIXP_FORMAT` (0x260): MIXP 4:0, STMIX 20:16, same format code
  as the DMAs (`:200-206`). AP-written on stock (`abox_cmpnt.c:444-455`).
- `SPUS_CTRL_SIFS_CH_CTRL` (0x264/0x268): channel count per SIFS with enable
  bit 3 (`:207-215`); AP-written (`abox_cmpnt.c:601-607`).
- `SPUS_CTRL_SIFS_CNT0..6` (0x2a0-0x2b8): 24-bit "cnt_val" per SIFS
  (`:251-256`). The AP writes 0 to it at every UAIF playback `hw_params`
  (`abox_if.c:585-586` → `abox_cmpnt.c:7530-7551`). Its exact role (a sample
  counter the firmware reads) is **inferred**.
- `ROUTE_CTRL0` (0x60): `ROUTE_UAIF_SPK(u)` 4 bits per UAIF at 8·u
  (`:67-73`, `:106-107`): source of UAIF *u*'s speaker data, value *k*+1 for
  SIFS*k* (errata code `abox.c:3228`; mixer `MP:472-474` "ABOX UAIF1 SPK" =
  "SIFS0").
- `ROUTE_CTRL3..5`: `ROUTE_NSRC(n)` 8 bits per NSRC (`:81-85`, `:109-110`):
  capture source; stock routes NSRC1/2/4/5 from UAIF6 (`MP:673-690`).
  `ROUTE_CTRL6`: SPUSM/SPUST (`:86-92`). SPUM FC per NSRC (`:341-`), SIFM
  channel control `SPUM_CTRL_SIFM_CH_CTRL0-2`.
- All these routing registers are regmap-backed DAPM enums or mixers written
  by the AP in the vendor driver (`abox_cmpnt.c:1819-2000`, `:5107-5345`).
  Only the *rate* and *format* of SIFS/SIFM are also sent to the firmware
  (`abox_cmpnt.c: rate_put_ipc :366-392, format_put_ipc :408-474`, IPC
  `IPC_ABOX_CONFIG`). **Inferred:** the firmware uses those for ASRC and
  its own processing; with ASRC off nothing in the hardware path is known to
  depend on them. This is the main unknown A2 resolves.
- Stock default "SPUS ASRC*n*" = 0 (ASRC off) for all RDMAs (`MP:85-96`).

### 3.5 UAIF (`abox_soc_4.h:434-566`, driver `abox_if.c`, no IPC)

| Reg | Off | Fields |
|---|---|---|
| CTRL0 | +0x00 | START_FIFO_DIFF_MIC 31:28, _SPK 27:24, START_FIFO_SIZE_MIC 23:20, _SPK 19:16, MIC_FUNC 15:13, MIC_AUTO_FADE_IN 12, SPK_FUNC 11:9, SPK_AUTO_FADE_IN 8, DATA_MODE 4, IRQ_MODE 3, MODE 2 (1 = ABOX master), MIC_ENABLE 1, SPK_ENABLE 0 |
| CTRL1 | +0x04 | BCLK_POLARITY_S 29, FORMAT 28:24, BCLK_POLARITY 23, WS_MODE 22 (0 I2S, 1 DSP_A), WS_POLAR 21, SLOT_MAX 20:18, SBIT_MAX 17:12, VALID_STR 11:6, VALID_END 5:0 |
| CTRL2 | +0x08 | REAL_I2S_MODE 28, MIC/SPK_DUMMY 25/24, CK_VALID_MIC 20, VALID_STR/END_MIC, FILTER_CNT (4.0.1 only) |
| SPK/MIC_VOL_FACTOR/CHANGE | +0x0c-+0x18 | 4.0.1 only |
| STATUS | +0x1c | ERROR_OF_MIC 1, ERROR_OF_SPK 0 (4.0.1; +0x0c on 4.0.0) |

Driver behaviour to copy (`abox_if.c`):
- `set_fmt` (`:392-460`): DSP_A → WS_MODE 1; NB_NF → BCLK_POLARITY 1,
  WS_POLAR 0; CBS_CFS (ABOX master) → MODE 1.
- `hw_params` (`:499-589`): mux rate = `clk_get_rate(audif)` and BCLK =
  rate × channels × width via `clk_set_rate` on the UAIF's `mux` and `bclk`
  clocks; SBIT_MAX = width-1; VALID_STR = VALID_END = width-1 for DSP_A;
  SLOT_MAX = channels-1; FORMAT = `abox_get_format(width, channels)`.
- `startup` enables the `bclk` and `bclk_gate` clocks (`:175-200`);
  `mute_stream` sets SPK_ENABLE / MIC_ENABLE, waiting 0.6-1 ms before a mute
  to drain the FIFO (`:620-645`).

Stock UAIF1 configuration: **48 kHz, 32-bit slots, 4 channels, "Extend
BCLK" on** (`MP:54-57`); link format `dsp_a`, ABOX clock master (DTBO7 uaif1
link has no `bitclock-master`). So BCLK = 48000 × 4 × 32 = 6.144 MHz.
**Derived** CTRL1 for that format: FORMAT 0x1b, BCLK_POLARITY 1, WS_MODE 1,
SLOT_MAX 3, SBIT_MAX 31, VALID_STR/END 31 → `0x1bcdf7df`; CTRL0 MODE 1,
SPK_ENABLE last. Stock UAIF6: 48 kHz, 16-bit, 4 channels (`MP:76-79`),
`dsp_a`, `bitclock-master`, `frame-master`, `bitclock-inversion` (SLIF is
master; DTBO7 uaif6 link).

### 3.6 Clock-domain and system bits the vendor touches around ABOX

- `ABOX_QCHANNEL_DISABLE` (0x48): on 4.0.1 the vendor disables the
  `ABOX_CCLK_ACP` Q-channel before the DSP goes down and re-enables it after
  (`abox.c:3298-3322, 3341-3345`).
- `abox_cleanup_dummy_start` (4.0.1): clears CTRL0.DUMMY_START of every RDMA
  and writes 0 to `SPUS_LATENCY_CTRL0` (`abox.c:3276-3286, 3341-3345`).
  A DSP-less driver should start from the same clean state.
- `ABOX_SYSPOWER_CTRL` (0x10, bit 0) / STATUS (0x14): not written by any
  AP path found; **inferred** firmware-owned "system power" handshake. A2
  reads it but does not write it unless the data path does not move.

### 3.7 The vendor's AP-only playback sequence (template for A2)

`abox.c:3173-3274`, `abox_cleanup_sifs_cnt_val()`, AP only, with the DSP
going down (called from `abox_early_cleanup` on 4.0.0 and from
`abox_cleanup` on 3.1.1). With r = RDMA11, u = UAIF5:

1. Mask RDMA11 BUF_EMPTY in the ABOX GIC.
2. `RDMA_BUF_STR` = IOVA_RDMA_BUFFER(r), `BUF_END` = +4 KiB, `BUF_OFFSET` =
   1 KiB, `STR_POINT` = start, `BIT_CTRL` = DST_BIT_WIDTH 1.
3. `SPUS_CTRL_MIXP_FORMAT` = 0x00090009 (16-bit stereo for MIXP and STMIX).
4. UAIF5 `CTRL1` = 0x0984f000, `CTRL0` = 0x01880015.
5. Per SIFS *i*: `SPUS_CTRL_FC_SRC(r)` OUT = SIFS *i*; `SIFS_OUT_SEL(i)` = r
   (i ≥ 1); `ROUTE_UAIF_SPK(5)` = i+1; `SIFS_CNT_VAL(i)` = all ones; then
   `RDMA_CTRL0` = 0xb0200901 and poll `RDMA_STATUS.PROGRESS` (100 ms
   timeout), clear `SIFS_CNT_VAL(i)`, `RDMA_CTRL0` = 0xb0200900 and poll
   PROGRESS clear.
6. UAIF5 `CTRL0` = 0x01880014 (SPK off); unmask the IRQ.

Decoded with the 4.0.1 field definitions above: `RDMA_CTRL0` 0xb0200901 =
AXCACHE 0xb, BURST_LEN 4, FORMAT 0x09 (16-bit stereo), ENABLE; UAIF `CTRL1`
0x0984f000 = FORMAT 0x09, BCLK_POLARITY 1, I2S, SLOT_MAX 1, SBIT_MAX 15;
`CTRL0` 0x01880015 = START_FIFO_DIFF_SPK 1, START_FIFO_SIZE_MIC/SPK 8,
DATA_MODE 1, MODE 1 (master), SPK_ENABLE. Every field it uses has the same
position in the 4.0.1 header; only the UAIF stride, CTRL2..STATUS, DSIF and
WDMA_DEBUG moved (§3.2, §3.5). **[V]**

**Why it is not compiled on 4.0.1:** `abox_early_cleanup` and
`abox_cleanup` select it only for `ABOX_SOC_VERSION(3,1,1)` and `(4,0,0)`;
for 4.0.1 they run the Q-channel and DUMMY_START cleanup instead
(`abox.c:3308-3347`). It is a workaround for a SIFS counter not resetting
("reset sifs%d_cnt_val"), so its absence on 4.0.1 means the bug was fixed,
not that the AP lost access. Whether the sequence actually moves data
on 4.0.1 hardware has not been shown by anyone: **A2 decides.**

### 3.8 ABOX GIC: how the AP takes DMA interrupts

- Node `abox-gic@18cf0000` (DT:5306-5312): `gicd` 0x18cf1000/0x1000, `gicc`
  0x18cf2000/0x1004, one line to the AP: **SPI 0x4a (74)**, level high in the
  DT, requested as `IRQF_TRIGGER_RISING` by the driver (`abox_gic.c:339`).
  The PMU wakeup source list names it "AUD_ABOX_GIC400" (DT:16397): a GIC-400
  in front of the three CA32 cores and the AP.
- IRQ numbers on 4.0.1 (`abox_soc_4.h:1848-…`): SGIs 0-15 are IPC; IRQ_CA32_0
  = 32; **RDMA*n* BUF_EMPTY = 52+n** (RDMA0 = 52), RDMA FADE_DONE 64-75,
  **WDMA*n* BUF_FULL = 76+n** (WDMA0 = 76), WDMA DUAL 88-99, then debug, fade
  and error IRQs.
- Taking an IRQ for the AP: `abox_dma_acquire_irq()` "Acquire IRQ from the
  firmware" = `abox_gic_target(irq, ABOX_GIC_AP)` (GICD_ITARGETSR byte, CPU
  interface 3 = AP: enum `ABOX_GIC_CORE0..2, AP, CP`) + `abox_gic_enable`
  (`abox_dma.c:112-124`, `abox_gic.c:148-184`). Handler reads GICC_IAR, EOIs
  (`abox_gic.c:249-283`). Init: GICC_PMR 0xff, GICD_CTLR 3, GICC_CTLR 3
  (`:293-302`).
- **The ABOX GIC is secure on this SoC.** `is_secure_gic()` returns true for
  every product id except two older Exynos (`abox_util.c:139-167`), so every
  GICD/GICC read and write goes through the secure monitor: `exynos_smc(SMC_CMD_REG,
  SMC_REG_ID_SFR_W(addr), value)` / `exynos_smc_readsfr()` (`abox_gic.c:30-130`).
  Only `abox_gicd_enable()` writes GICD_CTLR directly (`:285-291`). This is the
  same SFR SMC our port already uses to release the GPU's RSMU reset
  (`SMC_REG_ID_SFR_W = (1<<30) | (addr>>2)`, GPU HW.md §3).
- Consequence: interrupts are possible without the DSP, but only through the
  secure monitor's SFR whitelist (it accepts these addresses for the vendor
  driver). SPEC ADR-5 polls first.

## 4. DSP cores held off: what the AP touches and in which order

`abox_enable()` (`abox.c:3357-3435`), run from runtime resume after genpd has
switched `pd_aud` on:

1. `abox_silent_reset(false)`: PMU **0x188c** (ABOX_OPTION) = 0 (quirk
   "silent reset"; `abox.c:70-71, 2491-2515`).
2. `abox_control_acp(true)`: SYSREG_AUD 0x404 bit 16 (AINACT) cleared
   (`:2517-2532`, DT `sys_acp_con`).
3. GIC line enabled, ABOX WDT, CPU gear request (firmware QoS).
4. `clk_enable(cpu)`, `clk_enable(audif)`.
5. `abox_pad_retention(false)`: PMU **0x18a0** bit 11 (ABOX_PAD_NORMAL)
   set: releases the audio pads from retention (`:68-69, 2590-2595`).
   Without it the UAIF pins stay frozen after a domain power cycle
   (**inferred** from the name and the call order).
6. `abox_restore_register()`: `regcache_sync` of the ABOX SFR regmap
   (`:2617-2621`): **AP writes to the SFR block with the cores still off**.
7. On a cold start: `abox_gic_init_gic()` (GIC writes through SMC), firmware
   download into SRAM/DRAM.
8. Only then `abox_cpu_power(true)` = PMU 0x36c0/0x3700/0x3880 bit 0 per
   core (`abox_core.c:105-122`, DT `samsung,pmu_power`); cores have no
   separate `pmu_enable`, so power = run.

Off path `abox_disable()` (`:3437-3470`): IPC suspend, `abox_save_register`,
pad retention is left to the PMU, `abox_cleanup()` writes SFRs (DUMMY_START,
Q-channel) **after** the cores were told to suspend and before the domain
goes off.

**Conclusion [V]:** the SFR block, the ABOX GIC and SYSREG_AUD are written by
the AP while the cores are powered down, in every normal power-up. A
DSP-less driver runs steps 1, 2, 4, 5, 6 and never step 7's download or
step 8. The PMU writes in 1, 5 and 8 go through our `exynos-pmu` regmap
(AGENTS.md: never from user space).

## 5. CMU_AUD clocks

`NODE`/`SFR`/`QCH`/`VCLK` below are V `cal-if/s5e9925/cmucal/cmucal-{node,sfr,qch,vclk}.c`;
`MLCLK` is ML `drivers/clk/samsung/clk-exynos2200.c`.

### 5.1 Where the audio rates come from

- **PLL_AUD is not the audio-rate PLL.** It is a `pll_4311` type (CON3
  0x18c0010c: ENABLE 31, STABLE 29, M 25:16, P 13:8, S 2:0; CON8 0x18c00120
  fraction; `SFR:61-63`) fed by the 76.8 MHz AUD oscillator, with a rate
  table of 1550/1200/800/400 MHz (`NODE:5-10`) and it only feeds the ABOX
  CPU, NOC and `MUX_CLK_AUD_AUDIF` (`NODE:271, 317, 327`), all in the ACPM
  AUD DVFS domain (`VCLK:71-88`; ACPM domain 8). A DSP-less driver does not
  need it, but the bus clock `DIV_CLK_AUD_NOC` may sit behind it (§5.3).
- **Audio clocks come from CMU_TOP's shared PLLs.** Stock `pll` = 0x8ab
  `POUT_SHARED4_D1`, `pll1` = 0x8aa `POUT_SHARED3_D1`, `audif` = 0x8a0
  `DOUT_DIV_CLKCMU_AUD_AUDIF0` (TOP 0x1a3218c8) (V
  `include/dt-bindings/clock/s5e9925.h:218-229`). ABOX 4.0.1 expects
  `AUD_PLL_RATE_HZ_FOR_48000` = **663 552 000 Hz** and `_FOR_44100` =
  745 113 600 Hz (`abox_soc_4.h:1821-1822`); the driver only logs the PLL
  rate and never sets it (`abox.c:747-751`), so the bootloader (or ACPM)
  sets SHARED3/SHARED4 (**inferred**). 663.552 MHz ÷ 9 = **73.728 MHz** =
  the AUDIF clock (TOP `MUX_CLKCMU_AUD_AUDIF0` 0x1a32106c sel 3 = SHARED4_D1,
  ÷9); 745.1136 ÷ 11 = 67.7376 MHz for 44.1 kHz via AUDIF1. Read
  `fout_shared3_pll`/`fout_shared4_pll` from clk_summary on the phone: ML
  registers them as `pll_4311` (`MLCLK:1338-1351`), so the real fractional
  rate shows.
- Vendor rate logic: `abox_register_bclk_usage()` sets `audif` to
  384000 × 96 × 2 = 73.728 MHz (48 kHz family) (`abox.c:726-795`); a master
  UAIF sets its mux to the AUDIF rate and its divider to rate × ch × width
  (§3.5); a slave UAIF (UAIF6) sets both to 100 MHz (`UAIF_RATE_MUX_SLAVE`,
  `abox_soc_4.h:1827`) = the pad clock IOCLK_AUDIOCDCLK6. PCMC = 73.728 MHz
  (`abox.c:1996-1999`). SLIF sets its clocks to 73.728 MHz (§8).

### 5.2 CMU_TOP feeders

| Clock | Register | ML |
|---|---|---|
| MUX_CLKCMU_AUD_AUDIF0 / AUDIF1 [2:0] {SHARED0_D1, SHARED1_D1, SHARED3_D1, SHARED4_D1, CP_MPLL_D2, OSC…} | 0x1a32106c / 0x1a321070 | present, `CLK_MOUT_CMU_MUX_AUD_AUDIF0/1` |
| GATE_CLKCMU_AUD_AUDIF0 / _SM, AUDIF1 / _SM (CG bit 21) | 0x1a322010/14/18/1c | **missing** (ML CMU_TOP has no gates at all) |
| DIV_CLKCMU_AUD_AUDIF0 [5:0] (DT `audif`) / AUDIF1 | 0x1a3218c8 / 0x1a3218d0 | present |
| DIV_…_SM | 0x1a3218cc / 0x1a3218d4 | present, **wrong parent** |
| CLKCMU_AUD_AUDIF0 / AUDIF1 output mux, **1 bit** {DIV_SM, DIV} | 0x1a321000 / 0x1a321004 | **wrongly modelled** as 3-bit muxes with PLL parents (`MLCLK:738-751, 1361-1364`) |
| MUX/DIV/GATE/output mux CLKCMU_AUD_CPU | 0x1a321074 / 0x1a3218d8,dc / 0x1a322020,24 / 0x1a321008 | mux, div present; output mux wrong; gates missing |
| MUX_CLKCMU_AUD_NOC, GATE, DIV CLKCMU_AUD_NOC | 0x1a321078, 0x1a322028, 0x1a321804 | mux, div present; gate missing |
| GATE_CLKCMU_VTS_DMIC | 0x1a32219c | missing |

So WS-P has to fix the AUD output muxes and add the TOP gates in
`clk-exynos2200.c` before any CMU_AUD clock gets a correct rate.

### 5.3 CMU_AUD (0x18c00000, 0x8000; `SFR:6`), the nodes the DSP-less path needs

Mainline has **no CMU_AUD driver and no binding ids**.

- USER muxes (PLL_CON0 bit 4; 0 = OSC 76.8 MHz): AUDIF0_USER 0x600,
  AUDIF1_USER 0x610, CPU_USER 0x620, NOC_USER 0x630, VTS DMIC0/1_USER
  0x640/0x650, RCO_USER 0x660 (RCO 49.152 MHz), CP_PCMC_USER 0x670.
- Muxes: CLK_AUD_CPU 0x1004 [1:0] {PLL_AUD_D1, CPU_USER, RCO_USER, OSC};
  CLK_AUD_NOC 0x100c [1:0] {PLL_AUD_D1, NOC_USER, CPU_USER, RCO_USER};
  CLK_AUD_AUDIF 0x1000 [0] {PLL_AUD_D1, RCO_USER}; CLK_AUD_SCLK 0x1014 [1:0]
  {OSC, AUDIF0_USER, DIV_AUDIF, RCO_USER} (DT `sclk`); CLK_AUD_PCMC 0x1010;
  **CLK_AUD_UAIF*n* 0x1020 + 4n [2:0]** {OSC, AUDIF0_USER, AUDIF1_USER,
  DIV_CLK_AUD_AUDIF, IOCLK_AUDIOCDCLK*n* (100 MHz), OSC…} (UAIF1 0x1024,
  UAIF6 0x1038); CLK_AUD_SERIAL_LIF 0x1018 [1:0] {RCO_USER, AUDIF0_USER,
  AUDIF1_USER, OSC}; SERIAL_LIF_CORE 0x101c [0] (`NODE:251-343, 2051-2065`).
- Dividers: CLK_AUD_NOC 0x1828 [3:0] (DT `bus`), NOCP 0x182c, CNT 0x1810
  [3:0] (DT `cnt`), PCMC 0x1830, **UAIF*n* 0x1840 + 4n [8:0]** (÷1-512; DT
  `samsung,uaif-max-div = 0x200`; UAIF1 0x1844, UAIF6 0x1858), SERIAL_LIF
  0x1838 [8:0], SERIAL_LIF_CORE 0x183c, AUDIF 0x180c [8:0] (`NODE:2459-2478`).
- Gates (CLK_CON_GAT_*, CG_VAL bit 21, MANUAL bit 20; `SFR:975-1075`):
  ABOX ACLK 0x2000, ACLK_IRQ 0x2004, XCLK0/1/2 0x2044/48/4c (AXI masters,
  **inferred** the DMAs), C2A0/1 0x202c/30, ACLK_ACP 0x2070, ACLK_ASB 0x20b0,
  BCLK_CNT 0x2008, PCMC 0x2040, **BCLK_UAIF1 0x2014**, **BCLK_UAIF6 0x2028**,
  SYSREG_AUD PCLK 0x2188, TREX_AUD 0x218c/0x2190, SMMU_AUD 0x2180/0x2184,
  AD_APB_SMMU 0x2050-0x2058, D_TZPC_AUD 0x2098, CMU_AUD PCLK 0x2060,
  SERIAL_LIF ACLK/BCLK/CCLK/PCLK 0x215c/60/64/68, DMIC_AUD0..2 CLK/DIV2/PCLK
  0x2074-0x2094, RSTNSYNC gates for UAIF1 0x2104/0x2144, UAIF6 0x2118/0x2158,
  CNT 0x20c0, NOCD/NOCP 0x20ec/0x20f0, SERIAL_LIF 0x20fc/0x20f8,
  DMIC 0x20dc/0x20e0. CPU-only gates (CCLK_CA32 0x2038, CPU resets
  0x20c4-0x20d8) are not needed.
- Q-channels (QCH_CON: ENABLE 0, CLOCK_REQ 1, IGNORE_FORCE_PM_EN 2;
  `QCH:112-172`): ABOX ACLK 0x3080, BCLK0..6 0x3084-0x309c (BCLK1 0x3088,
  BCLK6 0x309c), CNT 0x30b0, PCMC 0x30d0, XCLK0/1/2 0x30d4-0x30dc,
  SERIAL_LIF 0x3014/0x3120/0x3124/0x317c. The stock `bclk_gate` clocks are
  these QCH vclks; the vendor "enable" does nothing when QCH ENABLE = 1
  (hardware auto gating) and forces CLOCK_REQ otherwise (V
  `cal-if/ra.c:542-559`). With CONTROLLER_OPTION 0xf1<<24 the CMU
  auto-gates. **ML puts gates in manual mode when a CMU is not
  `init_auto`** (`clk-exynos-arm64.c:104-129`), so either register CMU_AUD
  with auto gating, or every gate above that the path needs must be a clock
  the consumer enables.
- Stock DT clocks of the consumers (resolved ids): UAIF1 `bclk` 0xdf
  DIV_CLK_AUD_UAIF1, `bclk_gate` 0xcc GATE_ABOX_QCH_BCLK1, `mux` 0xd6
  MOUT_CLK_AUD_UAIF1; UAIF6 0xe6 / 0xd1 / 0xd4; ABOX `bus` 0xe2 DIV_CLK_AUD_NOC,
  `cnt` 0xe3, `sclk` 0xd3, `cp_pcmc` 0xdb, `aud_pcmc` 0xd2. No node in base0
  or dtbo7 has `assigned-clock-*`: all rates are set at run time.

### 5.4 UAIF1 at 48 kHz from 73.728 MHz (derived)

UAIF1 mux = AUDIF0_USER (index 1; `cmu_init` leaves index 2, the 44.1 kHz
source, so it must be reprogrammed), DIV_CLK_AUD_UAIF1 = ÷12 (field 11) for
4 × 32-bit TDM = 6.144 MHz BCLK; ÷24 for 2 × 32, ÷48 for 2 × 16.

### 5.5 CMU_VTS (0x15300000) for the microphones

ML `clk-exynos2200.c:3656-3880` already has every CMU_VTS mux and divider
SLIF needs (ids 1-14; field widths match the vendor), but **no gates**:
missing CLKVTS_AUD_DMIC0/1 0x15302000/0x15302004 (feeding CMU_AUD's
DMIC0/1_USER), DMIC_IF0..2 0x15302068-0x15302088, SERIAL_LIF_VT
0x1530202c/0x15302104-0x1530210c, VTS glue DMIC pad clocks
0x15302128-0x15302134, and the ALIVE second parents of the NOC/RCO USER
muxes. SLIF's clocks: `clk_slif_src` 0x8fc UMUX_CLKCMU_VTS_DMIC_USER,
`mux_dmic_aud` 0x8fd MOUT_CLK_VTS_DMIC_PAD, `dmic_aud`/`_div2` 0x904/0x905
DOUT_DIV_CLKVTS_AUD_DMIC0/1, `mux_dmic_aud0/1` 0xc8/0xc9 (CMU_AUD DMIC USER
muxes), `mux_serial_lif` 0xdc, `serial_lif` 0xe7 (CMU_AUD).

## 6. IOMMU (`sysmmu_d_aud`) and S2MPU

### 6.1 SysMMU

- Node `sysmmu@0x18D50000` (DT:306-320): `samsung,sysmmu-v8`, reg
  0x18d50000/0x9000, IRQs SPI 0x4d/0x4e, `sysmmu,secure-irq`,
  `sysmmu,secure_base = <0x18d60000>`, `qos = 0xf`, TLB properties,
  `port-name = "ABOX (CA32_0), ABOX (UDMA), ..."`, **`power-domains = <&pd_aud>`**.
- The vendor ABOX driver bypasses the DMA API and maps fixed IOVAs itself
  (`set_dma_ops(dev, NULL); /* ABOX driver use manual iommu mapping */`,
  36-bit mask; `abox.c:3921-3922`), e.g. the DSP DRAM at `IOVA_DRAM_FIRMWARE`
  (`:4019`), an identity page at 0x10000000 (`:4044`), `mailbox_apm` and
  `cmu_top` identity maps (`:4046-4054`), and each PCM buffer at a per-DMA
  IOVA (`abox_dma.c:347-350`).
- Driver `samsung-iommu.c`: CTRL 0x000 bit 0 ENABLE, bit 1 BLOCK; CFG 0x004;
  per-VM CTRL/CFG at 0x8000/0x8004 + 0x1000·vmid; page tables are the
  classic Exynos two-level format (`section_entry`, 4 KiB pages)
  (`samsung-iommu.c:172-249`, `samsung-iommu.h:190-236`). `__sysmmu_enable`
  is called only when a domain is attached and the PD is on (`:487`, `:1496`).
- **Bypass is inferred, not verified:** after `pd_aud` powers on, CTRL resets
  to 0 (ENABLE clear) and transactions are expected to pass untranslated.
  Then ABOX's 32-bit DMA address registers (BUF_STR bits 31:4) can only reach
  DRAM below 4 GiB (0x8000_0000-0xffff_ffff); `abox_rmem` (0x8_8d800000) is
  not reachable that way, which is fine because the DSP-less path does not
  use it. A0 reads CTRL (0x18d50000) and the VM CTRL (0x18d58000) once the
  domain is on.
- Mainline `exynos-iommu.c` has a SysMMU v7 "VM" register layout with the
  same 0x8000 VM block; whether it drives this v8 instance is **inferred**
  (WS-I phase 2).

### 6.2 S2MPU

- Stock `s2mpu` (DT:9547-9558): subsystem 2 = **"ABOX"** (used only for the
  signed firmware: `exynos_verify_subsystem_fw` / `request_fw_stage2_ap`,
  HVC 0xc6000110/0xc6000111, `abox_core.c:455-480`), subsystem 3 = "VTS".
  Instance list: index **29 = "AUD"** (0-based in `instance-names`), next to
  HSI0 30, HSI1 31, G3D 38. Fault interrupts follow the same order in
  `interrupts`.
- The ABOX's DMA therefore passes the AUD S2MPU instance after the SysMMU.
  Whether its configuration is lost with `pd_aud` and needs the hypervisor
  restore HVC (as HSI1, `EXYNOS_HVC_BACKUP_RESTORE_S2MPU` 0xc6000108 in
  `ML drivers/pmdomain/samsung/exynos-pm-domains.c:43, 305-330`) is in §2.
- The DSP-less path needs no firmware verification, so subsystem "ABOX" and
  its HVC pair are not used.

## 7. CS35L41 amplifiers

### 7.1 Wiring (DTBO7:6950-7070, stock `hsi2c_21`)

| | Right amp `cs35l41_r` | Left amp `cs35l41_l` |
|---|---|---|
| Role | bottom loudspeaker, `dsp-part-name "cs35l40-bot"`, `cirrus,right-channel-amp` | earpiece / top speaker, `"cs35l40-rcv"`; route `RECEIVER` ← "Left AMP SPK" |
| I2C | 0x40 | 0x41 |
| Reset | gpb3-0, active high (released = 1) | gpb3-3 |
| IRQ | gpa1-4, **shared**, level low | same line |
| VA / VP | `l3_reg` S2MPS25 LDO3 (1.8 V, always-on in stock) / `vbat` | same |
| Stock extras | `asp-sdout-hiz = 3`, `use-fsync-errata`, noise gates, `classh-internal-algo` (headroom 0x0b …), `bd-max-temp` 110, `pwr-params` | `bd-max-temp` 100, other `pwr-params` |

Bus: `hsi2c@10970000` (USI10), SPI 685, pins gpp10-2/3, 1 MHz (DT:3866-3879,
DTBO7:6956-6974); ML has it as `hsi2c_21` (`exynos2200.dtsi:700`).

### 7.2 TDM slots and amplifier modes (`MP`)

- UAIF1 carries 4 × 32-bit slots at 48 kHz (§3.5).
- Playback slots: Left ASPRX1 = slot 0, ASPRX2 = slot 1; Right ASPRX1 =
  slot 1, ASPRX2 = slot 0 (`MP:340-343`, repeated 391-394).
- Feedback (ASPTX, IV sense for the DSP): single-speaker paths use slots
  0/2/4/6; `dev-dual-speaker` puts Left on 0/2/4/6 and Right on 1/3/5/7
  (`MP:1514-1586`). Not needed DSP-less.
- **Earpiece (`dev-handset`) uses `PCM Source = ASP`**, i.e. no amp DSP
  (`MP:1514-1527`); speaker paths use `PCM Source = DSP` (protection
  firmware). So the earpiece runs on stock exactly as it will run DSP-less.
- Boost: `Boost Enable = Disabled` at idle, `Enabled` with each speaker or
  earpiece path (`MP:363, 379, 1524-1583`). VPBR (brownout) enabled at 2.687 V.
- SCLK: the machine driver sets each amp's SCLK = BCLK of the link
  (`rainbow_prince.c:161-175`, `CLK_SRC_SCLK`).

### 7.3 Boost values (decisive evidence)

- Stock sets only `cirrus,boost-peak-milliamp = <0x1004>` (4100 mA) on both
  amps (DTBO7:7004, 7049; same in all eight dtbo overlays).
- The vendor codec parses only `boost-ctl-millivolt` and
  `boost-peak-milliamp` (V `sound/soc/codecs/cs35l41.c:2075-2092`) and writes
  only `BSTCVRT_PEAK_CUR` 0x3808 = 0x42 (`:1640-1646`). Nothing in the codec,
  its OTP/errata tables, `wm_adsp.c` or the firmware writes
  `BSTCVRT_COEFF` 0x3810 or `BSTCVRT_SLOPE_LBST` 0x3814. The four tuning
  `.bin` files (`firmware/cs35l40-{bot,rcv}-dsp1-spk-prot{,-calib}.bin`)
  hold only CSPL algorithm (0xcd) coefficients, no absolute register blocks;
  the `.wmfw` (identical for both amps) has no 0xf0 absolute region.
- So stock runs the silicon reset values COEFF 0x2424, SLOPE_LBST 0x7500
  (V `cs35l41-tables.c:57-66`, = ML `cs35l41-lib.c:28-30`).
- Inverting ML `cs35l41_boost_config()` (`cs35l41-lib.c:970-1073`): slope
  0x75 with LBST_VAL 0 only comes from **1000 nH**; K1 = K2 = 0x24 at 1000 nH
  only from the lowest capacitance range, **0–19 µF**. So
  `cirrus,boost-ind-nanohenry = <1000>` and `cirrus,boost-cap-microfarad`
  of 1–19 (use 10) reproduce stock's registers bit for bit. The physical
  capacitor value is unknown; the loop tuning equals stock, which has shipped.
- Peak current: stock 4100 mA, below the chip default 4500 mA, which points
  at the inductor's saturation rating (**inferred**). Lower is always safe
  for the hardware (earlier clipping, possible DCM-UVP fault); higher is not.

### 7.4 Safety of wrong values and how to avoid them

- Claiming a larger capacitor (e.g. the Pixel 7's 30 µF) raises K1/K2:
  too much loop gain for the fitted part → ringing, oscillation, OVP/UVP
  faults. A wrong inductor value mis-sets slope compensation → subharmonic
  oscillation, whine, VBST ripple. A peak current above the inductor's
  rating saturates it → current spikes through the FET, inductor and battery
  rail. A wrong boost target is avoided by not setting `boost-ctl-millivolt`
  (stock: class-H tracking, 11 V ceiling).
- Bring-up (SPEC ADR-2): stock-equivalent L/C, **2500 mA** (BST_IPK 0x22),
  first sound with `boost_en=0` (local cs35l41 parameter, commit 61225e824
  on our kernel branches: BST_EN = 0, output stage from VP) plus
  `cirrus,dsp-no-hibernate` (resume would re-arm the boost), then boost on at
  2500 mA, 4100 mA only with protection firmware running. Never BST_EN = 1
  (undefined in both drivers). Expected readback at A1: 0x3808 = 0x22,
  0x3810 = 0x2424, 0x3814 = 0x7500, 0x2018 bits 5:4 = 2, 0x3800 = 0,
  0x3804 = 1.
- The properties are required even with `boost_en=0` (`cs35l41_set_pdata`
  runs `cs35l41_init_boost` first; an invalid inductor fails the probe).

### 7.5 Speaker protection (later)

Stock files on `VND firmware/`: `cs35l40-{bot,rcv}-dsp1-spk-prot.wmfw`
(HALO core, built 2021-10-28), `.bin` tunings (`R0_SPKPV2_PPsoff_20211022`,
`R0_RCVPV2_PPsoff_20211020`), `-calib.bin`. Mainline names differ
(`cs35l41-dsp1-spk-prot-<ssid>-<prefix>.wmfw`); map at install time, never
commit (SPEC ADR-7). Per-unit calibration (impedance) lives on `efs`
(**inferred**) and is needed for protection to be meaningful.

## 8. Microphone path

- **SLIF** `vts_s_lif@0x18f50000` (DT:6171-6183): `samsung,slif`, in
  **`pd_aud`**, regs `sfr` 0x18f50000/0x400 and decimators `dmic_aud0..2` at
  0x18f60000/0x18f70000/0x18f80000 (0x20 each); clocks 0x8fc `clk_slif_src`,
  0xc8/0xc9 `mux_dmic_aud0/1`, 0x8fd `mux_dmic_aud`, 0x904 `dmic_aud`, 0x905
  `dmic_aud_div2`, 0xdc `mux_serial_lif`, 0xe7 `serial_lif`.
- Startup (`slif/slif_soc.c:1385-1456`): `pm_runtime_get_sync` on SLIF **and
  on VTS**, mux clocks on, VTS clock source "AUD0", all of
  `clk_mux_dmic_aud_user`, `clk_slif_src`, `clk_mux_dmic_aud`,
  `clk_mux_serial_lif` set to **73.728 MHz**, regcache sync, then per mic
  `vts_port_cfg(pad, SLIF, DPDM, en)` which only selects the VTS pinctrl state
  `dmicN_default` / `dmicN_idle` (`vts/vts_res.c:147-207`).
- Decimator enable writes 0xa0030000 to each `dmic_aud` +0x0 (SLIF 1.1.2;
  `slif_soc.c:283-303`); pad select `SEL_PAD_AUD` = 0x7 and
  `SEL_DIV2_CLK` = 0x38 at 0x15511010/0x15511014 (`slif.h:100-101`,
  `slif_soc.c:305-335`), a VTS-side system register.
- **VTS firmware is not booted by this path:** `vts_runtime_resume()` only
  marks the device enabled and calls `sysevent_get`, whose VTS `powerup`
  callback is an empty TODO (`vts/vts.c:2348-2365, 2962-2973`). The VTS
  firmware (`vts.bin`) is loaded only for voice trigger.
- VTS node (DT:6121-6168): `power-domains = <&pd_vts>`, pinctrl states
  `dmic0_default` = `dmic_bus_clk0` (gpv0-0) + `dmic_pdm0_bus` (gpv0-3), and
  so on for 1 and 2; these groups exist in ML `exynos2200-pinctrl.dtsi:1695-1762`
  on `pinctrl_vts@15320000`.
- UAIF6 link: SLIF is clock and frame master, `dsp_a`, inverted bit clock;
  48 kHz, 4 × 16 bit (§3.5). Mic biases: MICBIAS1-3 all `l26_reg` (S2MPS25
  LDO26) (DTBO7 card node).
- Stock channel mapping and capture routes: "VTS Channel Map0..7", DEMUX0
  main-mic … DEMUX3 4-ch multi-mic, NSRC*n* = UAIF6 (`MP:27-34, 400-407,
  673-690`). `dev-main-mic` = DMIC1 + "VTS DMIC EN0" (`MP:1592-1597`).

## 9. DSP-firmware dependencies to avoid

| Dependency | Where stock uses it | DSP-less replacement |
|---|---|---|
| `calliope_sram.bin` (signed) + `calliope_dram.bin`, HVC verify/stage-2 for subsystem "ABOX" | `abox_core.c:455-517` | none: cores stay unpowered |
| IPC `PCM_SET_BUFFER`, `PCM_PLTDAI_HW_PARAMS/PREPARE/TRIGGER`, `PCM_PLTDAI_POINTER` period IPC | `abox_rdma.c`, `abox_wdma.c` | AP programs RDMA/WDMA registers (§3.3) and reads STATUS |
| IPC `IPC_ABOX_CONFIG` (SIFS/SIFM/UAIF rate, format) | `abox_cmpnt.c:366-474` | AP writes MIXP_FORMAT, SIFS_CH_CTRL; rate implied by UAIF clocks (**inferred**, A2) |
| Topology `abox_tplg.bin`, `sectiongraph_tplg.bin`, 22 `abox-ext-bin` effect blobs | `abox_tplg.c`, DTBO7 | none |
| ABOX CPU DVFS (`pm-qos-aud`), ACPM AUD domain | `abox_qos.c` | CMU_AUD rates set directly (§5) |
| VTS firmware `vts.bin` | `vts.c:426-428` | none: pads and clocks only |
| CS35L41 protection `.wmfw/.bin` + calibration | amp DSP (HALO) | none at first; volume ceiling (ADR-2) |
| Samsung HAL mixer paths | `mixer_paths.xml` | UCM2 profile |

## 10. Open questions (most dangerous first)

1. Does the RDMA → SPUS → SIFS0 → UAIF1 path move data on 4.0.1 with only AP
   writes (§3.7)? Specifically: SIFS pacing without ASRC, the role of
   `SIFS_CNT`, `SYSPOWER_CTRL`, `TICK_*`, and the Q-channel state.
2. SysMMU state after power-on (bypass or blocking) and the S2MPU AUD
   instance after a domain cycle (§6); the AUD S2MPU domain number EL3
   returns (expected 0, §2.3).
3. Whether the secure monitor accepts the ABOX GIC SFR SMCs from our kernel
   (§3.8); polling avoids the question until A5.
4. The real SHARED3/SHARED4 rates, and whether ML's mis-modelled CMU_TOP
   AUD output muxes (§5.2) let `audif` reach 73.728 MHz.
5. Pad retention: exact meaning of PMU 0x18a0 bit 11 and whether the
   bootloader leaves it set.
6. UAIF1 data format between a 2-channel SIFS0 and a 4-slot UAIF (stock
   SIFS0 is 24-bit stereo, UAIF1 32-bit × 4): which slots carry SIFS
   channels 0/1 (**inferred** 0 and 1, matching the amps' ASPRX slots).
7. VTS block access: `pd_vts`'s TZPC SMC argument (0x15322000 breaks the
   pattern, §2.1), `SEL_PAD_AUD` at 0x15511010, and whether `pinctrl_vts`
   is safe to touch with `pd_vts` off.
8. The PMU SPARE_CTRL 0x15863c14 handshake at the start of `aud_cmu_init`
   (§2.2): needed on our firmware or not.
