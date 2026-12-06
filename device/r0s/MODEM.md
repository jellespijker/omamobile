# r0s modem (CP) boot for GNSS (2026-12-05)

Status: **works on the phone; daily-use packaging built, not installed
yet.** M1-M8 passed on `out-cp1` (g62b460d44230, DTB
`exynos2200-r0s-modem`, private logs `~/android/reference/r0s-modem/`):
CP ONLINE, and with `init_end=1` GNSS has no RFIC faults and got 670 GGA
fixes outdoors (quality 1, 7 satellites, HDOP 2.2-2.4). Daily use: branch
`modem/cp2` (phone/daily + modem/cp1 + the follow-up commit), output
`~/omamobile-kernel/out-cp2`, package `omamobile-r0s-modem`
(`~/dev/jellespijker/phone/modem-pkg/`), section 8. Bring-up runner
`device/r0s/tests/modem-cp1.sh`.

Goal: run the Shannon 5133AP modem processor (CP) far enough that the GNSS
core can get the S5520 RF chip from it. GNSS.md "C2a on the phone" shows
the core asserting `rfic request fail: 0x2` because no CP firmware runs. No
telephony, no SIM, no data.

Tags as in NOTES.md: [V] seen in a capture, in source or in the image.
[I] inferred. Sources: `V` = vendor kernel source (SM-S901B, session
scratchpad `vendor-src`), `M` = the stock CPIF memlogger boot log in
`~/android/reference/r0s-stock-capture/br2/dumpstate_board.txt`, `L` = the
stock `cbd` log in `br2/dumpstate-*.txt`, `D` = stock dtbo index 7
(`~/android/factory/r0s/ap/dts/dtbo7.dts`, `fragment@modemif`), `B0` =
stock base DT. Nothing here quotes an identifier; the NV file, the efs
contents and the CP boot log's lot ID stay on the phone.

## 1. Verdict

**Feasible to the point of a booted, ONLINE CP, with no TEE and no Android
kernel.** Every step stock takes in the kernel is plain MMIO, a PMU
sequence or a call to the EL3 monitor that our kernel can make the same way
(it already does for G3D, ABOX and GNSS). The secure checks run in EL3 on
the stock, signed image; nothing in the chain goes through TEEGRIS or the
hypervisor ([V] `V/cpif` has no HVC and no TEE call on the shmem path).
The closed part, `cbd`, contributes only file copies, four security
requests and two 4-byte handshake words, all now known ([V] disassembly of
the stock `/vendor/bin/cbd`, section 2.5), so the driver does its job in
the kernel and no Android userspace is needed to reach ONLINE.

**Not proven: that ONLINE alone is enough for the RF grant.** Stock always
follows ONLINE with `INIT_END` (when RIL opens its channels) and serves
the CP's file requests (RFS) from `rild`. Whether the CP's RF/GNSS service
answers Kepler before `INIT_END`, or needs NV files over RFS, is unknown
[I]. The test plan checks it in two steps (M7, M8). If the CP insists on
RFS, the missing piece is a small userspace RFS server (section 5), whose
protocol has to be learned from the CP's own requests.

Risks, most likely first:

1. The CP waits for `INIT_END` or RFS answers before it serves the RF chip
   (M7/M8 decide; section 5).
2. The secure monitor refuses a request in our context (wrong state, other
   argument convention). Each call's return value is logged and compared
   with stock's (M4). A refusal is a clean stop: nothing is released.
3. The CP's packet processor is not set up (the AP advertises no
   capability, so the CP must not use it; stock negotiates the same way,
   `capability_check`). If the CP asserts on it anyway, port `pktproc` DL
   (section 3).
4. The CP firmware crashes later on unanswered IPC. Visible as the
   `cp_wdt` interrupt; the CP is left down, reboot.

## 2. How stock boots the CP

### 2.1 Hardware [V]

- Shannon 5133AP inside the SoC (`mif,name = "s5133ap"`), shared-memory
  link ("shmem", `mif,protocol = 0` = SIPC5, `link_attrs 0x7c9` = SBD IPC,
  DPRAM magic, legacy boot/dump, 8-byte-aligned boot frames). D.
- CP mailbox `samsung,exynos-cp-mailbox` at 0x15940000, 10 shared
  registers at +0x100, five interrupt lines SPI 43-47 (`cp_mbox_irq_0..4`).
  Line 0 (SPI 43): AP receive registers at +0x08..+0x18 bits 31:16, AP
  send register INTGR at +0x1c bits 15:0 (`cp_irq,sfr = <0 0x10 0x14 0>`).
  D, `V/cpif/mcu_ipc.c`.
- `AP2CP_CFG` 0x19020000 (writing 1 lets the CP bootloader run). D.
- CP watchdog / `RESET_REQ`: SPI 629 (`cp_wdt`, stock IRQ 400). D, M.
- PMU 0x15860000 CP registers: CONFIGURATION +0x3900, STATUS +0x3904,
  CTRL_NS +0x3910, CTRL_S +0x3914, OUT +0x3920, IN +0x3924, INT_IN +0x3930,
  INT_EN +0x3934, V_PWREN +0x3ef0. `V/cal-if/s5e9925/pmucal/
  pmucal_cp_s5e9925.h`, `V/cpif/modem_ctrl_s5000ap.c`.

### 2.2 Memory [V]

