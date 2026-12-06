# Memory that DMA cannot reach (r0s, SM-S901B, Exynos 2200)

Research note, 2026-12-05. Desk research only: stock firmware, the stock
bootloader's own log, and vendor sources. No phone access.

## Answer

The stock bootloader (sboot) **carves three ranges out of `/memory`** before it
starts a stock kernel. Our kernel never sees that: uniLoader ignores the
device tree that sboot hands it in x0 and passes our built-in DTB instead
(`uniLoader/arch/aarch64/start.S:52-53`). Our `memory@80000000` node is
hardcoded (`exynos2200-r0s.dts:119-123`), so Linux treats all three ranges
as RAM. Two of them explain the dmatest results exactly.

From sboot's own boot log, saved in the `debug` partition (backup
`~/android/reference/r0s-backup-2026-12-04/debug.img`, byte offset ~5302763;
the same values appear in at least three boots in that partition):

```
[0:    8.419209] SEC_DRAM_BASE[0xb6c00000]
[0:    8.419214] SEC_DRAM_SIZE[0x9400000]
[0:    8.419228] SEC_PGTBL_BASE[0xe0000000]
[0:    8.419233] SEC_PGTBL_SIZE[0x1300000]
[0:    8.419239] HARX_BASE[0xc0000000]
[0:    8.419243] HARX_SIZE[0x1400000]
[0:    8.419249] [MEM_NODE] System Memory Nodes
[0:    8.419252]     Memory: 6 blocks
[0:    8.419255]         0x00080000000...0x000b6c00000
[0:    8.419264]         0x000c1400000...0x000e0000000
[0:    8.419272]         0x000e1300000...0x00100000000
[0:    8.419280]         0x00880000000...0x00900000000
[0:    8.419287]         0x00900000000...0x00980000000
[0:    8.419294]         0x00980000000...0x00a00000000
[0:    8.419302]     Carved out: 3 blocks
[0:    8.419305]         0x000b6c00000...0x000c0000000 (Secure DRAM)
[0:    8.419314]         0x000e0000000...0x000e1300000 (Secure PGTBL)
[0:    8.419323]         0x000c0000000...0x000c1400000 (H-ARX)
```

The same log, earlier in the boot (offsets ~5287146 and ~5292205):

```
[0:    1.782858]              el2: 0xc1500000 ~ 0xc1540000 [O]
[0:    1.782879]         log_harx: 0xc1200000 ~ 0xc1400000 [O]
[0:    2.204799] [H-ARX] EL2 crash buffer and FP is delivered successfully
[0:    2.205854] [H-Arx Plug-in] plugin_addr: c1400000 size: 47da8, entry: c1401000
[0:    8.419181] [H-Arx] S2MPU blacklist set fail
[0:    8.419184] [H-Arx] - base(0x80040000), size(0x18), ret[0x1d02]
```

- **[0xb6c00000, 0xc0000000) is "Secure DRAM"**, exactly the range where every
  UFS read failed with SBFES. Its start matches the sweep's boundary to the
  byte. el3mon (0xbff80000) is the top 512 KiB of it.
- **[0xc0000000, 0xc1400000) is the H-Arx hypervisor** (EL2 code, data,
  stage-2 tables, its RAM log at 0xc1200000). The hanging sweep put buffers
  here. Device writes into the hypervisor, or an EL2 abort, would leave a CPU
  stuck where it cannot take an NMI. That matches "CPU 5 doesn't respond to
  NMI" in `~/android/reference/r0s-ufs/dmesg-fix-0137.log`.
- **[0xe0000000, 0xe1300000) is "Secure PGTBL"**: secure (DRM/TZMP) SysMMU
  page tables, sized through the DRM LDFW (sboot strings
  `[SEC_PGTBL_BASE] DRM LDFW is not initialized`,
  `Do not support SMC for SMC_DRM_GET_SOC_INFO`). No sweep has touched it
  yet. **Our CMA area currently overlaps it**: every boot log has
  `cma: Reserved 384 MiB at 0xcf200000`, which covers 0xcf200000-0xe7200000.
