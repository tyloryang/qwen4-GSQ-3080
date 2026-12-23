# Restore RTX 3080 MSI Afterburner settings:
#   - Language=EN (avoids garbled text on en-US/UTF-8 Windows)
#   - 5-point custom fan curve (40C->45%, 50C->55%, 58C->70%, 64C->85%, 70C->100%)
#   - StartWithWindows=1, StartMinimized=1
#   - PowerLimit & smooth 15 MHz-aligned flat V/F undervolt curve
#   - Immediate nvidia-smi -pl <watts>
#
# Presets:
#   sweet  (default): 250W (78%) + 900mV @ 1800MHz
#   quiet           : 230W (72%) + 850mV @ 1680MHz
#   stock           : 320W (100%) + stock V/F curve & default auto fan

param(
    [ValidateSet('sweet', 'quiet', 'stock')]
    [string]$Preset = 'sweet',
    [switch]$PauseAtEnd
)

$ErrorActionPreference = 'Stop'

# Self-elevate if not running as Administrator
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator
)
if (-not $isAdmin) {
    $argList = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Preset $Preset"
    if ($PauseAtEnd) { $argList += " -PauseAtEnd" }
    Start-Process -FilePath "powershell.exe" -ArgumentList $argList -Verb RunAs
    exit 0
}

$scriptDir = Split-Path -Parent $PSCommandPath
$abExe     = "C:\Program Files (x86)\MSI Afterburner\MSIAfterburner.exe"
$profDir   = "C:\Program Files (x86)\MSI Afterburner\Profiles"
$abCfg     = Join-Path $profDir "MSIAfterburner.cfg"
$gpuCfg    = Join-Path $profDir "VEN_10DE&DEV_2206&SUBSYS_146D10DE&REV_A1&BUS_2&DEV_0&FN_0.cfg"
$localBak  = Join-Path $scriptDir "rtx3080-stock-profile.cfg.bak"
$origBak   = "$gpuCfg.bak-20261223"

if (-not (Test-Path $abExe)) {
    Write-Error "MSI Afterburner not found at $abExe"
    if ($PauseAtEnd) { Read-Host "Press Enter to exit" }
    exit 1
}

# Stop Afterburner before modifying cfg
$proc = Get-Process MSIAfterburner -ErrorAction SilentlyContinue
if ($proc) {
    Write-Host "Stopping MSIAfterburner..."
    $proc | Stop-Process -Force
    Start-Sleep -Seconds 2
}

# Choose stock source backup
$srcPath = if (Test-Path $localBak) { $localBak } elseif (Test-Path $origBak) { $origBak } else { $gpuCfg }
$srcText = [IO.File]::ReadAllText($srcPath, [Text.Encoding]::ASCII)

# Build 256-byte fan curve helper
function Build-FanCurveHex($pts) {
    $buf = New-Object byte[] 256
    [BitConverter]::GetBytes([uint32]0x00010000).CopyTo($buf, 0)
    [BitConverter]::GetBytes([uint32]$pts.Count).CopyTo($buf, 4)
    [BitConverter]::GetBytes([uint32]0).CopyTo($buf, 8)
    for ($i = 0; $i -lt $pts.Count; $i++) {
        [BitConverter]::GetBytes([float]$pts[$i][0]).CopyTo($buf, 12 + $i * 8)
        [BitConverter]::GetBytes([float]$pts[$i][1]).CopyTo($buf, 16 + $i * 8)
    }
    return ([BitConverter]::ToString($buf) -replace '-', '').ToUpper()
}

# Update MSIAfterburner.cfg
$abText = [IO.File]::ReadAllText($abCfg, [Text.Encoding]::ASCII)
if ($Preset -eq 'stock') {
    $abUpdates = [ordered]@{
        Language         = 'EN'
        SwAutoFanControl = '0'
    }
} else {
    $fanHex = Build-FanCurveHex @(
        @(40.0, 45.0),
        @(50.0, 55.0),
        @(58.0, 70.0),
        @(64.0, 85.0),
        @(70.0, 100.0)
    )
    $abUpdates = [ordered]@{
        Language               = 'EN'
        SwAutoFanControl       = '1'
        SwAutoFanControlPeriod = '2000'
        SwAutoFanControlCurve  = $fanHex
        SwAutoFanControlCurve2 = $fanHex
        StartWithWindows       = '1'
        StartMinimized         = '1'
    }
}
foreach ($k in $abUpdates.Keys) {
    $v = $abUpdates[$k]
    if ($abText -match "(?m)^$k=") {
        $abText = [regex]::Replace($abText, "(?m)^$k=[^\r\n]*", "$k=$v")
    } else {
        $abText = $abText.TrimEnd() + "`r`n$k=$v`r`n"
    }
}
[IO.File]::WriteAllText($abCfg, $abText, [Text.Encoding]::ASCII)