| Region | Physical | Size | CP view | Source |
|---|---|---|---|---|
| `cp_rmem` (CP: firmware, NV) | 0x8_8000_0000 | 0x0d000000 | 0x40000000 | B0, D `cp_shmem` |
| VSS (in `cp_rmem`) | 0x8_8d00_0000 | 0x00800000 | 0x4d000000 | D, image map `SSV` |
| ABOX (`abox@88d800000`) | 0x8_8d80_0000 | 0x02800000 | | B0, image map `XBA` |
| IPC (`cp_rmem1` +0) | 0x8_9000_0000 | 0x00800000 | | D, image map `CPI` |
| PKTPROC | 0x8_9080_0000 | 0x00800000 | 0xa_9080_0000 | D, image map `PKP` |
| L2B | 0x8_9100_0000 | 0x08c00000 | | D, `B2L` |
| DDM | 0x8_99c0_0000 | 0x00400000 | | D, `MDD` |
| BTL, BTLE | 0x8_9a00_0000 | 2 x 0x02000000 | | D, `GOL` (stock gives them back to Linux) |

The CP image carries the same map ("MEM" block at BOOT + 0xa0: secure size
0xd000000, then SSV, XBA, CPI, PKP, B2L, MDD, GOL) [V, parsed from
`modem.bin`]. `cp_rmem1` is 0x10000000 in the stock base DT and 0x0e000000
after dtbo 7 (`fragment@59`).

**Our reservations against stock** (`exynos2200-r0s.dts`): `cp-rmem@880000000`
0xd800000 = stock exactly; `abox@88d800000` 0x2800000 = stock;
`cp-rmem1@890000000` 0x10000000 = the stock base value, 32 MiB more than
stock's final 0xe000000 (it also covers 0x8_9e00_0000-0x8_a000_0000, which
stock leaves unreserved). All `no-map`. So every byte the CP may touch is
reserved; we reserve more, never less, which is the safe direction for the
UFS fault class (UFS-UNREACHABLE-MEMORY.md). The branch only adds labels
(`cp_rmem`, `cp_rmem1`) to those two nodes; no size changes.

### 2.3 Sequence with timings [V] (M, L)

| t (s) | Step | Kernel function (V) |
|---|---|---|
| 1.40 | probe: maps, SBD map, `cp_wdt` registered and disabled, mailbox masked | `cpif_probe` |
| 9.432 | `IOCTL_POWER_RESET` (state INIT -> OFFLINE; CP off, nothing done) | `power_reset_cp` |
| 9.433 | `IOCTL_POWER_ON`: "First init" | `power_on_cp` -> `cal_cp_init` |
| 9.435 | `IOCTL_REQ_SECURITY` mode 2 -> 11; then EXT_BAAW for pktproc | `shmem_security_request` |
| 9.43-9.67 | cbd copies TOC, BOOT, MAIN, VSS, NV (`IOCTL_LOAD_CP_IMAGE`) | `link_load_cp_image` |
| 9.670 | security mode 7 (TOC) -> 0 | |
| 9.675 | security mode 0xc (VSS) -> 0 | |
| 9.691 | security mode 0x880000000 (BOOT+MAIN) -> 0 after 122 ms | |
| 9.813 | `IOCTL_START_CP_BOOTLOADER`: magic "BOOT", AP2CP_CFG 0 -> 1 | `start_normal_boot` |
| 9.831 | cp_status = 1 from the CP bootloader; ap_status, pda_active set (0x44022) | |
| 9.831 | cbd handshake: write 0x900D, 0x9F00 on `umts_boot0` | (cbd) |
| 9.832 | `IOCTL_COMPLETE_NORMAL_BOOTUP`: wait for PHONE_START | `complete_normal_boot` |
| 10.124 | `INIT_START` <- CP; SBD set up; `PIF_INIT_DONE` -> CP | `cmd_init_start_handler` |
| 10.141 | `PHONE_START` <- CP, capabilities AP 0x5 / CP 0x5; `cp_wdt` on; **ONLINE** | `cmd_phone_start_handler` |
| 10.151 | rild opens `umts_ipc0` + `umts_rfs0`: clock table written, `INIT_END` -> CP | `shmem_init_comm` |

