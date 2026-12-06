<!-- SPDX-License-Identifier: MIT -->
# r0s GPU test harness (WS-T)

Scripts the integrator runs from the laptop to bring up and test the Xclipse
920 on the Galaxy S22 ([SPEC](../SPEC.md), [PLAN](../PLAN.md)). They live
outside the repository, next to the other local r0s helpers, in
`~/omamobile-kernel/`:

| Script | What it does |
|---|---|
| `r0s-gpu-deploy.sh KERNEL_OUT [DTB]` | Builds the module tarball, installs the full set, stages GPU firmware, blacklists the GPU driver at boot, packs both images with `R0S_DTB` (default `exynos2200-r0s-gpu`), flashes through `r0s-cycle.sh`, waits for ssh, prints the release and the fault count |
| `r0s-gpu-stage.sh MODULE [PARAM=VALUE ...]` | Loads one module with a staged parameter (`stop_after=N`, `seq_stop_after=N`), with a kernel-log stream to the laptop, a `/dev/kmsg` marker and hang detection; after a reset it saves pstore and the previous boot's journal |
| `r0s-gpu-smoke.sh` | Once amdgpu has bound: render node, ring and IB tests, `vulkaninfo`, an offscreen cube, EGL, optionally the desktop; thermal and battery log every 5 s, abort above 75 °C |
| `r0s-gpu-collect.sh` | Read-only snapshot of the GPU-related state into a run folder |
| `r0s-gpu-lib.sh` | Shared helpers (sourced, not run) |

Every script takes `--dry-run` (prints each local and remote command, runs
none, touches no phone), `--host ADDR` and `-h`. Every script is `bash -n` and
`shellcheck -x` clean.

Logs go to `~/android/reference/r0s-gpu/runs/<yyyymmdd-hhmmss>-<what>/`,
outside the repository. Quote the lines that matter in `device/r0s/NOTES.md`,
never whole logs, and check them for identifiers first.

## Setup

- The phone answers over USB at `172.16.42.1` (root, the key in
  `~/.ssh/omamobile_ed25519`). `--host`, or `R0S_HOST`, points the scripts at
  another address, Wi-Fi for example. Flashing (`r0s-cycle.sh`) always uses USB.
- Optional environment: `R0S_SSH_KEY`, `R0S_GPU_RUNS` (run folders),
  `R0S_GPU_FW` (firmware folder for deploy), `KB` (`~/omamobile-kernel`),
  `OMAMOBILE` (this checkout), `KERNEL_DIR` (when `KERNEL_OUT/source` does not
  point at the tree).
- On the phone: the battery gauge (`max17042_battery`) and the thermal driver
  (`gs101_acpm_tmu`) loaded, as `r0s-return.sh` sets up. Optional user space:
  `vulkan-tools` (`vulkaninfo`, `vkcube`), `vkmark`, `mesa-utils` (`eglinfo`).

## Usage

### Deploy a build

```sh
~/omamobile-kernel/r0s-gpu-deploy.sh --dry-run --fw ~/android/reference/r0s-gpu/fw \
    ~/omamobile-kernel/out-gpu-integration
~/omamobile-kernel/r0s-gpu-deploy.sh --fw ~/android/reference/r0s-gpu/fw \
    ~/omamobile-kernel/out-gpu-integration            # asks before flashing
```

- The GPU firmware folder holds the extracted image (WS-F, ADR-3), for
  example `xclipse920_unified.bin`; its files are copied into
  `/usr/lib/firmware/amdgpu/` and checked by sha256.
- `/etc/modprobe.d/omamobile-r0s-gpu-bringup.conf` gets `blacklist amdgpu`
  (`--blacklist "amdgpu xclipse_fwtest"` for more, `""` for none), because the
  GPU DTB enables the node and the driver must only load by hand. If amdgpu
  is built in, the script says so and asks: a blacklist cannot hold it.
- The record (release, DTB, image and firmware sums, the after-boot check)
  goes to `runs/<time>-deploy-<dtb>/`.

### Load a module in stages

```sh
r0s-gpu-stage.sh xclipse_fwtest stage=1                  # no stop parameter: one load
r0s-gpu-stage.sh --watchdog amdgpu stop_after=3          # stage 3 only
r0s-gpu-stage.sh --walk 1..6 amdgpu stop_after=1 dyndbg=+p
r0s-gpu-stage.sh --after-reset                           # collect after a hang it did not see end
```

For each stage: `sync`, a marker `r0s-gpu-stage <time> <module> stage=N:
modprobe …` in `/dev/kmsg`, `modprobe`, then the kernel log from the marker,
`modprobe-exit=`, `new-faults=` and what each of the module's drivers bound.
Results: `stage-N.txt`, `kmsg.log` (the laptop-side stream, laptop time on
every line), `result.txt`.

- A module that is already loaded is refused (one change per boot) unless
  `--allow-loaded`.
