<!-- SPDX-License-Identifier: MIT -->
# Loudspeaker, earpiece and microphones on the Galaxy S22 (r0s): specification

Status: draft, 2026-12-04. Local work, not reviewed upstream. Companion to
[HW.md](HW.md) (hardware facts with sources) and [PLAN.md](PLAN.md) (work
streams). Nothing here has run on the phone yet.

## 1. Goal

The phone plays sound through its bottom loudspeaker and its earpiece and
records from its three microphones under our mainline-based kernel, with
PipeWire on top, **without Samsung's ABOX DSP firmware** (`calliope_*.bin`).
The AP programs ABOX's DMA engines, router and serial ports directly.

### Milestones, in order

| Milestone | Observable result on the phone |
|---|---|
| A0 Power | `pd_aud` switches on and off through genpd; CMU_AUD clocks register; one ABOX register (`ABOX_VERSION`, SFR 0x18c50004) reads back a plausible non-zero value; switching the domain off and on again works without a reset. |
| A1 Amplifiers | Both CS35L41s probe on `hsi2c_21` (0x40, 0x41), report device ID 0x35A40 and their revision, and read back the boost registers HW.md §7.3 predicts. No sound yet. |
| A2 First tone | A test module (no ALSA) fills a buffer with a -20 dBFS 1 kHz tone, programs RDMA0 → SPUS → SIFS0 → UAIF1 (TDM, ABOX clock master) and the tone is heard from the bottom speaker; `ABOX_RDMA_STATUS` advances; BCLK/LRCLK present on gpb1. DSP cores stay powered off throughout. |
| A3 ALSA playback | An ASoC card exposes one playback PCM; `speaker-test` and PipeWire play through it for 30 minutes without xruns, with a UCM profile and a volume ceiling. |
| A4 Capture | The three PDM microphones record through VTS pads → SLIF → UAIF6 → WDMA0 into one capture PCM; `arecord` gives a clean signal on each mic. |
| A5 Earpiece, routing, power | Earpiece (left amp) selectable through UCM; speaker/earpiece switching; volume curves; runtime PM powers `pd_aud` off when idle; suspend/resume keeps audio working; ABOX GIC interrupts replace polling. |

Speaker protection (the amplifiers' own HALO DSP running Cirrus' CSPL with
the per-unit calibration) is an **A5+ stretch goal**: until it runs, volume
stays capped (ADR-2).

### Non-goals

- Running the ABOX DSP or any of its effects: SoundBooster, Dolby, SA effects,
  sample-rate conversion in the DSP, compressed offload, low-latency "fast"
  paths through the firmware.
- Voice calls through the modem (CP PCM), VoIP offload, call forwarding paths.
- Voice trigger / "Hi Bixby" on VTS (`vts.bin`), always-on listening.
- Haptics as audio (CS40L26 on UAIF0); haptics already work as an input FF device.
- Bluetooth SCO/A2DP over ABOX UAIF2 (Bluetooth audio goes over HCI), USB
  audio offload (USB audio goes through `snd-usb-audio`), DisplayPort audio.
- Upstream submission (designs should not preclude it).

## 2. What decides feasibility (summary of HW.md)

- **The register map is known and it is the 4.0.1 one.** The stock DT puts UAIF1
  at 0x18c50c20 and DSIF at 0x18c50de0, which is the `> 4.0.0` branch of
  `abox_soc_4.h` (UAIF stride 0x20, DSIF 0x0de0); 4.0.0 would have 0x10 and
  0x0cf0. All register definitions used by the DSP-less path come from that
  header (HW.md §3).
- **The AP already owns most of the data path in the vendor driver.** DMA
  buffer/format/enable registers (`abox_dma.c`), the SPUS/SPUM/UAIF routing
  muxes (`abox_cmpnt.c`, regmap-backed DAPM enums) and the UAIF format,
  clocks and enable (`abox_if.c`, no IPC) are written by the AP. Only the
  SIFS/SIFM rate and format "config" messages go to the firmware by IPC
  (`abox_cmpnt.c: rate_put_ipc`, `format_put_ipc`), plus the PCM life cycle of
  the RDMA/WDMA front ends.
- **SFRs are written with the DSP cores off.** `abox_enable()` syncs the SFR
  regcache, initialises the ABOX GIC and sets up the sysreg ACP bit *before*
  `abox_cpu_power(true)`; the cores are only powered by PMU 0x36c0/0x3700/0x3880
  bit 0 (HW.md §4). So the SFR block works with the cores powered down.