CP bootloader log in the IPC region's last 4 KiB (M, `shmem_pr_sbdcplog`):
`Mode=424F4F54`, `#Boot_SIPC`, `Ready => FIN`, `Run`, then the main
firmware's `Normal Un_compress ok`, `... nvStatus 0`, `UpTimer Init:
Complete.`, `[Security] SSS SB complete`. That log also holds the chip's
lot ID: private.

### 2.4 PMU sequences [V] (pmucal_cp_s5e9925.h)

- `cp_disable_dump_pc_no_pg`: OUT bit 16 = 0.
- `cp_init`: CTRL_S bit 3 = 1; CONFIGURATION bit 0 = 1; wait STATUS bit 0;
  wait IN bit 4.
- `cp_reset_assert` (power off): V_PWREN atomic-set bits 14, 15, 16 (write
  the bit number to +0x3ef0 | 0xc000), 1 ms apart; INT_EN bits 3 and 5 =
  0; CONFIGURATION bit 0 = 0; wait STATUS bit 0 = 0.
- On S5E9925 the CP sequences are plain register accesses
  (`pmucal_rae_handle_cp_seq`). `pmucal_cp.c` also has an SMC path for
  CP_CTRL_S/NS (below), which no S5E9925 sequence uses.

### 2.5 Every secure-world call [V]

All are `exynos_smc()` = SMC with a0-a3 (`include/soc/samsung/exynos-smc.h`).

| # | Function ID | a1 | a2 | a3 | When | Stock return |
|---|---|---|---|---|---|---|
| 1 | 0x82001011 (`SMC_ID_CLK`) | 0 (SSS clock on) | 0 | 0 | before each security request | |
| 2 | 0x82000700 (`SMC_ID`) | 2 (`CP_BOOT_RE_INIT`) | 0 | 0 | after power-on, before the copies | 11 |
| 3 | 0x82000700 | 11 (`CP_BOOT_EXT_BAAW`) | pktproc base | size | right after #2 (pktproc `use_dedicated_baaw`) | (not logged) |
| 4 | 0x82000700 | 7 (`CP_BOOT_MODE_MANUAL`, TOC) | 0x880008000 (base + TOC m_off) | 0x410 | after the copies | 0 |
| 5 | 0x82000700 | 12 (`CP_BOOT_MODE_VSS`) | 0x88d000000 | 0x800000 << 32 \| 0x5f03f4 | | 0 |
| 6 | 0x82000700 | 0x880000000 \| 0 (NORMAL \| cp base, `use_mem_map_on_cp`) | 0x3f2c (BOOT size) | 0x3f3ab6c (MAIN size) | | 0 |
| 7 | 0x82000700 | 8 (`MODE_CP_CHECK_CONTINUE`) | 0 | 0 | repeated while a request returns 0x100 (`CP_CHECK_SIGN_NOT_FINISH`), at most 0x1000 times | |
| 8 | 0x82001011 | 1 (SSS clock off) | 0 | 0 | after each security request | |
| 9 | 0x82000700 | 3 (`READ_CTRL`) / 4 (`WRITE_CTRL`) | 0/1 (half) or value | 0 = CP_CTRL_S, 1 = CP_CTRL_NS | `pmucal_smc_read/write`, unused on S5E9925 | |
| 10 | 0x82000700 | 5 (`CP_BOOT_REQ_CP_RAM_LOGGING`) | 0 | 0 | `cp_btl.c`, only with BTL logging on (stock: off) | |

Sources: `V/cpif/link_device.c` `shmem_security_request`,
`shm_get_security_param2/3`; `modem_prj.h` `enum cp_boot_mode`;
`modem_v1.h`; `V/cal-if/pmucal/include/pmucal_cp.h`; arguments and
returns from M and L. The driver makes #1, #2, #4-#8; #3 only with
`ext_baaw=1`, #9 only with `ctrl_s_smc=1`; never #10.

### 2.6 Boot handshake and messages [V]

- Boot channel: SIPC5 frames on channel 0xd7 (`umts_boot0`) in the legacy
  "RAW" ring: TX head/tail at IPC +0x20/+0x24, buffer +0x3000 (0x1fd000);
  RX head/tail +0x28/+0x2c, buffer +0x200000 (0x200000). No interrupt; the
  CP polls (`xmit_to_cp` "do not need send_ipc_irq()"). Frame = `0xFC 0xD7
  len16 payload`, padded to 8 bytes (`sipc5_build_header`,
  `LINK_ATTR_BOOT_ALIGNED`).
- cbd's `std_udl_req_resp` (stock cbd at 0x132f4): `write(fd, &u32, 4)`,
  `poll`, `read(fd, &u32, 4)`, compare. Callers: stage method at 0x174b4
  sends `(stage << 8) | 0x900D` expecting `| 0xA00D`, called with stage 0;
  stage method at 0x173fc sends `(stage << 8) | 0x9000` expecting
  `| 0xA000`, called with stage 0xF. So: 0x900D -> 0xA00D, 0x9F00 ->
  0xAF00. (`cbd: std_udl_req_resp: request:0x0000900D`, `0x00009F00` in L.)
- Control words (DRAM_V2, `ctrl msg <3 off>`) at IPC +0xc0 +off:
  ap2cp_msg 0xc0, cp2ap_msg 0xc4, ap2cp_united_status 0xc8,
  cp2ap_united_status 0xcc. Info words at +0x60..+0x70 point to cmsg 0xc0,
  srinfo 0xf800, clock table 0x200, SBD descriptors 0x800, capabilities
  0xa0. Magic +0, mem_access +4 ("BOOT" 0x424F4F54 at boot, 0xAA once
  ONLINE).
- Commands: AP->CP write `0xC0 | cmd` to ap2cp_msg, then mailbox
  interrupt 0; CP->AP mailbox interrupt 0 with `0xC0 | cmd` in cp2ap_msg.
  INIT_START 1, INIT_END 2, PHONE_START 8, PIF_INIT_DONE 0xd, crash 7/9.
- SBD: global descriptor at +0x800, 10 ring pairs (channels 35, 235, 236,
  245, 1, 25, 28, 244, 10, 11), buffers from +0x10000. The driver's layout
  reproduces stock's `print_sbd_config` and `create_sbd_mem_map` lines
  exactly (checked offline, section 7).

## 3. What the driver does, and leaves out

`drivers/soc/samsung/exynos2200-cp.c`, one platform device, no device
table (never autoloads), nothing touched at probe except one PMU read.
`/sys/devices/platform/soc@0/15940000.modem/`:

- `stage` (write): `power`, `load`, `auth`, `release`, `online`; each
  runs the earlier ones first. Read: the current stage (`off`, ...,
  `online`, `crashed`, `failed`).
- `status`: PMU CP registers, every SMC return, then (from `release`) the
  IPC control words, cp_status / active / rat_mode fields, mailbox state
  and counters, the two handshake answers, command counts, CP
  capabilities, and (ONLINE) every SBD ring's pointers. No payloads.
- `cp_bootlog` (0400): the CP bootloader's text log. Private.

| Stage | Does | Vendor equivalent |
|---|---|---|
| power | mailbox masked; OUT bit16 = 0; `cp_init` | `power_on_cp` |
| load | SMC #2 (mode 2, 0 or 11 accepted); TOC parsed and CRC-32 checked; TOC, BOOT, MAIN, VSS and the NV copy written at their TOC offsets through a temporary WC mapping, which is unmapped before any signature check | `shmem_security_request`(2), cbd stages 0-4 |
| auth | SMCs #4, #5, #6 (+#7/#1/#8), arguments from the TOC (they equal stock's) | `shmem_security_request` x3 |
| release | info and control words, legacy link reset, "BOOT" magic, mailbox lines 0 and 3 unmasked, AP2CP_CFG = 1, wait cp_status (4 s), ap_status + pda_active | `init_control_messages`, `link_start_normal_boot`, `start_normal_boot` |
| online | 0x900D/0xA00D, 0x9F00/0xAF00; INIT_START -> AP capabilities 0, SBD descriptors, PIF_INIT_DONE; PHONE_START -> legacy link (0xAA); `cp_wdt` on; radio guard | cbd handshake, `cmd_init_start_handler`, `cmd_phone_start_handler` |

Module parameters: `fw_name` (`r0s-modem/modem.bin`), `nv_name`
(`r0s-modem/nv_data.bin`), `init_end` (0: send the clock table and
INIT_END after PHONE_START), `radio_guard` (1: reset the CP if
cp2ap rat_mode is ever non-zero), `ext_baaw` (0), `ctrl_s_smc` (0),
`poweroff_at_shutdown` (1: `power_off_cp` at reboot, as stock).

Safety in the driver: once powered, the module holds a reference (no
`rmmod`; reboot instead, the vendor's warning about re-powering applies),
and a wakeup hold blocks system sleep. `suppress_bind_attrs`: no unbind.
The CP region is only mapped during `load`; after the CP is authenticated it
is secure and never read.

Left out on purpose: IPC/RFS character devices, `rmnet`, the packet
processor (AP capability 0 tells the CP not to use the UL one; stock CP
accepts any AP subset, `cmd_phone_start_handler`), direct DM, DIT, the
CPIF IOMMU, BTL logging, tpmon/PM QoS, LCD notifications, crash dumps,
suspend handshakes (`pda_active` 0/1), the panic notifier. Each is a later
port if telephony is ever wanted; none is in the boot path.

## 4. Radio: does a booted CP transmit?

**Correction 2026-12-06: wrong.** An IPC capture (CELLULAR.md 9.5, 10)
showed the CP reporting `PWR_PHONE_STATE` "on" (state 2) by itself shortly
after INIT_END, while rat_mode stayed 0, so the guard below never fired. The
CP was stopped and r0s-modem.service disabled. Kernel `modem/lpm1` sends the
stock airplane-mode LPM request at ONLINE and resets the CP unless it
confirms radio off. The text below is the original, superseded reasoning.

**No, by every sign; and the driver watches for it.**

- [V] Stock CP comes up with its radio off: right after ONLINE, rild logs
  `OnRadioStateChanged: RADIO_OFF` for both SIMs (11:07:47.6, CP ONLINE at
  46.7), and the radio turns on only at 11:07:51 after the framework's
  power request (`radioStateChanged: 1`), `logcat-radio.txt`. The radio
  power command is an IPC message from RIL over `umts_ipc0`.
- [V] This driver opens no IPC channel: no `umts_ipc0`, no RIL, and by
  default no `INIT_END`, so nothing can send that command. No SIM is in
  the phone.
- [I] Airplane mode on stock is the same CP state with GNSS still working,
  which is why a radio-off CP is the target.
- Guard: `radio_guard=1` polls cp2ap_united_status every second while
  ONLINE and resets the CP if its RAT field (`sbi_cp_rat_mode`, bits
  31:26) is non-zero. [I] That field is driven by the same CP firmware
  family for the PCIe modems; if it never moves even when it should, the
  guard is a no-op, not a false alarm. A reset is logged as `CP reports
  rat_mode ...: resetting the CP`.
- Keep the SIM tray empty for every run. The stop condition in M6 is any
  non-zero rat_mode.

## 5. NV and the RFS daemon

How stock does it [V]:

- **At boot**, `cbd` reads `/mnt/vendor/efs/nv_data.bin` (1 MiB) and copies
  it into CP memory at CP 0x4b000000 (TOC entry `NV`, `b_off 0`, the file
  itself). It checks the file first ("NV validation done"; the
  `nv_data.bin.md5` beside it is a salted digest, not a plain MD5 [V,
  checked on the backup without printing it]). The CP checks its NV itself
  too (`nvStatus 0` in its boot log).
- **At runtime**, the CP reads and writes files through the RFS channel
  (SIPC channel 245, `umts_rfs0`). On the S22 that is **not** a separate
  `rfsd`: `umts_rfs0` is opened by rild's thread `MBM` (M: `ipc_open:
  umts_rfs0 (opened 1) by MBM`; ps: `MBM`/`MBM2` threads of `rild`), so
  RFS lives in the closed `libsec-ril.so`. Files: `efs` holds
  `nv_data.bin`, `.nv_data.bak`, `nv_data.bin.md5`, `.nv_data.bak.md5`,
  `.nv_state`, `nv.log`; `cpefs` (sdd1) holds `.nv_core.bak` (512 KiB) and
  its digest [V, file names and sizes only, from the 2026-12-04 backup].
- Stock sends `INIT_END` only when both an FMT channel and `umts_rfs0` are
  open (`shmem_init_comm`), i.e. the CP gets INIT_END only once someone
  can answer RFS.

Is a read-only copy enough?

- **For boot: yes.** cbd itself only reads the file; the CP gets a RAM copy
  either way. The driver loads a copy the test plan pulls out of `efs`
  read-only (`debugfs -c`) into tmpfs.
- **For runtime RFS: a copy, but a writable one, kept in RAM and thrown
  away.** The CP appends `nv.log` and rewrites NV items; refusing writes
  risks a CP assert. The rule from the Pixel modem plan applies: never
  write back to `efs`/`cpefs`, never give the CP a real block device.
  Nothing in this branch serves RFS yet; if M8 shows the CP asking on
  channel 245 (the `sbd ch 245 DL wp` counter in `status` moves), the next
  piece is a userspace RFS server on a RAM copy, whose message format has
  to be read from the CP's own requests (or `libsec-ril.so`).

## 6. Phone test plan (bring-up, done 2026-12-05)

One stage per boot where a failure is likely to leave hardware in a bad
state; read-only steps first. Everything runs as root on the phone; logs
stream to the laptop first. Phone on the charger, Wi-Fi up, no camera or
audio tests in the same boot. **Never stop/start the CP twice in a boot:
reboot between attempts** (the vendor's power-on path is "First init" only;
`Not first time, but power is down` otherwise).

Common safety net for every stage from M2 on (laptop):

```sh
# kernel log to the laptop, survives a hang
ssh -i ~/.ssh/omamobile_ed25519 root@172.16.42.1 'dmesg -w' | tee ~/android/reference/r0s-modem/runs/$(date +%H%M)-dmesg.txt
```

Stop conditions everywhere: any `ufshcd` error/`SBFES` line, an SError or
`Internal error`, `CP watchdog`, `rat_mode` non-zero, a stage taking longer
than its timeout. Recovery: `systemctl reboot` (a clean restart resets the
CP: `poweroff_at_shutdown`); if the phone hangs, the force-restart helpers
as for the GPU work. Nothing in this plan writes any partition.

**M0. Backups (laptop + phone, read-only, once).** Stock Android ran on
2026-12-05 and rewrote `efs`, so the 2026-12-04 checksums no longer hold.
Take a fresh read-only copy of `efs`, `sec_efs`, `cpefs`, `radio`,
`persistent` the way the 38-partition backup was taken (every partition
`ro=1`, `iflag=direct`, sha256 on both ends), into a new dated folder
under `~/android/reference/`. Pass: sha256 match. Stop: any partition not
`ro=1`.

**M1. Build, flash, read-only check (one boot).**

```sh
# laptop
R0S_DTB=exynos2200-r0s-modem ~/omamobile-kernel/r0s-pack-boot.sh ~/omamobile-kernel/out-cp1
# (+ the recovery image as for the daily kernel), modules-push, then r0s-cycle.sh
scp -i ~/.ssh/omamobile_ed25519 ~/dev/jellespijker/phone/omamobile/device/r0s/tests/modem-cp1.sh root@172.16.42.1:/root/
# phone
/root/modem-cp1.sh check
```

Pass: `DT node: ok`, `module alias: none`, efs/sec_efs/cpefs/radio
`ro=1 mounted=0`, no modem daemon, `CHECK PASS`; the desktop works as on
the daily kernel (the DTB only adds a node nothing binds to yet).

**M2. Power only (low risk).**

```sh
/root/modem-cp1.sh prep          # radio image + NV copy into /run/r0s-modem (tmpfs)
/root/modem-cp1.sh load-module   # probe only: "Shannon 5133AP: CP ..., CP_STATUS 0x0; not powered"
/root/modem-cp1.sh stage power
```

Pass: `PMU ... STATUS 0x1` (bit 0), `IN` with bit 4 set, `CTRL_S` with
bit 3, no UFS errors for 60 s (`dmesg | grep -c ufshcd`). Stop: `PMU 0x3904
= ..., waited for` (timeout) or `CP_STATUS already on`. If CTRL_S bit 3
does not read back set: reboot, retry with `modprobe exynos2200-cp
ctrl_s_smc=1` (the vendor's SMC path, 2.5 #9). Expected: the CP is powered
but held (no image), draws a few mA.

**M3. Load (same boot, continue, or a fresh boot with prep).**

```sh
/root/modem-cp1.sh stage load
```

Pass: `security request mode=0x2: return 11` (or 0), five `TOC[n]` lines
with BOOT at CP 0x40000000 size 0x3f2c, MAIN 0x40010000 0x3f3ab6c, VSS
0x4d000000 0x5f03f4, NV 0x4b000000 0x100000, then `load: TOC, BOOT, MAIN,
VSS and NV copied`. Stop: any other RE_INIT return (`RE_INIT returned`),
a CRC line, a fault while copying (would be an SError: the CP region not
writable, i.e. the monitor did not open it).

**M4. Authenticate.**

```sh
/root/modem-cp1.sh stage auth
```

Pass: three `security request mode=... return 0` lines: `0x7` with
param2 `0x880008000` param3 `0x410`; `0xc` with `0x88d000000`
`0x8000005f03f4`; `0x880000000` with `0x3f2c` `0x3f3ab6c` (stock took 122
ms for this one). `status`: `smc re_init 11 toc 0 vss 0 main 0`. Stop: any
non-zero return (the CP stays in reset, nothing released; reboot). Do not
read anything in 0x8_8000_0000-0x8_8d80_0000 from now on.

**M5. Release (the CP runs its own code from here).**

```sh
/root/modem-cp1.sh stage release
/root/modem-cp1.sh status
```

Pass: `AP2CP_CFG was 0x0`, `release: cp_status 1, ap_united_status
0x44022 (stock 0x44022)`; status' boot-log block shows `Mode=424F4F54`,
`#Boot_SIPC`. Stop: `cp_status not set by the CP bootloader` (4 s), a
`CP watchdog` line, UFS errors. If cp_status never comes, look at
`cp2ap_status` and the boot log (`modem-cp1.sh status`) before anything
else, then reboot.

