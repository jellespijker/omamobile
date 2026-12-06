<!-- SPDX-License-Identifier: MIT -->
# omamobile-device-r0s

Omamobile system support for the Samsung Galaxy S22 (codename `r0s`, SM-S901B, Exynos 2200). Install guide and hardware status: [device/r0s/INSTALL.md](../../device/r0s/INSTALL.md).

| What | Where |
| --- | --- |
| USB gadget networking (172.16.42.1), power key, no suspend yet | `vendor/systemd/network`, `vendor/systemd/logind.conf.d`, `vendor/systemd/sleep.conf.d` |
| Drivers the DT doesn't load by itself (touch, thermal, RTC, fuel gauge, keys, haptics, cpufreq, Wi-Fi PCIe, C2 idle, USB-C) | `vendor/modules-load.d/omamobile-r0s.conf` |
| CPU/GPU clock caps, amplifiers without boost, Bluetooth held off | `vendor/modprobe.d/omamobile-r0s.conf` |
| Panel off/on with Hyprland's DPMS (`r0s-dpms-panel`), backlight access for the session | `bin/`, `vendor/udev/rules.d` |
| Session graphics: simpledrm with the patched Aquamarine (`omamobile-r0s-aquamarine`), the Xclipse GPU when it comes up (`r0s-gpu-enable`, `r0s-gpu-watchdog`) | `uwsm/env.d/20-omamobile-r0s-graphics` |
| Power profiles to CPU frequency limits (`r0s-power-profile`) | `bin/`, `vendor/systemd/system` |
| Sound: first-start mixer settings (`r0s-audio-defaults`), the microphones as a PipeWire source, 16-bit playback | `bin/`, `share/pipewire`, `share/wireplumber` |
| Lid switch (the hall sensors) ignored; desktop tools kept off every partition but userdata | `vendor/systemd/logind.conf.d`, `vendor/udev/rules.d` |
| `r0s-charge-fast`: the charger's input limit back to the bootloader's value after a restart | `bin/r0s-charge-fast` |

The Wi-Fi, GPU, audio DSP and haptics firmware are Samsung's: they are not in this package. `tools/r0s-install firmware` extracts them from the owner's own stock firmware.
