<!-- SPDX-License-Identifier: MIT -->
# omamobile-r0s-camera

The Galaxy S22's four cameras (S5KGN3 wide, S5K2LA ultrawide, S5K3K1 3x telephoto, IMX374 front) through libcamera's simple pipeline handler and software ISP, on the `gs201-csis` receiver driver ([device/r0s/CAMERAS.md](../../device/r0s/CAMERAS.md)).

- `modprobe.d/omamobile-r0s-camera.conf`: the camera drivers autoload from their DT nodes; soft dependencies load the S2MPB02 rails and the D/C-PHY first so fewer probes defer. The bring-up register-poke module stays off.
- `udev/rules.d/70-omamobile-r0s-dma-heap.rules`: the software ISP allocates from the DMA-BUF heaps, root-only by default.
- `wireplumber.conf.d/50-omamobile-r0s-cameras.conf`: Main, Ultrawide, Telephoto and Front camera names, the wide one first, and the raw CSIS video nodes hidden from PipeWire.

Sensor helpers and tuning (with contrast autofocus on the wide and telephoto cameras) are libcamera patch 0058 in `packages/libcamera`. A phone from the bring-up has `/etc/modprobe.d/omamobile-r0s-camera-test.conf`, which blacklists every camera module: remove it.
