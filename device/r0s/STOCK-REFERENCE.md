# r0s: what stock Android shows, and the next step for each missing part (2026-12-05)

Desk research on the stock captures from 2026-12-05 (SM-S901B, firmware
S901BXXSIFYI3). Nothing was run on the phone. This file adds to
`HARDWARE-REMAINING.md` and does not repeat it. It covers what the stock
kernel and HALs actually did at runtime: boot sequences, IRQ counts, wake
reasons and the HALs' choice of chip.

Personal identifiers are left out on purpose: IMEI, IMSI, ICCID, phone
numbers, serials, MAC/BD addresses, positions and operator. None of the
conclusions depend on them.

Tags as in `NOTES.md`: [V] seen in a capture or in source. [I] inferred.

Abbreviations:

- `C` = `~/android/reference/r0s-stock-capture`. `C/br2` was taken during the
  activities and `C/br3` after the unplugged screen-off run.
- `K` = the stock kernel log. It joins `C/br2` and `C/br3` dmesg and
  last_kmsg, all runtime only (300-650 s, 710-752 s and 1333-1353 s).
  There is no boot-time dmesg in any capture.
- `M` = the memlogger sections in `C/br*/dumpstate_board.txt`. They **do**
  hold boot-time logs, from about 1.4 s, for two subsystems: `CHB, log-mem`
  (the sensor hub) and `CPIF, log-mem` (the modem). They are the best boot
  reference available.
- `B0`, `O7` = `~/android/factory/r0s/ap/dts/{base0,dtbo7}.dts`.
- `V` = the vendor kernel source in the session scratchpad,
  `…/scratchpad/vendor-src`. It is temporary, as in HARDWARE-REMAINING.md.
- `T` = `~/omamobile-kernel/wt/audio-integration`.

## Ranked by value per effort

| # | Item | Smallest next step | Effort | Main blocker |
|---|---|---|---|---|
| 1 | **CPU idle / suspend: PSCI conduit** | One boot with `psci { method = "hvc"; }` and the C2 idle states, then read `cpuidle/*/rejected` | hours | none known; the result is a yes or no |
| 2 | **USB host + USB-C DAC** | `max77705-usbc role_switch=1 vbus=1`, OTG adapter, `lsusb` | 1-3 days | untested OTG boost / role switch-back |
| 3 | **Proximity/light (STK33915)** | Read reg 0x3E at 0x48 on `i2c_chub_light`, then try the mainline `stk3310` driver | hours-2 days | register map unconfirmed; no interrupt to the AP |
| 4 | **NFC (NXP SN220)** | `nxp,nxp-nci-i2c` node at 0x28 on `hsi2c_28` + `neard`, `nfctool -l` | 1-2 days | SN220 is NCI 2.0; how well mainline's NCI core works with it is untested |
| 5 | **s2idle with wake sources** | s2idle (already the default on the suspend branch) + wake from max77705 IRQ and power key | 2-4 days | ath11k/PCIe suspend (stock fails too); C2 first |
| 6 | **Deep suspend (SLEEP)** | Port `cal_pm_enter(SYS_SLEEP)` (the pmucal system sequence) + PMU wakeup masks | 2-4 weeks | 2.6k-line pmucal table, ACPM handshake, no debug on failure |
| 7 | **Fast charging (PD/PPS + PCA9481)** | First the mainline max77705 charger with stock settings (1.5-3 A at 5 V) | 2-3 days for 5 V; 2-3 weeks for PPS | PD runs in max77705 firmware (opcode protocol); no PCA9481 driver |
| 8 | **Wireless charging (S2MIW04)** | Read its chip ID at 0x3b on `hsi2c_32` | 1 week for basic RX status | no mainline driver; Samsung-only part |
| 9 | **GNSS (Kepler)** | Port the shmem `gnssif` (mailbox, PMU, BAAW) and boot Kepler with stock `gpsd` | 3-5 weeks | closed `gpsd` with embedded firmware |
| 10 | **Modem (Shannon 5133AP)** | Port the `s5000ap` + shmem link to the Pixel cpif in T, reach `PHONE_START` | 2-4 weeks for the kernel; months for usable data | no open RIL protocol for this Shannon |
| - | **Fingerprint (QBT2608 ultrasonic)** | none | not feasible | the SPI port is locked to TEEGRIS at boot |

---

## 1. GNSS

**(a) Hardware and driver.** [V]

- Receiver: Samsung S.LSI Kepler core inside the SoC. The HAL reports
  `GNSS Hardware Model Name: S.LSI,K040,SPOTNAV_4.6.2_7_E23`
  (`C/dumpsys-location.txt`). The daemon prints `GNSS SW 31 …
  GL=MCD_64-bit_DAEMON_SPOTNAV_4.6.2_7_E23`. The RF part is the S5520
  (HARDWARE-REMAINING.md §4).
