<!-- SPDX-License-Identifier: MIT -->
# Xclipse 920 on the Galaxy S22 (r0s): S5 UAPI contract

Status: draft, 2026-12-04. Owner: WS-M (Mesa). Implemented by WS-C (chip) and WS-B (bus).
Companion to [SPEC.md](SPEC.md) §3.1 S5, [PLAN.md](PLAN.md) and WS-0's [HW.md](HW.md) §6
(reconciled in §6 below).

This is what the kernel must report through the unchanged amdgpu UAPI so that the Mesa
branch `xclipse-linux` (RADV, radeonsi, Zink on RADV) and stock `libdrm_amdgpu` work. It
mirrors what Samsung's `sgpu` reports, because that is what the user-space forks were
developed and tested against, except where sgpu reports something false (TMZ) or something
Mesa needs and sgpu leaves out.

Notation: **sgpu** = `~/omamobile-kernel/vendor-s5e9925/drivers/gpu/drm/samsung/sgpu/`,
**uapi** = `~/omamobile-kernel/vendor-s5e9925/include/uapi/drm/amdgpu_drm.h`,
**mainline** = `~/omamobile-kernel/linux/drivers/gpu/drm/amd/amdgpu/`,
**mesa** = `~/omamobile-gpu/mesa` on branch `xclipse-linux` (upstream main `fa7cf3171a1`),
**libdrm** = `~/omamobile-gpu/libdrm` (upstream main `92e145ce`). Line numbers are for those
trees as of 2026-12-04.

## 1. Summary

- The kernel reports the chip **exactly as sgpu does**: `family = AMDGPU_FAMILY_VGH` (144),
  `device_id = 0x73A0`, `chip_rev` = raw `GRBM_CHIP_REVISION`, `external_rev = 0x80`.
  Mesa keys the whole Xclipse path on `family == VGH && device_id == 0x73a0`
  (mesa `src/amd/common/ac_gpu_info.c:837`).
- GFX IP version major.minor **10.3** (any revision).
- **No VRAM**, **no APU flag**: VRAM size 0, everything in GTT, `ids_flags` without
  `FUSION`, `PREEMPTION` and `TMZ`.
- GFX ring and at least one compute ring; no SDMA, VCN, UVD, VCE, JPEG.
- `AMDGPU_INFO_FW_VERSION` for ME, PFP and MEC must succeed (Mesa fails init otherwise).
- `READ_MMR_REG` must answer `GB_ADDR_CONFIG` at dword `0x263e`.
- **None of the Samsung ioctls 0x5d–0x5f is needed.** Neither user-space fork calls them,
  nor any other sgpu-only UAPI addition. WS-C does not implement them.
- The device is a **platform device**: libdrm reports `DRM_BUS_PLATFORM`. Mesa patch 1
  (`amd: support amdgpu GPUs on a platform bus`) handles that; the kernel must still fill the
  fields mainline takes from `adev->pdev` (§3.1).

## 2. Queries Mesa makes at device init, and which are fatal

From mesa `src/amd/common/ac_gpu_info.c` `ac_query_gpu_info()` and libdrm
`amdgpu/amdgpu_gpu_info.c` `amdgpu_query_gpu_info_init()` (called from
`amdgpu_device_initialize()`, `amdgpu/amdgpu_device.c:303`):

