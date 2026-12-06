# r0s: GNSS (GPS) plan and first step (2026-12-05)

Desk research and kernel work for the Galaxy S22's built-in GNSS. Nothing
in this file was run on the phone. Claims are marked **[V]** (checked in a
file, a binary or a build) or **[I]** (inferred).

Abbreviations, as in `STOCK-REFERENCE.md`:

- `V` = `/mnt/r0s-vendor`, the stock vendor partition.
- `VS` = the vendor kernel source,
  `/tmp/claude-1000/-home-jelle-dev-jellespijker-phone/4a9501d1-6803-4364-92e3-d83423792cff/scratchpad/vendor-src`
  (session-temporary): `VS/drivers/soc/samsung/gnssif/`,
  `VS/drivers/soc/samsung/cal-if/s5e9925/pmucal/pmucal_gnss_s5e9925.h`.
- `O7`, `B0` = `~/android/factory/r0s/ap/dts/{dtbo7,base0}.dts`.
- `W` = the new worktree `~/omamobile-kernel/wt/gnss-k1` (branch `gnss/k1`).
- `OUT` = `~/omamobile-kernel/out-gnss`.

## Verdict

- **On-device GNSS is feasible, with the closed stock daemon, but only once the modem (CP) runs** (C2a: the RF chip belongs to the CP; see "C2a on the phone"). It is not
  feasible with open code alone within weeks.
- **The best route is (A):** our own kernel driver, plus the stock `gpsd`
  in a small bionic chroot. The kernel driver is written and builds
  (branch `gnss/k1`). The stock `gpsd` already runs on the laptop under
  qemu: it reads the Kepler firmware out of its own file and goes straight
  to opening `/dev/gnss_ipc`. It does this without the HAL.
- Two things are still unknown and could each stop route A:
  1. Whether the hypervisor accepts the patch.
  2. Whether the core's RF side (the S5520 and its clock) works without
     anything else from Android. On the Pixel 9a, the same family of
     daemon brought up its Kepler core, and then the core hard-faulted at
     every engine start (`device/tegu/MODEM-PLAN.md`, G3).
- Time estimates:
  - First NMEA: about 2-4 weeks.
  - The kernel part: days of on-phone iteration from here.
- **Fallback, usable now (D):** a USB GNSS dongle through gpsd and GeoClue
  (§5). It takes about a day once USB host mode works.

## 1. Facts: the stock chain

### 1.1 Hardware [V]

- **The core.** Samsung S.LSI "Kepler", inside the SoC. Its ROM is 20210319 (BCMD 0x21 on the phone), which gpsd's table ties to the K401 image, not K040. It is not the
  modem.
  - The HAL reports `S.LSI,K040,SPOTNAV_4.6.2_7_E23`.
  - The RF chip is a separate S5520 (`gnss_rfic_chip_id=55200001` in
    `V/etc/gnss/gps.cfg`).
  - The core boots from an internal ROM. The daemon logs `Kepler ROM-SW
    version` and `ROM-SW-ID`.
- **PMU** 0x15860000. Registers:
  - `GNSS_CONFIGURATION` +0x3940
  - `STATUS` +0x3944
  - `CTRL_NS` +0x3950
  - `CTRL_S` +0x3954
  - `GNSS_IN` +0x3964

  The sequences come from `pmucal_gnss_s5e9925.h`:

  | Sequence | Steps |
  |---|---|
  | `gnss_init` | Set `CTRL_S` bit 3. Set `CONFIGURATION` bit 0. Wait for `STATUS` bit 0. Wait for `IN` bit 4. Clear `CTRL_NS` bit 8, then set bit 7. |
  | `reset_assert` | Clear `CTRL_NS` bit 7. Clear `CONFIGURATION` bit 0. Wait for `STATUS` 0. |
  | `reset_release` | `gnss_init` without the `CTRL_S` write. |
  | `active_clear` | Set `CTRL_NS` bit 8. |

  All of these are plain MMIO writes on this SoC.
  - The `SMC_CMD_REG` path in `pmucal_rae.c` applies to Exynos 2100 only.
  - The "APM pending" poll at 0x10E71A04 in `pmu-gnss.c` applies to
    Exynos 9630 only. On 9925 it is `return true`. This corrects
    STOCK-REFERENCE §1(c) step 5.
- **Mailbox** `samsung,exynos-gnss-mailbox` at 0x14c70000 (0x200 bytes),
  SPI 49 (`O7`:5666-5678).
  - Exynos layout: INTGR0 0x8, INTCR0 0xc, INTMR0 0x10, INTSR0 0x14,
    INTGR1 0x1c, INTCR1 0x20. Four shared registers start at 0x100.
  - AP→GNSS doorbells (INTGR1 bit n): bcmd 0, req_fault_info 1,
    ipc_msg 2, ack_wake_set 3, ack_wake_clr 4.
  - GNSS→AP interrupts (INTSR0 bit 16+n): bcmd 0, rsp_fault_info 1,
    ipc_msg 2, req_wake_clr 4 (never unmasked), simple_lock 15.
  - Boot-command (BCMD) registers: SR0 = `flags<<16 | cmd`, SR1 = param1,
    SR2 = param2, SR3 = 0xff (the core puts its reply there). Command 0x4,
    "branch", gets no reply.
- **Core interrupts** (`O7`:5683):

  | Name | Interrupt |
  |---|---|
  | ACTIVE | SPI 34 |
  | WATCHDOG | SPI 478 |
  | WAKEUP | SPI 477 |
  | SW_INIT | SPI 476, edge |

  Stock `/proc/interrupts` shows `kepler_sw_init_handler` 2 and
  `gnss_mailbox` 11 after boot.
- **Bus windows (BAAW)** at 0x147E0000. These are plain MMIO writes, made
  after the TZPC SMC.
  - DRAM windows (+0x20..+0x3c): the core's 0x60000000 and 0xa0000000 map
    onto the carve-out.
  - CMGP windows (+0x00..+0x1c): the core's 0xB4C50000-0xB4C90000 maps to
    the AP's mailbox block at 0x14C50000, and its 0xB1A0F000 maps to CHUB
    SRAM at 0x0297F000.
- **Reserved memory:** `gnss_rmem`, 6 MiB at 0x8_a160_0000 (`B0`:176).
  - Our DT already has exactly this region, `no-map`
    (`exynos2200-r0s.dts`, `gnss@8a1600000`). There is no conflict with
    the sboot carve-outs: `dnc-fw` starts right after it, at 0x8a1c00000.
  - The new node only labels the region (`gnss_rmem`). No address changed.
