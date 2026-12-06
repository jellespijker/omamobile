# r0s Wi-Fi range

Galaxy S22 (SM-S901B, r0s), QCA6490 = WCN6855 over PCIe, driver `ath11k_pci`.
Written 2026-12-05 from the laptop only (stock image, kernel source, the
rootfs copy in `/var/tmp/r0s-restore/root`, the stock capture). Nothing here
was run on the phone. Untracked on purpose: it points at Samsung firmware.

Symptom: outdoors, at a spot where stock Android kept Wi-Fi, Linux lost the
connection. Indoors: -46 dBm, 5180 MHz, VHT80 NSS 2, 866 Mbit/s, no failures.

## Summary

1. **The phone already uses Samsung's own calibration.** The board file the
   driver loads is the stock r0s `bdwlan.elf`, not a generic linux-firmware
   entry. Rebuilding the board file therefore will not add range. Check this
   on the phone with the one `dmesg` line in "Verify" below.
2. **On stock the phone was on a different network, on 2.4 GHz.** The stock
   capture (`~/android/reference/r0s-stock-capture/br2`, dumpsys wifi) has
   exactly one saved network, `HomeNet-2G`. It is 2.4 GHz only, and the phone was
   connected to it on 2412 and 2422 MHz at 72-86 Mbit/s. Linux has only the
   `HomeNet-5G` profile, which runs on 5 GHz channel 36 (5180 MHz). Outdoors,
   2.4 GHz carries much further through walls than 5 GHz. This is most
   likely the whole difference.
3. The fix is on the network side: give NetworkManager a 2.4 GHz network to
   fall back to (or pin a profile to 2.4 GHz), and stop NM from giving up
   after 4 failed retries. Commands are below.
4. For robustness, the stock firmware set should move to
   `/usr/lib/firmware/updates/`, where package updates never write and which
   the kernel searches before `/usr/lib/firmware`. A board-2.bin is built
   for that.

## 1. Which board data ath11k loads

Code: `drivers/net/wireless/ath/ath11k/core.c` `ath11k_core_fetch_bdf()`,
`pci.c` (WCN6855 case), `qmi.c` (`ath11k_qmi_load_bdf_qmi`).

- WCN6855 uses `ATH11K_BDF_SEARCH_BUS_AND_BOARD`, so board names include the
  PCI subsystem IDs. Lookup order in `board-2.bin`:
  1. `bus=pci,vendor=17cb,device=1103,subsystem-vendor=SV,subsystem-device=SD,qmi-chip-id=2,qmi-board-id=255[,variant=V]`
  2. the same name without the variant
  3. `bus=pci,qmi-chip-id=2`
  4. after that, `board.bin` (API 1).
  The variant comes from SMBIOS, which is absent here, or from DT
  `qcom,calibration-variant` on the `wifi@0,0` node. That node exists in
  `exynos2200-r0s.dts` but has no variant today.
- The hardware revision picks the directory. TCSR soc_hw_version minor
  0x10/0x11 means `WCN6855/hw2.1`, and minor 0x00/0x01 means `hw2.0`.
- What is in the rootfs copy:
  - `hw2.1/` holds Samsung's stock set (memory note of 2026-12-04):
    - `amss.bin` is stock `amss20.bin`, `WLAN.HSP.2.0.c1-00441`.
    - `m3.bin` and `regdb.bin` are stock.
    - `board.bin` is stock `bdwlan.elf` (md5 7eb78020…).
    - `board-2.bin` is a 20-byte stub: the magic `QCA-ATH11K-BOARD` and no
      entries.

    With the stub, all three board-2 lookups fail, so ath11k falls back to
    `board.bin`, Samsung's r0s calibration. ath11k sees the ELF magic and
    sends it as `BDF_ELF`.
  - `hw2.0/` holds linux-firmware (`WLAN.HSP.1.1-03125`, board-2.bin md5
    2ac84328…). That board-2.bin has **no** chip-id-only entry. Every
    `qmi-chip-id=2,qmi-board-id=255` entry is keyed to a laptop's subsystem
    IDs (Lenovo 17aa, HP 105b, …) or to Qualcomm's reference
    `subsystem-vendor=17cb,subsystem-device=0108`. On hw2.0 the phone would
    match only if its subsystem IDs equal one of those, in practice the
    17cb:0108 reference design. That generic calibration is what gave the
    "weak 2.4 GHz only" result on 2026-12-04.
- Neither directory is owned by a package on the phone. Only
  `linux-firmware-other` is installed and `linux-firmware-atheros` is not,
  so today no pacman update overwrites them. If someone installs
  `linux-firmware-atheros`, pacman would stop on a file conflict, or
  overwrite the files with `--overwrite`.

### Samsung's choice of file (cnss2, vendor kernel)

`cnss2/qmi.c cnss_get_bdf_file_name()` with board_id 0xff:
- `bdwlang.elf*` ("GF") is used if `(soc_id & 0x11) == 0x11`. Ours is
  0x400c0210, so no.
