# macos-full-desktop

A small PowerShell wrapper that starts a [WSM](https://github.com/mxhm11cr/WSM) /
[reims-vgpu](https://github.com/steelbrain/reims-vgpu) macOS VM on Windows with the
**whole macOS desktop in one window**, instead of WSM's one-window-per-app mode.

Works on **Windows** (`macos-desktop.ps1` / `.cmd`) and **Linux** (`macos-desktop.sh`).

It also (optionally) pins QEMU to your CPU's performance cores, which on Intel hybrid
CPUs (P-cores + E-cores) noticeably reduces stutter.

> **This project only adds the wrapper.** The VM, the virtual GPU and all the hard work
> belong to WSM and reims-vgpu. See [Credits](#credits).

![screenshot](docs/screenshot.png)
<!-- TODO: add a screenshot at docs/screenshot.png -->

## What it does

- Finds `reims-ctl.exe` and WSM's VM folders automatically (flags override them).
- `start --full-desktop`: backs up `vm.toml`, sets `REIMS_VGPU_WINDOW=1` with
  `reims-ctl set`, and starts the VM.
- Waits for the QEMU process to appear (no fixed sleep), then pins it to the
  performance cores and sets its priority. Skipped on non-hybrid CPUs or with `-NoPin`.
- `stop` and `status` commands; `cores` shows what was detected.

## Requirements

**Windows**
- Windows 10/11 x64 with **Windows Hypervisor Platform** turned on.
- A macOS VM set up with WSM (default VM name `wsm-default`), or with reims-ctl directly.
- `reims-ctl.exe` from a [reims-vgpu release](https://github.com/steelbrain/reims-vgpu/releases)
  (or the one WSM installs).
- Windows PowerShell 5.1 or PowerShell 7.

**Linux**
- KVM (`/dev/kvm`) and a macOS VM made with reims-ctl (WSM is Windows-only, so pass
  `--vm NAME` for your VM's name).
- `reims-ctl` on `PATH` (or `--reims-ctl PATH`), bash, and `taskset` (util-linux) for pinning.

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
- Not affiliated with or endorsed by Apple Inc., WSM or reims-vgpu. macOS is a trademark
  of Apple Inc.

## License

[MIT](LICENSE)
