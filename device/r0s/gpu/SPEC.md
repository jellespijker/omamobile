<!-- SPDX-License-Identifier: MIT -->
# Xclipse 920 GPU on the Galaxy S22 (r0s): specification

Status: draft, 2026-12-04. Local work, not reviewed upstream.

## 1. Goal

Hyprland on the S22 renders on the GPU instead of the CPU, through mainline
Linux's `amdgpu` driver and Mesa, with the GPU powered down when idle.

### Success criteria, in order

| Milestone | Observable result on the phone |
|---|---|
| M0 Power | The GPU block powers on and a GC identification register reads a plausible non-zero value; powering it off and on again works without a reset. |
| M1 Firmware | The signed unified firmware is accepted; the RLC and CP microcontrollers report running. |
| M2 Kernel driver | `amdgpu` probes the GPU as a platform device; the GFX ring test and IB test pass; `/dev/dri/renderD128` exists. |
| M3 Vulkan | `vulkaninfo` lists the GPU through RADV; `vkcube` runs offscreen for 10 minutes without a GPU hang. |
| M4 Desktop | Hyprland composites on the GPU (GLES through radeonsi or Zink) and the shell is visibly smoother than with llvmpipe; no regression in touch, Wi-Fi or storage. |
| M5 Power | GPU frequency scaling and idle power-off work; idle battery draw with the GPU driver loaded is no higher than without it. |

### Non-goals

- Upstream acceptance (designs should not preclude it, but no upstream review cycle is planned).
- Video decode/encode, OpenCL, ray tracing, display output through the GPU
  (the display stays on simpledrm and the DPMS panel service).
- Porting Samsung's `sgpu` fork as a whole (rejected, see ADR-1).
- Suspend to RAM (the phone has none yet).

## 2. What is known

Facts gathered on 2026-12-04; sources in brackets. Compile-test output is kept
in `~/android/reference/r0s-gpu/` (outside the repository).

**Hardware and Samsung's driver**
- Samsung's `sgpu` (GPL, vendor kernel `ExtremeXT/android_kernel_samsung_s5e9925`,
  `drivers/gpu/drm/samsung/sgpu/`) is a fork of 5.10-era `amdgpu`. The chip is
  `CHIP_VANGOGH_LITE`, GC 10.3 (RDNA2).
- The Exynos 2200 uses four IP blocks: `nv_common`, `gmc_v10_0` (gfxhub 2.1,
  no MMHUB), `vangogh_lite_ih`, `gfx_v10_0`. No SDMA, PSP, SMU or VCN.
- About 8k of sgpu's 244k built lines are Samsung-specific: IFPO power gating,
  DVFS governor, profiler, Exynos glue.
- Samsung-specific code sites: about 55 in `gfx_v10_0`, 16 in `gmc_v10`, 14 in
  `nv.c` (for example KCQ/MQD mapped by PIO instead of the KIQ, no MMHUB
  invalidation, no HDP).
- No IP discovery: the IP base table is hard-coded (`vangogh_lite_reg_init`);
  register windows (smn, doorbell, debug, pm, sysreg) come from the device tree.
- The GPU has its own page tables and is `dma-coherent`; no SysMMU driver is needed.

**Power and firmware**
- Power domain `pd_g3dcore` has `need_smc` in the stock device tree (same
  pattern as HSI1, which works in this port: PMU switch, then TZPC-restore SMC).
- Firmware: one signed blob, `unified_firmware_sign.h`, version 2.15.1, about
  900 KB, embedded in the GPL source. The driver asks for
  `sgpu/vangogh_lite_unified.bin` and falls back to the built-in copy. It is
  not on the stock vendor partition.
- Loading: the blob is copied into reserved memory `sgpu_rmem` at 0x8ff00000,
  size 0xe0000, then SMC 0x82000520 sets the region up in TrustZone; the RLC
  boots it with the backdoor autoload scheme, which mainline `amdgpu` has
  (`AMDGPU_FW_LOAD_RLC_BACKDOOR_AUTO`).
- GPU frequencies go through ACPM DVFS; this port's `clk-acpm` has CPU domains
  but no G3D entry yet.

**Mainline and Mesa**
- Mainline `amdgpu` has GC 10.3 support in `gfx_v10_0.c`, APU-style GMC and
  `navi10_ih`, but is PCI-only: 275 uses of `adev->pdev`.
- User space: `JimVulkan/radv-xclipse` (RADV fork of Mesa 27.0-devel, lists
  Xclipse 920) and `radeonsi-xclipse` (OpenGL 4.6, Zink) run on Samsung's
  Android kernel. The `sgpu` interface is amdgpu-compatible apart from a few
  Samsung ioctls (0x5d–0x5f); stock `libdrm_amdgpu` works with one small patch.
- Upstream Mesa has no Xclipse support and has said it will not port without Samsung.

## 3. Architecture

### 3.1 Components and their seams

