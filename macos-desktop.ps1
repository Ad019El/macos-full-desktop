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
    [ValidateSet('start', 'stop', 'status', 'cores', 'engine', 'clean', 'help')]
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
    [switch]$KeepZip,
    [switch]$DryRun,                # clean: only show what would be removed               # engine install: keep the downloaded archive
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
        '--engine-dir'   { $EngineDir = $Rest[++$i] }
        '--old-engines'  { $OldEngines = $true }
        '--logs'         { $Logs = $true }
        '--installers'   { $Installers = @($Rest[++$i] -split ',') }
        '--keep-zip'     { $KeepZip = $true }
        '--dry-run'      { $DryRun = $true }
        { $_ -notlike '-*' } { $Pos += $Rest[$i] }
        default          { Fail "Unknown option '$($Rest[$i])'. Run '.\macos-desktop.ps1 help'." }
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

$Exe = if ($Command -in 'cores', 'help', 'engine', 'clean') { Resolve-ReimsCtl -Optional } else { Resolve-ReimsCtl }
$cfg  = Resolve-Dir $ConfigDir $env:REIMS_CTL_CONFIG_DIR (Join-Path $WsmRuntime 'config\reims-ctl') '-ConfigDir'
$data = Resolve-Dir $DataDir   $env:REIMS_CTL_DATA_DIR   (Join-Path $WsmRuntime 'reims-ctl')        '-DataDir'
if ($cfg)  { $env:REIMS_CTL_CONFIG_DIR = $cfg }
if ($data) { $env:REIMS_CTL_DATA_DIR = $data }

function Get-VmToml {
    if (-not $Exe) { return $null }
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
    if (-not $r) { Fail "No release '$which' found. See: .\macos-desktop.ps1 engine list" }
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
    if (-not (Test-Path -LiteralPath (Join-Path $EngineDir "$tag\bin\reims-ctl.exe"))) { Fail "Engine '$tag' is not installed. Run: .\macos-desktop.ps1 engine install $tag" }
    $script:Exe = Join-Path $EngineDir "$tag\bin\reims-ctl.exe"
    if (Test-Running) { Fail "Stop the VM before switching engines: .\macos-desktop.ps1 stop" }
    Backup-OpenCore
    Set-Content -LiteralPath $CurrentFile -Value $tag
    Write-Host "Now using engine $tag."
    Write-Host "Updating the VM's OpenCore image to this engine's drivers (same Mac identity)..."
    & $Exe update-opencore $Vm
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
    if (-not $Installers -and $Exe) { Write-Host "macOS installer downloads (delete with -Installers NAME):"; & $Exe downloads }
}

switch ($Command) {
    'engine' { Do-Engine }
    'clean'  { Do-Clean }
    'start'  { Do-Start }
    'stop'   { Do-Stop }
    'status' { Do-Status }
    'cores'  { Show-Cores }
    default  { Get-Help $PSCommandPath -Detailed }
}
