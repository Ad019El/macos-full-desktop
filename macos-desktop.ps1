<#
.SYNOPSIS
  Run a WSM / reims-vgpu macOS VM with its full desktop in one window.

.DESCRIPTION
  A thin wrapper around reims-ctl (from reims-vgpu). It:
    - finds reims-ctl and WSM's VM folders,
    - sets REIMS_VGPU_WINDOW=1 so the whole macOS desktop shows in one window,
    - starts, stops and reports on the VM,
    - optionally pins QEMU to the CPU's performance cores and raises its priority.

.EXAMPLE
  .\macos-desktop.ps1 start --full-desktop
.EXAMPLE
  .\macos-desktop.ps1 start -FullDesktop -NoPin
.EXAMPLE
  .\macos-desktop.ps1 status
.EXAMPLE
  .\macos-desktop.ps1 stop
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('start', 'stop', 'status', 'cores', 'help')]
    [string]$Command = 'help',

    [Alias('full-desktop')]
    [switch]$FullDesktop,

    [string]$Vm = 'wsm-default',
    [string]$ReimsCtl,
    [string]$ConfigDir,
    [string]$DataDir,

    [Alias('no-pin')]
    [switch]$NoPin,
    [string]$AffinityMask,          # override, e.g. 0xFF
    [ValidateSet('Normal', 'AboveNormal', 'High')]
    [string]$Priority = 'AboveNormal',
    [int]$WaitTimeout = 180,        # seconds to wait for QEMU to appear

    [switch]$Force,                 # stop: power off at once
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Rest
)

$ErrorActionPreference = 'Stop'

function Fail([string]$msg) {
    Write-Host "error: $msg" -ForegroundColor Red
    exit 1
}


# Allow GNU-style flags such as --full-desktop / --no-pin / --vm NAME.
for ($i = 0; $i -lt $Rest.Count; $i++) {
    switch ($Rest[$i]) {
        '--full-desktop' { $FullDesktop = $true }
        '--no-pin'       { $NoPin = $true }
        '--force'        { $Force = $true }
        '--vm'           { $Vm = $Rest[++$i] }
        '--reims-ctl'    { $ReimsCtl = $Rest[++$i] }
        '--config-dir'   { $ConfigDir = $Rest[++$i] }
        '--data-dir'     { $DataDir = $Rest[++$i] }
        '--affinity'     { $AffinityMask = $Rest[++$i] }
        '--priority'     { $Priority = $Rest[++$i] }
        '--wait-timeout' { $WaitTimeout = [int]$Rest[++$i] }
        default          { Fail "Unknown option '$($Rest[$i])'. Run '.\macos-desktop.ps1 help'." }
    }
}

# ---------- path discovery ----------
$WsmRuntime = Join-Path $env:LOCALAPPDATA 'Programs\WSM\runtime'

function Resolve-ReimsCtl {
    $candidates = @()
    if ($ReimsCtl)          { $candidates += $ReimsCtl }
    if ($env:REIMS_CTL_EXE) { $candidates += $env:REIMS_CTL_EXE }
    $cmd = Get-Command reims-ctl.exe -ErrorAction SilentlyContinue
    if ($cmd)               { $candidates += $cmd.Source }
    $candidates += (Join-Path $env:LOCALAPPDATA 'Programs\WSM\cache\cargo\bin\reims-ctl.exe')
    foreach ($c in $candidates) { if ($c -and (Test-Path -LiteralPath $c)) { return (Resolve-Path -LiteralPath $c).Path } }
    Fail ("reims-ctl.exe not found. Pass -ReimsCtl <path>, set REIMS_CTL_EXE, or put it on PATH.`n" +
          "  Get it from a reims-vgpu release: https://github.com/steelbrain/reims-vgpu/releases")
}