| Query | Fatal if it fails | Where |
|---|---|---|
| DRM version ≥ 3.59 (`drm_minor`) | yes | mesa `ac_gpu_info.c:1552`, `amd_family.h:17`; mainline reports 3.64 (`amdgpu_drv.c:131`), sgpu 3.40 (see §6) |
| `drmGetDevice2()` | yes for RADV (`require_pci_bus_info`) | mesa `ac_linux_drm.c:1092` (patched to accept a platform bus) |
| syncobj (`DRM_CAP_SYNCOBJ`) | yes | mesa `ac_gpu_info.c:1560-1562` |
| `AMDGPU_INFO_DEV_INFO` | yes | mesa `ac_gpu_info.c:1572`, libdrm `amdgpu_gpu_info.c:167` |
| `AMDGPU_INFO_READ_MMR_REG` 0x263e (GB_ADDR_CONFIG) | yes | libdrm `amdgpu_gpu_info.c:238` |
| `AMDGPU_INFO_HW_IP_INFO` per IP | no (skipped on error) | mesa `ac_gpu_info.c:1591` |
| `AMDGPU_INFO_HW_IP_COUNT` | no | mesa `ac_gpu_info.c:1597` |
| `AMDGPU_INFO_FW_VERSION` ME, MEC, PFP | yes | mesa `ac_gpu_info.c:1602-1621` |
| `AMDGPU_INFO_FW_VERSION` VCN/VCE/UVD/SDMA | only if that IP reports rings | mesa `ac_gpu_info.c:1623-1661` |
| `amdgpu_query_sw_info(address32_hi)` (from `DEV_INFO.high_va_offset`) | yes | mesa `ac_gpu_info.c:1663` |
| `AMDGPU_INFO_MEMORY` | yes | mesa `ac_gpu_info.c:1671` |
| `AMDGPU_INFO_MAX_IBS` | no (estimated) | mesa `ac_gpu_info.c:1765` |
| `AMDGPU_INFO_TIMESTAMP` | no, but timestamps/queries are wrong without it | RADV/radeonsi queries |
| `AMDGPU_INFO_VRAM_GTT`, `*_USAGE` | no | budget reporting |

## 3. Values

### 3.1 `AMDGPU_INFO_DEV_INFO` (`struct drm_amdgpu_info_device`)

Mainline fills it in mainline `amdgpu_kms.c:932-1075`. Two fields come from `adev->pdev`
(lines 941, 944), which is NULL for a platform device: **WS-B must supply them** (bus seam S3).

