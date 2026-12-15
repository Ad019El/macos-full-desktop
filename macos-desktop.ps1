<#
.SYNOPSIS
  Check, create, install and run reims-vgpu macOS VMs on Windows, with the full desktop in one window.

.DESCRIPTION
  A toolbox around reims-ctl (from reims-vgpu). It:
    - checks whether this PC can run a macOS VM, then creates one (macOS comes straight from Apple),
    - makes a desktop shortcut and a start command once macOS is installed,
    - finds reims-ctl and existing VM folders (WSM's included),
    - sets REIMS_VGPU_WINDOW=1 so the whole macOS desktop shows in one window,
    - starts, stops and reports on the VM,
    - optionally pins QEMU to the CPU's performance cores and raises its priority.

.EXAMPLE
  .\macos-desktop.ps1 check
.EXAMPLE
  .\macos-desktop.ps1 create mymac -MacOS tahoe
.EXAMPLE
  .\macos-desktop.ps1 finish mymac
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
    [ValidateSet('check', 'create', 'finish', 'list', 'delete', 'start', 'stop', 'status', 'cores', 'engine', 'clean', 'help')]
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
    [string]$EngineDir,             # where engine builds are kept
    [switch]$OldEngines,            # clean: also remove engines other than the current one
    [switch]$Logs,                  # clean: also remove rotated QEMU logs
    [string[]]$Installers,          # clean: macOS installer downloads to delete (names from reims-ctl downloads)
    [switch]$KeepZip,               # engine install: keep the downloaded archive
    [switch]$DryRun,                # clean: only show what would be removed

    # create
    [string]$MacOS = 'latest',      # tahoe, sequoia, 26, latest, ... (downloaded from Apple by reims-ctl)
    [string]$DiskSize = '128G',
    [int]$Cpus,                     # default: the performance threads (hybrid CPU) or half the threads
    [string]$Memory,                # default: half the RAM, 4G to 16G
    [switch]$Offline,               # full offline installer (13-20 GB) instead of the recovery image
    [string]$Gpu,                   # number or name from: reims-ctl gpus
    [string]$Resolution,            # e.g. 1600x900
    [string]$Lang,                  # installer language, e.g. en-US:0
    [string]$VmDir,                 # parent folder for the new VM
    [switch]$SkipCheck,
    [switch]$NoStart,
    # finish
    [switch]$NoShortcut,
    [switch]$NoPath,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Rest
)

$ErrorActionPreference = 'Stop'

function Fail([string]$msg) {
    Write-Host "error: $msg" -ForegroundColor Red
    exit 1
}


# Allow GNU-style flags such as --full-desktop / --no-pin / --vm NAME.
$Pos = @()
$VmGiven = $PSBoundParameters.ContainsKey('Vm')
for ($i = 0; $i -lt $Rest.Count; $i++) {
    switch ($Rest[$i]) {
        '--full-desktop' { $FullDesktop = $true }
        '--no-pin'       { $NoPin = $true }
        '--force'        { $Force = $true }
        '--vm'           { $Vm = $Rest[++$i]; $VmGiven = $true }
        '--macos'        { $MacOS = $Rest[++$i] }
        '--disk-size'    { $DiskSize = $Rest[++$i] }
        '--cpus'         { $Cpus = [int]$Rest[++$i] }
        '--memory'       { $Memory = $Rest[++$i] }
        '--offline'      { $Offline = $true }
        '--gpu'          { $Gpu = $Rest[++$i] }
        '--resolution'   { $Resolution = $Rest[++$i] }
        '--lang'         { $Lang = $Rest[++$i] }
        '--vm-dir'       { $VmDir = $Rest[++$i] }
        '--skip-check'   { $SkipCheck = $true }
        '--no-start'     { $NoStart = $true }
        '--no-shortcut'  { $NoShortcut = $true }
        '--no-path'      { $NoPath = $true }
        '--reims-ctl'    { $ReimsCtl = $Rest[++$i] }
        '--config-dir'   { $ConfigDir = $Rest[++$i] }
        '--data-dir'     { $DataDir = $Rest[++$i] }
        '--affinity'     { $AffinityMask = $Rest[++$i] }
        '--priority'     { $Priority = $Rest[++$i] }
        '--wait-timeout' { $WaitTimeout = [int]$Rest[++$i] }
        '--engine-dir'   { $EngineDir = $Rest[++$i] }
        '--old-engines'  { $OldEngines = $true }
        '--logs'         { $Logs = $true }
        '--installers'   { $Installers = @($Rest[++$i] -split ',') }
        '--keep-zip'     { $KeepZip = $true }
        '--dry-run'      { $DryRun = $true }
        { $_ -notlike '-*' } { $Pos += $Rest[$i] }
        default          { Fail "Unknown option '$($Rest[$i])'. Run '$Me help'." }
    }
}

# ---------- path discovery ----------
$WsmRuntime = Join-Path $env:LOCALAPPDATA 'Programs\WSM\runtime'

