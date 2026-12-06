<!-- SPDX-License-Identifier: MIT -->
# r0s (Samsung Galaxy S22, SM-S901B, Exynos 2200) — bring-up notes

Facts read off one phone (stock firmware S901BXXSIFYI3, Android 15). Captures,
the stock firmware and logs stay outside the repository. Each entry says
whether it was checked on the phone ([V]) or inferred ([I]). Newest first.

Status: a local, unreviewed port. Nothing here has an entry in CONTRIBUTING.md
section 3.1, and the phone has no A/B slots.

Install guide: [INSTALL.md](INSTALL.md). The bring-up's local helpers that
older entries and runbooks in this folder name are now in the repository:

| Bring-up helper | Now |
| --- | --- |
| `r0s-pack.sh`, `r0s-pack-boot.sh` (`R0S_DTB`, `R0S_CMDLINE_EXTRA`) | `tools/r0s-install images [--rescue]` (same variables) |
| `r0s-cycle.sh`, `r0s-force-download.sh` | `tools/r0s-install download-mode [--force]`, then `flash` |
| `r0s-gpu-pass2.sh` | the second pass of `tools/r0s-install kernel` |
| `r0s-write-root.sh` | `tools/r0s-install write-root` |
| `r0s-return.sh` (modules, firmware) | `tools/r0s-install modules`, `firmware`, `firmware-push` |
| `r0s-firmware-wifi-bt.sh`, `r0s-audio-fw-extract.sh`, `r0s-gpu-fw-extract.sh` | `tools/r0s-install firmware` (the GPU image now from `vendor_boot`) |
| `modem-pkg/`, `camera-pkg/r0s-camera-config/` | `packages/omamobile-r0s-modem`, `packages/omamobile-r0s-camera` |
| `camera-pkg/libcamera-pkg/` 0058 | `packages/libcamera` 0.7.2-4.24 |
| `swipe/tuxosk-pkg/`, `tuxosk-osk` and its hand edits | `packages/tuxosk`, `omamobile-shell` 0.2.168 (`omamobile-osk use tuxosk`) |
| `/usr/local/lib/r0s` Aquamarine, `/usr/local/bin/r0s-*`, `/etc` drop-ins | `packages/omamobile-r0s-aquamarine`, `packages/omamobile-device-r0s` 0.2.0 |

## 2026-12-04 — the desktop renders and takes touch

- **The session showed one frame and then nothing new.** [V] Hyprland's log
  had `drm: initMgpu: no renderer` and `Failed to initialize renderer state`;
  the lock screen's clock stood still while the phone's clock ran, and
  injected and real touches changed nothing on the panel. Aquamarine 0.16.0
  needs the opt-in simpledrm patch the Pixel 6a bring-up carries
  (`device/bluejay/patches/`), with `AQ_SIMPLEDRM_NO_AUX_RENDERER=1`. A
  patched `libaquamarine.so.15` built on the phone sits in
  `/usr/local/lib/r0s`, ahead of the packaged one through `LD_LIBRARY_PATH` in
  the device package's uwsm environment file. With it the framebuffer changes
  from capture to capture, the lock opens on a swipe and apps draw.
- **Building it.** [V] An emulated aarch64 build crashed the compiler, and a
  six-job native build on the phone ended in a reset with nothing in pstore.
  Two jobs on cpu0-1 finished. [I] The reset is the SoC protecting itself:
  the kernel has no cpufreq, thermal or PMIC control for this chip. The
  ramoops region has held no record after any reset so far, so it is not
  known to survive one.

## 2026-12-04 — touchscreen, PMIC rails over ACPM, SPI

Same kernel plus local drivers: `samsung,exynos2200-acpm-ipc`,
`samsung,exynos2200-spi`, `s2mps25-acpm-regulator`, `st,fts2ba61y`.

- **ACPM answers with the existing protocol driver.** [V] Init data at SRAM
  offset 0xf800; 13 channels, the table in id order; channel 2 (PMIC) has
  16-byte messages. PMIC accesses use the vendor's SPMI message format (main
  PMIC id 0, sub PMIC id 1).