- **Layout of the carve-out** (`O7`:5700-5719):

  | Offset | Size | Contents |
  |---|---|---|
  | 0 | up to 0x380000 | code |
  | 0x200000 | 0x180000 | fault dump |
  | 0x380000 | 0x80000 | IPC area |
  | 0x380000 | 0x40000 | RX queue (part of the IPC area) |
  | 0x3c0000 | 0x3ff80 | TX queue (part of the IPC area) |
  | 0x3fff80 | 32 words | queue registers (part of the IPC area) |

  The queue-register indices are TX tail 0, TX head 1, RX tail 2,
  RX head 3, tx_ipc_msg 4 (the AP writes 0x82 there before ringing) and
  rx_ipc_msg 5.

  Every frame starts with the 12-byte "EXYNOS" header: 0xABCD, seq,
  cfg 0xC000, len including the header, ch 0, ch_seq. Frames are padded
  to 4 bytes.

### 1.2 Kernel drivers on stock [V]

- `gnssif.ko` and `gnss_mbox.ko` ("GNSSIF-20230328R1",
  `VS/.../gnssif/`, 5.9k lines in all). The core does not use the kernel's
  own `drivers/gnss` class.
- The misc device is `/dev/gnss_ipc`, with ioctls `'K'`:

  | Number | ioctl | Notes |
  |---|---|---|
  | 0x00 | RESET | Hold reset. |
  | 0x01 | LOAD_FIRMWARE | `{u32 size; u32 offset; void *bin}`. |
  | 0x02 | REQ_FAULT_INFO | |
  | 0x03 | REQ_BCMD | `{u16 flags; u16 cmd; u32 p1; u32 p2; u32 ret}`. |
  | 0x04 | READ_FIRMWARE | |
  | 0x05/0x06/0x07 | sensor GPIO / TCXO / sensor power | No implementation on 9925. |
  | 0x10 | SET_WATCHDOG_RESET | Expires the AP watchdog. |
  | 0x11 | READ_SHMEM_SIZE | |
  | 0x12 | READ_RESET_COUNT | |
  | 0x13 | RELEASE_RESET | |
  | 0x14 | POWER_ON | |
  | 0x15 | LOAD_DATA | |
  | 0x20/0x21 | GET_SWREG / GET_APREG | |

- `read()` returns one frame payload, padding included. With the core
  down, `read()` and `write()` return the value `SIGHUP` (1). `poll()`
  returns POLLHUP when the core is offline or faulted.
- **Power-on** (`kepler_power_on`):
  1. Clear the mailbox.
  2. Run `gnss_init`.
  3. Wait up to 1 s for SW_INIT.
  4. Enable the ACTIVE interrupt.
  5. Wait 100 ms.
  6. **TZPC SMC.**
  7. Program the BAAW windows.

  **Reset release** is the same with `gnss_reset_release`, and it adds 1
  to the reset count.
- **LOAD_FIRMWARE** copies the user buffer to `base+offset`, then makes
  **HVC verify** of (`base+0`, size, 0x380000) and the **HVC stage-2**
  call.

### 1.3 Every secure-world call [V]

| # | Call | Arguments | When | Source |
|---|---|---|---|---|
| 1 | SMC `0x82000710` (`SMC_CMD_CONN_IF`) | a1 = 0 (`EXYNOS_GNSS<<31 \| EXYNOS_SET_CONN_TZPC` = 0), a2 = a3 = 0 | after each power-on and reset release, before BAAW | `VS/.../gnssif/pmu-gnss.c` `gnss_request_tzpc()`; ID in `VS/include/soc/samsung/exynos-smc.h` |
| 2 | HVC `0xc6000110` (VERIFY_SUBSYSTEM_FW) | a1 = `0<<32 \| 6` (fw_id 0, subsystem index 6 = "GNSS" in `B0` s2mpu `subsystem-names`), a2 = 0x8a1600000, a3 = image size, a4 = 0x380000 | after each LOAD_FIRMWARE | `gnss_io_device.c:417`, `exynos-s2mpu.c` |
| 3 | HVC `0xc6000111` (REQUEST_FW_STAGE2_AP) | a1 = 6 | after a successful verify | same |

The same two HVC IDs already return 0 on this phone for G3D and ABOX.

The vendor code also contains these calls, which the S22 does not make or
which are refused here:

- `SMC_CMD_REG` (-101) secure SFR writes: Exynos 2100 only.
- `exynos_smc_readsfr`: in `get_swreg`, only on Exynos 9630 and 3830.
- `dbg_snapshot_expire_watchdog`: called by ioctl 0x10. The new driver
  refuses that ioctl.

### 1.4 Firmware [V, new]

- There is no firmware file. Two images are **appended after the end of
  the gpsd ELF**. The ELF ends at 0x2decf0 of a 4,373,576-byte file. Each
  image is followed by a 42-byte ASCII footer:

  | Footer | Image | Starts at file offset |
  |---|---|---|
  | `K040-00000659900-0000000000000004-55200001` | K040, 659,900 bytes (EVT0 silicon, ROM 20200925) | 0x2decf0 |
  | `K401-00000703816-0000000000000004-55200001` | K401, 703,816 bytes (EVT1 silicon, ROM 20210319: **our core**, see §4 C1b) |  right after |

  The footer fields are chip, size, the chip-config offset (4) and the RFIC
  ID.
- `gpsd` writes the chip config generated from `gps.cfg` into the image at
  offset 4 (0x330 bytes). It then loads the image at carve-out offset 0
  (`Patch data - size:659900 addr:0x0` for K040; K401 is 0xABD48 bytes).
  Both fit inside the 0x380000 that verify allows.
- A copy of the K040 image is at `OUT/kepler-K040.bin` (sha256
  `d7181f09…e94b7`). It is for later experiments only, and must not be
  committed.

### 1.5 Userspace on stock [V]

- `init.gps.rc` runs `gps.sh`, which runs `/vendor/bin/hw/gpsd -c
  /vendor/etc/gnss/gps.cfg` as user `gps`.
  - `gpsd` is 64-bit bionic and needs only: libc, libm, libdl, ld-android,
    libc++, liblog, libandroid_net (+libnetd_client), libssl, libcrypto and
    libz.
  - It is Samsung's "SPOTNAV" engine, with CSR/SiRF heritage: SLL, OSP
    codec, `SIRF_MSG_SSB_*`. It speaks to the core over `/dev/gnss_ipc`.
- **The HAL**, `vendor.samsung.hardware.gnss@2.1-service` (HIDL), loads
  `lib64/hw/vendor.samsung.hardware.gnss@2.1-impl.so`.
  - That library exports `HIDL_FETCH_ISehGnss` and three more.
  - It connects to gpsd on the **abstract Unix socket `@GNSSND`**. The
    socket name was seen under qemu.
  - This is the same socket and the same engine family as the Pixel 9a's
    `gnssd` (`device/tegu/MODEM-PLAN.md` G0/G3).
