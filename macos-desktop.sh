#!/usr/bin/env bash
# macos-desktop.sh: Linux version of macos-desktop.ps1.
# Checks the machine, creates and installs reims-vgpu macOS VMs (macOS comes straight from
# Apple), runs them with the full desktop in one window, and optionally pins QEMU to the
# CPU's performance cores.
set -euo pipefail

VM="wsm-default"; FULL=0; PIN=1; FORCE=0; MASK=""; NICE=-5; WAIT=180
REIMS_CTL="${REIMS_CTL_EXE:-}"
ENGINE_DIR="${MFD_ENGINE_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/macos-full-desktop/engines}"
OLD_ENGINES=0; LOGS=0; DRY=0; INSTALLERS=""; KEEP_ZIP=0; POS=(); VM_GIVEN=0
MACOS=latest; DISK_SIZE=128G; VCPUS=""; MEMORY=""; OFFLINE=0; GPU=""; RESOLUTION=""; LANG_KBD=""
VM_DIR=""; SKIP_CHECK=0; NO_START=0; NO_SHORTCUT=0; NO_PATH=0
REPO="steelbrain/reims-vgpu"
# One-line install source (curl ... | bash). MFD_SELF_URL points it at a tag or a fork.
SELF_URL="${MFD_SELF_URL:-https://raw.githubusercontent.com/Ad019El/macos-full-desktop/main/macos-desktop.sh}"

die()  { echo "error: $*" >&2; exit 1; }
warn() { echo "warning: $*" >&2; }

# This script's own file, when it has one. Piped, ${BASH_SOURCE[0]} is empty and $0 is the shell.
SELF="$(readlink -f "${BASH_SOURCE[0]:-}" 2>/dev/null || true)"
[ -n "$SELF" ] && [ -f "$SELF" ] || SELF=""
case "$(basename "${SELF:-shell}")" in bash|sh|dash|zsh|ksh) SELF="" ;; esac
ME="${SELF:-macos-desktop}"

usage() {
cat <<U
Usage: ${ME:-$0} <command> [options]

Set up a new VM:
  check                 can this machine run a macOS VM? (nothing is downloaded)
  create [NAME]         check, install an engine if needed, download macOS from Apple,
                        create the VM (default name: macos) and boot its installer
    --macos VERSION     tahoe, sequoia, 26, latest (default: latest)
    --disk-size SIZE    default 128G
    --cpus N            default: performance cores, or half the threads
    --memory SIZE       default: half the RAM, 4G to 16G
    --offline           full offline installer (13-20 GB) instead of the recovery image
    --gpu N|NAME        from: reims-ctl gpus
    --resolution WxH    window size, e.g. 1600x900
    --lang LANG         installer language, e.g. en-US:0
    --vm-dir DIR        parent folder for the new VM
    --skip-check        don't stop on failed checks
    --no-start          create only
  finish [NAME]         after macOS is installed: remove the installer, make a menu entry,
                        a desktop shortcut and a start-NAME command
    --no-shortcut       command only
  list                  list VMs
  delete NAME           delete a VM and its launchers (asks first; --force skips)

Run a VM:
  start | stop | status | cores
  --full-desktop        set REIMS_VGPU_WINDOW=1 before starting
  --vm NAME             VM name (default: wsm-default)
  --reims-ctl PATH      path to reims-ctl (or REIMS_CTL_EXE, or on PATH)
  --config-dir DIR      sets REIMS_CTL_CONFIG_DIR
  --data-dir DIR        sets REIMS_CTL_DATA_DIR
  --no-pin              don't change QEMU's CPU affinity
  --pin-cpus LIST       your own CPU list for taskset, e.g. 0-7
  --nice N              niceness for QEMU (default -5; below 0 needs root, else skipped)
  --wait-timeout SEC    seconds to wait for QEMU (default 180)
  --force               stop: power off at once

Engines (reims-vgpu builds):
  engine list                      installed and available builds
  engine install stable|nightly|TAG download, verify SHA256, install and switch to it
  engine use TAG|stable|nightly    switch (backs up opencore.qcow2, then update-opencore)
  engine remove TAG
  --engine-dir DIR                 where builds are kept (default: $ENGINE_DIR)
  --keep-zip                       keep the downloaded archive

Cleaning:
  clean                            remove the download cache and half-finished installs
  clean --old-engines              also remove builds other than the one in use
  clean --logs                     also remove rotated QEMU logs
  clean --installers NAME[,NAME]   delete macOS installer downloads (names: reims-ctl downloads)
  clean --dry-run                  only show what would be removed
U
}

