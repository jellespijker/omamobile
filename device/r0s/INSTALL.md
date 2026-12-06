<!-- SPDX-License-Identifier: MIT -->
# Installing Omamobile on a Samsung Galaxy S22 (SM-S901B)

This guide takes a Galaxy S22 from stock Android to Omarchy on its own storage, with Wi-Fi, sound, cameras, GPS and the GPU working (see the [hardware status](#hardware-status)). It is a community port: nothing here is a release, there is no installer image, and every step runs from your computer with `tools/r0s-install`, one step at a time. Expect a long afternoon the first time.

The port's notes are in this folder: [NOTES.md](NOTES.md) (bring-up log), [STOCK-REFERENCE.md](STOCK-REFERENCE.md), [WIFI.md](WIFI.md), [CAMERAS.md](CAMERAS.md), [GNSS.md](GNSS.md), [MODEM.md](MODEM.md), [CELLULAR.md](CELLULAR.md), [SUSPEND.md](SUSPEND.md), [HARDWARE-REMAINING.md](HARDWARE-REMAINING.md), [audio/](audio), [gpu/](gpu).

## Before you start

Read all of this. Most of it can't be undone.

- **Only the SM-S901B.** That is the Exynos 2200 Galaxy S22 sold in Europe and elsewhere (codename `r0s`). The US, Chinese and Korean S22s (SM-S901U, U1, W, E, N, 0) have a Snapdragon chip and nothing here boots on them. The S22+ (SM-S906B, `g0s`) and S22 Ultra (SM-S908B, `b0s`) are different boards: don't use these images on them. Check *Settings > About phone > Model number*.
- **Unlocking the bootloader erases the phone** and trips Samsung Knox for good (the warranty bit reads `0x1` forever). Samsung Pay/Wallet, Secure Folder, Samsung Pass and some banking and streaming apps stop working even if you go back to stock Android. Back up everything first.
- **Installing erases Android.** Omamobile replaces the `boot` and `recovery` partitions and formats `userdata` (all of Android's data) as its own root file system. Android stops booting until you flash its images back ([Going back to Android](#going-back-to-android)).
- **This phone has one set of boot partitions.** No A/B slot to fall back on: a broken image means Download mode by the buttons. Keep your stock `boot.img` and `recovery.img` (the `stock` step keeps them).
- **No calls, SMS or mobile data.** The modem runs only in airplane mode, for GPS. Don't install this on your only phone.
- **No fingerprint, no Bluetooth, no sleep yet.** See the status table.
- **Samsung's files stay yours.** The Wi-Fi, GPU, audio DSP, haptics and GNSS firmware come from *your own* stock firmware, extracted on your computer into `~/.cache/omamobile/r0s`. The project ships none of them. Never commit, upload or share that folder.

## Hardware status

As of 2026-12-06, kernel branch `r0s/daily` (DTB `exynos2200-r0s-camera-af`), on one SM-S901B (firmware S901BXXSIFYI3, Android 15).

| Part | Status | Notes |
| --- | --- | --- |
| Display | Works | The bootloader's framebuffer (simpledrm) at 1080x2340, 60 Hz; brightness and panel on/off through the `s6e3fac-r0s` backlight driver. No hardware display controller driver |
| GPU (Xclipse 920) | Works, optional | amdgpu with the Xclipse Mesa build ([gpu/patches](gpu/patches/README.md)); without it everything renders on the CPU. GPU runtime power-off is opt-in (an unexplained reset was seen once) |
| Touchscreen | Works | STM FTS2BA61Y |
| Buttons | Work | Power, volume up/down; hall sensors (flip cover) read as a lid switch, ignored |
| Vibration | Works | CS40L26 haptics, needs its firmware |
| Storage | Works | UFS 3.1, HS-G4 2 lanes; root on `userdata` |
| USB | Works | Gadget networking (172.16.42.1) and charging; host mode (OTG) with a USB-C adapter |
| Battery and charging | Works | Fuel gauge only; the charger is left as the bootloader set it. After a software restart charging is slow: `sudo r0s-charge-fast` |
| Wi-Fi | Works | WCN6855 (ath11k) with Samsung's own firmware and board data; 5 GHz 2x2. Range outdoors is somewhat weaker than stock |
| Bluetooth | **No** | Parked: the chip takes its patch and stays in its ROM ([HARDWARE-REMAINING.md](HARDWARE-REMAINING.md)) |
| Speakers, earpiece | Work | Both CS35L41 amplifiers, 16-bit playback |
| Microphones | Work | Three DMICs, as one PipeWire source |
| Headphones | No | No USB-C audio adapter tested |
| Cameras | Work | All four (wide 12.5 MP, ultrawide, 3x telephoto, front) through libcamera's software ISP; autofocus on the wide camera (telephoto AF untested). No HDR, colours uncalibrated, about 3 fps at full size on the CPU |
| GPS | Works | Samsung's own GNSS stack in a chroot, with the modem processor booted in airplane mode |
| Modem: calls, SMS, data | **No** | The modem processor runs in airplane mode only |
| Sensors | Work | Accelerometer and gyroscope (auto-rotate), magnetometer, barometer, light sensor; proximity reads but is not calibrated |
| NFC | Works | NXP SN220 (`nxp-nci`), reads cards |
| Fingerprint | **No** | Behind Samsung's secure world |
| Sleep (suspend) | **No** | Disabled; the phone stays awake (C2 CPU idle works, so idle drain is moderate) |
| CPU frequency, thermal | Work | Through the ACPM firmware; capped at 2.8 GHz |

## What you need

- The phone (SM-S901B), charged above 50 %, and a USB-C cable that carries data.
- A Linux computer (x86_64) with about 60 GB free, Docker, and: `python3 lz4 cpio zstd simg2img lpunpack fdtput fdtget e2fsprogs usbutils openssl aarch64-linux-gnu-gcc git` (on Arch: `android-tools dtc e2fsprogs lz4 aarch64-linux-gnu-gcc`, on Debian/Ubuntu: `android-sdk-libsparse-utils android-sdk-ext4-utils device-tree-compiler gcc-aarch64-linux-gnu`). `lpunpack` comes with Android's `android-tools` on Arch; elsewhere build it from AOSP's `system/extras`.
- `samloader` from samloader-rs, a release that has the `flash` command (2.2.0, Linux x86_64 binary, was the one used here), for downloading your firmware and writing images in Download mode. Run `samloader fix-usb` once so it can reach the phone without root. Samsung's servers serve the latest firmware for a model and region; if a download is refused, Samsung's own Smart Switch or a firmware you already have works as well: `stock` only needs the `AP_*.tar.md5` file.
- [uniLoader](https://github.com/ivoszbg/uniLoader), the small boot shim the Samsung bootloader starts our kernel through, at commit `974f08b4a27f` (tested), configured for the S22 family: `git clone https://github.com/ivoszbg/uniLoader && cd uniLoader && git checkout 974f08b4a27f && make g0s_defconfig`. Point `R0S_UNILOADER` at that folder.
- This repository, with Omamobile's toolchain: `tools/fetch-toolchain`.
- The kernel: `git clone -b r0s/daily https://github.com/jellespijker/linux-omamobile ~/omamobile-kernel/linux` (a cleaned-up `r0s/clean` branch will replace `r0s/daily`).

Set these in your shell for the steps below:

```sh
export R0S_UNILOADER=~/src/uniLoader
export KERNEL_DIR=~/omamobile-kernel/linux KERNEL_OUT=~/omamobile-kernel/out-r0s
export R0S_DTB=exynos2200-r0s-camera-af      # the default
tools/r0s-install check
```

`check` lists what is still missing.

## 1. Unlock the bootloader (this erases the phone)

1. In Android: *Settings > About phone > Software information*, tap *Build number* seven times. Then *Settings > Developer options > OEM unlocking* on. If the switch is missing, connect to Wi-Fi, set the date to automatic and wait; on some phones it appears only after several days online.
2. Turn the phone off. Hold **Volume Up + Volume Down** and plug the USB cable (connected to your computer) in. A warning screen appears.
3. **Long-press Volume Up** for *Device unlock mode*, and confirm with Volume Up. The phone erases itself and restarts.
4. Go through Android's setup once, connect to Wi-Fi, and check that *Developer options > OEM unlocking* is still on and greyed out. Then turn on *USB debugging* if you want to read anything from stock Android first.

## 2. Your stock firmware

Download the firmware for your phone's model and region (the CSC, e.g. `EUX`, `XEU`, `DBT`; *Settings > About phone > Software information > Service provider software version* shows it):

```sh
samloader download -m SM-S901B -r EUX -d ~/Downloads/s22-stock
tools/r0s-install stock ~/Downloads/s22-stock/AP_S901B*.tar.md5
```

`stock` unpacks the AP package into `~/.cache/omamobile/r0s/stock` (about 15 GB): `boot.img` and `recovery.img` (kept for going back), the stock DTB and recovery DTBO that our recovery image reuses, stock's boot ramdisk, `vendor_boot`'s ramdisk (the GPU firmware) and the `system` and `vendor` partitions (Wi-Fi, audio, haptics and GNSS files). It prints the stock recovery header (board name, OS version and patch level), which the packing step copies, so the bootloader sees what it expects.

## 3. Build the kernel

```sh
tools/r0s-install kernel
```

That is four builds in Omamobile's build container:

1. `bin/omamobile kernel` with `DEVICE=r0s` (the common configuration plus [kernel.config](kernel.config));
2. a second pass that adds [gpu/kernel-gpu.config](gpu/kernel-gpu.config) (amdgpu for the Xclipse 920, as a module) on top of the configuration the first pass made, and rebuilds;
3. `bin/omamobile modules` (`modules-<release>.tar.zst`);
4. `bin/omamobile initramfs` with the S22's [device.conf](device.conf): the rescue initramfs with the storage guard, USB networking and SSH, which hands over to the root labelled `omamobile-root`.

The board file is `exynos2200-r0s-camera-af`: every working driver's node enabled, the secure-world memory carve-outs reserved, the modem processor's node and the cameras with autofocus. Other DTBs in the tree are bring-up stages.

## 4. Build the packages and the root image

Your port's packages are signed with a key of your own (never Omamobile's), and the project's published packages are fetched with their signatures:

```sh
tools/local-key-init r0s                       # once
tools/fetch-published ~/omamobile-published     # the project's packages, verified
tools/build-packages --local r0s --import ~/omamobile-published
tools/r0s-install packages                      # the S22's own packages (below)
tools/build-packages --local r0s packages/libcamera   # optional, about an hour: the S22's camera sensors
DEVICE=r0s tools/build-rootfs --local r0s       # out/r0s/omamobile-rootfs-r0s-<date>-aarch64.img.zst
```

| Package | What | Needed |
| --- | --- | --- |
| `omamobile-device-r0s` | USB networking, drivers at boot, panel off/on, power profiles, sound and graphics settings, `r0s-charge-fast` | yes (in the root image) |
| `omamobile-r0s-aquamarine` | Hyprland's display backend with the two simpledrm patches, beside Omarchy's | yes (in the root image) |
| `omamobile-r0s-modem` | the modem processor in airplane mode at boot, for GPS | for GPS |
| `omamobile-r0s-camera` + `libcamera` 0.7.2-4.24 | camera module order, DMA-heap access, camera names; libcamera's S22 sensor support | for the cameras |
| `omamobile-shell` 0.2.168 | Setup > Keyboard offers TuxOSK | for the swipe keyboard |
| `tuxosk` | swipe keyboard | optional |

## 5. First flash: the rescue system

The first images keep the phone in the initramfs's rescue shell (`omamobile.initramfs` on the command line), so the root can be written over USB:

```sh
tools/r0s-install images --rescue
```

Put the phone in **Download mode**: turn it off, hold **Volume Up + Volume Down** and plug the cable in, then press Volume Up once at the warning screen. Then:

```sh
tools/r0s-install flash
```

It asks you to type `yes`, writes `recovery` and `boot` with samloader (it prints no progress; about a minute) and the phone restarts. The bootloader starts `recovery` or `boot` depending on how it was last started; both carry the same kernel, so either works. The Samsung "bootloader unlocked" warning shows for a few seconds at every start: that is normal.

On your computer, add the phone's USB network once (as in [docs/INSTALL.md](../../docs/INSTALL.md) section 5), and a udev rule that works around the phone's USB network stalling under bursts:

```sh
nmcli connection add type ethernet con-name omamobile-phone match.driver cdc_ncm \
  ipv4.method manual ipv4.addresses 172.16.42.2/24 ipv4.never-default yes ipv6.method disabled \
  connection.autoconnect-priority -100
echo 'ACTION=="add|change", SUBSYSTEM=="net", ATTRS{idVendor}=="1d6b", ATTRS{idProduct}=="0104", ATTRS{manufacturer}=="Omamobile", ATTR{cdc_ncm/rx_max}="2048"' |
  sudo tee /etc/udev/rules.d/71-omamobile-ncm.rules && sudo udevadm control --reload
```

Check that the rescue shell answers: `tools/phone-ssh 'cat /etc/os-release | head -1'` prints Alpine. (Its host key changes at every boot: the rescue shell's dropbear makes a new one.)

## 6. Write the root

```sh
tools/r0s-install root-image out/r0s/omamobile-rootfs-r0s-*-aarch64.img.zst
tools/r0s-install write-root
```

`root-image` asks for your user name, password or PIN, host name, time zone and SSH key, and writes them into a local copy of the image (`~/.cache/omamobile/r0s/root.img`, which holds your password hash: delete it after the install). `write-root` asks you to type `yes`, then writes the copy to `userdata` in 256 MiB chunks, each synced, with the first 4 MiB last, so an interrupted copy never looks like a root file system; run it again to resume. About 20 minutes. At the next start the initramfs grows the file system to the whole partition (about 105 GB).

## 7. Second flash: the system

```sh
tools/r0s-install images
tools/r0s-install download-mode     # or the buttons, as in step 5
tools/r0s-install flash
```

The phone starts Omarchy. The first start runs Omamobile's first-boot setup (user, SSH, firewall) and takes a few minutes; then the lock screen comes up. `tools/phone-ssh` now reaches the installed system as root with your key.

## 8. Your phone's firmware

```sh
tools/r0s-install firmware          # needs sudo once: mounts your stock vendor image read-only
tools/r0s-install firmware-push
tools/phone-ssh 'systemctl reboot'
```

`firmware` copies, from *your* stock firmware into `~/.cache/omamobile/r0s/firmware`:

| File on the phone | From | For |
| --- | --- | --- |
| `ath11k/WCN6855/hw2.{0,1}/{amss,m3,board,regdb}.bin`, an empty `board-2.bin` | `vendor/firmware/qca6490/` | Wi-Fi ([WIFI.md](WIFI.md)) |
| `amdgpu/xclipse920_unified.bin` | `vendor_boot` ramdisk, `lib/firmware/sgpu/` | GPU (the hypervisor checks its signature) |
| `calliope_sram.bin`, `calliope_dram.bin` | `vendor/firmware/` | audio DSP block (ABOX) |
| `cs40l26*.bin`, `cs40l26.wmfw` | `vendor/firmware/` | vibration |
| `qca/hpbtfw21.tlv`, `qca/hpnv21.bab` | `vendor/firmware/` | Bluetooth (parked; staged for later work) |

The modem's firmware is not among them: `omamobile-r0s-modem` reads it from the phone's own `radio` partition at every start, read-only, into RAM. After the restart Wi-Fi comes up (connect in the Omarchy menu), the speakers play, and the GPU is used if you install the Xclipse Mesa build.

## 9. Optional parts

Push your local repository to the phone once, trusting your own key there (the phone doesn't know it; the tool asks first and shows the fingerprint):

```sh
tools/r0s-install repo-push --trust
tools/phone-ssh 'omamobile-update channel local'
```

Then, on the phone (or with `tools/phone-ssh`):

- **Cameras:** `sudo pacman -S libcamera libcamera-ipa libcamera-tools omamobile-r0s-camera pipewire-libcamera` (libcamera 0.7.2-4.24 from your repository), then restart. `cam -l` lists four cameras; the Camera app and browsers see "Main", "Ultrawide", "Telephoto" and "Front camera". See [CAMERAS.md](CAMERAS.md).
- **GPS:** `sudo pacman -S omamobile-gnss omamobile-r0s-modem` and restart; check `systemctl status r0s-modem` ends with `CP ONLINE ... radio_state LPM`. Then build and install Samsung's GNSS stack from your firmware (needs the Android NDK: `tools/fetch-ndk --accept-google-terms`):

  ```sh
  tools/r0s-install gnss          # sudo once: mounts your stock system and vendor images read-only
  tools/r0s-install gnss-push
  ```

  Turn Location on in the shell (or `omamobile-gnss on`). A first fix outdoors takes a minute or two; `r0s-gnss-wait-fix` waits for one. See [GNSS.md](GNSS.md) and [MODEM.md](MODEM.md).
- **Swipe keyboard:** `sudo pacman -S omamobile-shell tuxosk`, then *Omarchy menu > Setup > Keyboard > Swipe (TuxOSK)*. *Standard* goes back to squeekboard. Bigger keys: `height_scale=1.5` in `~/.config/tuxosk/config`, then choose it again. See [packages/tuxosk](../../packages/tuxosk/README.md).
- **GPU compositing:** build Mesa with [gpu/patches](gpu/patches/README.md) into `/opt/mesa-xclipse` and restart. `touch /etc/omamobile/gpu-off` turns it off again.
- **Screen rotation:** `sudo pacman -S iio-sensor-proxy`; Omamobile's auto-rotate (in `omamobile-sensors`) conflicts with it as packaged today, so rotation needs `omamobile-autorotate` started by hand ([HARDWARE-REMAINING.md](HARDWARE-REMAINING.md)).

## Updates

- **Packages:** build them again (`tools/r0s-install packages`), `tools/r0s-install repo-push`, then `omarchy update` on the phone. The S22's own packages come from your local channel; Omarchy's and Omamobile's published ones keep coming from upstream.
- **Kernel:** `tools/r0s-install kernel`, then `tools/r0s-install modules` (the whole module set; never single `.ko` files), `tools/phone-ssh 'sync'`, `tools/r0s-install images`, `download-mode`, `flash`. Install the modules first: a kernel whose modules are missing boots without touch, Wi-Fi or the GPU.
- After any `modules` or package install, restart with `systemctl reboot` rather than a forced restart: forced restarts right after big writes have corrupted the root file system once.

## If something goes wrong

- **No USB network after a flash.** Wait a minute: the first start of a new root does setup work. Unplug and replug the cable. `ip link` on your computer should show a new `enp…u1` interface with `172.16.42.2`. If the screen shows the rescue shell's text console, the root wasn't found: `tools/phone-ssh` reaches the rescue shell; check `blkid` shows `LABEL="omamobile-root"`.
- **The screen stays black.** The panel may be off (DPMS): press power. Over SSH: `journalctl -b -u display-manager`, `hyprctl rollinglog` as your user. A session that shows one frame and stops means Hyprland isn't using the patched Aquamarine: check `omamobile-r0s-aquamarine` is installed and its soname matches (`ls /usr/lib/omamobile-r0s`, `pacman -Q aquamarine`).
- **The phone hangs or restarts.** Hold **Volume Down + Power** about 10 s to force a restart; hold **Volume Up + Volume Down** while plugging the cable in for Download mode. A phone that still answers SSH but can't restart cleanly (a driver stuck in its probe) goes to Download mode with `tools/r0s-install download-mode --force`.
- **The root file system is damaged** (the initramfs says `root check failed`): from the rescue shell, `e2fsck -fy /dev/sda36` (check the partition with `grep -l PARTNAME=userdata /sys/class/block/*/uevent`).
- **Charging is slow** after a software restart: `sudo r0s-charge-fast` (on a port that can supply it).
- **No sound:** `aplay -l` should list card `S22`. If the mixer was reset, `sudo rm /var/lib/alsa/asound.state && sudo systemctl start r0s-audio-defaults`.
- **GPS doesn't start:** `journalctl -b -u r0s-modem -u omamobile-gnss`; GNSS refuses to start while the modem processor isn't online with its radio confirmed off. The modem is tried once per boot.
- **Wi-Fi missing:** `dmesg | grep ath11k`; the firmware step must have run, and `ath11k_pci` loads from `modules-load.d`.

## Going back to Android

Flash your stock boot and recovery images (kept by the `stock` step) in Download mode, then let stock recovery reformat `userdata`:

```sh
samloader flash -p BOOT ~/.cache/omamobile/r0s/stock/img/boot.img -p RECOVERY ~/.cache/omamobile/r0s/stock/img/recovery.img
```

The phone starts stock recovery (or fails to start Android): choose *Wipe data/factory reset*, then *Reboot system now*. To return to a fully stock phone instead, flash the whole firmware package you downloaded (BL, AP, CP and CSC; the CSC file, not HOME_CSC, wipes the phone) with `samloader flash -f`. The bootloader stays unlocked and Knox stays tripped either way; re-locking a bootloader with modified partitions can leave the phone unbootable, so don't.

## A phone from the bring-up

A phone that ran the bring-up builds has hand-made copies of what the packages now carry. After installing `omamobile-device-r0s` 0.2.0, `omamobile-r0s-aquamarine`, `omamobile-r0s-camera` 0.1.1 and `omamobile-r0s-modem` 0.2.2, remove the hand-made ones, or they shadow the packaged ones (`/etc` wins over `/usr/lib`):

```sh
systemctl disable r0s-gpu-enable r0s-gpu-watchdog r0s-dpms-panel r0s-power-profile r0s-panel-60hz 2>/dev/null
rm -f /etc/systemd/system/r0s-{gpu-enable,gpu-watchdog,dpms-panel,power-profile,panel-60hz}.service
rm -f /etc/modules-load.d/omamobile-r0s.conf /etc/modprobe.d/omamobile-r0s-{bringup,audio-test,cpufreq,camera-test,mic,gpu-runpm}.conf
rm -f /etc/udev/rules.d/{10-omamobile-r0s-storage,80-r0s-backlight,70-omamobile-r0s-dma-heap}.rules
rm -f /etc/systemd/logind.conf.d/20-r0s-lid.conf /etc/pipewire/pipewire.conf.d/50-omamobile-r0s-mic.conf \
  /etc/wireplumber/wireplumber.conf.d/50-omamobile-r0s-speaker.conf
rm -f /usr/local/bin/r0s-{charge-fast,gpu-enable,gpu-watchdog,dpms-panel,power-profile}
rm -rf /usr/local/lib/r0s      # the hand-built Aquamarine; the package's is in /usr/lib/omamobile-r0s
systemctl daemon-reload
```

`/etc/omamobile/gpu-keep-on` is the default now; real GPU power-off is opt-in with `/etc/omamobile/gpu-allow-off`. The swipe keyboard's hand edits (from the bring-up's TuxOSK runbook: the autostart line, the layer line in `hyprland.lua`, the `tuxosk-osk` menu rows) are no longer needed with `omamobile-shell` 0.2.168: restore the `*.pre-tuxosk` backups, or undo them by that runbook's revert section, then choose Swipe in Setup > Keyboard.
