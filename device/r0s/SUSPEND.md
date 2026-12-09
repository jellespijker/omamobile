# r0s: suspend-to-idle (s2idle) — analysis, fixes, test plan (2026-12-05)

Galaxy S22 (SM-S901B, Exynos 2200), kernel `phone/daily`
(`7.3.0-rc6-omamobile-push1-g586602accaee`, DTB
`exynos2200-r0s-camera-c5-hvc-usbhost`). Fixes on branch `pm/s2idle`
(worktree `~/omamobile-kernel/wt/pm-s2idle`, build `~/omamobile-kernel/out-s2idle`,
new DTB `exynos2200-r0s-s2idle`). Nothing here has run on the phone yet.

Sources: the kernel tree (drivers named below), the stock captures in
`~/android/reference/r0s-stock-capture/` (`br3/` dumpstate kernel log,
`proc-_proc_interrupts.txt`, `power/`), STOCK-REFERENCE.md §6 and §8, and the
vendor S22 kernel (github.com/ExtremeXT/android_kernel_samsung_s5e9925:
`drivers/mfd/s2mps25_irq.c`, `s2mps25_core.c`, `drivers/rtc/rtc-s2mps25.c`,
`include/linux/mfd/samsung/{s2mps25-regulator,rtc-s2mp}.h`,
`include/linux/usb/typec/maxim/max77705.h`). The cheetah/tegu lessons are in
AGENTS.md ("Suspend and modem") and `device/cheetah/SUSPEND-PLAN.md`.

## 1. Summary

- **Today (`phone/daily`), `echo freeze > /sys/power/state` would most likely
  not come back usable.** genpd switches the HSI1 power domain off under the
  PCIe host in the noirq phase. The host has no sleep callbacks, so at resume
  the PCI core touches a dead link: expect an SError or a bus hang. Only
  Volume Up and the hall sensors can wake the phone. The power key is polled,
  and the polls stop. There is no RTC alarm, so `rtcwake` fails.
- **`pm/s2idle` fixes the minimum for a round trip** (7 commits):
  - power domains stay on through a sleep;
  - the GPU is quiesced, not suspended;
  - the CSIS refuses to sleep while it streams;
  - the S2MPS25 PMIC interrupt is taken, so **Power** wakes the phone;
  - **RTC alarm 0** works, so `rtcwake` works;
  - the MAX77705 interrupt is taken, so **a plug** wakes the phone;
  - a new board DTB wires these up.
- **What s2idle can save here.** Each core sits in C2. The tick is frozen.
  Polling drivers, userspace, the Wi-Fi firmware and the GPU clock all stop.
  But the SoC never leaves its active power state: no MIF/APSOC down, no
  rail off. Stock's standby (91 % of an 8-minute screen-off run suspended,
  under about 25 mA) uses SYS_SLEEP, the pmucal sequence in STOCK-REFERENCE
  §6(e)3, which is 2-4 weeks of work. On cheetah, s2idle measured 274-286 mA
  against 32-50 mA in SYS_SLEEP. Measure before promising anything (stage
  S7).
- **Wi-Fi can't wake the phone yet.** The wake line, gpa0-2
  (`wlan_pci_wake_irq` on stock), has no consumer. ath11k uses its default
  policy (firmware off across the sleep, reloaded at resume), not WoW. See
  §4.4.

## 2. What s2idle is on this kernel

- **The entry path.** `mem_sleep_default=s2idle` is in the bootargs.
  `/sys/power/mem_sleep` should read `[s2idle]`; use `freeze` explicitly
  anyway. Linux has no SoC sleep sequence for this chip, so `deep` must
  never be used.
