# macos-full-desktop

A small PowerShell wrapper that starts a [WSM](https://github.com/mxhm11cr/WSM) /
[reims-vgpu](https://github.com/steelbrain/reims-vgpu) macOS VM on Windows with the
**whole macOS desktop in one window**, instead of WSM's one-window-per-app mode.

Made for **Windows** (`macos-desktop.ps1` / `.cmd`). A **Linux** version (`macos-desktop.sh`) is
included but **not tested on Linux yet**. See [Status](#status).

It also (optionally) pins QEMU to your CPU's performance cores, which on Intel hybrid
CPUs (P-cores + E-cores) noticeably reduces stutter.

> **This project only adds the wrapper.** The VM, the virtual GPU and all the hard work
> belong to WSM and reims-vgpu. See [Credits](#credits).

![The full macOS desktop in one window on Windows](docs/desktop.png)

| GPU-accelerated WebGL at 60 fps | About This Mac (NVIDIA GPU passed through reims-vgpu) |
|---|---|
| ![WebGL aquarium at 60 fps in Safari](docs/webgl.png) | ![About This Mac](docs/about.png) |

## What it does

- Finds `reims-ctl.exe` and WSM's VM folders automatically (flags override them).
- `start --full-desktop`: backs up `vm.toml`, sets `REIMS_VGPU_WINDOW=1` with
  `reims-ctl set`, and starts the VM.
- Waits for the QEMU process to appear (no fixed sleep), then pins it to the
  performance cores and sets its priority. Skipped on non-hybrid CPUs or with `-NoPin`.
- `stop` and `status` commands; `cores` shows what was detected.
- `engine`: install and switch between reims-vgpu's **latest stable** and **nightly**
  builds (or any release tag). It checks each download against the release's SHA256SUMS.
- `clean`: removes the download cache, and if you ask, old engines, old logs and macOS installer
  downloads.

## Status

What has actually been run, and where:

| | Windows 11, Intel Core Ultra (hybrid), NVIDIA | Linux |
|---|---|---|
| Full desktop in one window (`REIMS_VGPU_WINDOW=1`) | ✅ used daily (set by hand, before this script) | untested |
| Performance-core detection (`cores`) | ✅ | untested |
| `status`, error messages | ✅ | untested |
| `engine list`, `engine install` (download + SHA256 + unpack) | ✅ | `engine list` only |
| `clean`, `clean --dry-run` | ✅ on test folders | ✅ on test folders (bash on Windows) |
| `start`, `stop`, pinning after start | ⚠️ not yet run through this script | untested |
| `engine use` / switching on a real VM (`update-opencore`) | ⚠️ not yet run | untested |
| AMD CPUs, PowerShell 7 | untested | untested |

Reports from other machines are very welcome. Please open an issue.

## Requirements

**Windows**
- Windows 10/11 x64 with **Windows Hypervisor Platform** turned on.
- A macOS VM set up with WSM (default VM name `wsm-default`), or with reims-ctl directly.
- `reims-ctl.exe` from a [reims-vgpu release](https://github.com/steelbrain/reims-vgpu/releases)
  (or the one WSM installs).
- Windows PowerShell 5.1 or PowerShell 7.

**Linux** (untested)
- KVM (`/dev/kvm`) and a macOS VM made with reims-ctl (WSM is Windows-only, so pass
  `--vm NAME` for your VM's name).
- `reims-ctl` on `PATH`, `--reims-ctl PATH`, or installed with `engine install`. Also bash, `curl`,
  `sha256sum` and `tar`, plus `taskset` (util-linux) for pinning.

## Install

```powershell
git clone https://github.com/Ad019El/macos-full-desktop
cd macos-full-desktop
```

No installer. On Windows run `macos-desktop.cmd` (or the `.ps1`). On Linux:
`chmod +x macos-desktop.sh`. Paths with spaces are fine.

## Usage

```powershell
.\macos-desktop.cmd start --full-desktop     # full desktop + pin to P-cores
.\macos-desktop.cmd start --full-desktop --no-pin
.\macos-desktop.cmd status
.\macos-desktop.cmd stop                     # clean shutdown
.\macos-desktop.cmd stop --force             # power off now
.\macos-desktop.cmd cores                    # show detected core types
```

### Switching engines (stable / nightly)

```powershell
.\macos-desktop.cmd engine list               # in use, installed, and newest stable/nightly
.\macos-desktop.cmd engine install stable     # download, verify, install, switch
.\macos-desktop.cmd engine install nightly
.\macos-desktop.cmd engine use 2026-12-07.abc5591   # switch back to one already installed
.\macos-desktop.cmd engine remove 2026-12-09.e32ef4a
```

- Builds go in `%LOCALAPPDATA%\macos-full-desktop\engines` (Linux:
  `~/.local/share/macos-full-desktop/engines`). Change it with `-EngineDir` or `MFD_ENGINE_DIR`.
- Switching needs the VM stopped. It backs up the VM's `opencore.qcow2`, then runs
  `reims-ctl update-opencore` so the macOS drivers match the engine. The Mac's identity
  stays the same.
- Once you install an engine here, the tool uses it over WSM's own reims-ctl. `-ReimsCtl` still
  overrides it.
- Nightly builds are pre-releases, and upstream deletes them after 7 days. They can break things
  (e.g. one nightly crashed an Intel iGPU that the stable build ran fine). Keep a stable
  build installed so you can switch back.
- The Linux builds are made on Ubuntu 26.04 and need its libraries (see `THIRD-PARTY.txt` in the
  build). Upstream's supported install is still building from source.

### Cleaning up disk space

```powershell
.\macos-desktop.cmd clean --dry-run        # only show what would be removed (try this first)
.\macos-desktop.cmd clean                  # download cache + half-finished installs, lists macOS installers
.\macos-desktop.cmd clean --old-engines    # also every engine except the one in use
.\macos-desktop.cmd clean --logs           # also rotated QEMU logs (qemu.1.log ...)
.\macos-desktop.cmd clean --installers NAME   # delete a macOS installer download (asks first)
```

`clean` never touches your VM disk (`disk.qcow2`), firmware or settings. It only removes files in
its own engine folder, rotated `qemu.N.log` files, and installers that you name. It keeps the
engine in use and doesn't remove any engines if none is selected. Run it with `--dry-run` first.

### Linux (untested)

Linux uses the same commands: `./macos-desktop.sh start --full-desktop --vm myvm`.
On Linux, `--cpus 0-7` sets your own CPU list and `--nice N` sets the priority
(negative values need root; otherwise it's skipped with a warning).

Options (PowerShell `-Name` or `--name` style):

| Option | Meaning |
|---|---|
| `-Vm` / `--vm` | VM name (default `wsm-default`) |
| `-ReimsCtl` / `--reims-ctl` | Path to `reims-ctl.exe` (or set `REIMS_CTL_EXE`) |
| `-ConfigDir` / `--config-dir` | reims-ctl config folder (or `REIMS_CTL_CONFIG_DIR`) |
| `-DataDir` / `--data-dir` | reims-ctl data folder (or `REIMS_CTL_DATA_DIR`) |
| `-NoPin` / `--no-pin` | Don't change QEMU's CPU affinity |
| `-AffinityMask` / `--affinity` | Use your own mask, e.g. `0xFF` |
| `-Priority` / `--priority` | `Normal`, `AboveNormal` (default), `High` |
| `-WaitTimeout` / `--wait-timeout` | Seconds to wait for QEMU (default 180) |
| `-EngineDir` / `--engine-dir` | Where engine builds are kept |
| `-KeepZip` / `--keep-zip` | Keep the downloaded archive after installing |
| `-OldEngines`, `-Logs`, `-Installers` | What `clean` also removes |

On Windows, when no flag or environment variable is given, it uses WSM's folders if
they exist, and otherwise leaves reims-ctl on its own defaults:
`%LOCALAPPDATA%\Programs\WSM\runtime\config\reims-ctl`,
`%LOCALAPPDATA%\Programs\WSM\runtime\reims-ctl`, and `reims-ctl.exe` on `PATH` or in
`%LOCALAPPDATA%\Programs\WSM\cache\cargo\bin`.

To go back to WSM's per-app windows: `reims-ctl set wsm-default --env REIMS_VGPU_WINDOW=0`
(or restore one of the `vm.toml.*.bak` backups).

## Tips that helped (tested on one Intel hybrid laptop)

These come from getting a smooth VM on one Core Ultra laptop with an NVIDIA GPU. Your
results may differ.

1. **Quit WSM before starting full-desktop mode.** WSM hides reims-vgpu's window.
2. **Pin QEMU to the performance cores** (on by default). Running on E-cores only, or
   too few P-cores, gave heavy stutter.
3. **Turn off low-power / battery-saver power modes.** One of these caused full freezes.
4. **Pick the GPU that works.** If one GPU gives "device lost" freezes, list them with
   `reims-ctl gpus` and switch: `reims-ctl set <vm> --gpu N`. On that laptop the latest
   nightly crashed the Intel iGPU, but the NVIDIA GPU worked.
5. **Give the VM enough, not everything:** e.g. `reims-ctl set <vm> --cpus 12 --memory 12G`
   on a 22-thread, 32 GB machine.
6. **Exclude the VM folder from Windows Defender** (Windows Security → Virus & threat
   protection → Exclusions): the folder with `disk.qcow2`, and optionally the process
   `qemu-system-x86_64.exe`. That stops Defender scanning the disk image as it changes.
7. **Turn VM logging down** when things work: `reims-ctl set <vm> --log-level warn`.

## Troubleshooting

- **The window never appears.** Quit WSM completely (including its background `wsmd`
  process). It takes over reims-vgpu's window and hides it.
- **"No VM named wsm-default".** reims-ctl is looking in the wrong folders. Pass
  `-ConfigDir` / `-DataDir`, or check `reims-ctl list`.
- **"already runs".** Run `stop` first, or `status` to see it.
- **Stutter / low FPS.** Make sure Windows isn't in a battery-saver or low-power profile.
  Keep pinning on. On Windows (WHPX) the frame rate is lower than on Linux/KVM; see
  reims-vgpu's issue tracker. This wrapper can't fix that.
- **GPU crashes (device lost).** Try a different GPU: `reims-ctl gpus`, then
  `reims-ctl set wsm-default --gpu N`.
- **Script blocked.** Use `macos-desktop.cmd`, which runs with `-ExecutionPolicy Bypass`,
  or run `Unblock-File .\macos-desktop.ps1`.
- **Logs:** `reims-ctl logs wsm-default`.

## Credits

- **[WSM](https://github.com/mxhm11cr/WSM)** by mxhm11cr (Apache-2.0): the Windows
  runtime that sets up and runs the macOS VM.
- **[reims-vgpu](https://github.com/steelbrain/reims-vgpu)** by steelbrain
  (GPL-2.0-or-later OR LGPL-3.0-or-later): the virtual GPU, macOS drivers, the QEMU
  build and `reims-ctl`.

This project only adds the full-desktop wrapper script. All VM and GPU work belongs to
those projects. It contains none of their code; it only calls `reims-ctl` as a
separate program.

## Legal

- Apple's macOS license agreement only allows macOS to run on Apple-branded hardware.
  Running it on other hardware may break that license. Check it yourself.
- This repository contains **no Apple software**: no macOS images, firmware, keys or
  installers.
- You are responsible for how you use it.
- The screenshots show Apple's macOS interface. They're here only to show what the tool does.
- Not affiliated with or endorsed by Apple Inc., WSM or reims-vgpu. macOS is a trademark
  of Apple Inc.

## License

[MIT](LICENSE)