**M6. Online.**

```sh
/root/modem-cp1.sh stage online
/root/modem-cp1.sh status; sleep 60; /root/modem-cp1.sh status
```

Pass: `boot handshake 0x900d -> 0xa00d (0)`, `boot handshake 0x9f00 ->
0xaf00 (0)`, `INIT_START <- CP`, `SBD: 10 channels, rpwp 3852, cells end
34268, buffers end 8028160`, `PIF_INIT_DONE -> CP`, `PHONE_START <- CP
(capability CP 0x5 ...)`, `CP ONLINE`; boot log `Ready => FIN`, `Run`,
`Un_compress ok`, `nvStatus 0`; after 60 s still `stage online`, `wdt 0`,
`rat_mode 0`, `cp_wdt` IRQ count 0 in `/proc/interrupts`. PHONE_START
repeating (count growing) is expected without INIT_END. Stop: handshake
error or a different answer word (record it), `no PHONE_START`, `CP
watchdog`, rat_mode non-zero (the guard resets the CP; reboot), `nvStatus`
other than 0 (NV copy problem: reboot, re-prep).

**M7. GNSS with the CP online (same boot).** Run GNSS.md's "Confirmation
run" (C2c) unchanged. Pass: no `rfic request fail`, a `CP RFIC resp:`
line, then the C2b fix path. If it still fails with `rfic request fail:
0x2`, go to M8.