- **C2 is entered through s2idle's own path.** psci_idle's C2 states come
  from DT (`dt_idle_states.c` sets `enter_s2idle` on every DT state).
  `cpuidle_enter_s2idle()` therefore picks C2, and the last core runs
  `tick_freeze()` / `timekeeping_suspend()`. What follows from that:
  - **Timers stop.** No hrtimer, no delayed work and no poll runs during
    the sleep. Only a wake-armed interrupt ends it.
  - **CLOCK_MONOTONIC stops**, so systemd's service watchdogs are safe (the
    tegu #765 problem doesn't apply). The arch counter keeps wall time
    right.
  - **`exynos2200-cpupm` keeps working.** Each C2 entry still goes through
    `psci_enter_idle_state()` → `cpu_pm_enter()`, so its per-core
    CPU_INFORM hint is written as in normal idle. cheetah's bug (the hint
    dropped in suspend) needs a PMU suspend flag, and this driver has
    none.
  - **If C2 is disabled** (`cpuidle/state1/disable`) the sleep falls back
    to plain WFI with the tick running. The clock then runs through the
    sleep, and a sleep longer than 3 minutes kills journald, logind and
    udevd at thaw (tegu #765). Keep fallback sleeps under 3 minutes.
- **No PSCI SYSTEM_SUSPEND and no PMU wake masks are involved.** Wake
  interrupts reach the GIC as in normal C2 idle.
  `exynos_pinctrl_suspend()` logs "No retention data configured" for the
  ALIVE bank. That is harmless, because the EINT mask only matters for
  SYS_SLEEP.

## 3. Current behaviour on `phone/daily` (by reading the code)

### 3.1 Wake sources

| Source | Line | Today | Wakes s2idle? |
|---|---|---|---|
| Power key | S2MPS25 PWRON, read by `s2mps25-acpm-keys` from STATUS1 over ACPM every 50 ms | polled, `input-poller` on `system_freezable_wq` | **No.** The poll is frozen, and timers stop anyway |
| Volume Down | S2MPS25 MRB, same driver | polled | No |
| Volume Up | gpa3-0 (ALIVE EINT), `gpio-keys`, `wakeup-source` | interrupt | **Yes**. Use it for the first real sleeps |
| Hall sensors (flip cover, cover auth) | gpa1-3, gpa1-1, `gpio-keys-hall`, `wakeup-source`, SW_LID | interrupt | **Yes**: a magnetic cover wakes the phone. logind ignores the lid (`20-r0s-lid.conf`) |
| RTC alarm | S2MPS25 RTC over ACPM, `rtc-s2mps25-acpm` | time only, `RTC_FEATURE_ALARM` cleared | **No**. `rtcwake` fails ("wakealarm" missing) |
| Charger / USB plug | MAX77705 line gpa0-0, level low | the mainline `max77705` MFD refuses this chip revision, so nothing requests the line and INTSRC_MASK stays as the bootloader left it. `max77705-usbc` polls on a freezable workqueue | **No** |
| Fuel gauge | `max17042` (maxim,max77705-battery), no interrupt in DT | — | No |
| Wi-Fi host wake | gpa0-2 (`wlan_pci_wake_irq` on stock) | no consumer (`r0s,host-wake-gpios` is only described) | No |
| Bluetooth host wake | parked (hci_qca doesn't come up) | — | No |
| Touch | `stm_fts2ba61y`, no PM ops, not wake-armed | keeps scanning | No (stock doesn't either) |
| contexthub mailbox | CHUB not running | — | No (on stock it is in nearly every wake) |

The stock kernel log (br3) shows what stock uses: `Resume caused by IRQ
427, s2mps25-irq@13-001f`. That is GICv3 69 = GIC SPI 37, level. Under
it are `PWRONP/PWRONR_IRQ@s2mps25-power-keys` and `rtc-alarm0`
(`s2mps25_irq_thread: 0x0 0x14 ...`: INT2 bit 2 = RTCA0). Stock also uses
`max77705-irq` (gpa0-0) and `wlan_pci_wake_irq`.

### 3.2 Power domains: the blocker

`genpd_finish_suspend()` → `genpd_sync_power_off()` switches a domain off in
the noirq phase once every device in it has been system-suspended. It does
that **whether or not the device was in use**, and switches the domain back
on in `genpd_resume_noirq()`. A domain driver that returns an error only
gets a "rejected" count, so refusals are harmless. `pd_ignore_unused` has no
effect on this.

| Domain | Consumers | `power_off` today | Effect of a sleep |
|---|---|---|---|
| hsi1 (PMU 0x2580) | `pcie@113b0000` (`pcie-gs201`), PCIe PHY | **runs** (`exynos_pd_power_seq`: TZPC save, S2MPU backup HVC, CMU write, PMU off) | **The PCIe link dies.** `pcie-gs201` has no PM ops. At resume, `pci_pm_resume_noirq()` of the root port and of 0000:01:00.0 reads config space through an un-set-up iATU: expect an SError or a hang. The S2MPU restore HVC also runs again (the same path that was under suspicion during the UFS work). ath11k's `resume_early` then reboots the firmware over the dead link |
| g3dcore | `gpu@16e00000` (amdgpu) | refused unless `g3d_off_allowed` (`r0s-gpu-enable` sets it to 1 unless `/etc/omamobile/gpu-keep-on`) | With `gpu-keep-on`: the domain stays on. Without it: **G3D goes off under amdgpu, which has no system sleep callbacks**. The GPU state is lost, and the G3D power-off already caused one unexplained reset (23:12) |
| aud, vts | ABOX, SLIF, AUD SysMMU, CMU | refused unless `audio_off_allowed` | stays on |
| nocl1c, csis, allcsis | CSIS links, DC-PHY | refused unless `camera_off_allowed` | stays on |
| chub | CHUB pinctrl and USIs | refused unless `chub_off_allowed` | stays on |

### 3.3 Drivers, one by one

| Driver | System sleep handling | What happens / risk |
|---|---|---|
| **UFS** (`ufs-exynos.c`, `exynos2200_ufs_drvs`) | `spm_lvl` = 5 (`zuma_ufs_drv_init()`): SSU power-down, link off. `gs101_ufs_suspend()` writes `HCI_GPIO_OUT = 0` (device reset asserted), `phy_power_off()` (PMU isolation), pinctrl sleep (no "sleep" state on r0s: no-op). Resume: pinctrl default (the zumapro #224 fix), `phy_power_on()`, SMU and FMP SMCs, then the core's `ufshcd_reset_and_restore()`: a full HCE and link startup with our pre_link/post_link | It is the boot path run again, so it should work, but it has never run after a sleep on this SoC. **Risk to the root FS:** a failed link startup means I/O errors and ext4 `emergency_ro` (tegu, 2026-10-30). The SBFES cause (sboot carve-outs) is fixed in DT. **`spm_lvl` must stay 5:** at 3 or 4, `gs101_ufs_suspend()` asserts the device reset while the link is in Hibern8, and the Hibern8 exit fails. At 0, it resets an active device. UFS suspends in the *devices* phase (the SCSI WLUN), so `pm_test=devices` already exercises it |
| **PCIe host** (`pcie-gs201`) | none | See 3.2. The DWC helpers (`dw_pcie_suspend_noirq()`) would need PME_Turn_Off and L2 detection for this wrapper. Not needed while HSI1 stays on |
| **Wi-Fi** (`ath11k_pci`, WCN6855 hw2.0/2.1: `supports_suspend = true`, `pm_policy` default, no WoW) | `suspend`: pktlog stop, wait tx. `suspend_late`: IRQs off, `hif_power_down` (MHI down, firmware off). `resume_early`: `hif_power_up` (firmware reload over MHI, QMI), `resume`: wait for restart, country code | It needs a live link. It works on laptops, but never ran here. The firmware comes from the firmware cache (loaded before the sleep), because `resume_early` runs before UFS is back. Stock itself aborted 11 of 68 sleeps with `0000:01:00.0 failed to suspend: error -11` |
| **GPU** (`amdgpu_platform.c`) | runtime PM only; `/* TODO: system sleep (s2idle) callbacks */` | Nothing is called. A job still on a ring when device IRQs go off completes only at resume; with the tick frozen its timeout doesn't run. Low risk, except with `g3d_off_allowed=1` (3.2) |
| **CSIS** (`gs201-csis`) | none | While streaming, the sensors are powered off by `pm_runtime_force_suspend()` (`DEFINE_RUNTIME_DEV_PM_OPS` in imx374, s5k3k1, s5k2la, s5kgn3), and the WDMA keeps writing with its IRQ masked. Fine when idle |
| **Audio** (`abox-lite`) | `pm_runtime_force_suspend/resume` | When idle: nothing. During playback: the ASoC card suspends the PCM, ABOX tears down, PipeWire re-prepares. SLIF (mics) has no PM ops, and a failed capture leaves WDMA stuck until reboot (NOTES), so never sleep while recording |
| **USB** (`dwc3-exynos`, `snps-eusb2` exynos2200, `phy-exynos5-usbdrd`) | dwc3 core suspend/resume, PHY exit/init | Gadget mode: **the NCM link and SSH over USB drop for the whole sleep** and re-enumerate after resume. If the eUSB2 re-init fails, USB stays dead; use Tailscale or the screen to tell. Host mode: xhci suspend; OTG VBUS (`max77705-usbc`) stays on in the sleep. Don't test sleeps with a USB device attached at first |
| **max77705-usbc** | none; polls on `system_freezable_wq` | Polling stops cleanly in the freeze (no I2C during the sleep) |
| **Touch** (`stm_fts2ba61y`) | none | Keeps scanning (drain). Its IRQ is not wake-armed; touches during the sleep stay pending |
| **Panel / backlight** (simplefb + `s6e3fac-r0s-bl`, DCS by `r0s-panel-rate` from `r0s-dpms-panel.service`) | none | The panel stays as userspace left it. **A sleep started with the panel lit keeps it lit and frozen** (cheetah). Only sleep with DPMS off and `panel-off` done |
| **Haptics** (`cs40l26-vibra`) | none | A buzz in flight could hit a suspended I2C bus (low) |
| **NFC** (`nxp-nci`, SN220) | none | On the Pixel 9a, neard polling through s2idle **reset the phone**. Stop neard (or its polling) before every sleep |
| **Sensors** | `st_lsm6dsx`, `stk3310` have PM; `tsl2510` runtime PM only | Low. iio-sensor-proxy is frozen |
| **ACPM / mailbox** | none; transfers are polled | Usable from IRQ threads during resume, which the new PMIC IRQ handler relies on |
| **exynos-pm-domains** | the domain driver itself | See 3.2 |
| **Thermal / cpufreq** | the core's PM notifiers | OK |

### 3.4 What would happen today, step by step

1. **Freeze.** Userspace freezes, including Hyprland, the shell and
   `r0s-dpms-panel`. The freezable workqueues stop: the input poller and
   max77705-usbc.
2. **The `.suspend` phase.**
   - UFS WLUN SSU power-down; host link off and reset asserted.
   - dwc3 disconnects, so SSH drops.
   - ath11k stops pktlog.
   - The ABOX and the camera sensors are force-suspended if they were
     active.
3. **`suspend_late`.** ath11k powers its firmware down.
4. **`suspend_noirq`.** genpd switches **HSI1 off** (S2MPU backup HVC, PMU).
   The other domains refuse.
5. **s2idle.** All 6 cores go into C2 with the tick frozen. Only Volume Up
   or the hall sensors can end it. **Power can't.**
6. **`resume_noirq`.** genpd switches HSI1 on. PCI then restores the root
   port and the endpoint config **through a dead DBI/ATU**. The likely
   outcome is an SError panic or a silent hang. If it survives,
   `ath11k resume_early` fails to boot the firmware and Wi-Fi is gone until
   a reboot.
7. **Resume.** UFS does a full re-init, and dwc3 and the PHY re-init.

With Wi-Fi *unloaded*, the PCIe host is still bound (`pcie_gs201`), so
step 6 still happens for the root port.

## 4. Fixes on `pm/s2idle`

`git log --oneline phone/daily..pm/s2idle`:

| Commit | What |
|---|---|
| `pmdomain: samsung: exynos2200: keep the domains on through a system sleep` | From PM_SUSPEND_PREPARE to PM_POST_SUSPEND, every Exynos 2200 domain (`on_in_sleep` in the 8 configs) refuses a power-off. genpd counts it as rejected and carries on. Runtime PM outside a sleep is unchanged. Opt-out: `exynos_pm_domains.sleep_off_allowed=1`. This is the one fix every later stage depends on. With it, the PCIe link, G3D, audio and camera keep their state, and nothing in pcie-gs201 or amdgpu needs a power-cycle path |
| `drm/amdgpu: xclipse: quiesce the GPU for suspend-to-idle` | System sleep ops on the platform driver. `suspend` waits at most 1 s for every ring's emitted fences to drain (if not, `-EBUSY` aborts the sleep), suspends devfreq and parks the G3D clock at its lowest OPP. `resume` restores the rate and devfreq. No IP block is suspended. A GPU runtime PM has already suspended is left alone. debugfs `amdgpu_xclipse_pm` gains "system sleeps N, refused (rings busy) M" |
| `media: gs201-csis: refuse a system sleep while streaming` | `-EBUSY` from `suspend` while the vb2 queue streams |
| `Input: s2mps25-acpm-keys: take the PMIC interrupt, so Power wakes the system` | Optional, with `interrupts` in DT: the S2MPS25 VGPIO interrupt, GIC SPI 37 level high, as the vendor's `s2mps25_irq.c` takes it. See the bullets below the table |
| `rtc: s2mps25-acpm: add alarm 0, for rtcwake` | Optional, with the interrupt (INT2 bit 2, hwirq 10). See the bullets below the table |
| `usb: typec: max77705-usbc: take the interrupt, so a plug wakes the system` | Optional, with `interrupts` in DT: it owns gpa0-0. See the bullets below the table |
| `arm64: dts: exynos2200-r0s: add an s2idle board with the PMIC wake sources` | `exynos2200-r0s-s2idle.dts` = `camera-c5-hvc-usbhost` + `exynos2200-r0s-s2idle.dtsi`. The daily DTB is unchanged, so the old behaviour stays one repack away |

More on the PMIC interrupt (`s2mps25-acpm-keys`):

- **Probe.** It masks INT1M..INT8M except PWRONP/PWRONR. It reads INT1..8
  away (they clear on read). It sets TX_MASK: PM_IRQM clear, IRQ_TX_EN set,
  ADC_IRQM set (masked, unlike the vendor). It doesn't touch OFF_CTRL1, so
  the volume-down interrupt stays off.
- **The handler.** It acks `SYSREG_VGPIO2AP`/`VGPIO2PMU`
  `INTC0_IPRIO_PEND` (0x15980290 / 0x159a0290) and reads the monitor
  (0x15960000). It reads INT1..8 over ACPM and reports power-key edges
  (both edges pending: STATUS1 sets the order, as
  `s2mps25_key_detection()`). It dispatches the other unmasked sources to
  a one-cell irq domain.
- **Wake.** A press calls `pm_wakeup_dev_event(hard)`, so a press during
  the suspend sequence aborts it. The interrupt is wake-armed at
  `suspend_late`, if `power/wakeup` is enabled or a consumer (the RTC)
  asked for a wake.
- **Safety.** Polling stays as before, so the keys keep working if the
  interrupt fails. An interrupt with nothing pending 64 times in a row is
  switched off. Status in sysfs: `irq_stats`.

More on RTC alarm 0 (`rtc-s2mps25-acpm`):

- **Registers.** A0 is 0x0c..0x12, each with ALARM_ENABLE (bit 7), then an
  AUDR update.
- **Disabling.** A disabled alarm has its enable bits clear: it can't
  match, and so it can't power the phone on from off either. Probe clears
  any alarm another system left.
- **Wake.** The device is a wake source (`device_init_wakeup`), so
  `rtcwake` works. Alarm 1, stock's power-on "boot alarm", is not touched.

More on the plug interrupt (`max77705-usbc`):

- **The line.** It owns gpa0-0: PMIC INTSRC_MASK (I2C 0x66, a new "pmic"
  ancillary client) passes only USBC. In the USBC block only VBUSDetI
  (UIC_INT bit 5) and CCStatI (CC_INT bit 0) are unmasked; REG_*_INT_M is
  0x0e..0x11.
- **The handler.** It reads 0x02..0x05 (clear on read), holds a 500 ms
  wakeup event and runs the poll at once.
- **Wake.** `wakeup-source` in DT, so the I2C core arms it.
- **Remove.** The old masks are restored. There is the same storm guard as
  in the keys driver.
- **DT.** pmic@66 is disabled in the s2idle DTB to free the address (its
  driver never probed anyway).

### 4.1 Decisions, and why

- **Domains: keep on, rather than give each driver save/restore.** s2idle
  turns no rail off on this SoC, so switching domains off saves little.
  Power-cycling HSI1 or G3D is also exactly what has caused resets here
  before. PCIe L2 and a re-link, and a G3D cold boot, belong to the
  SYS_SLEEP project.
- **GPU: keep-on with a quiesce, not a full suspend.** The domain stays
  on, and the runtime "software" cycle (`amdgpu_device_suspend`) is a
  bigger change than needed. Keep `/etc/omamobile/gpu-keep-on` while
  testing.
  - Without it, `g3d_off_allowed=1` lets *runtime* PM switch G3D off
    before a sleep.
  - genpd then switches G3D **on** again in `resume_noirq` (it powers on
    any domain a device sits in) and off again after.
  - That on/off pair is the sequence that preceded the 23:12 reset.
- **Wi-Fi: unload for stages S2-S4, then try it loaded (S5).** The link
  stays powered now, which is what stock does with
  `pcieon_suspend_mode_idx`.
- **PCIe host: no PM ops.** It isn't needed while HSI1 stays on, because
  the link and the RC stay up. The endpoint goes to D3hot and back over
  the live link, as on cheetah.

### 4.2 Not done (later)

- **Volume Down as a wake source.** It needs OFF_CTRL1 bit 5 and the
  monitor's VGI4 nibble.
- **Wake-on-WLAN.**
  - ath11k with `ATH11K_PM_WOW`. The policy comes from a DMI quirk only,
    so it would need a module parameter on DT systems.
  - gpa0-2 as the Wi-Fi wake IRQ, requested by pcie-gs201 or a pwrctrl
    glue and armed when the endpoint may wake.
  - A test of whether the firmware keeps the link in L1/D3hot.
- **Touch sleep command** (power), **haptics PM ops**, and **SLIF
  refusing the sleep while capturing**.
- **SYS_SLEEP** (STOCK-REFERENCE §6(e)3): the only route to stock-like
  standby.

### 4.3 Build

```sh
cd ~/dev/jellespijker/phone/omamobile
DEVICE=r0s KERNEL_OUT=$HOME/omamobile-kernel/out-s2idle KERNEL_DIR=$HOME/omamobile-kernel/wt/pm-s2idle bin/omamobile kernel
~/omamobile-kernel/r0s-gpu-pass2-j4.sh ~/omamobile-kernel/out-s2idle ~/omamobile-kernel/wt/pm-s2idle
DEVICE=r0s KERNEL_OUT=$HOME/omamobile-kernel/out-s2idle KERNEL_DIR=$HOME/omamobile-kernel/wt/pm-s2idle bin/omamobile modules
```

Build result: see the end of this file.

## 5. Safety rules for every stage

- **Sync first, always.** Run `sync` before every sleep (the script does
  too). The kernel syncs as well, but a hang during the UFS resume leaves
  no time for anything.
- **Data safety.**
  - Logs go to RAM: `/run/s2idle`, and `journalctl --relinquish-var`
    sends the journal to `/run`. They are copied to disk only after a
    clean wake.
  - No package updates, no module installs and no big copies in the same
    boot as a sleep test.
  - After any hang or forced reset, check the next boot for
    `EXT4-fs (sda36): recovery complete` / `orphan` lines, and run
    `journalctl -b -1 | tail` and `cat /sys/fs/pstore/*`.
  - Remount every non-root data mount read-only for the test:
    `findmnt -n -t ext4,vfat,f2fs -o TARGET | grep -v '^/$' | xargs -r -n1 mount -o remount,ro`.
    The root itself can't go read-only while the session runs. That is
    why S2 runs from the initramfs.
- **The first runs from the initramfs (S2).** UFS is not mounted there, so
  a UFS resume failure can't touch ext4. Use the serial console
  (`/dev/ttyACM0`, BusyBox root shell). It drops during the sleep and
  re-enumerates.
- **Stop conditions.** Stop the series and don't sleep again in that boot
  on any of these:
  - `link startup failed`, `Host init failed`, `I/O error`, `SBFES` or
    `saved_err`;
  - `EXT4-fs error`, `Remounting filesystem read-only`;
  - an amdgpu timeout or wedge;
  - `Unable to handle`, `Oops`, `SError`, `WARNING:`;
  - `Freezing of tasks failed`;
  - `PM: ... failed`;
  - a PCIe link down.

  Then `sync`, collect, and do a clean `systemctl reboot`.
- **If the phone hangs.**
  1. If SSH still answers (USB or Tailscale), the storage may be dead
     while the kernel lives. Run `~/omamobile-kernel/r0s-restart.sh`:
     sync, sysrq s+u (emergency remount ro), then b. Never sysrq-b
     without s+u.
  2. If it is silent, first press **Power once** and **Volume Up once**:
     the phone may be asleep, not hung. Wait 30 s.
  3. Then Power + Volume Down for about 10 s (hardware reset).
  4. On the next boot, read pstore (`no_console_suspend` keeps the console
     logging into ramoops through the sleep) and check the ext4 recovery.
- **Announce it to the human.** The screen goes dark, and the phone may
  need a key press to come back.
- **NFC.** `systemctl stop neard` before any sleep (the 9a resets).
- **Don't start a sleep with the panel lit.** In S3+ the script runs from
  SSH with the screen off: power key, then wait for `r0s-dpms-panel` to
  send panel-off.

## 6. Staged test plan (the main session runs it)

The variables used below:

```sh
SSH="ssh -i $HOME/.ssh/omamobile_ed25519 -o IdentitiesOnly=yes -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no -o LogLevel=ERROR -o ConnectTimeout=12 root@172.16.42.1"
O=$HOME/omamobile-kernel/out-s2idle; REL=$(cat $O/include/config/kernel.release)
T=$HOME/dev/jellespijker/phone/omamobile/device/r0s/tests/s2idle.sh
```

The runner `device/r0s/tests/s2idle.sh` (POSIX sh) has these commands:
`check`, `prep`, `run NAME LEVEL [WAKE]`, `loop N SECONDS` and `done`.

- **Each `run` saves** `/run/s2idle/NAME-HHMMSS.log{,.before,.after,.dmesg}`:
  - `suspend_stats/*`, `pm_wakeup_irq`;
  - C2 usage, rejected and `s2idle_usage`;
  - battery and RTC;
  - the wake-candidate rows of `/proc/interrupts`;
  - `/sys/kernel/debug/wakeup_sources` (non-zero rows);
  - the genpd summary;
  - dmesg from its START marker.
- **Result.** It prints PASS or FAIL. FAIL means a non-zero rc, or a line
  matching the stop list. A PASS log is copied to `/var/log/s2idle/`.

### S0: read-only, on the running `phone/daily` (no flash)

```sh
scp -i ~/.ssh/omamobile_ed25519 $T root@172.16.42.1:/root/s2idle.sh
$SSH 'sh /root/s2idle.sh check'
$SSH 'B=$(ls -d /sys/bus/i2c/devices/*-0025 | sed "s#.*/\([0-9]*\)-0025#\1#"); echo "MAX77705 INTSRC_MASK $(i2cget -f -y $B 0x66 0x23) USBC INT_M $(for r in 0x0e 0x0f 0x10 0x11; do i2cget -f -y $B 0x25 $r; done | tr "\n" " ")"; cat /sys/kernel/debug/pm_genpd/pm_genpd_summary | head -30'
```

Record:

- `mem_sleep` should be `[s2idle]`.
- No `wakealarm` on rtc0 (expected on daily).
- `spm_lvl 5`.
- The WLUN `runtime_status` and `runtime_suspended_time`. If UFS already
  runtime-suspends daily at `rpm_lvl 3`, its suspend/resume hooks are
  partly proven.
- Whether `gpu-keep-on` is present.
- Which radio and camera modules are loaded.
- The MAX77705 INTSRC_MASK (0x23 on 0x66).

**Don't sleep on this kernel.** §3.4 is why.

### S1: flash `pm/s2idle` with the s2idle DTB, no sleep yet

```sh
cd ~/omamobile-kernel
R0S_DTB=exynos2200-r0s-s2idle R0S_CMDLINE_EXTRA="no_console_suspend" ./r0s-pack.sh out-s2idle
R0S_DTB=exynos2200-r0s-s2idle R0S_CMDLINE_EXTRA="no_console_suspend" ./r0s-pack-boot.sh out-s2idle
cat $O/modules-$REL.tar.zst | $SSH "cat > /var/tmp/mods.tar.zst && mkdir -p /var/tmp/mx && tar -xf /var/tmp/mods.tar.zst --zstd -C /var/tmp/mx && rm -rf /usr/lib/modules/$REL && mv /var/tmp/mx/$REL /usr/lib/modules/ && depmod $REL && rm -rf /var/tmp/mx /var/tmp/mods.tar.zst && sync && echo modules-installed"
./r0s-cycle.sh out-s2idle
```

Checks after boot:

```sh
$SSH 'uname -r; sh /root/s2idle.sh check; dmesg | grep -E "s2mps25|rtc-s2mps25|max77705-usbc|exynos-pd|xclipse pm" | tail -30'
$SSH 'cat /sys/class/rtc/rtc0/name; echo +60 > /sys/class/rtc/rtc0/wakealarm; cat /proc/driver/rtc | grep -E "alrm|alarm"; sleep 65; grep -E "s2mps25|rtc-alarm" /proc/interrupts; cat /sys/bus/platform/drivers/s2mps25-acpm-keys/*/irq_stats'
```

**Pass:**

- dmesg has `s2mps25-acpm-keys ...: TX_MASK 0x.. -> 0x.., interrupt N` and
  `pending at probe: INT1..8 ...`.
- `rtc0` has `wakealarm`, and `/sys/class/rtc/rtc0/device/power/wakeup` is
  `enabled`.
- dmesg has `max77705-usbc 6-0025: interrupt N: INTSRC_MASK 0x.., ... wake on`.
- After the 60 s alarm, `rtc-alarm0` (nested) and `s2mps25-irq` have
  counted 1 and the alarm is cleared (`alarm_IRQ: no`).
- One short Power press:
  - the screen behaves as before;
  - `irq_stats` "power key" grows by 1 or 2 (one interrupt can carry both
    edges);
  - `evtest` shows one KEY_POWER 1/0, with no double events from poll
    plus IRQ.
- Plug the cable out and in: the `max77705-usbc` interrupt counts and
  `status` follows at once.
- No `interrupt with nothing pending` line.

**Stop:**

- An interrupt storm: one CPU at 100 % in `irq/NN-s2mps25-irq`.
- `failed to set TX_MASK`.
- Keys dead.
- `-EPROBE_DEFER` loops of rtc.

If the PMIC interrupt misbehaves, repack with the daily DTB: the same
kernel without the interrupts behaves like `phone/daily`, plus the domain
and GPU fixes.

### S2: the first sleeps from the initramfs (safest for UFS data)

Boot the initramfs shell with the same kernel:

```sh
cd ~/omamobile-kernel
R0S_DTB=exynos2200-r0s-s2idle R0S_CMDLINE_EXTRA="no_console_suspend omamobile.initramfs" ./r0s-pack.sh out-s2idle
```

Then flash recovery only, or both images, as you do for the installer, and
boot it.

On the serial console (`/dev/ttyACM0`), type these. The modules may not be
there, so Volume Up is the wake:

```sh
cat /sys/power/mem_sleep; echo 1 > /sys/power/pm_print_times; echo 0 > /sys/power/pm_async
echo freezer  > /sys/power/pm_test; echo freeze > /sys/power/state; dmesg | tail -15
echo devices  > /sys/power/pm_test; echo freeze > /sys/power/state; dmesg | grep -E "PM:|ufs" | tail -30
echo platform > /sys/power/pm_test; echo freeze > /sys/power/state; dmesg | grep -E "PM:|ufs|pcie" | tail -40
echo none > /sys/power/pm_test; echo freeze > /sys/power/state   # then press Volume Up after ~20 s
cat /sys/power/pm_wakeup_irq /sys/power/suspend_stats/success /sys/power/suspend_stats/fail
dd if=/dev/sda36 of=/dev/null bs=1M count=256 iflag=direct && echo UFS-OK
```

The console drops in the devices and platform stages and in the real one;
reconnect it.

**Pass lines:**

- `PM: suspend entry (s2idle)`
- `Freezing user space processes completed`
- `suspend debug: Waiting for 5 second(s).`
- `PM: suspend of devices complete after`
- `PM: resume of devices complete after`
- for platform also `late`/`noirq suspend of devices complete` and
  `noirq resume of devices complete`
- for the real sleep: `PM: suspend-to-idle`, then
  `PM: resume from suspend-to-idle`, `PM: Triggering wakeup from IRQ <gpio-keys>`,
  `PM: suspend exit`
- UFS-OK after each stage
- `suspend_stats/fail` 0

**Stop:** the list in §5. Mind the UFS lines above all.

### S3: rootfs, pm_test only (Wi-Fi unloaded, GPU keep-on, camera idle)

Prepare the phone; announce that the screen goes off:

```sh
scp -i ~/.ssh/omamobile_ed25519 $T root@172.16.42.1:/root/s2idle.sh
$SSH 'touch /etc/omamobile/gpu-keep-on; systemctl stop neard 2>/dev/null; nmcli radio wifi off; modprobe -r ath11k_pci; lsmod | grep -c ath11k; sh /root/s2idle.sh prep; sync'
```

Then three runs, one at a time, reconnecting between them:

```sh
$SSH 'systemd-run --unit=s2i-a --collect sh /root/s2idle.sh run a-freezer freezer'
$SSH 'systemd-run --unit=s2i-b --collect sh /root/s2idle.sh run b-devices devices'
$SSH 'systemd-run --unit=s2i-c --collect sh /root/s2idle.sh run c-platform platform'
```

After each one: `$SSH 'cat /run/s2idle/latest.log; grep -h "system sleeps" /sys/kernel/debug/dri/*/amdgpu_xclipse_pm'`.

**Pass:**

- PASS, rc=0.
- The stage's pass lines as in S2.
- In `c-platform`, `exynos-pd` shows no `power off` line during the
  sleep. The genpd summary keeps hsi1, g3dcore, aud and csis `on`.
- The GPU still renders afterwards (the shell animates). `amdgpu_xclipse_pm`
  shows `system sleeps` incremented.
- USB SSH back within about 10 s.

**Stop:**

- the list in §5;
- `xclipse pm: N fences still pending` more than once;
- USB SSH not back within 60 s. With Wi-Fi unloaded there is no
  Tailscale, so light the screen with Power. If the screen stays dark,
  treat it as a hang.

### S4: rootfs, real sleeps

Same preparation as S3, attended.

1. **Volume Up wake.** Turn the screen off with Power first, wait until the
   panel is off, then:
   ```sh
   $SSH 'systemd-run --unit=s2i-d --collect sh /root/s2idle.sh run d-volup freeze key'
   ```
   After about 30 s, press **Volume Up** once.
2. **Power wake.** The same with `run e-power freeze key`, then press
   **Power** once. The screen should light to the lock/PIN pad
   (`omamobile-keys` gets KEY_POWER after the thaw).
3. **RTC wake** (no key, cable in):
   ```sh
   $SSH 'systemd-run --unit=s2i-f --collect sh /root/s2idle.sh run f-rtc freeze rtc:20'
   ```
4. **Plug wake.** Cable out, `run g-plug freeze key` from Tailscale or a
   detached `systemd-run` started before the unplug, wait 30 s, plug it in.
5. **Loop** (cable in, attended, about 10 min):
   ```sh
   $SSH 'systemd-run --unit=s2i-l --collect sh /root/s2idle.sh loop 20 20'
   ```

**Pass:**

- `PM: suspend-to-idle` / `PM: resume from suspend-to-idle`.
- `wake irq` names the source: `gpio-keys` for Volume Up, `s2mps25-irq`
  for Power and RTC, `max77705-usbc` for the plug.
- `rtc_delta` is about the sleep time, and `uptime_delta` is much smaller,
  because the tick is frozen.
- C2 `s2idle_usage` grows on every core.
- UFS reads OK (`dd ... iflag=direct` as in S2).
- USB SSH comes back.
- Loop: 20/20 PASS.
- Watch for early wakes, and count them (cheetah saw PMIC early wakes).

**Stop:** §5. Also stop if the phone doesn't wake from Power within 3
presses: then try Volume Up. If nothing works, treat it as a hang.

### S5: Wi-Fi across the sleep

1. `modprobe ath11k_pci`, connect, and check Wi-Fi works.
2. Run the platform stage: `run h-wifi-platform platform`. This exercises
   `suspend_late` power-down and `resume_early` firmware reload over the
   live link.
3. Then `run i-wifi-rtc freeze rtc:30` and `loop 10 30`.

**Pass:**

- No `ath11k ... failed`.
- `wlan0` reconnects within about 15 s (NetworkManager).
- Tailscale comes back.

**Fallback:** if the sleep aborts with `last_failed_dev 0000:01:00.0`, or
Wi-Fi doesn't return (`modprobe -r ath11k_pci && modprobe ath11k_pci`),
the sleep hook unloads Wi-Fi before every sleep (§7). That mirrors
cheetah's fallback.

### S6: GPU, audio and camera edges

- **Sleep with Hyprland rendering.** Start the sleep right after an
  animation; it should PASS or abort cleanly with "fences still pending".
- **Sleep with a camera streaming** (`cam -c 1 --capture` in another
  detached unit). Expect `gs201-csis ...: streaming: refusing the system
  sleep`, `suspend_stats/fail` +1 and no hang.
- **Sleep while audio plays.** The policy forbids it, but the kernel has
  to survive it. Expect PipeWire to resume playback. Check that WDMA isn't
  stuck: `aplay` still works.

### S7: numbers

- **Setup.** Cable out, Wi-Fi as decided in S5, screen off. Then
  `run j-long freeze rtc:600`.
- **What to compare.** `charge_counter` before and after (the battery
  line of `.before`/`.after`), against 10 min awake with the screen off
  (`current_avg` sampled every 10 s).
- **What to record.** Both mA figures, and the stock reference (91 %
  suspended, below about 25 mA).

### Clean-up after every session

```sh
$SSH 'sh /root/s2idle.sh done; modprobe ath11k_pci; systemctl start neard 2>/dev/null; nmcli radio wifi on; ls /var/log/s2idle/ | tail'
```

Remove `/etc/omamobile/gpu-keep-on` only if you want it gone; it was
already there by choice.

## 7. Userspace policy

**Today on the r0s:**

- **Screen off.** The power key (`omamobile-keys`, bound in Hyprland)
  locks and blanks. Omarchy's idle blanks after a timeout (shell idle;
  `idle.lock=0` was set on request, so it blanks without a lock).
  `r0s-dpms-panel.service` polls Hyprland every second and sends DCS
  `panel-off`/`panel-on`.
- **logind.** `HandlePowerKey=ignore` (the device package).
- **Suspend.** `omamobile-device-r0s` ships `sleep.conf.d/10-omamobile.conf`
  with `AllowSuspend=no`, so nothing can suspend through logind:
  - the menu's Suspend;
  - upower's critical action;
  - hypridle;
  - `omamobile-sleepd`.

  Only a raw `/sys/power/state` write gets through. Keep it that way until
  S4 and S5 pass on the kernel the phone runs.
- **`omamobile-sleepd`** (in `omamobile-shell`) exists and is off until
  `omarchy-toggle omamobile-sleep on`. Check on the phone:
  `pacman -Q omamobile-shell; systemctl --user status omamobile-sleepd`.

**What should trigger s2idle.** This is cheetah's policy
(`device/cheetah/SUSPEND-PLAN.md` §6), which fits a phone without a modem:

- **The trigger.** The screen off behind a **secure** lock for 30 s, with
  nothing holding it awake. Then `systemctl suspend`, so logind,
  inhibitors and the hook apply.
- **The power key.** Power turns the screen off, then `omamobile-sleepd now`
  runs, 2 s after secure.
- **Dark resumes.** A dark resume (RTC, plug, hall, Volume Up) sleeps again
  after a 5 s grace.
- **The lock.** `omamobile-sleepd` requires `omarchy-shell lock status` →
  `"secure":true`. **With `idle.lock=0` it will never sleep.** Either turn
  the lock back on (the PIN exists), or accept that the r0s sleeps only
  through the power-key path.

**Inhibitors (never sleep while any of these holds):**

- The screen is on, or Stay awake is on.
- An SSH session is open: USB and Wi-Fi drop in the sleep.
- A logind `--what=sleep --mode=block` inhibitor is held. There are no
  calls, because the r0s has no modem: drop the call watcher's case, and
  keep GNSS for later.
- A **RUNNING PipeWire sink** (media). Add a **RUNNING source** too:
  sleepd doesn't check recording yet, and the r0s SLIF capture must never
  be cut (WDMA stuck).
- The camera is in use. The kernel refuses anyway, but a refusal costs a
  failed sleep and a retry every 30 s. A libcamera app could take a block
  inhibitor.
- `omarchy update` (it has its own inhibitor).

**Pieces to add to `omamobile-device-r0s` once S4 and S5 pass:**

1. **`sleep.conf.d/10-omamobile.conf`.**
   - `AllowSuspend=yes`, `MemorySleepMode=s2idle`.
   - `AllowHibernation`, `AllowHybridSleep` and `AllowSuspendThenHibernate`
     stay `no`.
2. **A sleep hook, `/usr/lib/systemd/system-sleep/omamobile`**, modelled on
   cheetah's `omamobile-sleep`.
   - pre:
     - `systemctl stop neard` (or stop its polling);
     - unload `ath11k_pci` unless `/etc/omamobile/wifi-keep-across-sleep`
       exists and S5 passed;
     - record `suspend_stats/fail`.
   - post:
     - reload Wi-Fi if pre unloaded it;
     - start neard;
     - log `pm_wakeup_irq` by name;
     - on `last_failed_dev` = `0000:01:00.0`, fall back to unloading
       Wi-Fi for the rest of the boot.
3. **A udev rule or tmpfiles entry** to keep the hall sensors from waking
   the phone, if a cover isn't used:
   `echo disabled > /sys/devices/platform/gpio-keys-hall/power/wakeup`.
   Alternatively, let them wake and let sleepd sleep again.
4. **`r0s-dpms-panel`** must have sent `panel-off` before a sleep. sleepd's
   "screen off" test (all monitors DPMS off) covers it, because the panel
   service follows DPMS within 1 s. Use AFTER_OFF ≥ 5 s.
5. Keep **`gpu-keep-on`**. Real G3D power-off stays off until the 23:12
   reset is understood.

## 8. Risks

| Risk | Likelihood | Mitigation |
|---|---|---|
| UFS doesn't come back (link startup fails), I/O errors, ext4 goes read-only | medium for the first runs | S2 from the initramfs first; logs in RAM; `sync`; the stop list; sysrq s+u+b; fsck lessons in NOTES |
| A silent no-wake with C2 via `enter_s2idle` (zumapro saw about 1/300 on tegu) | unknown | Volume Up and Power first, then the loop. If it shows, retry with C2 disabled for the sleep (WFI, tick running, sleeps under 3 min) to separate it |
| The PMIC interrupt setup is wrong: a storm or dead keys | low/medium | The polling fallback, the storm guard, and the daily DTB without interrupts |
| The PMIC TX_MASK or INTnM writes change stock behaviour (stock writes the same at every boot) | low | Same values as the vendor's, except ADC kept masked |
| The MAX77705 INTSRC_MASK write masks the charger/FG sources the bootloader relied on | low (only interrupt routing; the charger keeps its settings) | Restored at module remove; the daily DTB doesn't take the line |
| ath11k firmware reload at resume fails | medium (stock -11 aborts too) | S5 separately; the hook fallback unloads Wi-Fi |
| GPU job in flight at sleep time | low | Quiesce with -EBUSY; keep-on |
| A sleep with the panel lit | policy | sleepd checks the screen; tests run with the screen off |
| NFC reset (9a lesson) | unknown on SN220 | Stop neard |
| A hall/cover wake loop | low | Disable its wakeup if it fires |
| s2idle saves much less than stock standby | high | Measure (S7); SYS_SLEEP is the real fix |

## 9. Build status

**Built on 2026-12-05 18:07, clean.** Pass 1 had stopped on a direct
`pm_wakeup.h` include. That was fixed by squashing it into the commits,
and the GPU pass 2 then rebuilt everything with no errors and no warnings
in the files touched.

- **Branch:** `pm/s2idle`, head `86cddb66f`, 7 commits on `phone/daily`
  `586602acc`.
- **Release:** `7.3.0-rc6-omamobile-push1-g86cddb66fa85`.
- **Files:**
  - `~/omamobile-kernel/out-s2idle/arch/arm64/boot/Image`;
  - `.../dts/exynos/exynos2200-r0s-s2idle.dtb`, with the PMIC interrupt
    `<0x00 0x25 0x04 0x00>` (4-cell GIC);
  - `~/omamobile-kernel/out-s2idle/modules-7.3.0-rc6-omamobile-push1-g86cddb66fa85.tar.zst`
    (1871 modules).
- **Not done yet:** images not packed (the pack scripts build uniLoader:
  left to the main session); nothing flashed; nothing run on the phone.

## 10. S3 c-platform hang (2026-12-06): analysis and next runs

**What happened.** The run was on `camera/af` `4b95eef0d269`, with the
`exynos2200-r0s-camera-af` DTB (which includes the s2idle wake sources),
the modem service off and `ath11k_pci` unloaded. The freezer and devices
stages passed. The platform stage never came back:

- USB vanished from the laptop for good;
- the screen showed the lock screen, with touch and keys dead;
- pstore was empty after Power+Vol- (the journal was in /run).

### 10.1 What `pm_test=platform` adds over `devices`

`devices` stops after the `.suspend` phase. `platform` additionally runs
these (`kernel/power/suspend.c`, `suspend_enter()`, then the
`TEST_PLATFORM` 5 s mdelay):

- **`dpm_suspend_late`**: runtime PM is disabled for every device.
  - Late callbacks: samsung pinctrl save (`SET_LATE_SYSTEM_SLEEP_PM_OPS`),
    ath11k (unloaded), and `s2mps25-acpm-keys`, which arms GIC SPI 37
    for wake. GICv3 has `IRQCHIP_SKIP_SET_WAKE`, so arming is a flag.
- **`dpm_suspend_noirq`**:
  - cpuidle paused;
  - wake IRQs armed (the I2C core does it for max77705-usbc's gpa0-0;
    the EINT wake only records a mask bit);
  - `suspend_device_irqs()`;
  - the noirq callbacks: i2c-exynos5, exynos-usi, the CP driver
    (`allow_sleep` off: returns 0), genpd and **PCI**.
- **genpd noirq**: every Exynos 2200 domain refuses power-off (the
  `sleep_off_allowed` notifier), `_genpd_power_off()` notifies
  PRE_OFF then ON, and nothing changes. At resume `genpd_sync_power_on()`
  sees the domain on and returns. No register is touched. Not a suspect.
- **s2idle platform ops**: none on arm64 (no `s2idle_ops`; PSCI registers
  none). Not a suspect.
- **PMIC / max77705 wake IRQs**: arming is bookkeeping. A pending level
  interrupt during the 5 s would only mark a wakeup. At resume, their
  threads run after `resume_device_irqs()`, which comes after the I2C
  and USI noirq resumes. ACPM is polled. Low.
- **PCI noirq: the prime suspect.**
  - `pci_bridge_d3_possible()` returns true for every PCIe root port on
    a non-x86 kernel, so the root port 0000:00:00.0 (portdrv,
    `bridge_d3` = 1) is power-manageable.
  - The Wi-Fi function is driverless (ath11k unloaded). The `!pm` branch
    of `pci_pm_suspend_noirq()` skips the "child in D0 → parent
    skip_bus_pm" logic, so `pci_prepare_to_sleep()` puts **the root port
    into D3hot under an endpoint still in D0**. The endpoint's firmware
    had also crashed (RDDM) at `modprobe -r`.
  - At resume_noirq, the core powers the root port up and reads the
    endpoint's PMCSR and config space through the iATU.
  - `pcie-gs201` has no PME_Turn_Off or L2 handling (the vendor driver
    does its own suspend_noirq and never lets the core do this). A D3hot
    root port on this wrapper, or the config access over a link that
    left L0, hanging the AXI master fits the symptoms exactly:
    - the CPU running the suspend stops inside a noirq PCI callback;
    - userspace is still frozen, so there are no input events and no new
      frame;
    - the panel keeps scanning the last frame. The "lock screen on
      Power" was most likely that frame: pm_test never blanks the panel;
    - dwc3 was already suspended in the devices phase, so USB never
      returns.

  Only the platform stage reaches this code, which is why freezer and
  devices passed.
- **Camera modules, ak7375, amdgpu, CSIS**: all their callbacks are in the
  `.suspend` phase (sensor and AF `pm_runtime_force_suspend`, the CSIS
  streaming check, the GPU quiesce), which `devices` already passed.
  Their domains are refused in noirq. Low for this hang.
- **Why pstore was empty.**
  - Neither lockup detector is built (`# CONFIG_SOFTLOCKUP_DETECTOR`,
    `# CONFIG_HARDLOCKUP_DETECTOR`), so a stuck CPU never panics and no
    dmesg record is written (`max-reason = 2`: oops and panic only).
  - The console record lives in RAM only. It needs the RAM kept across
    the reset *and* the bootloader leaving it alone, and ours sits on
    stock's debug-snapshot `log_kernel` (0xfd010000, inside sboot's
    `dss` area: header at 0xfd000000, `last_kmsg = 1`). sboot very
    likely rewrites or clears it at every boot. That would explain why
    no record has ever survived any reset, SBFES ones included
    (NOTES.md).
  - `console=ramoops` is not needed: `PSTORE_CONSOLE` registers itself.

### 10.2 Fix on `pm/s2idle-pcie` (from `camera/af` `bfc7e3c24`)

- **The commit.** `PCI: gs201: keep the Exynos 2200 root port out of D3hot`.
  After enumeration, the root port gets `PCI_DEV_FLAGS_NO_D3` and
  `bridge_d3 = 0`, so neither system sleep nor runtime PM moves it out of
  D0. The link stays up through s2idle, as HSI1 does. `pcie_gs201.root_port_d3=1`
  restores the old behaviour.
- **No rebuild needed for the A/B.** The kernel parameter
  **`pcie_port_pm=off`** has the same effect (`pci_bridge_d3_disable`) on
  the kernel already on the phone.
- **Build.** Worktree `~/omamobile-kernel/wt/pm-s2idle-pcie`, out
  `~/omamobile-kernel/out-s2idle-pcie`.
- **Lockup detectors.** `device/r0s/kernel.config` now adds
  `SOFTLOCKUP_DETECTOR`, `HARDLOCKUP_DETECTOR` (buddy) and
  `DETECT_HUNG_TASK`. By default they only warn; on a test image, add
  `softlockup_panic=1 nmi_watchdog=panic` so a stuck CPU panics. That
  writes a dmesg record and reboots via `panic=10`. A backup of the old
  fragment is in the session scratchpad.

### 10.3 Next run A: the same kernel, `pcie_port_pm=off` (rootfs, attended)

This is the cheapest A/B: it changes one switch on the kernel that hung.
Blacklisting ath11k avoids the RDDM crash of `modprobe -r`; the endpoint
then stays untouched in D0.

```sh
cd ~/omamobile-kernel
O=out-af   # release 7.3.0-rc6-omamobile-push1-g4b95eef0d269-dirty, the kernel that hung
R0S_DTB=exynos2200-r0s-camera-af R0S_CMDLINE_EXTRA="pcie_port_pm=off modprobe.blacklist=ath11k_pci no_console_suspend" ./r0s-pack.sh $O
R0S_DTB=exynos2200-r0s-camera-af R0S_CMDLINE_EXTRA="pcie_port_pm=off modprobe.blacklist=ath11k_pci no_console_suspend" ./r0s-pack-boot.sh $O
./r0s-cycle.sh $O
$SSH 'cat /proc/cmdline | tr " " "\n" | grep -E "pcie_port_pm|blacklist"; cat /sys/bus/pci/devices/0000:00:00.0/power_state 2>/dev/null; lsmod | grep -c ath11k'
$SSH 'touch /etc/omamobile/gpu-keep-on; systemctl stop neard r0s-modem 2>/dev/null; sh /root/s2idle.sh prep; sync'
$SSH 'systemd-run --unit=s2i-c2 --collect sh /root/s2idle.sh run c2-platform platform'
# reconnect after ~20 s
$SSH 'cat /run/s2idle/latest.log; grep -E "pcieport|0000:0[01]:00.0" /run/s2idle/c2-platform-*.dmesg | tail'
```

- **Pass:** PASS, with USB SSH back within about 20 s. The pcieport
  lines in the `.dmesg` show `returned 0` for suspend_noirq and
  resume_noirq. **PCIe is then confirmed.** Go on with the
  `pm/s2idle-pcie` kernel (no extra parameter) and S3 c-platform, then S4.
- **Hang again:** go to run B.

### 10.4 Run B: live from the initramfs, the log on the panel

USB can't show this hang: dwc3 is suspended before the platform phase and
never comes back. The panel can. In the initramfs, fbcon is on screen
(no compositor), so with `no_console_suspend ignore_loglevel` every
`pm_print_times` line is drawn as it happens, and the last line names
the callback that hangs. **Photograph the screen** when it stops. The
serial console (/dev/ttyACM0) only types the commands.

```sh
cd ~/omamobile-kernel
O=out-s2idle-pcie   # or out-af to reproduce the hang first
DTB=exynos2200-r0s-camera-af
R0S_DTB=$DTB R0S_CMDLINE_EXTRA="omamobile.initramfs no_console_suspend ignore_loglevel loglevel=8 softlockup_panic=1 nmi_watchdog=panic fbcon=font:VGA8x8" ./r0s-pack.sh $O
# flash recovery (or both) and boot it as the installer images are booted; then:
sudo picocom -b 115200 /dev/ttyACM0
```

On the serial shell:

```sh
cat /proc/cmdline; uname -r
# Modules come from the real root, mounted READ-ONLY without journal replay:
mkdir -p /mnt; mount -o ro,noload /dev/sda36 /mnt
for d in proc sys dev; do mount --bind /$d /mnt/$d; done
M="chroot /mnt modprobe"
# the same set the phone autoloads, minus Wi-Fi; bisect by adding groups here
$M exynos_mailbox; $M acpm_protocol; $M exynos_usi; $M s2mps25_acpm_keys; $M rtc_s2mps25_acpm; $M max17042_battery; $M max77705_usbc
$M phy_exynos2200_pcie; $M pcie_gs201                          # group P (PCIe host, Wi-Fi function driverless)
ls /sys/bus/pci/devices/; cat /sys/bus/pci/devices/0000:00:00.0/power_state
echo 1 > /sys/power/pm_print_times; echo 1 > /sys/power/pm_debug_messages; echo 0 > /sys/power/pm_async
sync
echo platform > /sys/power/pm_test; echo freeze > /sys/power/state
# serial drops; watch the panel. If it comes back within ~15 s:
echo none > /sys/power/pm_test; dmesg | grep -E "PM:|pcieport|returned -|error" | tail -30
dd if=/dev/sda36 of=/dev/null bs=1M count=128 iflag=direct && echo UFS-OK
```

- **Pass:** `PM: noirq resume of devices complete`, the serial shell back,
  and UFS-OK.
- **Then the real sleep:** `echo none > /sys/power/pm_test; echo freeze > /sys/power/state`,
  woken by Volume Up or Power. Use rtcwake once the RTC module is in:
  `rtcwake -m freeze -s 20`.
- **Clean up** after each run: `umount -R /mnt` before rebooting.

### 10.5 Bisection order (one change per run)

Each step is one `pm_test=platform` run. Stop at the first pass and keep
the last change as the culprit.

1. **PCIe root port D3:** `pcie_port_pm=off` on the old kernel, or the
   `pm/s2idle-pcie` kernel. If it passes, done.
2. **PCIe host absent.** In the initramfs, skip group P. On the rootfs
   with `modprobe.blacklist=ath11k_pci,pcie_gs201,phy_exynos2200_pcie`,
   the host never binds and HSI1 isn't touched. Don't `modprobe -r
   pcie_gs201` at runtime: removal runs the HSI1 power-off and S2MPU path
   while live.
3. **Wake-source drivers.** Boot the `exynos2200-r0s-camera-c5-hvc-usbhost`
   DTB (no PMIC or max77705 interrupts), or at runtime:
   `echo disabled > /sys/bus/platform/devices/*keys*/power/wakeup` and
   `echo disabled > /sys/bus/i2c/devices/*-0025/power/wakeup`.
4. **Camera stack.** `modprobe.blacklist=gs201_csis,imx374,s5k3k1,s5k2la,s5kgn3,ak7375,phy_gs201_mipi_dcphy_rx`,
   or keep `omamobile-r0s-camera-test.conf` in place. Their callbacks are
   in the devices phase, so this is unlikely to matter.
5. **CP / GNSS.** `modprobe.blacklist=exynos2200_cp,exynos2200_gnss`.
6. **Audio.** `modprobe.blacklist=snd_soc_abox_lite,snd_soc_exynos2200_slif`
   (whatever `lsmod` names them).
7. **GPU.** `touch /etc/omamobile/gpu-off` (amdgpu not loaded).
8. **Panel tools.** Stop `r0s-dpms-panel.service` (the backlight driver has
   no PM ops, so this is unlikely).

### 10.6 Making pstore useful

- **Test retention first**, no sleep involved:

  ```sh
  $SSH 'echo "pstore-probe $(date +%s)" > /dev/pmsg0; sync; systemctl reboot'
  # after boot:
  $SSH 'ls -la /sys/fs/pstore/; cat /sys/fs/pstore/pmsg-ramoops-0 2>/dev/null'
  ```

  - Empty after a clean reboot: sboot clears or reuses 0xfd010000 (stock's
    `log_kernel`). Move ramoops: edit the `ramoops` node in
    `exynos2200-r0s.dts` to a range sboot doesn't own. Candidates, each
    one test: stock's `log_first` (0xfeb10000, 2 MiB) or `log_s2d`
    (0xfd610000), both inside our `debug-snapshot@fd210000` no-map
    region. ramoops falls back to ioremap there. Note it overlaps, so
    shrink `debug-snapshot` accordingly. Repeat the probe.
  - Present after a clean reboot: try a forced Power+Vol- reset next. If
    the record is then gone, that reset doesn't keep DRAM, and only
    a panic (a warm PSCI reset via `panic=10`) leaves a record. That is
    why the lockup detectors and `softlockup_panic=1 nmi_watchdog=panic`
    matter.
- **Keep a hang's log in pstore:** on the test image,
  `softlockup_panic=1 nmi_watchdog=panic` (lockup to panic to dmesg
  record), and let the phone reboot by itself (`panic=10`) instead of
  forcing it.

### 10.7 Build of the fix (2026-12-06 16:42)

`pm/s2idle-pcie` head `610296240` built clean: 0 errors, no warning in
`pcie-gs201`.

- **Release:** `7.3.0-rc6-omamobile-push1-g610296240ffd`, lockup
  detectors on.
- **Out dir:** `~/omamobile-kernel/out-s2idle-pcie`, with
  `exynos2200-r0s-camera-af.dtb` and
  `modules-7.3.0-rc6-omamobile-push1-g610296240ffd.tar.zst`.
- **Install:** the module install line from S1, with
  `O=$HOME/omamobile-kernel/out-s2idle-pcie`. Then pack with
  `R0S_DTB=exynos2200-r0s-camera-af`.

## 11. Second c-platform hang (2026-12-08), with the root port kept in D0

**What happened.** The run was on `camera/50mp-clean` `2e943cfd0d57`
(contains `610296240`; `root_port_d3=N`), with the `camera-af` DTB, the
modem off, `ath11k_pci` removed (`modprobe -r`, firmware RDDM again),
camera/audio/amdgpu loaded and gpu-keep-on. b-devices passed;
c-platform didn't come back. So root-port D3 was not the only cause.
**From here on: visibility first, then bisection.**

That kernel already has the soft/hard lockup and hung-task detectors
(`out-50mp-clean/.config`), so no rebuild is needed:

- **The panics are runtime sysctls, armed only for the test.** `s2idle.sh
  prep` sets `kernel.softlockup_panic`, `hardlockup_panic`,
  `hung_task_panic` (timeout 30 s) and `panic_on_oops`; `done` restores
  them. They are not on the command line, so a slow probe at boot can't
  panic-loop the phone. `panic=10` is already in the bootargs.
- **Only ramoops moves,** which is a DTB-only change.
- **The console log needs `no_console_suspend`.** Without it,
  `suspend_console()` stops every console, the pstore console included,
  at "Suspending console(s)", before the late and noirq phases.

### 11.1 ramoops moved (DTB only), branch `pm/s2idle-diag`

`pm/s2idle-diag` (from `camera/50mp-clean` `2e943cfd0`, worktree
`~/omamobile-kernel/wt/pm-s2idle-diag`) commit `8ec1e482c` adds two
boards. In both, the old range at 0xfd010000 stays reserved no-map:

| DTB | ramoops | Why |
|---|---|---|
| `exynos2200-r0s-camera-af-pstore-hi` | **0x9fde00000**, 2 MiB: the top of DRAM bank 2, outside every stock reservation | first choice: sboot has no reason to touch it |
| `exynos2200-r0s-camera-af-pstore-s2d` | 0xfd610000, 2 MiB: the start of stock's `log_s2d` (scan-to-DRAM, written only when a scan dump is taken); debug-snapshot split around it | fallback |

- **pmsg is added** (`pmsg-size = 0x10000`), so `/dev/pmsg0` exists.
- **No kernel rebuild.** I compiled both DTBs with cpp+dtc from the branch.
  The plain `camera-af` built the same way is identical to the kernel's
  own DTB, `__symbols__` aside. I copied them into
  **`~/omamobile-kernel/out-50mp-clean/arch/arm64/boot/dts/exynos/`**,
  next to the existing DTBs (nothing there was overwritten). So they pack
  with the kernel and modules already on the phone (`g2e943cfd0d57`).

### 11.2 Run P: pstore probe, no sleep

Two quick boots, with no hang involved.

```sh
cd ~/omamobile-kernel
O=out-50mp-clean
EXTRA="no_console_suspend modprobe.blacklist=ath11k_pci,ath11k"
R0S_DTB=exynos2200-r0s-camera-af-pstore-hi R0S_CMDLINE_EXTRA="$EXTRA" ./r0s-pack.sh $O
R0S_DTB=exynos2200-r0s-camera-af-pstore-hi R0S_CMDLINE_EXTRA="$EXTRA" ./r0s-pack-boot.sh $O
./r0s-cycle.sh $O
```

**P1: does the region keep data over a clean reboot?**

```sh
$SSH 'dmesg | grep -iE "ramoops|pstore"; ls /dev/pmsg0 /sys/fs/pstore/; tr " " "\n" < /proc/cmdline | grep -E "panic|console_suspend|blacklist"'
$SSH 'echo "pmsg-probe-$(date +%s)" > /dev/pmsg0; echo "kmsg-probe-$(date +%s)" > /dev/kmsg; sync; systemctl reboot'
# after it is back:
$SSH 'ls -la /sys/fs/pstore/; cat /sys/fs/pstore/pmsg-ramoops-0; grep -a kmsg-probe /sys/fs/pstore/console-ramoops-0 | tail -1'
```

- **Pass:** dmesg shows `ramoops: using 0x200000@0x9fde00000` (or similar)
  and `pstore: Registered ramoops`. After the reboot, `pmsg-ramoops-0`
  holds the pmsg-probe line, and `console-ramoops-0` holds the
  kmsg-probe line.
- **Empty:** repeat P with `exynos2200-r0s-camera-af-pstore-s2d`.

**P2: does a panic reboot by itself and leave a dmesg record?** This
mirrors what a lockup will do.

```sh
$SSH 'sync; echo 1 > /proc/sys/kernel/sysrq; sleep 1; echo c > /proc/sysrq-trigger'
# the phone panics, waits panic=10 s, restarts on its own (no buttons)
$SSH 'ls -la /sys/fs/pstore/; head -30 /sys/fs/pstore/dmesg-ramoops-0'
```

- **Pass:** `dmesg-ramoops-0` shows `sysrq: Trigger a crash` and
  `Kernel panic`, and the phone came back without a button press.
- **Clear the records** before each real run so old ones don't confuse:
  `rm /sys/fs/pstore/*`.

**Optional P3:** run P1 again, but reset with Power+Vol- instead of
`systemctl reboot`. If the probe is then gone, a forced reset doesn't
keep DRAM, and only P2-style self-restarts leave logs. That is fine with
the panic parameters.

### 11.3 Run C: the c-platform stage again, now recorded

The same boot as P, with the `pstore-hi` DTB, `$EXTRA` and Wi-Fi
blacklisted, so no RDDM:

```sh
scp -i ~/.ssh/omamobile_ed25519 ~/dev/jellespijker/phone/omamobile/device/r0s/tests/s2idle.sh root@172.16.42.1:/root/s2idle.sh
$SSH 'rm -f /sys/fs/pstore/*; touch /etc/omamobile/gpu-keep-on; systemctl stop neard r0s-modem 2>/dev/null; sh /root/s2idle.sh prep; sync'
$SSH 'systemd-run --unit=s2i-c3 --collect sh /root/s2idle.sh run c3-platform platform'
```

`prep` now sets the console loglevel to 8, arms the panics (above) and
warns if `no_console_suspend` is missing. Run `s2idle.sh done` after a
successful run to disarm them.

**Wait 3 minutes before touching the buttons.** With the lockup and
hung-task panics:

- a CPU stuck with interrupts off is caught by the buddy detector in
  about 10 s;
- a spinning CPU by the soft-lockup detector in about 20 s;
- a blocked suspend task by the hung-task detector in 30 s.

Then a panic, a dmesg record and a restart 10 s later. If it is still
dark after 3 minutes, it is a whole-interconnect hang that even the
panic CPU can't get through. Reset by hand; the console record may still
have the lines if P3 passed.

**After it is back:**

```sh
$SSH 'ls -la /sys/fs/pstore/; for f in /sys/fs/pstore/dmesg-ramoops-*; do echo "== $f"; grep -aE "lockup|hung|panic|Call trace|pc :|lr :|calling|returned" $f | tail -40; done'
$SSH 'grep -aE "PM:|calling|returned|suspend debug" /sys/fs/pstore/console-ramoops-0 | tail -40'
```

- **With `pm_async=0` and `pm_print_times`,** the last `calling <device>+`
  line without a matching `returned` names the device. The panic
  backtrace, if any, names the function.
- **Copy the records to the laptop:**
  `scp -i ~/.ssh/omamobile_ed25519 'root@172.16.42.1:/sys/fs/pstore/*' ~/android/reference/r0s-suspend/`.

### 11.4 What runs only in `platform` (late + noirq), on this kernel

Found by scanning the source for `LATE_`/`NOIRQ_SYSTEM_SLEEP_PM_OPS` and
`.suspend_late`/`_noirq`/`.resume_early`/`_noirq`. The list keeps the
objects built in `out-50mp-clean` whose compatible is in the `camera-af`
DTB, plus the framework steps:

| What | Where | Phase | Can be left out? |
|---|---|---|---|
| `dpm_noirq_begin`: `cpuidle_pause()` (C2 off, WFI only), wake IRQ arming (max77705-usbc's `dev_pm_set_wake_irq` from the I2C core), `suspend_device_irqs()` | core | noirq | no |
| **PCI**: root port (portdrv) and the Wi-Fi function: `pci_save_state`; at resume `pci_restore_state` (LNKCTL/ASPM/L1SS/LTR written back), power-up check | pci core | noirq | **yes: blacklist `pcie_gs201`** (run B1) |
| **genpd** noirq for every device in an Exynos 2200 domain: power-off refused, nothing written | pmdomain | noirq | no (but inert) |
| `pinctrl-samsung`: saves and restores CON/DAT/PUD/DRV of every bank of all 10 controllers, EINT con/filter/mask; `exynos_set_wakeup` (no retention: a warning) | built in | late | no |
| `i2c-exynos5`: marks adapters suspended; resume re-inits each HSI2C | built in | noirq | no |
| `exynos-usi`: resume rewrites the USI mode (sysreg) and releases USI_CON reset for every USI | built in | resume_noirq | no |
| `clk-exynos2200` CMU_AUD: `pm_runtime_force_suspend`: saves CMU regs, writes suspend values, gates its clock (skipped if already runtime-suspended) | built in | noirq | indirectly: audio blacklisted (run B5) |
| `exynos-pmu`: a flag only (s2idle keeps the CPU hint) | built in | noirq | inert |
| `samsung_tty` (gs101-uart compatible: the BT UART) | built in | noirq | inert unless the port is open |
| `exynos2200-cp`: returns 0 unless `allow_sleep` | module | noirq | blacklist `exynos2200_cp` (run B4) |
| `s2mps25-acpm-keys`: `enable_irq_wake(GIC SPI 37)` (GICv3: a flag) | module | late | blacklist (run B2) |
| the `TEST_PLATFORM` 5 s `mdelay` with device IRQs off | core | — | no |

**Nothing in amdgpu, the cameras, ak7375, CSIS, abox or SLIF runs late or
noirq.** They can still matter indirectly: their domains, a clock they
hold, or an interrupt they need during the 5 s.

**Storms can't hang noirq.** After `suspend_device_irqs()`, a non-wake
IRQ is masked on its first fire. A wake-armed one (SPI 37, gpa0-0,
gpio-keys) only records a wakeup and is masked. So a PMIC IRQ storm
can't spin a CPU there. To take the wake paths out for one run anyway,
use either option (there are no module parameters for this):

- runtime, after boot: `for w in /sys/bus/platform/drivers/s2mps25-acpm-keys/*/power/wakeup /sys/bus/i2c/drivers/max77705-usbc/*/power/wakeup; do echo disabled > $w; done`;
- or the whole drivers, on the command line:
  `modprobe.blacklist=s2mps25_acpm_keys,rtc_s2mps25_acpm,max77705_usbc`.
  The power key stays dead for that boot (Volume Up still works), and USB
  stays in device mode.

### 11.5 Bisection: one run per boot, cheapest first

Only if run C's pstore doesn't name the device. Each line is an extra
`R0S_CMDLINE_EXTRA` on top of `$EXTRA`, or a step before `prep`. Repack,
cycle, then do run C's commands.

| Run | Change | Leaves out |
|---|---|---|
| B1 | `modprobe.blacklist=ath11k_pci,ath11k,pcie_gs201,phy_exynos2200_pcie,pci_pwrctrl_pwrseq,pwrseq_qcom_wcn` | the whole PCIe host and HSI1 path (no PCI devices at all) |
| B2 | B1 + `s2mps25_acpm_keys,rtc_s2mps25_acpm,max77705_usbc` in the blacklist | the new wake IRQs (PMIC TX_MASK, gpa0-0) |
| B3 | B2 + the camera modules (`gs201_csis,imx374,s5k3k1,s5k2la,s5kgn1,s5kgn3,ak7375,at24,phy_gs201_mipi_dcphy_rx`) | the camera stack, CSIS/ALLCSIS/NOCL1C users |
| B4 | B3 + `exynos2200_cp,exynos2200_gnss` | modem and GNSS |
| B5 | B4 + `snd_soc_abox_lite,snd_soc_abox_lite_tone,snd_soc_exynos2200_slif,snd_soc_cs35l41_spi,snd_soc_cs35l41` (check `lsmod` for others) | ABOX, SLIF, amps, CMU_AUD users |
| B6 | B5 + `touch /etc/omamobile/gpu-off` before reboot | amdgpu |
| B7 | the initramfs (section 10.4 commands, no modules loaded) | everything but the built-in core |

- **Pass on Bn:** the culprit is in the group Bn added. Go back to B(n-1)
  and leave out half of that group.
- **B7 still hangs:** it's the built-in core: pinctrl, HSI2C, USI,
  CMU_AUD, genpd, cpuidle pause. The next step is a kernel with
  instrumented callbacks; ask me.

Get the exact module list from the phone for B3 and B5:
`$SSH 'lsmod | sort'` (or I can do it if you give me the list).

### 11.6 If B1 passes (PCIe is it after all)

With the root port in D0, what's left is the PCI core's noirq save and
restore on a host whose Wi-Fi endpoint firmware is in RDDM (or blank,
with ath11k blacklisted from boot). The next kernel step would be
`pci_dev->skip_bus_pm`/`dev_pm_skip_suspend` for both functions, or
proper `dw_pcie_suspend_noirq` handling. Run C's pstore log will say
which.

## 12. Bisection results and the diagnostic kernel (2026-12-08)

**Results (coordinator).** All on `g2e943cfd0d57`, `pm_test=platform`,
CP off, ath11k blacklisted, panics armed by `prep`:

- **pstore is a dead end.** P1 failed at both 0x9fde00000 and
  0xfd610000: ramoops registered, but a clean `systemctl reboot` keeps
  no DRAM content.
- **Every hang now panics and reboots after 60-70 s.**
- **VT2 (fbcon) showed "nothing special".**
- **r1-r4 left out:**
  - the cameras (r3: none loaded);
  - audio, NFC, the light and proximity sensors;
  - `pcie_gs201`, `exynos2200_cpupm`, haptics, touch;
  - `s2mps25_acpm_keys`, amdgpu, `max77705_usbc`.

  All four runs still hung.

**Reading the timing.** 60-70 s from the hang to the reboot is the
**hung-task** detector, not a lockup:

- a hung task: 30 s timeout plus up to one more 30 s scan, then
  `panic=10`;
- a soft lockup would panic after about 20 s, a hard lockup after about
  10 s.

So the task doing the suspend is most likely **asleep (D state)**,
blocked on something that never comes. It is not spinning on a dead bus.
Typical shapes:

- `suspend_device_irqs()` → `synchronize_irq()` waiting for a threaded
  IRQ handler that never finishes;
- a late or noirq callback waiting on a mutex or completion whose owner
  is frozen, or whose interrupt is now off. For example
  `i2c_mark_adapter_suspended()` takes the adapter lock while a transfer
  holds it.

The hung-task report prints that task's stack. We have just never seen
it:

- **VT2 showed nothing:** fbcon on simpledrm draws through a deferred
  damage worker, which can't run once `panic()` has stopped the other
  CPUs. The report printed right before the panic never reached the
  panel.
- **pstore lost it:** DRAM isn't kept across the reboot.

**Not excluded yet:** `exynos2200_cp` and `exynos2200_gnss` (bound even
with the modem service off; neither was blocked in r1-r4),
`s2mps25_acpm_regulator`, `gpio_s2mps26_acpm`, `clk_acpm`/`sec_acpm`,
the built-in late/noirq set (§11.4), and the IRQ synchronisation itself.

### 12.1 Run D0: no build, the report on the panel

The kernel already on the phone is enough. Let the detectors **report
without panicking**: the system stays up, the fbcon worker runs, and the
hung-task report (with the blocked task's stack and every CPU's
backtrace) is drawn on the VT.

```sh
# phone booted as in §11.3 (camera-af DTB, $EXTRA incl. no_console_suspend),
# then on the phone:
chvt 2                                   # or Ctrl+Alt+F2 if a keyboard is attached
sh /root/s2idle.sh done 2>/dev/null; rm -f /run/s2idle/sysctl.saved
PANICS=0 PANIC_TIMEOUT=0 sh /root/s2idle.sh prep
setterm -blank 0 -powerdown 0 </dev/tty2 >/dev/tty2 2>&1
systemd-run --unit=s2i-d0 --collect sh /root/s2idle.sh run d0-platform platform
```

With the screen on VT2:

- after about 30-60 s, `INFO: task <name>:<pid> blocked for more than
  30 seconds` appears with a call trace;
- with `hung_task_all_cpu_backtrace`, the other CPUs' traces follow.

Photograph the whole screen (it scrolls; take several), then reset by
hand. Look for the suspend task (`systemd-sleep`, `sh` or `rtcwake`) and
its frames, e.g. `synchronize_irq`, `i2c_mark_adapter_suspended`,
`mutex_lock`, `wait_for_completion`, `dpm_run_callback` → `<driver
callback>`.

For a smaller font (more lines), add `fbcon=font:VGA8x8` to `$EXTRA`
when packing. `CONFIG_FONT_8x8=y` is built in.

### 12.2 Diagnostic kernel `pm/s2idle-diag`

Branch from `camera/50mp-clean` `2e943cfd0`, worktree
`~/omamobile-kernel/wt/pm-s2idle-diag`, out
`~/omamobile-kernel/out-s2idle-diag` (build result at the end of this
section).

| Commit | What |
|---|---|
| `8ec1e482c` | the two ramoops DTBs (§11.1; moot now) |
| `ef1e29c9b` | STK33915: VSYNC sync and on-demand LED (§12.4) |
| `78846daa1` | **`pm_crumb=`**: PM breadcrumbs in a register that survives the reset (below) |

The r0s config fragment now also enables **`CONFIG_DRM_PANIC`** with
**`DRM_PANIC_SCREEN="kmsg"`**. simpledrm supports it
(`drm_sysfb_plane_helper_get_scanout_buffer`), so a panic draws the last
kmsg lines straight onto the scanout buffer. That works whatever is on
the screen, Hyprland included, and doesn't depend on any worker. With
`PANIC_TIMEOUT=0` it stays up until reset; with 10 s there is time for a
photo.

**`pm_crumb=` breadcrumbs.**

- **What gets written.** Before and after every device PM callback run
  through `dpm_run_callback()` (all phases, genpd's included), and around
  `suspend_device_irqs()`, `resume_device_irqs()`, the `TEST_PLATFORM`
  delay and `s2idle_loop()`, the kernel writes one 32-bit word to the
  physical register named by `pm_crumb=` and reads it back.
- **The word.** `code << 24 | (zlib CRC-32 of dev_name() & 0xffffff)`.
  The codes are in the commit and in `tests/pm-crumb.sh`. A low nibble
  of 1 means **stuck inside** that device's callback; 0x72 means stuck in
  `suspend_device_irqs()`.
- **At boot.** The value left behind is logged (`PM: crumb register
  ...: last value ...`), kept in `/sys/module/pm/parameters/crumb_last`,
  and the register is cleared.
- **Without the parameter,** nothing happens.

**Which register.** It has to survive the reset the panic ends in
(`emergency_restart`: PMU SWRESET, the same reset as `systemctl reboot`,
which keeps `reboot-mode` in PMU 0x80c, so the INFORM block is retained
by design). Stock's sboot owns INFORM 0x80c (our reboot mode) and 0x810
(stock's reboot command and debug-snapshot scratch bit). Find a spare
one:

```sh
scp -i ~/.ssh/omamobile_ed25519 ~/dev/jellespijker/phone/omamobile/device/r0s/tests/pm-crumb.sh root@172.16.42.1:/root/
$SSH 'bash /root/pm-crumb.sh read'                       # note which offsets read 0
$SSH 'bash /root/pm-crumb.sh mark 0x800 0x804 0x808 0x814 0x818 0x81c; sync; systemctl reboot'
# after it is back:
$SSH 'bash /root/pm-crumb.sh check 0x800 0x804 0x808 0x814 0x818 0x81c; bash /root/pm-crumb.sh read'
```

- **Pick** the first offset that reads `KEPT`. The script refuses
  0x80c/0x810 and any register that isn't 0 before marking.
- **Risk:** sboot might act on an unknown value in an INFORM register
  (an upload/ramdump flag). The marks are `0xC0DE00xx`, which match no
  known magic. If the phone boots into upload or download mode instead,
  leave it with Power+Vol- and drop that offset.
- **Clean up** after the check: write 0 back with
  `bash /root/pm-crumb.sh` (the `devmem` helper), or let the diagnostic
  kernel clear it at boot.

### 12.3 Run D1: the diagnostic kernel (once D0 or the probe calls for it)

```sh
cd ~/omamobile-kernel
O=out-s2idle-diag; REL=$(cat $O/include/config/kernel.release)
CRUMB=0x15860814          # the KEPT offset from the probe, PMU base 0x15860000 + offset
EXTRA="no_console_suspend modprobe.blacklist=ath11k_pci,ath11k pm_crumb=$CRUMB"
R0S_DTB=exynos2200-r0s-camera-af R0S_CMDLINE_EXTRA="$EXTRA" ./r0s-pack.sh $O
R0S_DTB=exynos2200-r0s-camera-af R0S_CMDLINE_EXTRA="$EXTRA" ./r0s-pack-boot.sh $O
cat $O/modules-$REL.tar.zst | $SSH "cat > /var/tmp/mods.tar.zst && mkdir -p /var/tmp/mx && tar -xf /var/tmp/mods.tar.zst --zstd -C /var/tmp/mx && rm -rf /usr/lib/modules/$REL && mv /var/tmp/mx/$REL /usr/lib/modules/ && depmod $REL && rm -rf /var/tmp/mx /var/tmp/mods.tar.zst && sync && echo modules-installed"
./r0s-cycle.sh $O
$SSH 'dmesg | grep -E "crumb register|ramoops"; cat /sys/module/pm/parameters/crumb_last'
$SSH 'touch /etc/omamobile/gpu-keep-on; systemctl stop neard r0s-modem 2>/dev/null; PANIC_TIMEOUT=10 sh /root/s2idle.sh prep; sync'
$SSH 'systemd-run --unit=s2i-d1 --collect sh /root/s2idle.sh run d1-platform platform'
```

- **Watch the panel.** At the panic, the DRM panic screen shows the last
  kmsg lines (the hung-task report) for 10 s; photograph it. The phone
  then restarts by itself.
- **After it is back:**

  ```sh
  $SSH 'dmesg | grep "crumb register"; bash /root/pm-crumb.sh decode'
  ```

  `decode` prints the phase, whether it was inside or after the call, and
  the device whose name matches the hash. For example `suspend_noirq,
  calling (stuck inside), device: 14f00000.hsi2c` would point at
  i2c-exynos5 on that bus.
- **If the panic screen isn't wanted on Hyprland's display,** use
  `drm.panic_screen=user` (no kmsg). Keep the panel lit during the run
  (Stay awake), since a dark panel shows nothing either way.

### 12.4 STK33915: the four dots

The dots are the IR LED pulses through the OLED. Commit `ef1e29c9b`
(in the diagnostic build) does two things:

- **VSYNC sync.** It writes 0x77 = 0x10 after the init table, which is
  stock's VSYNC sync. Override with `stk3310.stk3a9x_vsync=` (0x00 is
  free-running; -1 leaves the register as the table left it).
- **The LED only when needed.**
  - Without an interrupt (true on r0s: no `interrupts` on the node),
    proximity is measured **on demand**. ALS runs as before; a read of
    `in_proximity_raw` switches the `prox_led` supply (gph3-1) and PS on,
    waits `ps_settle_ms` (50), reads, and a delayed work switches both
    off `ps_idle_ms` (2000) after the last read. The work runs on the
    freezable workqueue.
  - `stk3310.ps_on_demand=0` restores the old always-on behaviour.
  - A poller that reads faster than every 2 s (iio-sensor-proxy while a
    client holds proximity, e.g. omamobile-doubletap during a dark tap)
    keeps it on, as it should.
- **Check on the running kernel**, before the new build: your runtime
  `i2cset -f -y 7 0x48 0x77 0x10`. Does it remove the dots? If it only
  moves them, the on-demand LED is what removes them.

### 12.5 Build of the diagnostic kernel (2026-12-08 20:59)

`pm/s2idle-diag` head `78846daa1` built clean: 0 errors, no warnings in
the touched files.

- **Release:** `7.3.0-rc6-omamobile-push1-g78846daa1cf3`.
- **Out dir:** `~/omamobile-kernel/out-s2idle-diag`.
- **Config:** `CONFIG_DRM_PANIC=y` with `DRM_PANIC_SCREEN="kmsg"`, plus
  the lockup detectors.
- **DTBs:** `exynos2200-r0s-camera-af` (and the two pstore variants).
- **Modules:**
  `modules-7.3.0-rc6-omamobile-push1-g78846daa1cf3.tar.zst`.

## 13. No screen, no pstore: bisecting the built-in callbacks (2026-12-08)

### 13.1 What the DRM-panic run tells us

- **The kernel was alive at the hang; it is a blocked task, not a dead
  bus.**
  - With `panic=10` the phone restarted by itself about 65 s in. With
    `PANIC_TIMEOUT=0` it hung until a forced reset. So that reset
    followed the kernel's `panic=` setting: the hung-task panic (30 s
    timeout plus up to 30 s until the detector's next check, then 10 s),
    not a hardware watchdog.
  - **No hardware watchdog in play:**
    - our DT has no watchdog node, so `s3c2410_wdt` binds nothing;
    - a watchdog left armed by sboot would also reset the phone during
      normal use, and it doesn't.
  - The hung-task detector needs a running CPU, timers and the scheduler.
    So the suspend task sleeps in D state in a late/noirq callback, or in
    the platform delay or the resume after it, waiting for something
    that never comes.
- **So it is (b): the display doesn't refresh once suspend starts.**
  - simpledrm writes the panic screen into the framebuffer memory, but
    the panel doesn't show it. Most likely the command-mode panel isn't
    triggered any more, or the DECON or its clock is gated by a
    late/noirq step.
  - Whatever the cause, the screen is not a channel. Neither is DRAM
    (§12).
- **What is left:**
  - the crumb in a PMU INFORM register (§12.2), which needs a kernel
    reset (SWRESET), not a forced one (a long-press reset may be a cold
    PMIC reset that clears the PMU);
  - a pass/hang result per boot.

### 13.2 What the kernel adds (`pm/s2idle-diag` `dbf48f5dc`)

All knobs are runtime parameters. `s2idle.sh run` sets them from the
environment for one run and clears them afterwards, so the kernel
command line doesn't change between tests.

- **`pm.skip`:** glob patterns matched against `dev_name()` and the
  driver name.
  - For each matching device, the late suspend + early resume callbacks
    and/or the noirq suspend + noirq resume callbacks are not called.
  - A leading `!` inverts the list: `!` alone skips every callback,
    `!a,b` skips all but a and b.
  - Each skipped callback is logged as `PM: skip <info>callback of <dev>
    (<driver>)`. A passing run with `SKIP='!'` therefore lists every
    device that has a late or noirq callback.
- **`pm.skip_phases`:** 1 = late/early, 2 = noirq, 3 = both (default).
  This is the "stop after late" split: `SKIP='!' SKIP_PHASES=2` runs
  every late callback and no noirq one.
- **`pm.skip_irqs`:** leaves out `device_wakeup_arm_wake_irqs()` +
  `suspend_device_irqs()` and their resume counterparts.
- **`suspend.hang_reset_s`:** a timer over the whole suspend (not
  counting `s2idle_loop()`).
  - When it expires, it sets bit 31 of the crumb and calls
    `emergency_restart()`.
  - A hang therefore ends in a kernel SWRESET that keeps the INFORM
    register, with no hand needed.
  - A reset at that time also proves the timers still ran. If the phone
    sits there instead, the CPUs are truly stuck (hypothesis (a)).
- **`s2idle.sh` changes:**
  - **The marker:** before each sleep, `run` writes
    `/var/log/s2idle/inflight` (with the knobs) to disk and syncs.
  - **On return:** if the phone comes back, the marker is renamed to
    `came-back`.
  - **`s2idle.sh result`:** prints `HANG: <test>` or `CAME BACK: <test>`
    and decodes the crumb. `pm-crumb.sh decode` flags a watchdog reset.

### 13.3 Install (once)

The same pack as §12.3, with the new release, plus the INFORM register
from the §12.2 probe. If the probe hasn't been run, run it first: it is
one `systemctl reboot`. Without `pm_crumb=` the bisection still works,
but a hang names no device.

```sh
cd ~/omamobile-kernel
O=out-s2idle-diag; REL=$(cat $O/include/config/kernel.release)
CRUMB=0x158608xx          # the KEPT offset from the 12.2 probe
EXTRA="no_console_suspend modprobe.blacklist=ath11k_pci,ath11k pm_crumb=$CRUMB"
R0S_DTB=exynos2200-r0s-camera-af R0S_CMDLINE_EXTRA="$EXTRA" ./r0s-pack.sh $O
R0S_DTB=exynos2200-r0s-camera-af R0S_CMDLINE_EXTRA="$EXTRA" ./r0s-pack-boot.sh $O
cat $O/modules-$REL.tar.zst | $SSH "cat > /var/tmp/mods.tar.zst && mkdir -p /var/tmp/mx && tar -xf /var/tmp/mods.tar.zst --zstd -C /var/tmp/mx && rm -rf /usr/lib/modules/$REL && mv /var/tmp/mx/$REL /usr/lib/modules/ && depmod $REL && rm -rf /var/tmp/mx /var/tmp/mods.tar.zst && sync && echo modules-installed"
./r0s-cycle.sh $O
T=~/dev/jellespijker/phone/omamobile/device/r0s/tests
scp -i ~/.ssh/omamobile_ed25519 $T/s2idle.sh $T/pm-crumb.sh root@172.16.42.1:/root/
$SSH 'uname -r; ls /sys/module/pm/parameters/ /sys/module/suspend/parameters/; dmesg | grep "crumb register"'
```

The check should list `crumb_last skip skip_irqs skip_phases` and
`hang_reset_s pm_test_delay`.

### 13.4 One test per boot

Every test is the same three commands. Only the environment changes:

```sh
# 1. after boot (PANICS=0: the hung-task detector only reports; the suspend
#    watchdog is the one reset path, so a reset by it proves the timers ran)
$SSH 'touch /etc/omamobile/gpu-keep-on; systemctl stop neard r0s-modem 2>/dev/null; sh /root/s2idle.sh done >/dev/null; rm -f /run/s2idle/sysctl.saved; PANICS=0 sh /root/s2idle.sh prep; sync'
# 2. the test (example: T1); HANG_RESET defaults to 45 s
$SSH "systemd-run --unit=s2i-t1 --collect -E SKIP='!' -E SKIP_PHASES=3 sh /root/s2idle.sh run t1 platform"
# 3. about 30 s later (PASS) or after the phone has reset itself (HANG):
$SSH 'sh /root/s2idle.sh result'
```

- **PASS:** it comes back within about 15 s (the 5 s platform delay plus
  resume), and `result` says `CAME BACK`. Check `/var/log/s2idle/latest*`
  for rc=0.
- **HANG:**
  - the phone resets itself about 45 s in;
  - `result` says `HANG: t1 ...` and decodes the crumb, e.g.
    `suspend_noirq, calling (stuck inside), ... [reset by the suspend
    watchdog]` plus the device name.
  - With a crumb, **the very first hang names the device**, and the
    bisection below is only needed if it doesn't (no crumb register, or
    the device name is ambiguous).
- **No reset within 2 min:** the timers are dead too, so it is a real
  CPU/bus stall after all. Force the reset and say so; the crumb (if the
  INFORM register survives the forced reset) still names the step.

| Test | Environment | PASS means | HANG means |
|------|-------------|------------|------------|
| T1 | `SKIP='!'` | a late or noirq device callback hangs; the `PM: skip` lines in `/var/log/s2idle/t1-*.dmesg` are the candidate list | not a device callback: T1b |
| T1b | `SKIP='!' SKIP_IRQS=1` | `suspend_device_irqs()` / `resume_device_irqs()` (`synchronize_irq` on a stuck threaded handler) | the platform delay or genpd/cpuidle around it, which is outside device callbacks; report back |
| T2 | `SKIP='!' SKIP_PHASES=2` (late runs, noirq skipped) | the culprit is in noirq (suspend or resume) | the culprit is in late/early |
| T3… | `SKIP='!<half of the candidates>' SKIP_PHASES=<from T2>` | the culprit is in the other half | the culprit is in this half |

- **Candidate list from T1:**

  ```sh
  $SSH "grep -o 'PM: skip .*' /var/log/s2idle/t1-*.dmesg | sort -u"
  ```

  The expected built-ins: pinctrl-samsung banks, i2c-exynos5 / exynos-usi
  adapters, the s3c serial port, ufs-exynos, dwc3/exynos-dwc3, the CMU
  clocks, the genpd power domains (`power domain` callbacks), and the
  PCIe host.
- **Halving:** `SKIP='!a,b,c'` runs only a, b and c and skips all the
  rest. Patterns are globs, so whole families are one token (`*.hsi2c`,
  `*.pinctrl`, `*ufs*`, `*pcie*`). Thirty-odd candidates need five or six
  boots.
- **The power-domain case:** if the last token standing is a genpd
  domain, `info` reads `power domain`. Then the device itself is fine,
  and the stuck step is the domain's noirq power-off/on (or its ACPM
  call).
- **Turn the knobs off** for normal use: they reset after each `run`,
  and nothing is set at boot.

### 13.5 Build (2026-12-08 23:50)

- **Branch:** `pm/s2idle-diag` head `dbf48f5dc`, built clean (EXIT=0).
- **Release:** `7.3.0-rc6-omamobile-push1-gdbf48f5dc080`.
- **Out dir:** `~/omamobile-kernel/out-s2idle-diag`.
- **Modules:** `modules-7.3.0-rc6-omamobile-push1-gdbf48f5dc080.tar.zst`.
- **DTB:** `exynos2200-r0s-camera-af` (unchanged).

## 14. Solved: pinctrl EINT oops; RTC reset re-init (2026-12-09)

- **The hang:** found with `pm.skip`. Seven exynos2200 pin controllers
  have no `interrupts` in the DT, so `bank->irq_chip`/`soc_priv` stay
  NULL and `exynos_pinctrl_suspend()` oopses in the suspend task.
  Fixed by `9660f4e93` (the coordinator's).
- **The RTC after a flat battery:**
  - **Symptom:** CTRL read 0x00, and the driver refused the clock (no
    rtc0).
  - **Fix (`23c5fb942`):** the driver now redoes the vendor's
    `s2m_rtc_init_reg()`. The sequence is recovered verbatim from an
    earlier session's read of the vendor `drivers/rtc/rtc-s2mps25.c` and
    `rtc-s2mp.h`:
    1. latch with RUDR, then read CTRL (0x00) and CAPSEL (0x03);
    2. if CTRL lacks MODEL24 (bit 1) or `CAPSEL & 0xf0 != 0xf0`:
       - write CTRL = 0x02, then an update with AUDR (bit 4), as the
         vendor does;
       - set CAPSEL `|= 0xf0`;
       - set the stock DT's `init_time`, 2021-01-01 12:00:00 (Friday),
         with the normal WUDR path.
  - **Not touched:** WTSR/SMPL. The vendor enables those on every probe
    from DT (`wtsr_timer_val=3`); that isn't part of the reset path.
  - **Opt-out:** `rtc_s2mps25_acpm.reset_init=0` brings back the old
    refusal.
- **Daily branch:**
  - **`r0s/daily-next`** (worktree `wt/r0s-daily-next`):
    `jelle/r0s/daily` (`2e943cfd0`) + the pinctrl fix (`6d14d4fe3`) + the
    RTC fix (`23c5fb942`).
  - **Out dir:** `out-r0s-daily-next`, a reflink copy of
    `out-50mp-clean` built incrementally.
  - **Also on `pm/s2idle-diag`:** the RTC fix as `7c33c60bf` (not built).

After the first boot with the RTC fix:

```sh
$SSH 'dmesg | grep -i s2mps25-rtc; dmesg | grep rtc-s2mps25'   # "RTC was reset: ..." once
$SSH "date -u -s @$(date -u +%s) && hwclock -w -u && hwclock -r && cat /sys/class/rtc/rtc0/time"
$SSH 'rtcwake -d rtc0 -m no -s 60 && cat /sys/class/rtc/rtc0/wakealarm'   # alarm path works
```

The next boot should log `control 0x02 ... capsel 0xf?` and no reset
message.

### 14.1 Build (2026-12-09 08:40)

- **Branch:** `r0s/daily-next` head `23c5fb942`, built clean.
- **Release:** `7.3.0-rc6-omamobile-push1-g23c5fb942b43`.
- **Out dir:** `~/omamobile-kernel/out-r0s-daily-next`.
- **Modules:** `modules-7.3.0-rc6-omamobile-push1-g23c5fb942b43.tar.zst`.
- **DTB:** `exynos2200-r0s-camera-af`.