CMD="${1:-help}"; [ $# -gt 0 ] && shift
while [ $# -gt 0 ]; do
  case "$1" in
    --full-desktop) FULL=1 ;;
    --no-pin) PIN=0 ;;
    --force) FORCE=1 ;;
    --vm) VM="${2:?--vm needs a value}"; VM_GIVEN=1; shift ;;
    --reims-ctl) REIMS_CTL="${2:?}"; shift ;;
    --config-dir) [ -d "${2:?}" ] || die "no such folder: $2"; export REIMS_CTL_CONFIG_DIR="$2"; shift ;;
    --data-dir)   [ -d "${2:?}" ] || die "no such folder: $2"; export REIMS_CTL_DATA_DIR="$2"; shift ;;
    --pin-cpus) MASK="${2:?}"; shift ;;
    --cpus) VCPUS="${2:?}"; shift ;;
    --macos) MACOS="${2:?}"; shift ;;
    --disk-size) DISK_SIZE="${2:?}"; shift ;;
    --memory) MEMORY="${2:?}"; shift ;;
    --offline) OFFLINE=1 ;;
    --gpu) GPU="${2:?}"; shift ;;
    --resolution) RESOLUTION="${2:?}"; shift ;;
    --lang) LANG_KBD="${2:?}"; shift ;;
    --vm-dir) VM_DIR="${2:?}"; shift ;;
    --skip-check) SKIP_CHECK=1 ;;
    --no-start) NO_START=1 ;;
    --no-shortcut) NO_SHORTCUT=1 ;;
    --no-path) NO_PATH=1 ;;
    --nice) NICE="${2:?}"; shift ;;
    --wait-timeout) WAIT="${2:?}"; shift ;;
    --engine-dir) ENGINE_DIR="${2:?}"; shift ;;
    --old-engines) OLD_ENGINES=1 ;;
    --logs) LOGS=1 ;;
    --installers) INSTALLERS="${2:?}"; shift ;;
    --keep-zip) KEEP_ZIP=1 ;;
    --dry-run) DRY=1 ;;
    -h|--help) usage; exit 0 ;;
    -*) die "unknown option '$1' (see --help)" ;;
    *) POS+=("$1") ;;
  esac
  shift
done

# Piped install: `curl -fsSL <url> | bash` has no script file on disk ($0 is the shell), so save
# a copy; from then on it runs like any install, and `finish` has a file to copy for the launchers.
if [ -z "$SELF" ]; then
  command -v curl >/dev/null || die "curl is needed to install macos-desktop"
  dest="$HOME/.local/bin/macos-desktop"; tmp="$dest.new.$$"
  mkdir -p "$HOME/.local/bin"
  echo "Downloading macos-desktop to $dest ..."
  curl -fsSL --retry 3 -o "$tmp" "$SELF_URL" || { rm -f -- "$tmp"; die "could not download $SELF_URL"; }
  chmod +x "$tmp" && mv -- "$tmp" "$dest" || die "could not write $dest"
  echo "Installed: $dest"
  case ":$PATH:" in
    *":$HOME/.local/bin:"*) echo "Run: macos-desktop check" ;;
    *) echo "Add ~/.local/bin to your PATH, then run: macos-desktop check" ;;
  esac
  SELF="$dest"; ME="macos-desktop"
  case "$CMD" in -h|--help|help) echo; usage; exit 0 ;; esac
  echo
fi

case "$CMD" in -h|--help|help) usage; exit 0 ;; esac
current_engine() {
  local t; [ -r "$ENGINE_DIR/current.txt" ] || return 0
  t="$(tr -d '[:space:]' < "$ENGINE_DIR/current.txt")"
  [ -n "$t" ] && [ -x "$ENGINE_DIR/$t/bin/reims-ctl" ] && echo "$t"; return 0
}
if [ -z "$REIMS_CTL" ] && [ -n "$(current_engine)" ]; then REIMS_CTL="$ENGINE_DIR/$(current_engine)/bin/reims-ctl"; fi
if [ -z "$REIMS_CTL" ]; then REIMS_CTL="$(command -v reims-ctl || true)"; fi
[ -n "$REIMS_CTL" ] && [ -x "$REIMS_CTL" ] || [ "$CMD" = cores ] || [ "$CMD" = engine ] || [ "$CMD" = clean ] || [ "$CMD" = check ] || [ "$CMD" = create ] || \
  die "reims-ctl not found. Use --reims-ctl PATH or install it: https://github.com/steelbrain/reims-vgpu/releases"

