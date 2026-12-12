# Instructions for AI agents

You are helping a user run macOS in a VM with this toolbox (`macos-desktop.ps1` on Windows,
`macos-desktop.sh` on Linux). It drives `reims-ctl` from
[reims-vgpu](https://github.com/steelbrain/reims-vgpu). Read the README for every option.

## Commands

| Goal | Windows | Linux |
|---|---|---|
| Can this machine run it? | `.\macos-desktop.cmd check` | `./macos-desktop.sh check` |
| Create a VM and boot its installer | `.\macos-desktop.cmd create NAME` | `./macos-desktop.sh create NAME` |
| After macOS is installed: shortcut + start command | `.\macos-desktop.cmd finish NAME` | `./macos-desktop.sh finish NAME` |
| Start / stop / status | `start -Vm NAME -FullDesktop`, `stop -Vm NAME`, `status -Vm NAME` | `start --vm NAME --full-desktop`, `stop --vm NAME`, `status --vm NAME` |
| List VMs | `list` | `list` |
| Switch reims-vgpu build | `engine list`, `engine install stable\|nightly` | same |
| Free disk space | `clean --dry-run`, then `clean` | same |

No clone needed: on Windows `irm https://raw.githubusercontent.com/Ad019El/macos-full-desktop/main/macos-desktop.ps1 | iex`
and on Linux `curl -fsSL https://raw.githubusercontent.com/Ad019El/macos-full-desktop/main/macos-desktop.sh | bash`
save a copy to the bin folder; the commands above then run as `macos-desktop ...`.

## Workflow

1. Run `check` first and show the user the result. If anything is `[FAIL]`, explain the fix it
   prints (e.g. turning on Windows Hypervisor Platform, a BIOS setting, a GPU driver) and stop.
   Don't create a VM on a failed check.
2. Before `create`, tell the user what it will do and **ask for a yes**. It downloads about 1 GB
   (or 13–20 GB with `--offline`) from Apple and makes a disk that grows up to `--disk-size`
   (default 128G). Ask which macOS version they want if they haven't said (default: latest).
3. `create` opens the macOS installer in a window. **You can't click through it.** Tell the
   user to do the steps it prints: Disk Utility → erase the empty disk as APFS → quit → Install
   macOS on that disk → Setup Assistant. It takes 30–60 minutes and restarts a few times.
4. When the user says they see the macOS desktop, run `finish NAME`. Tell them where the
   shortcut and the `start-NAME` command are.

## Rules

- **Never run `delete`, `delete --force` / `-Force`, `stop --force`, or `clean` without
  `--dry-run` unless the user explicitly asked for it.** `delete` removes the macOS disk for good.
- Run `clean --dry-run` first and show the user what it would remove.
- `engine use` / `engine install` need the VM stopped and change its OpenCore image (a backup is
  made). Ask first.
- If WSM is running, ask the user to quit it (it hides the VM window). Don't kill it yourself.
- Don't change BIOS, Windows features, drivers or power settings yourself. Explain, and let
  the user do it.
- Stutter or freezes: check that the machine isn't in a battery-saver / low-power mode, keep core
  pinning on, and see the README's Tips and Troubleshooting sections.
- Problems inside the VM (graphics, audio, GPU crashes) belong to reims-vgpu's issue tracker,
  not to this repo.
- Never put macOS images, Apple firmware or a VM's serial number in a public place.