- The H-Arx plug-in (Samsung uH/RKP, `uh.bin`) sits just above the H-Arx
  carve-out, at 0xc1400000 (+0x47da8). The EL2 crash buffer sits at
  0xc1500000 (+0x40000). sboot leaves both inside "Memory", but H-Arx unmaps
  the plug-in from the S2MPU (harx.bin string at offset 69048:
  `Aligned base[..]/size[..] for S2MPU unmap`) and, it is believed, from
  stage 2. The stock DT has no node for either.

## Candidate ranges

| Range | Size | Owner | Evidence | Blocks UFS? | In our DT now | Confidence |
|---|---|---|---|---|---|---|
| 0xb6c00000-0xc0000000 | 148 MiB | Secure world: "Secure DRAM" (TEEgris, LDFW, secure payload; el3mon/BL31 at the top), TZASC-protected | sboot log above; harx.bin strings `* Secure DRAM - base : 0x%llx` (offset 61890), `Reserved DRAM size for security purpose`; sweep: 1180/1180 chunks SBFES, 0 below 0xb6c00000 | Yes, measured | reserved (`ufs-unreachable` + `el3mon`) | **Certain** |
| 0xc0000000-0xc1400000 | 20 MiB | H-Arx (EL2 hypervisor, `harx` partition) incl. `log_harx` 0xc1200000-0xc1400000 | sboot log `HARX_BASE/SIZE`, `(H-ARX)` carve-out; harx.bin `exynos_check_harx_memory`, `Overlap with H-Arx - Addr..`; the hanging sweep covered it | Yes (hang), and must never be written | **no** | **Certain** (owner); high that it caused the hang |
| 0xc1400000-0xc1448000 | 288 KiB | H-Arx plug-in = uH (RKP/KDP), `uh` partition | sboot log `plugin_addr: c1400000 size: 47da8`; harx.bin `Overlap with H-Arx plug-in` (offset 63229), `for S2MPU unmap` | Probably (S2MPU unmap) | **no** | High (owner); medium (S2MPU-blocked) |
| 0xc1500000-0xc1540000 | 256 KiB | EL2 crash buffer (`el2` debug-snapshot item; sboot delivers it to H-Arx) | sboot log `el2: 0xc1500000 ~ 0xc1540000`, `EL2 crash buffer and FP is delivered` | Unknown; EL2 writes it on a crash | **no** | High (owner) |
| 0xc1800000-0xc1e00000 | 6 MiB | S2MPU tables (H-Arx) | stock base0.dts `s2mpu_table`; vendor `include/dt-bindings/soc/samsung/s5e9925-s2mpu.h:13-14` | presumably | reserved | Certain |
| 0xc3000000-0xc3080000 | 512 KiB | seclog (secure-world log) | stock base0.dts `seclog_mem` | n/a | reserved | Certain |
| 0xe0000000-0xe1300000 | 19 MiB | Secure SysMMU page tables (DRM/TZMP, set up via DRM LDFW) | sboot log `SEC_PGTBL_BASE/SIZE`, `(Secure PGTBL)` carve-out | Expected yes (secure) | **no, and inside our CMA** | **Certain** (owner); not swept |
| 0x80040000 (+0x18) | 24 B | sboot tried to S2MPU-blacklist it and failed (ret 0x1d02) | sboot log `S2MPU blacklist set fail base(0x80040000)` | No (blacklist failed; sweeps from 0x80060000 pass) | RAM | Low relevance |
| 0x9fe000000-0xa00000000 | 32 MiB | Plain RAM according to sboot | sboot `0x00980000000...0x00a00000000` | n/a | left out of our `/memory` (harmless) | Certain |

All other DRAM in sboot's "Memory" list is ordinary RAM. The stock DT's fixed
reserved-memory regions are already in our DT, except ect_binary and
sec_debug_next (see the DT comment). The dynamic stock carve-outs (abox_dbg,
abox_slog, contexthub, the dma-heaps and so on) are allocations, not
protections.

### What the S2MPU does (UFS = s2mpu-ufs, instance 33)

