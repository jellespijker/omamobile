<!-- SPDX-License-Identifier: MIT -->
# Xclipse 920 on the Galaxy S22 (r0s): hardware facts

Status: WS-0 extraction, 2026-12-04. Companion to [SPEC.md](SPEC.md) and
[PLAN.md](PLAN.md). Read-only facts; the decisions built on them are in the
kernel branch `gpu/ws0-contracts` (`exynos2200-r0s.dts`, GPU section).

Sources, abbreviated below:

- **DT**: the stock device tree, decompiled, `~/android/factory/r0s/ap/dts/base0.dts`
  (line numbers given as `DT:<line>`); board overlay `dtbo7.dts` as `DTBO7:<line>`.
- **V**: the Samsung vendor kernel for s5e9925, `~/omamobile-kernel/vendor-s5e9925`.
  `sgpu/` means `drivers/gpu/drm/samsung/sgpu/`; `cal-if/` means
  `drivers/soc/samsung/cal-if/`.

Values are copied, not measured on the phone. Anything inferred is marked
**inferred**.

## 1. The GPU node (stock `sgpu@16E00000`, DT:5200–5250)

| Property | Stock value | Meaning |
|---|---|---|
| compatible | `"samsung-sgpu,samsung-sgpu"` | matched by `sgpu/amdgpu_drv.c: sgpu_match` |
| reg[0] `gpu_smntarg` | 0x16e00000, 0x100000 | GC register aperture; `rmmio` (`sgpu/amdgpu_device.c: amdgpu_device_init`, resource 0) |
| reg[1] `gpu_doorbell` | 0x16f00000, 0x100000 | doorbells (`amdgpu_device.c: amdgpu_device_doorbell_init`, resource 1) |
| reg[2] `gpu_debug` | 0x16dc0000, 0x40000 | not mapped by any sgpu `.c` file |
| reg[3] `gpu_pm` | 0x16cd0000, 0x10000 | BG3D_PWRCTL; `adev->pm.pmu_mmio` (resource 3), used by IFPO (`sgpu/vangogh_lite_gc.c`) |
| reg[4] `gpu_sysreg` | 0x16c00000, 0x2000 | G3D sysreg; `adev->pm.sysreg_mmio` (resource 4) |
| interrupts | `<0x0 0x1d3 0x4 0x0>` | SPI 467, level high; one line, `platform_get_irq(pldev, 0)` (`sgpu/amdgpu_irq.c`) |
| interrupt-names | `"SGPU"` | |
| memory-region | `<&sgpu_rmem>` | section 3 |
| flags | 0x1e | `amdgpu_driver_load_kms(adev, flags)`: `flags & AMD_ASIC_MASK` is the asic type, CHIP_VANGOGH_LITE (sgpu's own `amd_asic_type.h`, not in the sparse checkout; **inferred** from `sgpu_kms_probe`). No `AMD_IS_APU` bit. |
| g3d_cmu_cal_id | 0xb04000d | ACPM DVFS domain 13 = G3D (section 4) |
| min_freq / max_freq | 0x49f98 / 0x13ed90 | 303000 kHz / 1306000 kHz |
| samsung,imgloader-s2mpu-support | present | firmware path through the hypervisor (section 3) |
| dma-coherent | present | |
| power-domains | `<&pd_g3dcore>` | section 2 |
| #cooling-cells | 2 | cooling device of the G3D thermal zone |
| mif_min_lock | `"421000 404000:1352000 500000:1716000 807000:2288000 903000:2535000 999000:2730000 1095000:3172000"` | vendor DVFS: MIF floor per GPU rate (kHz) |
| mif_cl_boost_min_lock | `"421000 404000:1014000 605000:1352000 807000:1539000 903000:1716000 999000:2028000"` | vendor DVFS |
| mo_scenario | `"default 404000:g3d_performance"` | vendor BTS scenario switch |
| llc_ways | `"0 605000:16"` | vendor LLC allocation above 605 MHz |
| gpu_power_coeff | 0x271 (625) | vendor IPA power model |
| ect-coeff-index | 3 | vendor |
| gpu_tmu | `<&tmuctrl_3>` | G3D TMU (section 5) |

The child nodes `gpu_smntarg`, `gpu_doorbell`, `gpu_debug`, `gpu_pm`,
`gpu_sysreg` repeat reg[0..4] with `device_type` set to their names.

Vendor-only properties (`mif_*`, `mo_scenario`, `llc_ways`, `gpu_power_coeff`,
`ect-coeff-index`, `flags`, `g3d_cmu_cal_id`) are not carried into the new
binding: the chip identity comes from the compatible, the clock from `clocks`.

Other things sgpu does with the windows at probe (`amdgpu_device_init`,
platform branch):

- `vangogh_lite_gc_set_sysregs()` (`sgpu/vangogh_lite_gc.c`): writes 0x6 at
  sysreg + 0x8 ("Enable MGCG").
- IFPO (`vangogh_lite_ifpo_init`): writes 0x2a to BG3D_PWRCTL_CTL2
  (pm + 0x4) inside RLC safe mode.
- BG3D_PWRCTL layout (`sgpu/vangogh_lite_reg.h`): CTL1 0x0, CTL2 0x4,
  STATUS 0x8 (GPU_READY bit 31), LOCK 0xc (GPU_RESET bit 0, GPU_READY bit 31,
  GPUPWRREQ_VALUE bit 30). RSMU_HARD_RESETB_GC is at GC aperture + 0x40008.

### New node (contract S1)

`gpu@16e00000`, compatible `samsung,exynos2200-xclipse920`; reg-names
`smn`, `doorbell`, `debug`, `pm`, `sysreg` in the stock order above;
`interrupts = <GIC_SPI 467 IRQ_TYPE_LEVEL_HIGH 0>`;
`clocks = <&acpm_ipc EXYNOS2200_CLK_ACPM_DVFS_G3D>` (= 13);
`power-domains = <&pd_g3dcore>`; `memory-region = <&sgpu_rmem>`;
`dma-coherent`; `#cooling-cells = <2>`. It is a node of the root, not of
`soc@0`, so the 32-bit `dma-ranges` of `soc@0` do not apply; sgpu sets a
44-bit DMA mask (`sgpu/gmc_v10_0.c: gmc_v10_0_sw_init`,
`dma_set_mask_and_coherent(adev->dev, DMA_BIT_MASK(44))`).

## 2. Power domain `pd_g3dcore` (DT:12164–12173)

| Property | Stock value | Meaning |
|---|---|---|
| compatible | `"samsung,exynos-pd"` | |
| reg | 0x15862280, 0x20 | PMU G3DCORE_CONFIGURATION (0x2280), G3DCORE_STATUS (0x2284) |
| cal_id | 0xb138000a | pmucal PD index 10 = PD_G3DCORE |
| need_smc | 0x16c10204 | D_TZPC_G3D (0x16c10000) + 0x204: the TZPC save/restore SMC argument, same pattern as HSI1 (0x11210204) |
| cmu_id | 0x16c30000 | CMU_G3DCORE (`cal-if/s5e9925/cmucal/cmucal-sfr.c`: `SFR_BLOCK(CMU_G3DCORE, 0x16c30000, 0x8000)`) |
| status | okay; no `pd-boot-on`, no `parent` | |

Also present: `dbgdev-pd-g3dcore` (DT:12396, debug only).

G3D block address map (all from `cal-if/s5e9925/pmucal/flexpmu_cal_p2vmap_s5e9925.h`
and `cmucal-sfr.c`):

| Address | Block |
|---|---|
| 0x16c00000 | G3D system registers (stock `gpu_sysreg`, 0x2000) |
| 0x16c10000 | D_TZPC_G3D (from `need_smc`) |
| 0x16c20000 | CMU_G3D (0x8000) |
| 0x16c30000 | CMU_G3DCORE (0x8000), holds PLL_G3D |
| 0x16c60000 | holds `dd_dump_config` (+0x700) |
| 0x16c80000 | holds `STR_MUX_CTRL_CORE_STR_MUX_CTRL` (+0x0) |
| 0x16cd0000 | BG3D_PWRCTL (stock `gpu_pm`) |
| 0x15bb0000 | GPUSRAMHOLD target (+0x800), reached through the debug core IPC, not MMIO |

### Vendor power sequences (`cal-if/s5e9925/pmucal/flexpmu_cal_local_s5e9925.h`)

Chip revision: `cal-if/s5e9925/cal_data.c: s5e9925_cal_data_init` replaces
`on`/`off` of PD_G3DCORE and PD_G3DIFPO by the `_evt1_1` lists when
`exynos_soc_info.main_rev && exynos_soc_info.sub_rev`; otherwise EVT1.0 lists.
Which one this phone is: **open** (see section 8).

`g3dcore_cmu_init` (run once at boot by pmucal):
1. PMU 0x3c14 SPARE_CTRL: set bits 0x7 (atomic set); wait bit 7 == 0.
2. 0x16c60700 dd_dump_config bit 0 = 1.

`g3dcore_on` (EVT1.0):
1. PMU 0x3ef0 V_PWREN: atomic set 0xa; wait PMU 0x0a10 VGPIO_TX_MONITOR bit 7 == 1; delay 100 (0x64) us.
2. PMU 0x2280 G3DCORE_CONFIGURATION bit 0 = 1; wait 0x2284 bit 0 == 1.
3. GPUSRAMHOLD 0x15bb0800 value 0x11 (`PMUCAL_GPUSRAMHOLD`: `adv_tracer_ipc_ramhold_ctrl(true, true)`, `cal-if/pmucal/pmucal_rae.c`).
4. BG3D_PWRCTL_CTL2 (0x16cd0004) bits 5:0: 0x12 if CTL2 bit 5 is 0, 0x2a if bit 5 is 1.
5. Wait BG3D_PWRCTL_STATUS (0x16cd0008) bit 1 == 1.
6. 0x16c60700 bit 0 = 1; 0x16c80000 bit 0 = 1; CMU_G3DCORE 0x860 (G3D_HCHGEN_CLKMUX_CORE) bit 0 = 1.

`g3dcore_on_evt1_1`: first PLL_CON0_PLL_G3D (0x16c30100) bit 4 = 0 and
PLL_CON1_PLL_G3D (0x16c30104) = 0x38000002; then step 1 with a 60 (0x3c) us
delay; **no** PMU G3DCORE_CONFIGURATION write and **no** GPUSRAMHOLD; then
steps 4–6.

`g3dcore_off` (EVT1.0): CMU_G3DCORE 0x100c (G3D delay mux) bit 0 = 0;
0x860 bit 0 = 0; 0x16c80000 bit 0 = 0; PMU 0x0764 PGS_G3DRET bits 20:19 = 3
if G3DCORE_STATUS bit 0 == 0; CTL2 bits 5:0 = 0x10; wait STATUS bits 1:0 == 0;
PMU 0x2280 bit 0 = 0; wait 0x2284 bit 0 == 0.
`g3dcore_off_evt1_1`: the same without the PMU 0x2280 write (it only waits).
`g3dcore_ifpo_off(_evt1_1)`: as `off` but CTL2 = 0x29 and no PGS_G3DRET.

`g3dcore_save`: saves CMU_G3DCORE 0x100c, PLL_CON0 bit 4 (then waits
PLL_CON0 bit 16 == 0) and PLL_CON1, conditional on G3DCORE_STATUS.

So on EVT1.1 the GPU powers up through BG3D_PWRCTL, not through the PMU's
G3DCORE_CONFIGURATION, and PMU V_PWREN bits 0xa precede it. WS-P owns this.

TZPC call around the switch: `drivers/soc/samsung/exynos-pd/exynos-pd_el3.c`
(`exynos_pd_tz_restore`/`_save`) with `need_smc`, already implemented for
HSI1 in `exynos-pm-domains.c` (`EXYNOS_SMC_CMD_PREPARE_PD_ONOFF`).

S2MPU: the stock `s2mpu` node (DT:9547) lists instance 38 `"G3D"` (fault
interrupt SPI 639, 0x27f) and subsystems 7 `"G3D_TMR"` and 13 `"G3D_NORMAL"`.
Stock config has `CONFIG_EXYNOS_S2MPU_PD=y`
(`arch/arm64/configs/s5e9925_defconfig`), so the hypervisor's S2MPU state for
the G3D instance is likely backed up/restored around power switches as for
HSI1 (**inferred**; WS-P to confirm with `EXYNOS_HVC_GET_S2MPU_PD_BITMAP`).

### New node (contract S1)

`pd_g3dcore: power-domain@2280` under `&pmu_system_controller`, compatible
`samsung,exynos2200-g3d-pd`, `reg = <0x2280 0x20>`, `label = "g3dcore"`,
`samsung,dtzpc = <&dtzpc_g3d>` (0x16c10000), `samsung,cmu-syscon =
<&cmu_g3dcore>` (0x16c30000, 0x8000), `samsung,sysreg = <&syscon_g3d>`
(0x16c00000, 0xe0000: covers 0x16c60700, 0x16c80000 and BG3D_PWRCTL as
offsets 0x60700, 0x80000, 0xd0004/0xd0008). Disabled in the board file.

## 3. Firmware region `sgpu_rmem` (DT:52–56) and loading

| Property | Stock value |
|---|---|
| compatible | `"exynos,sgpu_rmem"` |
| reg | `<0x0 0x8ff00000 0xe0000>` (896 KiB) |
| no-map | **absent** in stock |

The port already reserved it (`sgpu@8ff00000`, `no-map`); it is now labelled
`sgpu_rmem` and lives in the GPU section of `exynos2200-r0s.dts`, still
always reserved. Because it is `no-map`, the loader must `memremap()` it;
sgpu's `sgpu_rmem_remap()` uses `phys_to_page()` + `vmap()` and would not
work on a `no-map` region.

Loader (`sgpu/gfx_v10_0.c: gfx_v10_0_rlc_backdoor_autoload_buffer_init`):
1. `of_reserved_mem_lookup(memory-region)`; `rlc_autoload_gpu_addr` = region
   base (the GPU sees the image at its physical address), size = region size.
2. With `CONFIG_EXYNOS_IMGLOADER` (stock: `=m`): `imgloader_boot()` with
   name `"G3D_TMR"`, fw_id 0. `mem_setup` (`g3d_imgloader_mem_setup`) does
   `request_firmware_into_buf("sgpu/vangogh_lite_unified.bin")`, falling back
   to the built-in `unified_firmware[]` array; bin size =
   `sizeof(unified_firmware)`, mem size = 0xe0000.
3. Because the DT has `samsung,imgloader-s2mpu-support`
   (`drivers/soc/samsung/imgloader.c: imgloader_parse_dt` overrides the
   driver's `s2mpu_support = false`), imgloader then makes two hypervisor
   calls (`drivers/soc/samsung/exynos-s2mpu.c`,
   `include/soc/samsung/exynos-hvc.h`):
   - HVC 0xC6000110 `HVC_FID_VERIFY_SUBSYSTEM_FW`
     (a1 = fw_id << 32 | subsystem index 7 (`"G3D_TMR"`), a2 = 0x8ff00000,
     a3 = image size, a4 = 0xe0000);
   - HVC 0xC6000111 `HVC_FID_REQUEST_FW_STAGE2_AP` (a1 = 7).
4. Only when `CONFIG_EXYNOS_S2MPU` is **not** set does sgpu instead call
   SMC 0x82000520 (a1 = 0x10000, a2 = base, a3 = size). Stock has
   `CONFIG_EXYNOS_S2MPU=m`, so stock takes the HVC path above.
5. Boot trigger (`gfx_v10_0_fw_init`): SMC 0x82000520 with a1..a3 = 0, up
   to 10 tries. Return 0: wait for RLC autoload complete. Return 65538
   (`ALREADY_DONE`): read `RLC_RLCS_BOOTLOAD_STATUS`, OK if bits 31:30 set.
   On failure: `SMC_CMD_REG` (-101) with `SMC_REG_ID_SFR_W(addr)` =
   `(1 << 30) | (addr >> 2)` for addr = GC aperture + 0x40008
   (RSMU_HARD_RESETB_GC), value 0 (reset hold), then retry after 1 ms.

Image header offsets (`gfx_v10_0.c`): version at 0xd8000 (bytes +3/+2/+1 =
major/minor/option), CL version at 0xd8038.

SPEC.md says SMC 0x82000520 "sets the region up in TrustZone"; on stock it
is the S2MPU HVC pair that does, and 0x82000520(0,0,0) starts the boot. WS-F
should test both orders.

## 4. G3D clock (ACPM DVFS)

- `cal-if/s5e9925/acpm_dvfs_s5e9925.h: enum acpm_dvfs_id`: MIF = 0 (`ACPM_VCLK_TYPE`
  base), INT 1, CPUCL0 2, CPUCL1 3, CPUCL2 4, NPU 5, DSU 6, DISP 7, AUD 8,
  CP_CPU 9, CP 10, CP_EM 11, CP_MCW 12, **G3D 13**, INTCAM 14, …
- `cal-if/cmucal.h`: `ACPM_VCLK_TYPE` = 0x0B040000, so the stock cal id
  0xb04000d (sgpu `g3d_cmu_cal_id`, also `xperf cal-id-g3d` DT:14989 and
  `exynos-gpu-profiler cal-id` DT:15217) is domain 13.
- `acpm_vclk_list`: G3D has margin `MARGIN_G3D` and the last field 1 (same as
  the CPU clusters and DSU/AUD).
- ASV group for G3D: `asv_g_spec(g3d, GET_IDX(G3D), 0x1000901C, 8)`.
- Stock range 303–1306 MHz (DT `min_freq`/`max_freq`); the level table
  comes from ECT/fvmap at runtime, not from the DT.
- Supply: S2MPS25 BUCK4/5/6 `vdd_g3d_ph1..3` (DTBO7:2617–2645), 400000–1300000 uV,
  always-on, set by ACPM with the DVFS level.
- New binding id: `EXYNOS2200_CLK_ACPM_DVFS_G3D` = 13 in
  `include/dt-bindings/clock/samsung,exynos2200-acpm.h`. `clk-acpm.c`
  registers clock *i* as domain *i* without gaps, so WS-P either registers
  domains 5–12 (read-only) or adds id mapping.

## 5. Thermal

- Sensor: `tmuctrl_3: G3D@10080000` (DT:8746), `samsung,exynos-tmu-v2`,
  id 3, PI thermal (`use-pi-thermal`, all gains 0), polling 20 ms on / 1000 ms
  off. In this port: `<&acpm_tmu 3>` (ACPM TMU sensor 3 = G3D).
- Zone `gpu_thermal: G3D` (DT:9041), `zone_name = "G3D_THERMAL"`, sensor
  `tmuctrl_3`, polling 0. Trips (mC, hysteresis, type):

| Trip | Temperature | Hyst. | Type |
|---|---|---|---|
| gpu-cold | 20000 | 5000 | active |
| gpu-switch-on | 65000 | 2000 | active |
| gpu-control-temp | 70000 | 5000 | passive |
| gpu-alert0 | 95000 | 5000 | active |
| gpu-alert1 | 100000 | 5000 | passive |
| gpu-alert2 | 105000 | 5000 | passive |
| gpu-alert3 | 110000 | 5000 | active |
| gpu-hot | 115000 | 5000 | hot |

- Cooling map: `map0`, trip `gpu_control_temp`, `cooling-device = <&sgpu 0 0>`.
- The G3D zone is not yet in this port's `thermal-zones`; WS-D adds it.

## 6. UAPI facts for WS-M and WS-C (contract S5)

From sgpu (`sgpu/amdgpu_kms.c`, `sgpu/nv.c`, `sgpu/amdgpu_drv.c`) and the
vendor UAPI header `include/uapi/drm/amdgpu_drm.h`.

**Driver identity**
- DRM driver name `"amdgpu"`, desc `"AMD GPU"` (`sgpu/amdgpu_drv.h`).
- KMS version 3.40.0 (`amdgpu_drv.c: KMS_DRIVER_MAJOR/MINOR/PATCHLEVEL`).

**AMDGPU_INFO_DEV_INFO** (`amdgpu_kms.c: amdgpu_info_ioctl`)
- `device_id` = 0x73A0 (`sgpu_kms_probe`: set when the asic type is
  CHIP_VANGOGH_LITE; also the PCI id table entry `{0x1002, 0x73A0}`).
- `chip_rev` = `adev->rev_id` = the whole GRBM_CHIP_REVISION register
  (`nv_get_rev_id` → `nbio_v2_3_get_chip_revision`: `RREG32_SOC15(GC, 0,
  mmGRBM_CHIP_REVISION)`), not a small revision number.
- GRBM_CHIP_REVISION layout (`sgpu/amdgpu.h`): [31:24] generation,
  [23:16] model (0x60 = "Premium"), [15:8] EVT (1 = EVT0, 2 = EVT1),
  [7:0] minor (EVT1.1 = 0x0201). The emulation default is 0x00600200.
- `family` (`nv.c: amdgpu_get_family_mgfx`): generation 0 (MGFX0) →
  `AMDGPU_FAMILY_VGH` (144); generation 1 (MGFX1) → `AMDGPU_FAMILY_MGFX`
  (147, not in mainline; 147 is unused in mainline's list).
- `external_rev` (`nv.c: nv_common_hw_init`): MGFX0 → 0x80; MGFX1 → 0x0A.
  Anything else fails hw_init.
- The Exynos 2200 is expected to be MGFX0, so family 144 and external_rev
  0x80 (**inferred**: sgpu turns IFPO on for `AMDGPU_IS_MGFX0_EVT1_1`, and
  the s5e9925 cal-if has EVT1.1-specific G3D sequences; confirm by reading
  GRBM_CHIP_REVISION at M0).
- `ids_flags`: no `AMDGPU_IDS_FLAGS_FUSION` (stock `flags` = 0x1e has no
  APU bit); PREEMPTION only with `amdgpu_mcbp`; TMZ per `amdgpu_is_tmz`.
- `vram_type`, `vram_bit_width` from gmc; VRAM: sgpu forces GTT
  (`amdgpu_device_check_arguments`: `amdgpu_force_gtt = 1`,
  `amdgpu_discovery = 0`, `amdgpu_dpm = 0`, `amdgpu_async_gfx_ring = 1`,
  `amdgpu_vm_update_mode = 3`).
- `AMDGPU_INFO_VRAM_USAGE`/`VIS_VRAM_USAGE` return 0; `AMDGPU_INFO_VRAM_GTT`
  returns all zeros (also `gtt_size`); `AMDGPU_INFO_MEMORY` leaves the VRAM
  heaps zero (GTT part as usual).
- `AMDGPU_INFO_HW_IP_INFO` for GFX: `hw_ip_version_major/minor` from the IP
  block, `gfx_v10_0_ip_block` = 10.0. sgpu has no `ip_discovery_version`.
- gfx config for VANGOGH_LITE (`gfx_v10_0.c: gfx_v10_0_gpu_early_init`):
  `max_hw_contexts` 8, `sc_prim_fifo_size_frontend` 0x20, `_backend` 0x100,
  `sc_hiz_tile_fifo_size` 0, `sc_earlyz_tile_fifo_size` 0x4C0;
  `GB_ADDR_CONFIG` read from the hardware (or `GB_ADDR_CONFIG_VAL` in emulation).

**Samsung ioctls** (vendor `amdgpu_drm.h`, "not upstream"; table in
`amdgpu_kms.c: amdgpu_ioctls_kms`, all `DRM_AUTH|DRM_UNLOCKED|DRM_RENDER_ALLOW`)

| Nr | Name | Argument | Purpose |
|---|---|---|---|
| 0x5d | `DRM_IOCTL_SGPU_INSTANCE_DATA` (IOWR) | `union drm_sgpu_instance_data` (in: op, handle; out: handle); ops CREATE 1, DESTROY 2 | per-instance handle for memory profiling |
| 0x5e | `DRM_IOCTL_AMDGPU_WGP_GATING` (IOWR) | `union drm_amdgpu_wgp_gating` (in: op, flags, value; out: wgp_aon {number, bitmap[4][4]} or wgp_status {bitmap[4][4]}); ops WGP_CLOCK_ON 1, WGP_AON 2, WGP_STATUS 3 | static WGP power gating control |
| 0x5f | `DRM_IOCTL_SGPU_MEM_PROFILE_ADD` (IOWR) | `struct drm_sgpu_mem_profile_add` {u64 buffer, u32 len, u32 instance_data_handle} | user space hands a memory breakdown, shown in debugfs |

None collide with mainline numbers (mainline uses 0x00–0x1A).

**Other vendor UAPI differences from mainline**
- CS chunk ids: `AMDGPU_CHUNK_ID_MEMTRACK_HTILE_WA` 0x0A (**collides** with
  mainline `AMDGPU_CHUNK_ID_CP_GFX_SHADOW` 0x0a), `AMDGPU_CHUNK_ID_TIME` 0x10,
  `AMDGPU_CHUNK_ID_MIN_FREQ_LOCK` 0x12, `AMDGPU_CHUNK_ID_MODE1` 0x13.
- IB flags: `AMDGPU_IB_FLAG_PERF_COUNTER` (1 << 7), `AMDGPU_IB_FLAG_SQ_THREAD_TRACE` (1 << 8).
- CTX flags: `AMDGPU_CTX_FLAGS_IFH` (1 << 0), `AMDGPU_CTX_FLAGS_SECURE` (1 << 1)
  in `drm_amdgpu_ctx_in.flags`.
- GEM: `AMDGPU_GEM_CREATE_SHADOW` (1 << 4) (removed from mainline, bit unused
  there); `AMDGPU_GEM_METADATA_OP_GET_BO_FLAGS` 3.
- `AMDGPU_FAMILY_MGFX` 147.

WS-M decides per item whether radv-xclipse/radeonsi-xclipse use it; any
user of chunk id 0x0A must be changed, since mainline gives it another meaning.

## 7. Binding and DTS delivered (kernel branch `gpu/ws0-contracts`)

- `Documentation/devicetree/bindings/gpu/samsung,exynos2200-xclipse.yaml`
- `include/dt-bindings/clock/samsung,exynos2200-acpm.h`: `EXYNOS2200_CLK_ACPM_DVFS_G3D` 13
- `arch/arm64/boot/dts/exynos/exynos2200-r0s.dts`: GPU section at the end
  (`sgpu_rmem`, `dtzpc_g3d`, `cmu_g3dcore`, `syscon_g3d`, `pd_g3dcore`, `gpu`)
- `arch/arm64/boot/dts/exynos/exynos2200-r0s-gpu.dts`: radio variant plus
  `pd_g3dcore` and `gpu` enabled; in the Makefile as `exynos2200-r0s-gpu.dtb`.

## 8. Open questions (most dangerous first)

1. **EVT1.0 or EVT1.1?** The G3D power-on sequence differs (PLL_G3D setup,
   PMU G3DCORE_CONFIGURATION write, GPUSRAMHOLD). The port's chip-id driver
   or the GRBM_CHIP_REVISION minor byte at M0 decides; until then WS-P must
   not guess.
2. **Firmware hand-off path.** Stock uses HVC VERIFY_SUBSYSTEM_FW +
   REQUEST_FW_STAGE2_AP for `"G3D_TMR"`, not SMC 0x82000520 with 0x10000.
   Whether the hypervisor in this boot chain accepts the HVC pair from
   mainline, and whether the SMC variant is refused when S2MPU is active,
   is unknown.
3. **GPUSRAMHOLD** goes through the debug core (`adv_tracer_ipc_ramhold_ctrl`),
   which this port has no driver for. On EVT1.0 it is part of power-on.
4. **S2MPU for G3D** (instance 38): whether the domain needs the
   hypervisor's backup/restore like HSI1, and whether the G3D S2MPU allows
   DMA above 4 GiB.
5. **PMU V_PWREN 0xa / VGPIO_TX_MONITOR**: shared PMU registers (atomic set);
   what else uses them is not checked.
6. **DMA above 4 GiB**: the node is outside `soc@0`'s 32-bit window on the
   strength of sgpu's 44-bit mask; if faults appear, move it into `soc@0`.
7. `clk-acpm` has no clocks 5–12, so id 13 needs the driver change in WS-P
   before `clocks` resolves; until then the GPU probe defers.
8. Bindings not owned by WS-0 and not yet updated: `pd-samsung.yaml` lacks
   `samsung,exynos2200-g3d-pd`; `samsung,exynos-sysreg.yaml` lacks
   `samsung,exynos2200-g3d-sysreg`; `samsung,exynos2200-cmu-g3dcore` and
   `samsung,exynos2200-dtzpc` have no binding (as for HSI1).
9. `gpu_debug` (0x16dc0000) is unused by sgpu; kept for completeness.
