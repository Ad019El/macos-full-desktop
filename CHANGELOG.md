# Changelog

## 0.1.0 (unreleased)

- First version: `start [--full-desktop]`, `stop`, `status` and `cores` for Windows
  (PowerShell) and Linux (bash).
- Auto-detected paths with overrides; vm.toml backup before changes.
- `engine list|install|use|remove`: switch between reims-vgpu stable and nightly builds,
  SHA256-verified, with an OpenCore backup and update on each switch.
- `clean`: download cache, old engines, rotated logs, macOS installer downloads.
- `clean --dry-run`; `clean` keeps the engine in use and only deletes rotated QEMU logs.
- Performance-core detection and optional pinning; waits for QEMU instead of a fixed sleep.