# Use a folder only if it exists; otherwise leave reims-ctl on its own defaults.
function Resolve-Dir([string]$given, [string]$envValue, [string]$default, [string]$flag) {
    if ($given) {
        if (Test-Path -LiteralPath $given -PathType Container) { return (Resolve-Path -LiteralPath $given).Path }
        Fail "Folder given with $flag does not exist: $given"
    }
    foreach ($d in @($envValue, $default)) {
        if ($d -and (Test-Path -LiteralPath $d -PathType Container)) { return (Resolve-Path -LiteralPath $d).Path }
    }
    return $null
}

$Exe = Resolve-ReimsCtl
$cfg  = Resolve-Dir $ConfigDir $env:REIMS_CTL_CONFIG_DIR (Join-Path $WsmRuntime 'config\reims-ctl') '-ConfigDir'
$data = Resolve-Dir $DataDir   $env:REIMS_CTL_DATA_DIR   (Join-Path $WsmRuntime 'reims-ctl')        '-DataDir'
if ($cfg)  { $env:REIMS_CTL_CONFIG_DIR = $cfg }
if ($data) { $env:REIMS_CTL_DATA_DIR = $data }

function Get-VmToml {
    $dir = (& $Exe list 2>$null | Select-String -Pattern "^\s*$([regex]::Escape($Vm))\s+\S+\s+\S+\s+\S+\s+\S+\s+(.+)$")
    if ($dir) {
        $p = $dir.Matches[0].Groups[1].Value.Trim() -replace '^~', $HOME
        return (Join-Path $p 'vm.toml')
    }
    if ($env:REIMS_CTL_DATA_DIR) { return (Join-Path $env:REIMS_CTL_DATA_DIR "vms\$Vm\vm.toml") }
    return $null
}


function Invoke-Ctl {
    & $Exe @args
    if ($LASTEXITCODE -ne 0) { Fail "reims-ctl $($args -join ' ') failed (exit $LASTEXITCODE)." }
}

function Test-Running {
    $out = & $Exe list 2>$null | Select-String -Pattern "^\s*$([regex]::Escape($Vm))\s+(\S+)"
    if (-not $out) { Fail "No VM named '$Vm'. Check -Vm, or run: & '$Exe' list" }
    return $out.Matches[0].Groups[1].Value -ne 'stopped'
}

