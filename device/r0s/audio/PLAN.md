<!-- SPDX-License-Identifier: MIT -->
# Loudspeaker, earpiece and microphones on the Galaxy S22 (r0s): plan

Companion to [SPEC.md](SPEC.md) and [HW.md](HW.md). Status: draft, 2026-12-04.
Kernel branches `audio/*`, worktrees `~/omamobile-kernel/wt/audio-<stream>`,
build outputs `~/omamobile-kernel/out-audio-<stream>`, integration branch
`audio/integration` (branched from `gpu/integration`, so the GPU, Wi-Fi and
power work stays in every test kernel).

## How the work runs in parallel

- **Seams first.** Day 0–1 fixes the contracts in SPEC §3.1 (S1 binding and
  DT nodes, S2 power/clock interface, S3 core API, S4/S5 component shapes,
  S9 DMA addressing). After that each stream builds against the contract.
- **Disjoint file ownership.** Each stream owns the files in the table; a
  change in someone else's files is a request to the owner.
- **One worktree per stream**, all from the same `gpu/integration` commit.
  The integrator merges into `audio/integration` daily.
- **One phone, one integrator.** Streams deliver code, a build that passes,
  and a test script with expected and failure log lines. Only the integrator
  flashes and runs anything on the phone, one change per boot, with the user
  nearby for resets.
- **Builds:** the r0s kernel build (`bin/omamobile kernel` then the pass-2
  script, as for the GPU), `W=1` on owned C files, `dt_binding_check` on new
  bindings, checkpatch. Two builds at a time at most (no build throttle).

## Work streams