# Build GPU profile according to preset
if ($Preset -eq 'stock') {
    Copy-Item $srcPath $gpuCfg -Force
    $plWatts = 320
    Write-Host "Preset [stock]: restored stock 320W + original V/F curve + default fan"
} else {
    if ($Preset -eq 'sweet') {
        [double]$TargetMV  = 900.0
        [double]$TargetMHz = 1800.0
        [int]$PowerLimit   = 78
        $plWatts           = 250
    } else {
        [double]$TargetMV  = 850.0
        [double]$TargetMHz = 1680.0
        [int]$PowerLimit   = 72
        $plWatts           = 230
    }
    [double]$RampStart = 725.0

    $m = [regex]::Match($srcText, "(?m)^VFCurve=([0-9A-Fa-f]+)\r?$")
    if (-not $m.Success) {
        Write-Error "Could not locate VFCurve in $srcPath"
        if ($PauseAtEnd) { Read-Host "Press Enter to exit" }
        exit 1
    }
    $hex = $m.Groups[1].Value
    $raw = New-Object byte[] ($hex.Length / 2)
    for ($i = 0; $i -lt $raw.Length; $i++) {
        $raw[$i] = [Convert]::ToByte($hex.Substring($i * 2, 2), 16)
    }
    $count = [BitConverter]::ToUInt32($raw, 4)

    $baseAtTarget = $null
    for ($i = 0; $i -lt $count; $i++) {
        $mv = [BitConverter]::ToSingle($raw, 12 + $i * 12)
        if ([Math]::Abs($mv - $TargetMV) -lt 3.2) {
            $baseAtTarget = [BitConverter]::ToSingle($raw, 12 + $i * 12 + 4)
            $TargetMV = $mv
            break
        }
    }
    $peakDelta = $TargetMHz - $baseAtTarget
    [double]$prevEff = 0.0
    for ($i = 0; $i -lt $count; $i++) {
        $off  = 12 + $i * 12
        $mv   = [BitConverter]::ToSingle($raw, $off)
        $base = [BitConverter]::ToSingle($raw, $off + 4)
        if ($mv -le $RampStart) {
            [double]$delta = 0.0
        } elseif ($mv -lt $TargetMV) {
            $t = ($mv - $RampStart) / ($TargetMV - $RampStart)
            $delta = [Math]::Round(($t * $peakDelta) / 15.0) * 15.0
        } else {
            $delta = $TargetMHz - $base
        }
        $eff = $base + $delta
        if ($mv -le $TargetMV -and $eff -lt $prevEff) {
            $delta += ($prevEff - $eff)
            $eff = $prevEff
        }
        $prevEff = $eff
        [BitConverter]::GetBytes([float]$delta).CopyTo($raw, $off + 8)
    }
    $newHex = ([BitConverter]::ToString($raw) -replace '-', '').ToUpper()

    $gpuText = $srcText
    $gpuText = [regex]::Replace($gpuText, "(?m)^VFCurve=[0-9A-Fa-f]+(?=\r?$)", "VFCurve=$newHex")
    $gpuText = [regex]::Replace($gpuText, "(?m)^PowerLimit=[^\r\n]*", "PowerLimit=$PowerLimit")
    $gpuText = [regex]::Replace($gpuText, "(?m)^CoreClkBoost=[^\r\n]*", "CoreClkBoost=0")
    $p1 = $gpuText.Replace("[Startup]", "[Profile1]")
    $gpuText = $gpuText.TrimEnd() + "`r`n`r`n" + $p1.TrimStart()
    [IO.File]::WriteAllText($gpuCfg, $gpuText, [Text.Encoding]::ASCII)
    Write-Host ("Preset [{0}]: {1}W ({2}%) + {3:F0}mV @ {4:F0}MHz flat + 5-point fan curve" -f $Preset, $plWatts, $PowerLimit, $TargetMV, $TargetMHz)
}

# Apply power limit immediately via nvidia-smi
nvidia-smi -pl $plWatts
nvidia-smi --query-gpu=name,power.limit,temperature.gpu,fan.speed,clocks.current.sm --format=csv

# Relaunch MSI Afterburner
Start-Process $abExe
Write-Host "MSI Afterburner relaunched."

if ($PauseAtEnd) {
    Write-Host ""
    Read-Host "Done! Press Enter to close"
}