There is no evidence that UFS gets an allow-list window. H-Arx runs the
S2MPU as allow-all with a **blacklist**. harx.bin has
`exynos_s2mpu_blacklist_add_list` (offset 71080), `KERNEL_TEXT`,
`Overlapped with 'Kernel Code Region'`, `Overlapped with another sub-system
region` and `Protected Region for Test`. The vendor driver's HVCs are
`HVC_FID_SET_S2MPU_BLACKLIST` / `SET_ALL_S2MPU_BLACKLIST` /
`BAN_KERNEL_RO_REGION` (`vendor-s5e9925/include/soc/samsung/exynos-hvc.h:26-30`,
`drivers/soc/samsung/exynos-s2mpu.c:384-430,1060`). Blacklisted ranges are
H-Arx itself, its plug-in, the S2MPU tables, subsystem firmware after
`REQUEST_FW_STAGE2_AP`, and (stock only, on request) the kernel text. Our
kernel never asks for kernel-text protection, so that range is not
blacklisted for us.

The Secure DRAM failures raised no S2MPU fault interrupt, even though
s2mpu-ufs fault reporting is on (`dmesg-split-0130.log:234`). The block
there is therefore the DRAM-side TZASC (TZC-400, its fail interrupt goes to
EL3), not the S2MPU.

Caveat on "the CPU can use all of this memory": a TZC-400 can be set to
answer a denied CPU access with read-as-zero/write-ignored, with no abort.
Linux pages in Secure DRAM may have silently lost data before the
reservation. Do not rely on the CPU ever having used that range.

## Recommended reserved-memory for our DT

Replace `ufs-unreachable@b6c00000` with the stock name and add four nodes.
el3mon stays as it is, because it lies inside Secure DRAM and the two
together cover the same range:

```dts
		/*
		 * sboot carves these out of /memory for a stock kernel ("[MEM_NODE]
		 * Carved out: 3 blocks" in its boot log). uniLoader passes our DTB
		 * instead of sboot's, so they have to be listed here.
		 */
		/* Secure DRAM (TZASC): UFS DMA here ends in SBFES. el3mon is its top. */
		secure-dram@b6c00000 {
			reg = <0x0 0xb6c00000 0x0 0x09380000>;
			no-map;
		};

		/* H-Arx, the EL2 hypervisor (incl. its RAM log at 0xc1200000). */
		harx@c0000000 {
			reg = <0x0 0xc0000000 0x0 0x01400000>;
			no-map;
		};

		/*
		 * H-Arx plug-in (uH, 0xc1400000 + 0x47da8, unmapped from the S2MPU
		 * by H-Arx) and the EL2 crash buffer (0xc1500000 + 0x40000). One
		 * 2 MiB node covers both.
		 */
		harx-plugin@c1400000 {
			reg = <0x0 0xc1400000 0x0 0x00200000>;
			no-map;
		};

		/* Secure SysMMU page tables (DRM/TZMP), sboot's "Secure PGTBL". */
		secure-pgtbl@e0000000 {
			reg = <0x0 0xe0000000 0x0 0x01300000>;
			no-map;
		};
```

The alternative is to fix this at the root: let uniLoader copy sboot's
`/memory` node (or read x0) into our DTB. That is more work, and the ranges
come from SMC/LDFW queries that were stable across all logged boots. Static
nodes are enough.

After flashing, check the boot log:

- `OF: reserved mem:` lists the four new nodes.
- `cma: Reserved 384 MiB at ...` must no longer overlap 0xe0000000-0xe1300000.
  It will most likely move below 0xe0000000. The free run
  0xc3080000-0xe0000000 is 463 MiB, so 384 MiB fits.
- `Memory: ... available` drops by about 41 MiB compared with today
  (20 + 2 + 19 MiB).

## On-phone tests, safest first

Do not DMA-test 0xc0000000-0xc1600000 or 0xe0000000-0xe1300000. A
"read-only" sweep is a disk read, which means the device **writes** into
those buffers. Writing into the running hypervisor, its plug-in or the
secure page tables can corrupt them, not just fault. Reserve them on the
evidence above.