| Stream | Scope | Owns (files) | Depends on | Phone |
|---|---|---|---|---|
| **WS-0 Contracts** | Bindings and disabled DT nodes for `pd_aud`, `pd_vts`, `cmu_aud`, `abox` (+ rdma0, wdma0, uaif1, uaif6 children), `abox_gic`, `sysmmu_d_aud` (described, no driver yet), `slif`, two `cs35l41`, card; `exynos2200-r0s-audio.dts`; CMU_AUD clock ids; S3 header | `arch/arm64/boot/dts/exynos/exynos2200-r0s-audio.dts`, audio section of `exynos2200-r0s.dts`, `exynos2200.dtsi` audio nodes, `Documentation/devicetree/bindings/sound/samsung,exynos2200-abox.yaml`, `…/samsung,exynos2200-slif.yaml`, CMU_AUD ids in `include/dt-bindings/clock/samsung,exynos2200-cmu.h`, `sound/soc/samsung/abox-lite/abox-lite.h` (API only) | — | No |
| **WS-P Power and clocks** | `pd_aud` and `pd_vts` configs in the domain driver (PMU on/off per pmucal, G3D-style ops for `aud_cmu_init` with its PMU atomic set/wait, TZPC SMC 0x82000410, S2MPU HVC restore with the id EL3 returns; HW.md §2); CMU_TOP fixes (1-bit AUD output muxes, `_SM` parents, AUD/VTS feeder gates; HW.md §5.2); CMU_AUD provider (USER muxes, UAIF1/UAIF6/SERIAL_LIF/SCLK/PCMC mux+div, NOC/CNT dividers, the gates of HW.md §5.3; `power-domains = <&pd_aud>`; PLL_AUD read-only); CMU_VTS gates (§5.5); LDO3M and LDO26M in the ACPM regulator driver; a test module that only switches the domain and reads `ABOX_VERSION` | `drivers/pmdomain/samsung/exynos-pm-domains.c` (aud/vts parts), `drivers/clk/samsung/clk-exynos2200.c` (CMU_TOP AUD/VTS feeders, CMU_AUD, CMU_VTS gates), `drivers/regulator/s2mps25-acpm-regulator.c` (LDO3M, LDO26M), `drivers/soc/samsung/exynos2200-audtest.c` (test only) | WS-0 | **Yes: A0** |
| **WS-I DMA addressing** | Read-only SysMMU/S2MPU probe; decide bypass vs translation (SPEC S9); if needed, SysMMU support (mainline `exynos-iommu` v7-VM path on `samsung,sysmmu-v8`, or a static-window driver) | `drivers/iommu/exynos-iommu.c` (v8 compatible only) or `drivers/soc/samsung/exynos2200-aud-sysmmu.c`; `sysmmu_d_aud` node properties | WS-0, WS-P | Yes (after A0) |
| **WS-A ABOX core, DMA, UAIF** | `abox-lite` core (regmap, fixed routes, PMU pad retention), DMA PCM component (RDMA0/WDMA0, hrtimer periods), UAIF DAI, and `abox-lite-tone.c` with `stop_after=N` stages for A2 | `sound/soc/samsung/abox-lite/*` except `abox-lite-gic.c`, `sound/soc/samsung/Kconfig`/`Makefile` (abox-lite lines) | S1–S5, S9 contracts; WS-P for hardware | **Yes: A2, A3** |
| **WS-K Amplifiers** | CS35L41 DT (boost per ADR-2, TDM slots, shared IRQ, resets, VA/VP), any needed cs35l41 bring-up parameter, register readback script for A1, firmware/calibration name mapping for the stock protection files (later) | the two `cs35l41` nodes, pinctrl groups for gpb3-0/3 and gpa1-4, `sound/soc/codecs/cs35l41*.c` (local bring-up params only), `device/r0s/audio/tests/amp-*.sh` | WS-0, WS-P (LDO3M) | **Yes: A1** |
| **WS-M Microphones** | SLIF codec driver, `pd_vts` user, VTS pad pinctrl states, CMU_VTS DMIC clocks (already in mainline), mic bias via LDO26M; capture route in WS-A's core through the S3 API | `sound/soc/samsung/exynos2200-slif.c`, SLIF/VTS pad nodes | S1, S3; WS-P (`pd_vts`, LDO26M) | **Yes: A4** |
| **WS-G ABOX GIC** (later) | Secure-monitor SFR accessor, IRQ routing to the AP for RDMA0 BUF_EMPTY (IRQ 52) and WDMA0 BUF_FULL (IRQ 76), replaces the hrtimer | `sound/soc/samsung/abox-lite/abox-lite-gic.c` | A3 | Yes: A5 |
| **WS-U User space** | ALSA UCM2 profile (HiFi: Speaker, Earpiece, Mic1–3), WirePlumber rules, volume ceilings, `omamobile-device-r0s` package bits, `alsa-ucm` tests | `packages/omamobile-device-r0s/` audio files, `device/r0s/audio/ucm/` | A3 card names | Yes: A3–A5 |
| **WS-T Test harness** | Staged loading with `stop_after`, `trace_delay_ms` streams, one-register readers for powered blocks only, pstore capture, tone/recording checks (RDMA progress rate vs wall clock, FFT of a capture), battery/thermal logging | `~/omamobile-kernel/r0s-audio-*.sh`, `device/r0s/audio/tests/` | — | Integrator runs them |

WS-0, WS-T and WS-U (skeleton) start on day 1. WS-P, WS-K and WS-I start on
day 2 against WS-0's binding draft. WS-A and WS-M write code from day 2
against the S3–S5 headers; their hardware tests wait for A0.

## Hardware gates and order on the phone

The phone work is serial; parallel streams shorten code writing only.

1. **A0 (WS-P):** domain on (log the S2MPU domain id) → `clk_summary`
   (SHARED3/4, `audif` = 73.728 MHz) → CMU_AUD gates → read `ABOX_VERSION` → read
   `sysmmu_d_aud` CTRL → domain off → on again. One register per run on the
   first attempt, `trace_delay_ms=200`. Also `pd_vts` on/off alone.
2. **A1 (WS-K):** LDO3M on, release resets, probe both amps with no card;
   read ID, REVID, 0x3808/0x3810/0x3814, IRQ status. Independent of A0, so it
   can run on the same boot as an A0 retry is being built.
