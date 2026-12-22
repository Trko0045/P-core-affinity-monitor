<#
.SYNOPSIS
    Keeps selected games on the performance cores of a hybrid CPU.
.DESCRIPTION
    Detects the CPU topology, then applies a processor affinity to the games
    listed in games.json. See README.md for modes and settings.
.PARAMETER Menu
    Open the games menu immediately.
.PARAMETER ConfigPath
    Alternative location of games.json.
.EXAMPLE
    .\PCoreMonitor.ps1 -Menu
.NOTES
    Version 2.1.0. Requires 64-bit Windows PowerShell 5.1.
#>
[CmdletBinding()]
param(
    [switch]$Menu,
    [string]$ConfigPath
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = "Stop"

$Version    = "2.1.0"
$ValidModes = @("Auto", "P", "PNoHT", "NoLPE", "All", "Custom")
$Config     = $null
$Cpu        = $null
if (-not $ConfigPath) { $ConfigPath = Join-Path $PSScriptRoot "games.json" }

# Processes that must never be matched by a game entry.
$Protected = @(
    "system", "idle", "registry", "smss", "csrss", "wininit", "winlogon",
    "services", "lsass", "svchost", "dwm", "explorer", "audiodg",
    "fontdrvhost", "powershell", "conhost"
)

# ==========================================================
# CONFIG (games.json)
# ==========================================================

function ConvertTo-GameName([string]$Text) {
    # Returns a safe process pattern, or $null if the input is rejected.
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $name = $Text.Trim().Trim('"')
    $name = $name -replace '^.*[\\/]', ''
    $name = $name -replace '\.exe$', ''

    if ($name.Length -gt 100) { return $null }
    if ($name -notmatch '^[\w .+\-()&''!*]+$') { return $null }
    # At least 3 real characters, so "*" or "a*" cannot match everything.
    if (($name -replace '[*\s]', '').Length -lt 3) { return $null }
    foreach ($p in $script:Protected) {
        if ($p -like $name) { return $null }
    }
    return $name
}

function Export-Config {
    $script:Config | ConvertTo-Json -Depth 4 |
        Set-Content -LiteralPath $script:ConfigPath -Encoding UTF8
}

function Get-DefaultConfig {
    [pscustomobject]@{
        HideConsole         = $false
        CheckIntervalSec    = 2
        ExitDelaySec        = 5
        ExitWhenGamesClose  = $true
        AutoStartSec        = 5
        Games               = @(
            [pscustomobject]@{ Process = "FiveM*_GTAProcess"; Mode = "Auto"; Cores = "" }
        )
    }
}

function Get-ClampedInt($Value, [int]$Default, [int]$Min, [int]$Max) {
    $n = 0
    if (-not [int]::TryParse([string]$Value, [ref]$n)) { return $Default }
    return [Math]::Min($Max, [Math]::Max($Min, $n))
}

function Get-JsonValue($Object, [string]$Name) {
    # Strict mode throws on missing properties, so look them up safely.
    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

function Import-Config {
    $default = Get-DefaultConfig
    if (-not (Test-Path -LiteralPath $script:ConfigPath)) {
        $script:Config = $default
        Export-Config
        return
    }
    try {
        $raw = Get-Content -LiteralPath $script:ConfigPath -Raw | ConvertFrom-Json
    }
    catch {
        Write-Host "[WARNING] games.json is invalid, using defaults." -ForegroundColor Yellow
        Copy-Item -LiteralPath $script:ConfigPath "$($script:ConfigPath).bad" -Force
        $script:Config = $default
        Export-Config
        return
    }

    $games = @(
        foreach ($g in @(Get-JsonValue $raw "Games")) {
            if ($null -eq $g) { continue }
            $process = [string](Get-JsonValue $g "Process")
            $name = ConvertTo-GameName $process
            if (-not $name) {
                Write-Host "[WARNING] Ignored unsafe game entry: $process" -ForegroundColor Yellow
                continue
            }
            $mode = @($script:ValidModes | Where-Object { $_ -eq (Get-JsonValue $g "Mode") })
            if ($mode.Count -eq 0) { $mode = @("Auto") }
            [pscustomobject]@{ Process = $name; Mode = $mode[0]; Cores = [string](Get-JsonValue $g "Cores") }
        }
    )

    $script:Config = [pscustomobject]@{
        HideConsole        = ((Get-JsonValue $raw "HideConsole") -eq $true)
        CheckIntervalSec   = Get-ClampedInt (Get-JsonValue $raw "CheckIntervalSec") 2 1 60
        ExitDelaySec       = Get-ClampedInt (Get-JsonValue $raw "ExitDelaySec") 5 0 600
        ExitWhenGamesClose = ((Get-JsonValue $raw "ExitWhenGamesClose") -ne $false)
        AutoStartSec       = Get-ClampedInt (Get-JsonValue $raw "AutoStartSec") 5 0 60
        Games              = $games
    }
}

# ==========================================================
# MASKS
# ==========================================================

function ConvertFrom-CoreList([string]$Text, [uint64]$AllMask) {
    # "0-7,16,18" -> bit mask. Returns 0 if invalid.
    [uint64]$mask = 0
    if ($Text -notmatch '^\s*\d{1,2}(\s*-\s*\d{1,2})?(\s*,\s*\d{1,2}(\s*-\s*\d{1,2})?)*\s*$') {
        return [uint64]0
    }
    foreach ($part in $Text.Split(",")) {
        $ends = $part.Split("-")
        $from = [int]$ends[0]
        $to   = [int]$ends[$ends.Count - 1]
        if ($from -gt $to -or $to -gt 63) { return [uint64]0 }
        for ($i = $from; $i -le $to; $i++) {
            $bit = [BitConverter]::ToUInt64([BitConverter]::GetBytes(([int64]1) -shl $i), 0)
            if (($AllMask -band $bit) -eq 0) { return [uint64]0 }
            $mask = $mask -bor $bit
        }
    }
    return $mask
}

function Get-GameMask($Game, $Cpu) {
    # Returns a mask, or 0 meaning "leave this game alone".
    $noLpe = [uint64]0
    if ($Cpu.LpeCores -gt 0) { $noLpe = $Cpu.AllMask -bxor $Cpu.LpeMask }

    switch ($Game.Mode) {
        "P"      { if ($Cpu.Hybrid) { return $Cpu.PMask } }
        "PNoHT"  { if ($Cpu.Hybrid) { return $Cpu.PNoHtMask } }
        "NoLPE"  { return $noLpe }
        "All"    { return $Cpu.AllMask }
        "Custom" { return (ConvertFrom-CoreList $Game.Cores $Cpu.AllMask) }
        default  {
            # Auto: P-only needs enough P-cores, otherwise it costs performance.
            if ($Cpu.Hybrid -and $Cpu.PCores -ge 6) { return $Cpu.PMask }
            return $noLpe
        }
    }
    return [uint64]0
}

function ConvertTo-IntPtr([uint64]$Mask) {
    return [IntPtr][BitConverter]::ToInt64([BitConverter]::GetBytes($Mask), 0)
}

# ==========================================================
# MENU
# ==========================================================

function Read-Mode {
    Write-Host ""
    Write-Host "  1) Auto   - P-cores if 6 or more, else only skip LP-E cores (recommended)"
    Write-Host "  2) P      - all P-core threads"
    Write-Host "  3) PNoHT  - one thread per P-core"
    Write-Host "  4) NoLPE  - P + E cores, skip low-power E-cores"
    Write-Host "  5) All    - every core"
    Write-Host "  6) Custom - choose logical processors"
    $choice = Read-Host "Mode [1]"
    if ([string]::IsNullOrWhiteSpace($choice)) { return @{ Mode = "Auto"; Cores = "" } }
    $n = Get-ClampedInt $choice 1 1 6
    $result = @{ Mode = $script:ValidModes[$n - 1]; Cores = "" }
    if ($result.Mode -eq "Custom") {
        $cores = Read-Host "Logical processors, e.g. 0-11 or 0,2,4,6"
        if ((ConvertFrom-CoreList $cores $script:Cpu.AllMask) -eq 0) {
            Write-Host "[WARNING] Invalid core list, using Auto." -ForegroundColor Yellow
            return @{ Mode = "Auto"; Cores = "" }
        }
        $result.Cores = $cores.Trim()
    }
    return $result
}

function Add-Game {
    $running = @(
        Get-Process |
            Where-Object { $_.MainWindowTitle -and (ConvertTo-GameName $_.ProcessName) } |
            Sort-Object ProcessName -Unique
    )
    Write-Host ""
    Write-Host "Running programs with a window:" -ForegroundColor Cyan
    for ($i = 0; $i -lt $running.Count; $i++) {
        Write-Host ("  {0,2}) {1}  -  {2}" -f ($i + 1), $running[$i].ProcessName, $running[$i].MainWindowTitle)
    }
    $answer = Read-Host "Number from the list, or type a process name (* allowed, empty = cancel)"
    if ([string]::IsNullOrWhiteSpace($answer)) { return }

    $n = 0
    if ([int]::TryParse($answer, [ref]$n)) {
        if ($n -lt 1 -or $n -gt $running.Count) {
            Write-Host "[WARNING] No such number." -ForegroundColor Yellow
            return
        }
        $answer = $running[$n - 1].ProcessName
    }

    $name = ConvertTo-GameName $answer
    if (-not $name) {
        Write-Host "[WARNING] Name rejected (too short, invalid characters or a system process)." -ForegroundColor Yellow
        return
    }
    if (@($script:Config.Games | Where-Object { $_.Process -eq $name }).Count -gt 0) {
        Write-Host "[INFO] $name is already in the list." -ForegroundColor Yellow
        return
    }

    $mode = Read-Mode
    $script:Config.Games = @($script:Config.Games) +
        [pscustomobject]@{ Process = $name; Mode = $mode.Mode; Cores = $mode.Cores }
    Export-Config
    Write-Host "[SUCCESS] Added $name" -ForegroundColor Green
}

function Select-GameIndex {
    $n = 0
    $answer = Read-Host "Game number"
    if ([int]::TryParse($answer, [ref]$n) -and $n -ge 1 -and $n -le @($script:Config.Games).Count) {
        return $n - 1
    }
    return -1
}

function Show-Menu {
    while ($true) {
        Write-Host ""
        Write-Host "---------------- GAMES ----------------" -ForegroundColor Cyan
        $games = @($script:Config.Games)
        if ($games.Count -eq 0) { Write-Host "  (none)" }
        for ($i = 0; $i -lt $games.Count; $i++) {
            $extra = ""
            if ($games[$i].Mode -eq "Custom") { $extra = " [$($games[$i].Cores)]" }
            Write-Host ("  {0,2}) {1,-32} {2}{3}" -f ($i + 1), $games[$i].Process, $games[$i].Mode, $extra)
        }
        Write-Host ""
        $key = Read-Host "[A]dd  [R]emove  [M]ode  [S]tart monitoring  [Q]uit"
        switch ($key.Trim().ToUpper()) {
            "A" { Add-Game }
            "R" {
                $i = Select-GameIndex
                if ($i -ge 0) {
                    $remove = $games[$i].Process
                    $script:Config.Games = @($games | Where-Object { $_.Process -ne $remove })
                    Export-Config
                }
            }
            "M" {
                $i = Select-GameIndex
                if ($i -ge 0) {
                    $mode = Read-Mode
                    $games[$i].Mode  = $mode.Mode
                    $games[$i].Cores = $mode.Cores
                    Export-Config
                }
            }
            "S" { return $true }
            "Q" { return $false }
        }
    }
}

function Read-KeyIfAny {
    try {
        if ([Console]::KeyAvailable) { return [Console]::ReadKey($true).Key.ToString() }
    }
    catch { }
    return $null
}

# ==========================================================
# AFFINITY
# ==========================================================

$Tracked = @{}   # PID -> state

function Restore-Affinity {
    foreach ($id in @($script:Tracked.Keys)) {
        $state = $script:Tracked[$id]
        if ($null -eq $state.Original) { continue }
        try {
            $p = Get-Process -Id $id -ErrorAction Stop
            if ($p.ProcessName -eq $state.Name) { $p.ProcessorAffinity = $state.Original }
        }
        catch { }
    }
    $script:Tracked.Clear()
}

function Set-GameAffinity($Process, $Game) {
    $id = $Process.Id
    $state = $script:Tracked[$id]
    if ($null -eq $state -or $state.Name -ne $Process.ProcessName) {
        $state = @{ Name = $Process.ProcessName; Original = $null; Failed = $false; Skipped = $false }
        $script:Tracked[$id] = $state
    }
    if ($state.Failed -or $state.Skipped) { return }

    $mask = Get-GameMask $Game $script:Cpu
    if ($mask -eq 0) {
        Write-Host "[INFO] $($Process.ProcessName): mode $($Game.Mode) gives no change on this CPU." -ForegroundColor Yellow
        $state.Skipped = $true
        return
    }

    try {
        $target  = ConvertTo-IntPtr $mask
        $current = $Process.ProcessorAffinity
        if ($current -eq $target) { return }

        $Process.ProcessorAffinity = $target
        if ($null -eq $state.Original) { $state.Original = $current }

        $Process.Refresh()
        if ($Process.ProcessorAffinity -eq $target) {
            Write-Host ("[APPLY] {0} (PID {1}) -> {2}, mask 0x{3:X}" -f $Process.ProcessName, $id, $Game.Mode, $mask) -ForegroundColor Green
        }
        else {
            Write-Host "[WARNING] $($Process.ProcessName): affinity verification failed." -ForegroundColor Yellow
        }
    }
    catch {
        # Reported once per process, not every check.
        $state.Failed = $true
        Write-Host "[PROCESS ERROR] $($Process.ProcessName) (PID $id): $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "[INFO] If access was denied, try running as administrator. Some anti-cheats block this." -ForegroundColor Yellow
    }
}

# ==========================================================
# MONITOR
# ==========================================================

function Start-Monitor {
    Write-Host ""
    Write-Host "[WAIT] Waiting for games...  (G = games menu, Q = quit)" -ForegroundColor Yellow

    $wasRunning = $false
    $missingSince = $null

    while ($true) {
        $found = 0
        foreach ($p in @(Get-Process -ErrorAction SilentlyContinue)) {
            foreach ($game in @($script:Config.Games)) {
                if ($p.ProcessName -like $game.Process) {
                    $found++
                    Set-GameAffinity $p $game
                    break
                }
            }
        }

        if ($found -gt 0) {
            $wasRunning = $true
            $missingSince = $null
        }
        elseif ($wasRunning -and $script:Config.ExitWhenGamesClose) {
            if ($null -eq $missingSince) {
                $missingSince = Get-Date
                Write-Host "[INFO] Game closed. Waiting..." -ForegroundColor Yellow
            }
            if (((Get-Date) - $missingSince).TotalSeconds -ge $script:Config.ExitDelaySec) {
                Write-Host "[EXIT] All games closed." -ForegroundColor Red
                return
            }
        }

        # Sleep in small steps so key presses are picked up.
        for ($i = 0; $i -lt ($script:Config.CheckIntervalSec * 10); $i++) {
            $key = Read-KeyIfAny
            if ($key -eq "Q") { return }
            if ($key -eq "G") {
                Restore-Affinity
                if (-not (Show-Menu)) { return }
                $wasRunning = $false
                Write-Host "[WAIT] Monitoring...  (G = games menu, Q = quit)" -ForegroundColor Yellow
                break
            }
            Start-Sleep -Milliseconds 100
        }
    }
}

# ==========================================================
# MAIN
# ==========================================================

function Invoke-Main {
    if ([IntPtr]::Size -ne 8) { throw "Please run this script using 64-bit PowerShell." }

    if (-not ("PcmTopology" -as [type])) {
        Add-Type -LiteralPath (Join-Path $PSScriptRoot "PcmTopology.cs")
    }
    $script:Cpu = [PcmTopology]::Detect()
    Import-Config

    Clear-Host
    Write-Host "==========================================" -ForegroundColor Cyan
    Write-Host "     P-CORE AFFINITY MONITOR v$($script:Version)" -ForegroundColor Cyan
    Write-Host "==========================================" -ForegroundColor Cyan

    try {
        $cpuName = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name
        Write-Host "[CPU] $($cpuName.Trim())"
    }
    catch { }

    $c = $script:Cpu
    if ($c.Hybrid) {
        Write-Host "[CPU] Hybrid: $($c.PCores) P-cores, $($c.ECores) E-cores, $($c.LpeCores) LP E-cores" -ForegroundColor Green
        Write-Host ("[INFO] P-core mask: 0x{0:X}" -f $c.PMask)
        if ($c.PCores -lt 6) {
            Write-Host "[INFO] Fewer than 6 P-cores: Auto mode keeps the E-cores." -ForegroundColor Yellow
        }
    }
    else {
        Write-Host "[CPU] No hybrid CPU detected. Only All/Custom modes change anything." -ForegroundColor Yellow
    }
    if ($c.Groups -gt 1) {
        Write-Host "[WARNING] Multiple processor groups: only group 0 is handled." -ForegroundColor Yellow
    }

    Write-Host ""
    $openMenu = [bool]$script:Menu
    if (-not $openMenu -and $script:Config.AutoStartSec -gt 0) {
        Write-Host "Press G for the games menu (starting in $($script:Config.AutoStartSec)s)..."
        for ($i = 0; $i -lt ($script:Config.AutoStartSec * 10); $i++) {
            if ((Read-KeyIfAny) -eq "G") { $openMenu = $true; break }
            Start-Sleep -Milliseconds 100
        }
    }
    if ($openMenu -and -not (Show-Menu)) { return }

    if ($script:Config.HideConsole) {
        Add-Type -Namespace Pcm -Name Win -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hwnd, int command);
'@
        [void][Pcm.Win]::ShowWindow([Pcm.Win]::GetConsoleWindow(), 0)
    }

    try { Start-Monitor }
    finally {
        Restore-Affinity
        Write-Host "[DONE] Monitor stopped." -ForegroundColor Green
    }
}

# Dot-sourcing (". .\PCoreMonitor.ps1") loads the functions without running.
if ($MyInvocation.InvocationName -ne ".") {
    try { Invoke-Main }
    catch {
        Write-Host ""
        Write-Host "================ SCRIPT ERROR ================" -ForegroundColor Red
        Write-Host ($_ | Out-String) -ForegroundColor Red
        # A hidden window cannot be closed by the user, so do not wait there.
        if (-not ($script:Config -and $script:Config.HideConsole)) {
            Read-Host "Press ENTER to close"
        }
    }
}
