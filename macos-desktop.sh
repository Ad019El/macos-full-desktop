#!/usr/bin/env bash
# macos-desktop.sh: Linux version of macos-desktop.ps1.
# Runs a reims-vgpu macOS VM with its full desktop in one window, and optionally
# pins QEMU to the CPU's performance cores.
set -euo pipefail

VM="wsm-default"; FULL=0; PIN=1; FORCE=0; MASK=""; NICE=-5; WAIT=180
REIMS_CTL="${REIMS_CTL_EXE:-}"
ENGINE_DIR="${MFD_ENGINE_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/macos-full-desktop/engines}"
OLD_ENGINES=0; LOGS=0; DRY=0; INSTALLERS=""; KEEP_ZIP=0; POS=()
REPO="steelbrain/reims-vgpu"

die()  { echo "error: $*" >&2; exit 1; }
warn() { echo "warning: $*" >&2; }

usage() {
cat <<U
Usage: $0 <start|stop|status|cores> [options]
  --full-desktop        set REIMS_VGPU_WINDOW=1 before starting
  --vm NAME             VM name (default: wsm-default)
  --reims-ctl PATH      path to reims-ctl (or REIMS_CTL_EXE, or on PATH)
  --config-dir DIR      sets REIMS_CTL_CONFIG_DIR
  --data-dir DIR        sets REIMS_CTL_DATA_DIR
  --no-pin              don't change QEMU's CPU affinity
  --cpus LIST           your own CPU list for taskset, e.g. 0-7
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
    --vm) VM="${2:?--vm needs a value}"; shift ;;
    --reims-ctl) REIMS_CTL="${2:?}"; shift ;;
    --config-dir) [ -d "${2:?}" ] || die "no such folder: $2"; export REIMS_CTL_CONFIG_DIR="$2"; shift ;;
    --data-dir)   [ -d "${2:?}" ] || die "no such folder: $2"; export REIMS_CTL_DATA_DIR="$2"; shift ;;
    --cpus) MASK="${2:?}"; shift ;;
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

case "$CMD" in -h|--help|help) usage; exit 0 ;; esac

current_engine() {
  local t; [ -r "$ENGINE_DIR/current.txt" ] || return 0
  t="$(tr -d '[:space:]' < "$ENGINE_DIR/current.txt")"
  [ -n "$t" ] && [ -x "$ENGINE_DIR/$t/bin/reims-ctl" ] && echo "$t"; return 0
}
if [ -z "$REIMS_CTL" ] && [ -n "$(current_engine)" ]; then REIMS_CTL="$ENGINE_DIR/$(current_engine)/bin/reims-ctl"; fi
if [ -z "$REIMS_CTL" ]; then REIMS_CTL="$(command -v reims-ctl || true)"; fi
[ -n "$REIMS_CTL" ] && [ -x "$REIMS_CTL" ] || [ "$CMD" = cores ] || [ "$CMD" = engine ] || [ "$CMD" = clean ] || \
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
  ! is_running || die "stop the VM before switching engines: $0 stop"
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
  start)
    ! is_running || die "VM '$VM' already runs. Stop it first: $0 stop"
    if [ "$FULL" -eq 1 ]; then
      dir="$(vm_line | awk '{for(i=6;i<=NF;i++) printf "%s%s",$i,(i<NF?" ":"")}')"
      dir="${dir/#\~/$HOME}"
      if [ -f "$dir/vm.toml" ]; then
        bak="$dir/vm.toml.$(date +%Y%m%d-%H%M%S).bak"; cp -- "$dir/vm.toml" "$bak"; echo "Backed up vm.toml to $bak"
      else warn "vm.toml not found in '$dir': no backup made"; fi
      ctl set "$VM" --env REIMS_VGPU_WINDOW=1
      echo "Full-desktop mode on (REIMS_VGPU_WINDOW=1)."
    fi
    ctl start "$VM"
    echo "Waiting for QEMU (up to ${WAIT}s)..."
    pid="$(wait_qemu)" || die "QEMU did not appear within ${WAIT}s. See: reims-ctl logs $VM"
    pin "$pid" ;;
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