- `--walk A..B` runs the stop parameter from A to B in one boot, with `rmmod`
  between steps; it stops at the first non-zero exit, new fault, failed
  `rmmod` or hang.
- `modprobe` past `--timeout` (90 s) with the phone still answering: the
  modprobe stack is saved (`stuck-N.txt`); reboot before the next test.
- The phone not answering three fresh logins: **"phone stopped answering at
  stage N"**, the last streamed kernel lines, then a wait of up to
  `--reset-wait` (600 s) for it to come back, a new boot id check, and the
  pstore files and the previous boot's journal tail in `after-reset/`.
- `--watchdog` arms `/dev/watchdog0` with a feeder loop (stopped by PID at
  the end). Whether this phone's kernel has a working watchdog is not
  established; the script says so when there is none.

### Smoke test (M2 and later)

```sh
r0s-gpu-smoke.sh                       # node, rings, ib, vulkan, vkcube 600 frames, egl
r0s-gpu-smoke.sh --only node,rings,ib  # M2
r0s-gpu-smoke.sh --soak 600            # M3: ten minutes of cube
r0s-gpu-smoke.sh --desktop             # M4: also check Hyprland
```

- Every step runs under `timeout`, on cpu0-1 at nice 10 (`--cpus`), and is
  followed by a check of the kernel log since the run's marker for
  `amdgpu.*ring.*timeout`, `ring … timeout`, `amdgpu_job_timedout`,
  `GPU reset`, `GPU recovery`, `Unable to handle` and `Internal error`. A hit
  fails the step and skips the rest.
- `ib` reads `amdgpu_test_ib` in amdgpu's debugfs folder: an IB test on every
  ring, now. `rings` reports the ring and IB tests amdgpu logged at probe and
  the `amdgpu_ring_*` files.
- `vkcube` runs only when `vulkaninfo` shows a GPU device: a cube on llvmpipe
  is a CPU load test, and CPU load resets this phone. The runner is `vkcube
  --wsi headless` if this vkcube has a headless WSI, else `vkmark --winsys
  headless`, else (only with `--on-screen`, which changes the screen: tell the
  user first) vkcube in the user's Wayland session. `--vk-cmd 'CMD'`
  replaces it.
- The monitor writes `T <epoch> <zone>=<m°C> … bat=<%> cur_mA=<mA>` every 5 s
  into `thermal.log` and stops the running step and all later ones when any
  zone passes 75 °C (`--temp-limit` can only lower it without `--force`) or
  the battery falls below 45 %. The highest reading per zone is printed at
  the end. Thermal zone types with `g3d` or `gpu` in the name are named
  separately in `zones.txt`; `--ignore-zone TYPE` leaves a broken zone out.
- Lines: `RESULT <step> PASS|FAIL|SKIP|INFO (why)`, and `ABORT: …`. The script
  exits non-zero on any FAIL or ABORT.

### Collect

```sh
r0s-gpu-collect.sh --label after-m0
```

Saves `dmesg.txt`, `journal.txt`, `journal-boots.txt`,
`journal-prev-tail.txt`, `pstore/`, `lsmod.txt`, `module-params.txt`,
`modprobe-d.txt`, `pm_genpd_summary.txt`, `power-domains-g3d.txt`,
`runtime-pm.txt`, `clk-g3d.txt`, `thermal.txt`, `power-supply.txt`, `dri.txt`,
`dt-gpu.txt`, `dt-reserved-memory.txt`, `iomem-gpu.txt`, `firmware.txt`,
`debugfs-dri-names.txt` and `summary.txt`.