ctl() { "$REIMS_CTL" "$@" || die "reims-ctl $* failed"; }

vm_line() { "$REIMS_CTL" list 2>/dev/null | awk -v n="$VM" '$1==n'; }
is_running() {
  local l; l="$(vm_line)"; [ -n "$l" ] || die "no VM named '$VM' (check: reims-ctl list)"
  [ "$(awk '{print $2}' <<<"$l")" != "stopped" ]
}

# Performance cores. Intel hybrid CPUs expose /sys/devices/cpu_core/cpus.
# Otherwise use the cores with the highest max frequency, if they differ.
perf_cpus() {
  if [ -r /sys/devices/cpu_core/cpus ]; then cat /sys/devices/cpu_core/cpus; return; fi
  local f max min list=""
  max=0; min=0
  for f in /sys/devices/system/cpu/cpu[0-9]*/cpufreq/cpuinfo_max_freq; do
    [ -r "$f" ] || continue; v=$(cat "$f")
    [ "$v" -gt "$max" ] && max=$v; { [ "$min" -eq 0 ] || [ "$v" -lt "$min" ]; } && min=$v
  done
  [ "$max" -gt 0 ] && [ "$max" -ne "$min" ] || return 0
  for f in /sys/devices/system/cpu/cpu[0-9]*/cpufreq/cpuinfo_max_freq; do
    [ "$(cat "$f")" -eq "$max" ] && { c=${f#*/cpu/cpu}; list="$list${list:+,}${c%%/*}"; }
  done
  echo "$list"
}

wait_qemu() {
  local end=$(( $(date +%s) + WAIT )) pid
  while [ "$(date +%s)" -lt "$end" ]; do
    pid="$(pgrep -n -f 'qemu-system-x86_64' || true)"
    [ -n "$pid" ] && { echo "$pid"; return 0; }
    sleep 0.5
  done
  return 1
}

pin() {
  local pid="$1" cpus
  [ "$PIN" -eq 1 ] || { echo "CPU pinning skipped (--no-pin)."; return; }
  command -v taskset >/dev/null || { warn "taskset not installed (util-linux): not pinning"; return; }
  cpus="${MASK:-$(perf_cpus)}"
  [ -n "$cpus" ] || { echo "No hybrid CPU detected: leaving QEMU on all cores."; return; }
  # -a: every thread of QEMU, including its vCPU threads
  taskset -a -cp "$cpus" "$pid" >/dev/null && echo "Pinned QEMU (pid $pid) to CPUs $cpus." \
    || warn "could not pin QEMU"
  renice -n "$NICE" -p "$pid" >/dev/null 2>&1 && echo "QEMU nice set to $NICE." \
    || warn "could not set nice $NICE (negative values need root): left as is"
}

api() { curl -fsSL -H 'User-Agent: macos-full-desktop' "https://api.github.com/repos/$REPO/$1"; }
tag_of() {
  case "$1" in
    stable)  api releases/latest | grep -o '"tag_name": *"[^"]*"' | head -n1 | sed 's/.*"\([^"]*\)"$/\1/' ;;
    nightly) api 'releases?per_page=40' | grep -o '"tag_name": *"nightly-[^"]*"' | head -n1 | sed 's/.*"\([^"]*\)"$/\1/' ;;
    *)       echo "$1" ;;
  esac
}
vm_dir() { local d; d="$(vm_line | awk '{for(i=6;i<=NF;i++) printf "%s%s",$i,(i<NF?" ":"")}')"; echo "${d/#\~/$HOME}"; }
dir_size() { du -sh -- "$@" 2>/dev/null | awk '{print $1}' | head -n1; }

engine_use() {
  local t="$1"
  [ -x "$ENGINE_DIR/$t/bin/reims-ctl" ] || die "engine '$t' is not installed (engine install $t)"
  REIMS_CTL="$ENGINE_DIR/$t/bin/reims-ctl"
  if ! vm_exists "$VM"; then echo "$t" > "$ENGINE_DIR/current.txt"; echo "Now using engine $t."; return; fi
  ! is_running || die "stop the VM before switching engines: $ME stop"
  local d; d="$(vm_dir)"
  if [ -f "$d/opencore.qcow2" ]; then
    cp -- "$d/opencore.qcow2" "$d/opencore.qcow2.$(date +%Y%m%d-%H%M%S).bak" && echo "Backed up opencore.qcow2."
  fi
  echo "$t" > "$ENGINE_DIR/current.txt"
  echo "Now using engine $t. Updating the VM's OpenCore image (same Mac identity)..."
  "$REIMS_CTL" update-opencore "$VM" || warn "update-opencore failed; reims-ctl start will try again. Old image is backed up."
}