| Field | Value | Source / reason |
|---|---|---|
| `device_id` | **0x73A0** | sgpu `amdgpu_drv.c:1830-1831` (`adev->device_id = 0x73A0`), reported at sgpu `amdgpu_kms.c:736`. Mesa: `ac_gpu_info.c:837`. Mainline reads `adev->pdev->device` (`amdgpu_kms.c:941`). |
| `pci_rev` | **0** | sgpu leaves it 0 (`amdgpu_kms.c:735` memset, never set). libdrm's marketing name is looked up by (`device_id`, `pci_rev`); the libdrm branch adds `73A0, 00, Samsung Xclipse 920`. Mainline reads `adev->pdev->revision` (`amdgpu_kms.c:944`). |
| `chip_rev` | **raw `GRBM_CHIP_REVISION`**, 0x00600201 on the S22 Ultra (MGFX0, EVT1.1) | sgpu `nv.c:946` `adev->rev_id = nv_get_rev_id()` → `nbio_v2_3.c:65-68` reads `mmGRBM_CHIP_REVISION`. The 0x00600201 value is from radv-xclipse's measurements (`ac_gpu_info.c` comment, model table). Mesa only uses it for logging and the drm-shim entry. |
| `external_rev` | **0x80** | sgpu `nv.c:962-963` (`AMDGPU_IS_MGFX0` → 0x80). Must be in `AMDGPU_VANGOGH_RANGE` 0x01–0xFF (mesa `src/amd/addrlib/src/amdgpu_asic_addr.h:99`), or Mesa refuses the chip (`ac_gpu_info.c:798`) and addrlib cannot be created. |
| `family` | **144 (`AMDGPU_FAMILY_VGH`)** | sgpu `nv.c:951` → `amdgpu_get_family_mgfx()` `nv.c:929-937` (MGFX0 → VGH). Not 147 (`AMDGPU_FAMILY_MGFX`, uapi:1130): that is the 530/940 and addrlib does not know it. |
| `num_shader_engines` | 1 | sgpu `vangogh_lite_gpu_info.h` (gpu_info table) parsed at sgpu `amdgpu_device.c:1881` |
| `num_shader_arrays_per_engine` | 1 | same, `amdgpu_device.c:1883` |
| `num_cu_per_sh` | 6 | same, `amdgpu_device.c:1882` |
| `cu_active_number`, `cu_bitmap`, `cu_ao_mask`, `cu_ao_bitmap` | from hardware (`gfx_v10_0_get_cu_info`), expected 6 CUs, bitmap 0x3f in SE0/SH0 | as mainline |
| `enabled_rb_pipes_mask`, `num_rb_pipes` | from hardware (`gfx_v10_0_setup_rb`); gpu_info says 3 RBs per SE | Mesa sizes occlusion-query slots and binning from these: they must match the hardware. |
| `num_tcc_blocks` | **4** | gpu_info `gc_num_tccs`, sgpu `amdgpu_device.c:1885`. 0 disables GL2 colour caching in Mesa and breaks images (radv-xclipse's workaround for old sgpu firmware). |
| `tcc_disabled_mask` | 0 | |
| `num_shader_visible_vgprs` | 1024 | gpu_info `gc_num_gprs` |
| `max_gs_waves_per_vgt` | 32 | gpu_info |
| `gs_vgt_table_depth` | 32 | gpu_info |
| `gs_prim_buffer_depth` | 1792 | gpu_info |
| `gc_double_offchip_lds_buf` | 1 | gpu_info |
| `wave_front_size` | 32 | gpu_info |
| `num_hw_gfx_contexts` | 8 | sgpu `gfx_v10_0.c:4778` |
| `gpu_counter_freq` | **25600** (kHz, 25.6 MHz) | sgpu `nv.c:143-150` (`get_xclk` returns 2560, ×10 at `amdgpu_kms.c:743`). Must match the counter that `AMDGPU_INFO_TIMESTAMP` reads (§3.6). 0 makes Mesa print "clock crystal frequency is 0" and all timestamps wrong. |
| `max_engine_clock`, `max_memory_clock`, `min_*` | the G3D DVFS range when WS-D exists; until then any non-zero value | informational in Mesa |
| `ids_flags` | **0** apart from `GANG_SUBMIT` (mainline sets it, harmless; Mesa does not use gang submit on this chip) and `CONFORMANT_TRUNC_COORD` if the GC programming sets it | see below |
| `ids_flags & FUSION` | **clear** | sgpu never sets `AMD_IS_APU` for `CHIP_VANGOGH_LITE` (`amdgpu_drv.c:1238`), so `has_dedicated_vram` is true while VRAM is 0. The Mesa branch's memory layout (single DEVICE_LOCAL GTT heap) is built for exactly that; setting FUSION switches RADV to the APU two-heap split, which radv-xclipse reports broke command buffer writes. |
| `ids_flags & PREEMPTION` | **clear** | sgpu `amdgpu_mcbp = 0` (`amdgpu_drv.c:150`). Mainline default for GFX10 is off (`amdgpu_device.c:3676-3684`, `amdgpu_mcbp` default −1). Mesa also forces register shadowing off on this chip. |
| `ids_flags & TMZ` | **clear** | there is no PSP. sgpu reports it anyway (`amdgpu_tmz = 1`, `amdgpu_drv.c:155`; `amdgpu_gmc.c:417-425`) and any encrypted allocation then panics sgpu. Mainline `amdgpu_gmc_tmz_set()` (`amdgpu_gmc.c:929-990`) leaves it off for every GC 10.3.x except 10.3.7 — **do not use GC 10.3.7**. Mesa also ignores the flag on this chip. |
| `vram_type`, `vram_bit_width` | 0, 0 (as sgpu, `gmc_v10_0.c:1083-1087` never queries atomfirmware for this chip) or LPDDR5/64 | informational |
| `virtual_address_offset`, `virtual_address_max`, `high_va_offset`, `high_va_max`, `virtual_address_alignment`, `pte_fragment_size`, `gart_page_size` | as mainline computes them for a 48-bit GFX10 VM | `high_va_offset` must be non-zero: Mesa derives `address32_hi` from it and places shaders and descriptors in the high 32-bit window. |
| `pa_sc_tile_steering_override` | as mainline | |
| `tcp_cache_size`, `gl1c_cache_size`, `gl2c_cache_size`, `mall_size`, `num_sqc_per_wgp`, `sqc_*` | 0 is fine | Mesa only reads them on GFX11+ (`ac_gpu_info.c` `ac_fill_memory_info`) |
| `userq_ip_mask` | 0 | no user queues |
| `shadow_size`, `csa_size` | 0 | no `get_gfx_shadow_info` |

### 3.2 `AMDGPU_INFO_HW_IP_INFO` / `HW_IP_COUNT`

Mainline `amdgpu_kms.c:434-636` (`amdgpu_hw_ip_info`).

| IP | `HW_IP_COUNT` | `available_rings` | version |
|---|---|---|---|
| GFX | 1 | **0x1** | `ip_discovery_version` = `IP_VERSION_MAJ_MIN_REV(GC_HWIP)` (mainline `amdgpu_kms.c:600-603`) must be **10.3.x** |
| COMPUTE | 1 | **≥ 0x1**, 0xf as sgpu (4 compute rings, sgpu `gfx_v10_0.c:8888-8890`, capped by `amdgpu_ctx_num_entities`) | same block, same version |
| DMA (SDMA), UVD, VCE, VCN, JPEG, VPE | **0** | 0 (no block; mainline returns a zeroed result, `amdgpu_kms.c:590-591`) | — |

- **GC version.** Mesa maps major.minor to `gfx_level` (`ac_gpu_info.c:805-829`): 10.3 →
  `GFX10_3`. The revision is only used as RGP stepping (`ac_rdf_rgp_writer.c:112`), so WS-C
  may choose it. Do not report 10.4 (Mesa: "Unknown gfx version") or 10.3.7 (TMZ on by
  default). sgpu itself reports `ip_discovery_version` 0 and block version 10.0
  (`gfx_v10_0.c:12317-12321`); Mesa corrects VGH 10.0 to 10.3 (`ac_gpu_info.c:533-545`), so
  either form works.
- `ib_start_alignment` / `ib_size_alignment`: 32/32 as mainline.
- An SDMA ring must not be reported: RADV would create a transfer queue on it.

### 3.3 `AMDGPU_INFO_MEMORY` and `AMDGPU_INFO_VRAM_GTT` (UMA, no VRAM)

| Field | Value |
|---|---|
| `vram.total_heap_size`, `usable_heap_size`, `max_allocation`, `heap_usage` | **0** |
| `cpu_accessible_vram.*` | **0** |
| `gtt.total_heap_size` | the GTT size (system RAM the GPU may map); mainline default `amdgpu_gtt_size` |
| `gtt.usable_heap_size` | total − pinned |
| `gtt.max_allocation` | usable × 3/4 |
| `VRAM_GTT.vram_size`, `vram_cpu_accessible_size` | **0** |
| `VRAM_GTT.gtt_size` | the GTT size (sgpu returns **0** here, see §6; Mesa does not read `VRAM_GTT`) |
| `VRAM_USAGE`, `VIS_VRAM_USAGE` | 0 |

sgpu does this by skipping the VRAM fields for `CHIP_VANGOGH_LITE` (sgpu `amdgpu_kms.c:598-609`,
`624-641`, `642-682`). Mainline computes them from `adev->gmc.real_vram_size` and
`visible_vram_size` (mainline `amdgpu_kms.c:824-875`), so WS-C gets the same result by keeping
both at 0. Note `real_vram_size - AMDGPU_VM_RESERVED_VRAM` underflows when VRAM is 0
(mainline `amdgpu_kms.c:827-829`, `848-850`): WS-C must clamp it, or the u64 wraps to a huge
VRAM size and Mesa builds a VRAM heap.

Mesa consequences (all in the Mesa branch): `max_heap_size` falls back to GTT
(`ac_gpu_info.c:585-588`), RADV exposes one DEVICE_LOCAL GTT heap
(`radv_physical_device.c`, `gtt_only`), and both winsyses place internal VRAM requests in
write-combined GTT.

**GEM placement.** User space can still ask for `AMDGPU_GEM_DOMAIN_VRAM` (stock radv-xclipse
binaries, libdrm tests, other drivers). sgpu forces GTT (`amdgpu_force_gtt`,
`amdgpu_device.c:1420-1427`, `amdgpu_object.c:1628`). Mainline already retries a VRAM-only
GEM_CREATE with GTT added when it fails (`amdgpu_gem.c:480-489`), which covers a 0-sized
VRAM manager; WS-C should make sure such a request ends in GTT, not `-ENOMEM`.

**Caching.** radv-xclipse found that code written through a cached CPU mapping of GTT is not
seen by the GPU's instruction fetch; the Mesa branch maps shader arenas and VRAM-class
allocations write-combined (`AMDGPU_GEM_CREATE_CPU_GTT_USWC`). WS-C must honour USWC on
arm64 (write-combined page attributes). Cached GTT (HOST_CACHED Vulkan types) relies on the
GPU snooping CPU caches, which SPEC §2 says the `dma-coherent` GPU does; this is unverified
on hardware.

### 3.4 `AMDGPU_INFO_READ_MMR_REG`

libdrm reads `GB_ADDR_CONFIG` at dword **0x263e** on every `amdgpu_device_initialize()`
(libdrm `amdgpu_gpu_info.c:238`); for `family_id ≥ AI` nothing else. 0x263e is
`GC_BASE__INST0_SEG0` (0x1260, `vangogh_lite_ip_offset.h:21`) + `mmGB_ADDR_CONFIG`, so the
Xclipse IP base table must put GC segment 0 at **0x1260**, and the register must be on the
allow list (sgpu `nv.c:224`, mainline `nv.c:355`).

- Value: **0x142** (4 pipes, 2 packers, 256 B interleave). sgpu reads it from hardware
  (`gfx_v10_0.c:4786`) with 0x142 as the no-hardware fallback (`gfx_v10_0.c:173`).
- Mainline answers it from `adev->gfx.config.gb_addr_config` without an MMIO access
  (`nv.c:365-366`), and every INFO ioctl runs inside `pm_runtime_get_sync()`
  (`amdgpu_drv.c:3022`). That makes the libdrm "MMR cache" patch of the forks unnecessary.
- radv-xclipse also reads `GRBM_STATUS*`, `CP_STAT`, `CP_*_STAT*` for hang reports
  (`ac_linux_drm.c` `ac_drm_dump_gpu_status`, not carried in the branch). Nice to have, on the
  mainline allow list already.

### 3.5 `AMDGPU_INFO_FW_VERSION`

Mainline `amdgpu_kms.c:237-280` returns `adev->gfx.{me,pfp,mec,rlc}_fw_version` and
`*_feature_version`. With the RLC backdoor autoload of one unified image (S4) nothing fills
them, so **WS-F/WS-C must** parse them from the unified firmware as sgpu does
(`gfx_v10_0.c:5891-5915`, `gfx_v10_0_rlc_backdoor_autoload_buffer_parse`):

| Query | `ver` | `feature` |
|---|---|---|
| `AMDGPU_INFO_FW_GFX_ME` | word at `ME_VERSION_OFFSET` of the unified image | 0 (as sgpu) |
| `AMDGPU_INFO_FW_GFX_PFP` | word at `PFP_VERSION_OFFSET` | 0 |
| `AMDGPU_INFO_FW_GFX_MEC` | word at `MEC_VERSION_OFFSET` | 0 |
| `AMDGPU_INFO_FW_GFX_RLC` | word at `RLC_VERSION_OFFSET` | 0 |
| `AMDGPU_INFO_FW_GFX_CE` | 0 (no CE on this chip, sgpu `gfx_v10_0.c:6666-6668`) | 0 |

The query must succeed (return 0) even if a value is 0. On GFX10.3 Mesa uses the versions only
for logging; the GFX11-only checks (`EVENT_WRITE_ZPASS`, `radv_query.c:143`) are not reached.

### 3.6 `AMDGPU_INFO_TIMESTAMP`

Return the 64-bit RLC GPU clock counter as sgpu does (`gfx_v10_0.c:8820-8836`: write
`RLC_CAPTURE_GPU_CLOCK_COUNT`, read `RLC_GPU_CLOCK_COUNT_LSB/MSB`), not the SMUIO
`GOLDEN_TSC` mainline uses for newer chips: there is no SMU. Its rate must equal
`gpu_counter_freq` (25.6 MHz). The CP's `RELEASE_MEM`/`EVENT_WRITE` timestamps that Mesa
writes in command buffers must tick at the same rate.

### 3.7 Command submission

- `DRM_AMDGPU_CS` with the IB, BO-list (or `BO_HANDLES` chunk), syncobj in/out and
  timeline-syncobj chunks, as mainline. Mesa needs syncobjs and timeline syncobjs.
- **User fence chunk** (`AMDGPU_CHUNK_ID_FENCE`): radeonsi and RADV send it on GFX/compute.
  On sgpu it forces a GART bind at submit whose TLB flush "can take the whole phone down",
  so the forks stopped sending it. The Mesa branch keeps upstream behaviour (sends it): WS-C
  must make the GART/TLB flush safe (it is the normal mainline path). If it turns out to be
  unsafe on this GMC, the fallback is to drop the chunk in Mesa for this chip
  (`radv_amdgpu_cs.c`, `amdgpu_cs.cpp` `amdgpu_cs_has_user_fence`), not a kernel UAPI change.
- `AMDGPU_VM_MTYPE_*` in `GEM_VA`: upstream Mesa sets `MTYPE_UC` for GL2-bypass and imported
  linear buffers. The forks map everything without an MTYPE "like the vendor driver" (radv
  knob default 0, radeonsi `amdgpu_bo.c`). WS-C must either support `MTYPE_UC` on this GMC
  (mainline `gmc_v10_0_get_vm_pte`) or ignore it; returning an error breaks Mesa.
- `AMDGPU_GEM_CREATE_VM_ALWAYS_VALID`, `GEM_OP`, `GEM_USERPTR`, `GEM_METADATA`,
  `WAIT_FENCES`, `FENCE_TO_HANDLE`, `CTX` (priorities may be refused), `VM`
  (`RESERVE_VMID` may be refused): as mainline.
- DRM PRIME export/import of GTT BOs (for scan-out on simpledrm or a later display driver) as
  mainline.

## 4. Samsung ioctls 0x5d–0x5f

Defined at uapi:58-60 (numbers), uapi:78-80 (ioctl codes), uapi:1132-1191 (structures);
registered at sgpu `amdgpu_kms.c:1497-1499`.

| Nr | Ioctl | What it does in sgpu | Used by radv-xclipse / radeonsi-xclipse | Decision |
|---|---|---|---|---|
| 0x5d | `DRM_SGPU_INSTANCE_DATA` (`union drm_sgpu_instance_data`, op CREATE/DESTROY) | creates a per-process handle that groups memory statistics (sgpu `amdgpu_kms.c:1103`) | **No** (no reference by name or number in either tree, nor in their libdrm patches) | **Drop.** Not implemented by WS-C. |
| 0x5e | `DRM_AMDGPU_WGP_GATING` (`union drm_amdgpu_wgp_gating`, ops `WGP_CLOCK_ON`, `WGP_AON`, `WGP_STATUS`) | sets how many WGPs stay clocked / always-on, a power knob for Samsung's DVFS/profiler user space (sgpu `amdgpu_kms.c:988`) | **No** | **Drop.** Power policy belongs to WS-D (devfreq, sysfs), not to the 3D driver. |
| 0x5f | `DRM_SGPU_MEM_PROFILE_ADD` (`struct drm_sgpu_mem_profile_add`) | user space pushes a memory breakdown to the kernel for Android's memtrack (sgpu `amdgpu_kms.c:1415`) | **No** | **Drop.** |

The other sgpu-only additions are unused by both forks as well and are not part of the
contract: CS chunks `MEMTRACK_HTILE_WA`, `TIME`, `MIN_FREQ_LOCK`, `MODE1` (uapi:566-569), context
flags `IFH`, `SECURE` (uapi:247-248), `AMDGPU_GEM_CREATE_SHADOW` (uapi:127),
`AMDGPU_GEM_METADATA_OP_GET_BO_FLAGS` (uapi:378), IB flags `PERF_COUNTER`, `SQ_THREAD_TRACE`
(uapi:630-633), and `AMDGPU_FAMILY_MGFX` (uapi:1130, only for MGFX1+ chips).

The numbers 0x5d–0x5f must stay unused by our kernel (mainline's highest amdgpu ioctl is far
below), so that a stray sgpu-era binary gets `-EINVAL`, not a different ioctl.

## 5. What the kernel can drop compared with sgpu, because Mesa does not need it

- IFPO-related behaviour. radv-xclipse keeps `CP_PERFMON_CNTL` in STOP_COUNTING so that
  sgpu's inter-frame power-off does not wedge a CPU in `__vangogh_lite_ifpo_power_on`; the
  branch does not carry it. If WS-D adds an IFPO equivalent, it must not depend on user space
  writing perfmon state.
- Sync-file export of an unmaterialised syncobj fence hard-locks sgpu (radv-xclipse
  `ac_linux_drm.c`, `vk_drm_syncobj.c`); mainline's syncobj code returns an error instead.
  The branch keeps upstream behaviour; WS-C needs nothing special.
- Mid-IB preemption (MCBP) and register shadowing: off.

## 6. Reconciliation with WS-0's HW.md §6

HW.md §6 (WS-0, from sgpu sources) and this document (WS-M, from sgpu sources plus the
radv-xclipse/radeonsi-xclipse user space) agree on: `device_id` 0x73A0; `chip_rev` = the whole
`GRBM_CHIP_REVISION`; family 144 / `external_rev` 0x80 for MGFX0 (147 / 0x0A for MGFX1); no
APU flag; zero VRAM; GFX IP block 10.0 without `ip_discovery_version` on sgpu; the three
Samsung ioctls and the other vendor-only UAPI items. Where they differ or one adds to the
other:

| Item | HW.md (WS-0) | WS-M finding | Contract here |
|---|---|---|---|
| Is the Exynos 2200 MGFX0 (family 144, `external_rev` 0x80)? | **inferred** from the IFPO/EVT1.1 code paths; to be confirmed at M0 | radv-xclipse records a **measured** `GRBM_CHIP_REVISION` of **0x00600201** on an SM-S908B (S22 Ultra, same Exynos 2200 SoC): gen 0, model 0x60, EVT 2, minor 1 = MGFX0 **EVT1.1**, and its RADV only works with family VGH on that phone (radv-xclipse `src/amd/common/ac_gpu_info.c`, model table comment and `ac_model_from_chip_rev`). This is one unit of a sibling model, not our r0s: still read the register at M0, but it also answers HW.md open question 1 (EVT1.0 vs 1.1) provisionally with EVT1.1. | 144 / 0x80 |
| KMS version | sgpu 3.40.0 | Mesa main refuses DRM minor < 59 (`amd_family.h:17`, `ac_gpu_info.c:1552`); the forks patched that check out. | **Mainline's version (3.64)**, not 3.40. Never lower it to mimic sgpu. |
| `AMDGPU_INFO_VRAM_GTT` | sgpu returns all zeros, **including `gtt_size`** | correct for sgpu (sgpu `amdgpu_kms.c:627-638` skips the whole block); Mesa never issues this query (it uses `AMDGPU_INFO_MEMORY`) | VRAM fields 0; `gtt_size` may be real (mainline computes it) |
| `ids_flags` TMZ | "TMZ per `amdgpu_is_tmz`" | on sgpu that is **set** (`amdgpu_tmz = 1`, `amdgpu_drv.c:155`) although there is no PSP; encrypted allocations then panic sgpu | **clear** (§3.1) |
| `ids_flags` PREEMPTION | only with `amdgpu_mcbp` | sgpu default `amdgpu_mcbp = 0` → clear | clear |
| `vram_type`, `vram_bit_width` | "from gmc" | sgpu's gmc never queries them for this chip (`gmc_v10_0.c:1083-1087`) → 0 | 0 (or LPDDR5/64, informational) |
| CS chunk id 0x0A | collides: sgpu `MEMTRACK_HTILE_WA` vs mainline `CP_GFX_SHADOW`; "any Mesa user must change" | **no user to change**: neither fork sends `MEMTRACK_HTILE_WA` (§4), and Mesa main does not use `AMDGPU_CHUNK_ID_CP_GFX_SHADOW` at all (no reference outside `include/drm-uapi`). | mainline meaning (or reject the chunk); nothing to do in Mesa |
| Number of GFX rings | not stated | sgpu creates 4 GFX and 4 compute rings (`gfx_v10_0.c:8888-8890`); user space sees `available_rings` 0x1 (GFX, capped by `amdgpu_ctx_num_entities`) and 0xf (compute) | §3.2 |
| `GB_ADDR_CONFIG` | read from hardware | 0x142 (fallback value, and what the forks observe); register must be at dword 0x263e | §3.4 |

## 7. Checklist for WS-C (test with the Mesa branch, or with drm-shim first)

1. `AMDGPU_GPU_ID=xclipse920` with `libamdgpu_noop_drm_shim.so` shows what Mesa should see
   (entry in mesa `src/amd/common/amdgpu_devices.c`, "xclipse920"). Compare it with the
   real kernel's `amdgpu_dump_states` output (mesa `build-*/src/amd/drm-shim/`) or with
   `RADV_DEBUG=info vulkaninfo` on the phone.
2. `device_id 0x73a0`, `family 144`, `external_rev 0x80`, GFX 10.3, VRAM 0, FUSION, TMZ and
   PREEMPTION clear, `num_tcc_blocks 4`, `gpu_counter_freq 25600`, `GB_ADDR_CONFIG 0x142`,
   ME/PFP/MEC firmware query returns 0.
3. `vulkaninfo` names the device `Samsung Xclipse 920 (RADV VANGOGH)` with the libdrm
   branch installed, one 6–7 GiB DEVICE_LOCAL heap, `textureCompressionBC = false`,
   `textureCompressionETC2 = true`, no `VK_EXT_pci_bus_info`.