3. **A2 (WS-A + WS-I):** `abox-lite-tone stop_after=1..6`: (1) buffer and
   SysMMU state, (2) UAIF1 CTRL1 + BCLK clock, (3) route registers, (4) RDMA0
   registers, (5) RDMA enable and PROGRESS poll, (6) UAIF SPK_ENABLE with the
   amps playing at -20 dBFS, boost off.
4. **A3 (WS-A + WS-K + WS-U):** card, `speaker-test`, PipeWire, 30-minute run.
5. **A4 (WS-M):** pads and `pd_vts`, SLIF alone (BCLK on UAIF6), then the
   WDMA route, one mic at a time.
6. **A5:** earpiece, routing, runtime PM, suspend, GIC (WS-G).

## Schedule (expert-weeks; calendar compressed by parallelism)

| Week | Parallel work | Gate |
|---|---|---|
| 0 | WS-0 contracts; WS-T harness; WS-P PD + CMU_AUD code; WS-K DT; WS-A skeleton | Contracts reviewed and merged |
| 1 | WS-P on the phone; WS-K on the phone; WS-I probe; WS-A tone module | **A0 go/no-go:** domain on/off and `ABOX_VERSION` read without a hang. **A1:** amps identified. Stop and re-plan if the domain cannot be powered without a bus hang after the vendor sequence is reproduced exactly |
| 2 | WS-A A2 stages; WS-I bypass or SysMMU; WS-M SLIF driver | **A2 go/no-go (project decision, ADR-1):** RDMA PROGRESS set and a tone heard. If the data path does not move with HW.md §3.7's registers, stop the DSP-less route and write a firmware-route spec |
| 3–4 | WS-A PCM + card; WS-U UCM/PipeWire; WS-M on the phone | **A3:** ALSA playback, 30 min without xruns. **A4:** each mic records |
| 5–6 | WS-G GIC; earpiece; runtime PM and suspend; WS-K protection firmware study | **A5:** routing, PM, IRQs |

Estimate: 5–7 expert-weeks to A4 if A2 passes in week 2; A2 failing costs
the week-2 work on WS-A only.

## Definition of done for each delivery

1. Builds: the r0s kernel exits 0 with no new warnings in owned files;
   `dt_binding_check` passes for new bindings; checkpatch clean.
2. Every PMU, sysreg, CMU, SMC, HVC or ABOX register write cites its vendor
   source (SPEC ADR-6).
3. A test script under WS-T's conventions with the expected log lines, the
   failure lines and a stop condition.
4. A short report: files changed, writes made, load order, unverified items
   most dangerous first.
5. Nothing loads automatically at boot until the integrator has run it by
   hand; audio modules stay blacklisted until A3.
6. Amplifier deliveries: boost values and volume limits as ADR-2, and the
   expected register readbacks.

## Integrator loop (one change per boot)

1. Merge the stream's branch into `audio/integration`; build; install the full
   module tarball (never single `.ko` files) and flash with
   `R0S_DTB=exynos2200-r0s-audio`.
2. Run the stream's test script stage by stage with `dmesg -w` streamed to
   the laptop; capture pstore after any reset.
3. Record the result in `device/r0s/NOTES.md` and in this plan; send findings
   back to the stream.
4. Phone above 50 % and on a charger; the user nearby for any A0, A2 or
   amplifier test; announce any test that makes sound before running it.

## Day-0 checklist (needs the user's OK)

- [ ] Create `audio/integration` from `gpu/integration` and the stream
      branches/worktrees `audio/ws0-contracts`, `audio/wsp-power`,
      `audio/wsi-iommu`, `audio/wsa-abox`, `audio/wsk-amps`, `audio/wsm-mic`.
- [ ] Confirm with the user that test tones may be played from the speaker
      at -20 dBFS during attended A2/A3 runs.
- [ ] Decide whether the per-unit CS35L41 calibration on `efs` may be read
      (read-only) later for speaker protection; it is never committed.