- **PMICs.** [V] S2MPS25 revision 0x39, S2MPS26 revision 0x19. LDO28M reads
  control 0xd8 (on, 1.8 V) and LDO17S 0xf0 (on, 3.0 V) as the bootloader
  leaves them: both touch rails are on at boot, and the regulator core turns
  them off until the touch driver claims them. Only their enable bits (mask
  0xc0) are ever written. In stock's tree the touchscreen is their only user.
- **Touch.** [V] STM FTS2BA61Y on `spi@11d40000` (USI2), chip select gpp2-3,
  interrupt gpa1-2 level low. Chip id `53 54 40 36 01`, firmware 0294, 16 tx
  and 34 rx channels, range 4096x4096 scaled to 1080x2340. A finger gave 179
  input events in 30 s with positions inside the panel; Hyprland lists the
  device. The modules load at boot (`modules-load.d`).
- **Do not read `/sys/kernel/debug/pinctrl/*/pins` for every controller.**
  [V] Doing so restarted the phone, as AGENTS.md warns for gs101.

## 2026-12-04 — UFS, and the root on userdata

Kernel `7.3.0-rc6-omamobile-push1` plus the local board file and a local UFS
variant (`samsung,exynos2200-ufs`, `samsung,exynos2200-ufs-phy`).

- **UFS works.** [V] The PHY has the register layout of the Tensor G4 one, not
  the gs101/gs201 one; its PMA tables come from the vendor kernel's
  `s5e9925/ufs-cal.h` (EVT1, 38.4 MHz reference). Link: HS series B, gear 4,
  two lanes. `sda` (36 partitions), `sdb`, `sdc`, `sdd` (`cpefs`), `sde`.
  Direct reads run at about 1 GB/s. PHY isolation is PMU offset 0x728 bit 0,
  the IOCC field sysreg offset 0x700 bits 21:20, both from stock's device
  tree. Inline encryption is off (`CONFIG_SCSI_UFS_CRYPTO`), auto-hibernate
  and clock gating are not used.
- **Backup.** [V] 38 partitions (all but `userdata` and `super`, plus the
  boot LUNs) were copied over SSH with every partition read-only, each copy
  checked against a sha256 taken on the phone. Kept outside the repository.
- **Root on `userdata`.** [V] The 10.6 GiB root image was written from the
  rescue initramfs in 256 MiB chunks with the first 4 MiB last, then read back
  with `iflag=direct` and compared chunk by chunk: 43 of 43 match. The init
  grew it to the partition (108036 MiB) and handed over; the phone starts
  Omarchy's session from its own storage with no network root. With no slot
  suffix the storage guard leaves `userdata` as the only writable partition.
- **A buffered read of the whole partition from the rescue initramfs stalled
  the phone** [V] (`drop_caches`, then `dd | sha256sum` without `direct`): no
  answer for minutes, no restart. [I] Memory pressure in the RAM-only rescue
  system; the same read with `iflag=direct` was clean. An earlier, one-stream
  write of the image ended in a restart about ten minutes in; the cause was
  not captured.
- **Download mode by software works.** [V] `reboot-to download` with the
  reboot-mode node at PMU offset 0x80c (0x12345671). The earlier failures
  used the wrong register or the wrong value.
- The firewall is not active: the first-boot rules were skipped while the
  root was on NFS and have not been applied since.

## 2026-12-04 — the system stalls, and their two causes

Kernel `7.3.0-rc6-omamobile-push1` plus the local board file, root on NFS over
the USB gadget.

- **PSCI C2 is rejected, so the cores never idled.** [V] With the idle states
  of `exynos2200.dtsi`, cpuidle counted `usage 0` for `cpu-sleep-0` and 56 to
  93 million `rejected` per core after 710 s of uptime. The cores spin through
  failed firmware calls and the phone heats up. Disabling the state
  (`cpuidle/state1/disable`) stopped the counters; the board file now deletes
  `cpu-idle-states` from every core. Why the firmware refuses is not known.