- Optional parts:
  - RIL (`libsecril-client` in the HAL wrapper; cell-ID and control-plane
    assistance).
  - SUPL (port 7275).
  - PSDS/SGEE downloads (`1.ssiloc.com`).
  - The sensor hub, which is a client of Kepler (STOCK-REFERENCE §1).
- **NMEA** is produced by `gpsd` (`SllGnssNmeaEncode`, `NmeaBitmask`). It
  goes to the HAL through `@GNSSND`. With `debug_dir` set, it also goes to
  a `%s/nmea` / `gnss_nmea_*.txt` log.

### 1.6 What gpsd does without Android: a laptop run under qemu [V, new]

`OUT/gpsd-root` is a 4.6 MB bionic root:

- the runtime APEX's linker64, libc, libm and libdl;
- the system libraries listed above;
- `gpsd`, `gps.cfg`, `gps.debug.cfg` and `ca.pem`;
- `libpropshim.so`.

It ran in a user-namespace chroot with no network, using
`qemu-aarch64-static`. Results:

- No linker config is needed; the default paths work.
- gpsd **waits for the property `service.bootanim.exit=1`**. Without
  `/dev/__properties__`, `libpropshim.so` (LD_PRELOAD, source in
  `OUT/propshim/propshim.c`) answers that property and a few `ro.*`
  values. With `PROPSHIM_TRACE=1` it logs every property gpsd reads.
- It then listens on `@GNSSND`, goes `UNUSABLE -> CODELOAD` with no HAL
  and no client, and opens `/dev/gnss_ipc`. It retries every second.
