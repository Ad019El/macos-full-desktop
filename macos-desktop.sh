#!/usr/bin/env bash
# macos-desktop.sh: Linux version of macos-desktop.ps1.
# Runs a reims-vgpu macOS VM with its full desktop in one window, and optionally
# pins QEMU to the CPU's performance cores.
set -euo pipefail

VM="wsm-default"; FULL=0; PIN=1; FORCE=0; MASK=""; NICE=-5; WAIT=180
REIMS_CTL="${REIMS_CTL_EXE:-}"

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
    -h|--help) usage; exit 0 ;;
    *) die "unknown option '$1' (see --help)" ;;
  esac
  shift
done

case "$CMD" in -h|--help|help) usage; exit 0 ;; esac

if [ -z "$REIMS_CTL" ]; then REIMS_CTL="$(command -v reims-ctl || true)"; fi
[ -n "$REIMS_CTL" ] && [ -x "$REIMS_CTL" ] || [ "$CMD" = cores ] || [ "$CMD" = help ] || \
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

case "$CMD" in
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