0. **No DMA, no risk: ask H-Arx itself** (same boot, any kernel; the HVC
   pattern is already in use). Use `arm_smccc_hvc` with `HVC_FID_GET_HARX_INFO`
   = 0xC6000020:
   - x1=0 returns the version; expect 0xE1200100.
   - x1=1 / x1=2 return the H-Arx base / size; expect 0xc0000000 / 0x1400000.
   - x1=3 / x1=4 return the EL2 log base / size; expect 0xc1200000 / 0x200000.

   Then `HVC_FID_GET_EL2_LOG_BUF` = 0xC6000043, with x1 = the physical
   address of a zeroed kernel page, copies one page of the EL2 log
   (`exynos-el2.c:242-262`). If it hasn't wrapped, it holds the
   `EL2 Memory Layout` banner. That banner prints the Secure DRAM base and
   size, the stage-2 level-3 table, the S2MPU table, the plug-in and BL31.
   It confirms every H-Arx-owned range in one boot without touching
   memory.
1. **One boot with the new DT, sweep `phys_min=0xc1600000 phys_max=0xc3000000`**
   (about 26 MiB, minus the reserved S2MPU table). Expected: PASS. This
   isolates the earlier hang to 0xc0000000-0xc1600000, now reserved. If it
   still hangs, bisect in a later boot with 0xc1600000-0xc2400000.
2. **One boot, `phys_min=0xc3080000 phys_max=0xd0000000`.** Expected: PASS.
   This is the rest of the old hanging range, and sboot lists it as RAM.
3. **One boot, `phys_min=0xd0000000 phys_max=0xe0000000`** (now mostly CMA).
   Expected: PASS. dmatest only gets free pages, so check how many pages it
   actually got.
4. **One boot, `phys_min=0xe1300000 phys_max=0xf6200000`.** Expected: PASS.
   This is the range above Secure PGTBL, up to the framebuffer.
5. Optional: sweep high memory 0x880000000-0x9fe000000 in 1-2 GiB slices.
   Expected: PASS outside the stock-reserved cp/abox/gnss/dnc/mfc/rdx nodes.

Each of 1-4 is one boot, so a hang costs only one manual reset. Run the
sweeps with the battery above 50%: earlier UFS faults lined up with low
battery.

## Sources checked

- `~/android/reference/r0s-backup-2026-12-04/debug.img`: sboot's boot logs,
  the decisive evidence. Read with `strings` only.
- BL tar extracted to
  `/tmp/claude-1000/-home-jelle-dev-jellespijker-phone/4a9501d1-6803-4364-92e3-d83423792cff/scratchpad/bl/`:
  - `sboot.bin`: `[MEM_NODE] Failed to carveout %#llx bytes from %#llx for %s`
    (0x2a7ef9), `dtb_add_reserved_memory` (0x2acdbc), `SEC_DRAM_BASE`,
    `HARX_BASE`.
  - `harx.bin`: memory layout banner and S2MPU blacklist code.
  - `uh.bin`: Rust uH/RKP/KDP plug-in.
  - el3mon is embedded in sboot (header at about 0x519378, load address
    0xbff80000). It is encrypted or compressed, so no TZASC table is
    readable from it.
- `~/android/factory/r0s/ap/dts/base0.dts` reserved-memory, and dtbo0-7.
  Neither has a node for Secure DRAM, H-Arx, the plug-in or Secure PGTBL,
  because sboot handles those through `/memory`.
- `vendor-s5e9925`: `exynos-el2.c`, `exynos-s2mpu.c`, `exynos-tzasc.c`,
  `exynos-hvc.h`, `s5e9925-s2mpu.h`.
- `uniLoader/arch/aarch64/start.S` and
  `~/omamobile-kernel/r0s-pack-boot.sh` (our DTB is embedded and passed
  as-is).
- Our boot logs: `~/android/reference/r0s-ufs/dmesg-split-0130.log`,
  `dmesg-fix-0137.log` and `split-0130.txt`.
- The ExtremeXT public mirror was not needed: the bootloader's own log
  settles the question.
