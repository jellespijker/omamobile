<!-- SPDX-License-Identifier: MIT -->
# omamobile-r0s-aquamarine

Aquamarine 0.16.0 with the Galaxy S22's two display patches, installed as
`/usr/lib/omamobile-r0s/libaquamarine.so.*` beside Omarchy's aquamarine. The
S22's session environment (`omamobile-device-r0s`) puts that directory first
on `LD_LIBRARY_PATH`; nothing else loads it. See the PKGBUILD header for what
each patch does and why, and `device/r0s/INSTALL.md` for where it fits.

Remove it only together with a GPU-less, simpledrm-less setup: without it the
S22's desktop shows its first frame and then stops updating.
