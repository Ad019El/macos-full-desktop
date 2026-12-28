# Changelog

## 0.2.0 (unreleased)

- `check`: tests the PC (hypervisor, CPU and AVX2, RAM, disk, Vulkan GPUs, battery, WSM) before
  anything is downloaded.
- `create`: hardware-based sizing, installs a reims-vgpu build if needed, creates the VM (macOS
  from Apple via reims-ctl) and boots the installer with printed steps.
- `finish`: removes the installer, turns the network back on after an offline install, and makes a
  desktop shortcut, a Start-menu / app-menu entry and a `start-NAME` command.
- `list` and `delete` (asks for the name first; removes launchers too).
- Linux: the taskset CPU list option is now `--pin-cpus`; `--cpus` is the VM's vCPU count.
- One-line install: `irm <raw url> | iex` (Windows) and `curl <raw url> | bash` (Linux) save the
  script to the bin folder, so `finish` has a file to copy for `start-NAME`. Running it again
  updates. `MFD_SELF_URL` picks a tag or a fork.
- `engine install` / `engine use`: a new reims-ctl's one-time update notice on stderr no longer
  ends the switch before it saves the engine, on Windows PowerShell 5.1.
- The VM folder is read from `reims-ctl show`'s `directory` line, so `backup`, `start`, `finish`
  and `clean --logs` keep finding the VM after reims-ctl 2026-12-28 changed `list`'s memory column
  from `12G` to `12 GB`.

## 0.1.0

- First version: `start [--full-desktop]`, `stop`, `status` and `cores` for Windows
  (PowerShell) and Linux (bash).
- Auto-detected paths with overrides; vm.toml backup before changes.
- `engine list|install|use|remove`: switch between reims-vgpu stable and nightly builds,
  SHA256-verified, with an OpenCore backup and update on each switch.
- `clean`: download cache, old engines, rotated logs, macOS installer downloads.
- `clean --dry-run`; `clean` keeps the engine in use and only deletes rotated QEMU logs.
- Performance-core detection and optional pinning; waits for QEMU instead of a fixed sleep.