- **The vendor's AP-only "errata playback" is not compiled for 4.0.1.** On
  4.0.1 the cleanup is a Q-channel disable plus clearing `DUMMY_START`;
  `abox_cleanup_sifs_cnt_val()` (RDMA11 → SPUS → SIFS → UAIF5 by the AP) runs
  only on 3.1.1 and 4.0.0, because the hardware bug it works around was fixed.
  Its register fields decode cleanly with the 4.0.1 definitions (HW.md §3.7),
  so it remains a valid template, but nobody has demonstrated AP-only playback
  on 4.0.1. **A2 is the experiment that decides the project.**
- **Remaining unknowns, most dangerous first:** whether SIFS pacing needs a
  firmware-set register when no ASRC is used; the ABOX GIC is secure on this
  SoC (every distributor write is an SMC SFR write); the audio SysMMU and the
  S2MPU AUD instance after a domain power cycle; the audio clock tree
  (73.728 MHz from CMU_TOP SHARED4 ÷ 9), which mainline's CMU_TOP models
  wrongly and whose CMU_AUD half does not exist yet (HW.md §5).

## 3. Architecture

### 3.1 Components and their seams

```
 user space   PipeWire/WirePlumber ── UCM2 (omamobile-device-r0s) ── volume ceilings
 ────────────────────────────────────────────────────────────────────────────────── ALSA
 kernel       machine: audio-graph / simple-audio-card (S6)
                │ link "Speaker": cpu=UAIF1  codecs=cs35l41@40,@41  platform=RDMA0
                │ link "Mic":     cpu=UAIF6  codec=SLIF            platform=WDMA0
              abox-lite core (S3) ── regmap(SFR) ── fixed routes, SIFS/SIFM setup
                ├── DMA PCM component (S4): RDMA0 / WDMA0, hrtimer or GIC IRQ
                ├── UAIF DAI (S5): CTRL0/CTRL1, BCLK via clk API, pad retention
                └── ABOX GIC irqchip (S7, A5): SMC SFR accessor
              SLIF codec (S8) ── VTS pads (pinctrl), pd_vts
              cs35l41 (mainline + local bring-up params) on hsi2c_21
 ──────────────────────────────────────────────────────────────── generic kernel APIs
              genpd pd_aud / pd_vts (S2)   CMU_AUD clocks (S2)   SysMMU / dma-mapping (S9)
              PMU (exynos-pmu regmap)      ACPM regulators LDO3, LDO26
```

Each seam is a contract a work stream builds against before the other side
exists:

- **S1 Device tree binding.** New nodes, all `status = "disabled"` in
  `exynos2200-r0s.dts` and enabled in a new `exynos2200-r0s-audio.dts` (as
  `-gpu`): `pd_aud` and `pd_vts` under the PMU; `cmu_aud` (clock provider,
  `samsung,exynos2200-cmu-aud`); `abox@18c50000`
  (`samsung,exynos2200-abox`, `reg` = sfr 0x18c50000/0x40000, sysreg
  0x18c10000/0x10000, timer 0x18ce0000/0x10000; `power-domains`, `clocks`,
  `samsung,pmu-syscon`, optional `iommus`; children `rdma@…`, `wdma@…`,
  `uaif@…` with `#sound-dai-cells = <0>`); `abox_gic` (A5 only);
  `slif@18f50000`; two `cs35l41` nodes on `hsi2c_21`; the sound card node.
  Clock ids for CMU_AUD go into `include/dt-bindings/clock/samsung,exynos2200-cmu.h`.
- **S2 Power and clocks.** The audio drivers use only `pm_runtime_*` on their
  device (genpd does PMU + TZPC SMC + S2MPU HVC, as for HSI1/G3D) and the clk
  API (`clk_prepare_enable`, `clk_set_rate` on the UAIF mux/divider). No
  `cal-if`, no `exynos_pmu_*` calls from sound drivers except the two ABOX
  PMU bits named in HW.md §4 (pad retention release, silent-reset option),
  which the ABOX core writes through the PMU syscon regmap.
- **S3 ABOX core API.** `abox_lite_route_playback(abox, rdma, sifs, uaif,
  fmt)`, `abox_lite_route_capture(abox, uaif, nsrc, wdma, fmt)`,
  `abox_lite_regmap(abox)`. Routes are fixed in code for A2–A4 (no DAPM
  graph of ABOX internals); A5 may expose a small number of route enums.