- On a dummy device file, its ioctl order was:
  1. READ_RESET_COUNT (0x4b12).
  2. REQ_BCMD (0x4b03), for "Kepler EXE address" and the version.
  3. Read the appended image and generate the chip-config patch.
  4. REQ_BCMD, which failed here, so "Kepler version check failed", then
     RESET (0x4b00), RELEASE_RESET (0x4b13), BCMD, REQ_FAULT_INFO
     (0x4b02), RESET.

  POWER_ON (0x4b14) was not reached on this error path. It probably
  follows a reset count of 0 (stock's first boot). If it doesn't on the
  phone, `echo on > kepler_power` first (§4).
- gpsd also reads `/sys/devices/system/chip-id/evt_ver`, which is absent
  here. On the Pixel 9a that file did not matter.

## 2. Options

| Option | Verdict | Effort | Blockers / risks |
|---|---|---|---|
| **A**: our kernel driver + stock `gpsd` in a bionic chroot (later the stock HIDL HAL or our own client for positions) | **Best on-device route.** Kernel written; daemon proven to start | Kernel: 2-5 days on the phone from here. First NMEA: +1-2 weeks. Total 2-4 weeks | (1) the core must boot from ROM and raise SW_INIT; the TZPC SMC must succeed under our EL1/EL2 set-up. (2) The hypervisor must accept the patch; it is unchanged from stock, so likely. (3) Unknown RF/clock needs (S5520, DCXO), and Pixel 9a-style hard-faults at engine start. (4) A position session needs a client on `@GNSSND`: the stock HIDL HAL + hwservicemanager in the existing `omamobile-gnss` vendor-chroot runner (BINDER=yes already covers hwbinder), plus a HIDL `IGnss@2.1` client modelled on `bionic/gnss-aidl`; or a decoded `@GNSSND` protocol, which would serve the Pixel 9a too |
| **B**: talk to the core ourselves | Possible only after A runs, as reverse engineering | Months | The image is extractable (§1.4). The BCMD codes, start-up order and message set are unknown. The payloads are SiRF OSP-derived (`OSP CODEC`, `SIRF_MSG_SSB_*`; position via `tSIRF_MSG_POS_REQ`), and SiRF's public OSP ICD would cover part of them. A running A with `trace_ioctl=1 trace_ipc=1` records every BCMD and frame. Not NMEA, and not a format Linux gpsd knows |
| **C**: the sensor hub's location features | Not useful | - | The hub is a *client* of Kepler: its `gnssIpcTask` sends position requests to the core. It needs Kepler already booted by gpsd, plus the 3-6-week CHUB bring-up |
| **D**: USB GNSS dongle | **Fallback, usable now** | About 1 day after USB host works | USB host mode is untested. While the dongle uses the port, there is no USB gadget networking: ssh over Wi-Fi. Prefer a CDC-ACM dongle (u-blox 7/8, e.g. VK-172): `CONFIG_USB_ACM=m` is set, but PL2303/CH341 adapters are not built |

Network location (GeoClue with Wi-Fi scanning) is a cheap addition to any
option once Wi-Fi works. It needs no GNSS hardware.

## 3. The kernel step: branch `gnss/k1` (C1)

Branch `gnss/k1` starts from `phone/daily` (586602acc). Worktree `W`,
output `OUT`. Not pushed.

| Commit | What |
|---|---|
| `e216fd961` | `soc: samsung: exynos2200-gnss`: the driver (`drivers/soc/samsung/exynos2200-gnss.c`, `CONFIG_EXYNOS2200_GNSS`, default m) |
| `25461a45e` | `arm64: dts: exynos2200-r0s`: the `gnss@14c70000` node |
| `d9b93a618` | Logs every ioctl by default (`trace_ioctl=1`), to record the daemon's start-up order |
| `2c5bdf5cb` | Renames the sysfs files to `kepler_power` and `kepler_status` and adds them in probe. C1a on the phone failed with `cannot create duplicate filename .../power`: every device already has the PM `power/` directory. A failure now unwinds the whole probe |
| `94af47e44` | REQ_FAULT_INFO with no answer returns 0, as stock, not -EIO |

**The `gnss@14c70000` node:**

- mailbox and BAAW regs;
- five interrupts, as in stock;
- `memory-region = <&gnss_rmem>` (the existing carve-out, now labelled);
- `samsung,pmu-syscon`.

**The driver** has the stock ioctl ABI and `/dev/gnss_ipc`.

- **At probe** it touches the hardware only once: a read of the PMU's
  GNSS registers.
- **The mailbox, the BAAW windows and the carve-out are written only at
  power-on.** Power-on comes from POWER_ON, or `on` written to the
  device's sysfs `kepler_power` file.
- **sysfs** under `/sys/bus/platform/devices/14c70000.gnss/`:
  - `kepler_status`: state, PMU registers, SW_INIT and frame counters; once
    powered, also the mailbox shared registers and queue pointers.
  - `kepler_power`: `on`, `off` (asserts reset from any state) or `release`.
- **Module parameters:**

  | Parameter | Default | Effect |
  |---|---|---|
  | `sw_init_wait` | 1 | |
  | `tzpc` | 1 | 0 skips the SMC and BAAW |
  | `fw_verify` | 1 | 0 skips both HVCs |
  | `trace_ioctl` | 1 | |
  | `trace_ipc` | 0 | Hex-dumps 64 bytes of every frame |

- **Refused:** SET_WATCHDOG_RESET, GET_SWREG, and the sensor and TCXO
  ioctls (as on stock 9925).
- **Differences from stock:**
  - If the PMU says the core is already on at power-on, it asserts reset
    and powers up cleanly. Stock asserts reset and then waits for SW_INIT.
  - If power-on fails, it asserts reset again.
  - A bad RX frame drops the queue. Stock stalls.
  - LOAD_FIRMWARE warns when an image runs past 0x380000.
  - GET_APREG returns the real `CTRL_NS`, `CTRL_S`, `STATUS` and
    `GNSS_IN`. Stock reads another SoC's offsets.
- **Build:** stage 1 was clean. The driver compiled without warnings. The
  DTB carries the node, and its interrupts match stock byte for byte.
  Stage 2 (`r0s-gpu-pass2-j4.sh`) and `omamobile modules` were clean too: kernel `7.3.0-rc6-omamobile-push1-gaaa85b8d55f3`, `OUT/arch/arm64/boot/Image.gz`, `OUT/modules-7.3.0-rc6-omamobile-push1-gaaa85b8d55f3.tar.zst` (contains `exynos2200-gnss.ko`).

**Risks:**

- **Memory:** the carve-out is unchanged (same address and size as stock,
  `no-map`). The BAAW windows send the core's DMA only into it. The other
  BAAW window lets the core reach the ALIVE mailboxes and CHUB SRAM, as on
  stock. Nothing new is reserved or unreserved, so the UFS fatal-error
  class of bug (wrong carve-outs) is not touched.
- **Secure world:** exactly the three calls in §1.3. If the SMC returns
  non-zero, the driver asserts reset and stops before writing BAAW.
  Writing BAAW without TZPC could abort.
- **Stage-2:** after the stage-2 HVC, the hypervisor may restrict AP
  writes to the code area. A second LOAD_FIRMWARE would then fault in
  `copy_from_user`. Stock has the same order, so gpsd presumably loads the
  image once [I].

## 4. Phone test plan (the main session runs it)

### Stage C1a: power the core without gpsd

```sh
modprobe exynos2200-gnss        # or insmod .../exynos2200-gnss.ko
G=/sys/bus/platform/devices/14c70000.gnss
dmesg | grep -i gnss            # "probe: PMU CONFIGURATION ... STATUS ...", "/dev/gnss_ipc ready"
cat $G/kepler_status
echo on > $G/kepler_power
dmesg | tail -20
cat $G/kepler_status
echo off > $G/kepler_power
cat $G/kepler_status
```

**Pass:**

- `SW_INIT interrupt`
- `TZPC SMC returned 0`
- `BAAW: ... 0 mismatches`
- `state offline -> online`
- `kepler_status` shows PMU `STATUS 0x1`, and the mailbox shared registers read
  back.

**Failure triage:**

- **`PMU 0x3944 timed out`:** the PMU sequence does not take. Report the
  dump.
- **`no SW_INIT within 1000 ms`:** retry with `rmmod exynos2200-gnss;
  modprobe exynos2200-gnss sw_init_wait=0`. If the SMC and BAAW then
  succeed, the core is alive but the interrupt routing is wrong. Check
  `grep kepler /proc/interrupts`.
- **`TZPC SMC returned` non-zero:** stop. Report the value.

### Stage C1b: the stock gpsd loads its patch

**First run, 2026-12-05 (`g2c5bdf5cb533`): failed at the version check.**
Logs are in `~/android/reference/r0s-gnss/` and are private.

What worked:

- The core came out of reset and SW_INIT fired. The TZPC SMC returned 0,
  and BAAW had 0 mismatches.
- The ROM answered two boot commands:
  - BCMD 0x21 returned 0x134628f, which is the ROM-SW version 20210319.
  - BCMD 0x22 returned 0x18200251, which is the hardware version.

What failed:

- gpsd logged `Configured Kepler device:'20' and ROM-SW-ID:'20210319'
  mismatch!`, then `Kepler version check failed`. It never sent
  LOAD_FIRMWARE.
- Cause [V, from gpsd's disassembly]: gpsd picks the image by SoC revision.
  - For `ro.hardware` s5e9925 it calls `get_evt_ver()`. That function
    reads `/sys/devices/system/chip-id/evt_ver` (a file from the vendor
    chipid driver; it reads "EVT%X.%X", or "EVT0" for revision 0) and runs
    `atoi()` on the text after "EVT".
  - Main revision 1 selects **K401**. Main revision 0, or a missing file,
    selects **K040**.
  - The version table (fn 0x97f08, jump table at 0x49a8d) expects ROM
    20200925 for device 20 and **20210319 for device 21**.
  - Our mainline kernel has no such file, so gpsd chose K040 (device 20)
    for a core whose ROM is the device-21 one [I: K401 = device 21; it is
    the only other image, and the EVT1 branch].
  - This also fits the stock driver: it waits for SW_INIT only when the
    revision is not 0, and the phone does raise SW_INIT.
  - Why stock's HAL string says K040 is not explained.

Other points from the first run:

- POWER_ON from hold_reset fails with EPERM. Stock does the same: power-on
  needs the offline state. gpsd then makes RESET (EPERM) and RELEASE_RESET,
  which works. So C1a leaving the core in hold_reset is fine, and a fresh
  boot is not needed.
- REQ_FAULT_INFO timed out because the ROM does not answer it. The driver
  returned -EIO; stock returns 0. Fixed in commit `94af47e44`.
- The `ld.so: ... cannot be preloaded` lines come from the host's glibc
  `timeout` and `chroot`, which also see LD_PRELOAD. They are harmless:
  bionic gpsd did get the shim.

**Second run** (kernel and modules `7.3.0-rc6-omamobile-push1-gaaa85b8d55f3`, new `OUT/gpsd-root.tar.gz`,
which has `sys/devices/system/chip-id/`): don't mount sysfs into the
chroot. Write `evt_ver` from the real SoC revision instead.

```sh
G=/sys/bus/platform/devices/14c70000.gnss
rm -rf /var/lib/gpsd-root; mkdir -p /var/lib/gpsd-root
tar -xzf gpsd-root.tar.gz -C /var/lib/gpsd-root --strip-components=1
R=/var/lib/gpsd-root
cat /sys/devices/soc0/revision          # hex: first digit main, second sub; expect 1x
rev=$(cat /sys/devices/soc0/revision)
printf 'EVT%X.%X\n' $(( 0x$rev >> 4 )) $(( 0x$rev & 0xf )) > $R/sys/devices/system/chip-id/evt_ver
cat $R/sys/devices/system/chip-id/evt_ver   # want EVT1.x; if it says EVT0..., write EVT1.0 by hand and note it
modprobe exynos2200-gnss
mount --bind /dev $R/dev; mount -t proc proc $R/proc
LD_PRELOAD=/system/lib64/libpropshim.so timeout 60 chroot $R /vendor/bin/hw/gpsd -c /vendor/etc/gnss/gps.cfg > /root/gpsd-c1b2.log 2>&1
dmesg | grep -i gnss > /root/gnss-c1b2-dmesg.txt
cat $G/kepler_status > /root/gnss-c1b2-status.txt; cat $R/data/vendor/gps/chip.info
echo off > $G/kepler_power
umount $R/proc $R/dev
```

**Pass:**

- gpsd logs `Found bin for chipset K401, looking for K401` and no
  mismatch.
- dmesg shows `LOAD_FIRMWARE: offset 0 size 0xabd48` (703,816 bytes),
  `HVC verify returned 0x0` and `stage 2 returned 0x0`.
- After that, more BCMDs follow (including cmd 0x4, "branch"), and gpsd
  leaves CODELOAD.

**If verify fails:** send the value. A non-zero verify result is a
hypervisor return code.

**If the core then faults:** `ACTIVE`/`WATCHDOG` in dmesg, or another
`KEP FAULT`. Send both logs.

**Second run (2026-12-05, `g94af47e44279`, SoC revision 0x12, so
`EVT1.2`): passed.**

- `chip.info` read `S.LSI,K401`.
- `LOAD_FIRMWARE: offset 0x0 size 0xabd48`, `HVC verify returned 0x0`
  and stage 2 `0x0`.
- `LOAD_DATA` loaded the chip config (offset 4, 0x330 bytes).
- BCMD 0x2 with param1 0x60000001 is the RUN command: it starts the code
  at 0x60000000 in Thumb mode.
- gpsd went `CODELOAD -> OPERATIONAL` (`chip_type:21 hw_id:18200251
  rom_sw_id:20210319`) and sent the DCXO data and an SSB message.
- There was no KEP FAULT and no ACTIVE or WATCHDOG interrupt.

**Is the core running?** Partly proven. `kepler_status` after the run:

- TX head 428 = tail 428. **The core consumed gpsd's two TX frames:** its
  firmware runs and serves the queue.
- `rx_frames 0`, RX head 0: the core sent nothing back during the minute.
- gpsd's log stops 1 ms after OPERATIONAL. Its 1.5 s "codeload verify"
  timer was armed, and gpsd made no RESET, so it did not judge the start a
  failure.
- The likeliest reading [I]: gpsd is idle in OPERATIONAL, and the core
  answers only once a session starts. Nothing starts a session without a
  client on `@GNSSND`.
- The other reading: the core's replies never reach our RX queue. That
  would be a driver problem.
- The PMU changed after the run. `GNSS_IN` went 0x10 → 0x4 and `CTRL_NS`
  went 0xc1 → 0xd1, which is consistent with the core going to sleep.
- The RF chip (S5520) and the clock are not proven yet. gpsd only pushed
  DCXO calibration (none stored yet) and got no fault. Satellites in
  `$GPGSV` will be the proof.

Driver commit `aaa85b8d5` adds per-interrupt mailbox counters, bad-frame
counts and the `tx_ipc_msg`/`rx_ipc_msg` words to `kepler_status`. The
next run tells the two readings apart (§4 C1c).

**The wakelock error** (`open /sys/power/wake_unlock errno 2`): sysfs is
no longer mounted into the chroot, and `r0s-gnss-gpsd` provides
`/sys/power/wake_lock` and `/sys/power/wake_unlock` as plain files.
`CONFIG_PM_WAKELOCKS` is not needed.

### Stage C1c: gpsd as a service, with IPC tracing

Kernel and modules: `7.3.0-rc6-omamobile-push1-gaaa85b8d55f3`. Files in
`OUT/r0s-gnss/`:

- `r0s-gnss-gpsd`: the runner. It unpacks the root once, writes `evt_ver`
  from `/sys/devices/soc0/revision`, adds the wakelock stub files, loads
  the module, binds `/dev` and `/proc`, and execs gpsd in the chroot.
- `r0s-gnss-gpsd.service`.
- `r0s-gnss-wait-fix`.
- `gpsd-root.tar.gz`.

The source of these files is `device/r0s/gnss/`.

```sh
install -Dm755 r0s-gnss-gpsd /usr/lib/r0s-gnss/r0s-gnss-gpsd
install -Dm644 r0s-gnss-gpsd.service /etc/systemd/system/r0s-gnss-gpsd.service
install -Dm644 gpsd-root.tar.gz /usr/share/r0s-gnss/gpsd-root.tar.gz
install -Dm755 r0s-gnss-wait-fix /usr/local/bin/r0s-gnss-wait-fix
rm -rf /var/lib/r0s-gnss/root            # old roots from C1b don't matter; this one is new
mkdir -p /etc/systemd/system/r0s-gnss-gpsd.service.d
printf '[Service]\nEnvironment=R0S_GNSS_MODOPTS=trace_ipc=1\n' > /etc/systemd/system/r0s-gnss-gpsd.service.d/trace.conf
rmmod exynos2200-gnss 2>/dev/null; systemctl daemon-reload
systemctl start r0s-gnss-gpsd; sleep 120
G=/sys/bus/platform/devices/14c70000.gnss
cat $G/kepler_status
journalctl -u r0s-gnss-gpsd -b --no-pager > /root/gnss-c1c-gpsd.log
dmesg | grep -i gnss > /root/gnss-c1c-dmesg.txt
grep -c '@GNSSND' /proc/net/unix
systemctl stop r0s-gnss-gpsd; cat $G/kepler_status
```

**Reading the result:**

| `kepler_status` shows | Meaning |
|---|---|
| `ipc` count > 0 or `rx_frames` > 0 | The core talks. `gnss rx:` hex dumps are in dmesg. |
| `ipc` 0 and `rx_frames` 0 | The core is idle until a session starts, which is the expected reading. Go on to the client. |
| `rx_bad` > 0, or a frame that does not start `cd ab` | The RX framing is wrong. Send me the dumps. |

**Fallback test right now:** with the USB dongle (§5), check the GeoClue
chain and the wait-for-fix script:
`gpspipe -r | r0s-gnss-wait-fix --source - --timeout 600`.

**Next, after C1b:**

1. **The client: positions out of gpsd.**
   - gpsd's only client interface is `@GNSSND`, in Samsung's binary "BETP"
     protocol (`betp_encode_and_send`, `BETP_Wrapper` in the HAL). It
     speaks NMEA only to that client. No open implementation is known.
   - **Route 1, recommended: the stock HIDL HAL plus a small client.**
     - Run `vendor.samsung.hardware.gnss@2.1-service` (it loads
       `vendor.samsung.hardware.gnss@2.1-impl.so`, which connects to
       `@GNSSND`) with `hwservicemanager` from the stock system image. The
       kernel already has binderfs with `hwbinder`
       (`CONFIG_ANDROID_BINDER_DEVICES="binder,hwbinder,vndbinder"`).
     - Then a bionic client modelled on
       `packages/omamobile-gnss/bionic/gnss-aidl/omamobile-gnss-client.c`.
       It needs hand-written hwbinder transactions: get
       `android.hardware.gnss@1.0::IGnss/default`; `setCallback`
       (code 1), `setPositionMode` (8), `start` (2); and a callback object
       whose `gnssNmeaCb` (`IGnssCallback` code 4) writes NMEA to a FIFO.
       The code numbers follow the .hal method order [I].
     - The `packages/omamobile-gnss` vendor-chroot runner already does a
       private binderfs, a servicemanager, a property store and the shim.
       A `gnss-r0s` profile would add hwservicemanager, gpsd and the HAL,
       and `tools/extract-vendor-chroot` would learn `-d r0s`.
     - Effort 1-2 weeks. HIDL has no NDK, unlike the Pixel 9a's AIDL HAL;
       the callback server is the hard part.
   - **Route 2: a direct `@GNSSND` client.** Capture the BETP traffic with
     a socket-logging LD_PRELOAD in gpsd while route 1 runs, then replace
     the HAL and the client with a small program. It removes binder. It
     also serves the Pixel 9a, whose `gnssd` uses the same socket. Effort
     1-2 weeks after route 1 works.
2. **GeoClue.** Reuse `omamobile-gnss-nmea`. Give it the client's FIFO with
   `--fifo /var/lib/r0s-gnss/root/data/vendor/gps/nmea_out`. It serves
   `/run/omamobile-gnss/nmea.sock` to GeoClue (`[network-nmea]`) and a pty
   to gpsd. Then the omamobile-gnss Location switch and the GeoClue agent
   work unchanged.
3. **Wait for a fix** (once NMEA flows; phone at a window, timeout 15 min
   for a cold start without assistance):

   ```sh
   r0s-gnss-wait-fix --source /run/omamobile-gnss/nmea.sock --timeout 900 --log /root/gnss-fix-masked.nmea
   ```

   - First expect `$GPGSV` (also `$GLGSV`, `$GAGSV`, `$GBGSV`) with
     satellites in view and C/N0 rising above about 30 dB-Hz.
   - Then `$GPGGA` with fix quality 1, usually 30 s to several minutes
     after the first strong satellites.
   - Exit 0 means a fix, 1 means a timeout (it prints what it saw). The log
     has latitude and longitude replaced by `MASKED`. Never commit the
     unmasked journal.

### Stage C2: the HAL and a client (route 1), built and tested under qemu

C1c on the phone (`gaaa85b8d55f3`):

- The service ran and `@GNSSND` was there.
- `ipc 0`, `rx_frames 0`, `TX head = tail 428`: the core idles until a
  session starts, as expected.

**What is built** (sources in `device/r0s/gnss/`; laptop outputs in
`OUT/r0s-gnss/`, bundled as `OUT/r0s-gnss-bundle.tar.gz`, which holds
stock binaries and is private):

- `extract-r0s-gnss-image` builds the chroot image from the stock
  partitions mounted on the laptop (`/mnt/r0s-system`, `/mnt/r0s-vendor`).
  It contains:
  - the runtime APEX linker and bionic;
  - `hwservicemanager` and `servicemanager` with their system and
    system_ext libraries;
  - gpsd, `vendor.samsung.hardware.gnss@2.1-service` and its two
    passthrough implementations (`android.hardware.gnss@2.1-impl.so`, which
    the service loads, and `vendor.samsung.hardware.gnss@2.1-impl.so`).

  Vendor processes get vendor and VNDK v31 libraries, plus the system's
  libc++ and LL-NDK libraries. That is 129 files, and the `MANIFEST` has
  their hashes.
- `r0s-gnss-hidl-client.c` is a bionic C program that speaks hwbinder by
  hand. HIDL has no NDK.
  - The transaction codes were read from the stock proxies (`BpHwGnss`,
    `BpHwGnssCallback`, `BpHwServiceManager`): get 1; setCallback 1, start
    2, setPositionMode 8; callbacks location 1, status 2, sv 3, nmea 4,
    capabilities 5.
  - Its parcels were checked against the stock `libhidlbase` `Parcel`
    under qemu (`OUT/r0s-gnss/test/parceltest.c`). The interface token, the
    `get()` strings, `setPositionMode` and the interfaceChain reply match
    object for object.
  - It writes NMEA to a FIFO and counts GSV sentences and GGA fixes. It
    never prints a position.
- `profiles/gnss-r0s.conf` is a profile for the existing
  `omamobile-vendor-chroot` runner (packages/omamobile-gnss). It does the
  following:
  - BINDER=yes;
  - starts hwservicemanager, gpsd, the HAL and the client;
  - links `/system_ext`;
  - binds `/dev/gnss_ipc`;
  - writes `evt_ver` from `soc0/revision`;
  - provides the wake-lock files;
  - creates the NMEA FIFO `$STATE/data/vendor/gps/nmea_out`.

  `props.conf` sets `service.bootanim.exit=1` and the `ro.*` values.
- Units:
  - `r0s-gnss.service`: the runner, with a sleep inhibitor; its
    `ExecStopPost` holds the core in reset.
  - `r0s-gnss-nmea.socket` and `r0s-gnss-nmea.service`: the omamobile-gnss
    NMEA bridge on `/run/omamobile-gnss/nmea.sock`, started on demand by
    GeoClue.
  - GeoClue's `90-omamobile-gnss.conf` and the agent user unit, copied
    from omamobile-gnss.
- `install-r0s-gnss` installs it all. It only installs files and starts
  nothing.
- The bionic pieces build with the kernel's Android clang and AOSP's bionic
  headers (sparse checkout in `~/omamobile-kernel/aosp/bionic`). No NDK is
  needed.

**Tested under qemu** (`qemu-aarch64` 11.1.0 built in
`~/omamobile-kernel/aosp/qemu`, with two local test hacks):

- The hacks:
  - binder ioctls pass straight through with `-B 0`;
  - the tagged-address prctl is refused, because bionic's tagged heap
    pointers can't reach an x86 kernel.
- The run used a user-namespace binderfs and no network. Result:
  - hwservicemanager came up ("hwservicemanager is ready now", once
    `/system_ext` was linked).
  - The HAL registered `android.hardware.gnss@2.1::IGnss/default` and
    `vendor.samsung.hardware.gnss@2.1::ISehGnss/default`, and connected to
    gpsd over its socket ("LAL TCP Server - connection over UDS").
  - The client logged `got android.hardware.gnss@1.0::IGnss/default`,
    `capabilities callback`, `setCallback: true`, `setPositionMode: true`,
    `start: true`. The HAL logged `GNSSStart_Handler: Success`.
- No NMEA came, because there is no core under qemu.
- Not tested: the runner itself, because it needs real root, the phone's
  binderfs and `/dev/gnss_ipc`.

**Phone test C2a: the core starts a session.** No sky is needed for this
step. As root, with the bundle copied over:

```sh
systemctl disable --now r0s-gnss-gpsd 2>/dev/null; rm -rf /etc/systemd/system/r0s-gnss-gpsd.service*
tar -xzf r0s-gnss-bundle.tar.gz && cd r0s-gnss && ./install-r0s-gnss      # ends "preconditions met"
G=/sys/bus/platform/devices/14c70000.gnss
echo off > $G/kepler_power 2>/dev/null; rmmod exynos2200-gnss
echo 'options exynos2200-gnss trace_ipc=1' > /etc/modprobe.d/r0s-gnss-trace.conf
systemctl start r0s-gnss; sleep 90
cat $G/kepler_status
journalctl -u r0s-gnss -b --no-pager > /root/gnss-c2a.log
dmesg | grep -i gnss > /root/gnss-c2a-dmesg.txt
systemctl stop r0s-gnss; cat $G/kepler_status
```

**Pass lines:**

- `[client] got android.hardware.gnss@1.0::IGnss/default`
- `[client] setCallback: true`, `setPositionMode: true`,
  `start: true; serving callbacks`
- `[hal] ... GNSSStart_Handler: Success`
- `kepler_status`: `mbox irqs ... ipc` above 0 and `rx_frames` above 0,
  with TX head moving past 428. This means the core answers the session.
- `[client] so far: N NMEA sentences` with N above 0. Indoors, GSV
  sentences list no satellites and GGA has quality 0.

**Stop conditions:**

- An oops or ACTIVE/WATCHDOG in dmesg.
- `[client] the HAL died`.
- A UFS error line.

**Rollback:** `systemctl stop r0s-gnss`, `echo off >
$G/kepler_power`, and `rm /etc/modprobe.d/r0s-gnss-trace.conf`.

**Phone test C2b: through GeoClue.** Location on demand; the stack starts
when the socket is connected.

```sh
rm -f /etc/modprobe.d/r0s-gnss-trace.conf; rmmod exynos2200-gnss 2>/dev/null
systemctl enable --now r0s-gnss-nmea.socket
systemctl --global enable omamobile-geoclue-agent.service   # then for the logged-in user:
systemctl --user -M <user>@ start omamobile-geoclue-agent.service
r0s-gnss-wait-fix --source /run/omamobile-gnss/nmea.sock --timeout 120   # indoors: sentences > 0, exit 1 (no fix) is fine
```

**Fix test, with sky view:**

```sh
r0s-gnss-wait-fix --source /run/omamobile-gnss/nmea.sock --timeout 900 --log /root/gnss-fix-masked.nmea
```

- First `$GPGSV` with satellites and C/N0 rising above about 30 dB-Hz.
- Then `$GPGGA` with quality 1. Exit 0 means a fix. Positions are masked in
  the log.
- Then `/usr/lib/geoclue-2.0/demos/where-am-i` as the user, and GNOME Maps.
- **Don't commit the journal**: the client never prints positions, but
  NMEA in the FIFO carries them.

**Known risks:**

- The HAL also connects to `android.frameworks.sensorservice` through
  HIDL. If it blocks on that, start does not return; the client log would
  then stop after setCallback.
- The engine may need the RIL. It loads `libwrappergps`, which is absent,
  so CPA init fails; that was harmless under qemu.
- As on the Pixel 9a, the core might fault once the engine starts
  (ACTIVE/WATCHDOG or `KEP FAULT`).

### C2a on the phone (2026-12-05, `gaaa85b8d55f3`): the core faults because the modem is down

**The run** (logs private, in `~/android/reference/r0s-gnss/`):

- gpsd went `CODELOAD -> OPERATIONAL`, and the HAL and client set up as
  under qemu.
- The client's `start` reached gpsd. It sent `SIRF_MSG_SSB_POLL_SW_VERSION`,
  `SET_NAV_OPTIONS` and `SIRF_MSG_POS_REQ` (tbf 1000), and the core
  answered: 86 RX frames, `ipc` 86.
- About 200 ms after the position request, the core stopped
  (`SIGHUP from Kepler driver`, our FAULT state) and gpsd read its fault
  dump: **`KEP SW FAULT: "rfic request fail: 0x2"`**. gpsd then reloaded
  the patch, and this repeated about 2.6 times a second (156 resets in
  60 s).

**Why** [V, strings in the K401 image (`kepler-K401.bin`); I, the
reading]:

- The message sits in the firmware's CP block: `CP RFIC Ctrl(%u) Req %x`,
  `CP RFIC resp timeout`, `rfic request fail: 0x%x`,
  `CP RFIC resp: %x RFIC: %x MARCONI: %x %x`,
  `CP marconi link status req`, `CP RF Status ... CP_RF_GLOBAL_CONF ...
  CP_RF_GNSS_STATUS`. `gps.cfg` also has `RfPathLossDb_Cp`.
- So the S5520 is the **modem's RF transceiver**, shared with GNSS.
  "Marconi" is the CP-to-RFIC link. Kepler asks the **CP** for RFIC
  control over the CP-GNSS mailbox, which the CMGP BAAW window gives it.
  With no modem firmware running on our kernel, that request fails, and
  the firmware asserts.
- The fault PC 0x638 and LR 0x669 are in Kepler's ROM. They are the
  assert and fault path, not a peripheral access. This is the same family
  as the Pixel 9a's `PC 0000062C`, whose modem was up but where the
  request evidently failed too.
- The APM path is only for switching the RFIC on and off and for DCXO
  data (`APMMB: RFIC ON completed`, `APMMB: DCXO TIMEOUT`). The APM
  (ACPM) firmware runs on our kernel.
- Neither the vendor `gnssif` nor `cpif` nor ACPM relays anything for it:
  `rfic` appears nowhere in the vendor kernel. The CP and Kepler talk
  directly.

**Consequence:**

- On-device GNSS on the S22 needs the **modem (CP) booted and running**.
  The kernel GNSS driver, the HAL and the client are in place and work up
  to the point where the core asks the CP for the RF chip.
- No change to the GNSS driver or DT can fix this. There is no regulator,
  GPIO or clock on the AP side for the S5520 in the stock GNSS nodes, and
  the RF chip belongs to the CP.
- GNSS therefore waits for modem bring-up (STOCK-REFERENCE item 10: the
  s5000ap boot and shmem link, 2-4 weeks for the kernel part). Until then:
  the USB dongle (§5) or network location.

**Unit fix:** `r0s-gnss.service` has `StopWhenUnneeded=yes`, so a plain
`systemctl start r0s-gnss` is stopped in the same second. That is what
C2a hit; the runner did not daemonise. The unit now has:

- `ExecStartPre=-modprobe exynos2200-gnss`;
- an `ExecStopPost` that tolerates a missing module;
- `r0s-gnss-force.service`, which keeps the stack running for tests.

The profile also takes `R0S_GNSS_CFG`, for example
`/vendor/etc/gnss/gps.debug.cfg`, which logs and dumps to
`/data/vendor/gps`.

**Confirmation run** (optional, about 1 minute). It checks the CP-RFIC
reading from the core's own log in the fault dump:

```sh
cd r0s-gnss && ./install-r0s-gnss
rm -f /etc/modprobe.d/r0s-gnss-trace.conf; rmmod exynos2200-gnss 2>/dev/null; modprobe exynos2200-gnss
R0S_GNSS_CFG=/vendor/etc/gnss/gps.debug.cfg timeout -s INT 45 /usr/lib/omamobile-vendor/omamobile-vendor-chroot gnss-r0s start > /root/gnss-c2c.log 2>&1
echo off > /sys/bus/platform/devices/14c70000.gnss/kepler_power
find /var/lib/omamobile-vendor/gnss-r0s/data/vendor/gps -type f -mmin -3 | head -20
grep -a -h -o -E "CP RFIC[^\r\n]{0,80}|rfic request fail[^\r\n]{0,20}|MARCONI[^\r\n]{0,40}|CP state timeout|APMMB:[^\r\n]{0,40}" -r /var/lib/omamobile-vendor/gnss-r0s/data/vendor/gps /root/gnss-c2c.log | sort | uniq -c | head -30
```

**Pass** (confirms the reading): `CP RFIC Ctrl(...) Req` followed by
`CP RFIC resp timeout` or `rfic request fail: 0x2`, with no `CP RFIC resp:`
line. A `CP RFIC resp:` line with an error code would point elsewhere.

**Unit check** (stack only, no GeoClue):

```sh
systemctl start r0s-gnss-force; sleep 20; systemctl status r0s-gnss --no-pager | head -5; systemctl stop r0s-gnss-force
```

Pass: `r0s-gnss` is active (running) after 20 s, and after the stop
`kepler_status` reads `state hold_reset`.

**Older plan, kept for reference:**

1. A `gnss-r0s` profile for `packages/omamobile-gnss`, the vendor-chroot
   runner. The pieces are gpsd, the HIDL HAL and hwservicemanager.
2. A HIDL `IGnss@2.1` client that starts positioning and writes NMEA to
   the FIFO that `omamobile-gnss-nmea` already serves to GeoClue.

## 5. Fallback D: USB GNSS dongle, ready now

1. **Hardware.** Use a USB-C OTG adapter and a CDC-ACM GNSS dongle, for
   example a u-blox 7 or 8 "VK-172". It shows up as `/dev/ttyACM0` with
   `cdc_acm`, which is already `=m`. For PL2303 or CH341 dongles, add
   `CONFIG_USB_SERIAL_PL2303=m` / `CONFIG_USB_SERIAL_CH341=m` to
   `device/r0s/kernel.config`.
2. **Host mode.** Run `modprobe -r max77705-usbc; modprobe max77705-usbc
   role_switch=1 vbus=1`. Plug in the adapter and the dongle. `lsusb`
   should show the receiver, and `dmesg` should show `cdc_acm ...
   ttyACM0`. USB gadget networking is gone while the dongle is plugged in,
   so use Wi-Fi for ssh.
3. **Packages** (Arch Linux ARM): `pacman -S gpsd geoclue`. GeoClue is
   already pulled in by `omamobile-apps`.
4. **gpsd.** Set `/etc/default/gpsd` (Arch: `/etc/gpsd`):

   ```
   DEVICES="/dev/ttyACM0"
   GPSD_OPTIONS="-n"
   USBAUTO="true"
   ```

   Then run `systemctl enable --now gpsd.socket gpsd.service`.

   Check it with `gpsmon` or `cgps -s` (package `gpsd` ships both), and
   `gpspipe -r -n 10` for raw NMEA.
5. **GeoClue.** GeoClue has no gpsd source. Feed it NMEA over a Unix
   socket, the same mechanism `omamobile-gnss` uses. Make a socket-activated
   `gpspipe`:

   `/etc/systemd/system/usb-gnss-nmea.socket`:

   ```ini
   [Socket]
   ListenStream=/run/usb-gnss/nmea.sock
   SocketMode=0666
   Accept=yes
   [Install]
   WantedBy=sockets.target
   ```

   `/etc/systemd/system/usb-gnss-nmea@.service`:

   ```ini
   [Unit]
   Requires=gpsd.socket
   After=gpsd.socket
   [Service]
   ExecStart=/usr/bin/gpspipe -r
   StandardInput=socket
   StandardOutput=socket
   DynamicUser=yes
   ```

   `/etc/geoclue/conf.d/90-usb-gnss.conf`:

   ```ini
   [network-nmea]
   enable=true
   nmea-socket=/run/usb-gnss/nmea.sock
   ```

   Then:

   ```sh
   systemctl daemon-reload
   systemctl enable --now usb-gnss-nmea.socket
   systemctl restart geoclue
   ```

   `gpspipe -r` asks gpsd for NMEA, so u-blox binary output works too:
   gpsd generates the sentences.

   If `omamobile-gnss` is installed, its `90-omamobile-gnss.conf` sets
   another `nmea-socket`. Whichever file sorts last wins, so keep only one
   of them.
6. **Apps.** GeoClue serves apps only while an agent runs. Run
   `systemctl --user enable --now omamobile-geoclue-agent.service`, or
   `/usr/lib/geoclue-2.0/demos/agent &`. Test with
   `/usr/lib/geoclue-2.0/demos/where-am-i -a 8` outdoors, then GNOME Maps.

## 6. Files

- **This file.** Untracked.
- **Kernel:** `W/drivers/soc/samsung/exynos2200-gnss.c` and
  `W/arch/arm64/boot/dts/exynos/exynos2200-r0s.dts`.
- **Under `OUT`:**
  - `gpsd-root/` and `gpsd-root.tar.gz`: the bionic root, stock binaries.
    Don't commit it or publish it.
  - `propshim/propshim.c` and `libpropshim.so`.
  - `kepler-K040.bin`: extracted from the stock gpsd. Don't commit it.
- **Not used:** uniLoader. No phone access.
