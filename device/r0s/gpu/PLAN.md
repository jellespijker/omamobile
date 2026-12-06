<!-- SPDX-License-Identifier: MIT -->
# Xclipse 920 GPU on the Galaxy S22 (r0s): plan

Companion to [SPEC.md](SPEC.md). Status: draft, 2026-12-04.

## How the work runs in parallel

- **Seams first.** Week 0 fixes the five contracts in SPEC §3.1 (device tree,
  power, bus, firmware, UAPI). After that, each work stream builds against the
  contract, not against another stream's unfinished code.
- **Disjoint file ownership.** Each stream owns a fixed set of files (table
  below). A stream that needs a change in another stream's files asks its
  owner; nobody edits files they do not own.
- **One git worktree per stream** on its own branch, from a common baseline
  commit of the current `omamobile-r0s` work. The integrator merges into
  `gpu-integration` daily.
- **One phone, one integrator.** Streams deliver code, a build that passes, and
  a test script with expected log lines. Only the integrator flashes and runs
  tests on the phone, one change per boot, with the user nearby for resets.
- **Every stream builds in CI on each change:** the r0s kernel build, plus an
  `allmodconfig`-style build of `drivers/gpu/drm/amd/amdgpu` for x86 so the PCI
  path never breaks.

## Work streams

| Stream | Scope | Owns (files) | Depends on | Hardware needed |
|---|---|---|---|---|
| **WS-0 Contracts** | Read the stock `sgpu` and `pd_g3dcore` nodes; write the S1 binding and DTS nodes; reserved memory; `exynos2200-r0s-gpu.dts`; dt-bindings header for the G3D clock | `arch/arm64/boot/dts/exynos/exynos2200-r0s-gpu.dts`, GPU/`pd_g3dcore`/`sgpu_rmem` blocks in `exynos2200-r0s.dts`, `Documentation/devicetree/bindings/gpu/samsung,exynos2200-xclipse.yaml`, `include/dt-bindings/clock/samsung,exynos2200-acpm.h` (G3D id only) | — | No |
| **WS-P Power** | `pd_g3dcore` in `exynos-pm-domains.c` (PMU + SMC, as HSI1); G3D DVFS domain in `clk-acpm.c` (read-only first, then capped); readiness polling | `drivers/pmdomain/samsung/exynos-pm-domains.c` (g3d parts), `drivers/clk/samsung/clk-acpm.c` (g3d entry) | WS-0 | Yes: M0 |
| **WS-F Firmware** | Extraction script (ADR-3); `xclipse_fw.c` with `xclipse_fw_load()`; the SMC 0x82000520 call; a standalone test module that loads the image and makes the SMC without the GPU driver | `drivers/gpu/drm/amd/amdgpu/xclipse_fw.[ch]`, `tools/r0s-gpu-fw-extract.sh` (local), test module in `drivers/gpu/drm/amd/amdgpu/xclipse_fwtest.c` | WS-0, WS-P (for the hardware test) | Yes: M1 |
| **WS-B Bus** | Platform-device support in amdgpu: `amdgpu_bus_*` helpers, `amdgpu_platform.c` probe, replace `adev->pdev` on reachable paths, keep PCI behaviour | `amdgpu_platform.c`, `amdgpu_bus.[ch]`, all edits of `adev->pdev` users | S3 contract | No (x86 + r0s builds) |
| **WS-C Chip** | `CHIP_XCLIPSE920`, IP version table, `amdgpu_is_xclipse()`, the Samsung quirks in `nv.c`, `gmc_v10_0.c`, `gfx_v10_0.c`, IH differences, ported from sgpu with citations | `nv.c`, `gmc_v10_0.c`, `gfx_v10_0.c`, `navi10_ih.c`, `amdgpu_device.c` (asic table only), `amd_asic_type.h` | S3, S4 contracts | Yes: M2 |
| **WS-M Mesa** | Rebase radv-xclipse/radeonsi-xclipse onto upstream Mesa; libdrm patch; decide S5 values and each Samsung ioctl; aarch64 builds; packaging for the phone | Mesa and libdrm branches (separate repos), `packages/` recipes | S5 contract | Yes: M3–M4 |
| **WS-T Test harness** | HIL scripts: staged module loading with `stop_after`, log markers, pstore capture, automatic Download-mode recovery; GPU smoke tests (ring/IB tests, `vulkaninfo`, offscreen `vkcube`, Hyprland frame timing); battery and thermal logging | `~/omamobile-kernel/r0s-gpu-*.sh`, `device/r0s/gpu/tests/` | — | Integrator runs them |
| **WS-D Power management** (later) | devfreq governor on the G3D clock, runtime PM idle power-off (IFPO equivalent), thermal zone `g3d` cooling | `amdgpu_xclipse_pm.c`, thermal DTS | M2 | Yes: M5 |

