# Contributing

Thanks for helping! Changes should stay small and simple.

- **Scope:** checking the host, creating, launching, tuning and cleaning up reims-vgpu VMs by
  driving `reims-ctl`. Bugs in the VM,
  GPU, drivers or QEMU belong to [reims-vgpu](https://github.com/steelbrain/reims-vgpu) or
  [WSM](https://github.com/mxhm11cr/WSM).
- **Both platforms:** if you change `macos-desktop.ps1`, make the matching change in
  `macos-desktop.sh` (or say in the PR why it doesn't apply).
- **No hardcoded paths:** detect them, and let a flag or environment variable override.
- **Never commit** macOS images, installers, Apple firmware, keys, `vm.toml` files or logs.
- **Say how you tested:** OS, CPU and the commands you ran. Lint runs on every PR
  (PSScriptAnalyzer and shellcheck).

By contributing you agree your work is released under the [MIT License](LICENSE) and you
follow the [Code of Conduct](CODE_OF_CONDUCT.md).