- **The NCM gadget's transmit path stalls for 1 to 3 s.** [V] Sampled on both
  ends at once: during a stall the phone's `rx_packets` follows the host's
  `tx_packets`, the phone's `tx_packets` does not move, and everything is sent
  in one burst afterwards. The link state in dwc3's debugfs stays `On`, no
  core stops running (a per-core gap logger saw nothing over 150 ms), timers
  are on time on every core (5 ms sleeps, 0.06 ms late) and a wake-up from
  another core takes under 0.1 ms. Bursts of process starts trigger it (eight
  stalls in 45 s of `systemd-run` and display-manager restarts). With the
  host's `cdc_ncm/rx_max` at 2048, so the phone sends one frame per transfer,
  the same test showed none in two rounds. The cause inside `f_ncm` or dwc3 is
  not found; the host-side setting is a workaround.
- With the root on NFS, each transmit stall stops everything that waits on the
  root, which looked like the whole phone freezing.
- **A firewall reload under an NFS root hangs the phone.** [V] First-boot
  setup reached "services and firewall" and the phone stopped answering; the
  host's NFS connection showed no packet from the phone for minutes. [I] The
  reload drops the mount's packets while it still needs files from it. For
  this phone the root image carries a stub `ufw` and a masked `ufw.service`
  until the root is on its own storage.

Ruled out on the way, each by a boot or a measurement: the big cores
(`nr_cpus=2` stalled the same), CPU load (six busy cores for 40 s, clean
link), NFS writes (200 MiB at 43 MB/s and 2000 fsynced files, clean link), the
key import as such (clean when run alone), slow wake from idle, the fixed
regions of stock's `reserved-memory` (now reserved anyway) and console output
(now quiet anyway).

## 2026-12-03 — first light

- **Boot chain.** [V] The stock bootloader starts a header-v2 image from
  `recovery` and a header-v4 image from `boot` whose "kernel" is an
  intermediate loader carrying our kernel, DTB and ramdisk. The loader was
  built unmodified with its S22+ configuration; its framebuffer setup works
  on this phone (1080x2340).
- **`recovery` needs an AVB hash footer.** [V] Without one the bootloader
  refuses every boot ("SVB Fail", "recovery: No footer detected"). A footer
  signed with the AVB test key is accepted on the unlocked phone.
- **Stock Android rewrites `recovery` on every boot.** [V]
- **The bootloader keeps its boot mode.** [V] After a boot into recovery by
  the keys, every restart went to `recovery` again, also after `boot` was
  flashed. The mode is in the PMU's inform register at offset 0x80c; the
  vendor kernel for this SoC writes 0x12345670 for a normal boot, ...71 for
  download mode and ...74 for recovery. A request for download mode written
  there by hand did not take effect on two tries; the reason is open.
- **`arm64.nompam` is needed.** [V] Without it the kernel stops in
  `smp_prepare_boot_cpu()`, after `setup_arch()` and before `mm_core_init()`
  (found with marks painted on the bootloader's framebuffer). [I] The firmware
  traps the MPAM ID register.
- **`arm64.nomte` is set** as well; whether it is needed was not tested alone.
- **DMA window.** The board file gives `/soc` a `dma-ranges` for the RAM below
  4 GiB. It was added for the stalls above and did not cure them; whether the
  USB controller needs it is not established.
- **What the kernel has on this phone.** [V] Six cores (cpu2 and cpu3 stay
  off, as on the S22+), 7.9 GiB of RAM, the bootloader's framebuffer through
  simpledrm, the volume-up key, USB gadget networking. No storage, GPU, touch,
  Wi-Fi, Bluetooth, sound or modem driver.
- **The clock runs slow.** [V] 202.5 s on the phone against 214.3 s on the
  host: about 5 %. [I] The timer's `clock-frequency` in `exynos2200.dtsi` does
  not match this phone.