engine_install() {
  local tag ver arch file url dest tmp root cache
  command -v curl >/dev/null || die "curl is needed"
  tag="$(tag_of "$1")"; [ -n "$tag" ] || die "could not find release '$1' (network?)"
  ver="${tag#nightly-}"
  dest="$ENGINE_DIR/$ver"
  if [ -x "$dest/bin/reims-ctl" ]; then echo "Engine $ver is already installed."; engine_use "$ver"; return; fi
  arch="$(uname -m)"; [ "$arch" = aarch64 ] && arch=arm64
  file="reims-vgpu-$ver-linux-$arch.tar.gz"
  url="https://github.com/$REPO/releases/download/$tag"
  cache="$ENGINE_DIR/_cache"; mkdir -p "$cache"
  echo "Downloading $file..."
  curl -fL --retry 3 -C - -o "$cache/$file" "$url/$file" || { rm -f "$cache/$file"; die "download failed (does $tag have a linux-$arch build?)"; }
  if curl -fsSL -o "$cache/SHA256SUMS" "$url/SHA256SUMS"; then
    ( cd "$cache" && grep -E "[ *]$file\$" SHA256SUMS | sha256sum -c --status ) \
      || { rm -f "$cache/$file"; die "checksum mismatch for $file: download deleted"; }
    echo "SHA256 verified."
  else warn "no SHA256SUMS in release: not verified"; fi
  tmp="$ENGINE_DIR/_tmp-$ver"; rm -rf -- "$tmp"; mkdir -p "$tmp"
  tar -xzf "$cache/$file" -C "$tmp"
  root="$tmp"
  if [ "$(find "$tmp" -mindepth 1 -maxdepth 1 | wc -l)" -eq 1 ] && [ -d "$(find "$tmp" -mindepth 1 -maxdepth 1)" ]; then root="$(find "$tmp" -mindepth 1 -maxdepth 1)"; fi
  [ -x "$root/bin/reims-ctl" ] || { rm -rf -- "$tmp"; die "unexpected archive layout: bin/reims-ctl not found"; }
  mv -- "$root" "$dest"; rm -rf -- "$tmp"
  [ "$KEEP_ZIP" -eq 1 ] || rm -f -- "$cache/$file"
  echo "Installed engine $ver to $dest"
  engine_use "$ver"
}

# ---------- toolbox: check, create, finish, list, delete ----------
APP_HOME="$(dirname "$ENGINE_DIR")"
BIN_DIR="$APP_HOME/bin"

vm_exists() { [ -n "$REIMS_CTL" ] && [ -n "$("$REIMS_CTL" list 2>/dev/null | awk -v n="$1" '$1==n')" ]; }

host_sizing() { # sets RAM_GB LOGICAL S_CPUS S_MEM
  RAM_GB=$(( $(awk '/^MemTotal:/{print $2}' /proc/meminfo) / 1024 / 1024 ))
  LOGICAL=$(nproc)
  local p n=0
  p="$(perf_cpus)"
  if [ -n "$p" ]; then
    local IFS=, part a b
    for part in $p; do
      if [[ "$part" == *-* ]]; then a=${part%-*}; b=${part#*-}; n=$(( n + b - a + 1 )); else n=$(( n + 1 )); fi
    done
  fi
  if [ "$n" -ge 4 ]; then S_CPUS=$n; else S_CPUS=$(( LOGICAL / 2 )); [ "$S_CPUS" -ge 2 ] || S_CPUS=2; fi
  S_MEM=$(( RAM_GB / 2 )); [ "$S_MEM" -le 16 ] || S_MEM=16; [ "$S_MEM" -ge 4 ] || S_MEM=4
}

disk_gb() {
  case "$1" in
    *[Tt]) echo $(( ${1%[Tt]} * 1024 )) ;;
    *[Gg]) echo "${1%[Gg]}" ;;
    *[!0-9]*|'') die "disk size '$1' not understood; use e.g. 128G" ;;
    *) echo "$1" ;;
  esac
}