- **It does not share the modem's CP.** It has its own PMU block
  (`GNSS_CONFIGURATION` 0x15860000+0x3940, CP's is +0x3900), its own mailbox
  and its own memory:

  | Resource | GNSS | CP (for comparison) |
  |---|---|---|
  | Mailbox | `samsung,exynos-gnss-mailbox` @0x14c70000, SPI 49 (GIC 81 `14c70000.gnss_mailbox`) | `samsung,exynos-cp-mailbox` @0x15940000, SPI 43-47 |
  | Reserved memory | `gnss_rmem` 0x8_a160_0000, 6 MiB | `cp_rmem` 0x8_8000_0000 (216 MiB) + `cp_rmem1` 0x8_9000_0000 (256 MiB) |
  | IRQs | ACTIVE SPI 34 (`kepler_active_handler`), WATCHDOG SPI 478, WAKEUP SPI 477, SW_INIT SPI 476 (edge) | `cp_wdt`/RESET_REQ SPI 629, `cp_mbox_irq_0..4` |

  Sources: O7 `gnss_mailbox`/`gnssif` (lines 5666-5720), `C/proc-_proc_interrupts.txt`.
- Kernel modules: `gnssif.ko` + `gnss_mbox.ko`. The character device is
  `/dev/gnss_ipc`, opened by `gpsd` (`K`: `gif: misc_release: gnss_ipc …
  by gpsd`).
- Shared-memory layout from O7 `gnssif`:
  - Kepler code at offset 0, at most 0x380000.
  - IPC at 0x380000, 0x80000 long: RX 0x40000, TX 0x3ff80, registers at
    0x7ff80.
  - `fault_info` at 0x200000, 0x180000 long.
  - Kepler sees the region at 0x60000000 and 0xa0000000.
- Mailbox interrupt numbers:
  - AP to GNSS: bcmd 0, req_fault_info 1, ipc_msg 2, ack_wake_set 3,
    ack_wake_clr 4.
  - GNSS to AP: bcmd 0, rsp_fault_info 1, ipc_msg 2, req_wake_clr 4,
    simple_lock 15.

**The sensor hub talks to Kepler.** [V] `M` (CHB):

- The hub firmware starts a `gnssIpcTask` at hub boot.
- While Maps runs, the hub logs `sendLocationReq`, `GNSS POS REQ ACK!!` and
  `rxmsg_geonav … Position was not fixed yet`, about once per second.
- It wraps each exchange in `[PWR]GNSS Lock (1)/Unrlock (0)`.
- `pmu-gnss.c` programs a GNSS BAAW window onto "MAILBOX CP APM AP CHUB" and
  one that makes the CHUB SRAM non-cacheable.

[I] So the hub is a *client* of Kepler (geofencing and batching), not
something Kepler needs. The AP kernel's hub driver says
`contexthub_notifier_call (3:GNSS) skip by no notifier`. Our kernel holds
the hub's CPU in reset for sensors path A, so this needs checking once, but
it is not expected to block Kepler.

**(b) Firmware.** [V]

- There is no file. The Kepler image sits inside `/vendor/bin/hw/gpsd`.
- Logcat order at boot (`C/logcat-activities.txt`, pid of gpsd):
  1. `cfgfile_read`
  2. `lal_codeload_get_chipcfg_from_embedded`
  3. `GNSS Initialization Successful`
  4. `create_embedded_patch`
  5. `get_kepler_patch`
  6. `CM_DxcoReadWriteBackupData`
- `gpsd` also opens two RIL client sockets (`wrapperOpenClient_RILD`,
  `UNSOL_GPS_NOTI 11009`) for cell-ID and control-plane assistance. That is
  optional: the log shows `SendOemRequestGpsControlPlane enable(0)`.

**(c) Power-on sequence.** [V] From `V/drivers/soc/samsung/gnssif/pmu-gnss.c`
and `V/…/s5e9925/pmucal/pmucal_gnss_s5e9925.h`:

1. TZPC: `exynos_smc(SMC_CMD_CONN_IF, (EXYNOS_GNSS << 31) | EXYNOS_SET_CONN_TZPC, 0, 0)`.
2. `cal_gnss_init`, in PMU 0x15860000:
   1. `GNSS_CTRL_S` (+0x3954) bit 3 = 1 (a secure register).
   2. `GNSS_CONFIGURATION` (+0x3940) bit 0 = 1.
   3. Wait for `GNSS_STATUS` (+0x3944) bit 0.
   4. Wait for `GNSS_IN` (+0x3964) bit 4.
   5. `GNSS_CTRL_NS` (+0x3950) bit 8 = 0, then bit 7 = 1.
3. BAAW, plain MMIO at 0x147E0000 (64 KiB):
   - DBUS at +0x20: shmem windows for 0x60000000 and 0xa0000000, each
     closed with 0x80000003.
   - CMGP at +0x00: GNSS 0xB4C50-0xB4C90 → AP 0x14C50, and CHUB SRAM
     0xB1A0F-0xB1A10 → 0x297F.
4. `gpsd` writes the code through `/dev/gnss_ipc`.
5. Reset release: `GNSS_CONFIGURATION` = 1 and wait. Before reset changes,
   the driver polls APM pending at 0x10E71A04.
6. The core raises `kepler_sw_init`: 2 counts in the stock IRQ table.

**(d) Upstream and our tree.**

- `T/drivers/soc/google/gnssif_spi` (Pixel 9a Kepler over SPI) has
  `gnss_io_device.c`, `gnss_keplerctl_device.c` and `gnss_main.c`. They are
  close relatives of the vendor files and give the same `/dev/gnss_ipc` ABI.
- Missing: the shmem link, the mailbox and the PMU/BAAW layer.
  - Vendor `gnss_link_device_shmem.c`: 1050 lines.
  - `gnss_mbox.c`: 396 lines.
  - `pmu-gnss.c`: 328 lines.
- Mainline's `drivers/gnss` subsystem does not apply, because NMEA is
  produced in userspace by `gpsd`.

**(e) Next step.** Add a `gnssif` shmem variant next to `gnssif_spi`.

- **Cheapest proof:** after power-on and `gpsd`'s code load, the
  `14c70000.gnss_mailbox` and `kepler_sw_init` interrupt counts go up.
- **Effort:**
  - 1-2 weeks for the kernel.
  - 1-2 weeks to get `gpsd` running in a bionic chroot (HARDWARE-REMAINING.md
    §4).
  - Total 3-5 weeks.
- **Blocker:** the closed `gpsd`.
- **Fallback:** a USB GNSS dongle once USB host works.

## 2. Modem / cellular data

**(a) Hardware and driver.** [V]

- Modem: Shannon **5133AP**, integrated in the SoC (`ril.modem.board =
  SHANNON5133AP`, `mif,name = "s5133ap"`). It is not the PCIe S5300 of the
  Pixels.
- Kernel driver: `cpif.ko` with `shm_ipc`, `mcu_ipc`, `cpif_page`,
  `exynos_cpif_iommu`, `direct_dm` and `hook`. Stock prints `Exynos CP
  interface driver CPIF-20240119R1`.
- Link: `mif,link_name = "shmem"`, `link_attrs 0x7c9`. Its parts:
  - SBD IPC: 10 ring channels in 8 MiB.
  - pktproc: DL v2, 10000 descriptors, CP base 0xa_9080_0000.
  - pktproc UL: 2 queues.
- AP2CP config register at 0x19020000. The CP mailbox is at 0x15940000.
- Device nodes: `umts_boot0`, `umts_ipc0/1`, `umts_rfs0`, `umts_csd`,
  `umts_router`, `umts_dm0`, `umts_cass` and `umts_ramdump0`
  (`C/dev-list.txt`). Data goes through `rmnet*`.
- Userspace:
  - `cbd` (boot daemon, CBD-V3, "SS310 modem").
  - `rild` (Samsung RIL v5.0, a closed protocol over `umts_ipc0/1`).
  - `smdexe`, `diagexe`, `cass`.

**(b) Firmware and partitions.** [V] `cbd` log in `C/br2/dumpstate-*.txt`:

- `/dev/block/by-name/radio`, also reachable as `/dev/mbin0`, holds a TOC
  image:

  | Entry | Offset in partition | Size | Loaded at CP address |
  |---|---|---|---|
  | TOC | 0 | 0x410 | 0x40008000 |
  | BOOT | 0x420 | 0x3f2c | 0x40000000 |
  | MAIN | 0x4360 | 0x3f3ab6c (about 63 MiB) | 0x40010000 |
  | VSS | 0x3f3eee0 | 0x5f03f4 | 0x4d000000 |
  | INFO | 0x452f2e0 | 0x2dc | 0x40009000 |

- NV is read from `/mnt/vendor/efs/nv_data.bin` (partition `efs`), 1 MiB,
  loaded at 0x4b000000.
- `cpefs` is also mounted (`/mnt/vendor/cpefs`).
- **`efs` carries the phone's identity. Only ever read it, and never copy
  it into the repo.**

**(c) CP boot sequence.** [V] From `M` (CPIF) and the `cbd` log, both from
the same boot. The kernel steps are ioctls on `umts_boot0`.

1. 1.40 s: `cpif_probe`. The shmem maps and SBD rings are set up, the
   `cp_wdt` IRQ is registered and disabled, and pktproc is created.
2. `IOCTL_POWER_RESET`, then `IOCTL_POWER_ON` (`power_on_cp: First init`).
   This runs `cal_cp_init`:
   - `CP_CTRL_S` +0x3914 bit 3 (secure).
   - `CP_CONFIGURATION` +0x3900 bit 0.
   - Wait for `CP_STATUS` +0x3904 and `CP_IN` +0x3924 bit 4.
3. `IOCTL_REQ_SECURITY` mode 2 (non-secure, `cp_base 0x880000000`) returns
   11, as expected.
4. `cbd` copies TOC, BOOT, MAIN, VSS and NV into `cp_rmem`.
5. Signature checks, each through `exynos_smc(0x82000700, mode, p2, p3)`
   with the SSS clock SMC 0x82001011 on and off around it. All return 0:
   - mode 7: TOC, 0x880008000, 0x410.
   - mode 0xc: VSS, 0x88d000000, size 0x5f03f4.
   - mode 0: BOOT 0x3f2c + MAIN 0x3f3ab6c.
6. `IOCTL_START_CP_BOOTLOADER`. The magic `0x424F4F54` ("BOOT") is set and
   `AP2CP_CFG` goes 0 → 1. The modem goes OFFLINE → BOOTING.
7. `cbd` handshake: `std_udl_req_resp 0x900D`, then `0x9F00`.
8. `IOCTL_COMPLETE_NORMAL_BOOTUP`. Then, from the CP:
   - `INIT_START`.
   - `PIF_INIT_DONE`.
   - `PHONE_START`, with capability 0x5/0x5.
   - The `cp_wdt` IRQ is enabled and the modem goes **ONLINE**.

   The whole sequence takes about 0.7 s after power-on.
9. Clock tables (MIF/CP_CPU/CP/CP_EM/CP_MCW) are written to shmem, and
   `INIT_END` is sent to the CP.

**(d) Upstream and our tree.**

- Mainline has nothing for Shannon modems.
- `T/drivers/soc/google/cpif` is Google's CPIF, 51 files, PCIe/S5300 only
  (`depends on PCIE_GS201_CP`). The shared code (`link_device.c`,
  `modem_variation.h`) still has the `CONFIG_LINK_DEVICE_SHMEM` /
  `CONFIG_MCU_IPC` / `CONFIG_SEC_MODEM_S5000AP` branches. Missing:
  - `modem_ctrl_s5000ap.c`: 1171 lines in V.
  - `mcu_ipc.c`: 648.
  - `link_device_memory_sbd.c`: 678.
  - `shmem_security_request`.
  - The PMUCAL CP sequences (`V/…/pmucal_cp_s5e9925.h`, 71 lines).

**Can upstream or postmarketOS-style approaches work at all?** [I]

- Kernel side: yes. Booting the CP is a bounded port, and the signature
  checks are done by EL3 with the stock image, the same way it already
  works for G3D and ABOX.
- Userspace is the wall. There is no open implementation of the Samsung
  IPC/RIL protocol used by `rild` v5 for this Shannon generation.
  `libsamsung-ipc` covers older XMM/early-Shannon phones only. ModemManager
  and oFono have no Samsung shmem plugin, and the Pixel 6/7 community ports
  have the same gap.
- The only known-working path is the Halium/Droidian one: run stock `cbd`
  and `rild` in an Android container with libhybris, and use oFono's
  binder/RIL plugin. That means a bionic system image and HIDL/AIDL radio
  services. It is a large, separate project.

**(e) Next step.** Port `s5000ap` control + shmem link + `mcu_ipc` into the
Pixel cpif. Run stock `cbd` from a minimal bionic chroot.

- **Cheapest proof:** `change_modem_state … (BOOTING -> ONLINE)` plus
  `PHONE_START`. That is a booted CP, with no SIM or data yet.
- **Effort:** 2-4 weeks for the kernel; months for data.
- **Blocker:** the RIL protocol.
- **Recommendation:** park it until everything above it in the table is
  done.

## 3. USB-C, host mode, headphones

**(a) Hardware.** [V]

- MAX77705 on `hsi2c@14F00000` (hsi2c_24, i2c-6), address 0x66. The typec
  port is `…/14f00000.hsi2c/i2c-6/6-0066/max77705-usbc/typec/port0`.
- Interrupt: `gpa0-0` level, `max77705-irq` (GIC 546). It fans out to 40
  sub-IRQs: `cc-*`, `pd-*`, `muic-*`, `usbc-vdm*`, `aicl`, `chgin`…
- CC firmware: `hw 0x1a, sw 0x40 0x6e, bin 0x15 0x40 0x6e`. It is built in;
  no Linux firmware file is needed (`/proc/usblog`).
- PD runs *inside* the MAX77705 firmware. The AP sends opcodes
  (`max77705_usbc_opcode_write: W->W opcode[0x06]`, `Apcmdres ISR`). **The
  chip is not a TCPCI, so mainline TCPM does not apply.**
- Stock dwc3: IRQ SPI 485 (GIC 517 `dwc3`), plus
  `phydrd-wakeup`/`usb2-phydrd-conn`/`usb3-phydrd-wakeup`. Host mode uses
  `xhci_exynos.ko`. The eUSB2 repeater module is `repeater_tusb2e11_module`.
- Observed state: dual-role port, UFP/sink, `Vbus Current is 3.0A` (Rp 3 A).
  The PD source offered one fixed PDO ("available pdo : 1"), so no PPS.
- Headphones: no host-mode or audio-accessory event in any capture.
  HARDWARE-REMAINING.md §1 stands: USB Audio Class devices only, because
  there is no analog switch.

**(b) Firmware:** none.

**(c) Sequence seen** [V] (`/proc/usblog`):

1. MUIC attach.
2. CCIC `ATTACH_UFP`.
3. `ID_POWER_STATUS`.
4. Gadget `VBUS_SESSION_EN` → `CONNDONE HS` → `SET_CON`.
5. `ccic alternate mode is READY & START` (DP alt mode is armed).

**(d) Our tree.**

- `T/drivers/usb/typec/max77705-usbc.c` is ours: CC status, role switch and
  OTG VBUS, polled.
- The DT node `usb-typec@25` is in `exynos2200-r0s.dts`.
- dwc3 is `dr_mode = "otg"` with `usb-role-switch`.
- Present: mainline `max77705` MFD, the `max77705_charger`
  (OTG regulator), `max17042` (`maxim,max77705-battery`), the typec class,
  xhci and `snd-usb-audio`.
- Missing: PD policy (opcode PDO selection), DP alt mode and the TUSB2E11
  hook-up. The tree has a driver for the TUSB2E11, but it is not wired.

**(e) Next step.** Unchanged from HARDWARE-REMAINING.md §1.

- Load with `role_switch=1 vbus=1`, plug an OTG adapter and check `lsusb`.
  Then a USB-C DAC with `aplay -l`.
- **Effort:** 1-3 days.
- **Blocker:** the OTG boost path. It is the charger block at 0x69, which we
  keep disabled in DT, so `vbus` must not rely on it.

## 4. Fingerprint

**(a) Hardware.** [V] O7 `qbt2000` and `K`:

- Chip: **Qualcomm QBT2608** (3D Sonic ultrasonic, `qcom,chipid =
  "QBT2608"`). Stock modules: `qbt2000_spidev.ko` + `fingerprint.ko`.
- SPI on `gpp0-0..3`, the stock `spi_0` pins (`spi_fp_bus`).
- `qcom,ipc-gpio` gpa0-7 (`qbt_ipc`, GIC 576). `qcom,wuhb-gpio` gpa0-1
  (`qbt_finger_detect`, GIC 575).
- Supply: `VDD_BTP_1P8` = S2MPS25 LDO21 (1.8 V).
- Clocks: `gate_spi_clk`/`ipclk_spi`.

**Why it is not feasible.** [V]

- The bootloader locks the SPI port to the secure world at power-on:
  `set_tzpc_secureport_fps: TEEGRIS - successfully protected in
  Fingerprint`, in last_kmsg's bootloader section.
- The kernel driver only toggles the LDO, the SPI clock and the wake pins
  (`fps_qbt2000_ioctl: ENABLE_SPI_CLOCK`, `DISABLE_WUHB`). All sensor
  traffic is a TEEGRIS trustlet: `SW> securefp: Trustlet Fingerprint …
  GPIO_CONTROL(POWEROFF)`.
- The chip's IPC line also wakes the AP from suspend: 4 of the wake reasons
  in br3 are `qbt_ipc`.

**(b) Firmware:** the closed TA and the HAL in the vendor fingerprint apex.

**(d) Upstream:** nothing, and no open driver for Qualcomm ultrasonic
sensors exists anywhere.

**(e) Next step:** none. Running Samsung's `tzdev` and the closed TA from
Linux is theoretically possible but not worth it. Keep LDO21 off and leave
the pins quiet, so that `qbt_ipc` does not wake the phone.

## 5. NFC

**(a) Hardware.** [V]

- Chip: **NXP SN220**. The HAL prints `processChipType Product : SN220` and
  `Fw_Lib_Path=/vendor/firmware/nfc/libsn220u_fw.so`; the framework config
  still says `NXP_SN100U`. The chip firmware is NXP 1.1.32 and the link is
  NCI 2.0 (`NCI_Version: 32`).
- Kernel driver: Samsung's `nfc_sec.ko`, with DT compatible `pn547`.
- O7 fragment@35-39:
  - Bus `hsi2c_28` = hsi2c@14F40000 (USI CMGP2, pins gpm4-0/1, 400 kHz),
    address **0x28**. It shares the bus with our working TSL2510 at 0x29.
  - IRQ gpa2-3 (`pn547`, GIC 499, level; 67 counts).
  - VEN = S2MPS26 GPIO 10 (`gpio_s10`, `nfc_en`).
  - CLK_REQ gpa4-0, function 2: a hardware clock request.
  - PVDD = LDO23 of pmic-1 (1.8 V, `late_pvdd_en`). We already define it as
    `ldo23m_reg` for the TSL2510.
- eSE "p61" on `spi_1` (gpp1-0..3). Payments only; not needed.

**(b) Firmware.** The chip runs from its own flash (1.1.32). The download
library `libsn220u_fw.so` is only for updates, so nothing needs loading.

**(c) Sequence:** VEN high, PVDD on, NCI CORE_RESET/INIT (v2), then the
vendor proprietary configs from `libnfc-nxp.conf`. The RF settings are
optional for basic reading. [I]

**(d) Upstream and our tree.**

- `T/drivers/nfc/nxp-nci` (`nxp,nxp-nci-i2c`, also `nxp,pn547/pn553/pn557`).
- The tree also has `gpio-s2mps26-acpm.c` (the VEN pin) and the LDO23
  regulator.
- Missing: `CONFIG_NFC`, `CONFIG_NFC_NCI` and `CONFIG_NFC_NXP_NCI_I2C` are
  not in `kernel.config`.
- `nxp-nci` takes `enable-gpios`/`firmware-gpios` but no regulator. LDO23
  must be on already, which it is while the TSL2510 is in use; otherwise
  mark it always-on.

**(e) Next step.** Add the node and probe.

```dts
nfc@28 {
	compatible = "nxp,pn547", "nxp,nxp-nci-i2c";
	reg = <0x28>;
	interrupts-extended = <&gpa2 3 IRQ_TYPE_LEVEL_HIGH>;
	enable-gpios = <&s2mps26_gpio 10 GPIO_ACTIVE_HIGH>;
	/* pinctrl: gpa2-3 EINT, gpa4-0 function 2 (CLK_REQ) */
};
```

Then run `neard` and `nfctool -d nfc0 -1 -p` with a tag.

- **Effort:** 1-2 days.
- **Blocker** [I]: the Linux NCI core with an SN2xx in NCI 2.0. Init may
  need a quirk. If `nxp-nci` refuses, a raw `/dev` NCI path with libnfc-nci
  is the fallback.

## 6. Idle and suspend

**(a) Stock behaviour.** [V]

- cpuidle: driver `psci_idle`, governor `teo`.
- States: WFI + C2. Klein 230/2000 µs, Matterhorn 340/2500 µs, Montblanc
  455/3500 µs. All C2 states use `arm,psci-suspend-param = <0x10000>`.
  C2 really is entered: cpu0 had 41k entries / 301 s resident
  (`C/power/static.txt`).
- System idle "SICD" (MIF clock-down) runs below that.
- **The PSCI conduit is HVC on stock.** The bootloader prints `Change PSCI
  method to HVC` (last_kmsg bootloader section) and patches the DT. The
  stock `base0.dts` itself says `method = "smc"`. [V]
- Suspend path:
  1. `nanohub: send ap sleep`.
  2. CPUs 1-7 are taken offline over PSCI.
  3. `exynos_pm_syscore_suspend: suspend_mode_idx = 8` (SYS_SLEEP).
  4. `cal_pm_enter` runs the pmucal SLEEP sequence
     (`V/…/flexpmu_cal_system_s5e9925.h`, 2644 lines).
  5. ACPM counts MIF down / APSOC down.
  6. On wake, the log prints `WAKEUP_STAT: 0x00002000` (bit 13 =
     **EINT**), `EINT_PEND 0x01`, then `Resume caused by IRQ 546,
     max77705-irq`.
- Wake configuration (B0 `exynos-pm`, PMU 0x15860000):
  - `wakeup_int_en_offset <0x3b44 0x3b64>`, values `<0xfff6f 0x180d>`.
  - `wakeup_stat_offset <0x3b50 0x3b54>`.
  - `eint_wakeup_mask_offset <0x60c 0x610>`.
  - `pcieon_suspend_mode_idx = 0xd` keeps Wi-Fi PCIe powered.
  - Wake-stat bit names include MAILBOX_CP2AP, MAILBOX_GNSS2AP,
    MAILBOX_CHUB2AP, EINT, RTC_ALARM, PCIE_GEN3 and UART_BT_RXD.
- Wake reasons over 8 min 20 s unplugged with the screen off (br3
  batterystats):

  | Count | Wake reason |
  |---|---|
  | 11 | Abort: Wi-Fi PCIe `0000:01:00.0 failed to suspend: error -11` |
  | 6 | contexthub + `s2mps25-irq` (PMIC) |
  | 4 | contexthub + `qbt_ipc` |
  | 4 | contexthub alone |
  | 3 | contexthub + `wlan_pci_wake_irq` (gpa0-2) |
  | 2 | `cnss-qca6490` abort |
  | 2 | `alarmtimer` abort |
  | 1 | contexthub + `max77705-irq` |

  The contexthub mailbox (GIC 391) is part of nearly every wake.

**Battery drain.** [V] Over 8 min 20 s on battery, 99 % of it with the
screen off:

- Awake (uptime) only 46.6 s (9.3 %). Suspended about 91 % of the time.
- Batterystats: "Discharge: 0 mAh" (below its resolution). The charge
  counter showed no measurable drop (`charge=` 1432 → 1435 mAh, which
  is noise).
- Spot readings at wake moments: −46 mA and −76 mA.
- Per-radio estimates: cellular 0.70 mAh (out of service), BT 0.13 mAh,
  Wi-Fi 0.05 mAh.

[I] Stock averages well under about 25 mA screen-off. A longer run is
needed for a real number.

**(b) Firmware:** none on the AP side. ACPM/flexpmu (already running)
executes the system power modes.

**(d) Ours.**

- WFI only: `cpu-idle-states` is deleted in `exynos2200-r0s.dts` because
  C2 is "rejected" (NOTES.md 2026-12-04).
- `exynos2200-cpupm.c` arms the EL3 handshake (`0xBABECAFE` at
  0xbffff054, the CPU_INFORM hints).
- `wt/suspend` defaults to s2idle. `exynos2200-r0s-radio-cpuidle.dts`
  tests C2.
- Mainline `exynos850-wakeup-eint` handles EINT wake, but nothing programs
  the PMU wake masks. That does not matter for s2idle, only for SLEEP.
- No `exynos-pm` syscore / pmucal system-mode code.
- **Our DT says `psci { method = "smc"; }`**, and our own DTB is the one the
  kernel uses, so the bootloader's HVC patch never reaches it.

**(e) Next steps, cheapest first.**

1. **[I] Try `method = "hvc"`** with the stock C2 states, with and without
   the cpupm module.
   - The EL2 hypervisor is present (the HVC verify calls work). Stock
     routes PSCI through it. An SMC that skips it could explain both the
     C2 rejections and the unreliable cpu2/cpu3 bring-up (`status =
     "fail"` in the board file).
   - Effort: hours, one boot each way.
   - Measure `cpuidle/state1/{usage,rejected}` and cpu2/3 online.
2. With C2 working: s2idle (`mem_sleep = s2idle`). Mark as wake sources:
   - max77705 IRQ: USB plug.
   - The power key: S2MPS25, currently polled through ACPM. A wake source
     needs the PMIC IRQ (GIC 427) or the polling to stop in suspend.
   - The RTC alarm.

   Keep ath11k unloaded at first, because stock itself fails PCIe suspend
   with −11. Effort: 2-4 days. Blocker: drivers without suspend
   callbacks (the polled max77705-usbc, ACPM keys) and the hub left in
   reset.
3. SLEEP (deep):
   - Port `cal_pm_enter(SYS_SLEEP)` (the enter/save/exit sequences) as a
     syscore driver, plus PMU `WAKEUP_INT_EN`/`EINT_WAKEUP_MASK`.
   - It is the only route to stock-like standby, with MIF and APSOC down.
   - Effort: 2-4 weeks. Blocker: no visibility when the PMU sequence hangs.
   - Check first whether PSCI `SYSTEM_SUSPEND` is advertised (`psci:
     PSCIv1.x … SYSTEM_SUSPEND` at boot). That does not replace the PMUCAL
     step.

## 7. Sensors

**(a) Stock.** [V] `C/dumpsys-sensorservice.txt`:

- 40 hardware sensors, all behind the CHUB (`nanohub.ko`, SSP).

| Sensor | Chip | Mainline | State in our tree |
|---|---|---|---|
| Accel + gyro | ST LSM6DSO | `st_lsm6dsx` | working, `exynos2200-r0s-sensors.dtsi`, `imu@6b` |
| Magnetometer | AKM AK09918C | `ak8975` | working, `magnetometer@c` |
| Barometer | ST LPS22HHTR | `st_pressure` | working, `pressure-sensor@5d` |
| Front light + proximity | Sitronix/Sensortek **STK33915** (light, light IR, CCT, proximity, proximity raw) | none by name | found at 0x48 on `i2c_chub_light`, no driver |
| Rear light/flicker | ams TSL2510 | ours | working |
| Grip | ISG6320 | none | skipped |
| Hall | gpio | gpio-keys | working |

- Everything else in the list is a virtual sensor computed in the hub:
  step counter, rotation vectors, pocket, tilt, pick-up, AutoRotation and
  so on.
- CHUB boot (`M` CHB):
  1. BAAW programmed.
  2. Clock 393.2 MHz.
  3. `contexthub_download_image sensorhub/shub_pamir_rainbow.bin`, loaded
     by imgloader.
  4. CIPC map.
  5. `chub is alive` at 5.5 s.
  6. In the hub: `[I3C] I3C Init Done`, `SSP_Who_am_I=85`.

**IMU orientation.** [V] Stock DT contexthub:

- `ssp-acc-position = <6>`, `ssp-mag-position = <5>`.
- Stock data with the phone flat and face up, Android frame: accel =
  (+0.19, +0.22, **+9.82**) m/s².
- Our S2 measurement: the bare chip reads z = −1 g face up. That confirms
  the z flip in the tree's matrix.
- The tree's matrices match Samsung's position table:
  - Accel, entry 6: `-1 0 0 / 0 1 0 / 0 0 -1`.
  - Mag, entry 5: `0 1 0 / 1 0 0 / 0 0 -1`.
- [I] The x/y signs cannot be checked from the capture, because no tilted
  samples were recorded. `sensors-s1.sh STAGE=orient`, with the phone held
  upright and then on its left edge, settles them. For screen rotation,
  iio-sensor-proxy needs only the accelerometer matrix.

**(e) Next step for STK33915.** [I]

- Its family uses the classic Sitronix map, which the vendor `stk3a8x`
  driver shares with mainline `stk3310`:
  - STATE 0x00, PSCTRL 0x01, ALSCTRL 0x02, INT 0x04, FLAG 0x10.
  - PS data 0x11/0x12, ALS data 0x13/0x14, PDT_ID 0x3E.
- Mainline `stk3310.c` accepts unknown chip IDs with a `dev_info`.
- Step:
  1. `i2cget` reg 0x3E at 0x48.
  2. Add `light-sensor@48 { compatible = "sensortek,stk3310"; }` without an
     interrupt. The interrupt pins (CHUB pins 20/21/23) go to the hub CPU.
  3. Check that `in_illuminance_raw` and `in_proximity_raw` move.
- **Effort:** hours, plus 2-5 days if scaling or proximity LED current
  needs a variant.
- **Blocker:** no datasheet. The stock lux calibration (COPR,
  `ssp-light-position`) stays in the hub.

## 8. Charging

**(a) Stock.** [V]

| Part | Bus/address | IRQ/GPIO | Stock driver | Role |
|---|---|---|---|---|
| MAX77705 charger | hsi2c_24, 0x69 (MFD 0x66) | `max77705-irq` gpa0-0, sub-IRQs `aicl`, `chgin`, `bypass`, `batp`, `sysovlo` | `max77705_charger.ko` + `sec_battery.ko` | switching charger, OTG boost |
| MAX77705 fuel gauge | hsi2c_24, 0x36 | `fuelgauge-irq` | `max77705_fuelgauge.ko` | gauge, 2 mΩ sense |
| NXP **PCA9481** | hsi2c_24, 0x57 | none in DT | `pca9481_charger.ko` + `sec_direct_charger.ko` | 2:1 direct charger, PPS only, `input-current-limit 3 A`, `charging-current 10 A` |
| Samsung **S2MIW04** wireless RX | hsi2c_32 (14F80000), 0x3b | `wpc-irq` gpa3-7, `wpd-det-irq` gpa1-5, EN = S2MPS26 GPIO 12 | `s2miw04_charger.ko` (+ `sb_mfc`) | Qi RX (shuts down as `mfc_s2miw04_charger_shutdown`) |

- The DT also lists a P9320 (IDT) at the same address. It is an
  alternative fit; the S2MIW04 is the one populated on this unit.
- Observed charge with a 5 V single-PDO source:
  - `cable_type 19`.
  - `S/C was selected! Not APDO`: the direct charger is idle without PPS.
  - Input current capped at 1.6 A after AICL stepped it down from 3.0 A.
  - Battery current about 1.3-1.55 A at 3.85 V. `Ichg` set to 3150 mA,
    float 4.42 V.

**(b) Firmware.** The S2MIW04 and the MAX77705 run built-in firmware. The
PCA9481 has none.

**(d) Mainline and our tree.**

- `max77705_charger.c` is present but deliberately disabled in DT: its
  fixed settings are fsw 1.5 MHz (stock 3 MHz) and a 4.8 A OCP, and it
  turns the watchdog off. The bootloader's charger settings stay in place.
- The gauge works (`max17042`).
- No driver for PCA9481, PD source selection or S2MIW04, and none upstream.

**(e) Next steps.**

1. Patch mainline `max77705_charger` to take fsw and OCP from DT and keep
   stock values.
   - It gives correct input-limit handling and AICL at 5 V, which already
     reaches the stock-observed 1.5 A.
   - Effort: 2-3 days. Blocker: the WDT kick (stock kicks it every 10 s,
     `max77705_chg_set_wdtmr_kick`).
2. 9 V PD: send a MAX77705 opcode to select a fixed 9 V PDO. The vendor
   `max77705_pd.c` describes it. Effort: about 1 week.
3. PPS + PCA9481 direct charging: a new power-supply driver, plus a
   state machine for the APDO voltage and current steps. Effort: 2-3
   weeks. Value: from about 15 W to 25 W.
4. Wireless: new S2MIW04 RX status driver (online, voltage, current).
   Effort: about 1 week. Low priority.

## Sources

- Captures: all of `C/` listed above, and the `r0s-bt/stock-trace`
  bugreport (its kernel log was folded into `K`).
- Stock DT: B0 (`psci`, idle-states, `exynos-pm`, wakeup masks, reserved
  memory); O7 (`gnss_mailbox`, `gnssif`, `cpif`, `cp_mailbox`, `qbt2000`,
  `pn547`, `pca9481`, `s2miw04`, contexthub `ssp-*-position`).
- Vendor source V:
  - `drivers/soc/samsung/{gnssif,cpif}`.
  - `cal-if/s5e9925/pmucal/{pmucal_gnss,pmucal_cp,flexpmu_cal_system}_s5e9925.h`.
  - `exynos-pm/exynos-pm.c`.
  - `drivers/optics/stk3a8x*`.
- Tree T: `drivers/soc/google/{cpif,gnssif_spi}`, `drivers/nfc/nxp-nci`,
  `drivers/iio/light/stk3310.c`, `drivers/usb/typec/max77705-usbc.c`,
  `drivers/power/supply/max77705_charger.c`, `drivers/soc/samsung/exynos2200-cpupm.c`,
  `arch/arm64/boot/dts/exynos/exynos2200-r0s*.dts*`.
- The vendor blobs were read as logs or DT only. Nothing was executed and
  no repository was changed except this file.
