# macos-full-desktop

A toolbox for running macOS in a VM on **Windows** and **Linux**, built on
[reims-vgpu](https://github.com/steelbrain/reims-vgpu) (its `reims-ctl`, QEMU build and virtual GPU).
It takes you from "can my PC do this?" to a desktop shortcut that starts macOS, and you don't
need [WSM](https://github.com/mxhm11cr/WSM). It also works with VMs WSM made.

![The full macOS desktop in one window on Windows](docs/desktop.png)

| GPU-accelerated WebGL at 60 fps | About This Mac (NVIDIA GPU through reims-vgpu) |
|---|---|
| ![WebGL aquarium at 60 fps in Safari](docs/webgl.png) | ![About This Mac](docs/about.png) |

## What's reims-ctl's and what this adds

`reims-ctl` does the real work: it downloads macOS from Apple, builds the OpenCore boot image
and runs QEMU with the virtual GPU. Started on its own, it shows the **whole macOS desktop in one
window**. WSM switches that window off (`REIMS_VGPU_WINDOW=0`) to show Mac apps one by one, and
this tool switches it back on for WSM's VMs.

On top of `reims-ctl`, this toolbox adds:

- **`check`**: tests the PC before anything is downloaded. It looks at the hypervisor (WHPX or KVM),
  the CPU (AVX2 included), RAM, free disk, Vulkan GPUs, battery and whether WSM is running.
- **`create`**: picks sensible sizes from your hardware (performance cores, half the RAM). It
  installs a reims-vgpu build if you have none, creates the VM and boots the macOS installer,
  with the installation steps printed for you.
- **`finish`**: once macOS is installed, it removes the installer and turns the network back on
  after an offline install. It also makes a **desktop shortcut**, a **Start-menu / app-menu entry**
  and a **`start-NAME` command**.
- **`start`**: full desktop, then **pins QEMU to the performance cores** of Intel hybrid CPUs,
  which noticeably reduces stutter. It waits for QEMU rather than sleeping a fixed time.
- **`engine`**: switches between reims-vgpu's **latest stable** and **nightly** builds,
  verifies each download against the release's SHA256SUMS, and backs up OpenCore on every switch.
- **`clean`**: removes downloads, old builds and old logs, with `--dry-run`.
- `stop`, `status`, `list`, `delete`, `cores`.

> The VM, the virtual GPU and all the hard work belong to reims-vgpu (and WSM, for
> its VMs). See [Credits](#credits).

## Use it with an AI agent

Coding agents (Claude Code, Codex, Cursor, ...) can run this for you. [AGENTS.md](AGENTS.md) has
the rules they should follow: check first, ask before downloading or deleting, and let you click
through the macOS installer. Copy this into your agent:

```text
Set up a macOS VM on this computer with https://github.com/Ad019El/macos-full-desktop
1. Clone the repo and read AGENTS.md and README.md first. Follow AGENTS.md's rules.
2. Run the `check` command (macos-desktop.cmd on Windows, macos-desktop.sh on Linux) and show me
   the result. If anything fails, tell me how to fix it and stop.
3. Tell me what `create` will download and how much disk it needs, and wait for my yes.
   Then create a VM named "mymac" with the latest macOS.
4. Tell me the installer steps to do in the macOS window, and wait until I say I'm on the desktop.
5. Run `finish mymac` and tell me where the shortcut and the start command are.
Never delete a VM, force-stop it, or run clean without --dry-run unless I ask.
```

## Requirements

**Windows**
- Windows 10 2004 or later / Windows 11, x64, with **Windows Hypervisor Platform** turned on
  (`check` tells you how).
- A CPU with virtualization turned on, AVX2 for macOS 13 and later, 8 GB RAM (16 GB+
  recommended), about 50 GB free disk, and a GPU driver with Vulkan.
- Windows PowerShell 5.1 or PowerShell 7. Nothing else: `create` downloads reims-vgpu for you.

**Linux**
- x86-64 with KVM (`/dev/kvm`, with your user in the `kvm` group), and a Vulkan driver.
- bash, `curl`, `sha256sum`, `tar`, and `taskset` (util-linux) for pinning.
- The reims-vgpu Linux builds are made on Ubuntu 26.04 (see their `THIRD-PARTY.txt`).

## Install

One line, no clone needed.

Windows (PowerShell):

```powershell
irm https://raw.githubusercontent.com/Ad019El/macos-full-desktop/main/macos-desktop.ps1 | iex
```

Linux:

```bash
curl -fsSL https://raw.githubusercontent.com/Ad019El/macos-full-desktop/main/macos-desktop.sh | bash
```

That saves `macos-desktop` to `%LOCALAPPDATA%\macos-full-desktop\bin` (Windows) or
`~/.local/bin` (Linux). On Windows it also goes on your PATH; on Linux, add `~/.local/bin` to
your PATH if it isn't already. From a new terminal the commands below are then
`macos-desktop check`, `macos-desktop create mymac`, ... Run the same line again to update.
Set `MFD_SELF_URL` to install from a tag or a fork instead of `main`.

Or clone it, which is the same tool with relative paths:

```powershell
git clone https://github.com/Ad019El/macos-full-desktop
cd macos-full-desktop
```

No installer. On Windows run `macos-desktop.cmd` (or the `.ps1`). On Linux:
`chmod +x macos-desktop.sh`. Paths with spaces are fine.

## Quick start: a new macOS VM

```powershell
.\macos-desktop.cmd check                    # can this PC run it?
.\macos-desktop.cmd create mymac             # latest macOS, sizes picked for you
#   -> follow the steps it prints in the macOS window (Disk Utility, then Install)
.\macos-desktop.cmd finish mymac             # after you reach the macOS desktop
```

After `finish`, start it from the **desktop shortcut "macOS (mymac)"**, the Start menu
(**macOS VMs**), or `start-mymac` in a new terminal. On Linux it's the same with
`./macos-desktop.sh`. It makes an app-menu entry, a desktop shortcut and `~/.local/bin/start-mymac`.

Installed with the one-liner? Use `macos-desktop check|create|finish` instead of the `.\...`
forms above; it is the same script.

`create` options:

| Option | Meaning |
|---|---|
| `-MacOS` / `--macos` | `tahoe`, `sequoia`, `26`, ... or `latest` (default) |
| `-DiskSize` / `--disk-size` | Disk size, default `128G` (it only uses what macOS fills) |
| `-Cpus` / `--cpus` | vCPUs (default: performance cores, or half the threads) |
| `-Memory` / `--memory` | RAM, e.g. `12G` (default: half your RAM, 4G to 16G) |
| `-Offline` / `--offline` | Full offline installer (13–20 GB) instead of the ~1 GB recovery image. The network stays off until `finish` |
| `-Gpu` / `--gpu` | GPU number or name from `reims-ctl gpus` |
| `-Resolution` / `--resolution` | Window size, e.g. `1600x900` |
| `-Lang` / `--lang` | Installer language, e.g. `en-US:0` |
| `-VmDir` / `--vm-dir` | Parent folder for the VM |
| `-SkipCheck`, `-NoStart` | Don't stop on failed checks / create without starting |

`finish` takes `-NoShortcut` (command only) and `-NoPath` (don't add the command folder to PATH).
`delete NAME` removes a VM, its disk and its launchers. It asks you to type the name first, unless
you pass `-Force`.

macOS is downloaded by `reims-ctl` **directly from Apple's servers**. This repository contains no
Apple software.

## Running an existing VM

```powershell
.\macos-desktop.cmd start --full-desktop     # full desktop + pin to P-cores
.\macos-desktop.cmd start --full-desktop --no-pin
.\macos-desktop.cmd status
.\macos-desktop.cmd stop                     # clean shutdown
.\macos-desktop.cmd stop --force             # power off now
.\macos-desktop.cmd cores                    # show detected core types
```

These act on `wsm-default` (WSM's VM) unless you pass `-Vm NAME` / `--vm NAME`. The shortcuts and
`start-NAME` commands made by `finish` already include the name.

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

### Linux

Linux uses the same commands: `./macos-desktop.sh start --full-desktop --vm myvm`.
On Linux, `--pin-cpus 0-7` sets your own CPU list and `--nice N` sets the priority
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
  reims-vgpu's issue tracker. This tool can't fix that.
- **GPU crashes (device lost).** Try a different GPU: `reims-ctl gpus`, then
  `reims-ctl set wsm-default --gpu N`.
- **Script blocked.** Use `macos-desktop.cmd`, which runs with `-ExecutionPolicy Bypass`,
  or run `Unblock-File .\macos-desktop.ps1`.
- **Logs:** `reims-ctl logs wsm-default`.

## Credits

- **[reims-vgpu](https://github.com/steelbrain/reims-vgpu)** by steelbrain
  (GPL-2.0-or-later OR LGPL-3.0-or-later): the virtual GPU, the macOS drivers, the QEMU build
  and `reims-ctl`, which creates and runs the VMs and downloads macOS from Apple.
- **[WSM](https://github.com/mxhm11cr/WSM)** by mxhm11cr (Apache-2.0): the Windows runtime
  whose VMs this tool also runs, and whose setup steps showed how a reims-ctl install fits
  together.

This project is a toolbox around `reims-ctl`: checks, sizing, launchers, core pinning, engine
switching and cleanup. All VM and GPU work belongs to those projects. It contains none of their
code; it only calls `reims-ctl` as a separate program.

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