- `bdwlan.elfN` is used for N = 1, 2 or 10, written by macloader from
  `/data/vendor/conn/.ant.info`. 1 and 2 are single-antenna factory tests;
  10 is "GTX disabled". Each differs from `bdwlan.elf` by 4-10 bytes.
- Otherwise it is `bdwlan.elf`, the normal case and the file we use.

Stock `qcom_cfg.ini` sets no TX power. Its roaming is RSSI-led
(`chan_band_weightage=0`, `rssi_weightage=65`), so stock does not prefer
5 GHz.

## 2. Verify on the phone (read-only)

```sh
dmesg | grep -A1 'chip_id 0x2'          # fw_build_id must be WLAN.HSP.2.0.c1-00441 (= stock set, hw2.1)
cat /sys/bus/pci/devices/0000:01:00.0/subsystem_vendor /sys/bus/pci/devices/0000:01:00.0/subsystem_device
md5sum /usr/lib/firmware/ath11k/WCN6855/hw2.1/*   # board.bin 7eb78020354571aac03ee0183f1aaf7b
iw reg get                               # look at the "phy#0 (self-managed)" block, not "global"
iw phy phy0 info | grep -i -A2 'antenna'
nmcli -f IN-USE,SSID,CHAN,FREQ,SIGNAL,SECURITY dev wifi list --rescan yes
```

ath11k on WCN6855 registers as `REGULATORY_WIPHY_SELF_MANAGED` (reg.c). The
rules that apply are the firmware's (stock `regdb.bin`), listed under phy#0.
The "global: NL" block in the earlier report is only cfg80211's view.

If `fw_build_id` shows `WLAN.HSP.1.1-03125`, the chip is hw2.0 and runs the
generic linux-firmware calibration. In that case point 1 of the summary is
wrong, and the install below should go to `hw2.0`: use `DIR=hw2.0` in the
install commands.

## 3. Firmware override that survives package updates

Built on the laptop: `~/dev/jellespijker/phone/wifi-cal/` (PRIVATE, mode 700:
Samsung firmware, never commit or publish).
- `stock/`: the four files copied from `vendor/firmware/qca6490`
  (S901BXXSIFYI3), with MD5SUMS.
- `ath11k-bdencoder`: from qca-swiss-army-knife 8730b28 (see
  `ath11k-bdencoder.source`).
- `build.sh [SV SD [VARIANT]]` writes `build/hw2.1/` with:
  - `amss.bin` (stock amss20), `m3.bin`, `regdb.bin`;
  - `board.bin` (stock bdwlan.elf);
  - `board-2.bin`. It holds board entry `bus=pci,qmi-chip-id=2` with the
    stock bdwlan.elf, and regdb entry `bus=pci` with the stock regdb. With
    SV/SD it adds the exact full name, and with VARIANT the `,variant=`
    form too.

The contents are identical to what the phone runs today. Only the location
changes, plus a real board-2.bin in place of the stub. The kernel looks in
`/lib/firmware/updates/` before `/lib/firmware/`, and per file it tries
uncompressed before `.zst`. No cmdline change is needed (`firmware_class.path`
would also work, but it takes a single directory and needs a cmdline edit).

Install (laptop, then phone; reboot instead of rebinding the driver, since
PCIe power-up depends on the HSI1/S2MPU sequence at boot):

```sh
cd ~/dev/jellespijker/phone/wifi-cal && ./build.sh "$SV" "$SD"     # SV/SD from the sysfs read above, e.g. 17cb 0108
DIR=hw2.1
tar -C build/hw2.1 -cf - . | tools/phone-ssh "install -d -m 755 /usr/lib/firmware/updates/ath11k/WCN6855/$DIR && tar -C /usr/lib/firmware/updates/ath11k/WCN6855/$DIR --no-same-owner -xf - && md5sum /usr/lib/firmware/updates/ath11k/WCN6855/$DIR/*"
tools/phone-ssh reboot
# after boot:
tools/phone-ssh "dmesg | grep -i -E 'ath11k.*(fw_build_id|board|failed)'"
```

(Run the `tar | tools/phone-ssh` line from the omamobile checkout. Use
`scp` to root@172.16.42.1 if phone-ssh does not forward stdin.)

Leave the existing `/usr/lib/firmware/ath11k/WCN6855/hw2.1/` alone for one
boot as a fallback. Once the boot is confirmed good, it may stay; it is
shadowed.

Rollback:

```sh
tools/phone-ssh "rm -rf /usr/lib/firmware/updates/ath11k && reboot"
```

### DT variant (optional, not needed for the override)

The binding (`qcom,ath11k-pci.yaml`) allows `qcom,calibration-variant` on
`pci17cb,1103`. ath11k reads it from the PCI device's of_node
(`ath11k_core_check_dt`), and r0s has a `wifi@0,0` node. It only matters if
our entry is ever merged into a shared board-2.bin, for example linux-firmware
upstream, where it keeps r0s apart from other 17cb:0108 designs. The
private override works without it, through the chip-id catch-all. If wanted,
in `exynos2200-r0s.dts`:

```dts
			wifi@0,0 {
				compatible = "pci17cb,1103";
				reg = <0x10000 0x0 0x0 0x0 0x0>;
				qcom,calibration-variant = "Samsung_Galaxy_S22";
```

The string must be at most 31 chars (`ATH11K_QMI_BDF_EXT_STR_LENGTH` 0x20).
Then rebuild with `./build.sh SV SD Samsung_Galaxy_S22`.

## 4. Other range factors

| Factor | Finding | Matters? |
|---|---|---|
| Band / network | Stock: `HomeNet-2G`, 2.4 GHz ch 1-3. Linux: `HomeNet-5G`, 5 GHz ch 36. | **Yes, the main cause** |
| NM retry limit | `connection.autoconnect-retries` defaults to 4. After that NM blocks the profile for ~5 min, so a short dropout looks like "Wi-Fi gone". | Yes |
| Calibration (BDF) | Already stock r0s (if the verify step confirms hw2.1). | No |
| TX power 20 dBm | This is the firmware's channel cap for the current channel: min(regulatory, CTL in BDF), reported via pdev stats (mac.c `ath11k_mac_handle_get_txpower`). The cfg80211 NL limits are 2.4 GHz 20 dBm and 5150-5250 23 dBm EIRP. Per-rate target power comes from the BDF and is lower. `iw set txpower` cannot raise it. | No lever |
| NO-OUTDOOR on 5150-5250 | Informational. cfg80211 does not block a client outdoors. | No |
| Chain mask | VHT-NSS 2 indoors means both chains are active. Stock ini only sets 1x1 masks for 1x1 mode. `bdwlan.elf1/2` are single-antenna factory variants that are not used. | No (check `iw phy` Available Antennas TX 0x3 RX 0x3) |
| Power save | Already off (`omarchy-wifi-powersave.conf`). | No |
| SAR backoff | Stock lowers power near the body. Linux sends no SAR, so it is never below stock. | No |

### NetworkManager / wpa_supplicant

NetworkManager has no per-profile `bgscan` setting. NM sets it itself:
`simple:30:-70:86400`, or `simple:30:-65:300` once more than one BSSID of the
SSID has been seen, which covers a dual-band SSID. A custom
`bgscan="simple:30:-70:3600"` therefore cannot be set through NM. Use one of
these instead:

```sh
# a) Always: don't give up reconnecting (0 = forever)
nmcli connection modify HomeNet-5G connection.autoconnect-retries 0

# b) If the stock network HomeNet-2G is yours: add it as the 2.4 GHz fallback (the user types the PSK on the phone)
nmcli --ask device wifi connect HomeNet-2G
nmcli connection modify HomeNet-2G connection.autoconnect-priority 0 connection.autoconnect-retries 0
nmcli connection modify HomeNet-5G connection.autoconnect-priority 10
#    NM does not hop while connected; when HomeNet-5G drops it takes HomeNet-2G, and goes back to 5 GHz on next disconnect.

# c) If HomeNet-5G also broadcasts on 2.4 GHz (check the nmcli list for CHAN 1-13):
#    wpa_supplicant already roams within the SSID (bgscan -65 dBm / 30 s).
#    To force range over speed:
nmcli connection modify HomeNet-5G 802-11-wireless.band bg     # rollback: 802-11-wireless.band ""
```

Optional, bigger change: switch NM to the iwd backend. iwd roams earlier
(`[General] RoamThreshold=-70`, `RoamThreshold5G=-76` in
`/etc/iwd/main.conf`) and handles 5 GHz to 2.4 GHz steering better. Test it
separately from everything above.

## 5. Test plan

Pick one fixed outdoor spot: the one where Linux dropped. Mark it, keep the
phone in the same orientation, and measure about 2 min per run.

```sh
IF=wlp1s0
nmcli -f IN-USE,SSID,CHAN,FREQ,SIGNAL dev wifi list --rescan yes
iw dev $IF link
iw dev $IF station dump | grep -E 'signal|tx bitrate|rx bitrate|tx retries|tx failed|beacon loss|beacon signal avg|connected time'
ping -c 120 -i 1 <gateway> | tail -3        # loss %
journalctl -u NetworkManager --since -5min | grep -E 'state change|disconnect|CTRL-EVENT'
```

Runs, all at the same spot:
1. Baseline: as today (HomeNet-5G on 5 GHz).
2. After the firmware move: expect the same numbers. This only checks
   that nothing regressed.
3. With `band bg` (or on HomeNet-2G): expect the 2.4 GHz signal 6-10 dB
   stronger and the link to hold.
4. Optional: stock Android at the same spot with the same SSID and band,
   for a direct comparison. Use Developer options > Wi-Fi verbose logging
   for RSSI.

Write down signal, signal avg, beacon signal avg, tx failed, beacon loss and
ping loss. A difference in signal of 3 dB or more between Linux and stock on
the **same** SSID and band would mean a real RF/calibration problem; only
then is the BDF worth looking at again.