**M8. INIT_END (fresh boot).** Repeat M2-M6 with `modprobe exynos2200-cp
init_end=1`, then M7. Pass: `INIT_END -> CP`, PHONE_START stops
repeating. Watch `status`' `sbd ch 245 DL wp` (RFS requests from the CP)
and `sbd ch 235/236 DL wp` (IPC indications); record the counts. If the CP
asserts some seconds later (watchdog), it wanted RFS answers: that is the
userspace RFS piece of section 5. If the RFIC grant now works, keep
`init_end=1`.

After every run: `/root/modem-cp1.sh wipe` removes the NV copy; reboot to
power the CP off. Copy only the dmesg stream and `status` output off the
phone, after `grep -iE 'lotid|imei|imsi'` shows nothing.

## 7. Built and checked offline

- Build: `bin/omamobile kernel` + `r0s-gpu-pass2-j4.sh` + `bin/omamobile
  modules` with `KERNEL_DIR=~/omamobile-kernel/wt/modem-cp1
  KERNEL_OUT=~/omamobile-kernel/out-cp1`: all three pass. Release
  `7.3.0-rc6-omamobile-push1-g62b460d44230` (HEAD 62b460d44: binding
  7cbe34730, driver 98576c6ea, DT 62b460d44), modules tarball
  `out-cp1/modules-7.3.0-rc6-omamobile-push1-g62b460d44230.tar.zst`,
  DTB `out-cp1/arch/arm64/boot/dts/exynos/exynos2200-r0s-modem.dtb`.
  `modinfo` shows no alias (never autoloads).