The g3d clocks are listed with their enable and prepare counts. Their
**rates are read only when a g3d power domain reads on** in `pm_genpd`, or
with `--clk-rates`: a rate read of a clock whose CMU is unpowered can abort
the SoC. The full `clk_summary` (every clock's rate) is saved only with
`--clk-summary`, for the same reason. Nothing reads GPU registers or amdgpu's
debugfs files; only their names are listed.

## Expected markers per milestone

Lines from mainline amdgpu are as mainline prints them. Lines from the work
streams' own test modules are set by those streams: each delivery's test
script names them (PLAN "Definition of done", item 3), and this table is
updated when it lands. The stage script's summary filter shows lines with
`amdgpu`, `xclipse`, `drm`, `gpu`, `g3d`, `ring`, `firmware`, `rlc`, `warn`,
`error` or `fail`, so test modules should use one of those words.

| Milestone | Run | Pass | Fail |
|---|---|---|---|
| M0 Power | `r0s-gpu-stage.sh` with WS-P's test (power on, ID read, off, on); `r0s-gpu-collect.sh` before and after | the g3d domain `on` in `power-domains-g3d.txt`; the test module's GC ID line with a plausible non-zero value; a second off/on with the phone still answering; `new-faults=0` | "phone stopped answering at stage N" (the first GPU register access before the domain is really up, SPEC §5); `SError`, `Unable to handle`, `Internal error`; an ID of 0 or 0xffffffff |
| M1 Firmware | stage WS-F's `xclipse_fwtest`, then amdgpu up to the RLC stage | no `Direct firmware load for amdgpu/… failed`; the SMC 0x82000520 call returning success in WS-F's log line; RLC and CP reported running by WS-C's stage line | `failed with error -2` (firmware not staged: `--fw`); a non-zero SMC return; mainline's `rlc autoload: gc ucode autoload timeout`; a hang at the RLC stage |
| M2 Kernel driver | `r0s-gpu-stage.sh amdgpu` without a stop parameter, then `r0s-gpu-smoke.sh --only node,rings,ib` | `[drm] Initialized amdgpu … on minor N`; `RESULT node PASS (/dev/dri/renderD128)`; `RESULT rings PASS`; `RESULT ib PASS` (`ib ring tests passed.`) | `*ERROR* ring gfx_0.0.0 test failed`; `IB test failed on …`; `amdgpu: probe … failed`; any hang line |
| M3 Vulkan | `r0s-gpu-smoke.sh --soak 600` | `RESULT vulkan PASS (<deviceName with Xclipse 920>)`, driver RADV; `RESULT vkcube PASS (600s soak …)`; no hang line; every zone under 75 °C in `thermal.log` | `RESULT vulkan FAIL (no GPU Vulkan device …)`; `ring gfx_0.0.0 timeout`; `GPU reset`; `ABORT:` |
| M4 Desktop | `r0s-gpu-smoke.sh --desktop`, then `r0s-gpu-collect.sh` | `RESULT desktop PASS`: Hyprland holds a `renderD` file and maps radeonsi or zink; touch still listed by Hyprland; Wi-Fi up; no `ufshcd` error or `I/O error` in `dmesg.txt` | `RESULT desktop FAIL (Hyprland is not on the GPU)` (still on llvmpipe or swrast); any regression above |

M5 (frequency scaling and idle power) is not covered yet.

## Safety rules the scripts follow

- **Full module tarball after every kernel rebuild, never single `.ko`
  files.** Mixing modules from two builds oopsed before. Deploy replaces
  `/usr/lib/modules/<release>` as a whole and runs `depmod`.
- **One change per boot.** Stage refuses a module that is already loaded
  unless told otherwise; `--walk` is the one deliberate exception and stops
  at the first sign of trouble.
- **The GPU driver never loads at boot during bring-up.** Deploy writes the
  blacklist before it flashes a DTB that enables the node, and warns when the
  driver is loaded right after boot anyway.
- **Battery above 50 % and on a charger for GPU tests.** Stage and smoke read
  `/sys/class/power_supply/max170xx_battery/capacity` and refuse otherwise;
  `--force` overrides. Storage faults were seen at 10 %.
- **Heat and CPU load are limited.** Smoke aborts above 75 °C or under 45 %
  battery, runs test programs on cpu0-1 at nice 10, and never runs the cube on
  llvmpipe. This kernel has no cpufreq or thermal control for the chip, and a
  six-job build reset the phone.
- **No `pkill -f`, no `killall`.** A pattern can match the script's own ssh
  command line. Remote processes are stopped by PID (the watchdog feeder, a
  step under `timeout`) or by closing their input (the kernel-log stream).
- **Never read `/sys/kernel/debug/pinctrl/*/pins`**: it restarted this
  phone. No script reads pinctrl debugfs.
- **No PMU register reads from user space, and no `r0s-rd` of GPU or G3D
  registers before the power domain is known to be on.** One read of an
  unpowered block aborts the SoC. Collect reads only bookkeeping (pm_genpd,
  clock counts) unless asked.
- **The phone's clock is set from the laptop** (`date -s @<laptop time>`) at
  the start of every script and after every reset: it runs about 5 % slow.
- **Scripts go to the phone on stdin** (`bash -s`, functions sent with
  `declare -f`, the call reading `/dev/null`), never as heredocs inside a
  single-quoted remote command, which sometimes failed silently.
- **Kernel log first, then the hardware.** Stage and smoke stream `dmesg -w`
  to the laptop before the first load, and `sync` before each marker.
- **Flashing asks first.** Deploy asks for a typed `yes` before
  `r0s-cycle.sh` (`--yes` skips it, for runs the user has already approved).
- **A phone that has stopped answering gets no more commands.** The scripts
  only probe with fresh logins and wait. If it does not come back, ask the
  user to force a restart; the r0s has one set of boot partitions, so it
  restarts into the same kernel. Then run `r0s-gpu-stage.sh --after-reset`.

## Open points

- Whether the r0s kernel has a working hardware watchdog (`--watchdog`).
- pstore has held no record after any reset so far (NOTES 2026-12-04); the
  scripts save it anyway.
- Whether the installed `vkcube` has a headless WSI; if not, install `vkmark`
  or pass `--vk-cmd`.
- The g3d thermal zone's name under the thermal driver; the abort watches
  every zone either way.
- The M0, M1 and part of the M2 markers are placeholders until WS-P, WS-F and
  WS-C deliver their test scripts.