# Engines (reims-vgpu builds) this tool installs: one folder per release tag.
if (-not $EngineDir) { $EngineDir = if ($env:MFD_ENGINE_DIR) { $env:MFD_ENGINE_DIR } else { Join-Path $env:LOCALAPPDATA 'macos-full-desktop\engines' } }
$CurrentFile = Join-Path $EngineDir 'current.txt'

function Get-CurrentEngine {
    if (Test-Path -LiteralPath $CurrentFile) {
        $t = (Get-Content -LiteralPath $CurrentFile -Raw).Trim()
        if ($t -and (Test-Path -LiteralPath (Join-Path $EngineDir "$t\bin\reims-ctl.exe"))) { return $t }
    }
    return $null
}

function Resolve-ReimsCtl([switch]$Optional) {
    $candidates = @()
    if ($ReimsCtl)          { $candidates += $ReimsCtl }
    if ($env:REIMS_CTL_EXE) { $candidates += $env:REIMS_CTL_EXE }
    $cur = Get-CurrentEngine
    if ($cur)               { $candidates += (Join-Path $EngineDir "$cur\bin\reims-ctl.exe") }
    $cmd = Get-Command reims-ctl.exe -ErrorAction SilentlyContinue
    if ($cmd)               { $candidates += $cmd.Source }
    $candidates += (Join-Path $env:LOCALAPPDATA 'Programs\WSM\cache\cargo\bin\reims-ctl.exe')
    foreach ($c in $candidates) { if ($c -and (Test-Path -LiteralPath $c)) { return (Resolve-Path -LiteralPath $c).Path } }
    if ($Optional) { return $null }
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

$Exe = if ($Command -in 'cores', 'help', 'engine', 'clean', 'check', 'create') { Resolve-ReimsCtl -Optional } else { Resolve-ReimsCtl }
$cfg  = Resolve-Dir $ConfigDir $env:REIMS_CTL_CONFIG_DIR (Join-Path $WsmRuntime 'config\reims-ctl') '-ConfigDir'
$data = Resolve-Dir $DataDir   $env:REIMS_CTL_DATA_DIR   (Join-Path $WsmRuntime 'reims-ctl')        '-DataDir'
if ($cfg)  { $env:REIMS_CTL_CONFIG_DIR = $cfg }
if ($data) { $env:REIMS_CTL_DATA_DIR = $data }

# Runs reims-ctl for an answer the script reads, keeping its stderr out of the script's own error
# stream: a new reims-ctl prints a one-time update notice on stderr, and Windows PowerShell 5.1 at
# $ErrorActionPreference = 'Stop' turns a native program's stderr into a terminating error, which
# would end the script before it used the answer.
function Get-CtlOutput {
    param([string[]]$CtlArgs)
    $was = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { return @(& $Exe @CtlArgs 2>$null) }
    finally { $ErrorActionPreference = $was }
}

function Get-VmToml {
    if (-not $Exe) { return $null }
    $dir = (Get-CtlOutput -CtlArgs @('list') | Select-String -Pattern "^\s*$([regex]::Escape($Vm))\s+\S+\s+\S+\s+\S+\s+\S+\s+(.+)$")
    if ($dir) {
        $p = $dir.Matches[0].Groups[1].Value.Trim() -replace '^~', $HOME
        return (Join-Path $p 'vm.toml')
    }
    if ($env:REIMS_CTL_DATA_DIR) { return (Join-Path $env:REIMS_CTL_DATA_DIR "vms\$Vm\vm.toml") }
    return $null
}


function Invoke-Ctl {
    # A native program's stderr is not an error: a new reims-ctl's one-time notice lands there,
    # and the exit code below is what says the command failed.
    $was = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { & $Exe @args } finally { $ErrorActionPreference = $was }
    if ($LASTEXITCODE -ne 0) { Fail "reims-ctl $($args -join ' ') failed (exit $LASTEXITCODE)." }
}

function Test-Running {
    $out = Get-CtlOutput -CtlArgs @('list') | Select-String -Pattern "^\s*$([regex]::Escape($Vm))\s+(\S+)"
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
    if (Test-Running) { Fail "VM '$Vm' already runs. Stop it first: $Me stop" }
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

# ---------- engines ----------
$Repo = 'steelbrain/reims-vgpu'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

function Get-Releases {
    try { Invoke-RestMethod "https://api.github.com/repos/$Repo/releases?per_page=40" -Headers @{ 'User-Agent' = 'macos-full-desktop' } }
    catch { Fail "Could not reach GitHub to list releases: $($_.Exception.Message)" }
}

function Find-Release([string]$which) {
    $rels = Get-Releases
    $r = switch ($which) {
        'stable'  { $rels | Where-Object { -not $_.prerelease -and -not $_.draft } | Select-Object -First 1 }
        'nightly' { $rels | Where-Object { $_.tag_name -like 'nightly-*' } | Select-Object -First 1 }
        default   { $rels | Where-Object { $_.tag_name -eq $which } | Select-Object -First 1 }
    }
    if (-not $r) { Fail "No release '$which' found. See: $Me engine list" }
    return $r
}

function Get-Installed {
    if (-not (Test-Path -LiteralPath $EngineDir)) { return @() }
    Get-ChildItem -LiteralPath $EngineDir -Directory | Where-Object { $_.Name -ne '_cache' -and (Test-Path (Join-Path $_.FullName 'bin\reims-ctl.exe')) } | ForEach-Object Name
}

function Get-FolderSize([string]$p) {
    if (-not (Test-Path -LiteralPath $p)) { return 0 }
    $s = (Get-ChildItem -LiteralPath $p -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
    if ($s) { return [long]$s } else { return 0 }
}
function Format-Size([long]$b) { if ($b -ge 1GB) { '{0:N1} GB' -f ($b / 1GB) } else { '{0:N0} MB' -f ($b / 1MB) } }

function Backup-OpenCore {
    $toml = Get-VmToml
    if (-not $toml) { return }
    $oc = Join-Path (Split-Path $toml) 'opencore.qcow2'
    if (Test-Path -LiteralPath $oc) {
        $bak = "$oc.$(Get-Date -Format yyyyMMdd-HHmmss).bak"
        Copy-Item -LiteralPath $oc -Destination $bak
        Write-Host "Backed up opencore.qcow2 to $bak"
    }
}

function Use-Engine([string]$tag) {
    if (-not (Test-Path -LiteralPath (Join-Path $EngineDir "$tag\bin\reims-ctl.exe"))) { Fail "Engine '$tag' is not installed. Run: $Me engine install $tag" }
    $script:Exe = Join-Path $EngineDir "$tag\bin\reims-ctl.exe"
    if (-not (Test-VmExists $Vm)) {
        Set-Content -LiteralPath $CurrentFile -Value $tag
        Write-Host "Now using engine $tag."
        return
    }
    if (Test-Running) { Fail "Stop the VM before switching engines: $Me stop" }
    Backup-OpenCore
    Set-Content -LiteralPath $CurrentFile -Value $tag
    Write-Host "Now using engine $tag."
    Write-Host "Updating the VM's OpenCore image to this engine's drivers (same Mac identity)..."
    $was = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { & $Exe update-opencore $Vm } finally { $ErrorActionPreference = $was }
    if ($LASTEXITCODE -ne 0) { Write-Host "warning: update-opencore failed; reims-ctl start will try again. Your old image is backed up." -ForegroundColor Yellow }
}

function Install-Engine([string]$which) {
    $rel = Find-Release $which
    $tag = $rel.tag_name -replace '^nightly-', ''
    $dest = Join-Path $EngineDir $tag
    if (Test-Path -LiteralPath (Join-Path $dest 'bin\reims-ctl.exe')) { Write-Host "Engine $tag is already installed."; Use-Engine $tag; return }
    $asset = $rel.assets | Where-Object { $_.name -like 'reims-vgpu-*-windows-x86_64.zip' } | Select-Object -First 1
    $sums  = $rel.assets | Where-Object { $_.name -eq 'SHA256SUMS' } | Select-Object -First 1
    if (-not $asset) { Fail "Release $($rel.tag_name) has no Windows build." }
    $cache = Join-Path $EngineDir '_cache'
    New-Item -ItemType Directory -Force -Path $cache | Out-Null
    $zip = Join-Path $cache $asset.name
    Write-Host ("Downloading {0} ({1})..." -f $asset.name, (Format-Size $asset.size))
    $old = $ProgressPreference; $ProgressPreference = 'SilentlyContinue'
    try { Invoke-WebRequest $asset.browser_download_url -OutFile $zip -UseBasicParsing -Headers @{ 'User-Agent' = 'macos-full-desktop' } }
    catch { Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue; Fail "Download failed: $($_.Exception.Message)" }
    finally { $ProgressPreference = $old }
    if ($sums) {
        $txt = (Invoke-WebRequest $sums.browser_download_url -UseBasicParsing -Headers @{ 'User-Agent' = 'macos-full-desktop' }).Content
        if ($txt -is [byte[]]) { $txt = [Text.Encoding]::UTF8.GetString($txt) }
        $want = ($txt -split "`n" | Where-Object { $_ -match "\s\*?$([regex]::Escape($asset.name))\s*$" } | Select-Object -First 1) -replace '\s.*$', ''
        $got = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
        if (-not $want -or $want -ne $got) { Remove-Item -LiteralPath $zip -Force; Fail "Checksum mismatch for $($asset.name): download deleted." }
        Write-Host "SHA256 verified."
    } else { Write-Host "warning: release has no SHA256SUMS; not verified." -ForegroundColor Yellow }
    $tmp = Join-Path $EngineDir "_tmp-$tag"
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
    Expand-Archive -LiteralPath $zip -DestinationPath $tmp
    $root = $tmp
    $inner = @(Get-ChildItem -LiteralPath $tmp)
    if ($inner.Count -eq 1 -and $inner[0].PSIsContainer) { $root = $inner[0].FullName }
    if (-not (Test-Path -LiteralPath (Join-Path $root 'bin\reims-ctl.exe'))) { Remove-Item -LiteralPath $tmp -Recurse -Force; Fail "Unexpected archive layout: bin\reims-ctl.exe not found." }
    Move-Item -LiteralPath $root -Destination $dest
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
    if (-not $KeepZip) { Remove-Item -LiteralPath $zip -Force }
    Write-Host "Installed engine $tag to $dest"
    Use-Engine $tag
}

function Do-Engine {
    $sub = if ($Pos.Count -gt 0) { $Pos[0] } else { 'list' }
    $arg = if ($Pos.Count -gt 1) { $Pos[1] } else { $null }
    switch ($sub) {
        'list' {
            $cur = Get-CurrentEngine
            Write-Host "Engine in use: $(if ($cur) { $cur } else { "none managed here; using $Exe" })"
            Write-Host "Installed ($EngineDir):"
            foreach ($t in Get-Installed) { "  {0} {1,-24} {2}" -f $(if ($t -eq $cur) { '*' } else { ' ' }), $t, (Format-Size (Get-FolderSize (Join-Path $EngineDir $t))) }
            $rels = Get-Releases
            $st = $rels | Where-Object { -not $_.prerelease -and -not $_.draft } | Select-Object -First 1
            $ni = $rels | Where-Object { $_.tag_name -like 'nightly-*' } | Select-Object -First 1
            Write-Host "Available: stable = $($st.tag_name), nightly = $($ni.tag_name)"
        }
        'install' { if (-not $arg) { Fail "Usage: engine install <stable|nightly|TAG>" }; Install-Engine $arg }
        'use'     {
            if (-not $arg) { Fail "Usage: engine use <TAG|stable|nightly>" }
            if ($arg -in 'stable', 'nightly') { $arg = (Find-Release $arg).tag_name -replace '^nightly-', '' }
            Use-Engine $arg
        }
        'remove'  {
            if (-not $arg) { Fail "Usage: engine remove <TAG>" }
            if ($arg -eq (Get-CurrentEngine)) { Fail "Engine $arg is in use. Switch first: engine use <other>" }
            $p = Join-Path $EngineDir $arg
            if (-not (Test-Path -LiteralPath $p)) { Fail "Engine $arg is not installed." }
            Remove-Item -LiteralPath $p -Recurse -Force; Write-Host "Removed engine $arg."
        }
        default { Fail "Unknown engine command '$sub'. Use: list, install, use, remove." }
    }
}

function Remove-ForClean([string]$path, [string]$label) {
    if (-not (Test-Path -LiteralPath $path)) { return [long]0 }
    $item = Get-Item -LiteralPath $path -Force
    $size = if ($item.PSIsContainer) { Get-FolderSize $path } else { [long]$item.Length }
    if ($DryRun) { Write-Host ("would remove {0} ({1}): {2}" -f $label, (Format-Size $size), $path) }
    else { Remove-Item -LiteralPath $path -Recurse -Force; Write-Host ("removed {0} ({1})" -f $label, (Format-Size $size)) }
    return $size
}

function Do-Clean {
    [long]$freed = 0
    if (Test-Path -LiteralPath $EngineDir) {
        $freed += Remove-ForClean (Join-Path $EngineDir '_cache') 'download cache'
        Get-ChildItem -LiteralPath $EngineDir -Directory -Filter '_tmp-*' | ForEach-Object { $freed += Remove-ForClean $_.FullName 'unfinished install' }
        if ($OldEngines) {
            $cur = Get-CurrentEngine
            if (-not $cur) { Write-Host "No engine is selected here: not removing any engines." }
            else { foreach ($t in Get-Installed) { if ($t -ne $cur) { $freed += Remove-ForClean (Join-Path $EngineDir $t) "engine $t" } } }
        }
    }
    if ($Logs) {
        $toml = Get-VmToml
        if ($toml) {
            # Only rotated logs (qemu.1.log ...); the live qemu.log and other logs stay.
            Get-ChildItem -LiteralPath (Join-Path (Split-Path $toml) 'logs') -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -match '^qemu\.\d+\.log$' } |
                ForEach-Object { $freed += Remove-ForClean $_.FullName "log $($_.Name)" }
        } else { Write-Host "VM '$Vm' not found: no logs removed." }
    }
    if ($Installers) {
        if (-not $Exe) { Fail "reims-ctl not found: can't delete installer downloads." }
        if ($DryRun) { Write-Host "would ask reims-ctl to delete: $($Installers -join ', ')" } else { Invoke-Ctl downloads delete @Installers }
    }
    Write-Host ("{0} {1}." -f $(if ($DryRun) { 'Would free' } else { 'Freed' }), (Format-Size $freed))
    if (-not $Installers -and $Exe) { Write-Host "macOS installer downloads (delete with -Installers NAME):"; Invoke-Ctl downloads }
}

# ---------- toolbox: check, create, finish, list, delete ----------
$AppHome = Split-Path $EngineDir -Parent
$BinDir  = Join-Path $AppHome 'bin'

# One-line install: `irm <raw url> | iex` runs with no script file on disk, so `finish` would
# have nothing to copy into $BinDir. In that case the script saves a copy of itself first and
# from then on runs like a normal install. MFD_SELF_URL points it at a tag or a fork.
$SelfUrl  = if ($env:MFD_SELF_URL) { $env:MFD_SELF_URL } else { 'https://raw.githubusercontent.com/Ad019El/macos-full-desktop/main/macos-desktop.ps1' }
$SelfPath = Join-Path $BinDir 'macos-desktop.ps1'

function Save-Self([string]$dest) {
    New-Item -ItemType Directory -Force -Path (Split-Path $dest -Parent) | Out-Null
    $tmp = "$dest.new"
    try {
        # Windows PowerShell 5.1 still defaults to TLS 1.0 for web requests.
        try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
        Write-Host "Downloading macos-desktop to $dest ..."
        Invoke-WebRequest -Uri $SelfUrl -OutFile $tmp
    } catch {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        Fail ("Could not download the script from $SelfUrl`n  $($_.Exception.Message)`n" +
              "  Save it once and run that copy instead: Invoke-WebRequest $SelfUrl -OutFile macos-desktop.ps1")
    }
    Move-Item -LiteralPath $tmp -Destination $dest -Force
}

function Add-UserPath([string]$hint) {
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    if (-not (($userPath -split ';') -contains $BinDir)) {
        [Environment]::SetEnvironmentVariable('Path', ((@($userPath, $BinDir) | Where-Object { $_ }) -join ';'), 'User')
        Write-Host "Added $BinDir to your PATH (open a new terminal to use $hint)."
    }
}

# How to tell the user to run this tool again: a piped/installed copy is `macos-desktop`,
# a copy checked out from the repo is .\macos-desktop.ps1.
$Piped = -not $PSCommandPath -or -not (Test-Path -LiteralPath $PSCommandPath)
$Me = if ($Piped -or (Split-Path $PSCommandPath -Parent) -eq $BinDir) { 'macos-desktop' } else { '.\macos-desktop.ps1' }

if ($Piped) {
    Save-Self $SelfPath
    Set-Content -LiteralPath (Join-Path $BinDir 'macos-desktop.cmd') -Encoding ASCII `
        -Value "@echo off`r`npowershell -NoProfile -ExecutionPolicy Bypass -File `"%~dp0macos-desktop.ps1`" %*`r`n"
    if (-not $NoPath) { Add-UserPath 'macos-desktop' }
    Write-Host "Installed: $SelfPath"
    if (($env:Path -split ';') -contains $BinDir) { Write-Host "Run: macos-desktop check" }
    else { Write-Host "Run: macos-desktop check   (in a new terminal, or now: `"$SelfPath`" check)" }
    Write-Host ""
}

if (-not ('HostCpu' -as [type])) {
Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;
public static class HostCpu {
    [DllImport("kernel32.dll")] static extern bool IsProcessorFeaturePresent(uint f);
    public static bool Avx2() { return IsProcessorFeaturePresent(40); }   // PF_AVX2_INSTRUCTIONS_AVAILABLE
    public static bool Sse42() { return IsProcessorFeaturePresent(38); }  // PF_SSE4_2_INSTRUCTIONS_AVAILABLE
}
'@
}

function Test-VmExists([string]$name) {
    if (-not $Exe) { return $false }
    return [bool](Get-CtlOutput -CtlArgs @('list') | Select-String -Pattern "^\s*$([regex]::Escape($name))\s+\S+")
}

function Get-VmDir([string]$name) {
    $l = Get-CtlOutput -CtlArgs @('list') | Select-String -Pattern "^\s*$([regex]::Escape($name))\s+\S+\s+\S+\s+\S+\s+\S+\s+(.+)$"
    if ($l) { return ($l.Matches[0].Groups[1].Value.Trim() -replace '^~', $HOME) }
    return $null
}

function Get-HostSizing {
    $cs = Get-CimInstance Win32_ComputerSystem
    $ramGB = [math]::Floor($cs.TotalPhysicalMemory / 1GB)
    $logical = [Environment]::ProcessorCount
    $mask = Get-PerformanceMask
    $perf = 0
    if ($mask) { for ($i = 0; $i -lt 63; $i++) { if ($mask -band ([long]1 -shl $i)) { $perf++ } } }
    $cpus = if ($perf -ge 4) { $perf } else { [math]::Max(2, [math]::Floor($logical / 2)) }
    $mem = [math]::Min(16, [math]::Max(4, [math]::Floor($ramGB / 2)))
    [pscustomobject]@{ RamGB = $ramGB; Logical = $logical; Cpus = [int]$cpus; MemoryGB = [int]$mem }
}

function Get-FreeGB([string]$path) {
    $p = $path
    while ($p -and -not (Test-Path -LiteralPath $p)) { $p = Split-Path $p -Parent }
    if (-not $p) { $p = $env:LOCALAPPDATA }
    $root = [IO.Path]::GetPathRoot((Resolve-Path -LiteralPath $p).Path)
    return [math]::Floor((New-Object IO.DriveInfo $root).AvailableFreeSpace / 1GB)
}

function Get-DiskSizeGB([string]$size) {
    if ($size -match '^(\d+)\s*([GgTt])?$') { $n = [int]$Matches[1]; if ($Matches[2] -in 'T', 't') { $n *= 1024 }; return $n }
    Fail "Disk size '$size' not understood. Use a size such as 128G."
}

function Do-Check([string]$targetDir, [int]$diskGB = 128, [switch]$OfflineInstaller) {
    $script:checkFail = 0; $script:checkWarn = 0
    function Pass([string]$m) { Write-Host "  [ OK ] $m" -ForegroundColor Green }
    function Warn([string]$m) { Write-Host "  [WARN] $m" -ForegroundColor Yellow; $script:checkWarn++ }
    function Bad([string]$m)  { Write-Host "  [FAIL] $m" -ForegroundColor Red; $script:checkFail++ }

    Write-Host "Checking this PC for a macOS VM..."
    $os = [Environment]::OSVersion.Version
    if (-not [Environment]::Is64BitOperatingSystem) { Bad "64-bit Windows is required." }
    elseif ($os.Build -lt 19041) { Bad "Windows 10 2004 (build 19041) or later is required; this is build $($os.Build)." }
    else { Pass "Windows build $($os.Build), 64-bit" }

    $cs = Get-CimInstance Win32_ComputerSystem
    $whp = Test-Path (Join-Path $env:SystemRoot 'System32\WinHvPlatform.dll')
    if ($whp -and $cs.HypervisorPresent) { Pass "Windows Hypervisor Platform is on" }
    elseif ($whp) { Bad "Windows Hypervisor Platform is installed but the hypervisor isn't running. Turn on virtualization (VT-x / AMD-V) in the BIOS, then restart." }
    else { Bad "Windows Hypervisor Platform is off. Turn it on (admin PowerShell): Enable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform  - then restart." }

    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    if ($cpu.Manufacturer -eq 'GenuineIntel') { Pass "CPU: $($cpu.Name.Trim())" }
    elseif ($cpu.Manufacturer -eq 'AuthenticAMD') { Warn "CPU: $($cpu.Name.Trim()) - AMD hosts are less proven with macOS guests on WHPX than Intel." }
    else { Bad "CPU: $($cpu.Name.Trim()) - an x86-64 Intel or AMD CPU is required." }
    if ([HostCpu]::Avx2()) { Pass "CPU has AVX2 (needed by macOS 13 and later)" }
    elseif ([HostCpu]::Sse42()) { Warn "CPU has no AVX2: only macOS 12 or older will run. Use -MacOS monterey." }
    else { Bad "CPU lacks SSE4.2: macOS will not run." }

    $s = Get-HostSizing
    if ($s.RamGB -ge 16) { Pass "RAM: $($s.RamGB) GB (VM would get $($s.MemoryGB) GB)" }
    elseif ($s.RamGB -ge 8) { Warn "RAM: $($s.RamGB) GB - works, but 16 GB or more is much smoother." }
    else { Bad "RAM: $($s.RamGB) GB - at least 8 GB is required." }
    $mask = Get-PerformanceMask
    $cores = if ($mask) { "hybrid CPU, $($s.Cpus) performance threads for the VM" } else { "$($s.Logical) threads, VM would get $($s.Cpus)" }
    Pass "Cores: $cores"

    $dl = if ($OfflineInstaller) { 20 } else { 2 }
    $need = $dl + [math]::Min($diskGB, 40) + 5
    $free = Get-FreeGB $targetDir
    if ($free -ge $need + 40) { Pass "Free disk: $free GB (about $need GB used at first, growing up to $diskGB GB)" }
    elseif ($free -ge $need) { Warn "Free disk: $free GB - enough to install, but the VM disk can grow up to $diskGB GB." }
    else { Bad "Free disk: $free GB - at least $need GB is needed to download and install." }

    if (-not (Test-Path (Join-Path $env:SystemRoot 'System32\vulkan-1.dll'))) { Bad "No Vulkan runtime found. Install or update your GPU driver (Intel, NVIDIA or AMD)." }
    elseif ($Exe) {
        $gpus = @(Get-CtlOutput -CtlArgs @('gpus') | Where-Object { $_ -match '^\s*\d+\.\s' })
        if ($gpus.Count -gt 0) { foreach ($g in $gpus) { Pass ("Vulkan GPU: " + (($g.Trim() -replace '\s+\[.*$', '') -replace '^\d+\.\s*', '')) } }
        else { Bad "No Vulkan GPU found by reims-ctl. Update your GPU driver." }
    } else { Pass "Vulkan runtime present (GPUs are listed once the engine is installed)" }

    if (Get-Process wsmd -ErrorAction SilentlyContinue) { Warn "WSM is running. Quit it before starting a VM here, or it hides the window." }
    $bat = Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($bat -and $bat.BatteryStatus -eq 1) { Warn "Running on battery. Plug in and avoid battery-saver / low-power modes: they cause stutter and freezes." }

    if ($script:checkFail) { Write-Host "Result: $($script:checkFail) problem(s) to fix before creating a VM." -ForegroundColor Red }
    elseif ($script:checkWarn) { Write-Host "Result: ready, with $($script:checkWarn) warning(s)." -ForegroundColor Yellow }
    else { Write-Host "Result: ready." -ForegroundColor Green }
    return $script:checkFail
}

function Get-StartArgs([string]$name, [string]$script) {
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$script`"", 'start', '-Vm', "`"$name`"", '-FullDesktop')
    if ($env:REIMS_CTL_CONFIG_DIR) { $a += @('-ConfigDir', "`"$env:REIMS_CTL_CONFIG_DIR`"") }
    if ($env:REIMS_CTL_DATA_DIR)   { $a += @('-DataDir', "`"$env:REIMS_CTL_DATA_DIR`"") }
    if ($ReimsCtl)                 { $a += @('-ReimsCtl', "`"$ReimsCtl`"") }
    if ($NoPin)                    { $a += '-NoPin' }
    return ($a -join ' ')
}

function New-Launchers([string]$name) {
    New-Item -ItemType Directory -Force -Path $BinDir | Out-Null
    $self = Join-Path $BinDir 'macos-desktop.ps1'
    if ($Piped) {
        if (-not (Test-Path -LiteralPath $self)) { Save-Self $self }
    } elseif ([IO.Path]::GetFullPath($PSCommandPath) -ne [IO.Path]::GetFullPath($self)) {
        Copy-Item -LiteralPath $PSCommandPath -Destination $self -Force
    }
    $startArgs = Get-StartArgs $name $self

    # A command: start-NAME
    $cmdFile = Join-Path $BinDir "start-$name.cmd"
    Set-Content -LiteralPath $cmdFile -Encoding ASCII -Value "@echo off`r`npowershell $startArgs %*"
    Write-Host "Command: start-$name  ($cmdFile)"

    if (-not $NoPath) { Add-UserPath "start-$name" }

    if (-not $NoShortcut) {
        $icon = $null
        if ($Exe) {
            $q = Join-Path (Split-Path (Split-Path $Exe -Parent) -Parent) 'qemu\bin\qemu-system-x86_64.exe'
            if (Test-Path -LiteralPath $q) { $icon = "$q,0" }
        }
        if (-not $icon) { $icon = "$env:SystemRoot\System32\shell32.dll,15" }
        $shell = New-Object -ComObject WScript.Shell
        $places = @([Environment]::GetFolderPath('Desktop'), (Join-Path ([Environment]::GetFolderPath('Programs')) 'macOS VMs'))
        foreach ($dir in $places) {
            New-Item -ItemType Directory -Force -Path $dir | Out-Null
            $lnk = $shell.CreateShortcut((Join-Path $dir "macOS ($name).lnk"))
            $lnk.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
            $lnk.Arguments = $startArgs
            $lnk.WorkingDirectory = $BinDir
            $lnk.IconLocation = $icon
            $lnk.WindowStyle = 7   # minimized: the console only shows progress, then closes
            $lnk.Description = "Start the macOS VM '$name' with its full desktop"
            $lnk.Save()
            Write-Host "Shortcut: $(Join-Path $dir "macOS ($name).lnk")"
        }
    }
}

function Remove-Launchers([string]$name) {
    $items = @(
        (Join-Path $BinDir "start-$name.cmd"),
        (Join-Path ([Environment]::GetFolderPath('Desktop')) "macOS ($name).lnk"),
        (Join-Path (Join-Path ([Environment]::GetFolderPath('Programs')) 'macOS VMs') "macOS ($name).lnk")
    )
    foreach ($i in $items) { if (Test-Path -LiteralPath $i) { Remove-Item -LiteralPath $i -Force; Write-Host "Removed $i" } }
}

function Get-TargetName([string]$default) {
    if ($Pos.Count -gt 0) { return $Pos[0] }
    if ($script:VmGiven) { return $Vm }
    return $default
}

function Do-Create {
    $name = Get-TargetName 'macos'
    if ($name -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') { Fail "VM name '$name' may only use letters, digits, '.', '_' and '-'." }
    $diskGB = Get-DiskSizeGB $DiskSize

    $target = if ($VmDir) { $VmDir } elseif ($env:REIMS_CTL_DATA_DIR) { $env:REIMS_CTL_DATA_DIR } else { $env:LOCALAPPDATA }
    if (-not $SkipCheck) {
        $fails = Do-Check $target $diskGB -OfflineInstaller:$Offline
        if ($fails) { Fail "Fix the problems above first (or pass -SkipCheck to try anyway)." }
        Write-Host ""
    }

    if (-not $Exe) {
        Write-Host "No reims-vgpu engine found: installing the latest stable build."
        Install-Engine 'stable'
    }
    if (Test-VmExists $name) { Fail "A VM named '$name' already exists. Pick another name, or: $Me delete $name" }

    $s = Get-HostSizing
    $cpus = if ($Cpus) { $Cpus } else { $s.Cpus }
    $mem  = if ($Memory) { $Memory } else { "$($s.MemoryGB)G" }

    $a = @('create', $name, '--macos', $MacOS, '--cpus', "$cpus", '--memory', $mem, '--disk-size', "${diskGB}G")
    if ($Offline)    { $a += @('--offline', '--network', 'false') }
    if ($VmDir)      { $a += @('--dir', (Join-Path $VmDir $name)) }
    if ($Gpu)        { $a += @('--gpu', $Gpu) }
    if ($Resolution) { $a += @('--resolution', $Resolution) }
    if ($Lang)       { $a += @('--prev-lang', $Lang) }

    Write-Host "Creating '$name': macOS $MacOS, $cpus CPUs, $mem RAM, ${diskGB} GB disk$(if ($Offline) { ', offline installer' })."
    Write-Host "reims-ctl downloads macOS directly from Apple; this can take a while."
    Invoke-Ctl @a
    Invoke-Ctl set $name --env REIMS_VGPU_WINDOW=1
    if ($Offline) {
        $d = Get-VmDir $name
        if ($d) { Set-Content -LiteralPath (Join-Path $d '.mfd-network-after-install') -Value 'on' }
    }

    Write-Host @"

VM '$name' is ready to install. In the macOS window that opens:
  1. Pick Disk Utility, choose the empty disk (about $diskGB GB), Erase it as APFS, then quit Disk Utility.
  2. Pick Reinstall macOS / Install macOS and choose that disk. The VM restarts a few times.
  3. Go through Setup Assistant until you see the desktop.
Then run:
  $Me finish $name
That removes the installer and makes a desktop shortcut and a start-$name command.

"@
    $script:Vm = $name
    $script:FullDesktop = $true
    if (-not $NoStart) { Do-Start }
}

function Do-Finish {
    $name = Get-TargetName $Vm
    if (-not (Test-VmExists $name)) { Fail "No VM named '$name'. See: $Me list" }
    $show = Get-CtlOutput -CtlArgs @('show', $name)
    if ($show | Select-String -Pattern '^\s*installer\s+(?!none)') { Invoke-Ctl eject $name; Write-Host "Installer removed (it is dropped at the next start if the VM is running)." }
    else { Write-Host "No installer attached." }
    $d = Get-VmDir $name
    if ($d -and (Test-Path -LiteralPath (Join-Path $d '.mfd-network-after-install'))) {
        Invoke-Ctl set $name --network true
        Remove-Item -LiteralPath (Join-Path $d '.mfd-network-after-install') -Force
        Write-Host "Network turned on (it was off for the offline install). It applies at the next start."
    }
    New-Launchers $name
    Write-Host "Done. Start '$name' from the desktop shortcut, the Start menu (macOS VMs), or: start-$name"
}

function Do-List {
    if (-not $Exe) { Fail "reims-ctl not found. Run: $Me engine install stable" }
    Invoke-Ctl list
}

function Do-Delete {
    $name = Get-TargetName $null
    if (-not $name) { Fail "Usage: delete NAME" }
    if (-not (Test-VmExists $name)) { Fail "No VM named '$name'. See: $Me list" }
    $script:Vm = $name
    if (Test-Running) { Fail "VM '$name' is running. Stop it first: $Me stop -Vm $name" }
    $d = Get-VmDir $name
    if (-not $Force) {
        Write-Host "This deletes VM '$name' and everything in $d (its macOS disk included)." -ForegroundColor Yellow
        $answer = Read-Host "Type the VM name to confirm"
        if ($answer -ne $name) { Fail "Not confirmed; nothing deleted." }
    }
    Invoke-Ctl delete $name --yes
    Remove-Launchers $name
    Write-Host "Deleted '$name'."
}

function Show-Help {
    Write-Host @"
macos-desktop: check, create, install and run reims-vgpu macOS VMs.

  check                 can this PC run a macOS VM? (nothing is downloaded)
  create [NAME]         download macOS from Apple, create the VM, boot the installer
  finish [NAME]         after macOS is installed: remove the installer, make the
                        desktop shortcut and the start-NAME command
  list                  list VMs
  delete NAME           delete a VM and its launchers (asks first)
  start | stop | status | cores
  engine list|install|use|remove   reims-vgpu builds (stable, nightly, TAG)
  clean [--dry-run]     download cache, old engines, logs, installers

Common options: -FullDesktop, -Vm NAME, -ReimsCtl PATH, -MacOS tahoe, -DiskSize 128G,
                -Offline, -NoPin, -NoPath, -NoShortcut. See README.md for the rest.

Run it again as: macos-desktop <command>
"@
}

switch ($Command) {
    'check'  { $f = Do-Check $(if ($VmDir) { $VmDir } elseif ($env:REIMS_CTL_DATA_DIR) { $env:REIMS_CTL_DATA_DIR } else { $env:LOCALAPPDATA }) (Get-DiskSizeGB $DiskSize) -OfflineInstaller:$Offline; if ($f) { exit 1 } }
    'create' { Do-Create }
    'finish' { Do-Finish }
    'list'   { Do-List }
    'delete' { Do-Delete }
    'engine' { Do-Engine }
    'clean'  { Do-Clean }
    'start'  { Do-Start }
    'stop'   { Do-Stop }
    'status' { Do-Status }
    'cores'  { Show-Cores }
    default  { if ($PSCommandPath -and (Test-Path -LiteralPath $PSCommandPath)) { Get-Help $PSCommandPath -Detailed } else { Show-Help } }
}