- `checkpatch --strict`: clean. `W=1` (clang): no warnings in the driver.
  `dt-doc-validate` + `yamllint` on the binding: clean; `dt-validate` of
  the -modem DTB: nothing reported for the new node (dtschema 2026.9 in a
  scratch venv).
- Radio image: the stock `modem.bin` (CP tar) equals the first 72546512
  bytes of the backed-up `radio` partition; its TOC equals cbd's log entry
  for entry; CRC-32 (IEEE) of BOOT, MAIN, VSS and INFO equal the TOC's
  `crc` fields (so the driver's CRC check is the right algorithm).
- SBD layout: the driver's arithmetic, replayed in Python, gives every
  `RB_DESC` offset, `buff_pos_array_offset`, ring length and buffer region
  of stock's `print_sbd_config` / `create_sbd_mem_map` lines; struct sizes
  are pinned with `BUILD_BUG_ON`.
- NV: `efs/nv_data.bin` is 1048576 bytes in the 2026-12-04 backup, equal
  to the TOC's NV size.

## 8. Daily use: boot service, GNSS wiring, package

### 8.1 Kernel (`modem/cp2`)

- Branch `modem/cp2` = `phone/daily` (1d7ab0e16) + merge of `modem/cp1`
  (5127724cc) + 0a54a7cb2: an `off` stage (power_off_cp; no re-power in the
  same boot), optional sleep with the CP up (`allow_sleep`, 8.4) and
  `rfs_peek` (9). Worktree `~/omamobile-kernel/wt/modem-cp2`, output
  `~/omamobile-kernel/out-cp2`, release `7.3.0-rc6-omamobile-push1-g0a54a7cb214f`.
- **The new daily DTB is `exynos2200-r0s-modem`.** It already is the daily
  s2idle board plus the CP node (`#include "exynos2200-r0s-s2idle.dts"`,
  then `exynos2200-r0s-modem.dtsi`), so nothing had to move. The module has
  no device table, so the node does nothing unless r0s-modem.service (or a
  human) loads it.

### 8.2 `r0s-modem.service`

`/usr/lib/omamobile-r0s-modem/r0s-modem-start`, oneshot, enabled in
`multi-user.target`, ordered before the GNSS units:

1. Once per boot (`/run/r0s-modem.attempted`). A second start only reports:
   exit 0 if online, else 1 without touching anything.
2. Refuses unless `efs`, `sec_efs`, `cpefs` and `radio` read `ro=1` and are
   unmounted, and `exynos2200-cp` is not loaded yet. Checked: the
   initramfs storage guard (`initramfs/init`, `ufs_ro_pass`) sets every
   partition on every LUN read-only except the allowlist, which on r0s is
   `userdata` alone; `cpefs` is `sdd1` and `sdd` is not in a LUN list, so it
   is covered too.
3. `dd` of `radio` (O_DIRECT) and `debugfs -c` dump of `efs:/nv_data.bin`
   into `/run/r0s-modem` (tmpfs, 0700, umask 077); firmware path set to
   `/run` for the load.
4. `modprobe exynos2200-cp` (options from
   `/usr/lib/modprobe.d/omamobile-r0s-modem.conf`: `init_end=1
   radio_guard=1`), `echo online > stage` under `timeout 90` (the driver's
   own waits are bounded: cp_status 4 s, handshakes 3 s each, PHONE_START
   15 s), then checks `stage` = `online`.
5. Deletes both copies and restores the firmware path in every case. On
   failure it writes `off` (the CP is reset and stays off), logs `stage`,
   PMU, SMC and handshake lines, and exits 1. No retry.

It writes no block device; the NV copy is never printed and lives only
until the CP has it.

### 8.3 GNSS wiring

The shell's Location switch is `omamobile-gnss on|off` (package
`omamobile-gnss`): it enables `omamobile-gnss-nmea.socket` and the GeoClue
agent (`omamobile-geoclue-agent.service`, `--global`). GeoClue's NMEA
source connects to `/run/omamobile-gnss/nmea.sock`, which starts
`omamobile-gnss-nmea.service` and, bound to it, `omamobile-gnss.service`.
The package's drop-ins put those two on the r0s stack:

