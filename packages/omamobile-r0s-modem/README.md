<!-- SPDX-License-Identifier: MIT -->
# omamobile-r0s-modem

The Galaxy S22's modem processor (CP, Shannon 5133AP) booted at start with its radio off, for GNSS: the Kepler GNSS core reaches its RF chip only through the CP ([device/r0s/MODEM.md](../../device/r0s/MODEM.md), [CELLULAR.md](../../device/r0s/CELLULAR.md) section 10).

- `r0s-modem.service` runs `r0s-modem-start` once per boot. It refuses unless `efs`, `sec_efs`, `cpefs` and `radio` are read-only and unmounted, copies the radio image and `efs/nv_data.bin` into `/run` (tmpfs, 0700), loads `exynos2200-cp` and asks it for `online`. The module sends `PWR_PHONE_STATE LPM` at ONLINE and resets the CP unless it confirms LPM; the script checks that confirmation, then deletes both copies. It writes no block device.
- A failed start leaves the CP off until the next reboot.
- Drop-ins make the Location switch (`omamobile-gnss.service`, `omamobile-gnss-nmea.service`) and the bundle's own `r0s-gnss*` units run the `gnss-r0s` stack, and only while the CP is online (`r0s-modem-online`).
- The stack itself (Samsung's gpsd and HAL from the owner's own firmware) is not in this package: `tools/r0s-install gnss` builds it on the computer.

No mobile data, SMS or calls. Remove the package (or `systemctl disable r0s-modem`) to keep the CP off; GNSS then refuses to start.