# ---------- CPU core detection ----------
if (-not ('CpuSets' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class CpuSets {
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetSystemCpuSetInformation(IntPtr info, uint len, out uint retLen, IntPtr proc, uint flags);
    // Returns pairs: (logical processor index, efficiency class)
    public static List<int[]> Get() {
        var list = new List<int[]>();
        uint len;
        GetSystemCpuSetInformation(IntPtr.Zero, 0, out len, IntPtr.Zero, 0);
        IntPtr buf = Marshal.AllocHGlobal((int)len);
        try {
            if (!GetSystemCpuSetInformation(buf, len, out len, IntPtr.Zero, 0)) return list;
            int off = 0;
            while (off < len) {
                int size = Marshal.ReadInt32(buf, off);
                // SYSTEM_CPU_SET_INFORMATION.CpuSet: Group @+12 (WORD), LogicalProcessorIndex @+14 (BYTE), EfficiencyClass @+18 (BYTE)
                int group = Marshal.ReadInt16(buf, off + 12);
                int lp    = Marshal.ReadByte(buf, off + 14);
                int eff   = Marshal.ReadByte(buf, off + 18);
                if (group == 0) list.Add(new int[] { lp, eff });
                off += size;
            }
        } finally { Marshal.FreeHGlobal(buf); }
        return list;
    }
}
'@
}

function Get-PerformanceMask {
    $sets = [CpuSets]::Get()
    if ($sets.Count -eq 0) { return $null }
    $max = ($sets | ForEach-Object { $_[1] } | Measure-Object -Maximum).Maximum
    $min = ($sets | ForEach-Object { $_[1] } | Measure-Object -Minimum).Minimum
    if ($max -eq $min) { return $null }   # not a hybrid CPU: nothing to pin
    [long]$mask = 0
    foreach ($s in $sets) { if ($s[1] -eq $max -and $s[0] -lt 63) { $mask = $mask -bor ([long]1 -shl $s[0]) } }
    return $mask
}

function Show-Cores {
    $sets = [CpuSets]::Get()
    $sets | ForEach-Object { [pscustomobject]@{ LogicalCpu = $_[0]; EfficiencyClass = $_[1] } } | Format-Table -AutoSize
    $m = Get-PerformanceMask
    if ($m) { "Performance-core mask: 0x{0:X}" -f $m } else { "Not a hybrid CPU (or detection failed): no pinning would be done." }
}

# ---------- QEMU process ----------
function Wait-Qemu([datetime]$since) {
    $deadline = (Get-Date).AddSeconds($WaitTimeout)
    while ((Get-Date) -lt $deadline) {
        $p = Get-Process qemu-system-x86_64 -ErrorAction SilentlyContinue |
             Where-Object { try { $_.StartTime -ge $since.AddSeconds(-5) } catch { $false } } |
             Select-Object -First 1
        if ($p) { return $p }
        Start-Sleep -Milliseconds 500
    }
    return $null
}

function Set-QemuAffinity($proc) {
    if ($NoPin) { Write-Host "CPU pinning skipped (-NoPin)."; return }
    if ($AffinityMask) { [long]$mask = [Convert]::ToInt64(($AffinityMask -replace '^0x', ''), 16) }
    else { $mask = Get-PerformanceMask }
    if (-not $mask) { Write-Host "No hybrid CPU detected: leaving QEMU on all cores."; return }
    try {
        $proc.ProcessorAffinity = [IntPtr]$mask
        $proc.PriorityClass = $Priority
        Write-Host ("Pinned QEMU (pid {0}) to mask 0x{1:X}, priority {2}." -f $proc.Id, $mask, $Priority)
    } catch {
        Write-Host "warning: could not set affinity/priority: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

# ---------- commands ----------
function Do-Start {
    if (Test-Running) { Fail "VM '$Vm' already runs. Stop it first: .\macos-desktop.ps1 stop" }
    if (Get-Process wsmd -ErrorAction SilentlyContinue) {
        Write-Host "warning: WSM (wsmd) is running. It can capture and hide the full-desktop window. Quit WSM first if the window does not appear." -ForegroundColor Yellow
    }
    if ($FullDesktop) {
        $VmToml = Get-VmToml
        if (-not $VmToml -or -not (Test-Path -LiteralPath $VmToml)) { Fail "vm.toml not found at $VmToml" }
        $bak = "$VmToml.$(Get-Date -Format yyyyMMdd-HHmmss).bak"
        Copy-Item -LiteralPath $VmToml -Destination $bak
        Write-Host "Backed up vm.toml to $bak"
        Invoke-Ctl set $Vm --env REIMS_VGPU_WINDOW=1
        Write-Host "Full-desktop mode on (REIMS_VGPU_WINDOW=1)."
    }
    $since = Get-Date
    Invoke-Ctl start $Vm
    Write-Host "Waiting for QEMU (up to $WaitTimeout s)..."
    $p = Wait-Qemu $since
    if (-not $p) { Fail "QEMU did not appear within $WaitTimeout s. See: & '$Exe' logs $Vm" }
    Set-QemuAffinity $p
}

function Do-Stop {
    if (-not (Test-Running)) { Write-Host "VM '$Vm' is not running."; return }
    if ($Force) { Invoke-Ctl stop $Vm --force } else { Invoke-Ctl stop $Vm }
}

function Do-Status {
    Invoke-Ctl show $Vm
    Get-Process qemu-system-x86_64 -ErrorAction SilentlyContinue | ForEach-Object {
        try { "QEMU pid {0}: affinity 0x{1:X}, priority {2}" -f $_.Id, [long]$_.ProcessorAffinity, $_.PriorityClass } catch { "QEMU pid $($_.Id)" }
    }
}

switch ($Command) {
    'start'  { Do-Start }
    'stop'   { Do-Stop }
    'status' { Do-Status }
    'cores'  { Show-Cores }
    default  { Get-Help $PSCommandPath -Detailed }
}