WS-0, WS-B, WS-M and WS-T can start on day 1. WS-P and WS-F start once WS-0's
binding draft exists, usually day 2. WS-C starts once S3 and S4 headers are
merged.

## Schedule (expert-weeks, calendar compressed by parallelism)

| Week | Parallel work | Gate |
|---|---|---|
| 0 | WS-0 contracts; WS-T harness; WS-B helper design; WS-M rebase starts | Contracts reviewed and merged |
| 1 | WS-P power-on; WS-F SMC test; WS-B probe compiles; WS-M builds on aarch64 | **M0 go/no-go:** GPU powers on, ID register reads |
| 2–3 | WS-F full firmware load; WS-C IP blocks; WS-B reachable paths | **M1 go/no-go:** RLC/CP running. Stop the project here if the SMC or signature check rejects us |
| 4–5 | WS-C ring/IB tests; WS-M against the real kernel | **M2:** amdgpu probes, ring and IB tests pass |
| 6–7 | WS-M RADV and GLES; WS-T stress tests | **M3:** `vulkaninfo`, `vkcube` 10 minutes |
| 8–9 | Hyprland on the GPU; regressions; WS-D | **M4:** desktop on GPU |
| 10 | WS-D tuning | **M5:** idle power at or below today's |

The kernel side is serial on the phone from M0 to M2; parallel agents shorten
code-writing, not hardware iteration.

## Definition of done for each delivery

1. Builds: r0s kernel exits 0 with no new warnings in owned files; x86 amdgpu
   module build still passes.
2. Every PMU, sysreg, SMC or GPU register write cites its vendor source (ADR-5).
3. A test script under WS-T's conventions with the expected log lines and the
   failure lines.
4. A short report: files changed, writes made, load order, unverified items
   most dangerous first.
5. Nothing loads automatically at boot until the integrator has run it by hand.

## Integrator loop (one change per boot)

1. Merge the stream's branch into `gpu-integration`; build; install the full
   module tarball (never single `.ko` files) and flash with
   `R0S_DTB=exynos2200-r0s-gpu`.
2. Run the stream's test script stage by stage; capture dmesg, pstore and
   battery/thermal readings.
3. Record the result in `device/r0s/NOTES.md`, send findings back to the stream.
4. Phone above 50 % and on a wall charger for any GPU test (storage faults were
   seen at 10 % battery).

## Day-0 checklist (needs the user's OK)

- [ ] Commit the current uncommitted `omamobile-r0s` kernel work as a baseline
      commit on a local branch, so worktrees can share it.
- [ ] Create branches/worktrees: `gpu/ws0-contracts`, `gpu/wsp-power`,
      `gpu/wsf-firmware`, `gpu/wsb-bus`, `gpu/wsc-chip`, `gpu/wst-harness`.
- [ ] Clone Mesa and libdrm next to the kernel for WS-M.
- [ ] Resolve the open storage-fault question first (S2MPU vs low-battery
      power dip), since GPU work will add power-domain and SMC traffic of the
      same kind.