- `omamobile-gnss.service.d/50-r0s.conf`: `Requires=`/`After=r0s-modem.service`,
  `ExecStartPre=r0s-modem-online` (refuses with a message when the CP is not
  online, instead of letting Kepler fault-loop), `StartLimitBurst=3` in 300 s,
  and the gnss-r0s chroot start/stop of the bundle's `r0s-gnss.service`.
- `omamobile-gnss-nmea.service.d/50-r0s.conf`: the gnss-r0s NMEA FIFO.
- `r0s-gnss.service.d`, `r0s-gnss-nmea.service.d`: the same modem
  dependency and refusal for the bundle's test units (`r0s-gnss-force`).

`r0s-gnss-nmea.socket` and `omamobile-gnss-nmea.socket` listen on the same
path, so only one may be enabled. The package uses the switch's socket and
disables the bundle's at install. The modem dependency sits on the
services, not the socket: a socket ordered after a normal service would
loop (`sockets.target` comes before `basic.target`).

A failed CP therefore shows up as: Location on, GeoClue gets no
positions, `journalctl -u omamobile-gnss` says `the modem (CP) is 'off-stopped',
not online` three times, then systemd's start limit.

### 8.4 Sleep with the CP up: recommendation

- Now: the module holds a wakeup source from power-on, so the phone never
  enters s2idle while the CP runs (on r0s that is always, once the service
  works). Safe, costs idle power.
- Stock sleeps with the CP up [V]: 68 suspends in 7.5 min unplugged
  (STOCK-REFERENCE, power/), the CP mailbox interrupts are wake sources
  (`mcu_ipc.c` `enable_irq_wake`), and cpif's noirq suspend/resume clear
  and set `pda_active` with the mailbox interrupt 3 (`suspend_cp`,
  `resume_cp`).
- `modem/cp2` implements exactly that behind `allow_sleep=1` (off by
  default). **Recommendation:** keep the default until one attended s2idle
  run passes with the CP up, then switch: `options exynos2200-cp
  allow_sleep=1` in a `/etc/modprobe.d` file, reboot, `tests/s2idle.sh
  loop 10 30` on the charger. Pass: 10 wakes, `stage online` and `wdt 0`
  after each, `cp_mbox_irq_0` counted as a wake IRQ only when the CP sent
  something, no UFS lines. Stop: a missed wake, the CP watchdog, CP not
  online after a wake. The GNSS stack keeps its own sleep inhibitor during a
  session either way.

### 8.5 Install

Laptop (kernel, as for any daily kernel):

```sh
R0S_DTB=exynos2200-r0s-modem ~/omamobile-kernel/r0s-pack-boot.sh ~/omamobile-kernel/out-cp2
# + recovery image as usual; then with the phone up:
DEVICE=r0s KERNEL_OUT=~/omamobile-kernel/out-cp2 KERNEL_DIR=~/omamobile-kernel/wt/modem-cp2 bin/omamobile modules-push
scp -i ~/.ssh/omamobile_ed25519 ~/dev/jellespijker/phone/modem-pkg/omamobile-r0s-modem-0.1.0-1-any.pkg.tar.zst root@172.16.42.1:/var/tmp/
# flash with ~/omamobile-kernel/r0s-cycle.sh ~/omamobile-kernel/out-cp2 after the install below
```

Phone (root):

```sh
pacman -Q omamobile-gnss geoclue e2fsprogs        # all three present?
OMARCHY_ALLOW_DIRECT_PACMAN=1 pacman -U /var/tmp/omamobile-r0s-modem-0.1.0-1-any.pkg.tar.zst
systemctl is-enabled r0s-modem.service             # enabled
omamobile-gnss on                                  # or the Location switch
systemctl reboot
```

Pass lines after the reboot:

```sh
journalctl -b -u r0s-modem -o cat
#   r0s-modem: booting the CP (timeout 90 s)
#   r0s-modem: CP ONLINE (rat_mode 0); NV copy removed from /run
systemctl is-active r0s-modem                       # active
cat /sys/bus/platform/devices/15940000.modem/stage # online
ls /run/r0s-modem 2>&1                              # No such file or directory
dmesg | grep -c -E 'ufshcd.*(err|fatal)|SBFES'      # 0
omamobile-gnss status                              # location: on, GeoClue agent: on
# as the logged-in user, outdoors (indoors: it waits):
/usr/lib/geoclue-2.0/demos/where-am-i -t 120
#   a Location block with Latitude/Longitude/Accuracy (don't paste it anywhere)
systemctl is-active omamobile-gnss                  # active during the session, inactive ~1 min after
```

Refusal check (optional, one boot): `systemctl mask r0s-modem`, reboot,
`omamobile-gnss on`, run `where-am-i`: `journalctl -u omamobile-gnss`
shows `the modem driver is not loaded: GNSS needs the CP`, no `rfic`
faults, and after three tries `start-limit-hit`. `systemctl unmask
r0s-modem` and reboot to restore.

Rollback: `systemctl disable r0s-modem`, reboot (the CP stays off, GNSS
refuses); or flash the previous daily kernel with `exynos2200-r0s-s2idle`.

## 9. RFS long term, and an RFS server

**What the firmware says** [V, strings of the stock `modem.bin`, not
committed]: the CP's file client is `HIU/HIC/RFS` (`RfsHnd.c`,
`RfsDump.c`) plus an `NV_RFS` layer with `rfs_open_file`, `rfs_read_file`,
`rfs_write_file`, `rfs_lseek_file`, `rfs_close_file`, `rfs_delete_file`,
`rfs_rename_file`, `rfs_unlink_file`, NV delta writes
(`pal_Flash_WriteNVDelta`) on a flush timer (`tNvFlushTimer`), and the
frame log `RX RFS : Len=%d, Cmd=0x%X, Transation Id=0x%X`. Failure paths
are log lines that return an error: `RFS is not ready`, `rfs_wait_pda_cfrm
is failed`, `pkthndSendRFSMsg() failure`, `RFS mailbox is fully used`. No
RFS string sits next to an assert or a forced crash, and the vendor kernel
crashes the CP over RFS nowhere (`V/cpif`). M8 saw 140 unanswered requests
in 30 s and no crash.

**Reading [I]:** an unanswered RFS request costs the CP a timed-out wait
and a lost write, not a crash; NV changes the CP makes at runtime are simply
not kept (which is what we want: nothing reaches `efs`). Two things can
still go wrong over hours, and they are not decidable from strings:

- the RFS ring (512 slots) and the IPC rings to RIL (32 slots; `ch 235 DL
  wp 31` after 30 s in M8) fill up; the CP's senders then fail
  (`RFS mailbox is fully used`, IPC send failures), and some task might
  treat a full ring as fatal;
- a CP task blocked on a reply might trip the CP's own watchdog.

**Soak test (M9), one boot, on the charger, after 8.5:** read
`/sys/bus/platform/devices/15940000.modem/status` every 10 min for 4 h
(`stage`, `wdt`, `rat_mode`, the `sbd ch 245/235/236` lines), and run
`where-am-i -t 120` at the start and the end. Pass: `online`, `wdt 0`,
rat_mode 0 throughout, a fix at the end. Stop: `crashed` or a `CP
watchdog` line (then the server below, or an in-kernel drain, becomes
needed).

**Server design** (not built; only if M9 fails or NV persistence is ever
wanted):

- Kernel: expose SBD channel 245 as `/dev/r0s_rfs0` (one read = one CP->AP
  frame's payload, one write = one AP->CP frame; SIPC5 header added and
  stripped by the driver; SBD read/write pointers advanced; mailbox
  `MASK_SEND_DATA` interrupt to the CP after a write). The same helper can
  drain channels 235/236 (read and drop RIL-bound indications) if the IPC
  rings turn out to matter.
- Userspace `r0s-rfsd` (C, no Android code): learns the header from
  `rfs_peek` captures first (length, command, transaction id per the
  firmware's own log line; the 16-byte peek holds the SIPC5 header and the
  start of the RFS header, never file contents). Then:
  - a RAM tree in tmpfs, made at start with `debugfs -c` from `efs` and
    `cpefs` (the files of section 5), never written back;
  - open/read/lseek/close served from that tree; write/delete/rename/unlink
    applied to the RAM tree only and answered "ok", so the CP sees a working
    file system that forgets at reboot;
  - any path outside `/efs`, `/cpefs` and the NV files: "not found";
  - NV delta writes: applied to the RAM copy of `nv_data.bin`, answered ok.
- Same privacy rules: no payload in logs, the tree in tmpfs 0700, wiped at
  stop.

## 10. Built and checked offline (cp2)

- `modem/cp2` built with `bin/omamobile kernel`, `r0s-gpu-pass2-j4.sh`,
  `bin/omamobile modules`: all pass, release `7.3.0-rc6-omamobile-push1-g0a54a7cb214f`, tarball `out-cp2/modules-7.3.0-rc6-omamobile-push1-g0a54a7cb214f.tar.zst`, DTB `out-cp2/arch/arm64/boot/dts/exynos/exynos2200-r0s-modem.dtb`; checkpatch --strict clean; clang W=1 clean; no module alias.
- Package: `modem-pkg/build/build.sh` (Arch Linux ARM build image, as
  camera-pkg) -> `omamobile-r0s-modem-0.1.0-1-any.pkg.tar.zst` with
  `SHA256SUMS`. `systemd-analyze verify` of `r0s-modem.service` and of
  `omamobile-gnss{,-nmea}.service` with the drop-ins applied: no errors
  besides the paths that exist only on the phone. `shellcheck`: clean.