- **S4 DMA PCM.** A `snd_soc_component` per DMA with `pcm_construct`,
  `hw_params` (BUF_STR/END/OFFSET/STR_POINT, CTRL width/channels/packed as
  `abox_dma.c: abox_dma_hw_params`), `trigger` (CTRL.ENABLE, wait PROGRESS),
  `pointer` from `RDMA_STATUS`/`WDMA_STATUS`. Period events from an hrtimer
  at the period rate first (ADR-5), ABOX GIC later.
- **S5 UAIF DAI.** `set_fmt` (dsp_a, ABOX master, polarity), `set_tdm_slot`,
  `hw_params` (CTRL1 FORMAT/SLOT_MAX/SBIT_MAX/VALID, BCLK rate), `mute_stream`
  (CTRL0 SPK_ENABLE/MIC_ENABLE). Register layout and writes as `abox_if.c`.
- **S6 Machine.** Prefer `audio-graph-card2` or `simple-audio-card` with
  `dai-tdm-slot-num = <4>`, `dai-tdm-slot-width = <32>`, so no machine driver
  is needed; a small `exynos2200-r0s-sound.c` only if a fixup (e.g. the amps'
  SCLK rate) cannot be expressed in DT.
- **S7 ABOX GIC.** An irqchip-like helper that routes a DMA interrupt to the AP
  (`ITARGETSR` = AP) and acknowledges it, with all GICD/GICC accesses through
  the secure monitor's SFR read/write SMC as on stock (`abox_gic.c:
  gicd_xwritel`). Only from A5; the PCM must work without it.
- **S8 SLIF codec.** A codec driver for the Serial LIF (registers at
  0x18f50000 and the three `dmic_aud` decimators) with one DAI (`dsp_a`, SLIF
  clock master, 4 slots × 16 bit), DAPM inputs DMIC1–3, mic bias from LDO26,
  and the VTS pad states (`dmic0_default`…) through pinctrl.
- **S9 DMA addressing.** The DMA PCM allocates its buffers with
  `dma_alloc_*` on the ABOX device. Phase 1: SysMMU left in reset state
  (bypass, **inferred**) and a 32-bit DMA mask, so buffers land below 4 GiB
  and their bus address is the physical address. Phase 2 (if bypass fails or
  for robustness): a SysMMU driver (try mainline `exynos-iommu` with the v7 VM
  register layout, which matches the vendor v8 offsets; else a static-window
  driver as `gs201-aoc-sysmmu.c`).

### 3.2 Where the code lives

`sound/soc/samsung/abox-lite/` (new): `abox-lite-core.c`, `abox-lite-dma.c`,
`abox-lite-uaif.c`, `abox-lite-gic.c`, `abox-lite-regs.h` (only the registers
used, each with its `abox_soc_4.h` origin), and `abox-lite-tone.c` (A2 test
module). `sound/soc/samsung/exynos2200-slif.c` (new). Power and clock code in
the existing `exynos-pm-domains.c` and `clk-exynos2200.c`. Nothing from the
vendor's 48k-line ABOX driver is copied wholesale; register names and
sequences are cited (ADR-6).

## 4. Decisions

- **ADR-1 DSP-less ABOX, not the signed calliope firmware.** The firmware
  route would need: HVC `VERIFY_SUBSYSTEM_FW` / `REQUEST_FW_STAGE2_AP` for
  subsystem "ABOX" (index 2; the GPU proved this HVC pair works from our
  kernel for "G3D_TMR"), a port of the IPC protocol and topology loader
  (`abox_ipc.c`, `abox_tplg.c`, `abox_tplg.bin`), and of the RDMA/WDMA life
  cycle that is entirely IPC-driven (`abox_rdma.c`) — most of 48k lines that
  depend on ION, memlogger, imgloader, sysevent and the vendor SysMMU, all
  for a stock-only binary we cannot change. The DSP-less route is perhaps
  2–3k lines against registers whose definitions we have. **Exit:** if A2
  shows that the data path cannot move without the firmware (RDMA never
  reports PROGRESS, or SIFS stays silent with every register as in HW.md
  §3.7), reopen the firmware route as a separate spec; the power, clock,
  SysMMU, CS35L41 and SLIF work carries over unchanged.
- **ADR-2 Amplifier boost safety.** DT uses the stock-equivalent loop values
  (1000 nH, 10 µF → stock registers COEFF 0x2424, SLOPE_LBST 0x7500; HW.md
  §7.3) and a **peak current of 2500 mA** until speaker protection runs; never
  above stock's 4100 mA. First sound runs with the local `cs35l41.boost_en=0`
  bring-up parameter and `cirrus,dsp-no-hibernate`, then boost on at 2500 mA.
  `BST_EN = 1` (undocumented) is never used. Without protection firmware: test
  tones at -20 dBFS, a UCM/PipeWire volume ceiling (as on the Pixel: about
  17 dB under stock), and no continuous loud playback.
- **ADR-3 Generic kernel interfaces only.** genpd, the common clock
  framework, dma-mapping/IOMMU, ASoC and pinctrl. The Samsung `cal-if`,
  `exynos_pm_qos` and `sysevent` frameworks are not ported. Same rationale as
  the GPU's ADR-2.
- **ADR-4 Fixed routes in code before any mixer UI.** One playback route
  (RDMA0 → SPUS0 → SIFS0 → UAIF1) and one capture route (UAIF6 → NSRC0 →
  WDMA0). Speaker vs earpiece is chosen at the amplifiers (each amp picks its
  TDM slot and can be powered alone), not inside ABOX. This keeps the ABOX
  driver free of a DAPM graph of 100+ widgets.
- **ADR-5 Polling before interrupts.** The PCM pointer comes from
  `*_STATUS` and period events from an hrtimer until the ABOX GIC (secure,
  SMC-accessed) is proven; the GIC is an A5 optimisation, not a dependency.
- **ADR-6 Every hardware write is cited.** Each PMU, sysreg, CMU, SMC, HVC or
  ABOX register write names the vendor file and symbol it follows (as in the
  GPU project). Unknowns are listed in each stream's report, most dangerous
  first.
- **ADR-7 Stock blobs stay out of the repository.** CS35L41 protection
  firmware and per-unit calibration are taken from the phone's own vendor
  partition at install time and never committed; the factory calibration is
  per-phone.

## 5. Risks

| Risk | Effect | Mitigation |
|---|---|---|
| The SIFS/SPUS path needs a firmware-set register (rate tick, SIFS count, SYSPOWER, Q-channel) to move data | RDMA never progresses; project stops at A2 | A2 staged with `stop_after` and a register snapshot at each stage; try SPUS pass-through without ASRC, then the 4.0.0 errata sequence verbatim; ADR-1 exit |
| Bus hang on the first SFR access (domain, clock, TZPC or pad order wrong) | Silent reset, no pstore | Vendor order from HW.md §2/§4; `trace_delay_ms` per access; read `ABOX_VERSION` only after PMU status and CMU gates; one register per run |
| Amplifier boost misconfigured or speaker driven unprotected | Damaged inductor, FET or speaker | ADR-2: stock loop values, 2500 mA, boost off for first sound, -20 dBFS, volume ceiling; protection firmware before stock levels |
| ABOX GIC refuses SMC SFR writes from our kernel | No DMA interrupts | Polling (ADR-5) is the baseline; GIC is optional |
| Audio SysMMU not in bypass after power-on, or S2MPU AUD blocks DMA after a power cycle | DMA reads zeros or faults; possible bus error | Read SysMMU CTRL (0x18d50000) after A0; S2MPU restore HVC in the domain driver as HSI1; fault IRQ logging already in `exynos-pm-domains.c`; phase-2 SysMMU driver |
| Audio clock tree wrong: SHARED4 not at 663.552 MHz, mainline CMU_TOP AUD output muxes mis-modelled, CMU_AUD gates left in manual mode | Wrong pitch or no BCLK | WS-P fixes CMU_TOP (HW.md §5.2) and adds CMU_AUD with `power-domains`; read clk_summary at A0; verify BCLK by RDMA progress rate against wall time. PLL_AUD (ABOX CPU DVFS PLL) is not used |
| Mic path needs VTS state beyond pads and clocks | No capture | VTS firmware is not booted by stock's SLIF path (`vts_runtime_resume` only powers the domain); A4 starts with pad/clock readouts |
| Hangs need button resets | Slow iteration | Tests attended, phone above 50 % on the charger, log stream to the laptop, `r0s-force-download.sh` |