```
 user space    Hyprland ──GLES──▶ radeonsi/Zink ─┐
                                   RADV ─────────┤ libdrm_amdgpu (+ small patch)
 ──────────────────────────────────────────────── amdgpu UAPI (unchanged ABI)
 kernel        amdgpu core ── IP blocks: common / gmc / ih / gfx  (Xclipse quirks)
                  │ bus seam (S3)            │ fw seam (S4)        │ pm seam (S2)
               platform probe          xclipse fw loader      genpd + clk + devfreq
                  │                          │                     │
               DT node (S1)            reserved-memory + SMC   pd_g3dcore (PMU+SMC)
                                                               clk-acpm G3D domain
```

Each seam is a contract a work stream builds against before the other side
exists:

- **S1 Device tree binding.** One node `gpu@…` with `compatible =
  "samsung,exynos2200-xclipse920"`, named `reg` windows (from the stock node),
  `interrupts`, `clocks = <&acpm_ipc EXYNOS2200_CLK_ACPM_G3D>`,
  `power-domains = <&pd_g3dcore>`, `memory-region = <&sgpu_rmem>`,
  `dma-coherent`. Lives in `exynos2200-r0s.dts` (status `disabled`) and is enabled
  in a new `exynos2200-r0s-gpu.dts`, like `-radio`.
- **S2 Power.** The GPU driver uses only generic kernel interfaces:
  `pm_runtime_*` on its device (the genpd does PMU + SMC), `clk_set_rate` on the
  G3D clock, `devfreq` later. No Samsung `cal-if` or `exynos_pm_qos` calls.
- **S3 Bus.** `amdgpu` gains a small bus abstraction (`amdgpu_bus_*` helpers:
  MMIO mapping, IRQ, DMA device, bus flags) replacing direct `adev->pdev` uses on
  the paths a platform device reaches. PCI behaviour stays unchanged; platform
  probe lives in a new `amdgpu_platform.c`.
- **S4 Firmware.** One entry point, `xclipse_fw_load(adev)`, in a new
  `xclipse_fw.c`: request `amdgpu/xclipse920_unified.bin` (extracted from the
  GPL header at build time, see ADR-3), copy it into the reserved region, make
  the SMC, return status. The GFX block calls it where the RLC backdoor
  autoload expects the image.
- **S5 UAPI.** The kernel reports to user space what radv-xclipse already
  expects (family, chip external revision, `AMDGPU_INFO` fields), so Mesa needs
  the fewest changes. The exact values come from sgpu's `amdgpu_kms.c`; any
  Samsung ioctl that Mesa needs is either implemented identically or removed
  from Mesa, decided per ioctl in WS-M.

### 3.2 Chip identity inside amdgpu

A new `asic_type` `CHIP_XCLIPSE920` with a hard-coded IP version table
(GC 10.3.x as sgpu reports, GMC with gfxhub 2.1 only, IH as `navi10_ih` with the
`vangogh_lite_ih` differences). Every Samsung quirk is guarded by one
predicate, `amdgpu_is_xclipse(adev)`, so all chip-specific behaviour can be
found with one grep.

## 4. Decisions

- **ADR-1 Variant of mainline amdgpu, not a port of sgpu.** sgpu needs four
  years of TTM, scheduler and dma_resv rework replayed (about 525 of 749 compile
  errors) and would remain a private fork; mainline already has GC 10.3, GMC
  and the RLC backdoor loader. Estimate: B 6–10 expert-weeks to first frame vs
  A 8–14. Exit: if the platform-bus seam proves too invasive, fall back to a
  thin PCI-emulation shim for the probe only.
- **ADR-2 Generic power interfaces only.** genpd, clk and devfreq rather than
  ports of Samsung's `cal-if`, so the power work is testable without the GPU
  driver and reusable.
- **ADR-3 Firmware stays out of the repository.** A build-time script extracts
  the blob from the vendor GPL header into the local firmware directory; the
  repository holds the script, never the blob.
- **ADR-4 Mesa from radv-xclipse.** Rebase its Xclipse changes on upstream Mesa
  in a local branch; do not write RADV support from scratch.
- **ADR-5 Every hardware write is cited.** As in the rest of this port, each
  PMU, sysreg, SMC or GPU register write names the vendor file and symbol it
  follows. Unknowns are listed in the work-stream report, most dangerous first.

## 5. Risks

| Risk | Effect | Mitigation |
|---|---|---|
| SMC 0x82000520 or the firmware signature check rejects our call path | GPU never boots firmware; project stops at M1 | WS-F tests the SMC alone in week 1; go/no-go at M1 |
| Missing G3D power sequence step (BG3D_PWRCTL polling) | Hang on first GPU register access | Staged loading with `stop_after`, as for PCIe; pre-check readouts |
| Bus seam touches too many amdgpu files | Merge conflicts, regressions on PCI | WS-B owns all bus edits; PCI build kept compiling in CI |
| Mesa expects Samsung family IDs or ioctls | M3 slips | S5 decided up front from radv-xclipse's code |
| GPU hangs require button resets | Slow iteration | Hardware tests run only with the user nearby; watchdog and pstore capture |
| Firmware redistribution licence | Cannot ship to others | Local extraction only (ADR-3) |