free_gb() { local p="$1"; while [ ! -e "$p" ]; do p="$(dirname "$p")"; done; df -Pk -- "$p" | awk 'NR==2{print int($4/1024/1024)}'; }

do_check() { # target_dir disk_gb
  local target="$1" dgb="$2" fails=0 warns=0 need dl free
  ok()   { printf '  [ OK ] %s\n' "$*"; }
  wrn()  { printf '  [WARN] %s\n' "$*"; warns=$((warns+1)); }
  bad()  { printf '  [FAIL] %s\n' "$*"; fails=$((fails+1)); }
  echo "Checking this machine for a macOS VM..."
  [ "$(uname -m)" = x86_64 ] && ok "x86-64 Linux ($(uname -r))" || bad "x86-64 is required for macOS guests here (this is $(uname -m))."
  if [ -e /dev/kvm ]; then
    if [ -r /dev/kvm ] && [ -w /dev/kvm ]; then ok "KVM available (/dev/kvm)"
    else bad "/dev/kvm exists but you can't use it. Add yourself to the kvm group: sudo usermod -aG kvm \$USER, then log out and in."; fi
  else bad "No /dev/kvm. Turn on virtualization (VT-x / AMD-V) in the BIOS and load kvm_intel or kvm_amd."; fi
  local model; model="$(awk -F': ' '/^model name/{print $2; exit}' /proc/cpuinfo)"
  if grep -q GenuineIntel /proc/cpuinfo; then ok "CPU: $model"
  elif grep -q AuthenticAMD /proc/cpuinfo; then wrn "CPU: $model - AMD hosts are less proven with macOS guests than Intel."
  else bad "CPU: $model - an x86-64 Intel or AMD CPU is required."; fi
  if grep -qw avx2 /proc/cpuinfo; then ok "CPU has AVX2 (needed by macOS 13 and later)"
  elif grep -qw sse4_2 /proc/cpuinfo; then wrn "CPU has no AVX2: only macOS 12 or older will run (--macos monterey)."
  else bad "CPU lacks SSE4.2: macOS will not run."; fi
  host_sizing
  if [ "$RAM_GB" -ge 16 ]; then ok "RAM: ${RAM_GB} GB (VM would get ${S_MEM} GB)"
  elif [ "$RAM_GB" -ge 8 ]; then wrn "RAM: ${RAM_GB} GB - works, but 16 GB or more is much smoother."
  else bad "RAM: ${RAM_GB} GB - at least 8 GB is required."; fi
  ok "Cores: $LOGICAL threads, VM would get $S_CPUS$( [ -n "$(perf_cpus)" ] && echo " (performance cores)")"
  dl=2; [ "$OFFLINE" -eq 1 ] && dl=20
  need=$(( dl + (dgb < 40 ? dgb : 40) + 5 ))
  free="$(free_gb "$target")"
  if [ "$free" -ge $(( need + 40 )) ]; then ok "Free disk: ${free} GB (about ${need} GB used at first, growing up to ${dgb} GB)"
  elif [ "$free" -ge "$need" ]; then wrn "Free disk: ${free} GB - enough to install, but the VM disk can grow up to ${dgb} GB."
  else bad "Free disk: ${free} GB - at least ${need} GB is needed."; fi
  if [ -n "$REIMS_CTL" ]; then
    local g n=0
    while IFS= read -r g; do ok "Vulkan GPU: $(sed -E 's/^ *[0-9]+\. *//; s/ +\[.*$//' <<<"$g")"; n=$((n+1)); done < <("$REIMS_CTL" gpus 2>/dev/null | grep -E '^ *[0-9]+\. ')
    [ "$n" -gt 0 ] || bad "No Vulkan GPU found by reims-ctl. Install your distribution's Vulkan driver (mesa-vulkan-drivers, nvidia-utils...)."
  elif ls /usr/share/vulkan/icd.d/*.json /etc/vulkan/icd.d/*.json >/dev/null 2>&1; then ok "Vulkan driver present (GPUs are listed once the engine is installed)"
  else bad "No Vulkan driver found. Install your distribution's Vulkan driver (mesa-vulkan-drivers, nvidia-utils...)."; fi
  if [ -r /sys/class/power_supply/BAT0/status ] && [ "$(cat /sys/class/power_supply/BAT0/status)" = Discharging ]; then
    wrn "Running on battery. Plug in and avoid power-saver profiles: they cause stutter."
  fi
  if [ "$fails" -gt 0 ]; then echo "Result: $fails problem(s) to fix before creating a VM."
  elif [ "$warns" -gt 0 ]; then echo "Result: ready, with $warns warning(s)."
  else echo "Result: ready."; fi
  return "$fails"
}

target_name() { if [ "${#POS[@]}" -gt 0 ]; then echo "${POS[0]}"; elif [ "$VM_GIVEN" -eq 1 ]; then echo "$VM"; else echo "$1"; fi; }

make_launchers() {
  local name="$1" script="$BIN_DIR/macos-desktop.sh" args q
  mkdir -p "$BIN_DIR"
  if [ -n "$SELF" ]; then
    [ "$SELF" = "$(readlink -f "$script" 2>/dev/null || true)" ] || cp -- "$SELF" "$script"
  elif [ ! -f "$script" ]; then
    command -v curl >/dev/null || die "curl is needed"
    curl -fsSL --retry 3 -o "$script.new" "$SELF_URL" || { rm -f -- "$script.new"; die "could not download $SELF_URL"; }
    mv -- "$script.new" "$script"
  fi
  chmod +x "$script"
  args="start --vm $(printf %q "$name") --full-desktop"
  [ -n "${REIMS_CTL_CONFIG_DIR:-}" ] && args="$args --config-dir $(printf %q "$REIMS_CTL_CONFIG_DIR")"
  [ -n "${REIMS_CTL_DATA_DIR:-}" ] && args="$args --data-dir $(printf %q "$REIMS_CTL_DATA_DIR")"
  [ "$PIN" -eq 0 ] && args="$args --no-pin"
  q="$(printf %q "$script")"
  local cmd="$HOME/.local/bin/start-$name"
  mkdir -p "$HOME/.local/bin"
  printf '#!/usr/bin/env bash\nexec %s %s "$@"\n' "$q" "$args" > "$cmd"; chmod +x "$cmd"
  echo "Command: start-$name ($cmd)"
  case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) [ "$NO_PATH" -eq 1 ] || echo "Add ~/.local/bin to your PATH to use start-$name from any terminal." ;; esac
  if [ "$NO_SHORTCUT" -eq 0 ]; then
    local apps="${XDG_DATA_HOME:-$HOME/.local/share}/applications" desk
    mkdir -p "$apps"
    local entry="[Desktop Entry]
Type=Application
Name=macOS ($name)
Comment=Start the macOS VM '$name' with its full desktop
Exec=$(printf %q "$cmd")
Icon=computer
Terminal=false
Categories=System;Emulator;
"
    printf '%s' "$entry" > "$apps/macos-$name.desktop"; chmod +x "$apps/macos-$name.desktop"
    echo "Menu entry: $apps/macos-$name.desktop"
    desk="$(xdg-user-dir DESKTOP 2>/dev/null || echo "$HOME/Desktop")"
    if [ -d "$desk" ]; then
      printf '%s' "$entry" > "$desk/macos-$name.desktop"; chmod +x "$desk/macos-$name.desktop"
      command -v gio >/dev/null && gio set "$desk/macos-$name.desktop" metadata::trusted true 2>/dev/null || true
      echo "Desktop shortcut: $desk/macos-$name.desktop"
    fi
  fi
}

remove_launchers() {
  local name="$1" desk f
  desk="$(xdg-user-dir DESKTOP 2>/dev/null || echo "$HOME/Desktop")"
  for f in "$HOME/.local/bin/start-$name" "${XDG_DATA_HOME:-$HOME/.local/share}/applications/macos-$name.desktop" "$desk/macos-$name.desktop"; do
    [ -e "$f" ] && rm -f -- "$f" && echo "Removed $f"
  done
  return 0
}

do_start() {
  ! is_running || die "VM '$VM' already runs. Stop it first: $ME stop"
  if [ "$FULL" -eq 1 ]; then
    local dir bak; dir="$(vm_dir)"
    if [ -f "$dir/vm.toml" ]; then
      bak="$dir/vm.toml.$(date +%Y%m%d-%H%M%S).bak"; cp -- "$dir/vm.toml" "$bak"; echo "Backed up vm.toml to $bak"
    else warn "vm.toml not found in '$dir': no backup made"; fi
    ctl set "$VM" --env REIMS_VGPU_WINDOW=1
    echo "Full-desktop mode on (REIMS_VGPU_WINDOW=1)."
  fi
  ctl start "$VM"
  echo "Waiting for QEMU (up to ${WAIT}s)..."
  local pid; pid="$(wait_qemu)" || die "QEMU did not appear within ${WAIT}s. See: reims-ctl logs $VM"
  pin "$pid"
}

do_create() {
  local name dgb target cpus mem
  name="$(target_name macos)"
  [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "VM name '$name' may only use letters, digits, '.', '_' and '-'."
  dgb="$(disk_gb "$DISK_SIZE")"
  target="${VM_DIR:-${REIMS_CTL_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}}}"
  if [ "$SKIP_CHECK" -eq 0 ]; then
    do_check "$target" "$dgb" || die "fix the problems above first (or pass --skip-check to try anyway)"
    echo
  fi
  if [ -z "$REIMS_CTL" ]; then echo "No reims-vgpu engine found: installing the latest stable build."; engine_install stable; fi
  ! vm_exists "$name" || die "a VM named '$name' already exists; pick another name or: $ME delete $name"
  host_sizing
  cpus="${VCPUS:-$S_CPUS}"; mem="${MEMORY:-${S_MEM}G}"
  local a=(create "$name" --macos "$MACOS" --cpus "$cpus" --memory "$mem" --disk-size "${dgb}G")
  [ "$OFFLINE" -eq 1 ] && a+=(--offline --network false)
  [ -n "$VM_DIR" ] && a+=(--dir "$VM_DIR/$name")
  [ -n "$GPU" ] && a+=(--gpu "$GPU")
  [ -n "$RESOLUTION" ] && a+=(--resolution "$RESOLUTION")
  [ -n "$LANG_KBD" ] && a+=(--prev-lang "$LANG_KBD")
  echo "Creating '$name': macOS $MACOS, $cpus CPUs, $mem RAM, ${dgb} GB disk$([ "$OFFLINE" -eq 1 ] && echo ', offline installer')."
  echo "reims-ctl downloads macOS directly from Apple; this can take a while."
  ctl "${a[@]}"
  ctl set "$name" --env REIMS_VGPU_WINDOW=1
  VM="$name"
  [ "$OFFLINE" -eq 1 ] && : > "$(vm_dir)/.mfd-network-after-install"
  cat <<T

VM '$name' is ready to install. In the macOS window that opens:
  1. Pick Disk Utility, choose the empty disk (about ${dgb} GB), Erase it as APFS, then quit Disk Utility.
  2. Pick Reinstall macOS / Install macOS and choose that disk. The VM restarts a few times.
  3. Go through Setup Assistant until you see the desktop.
Then run:
  $ME finish $name
That removes the installer and makes a menu entry, a desktop shortcut and a start-$name command.

T
  FULL=1
  [ "$NO_START" -eq 1 ] || do_start
}

do_finish() {
  local name d; name="$(target_name "$VM")"
  vm_exists "$name" || die "no VM named '$name' (see: $ME list)"
  VM="$name"
  if "$REIMS_CTL" show "$name" 2>/dev/null | grep -Eq '^ *installer +' && ! "$REIMS_CTL" show "$name" | grep -Eq '^ *installer +none'; then
    ctl eject "$name"; echo "Installer removed (it is dropped at the next start if the VM is running)."
  else echo "No installer attached."; fi
  d="$(vm_dir)"
  if [ -n "$d" ] && [ -e "$d/.mfd-network-after-install" ]; then
    ctl set "$name" --network true; rm -f -- "$d/.mfd-network-after-install"
    echo "Network turned on (it was off for the offline install). It applies at the next start."
  fi
  make_launchers "$name"
  echo "Done. Start '$name' from the app menu, the desktop shortcut, or: start-$name"
}

do_delete() {
  local name d answer; name="$(target_name "")"
  [ -n "$name" ] || die "usage: delete NAME"
  vm_exists "$name" || die "no VM named '$name' (see: $ME list)"
  VM="$name"
  ! is_running || die "VM '$name' is running. Stop it first: $ME stop --vm $name"
  d="$(vm_dir)"
  if [ "$FORCE" -eq 0 ]; then
    echo "This deletes VM '$name' and everything in $d (its macOS disk included)."
    read -r -p "Type the VM name to confirm: " answer
    [ "$answer" = "$name" ] || die "not confirmed; nothing deleted"
  fi
  ctl delete "$name" --yes
  remove_launchers "$name"
  echo "Deleted '$name'."
}

case "$CMD" in
  engine)
    sub="${POS[0]:-list}"; arg="${POS[1]:-}"
    mkdir -p "$ENGINE_DIR"
    case "$sub" in
      list)
        cur="$(current_engine)"
        echo "Engine in use: ${cur:-none managed here; using ${REIMS_CTL:-nothing found}}"
        echo "Installed ($ENGINE_DIR):"
        for d in "$ENGINE_DIR"/*/; do
          t="$(basename "$d")"; case "$t" in _*|'*') continue ;; esac
          [ -x "$d/bin/reims-ctl" ] || continue
          printf '  %s %-24s %s\n' "$([ "$t" = "$cur" ] && echo '*' || echo ' ')" "$t" "$(dir_size "$d")"
        done
        echo "Available: stable = $(tag_of stable), nightly = $(tag_of nightly)" ;;
      install) [ -n "$arg" ] || die "usage: engine install stable|nightly|TAG"; engine_install "$arg" ;;
      use)
        [ -n "$arg" ] || die "usage: engine use TAG|stable|nightly"
        case "$arg" in stable|nightly) arg="$(tag_of "$arg")"; arg="${arg#nightly-}" ;; esac
        engine_use "$arg" ;;
      remove)
        [ -n "$arg" ] || die "usage: engine remove TAG"
        [ "$arg" != "$(current_engine)" ] || die "engine $arg is in use; switch first"
        [ -d "$ENGINE_DIR/$arg" ] || die "engine $arg is not installed"
        rm -rf -- "${ENGINE_DIR:?}/$arg" && echo "Removed engine $arg." ;;
      *) die "unknown engine command '$sub' (list, install, use, remove)" ;;
    esac ;;
  clean)
    rmc() { # path label
      [ -e "$1" ] || return 0
      if [ "$DRY" -eq 1 ]; then echo "would remove $2 ($(dir_size "$1")): $1"
      else echo "removing $2 ($(dir_size "$1"))"; rm -rf -- "$1"; fi
    }
    if [ -d "$ENGINE_DIR" ]; then
      rmc "$ENGINE_DIR/_cache" "download cache"
      for d in "$ENGINE_DIR"/_tmp-*; do rmc "$d" "unfinished install"; done
      if [ "$OLD_ENGINES" -eq 1 ]; then
        cur="$(current_engine)"
        if [ -z "$cur" ]; then echo "No engine is selected here: not removing any engines."
        else
          for d in "$ENGINE_DIR"/*/; do
            t="$(basename "$d")"; case "$t" in _*|'*') continue ;; esac
            [ "$t" = "$cur" ] || rmc "${d%/}" "engine $t"
          done
        fi
      fi
    fi
    if [ "$LOGS" -eq 1 ] && [ -n "$REIMS_CTL" ]; then
      d="$(vm_dir)"
      if [ -n "$d" ]; then for f in "$d"/logs/qemu.[0-9]*.log; do rmc "$f" "log $(basename "$f")"; done
      else echo "VM '$VM' not found: no logs removed."; fi
    fi
    if [ -n "$INSTALLERS" ]; then
      IFS=',' read -r -a names <<<"$INSTALLERS"
      if [ "$DRY" -eq 1 ]; then echo "would ask reims-ctl to delete: ${names[*]}"; else ctl downloads delete "${names[@]}"; fi
    elif [ -n "$REIMS_CTL" ]; then echo "macOS installer downloads (delete with --installers NAME):"; "$REIMS_CTL" downloads; fi ;;
  start) do_start ;;
  check) do_check "${VM_DIR:-${REIMS_CTL_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}}}" "$(disk_gb "$DISK_SIZE")" ;;
  create) do_create ;;
  finish) do_finish ;;
  list) [ -n "$REIMS_CTL" ] || die "reims-ctl not found; run: $ME engine install stable"; ctl list ;;
  delete) do_delete ;;
  stop)
    is_running || { echo "VM '$VM' is not running."; exit 0; }
    if [ "$FORCE" -eq 1 ]; then ctl stop "$VM" --force; else ctl stop "$VM"; fi ;;
  status)
    ctl show "$VM"
    for p in $(pgrep -f qemu-system-x86_64 || true); do
      echo "QEMU pid $p: $(taskset -cp "$p" 2>/dev/null | sed 's/.*: /cpus /'), nice $(ps -o ni= -p "$p")"
    done ;;
  cores)
    c="$(perf_cpus)"; [ -n "$c" ] && echo "Performance cores: $c" || echo "Not a hybrid CPU (or detection failed): no pinning would be done." ;;
  *) usage ;;
esac
