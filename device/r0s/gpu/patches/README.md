<!-- SPDX-License-Identifier: MIT -->
# Xclipse 920 Mesa for the Galaxy S22 (optional)

The S22's desktop renders on the CPU by default. These patches add the
Exynos 2200's Xclipse 920 GPU to Mesa's RADV (Vulkan) and radeonsi (GL), for
the kernel's amdgpu platform driver on branch `r0s/daily`
([PLAN.md](../PLAN.md), [HW.md](../HW.md), [UAPI.md](../UAPI.md)). With a
build in `/opt/mesa-xclipse`, `omamobile-device-r0s`'s `r0s-gpu-enable` loads
amdgpu at boot and, if it comes up cleanly, Hyprland composites on the GPU
(through `omamobile-r0s-aquamarine`'s `AQ_RENDER_DEVICE`); `r0s-gpu-watchdog`
falls back to the CPU for the rest of the boot if the GPU hangs. It is not a
package yet: build and install it by hand, or leave it out.

| Series | Base | What |
| --- | --- | --- |
| `mesa/0001-0011` | Mesa `fa7cf3171a1` (main, 2026-12) | platform-bus amdgpu, the chip's id, its GFX11 texture/CB/DB programming behind a GFX10.3 front end, RADV and radeonsi support, a drm-shim device, then the hang fixes found on the phone (no private SDMA queue, GE_PC_ALLOC, no async compute for internal work). 0005 and 0006 derive from JimVulkan's radv-xclipse (MIT), as their messages say |
| `libdrm/0001` | libdrm `92e145ce` | the chip's name in `amdgpu.ids` (cosmetic) |

Build (aarch64, ACO only, no LLVM), then install under `/opt/mesa-xclipse`:

```sh
git clone https://gitlab.freedesktop.org/mesa/mesa.git && cd mesa
git checkout -b xclipse fa7cf3171a1 && git am /path/to/omamobile/device/r0s/gpu/patches/mesa/*.patch
meson setup build -Dvulkan-drivers=amd -Dgallium-drivers=radeonsi,zink -Dplatforms=wayland \
  -Dglx=disabled -Dglvnd=enabled -Dllvm=disabled -Dvideo-codecs= -Dlmsensors=disabled \
  -Dlibunwind=disabled -Dvalgrind=disabled -Dbuildtype=release -Db_ndebug=true --prefix=/opt/mesa-xclipse
ninja -C build && sudo ninja -C build install
```

On the phone itself use `taskset -c 0,1 ninja -C build -j2`: more jobs heat it
until it resets. A cross build from a laptop needs an Arch Linux ARM sysroot
(libdrm, wayland, wayland-protocols, libglvnd, libxshmfence) and the same
`wayland-scanner` version as the sysroot's libwayland.

The GPU also needs its firmware, Samsung's signed unified image from the
phone's own `vendor_boot` (`tools/r0s-install firmware` puts it at
`/usr/lib/firmware/amdgpu/xclipse920_unified.bin`); the copy in Samsung's GPL
kernel source is older and the hypervisor refuses it.

Opt out at any time with `touch /etc/omamobile/gpu-off` (then restart the
session); remove `/opt/mesa-xclipse` to drop it.
