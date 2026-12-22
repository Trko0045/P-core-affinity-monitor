# Self-tests with simulated CPUs. Changes no processes.
# Run: powershell -ExecutionPolicy Bypass -File .\tests\Test-Monitor.ps1
$root = Split-Path $PSScriptRoot -Parent
$temp = Join-Path ([IO.Path]::GetTempPath()) ("pcm-" + [guid]::NewGuid() + ".json")
. (Join-Path $root "PCoreMonitor.ps1") -ConfigPath $temp
Add-Type -LiteralPath (Join-Path $root "PcmTopology.cs")

$script:failures = 0
function Assert-Equal($Expected, $Actual, [string]$Name) {
    if ($Expected -eq $Actual) { Write-Host "PASS $Name" }
    else {
        Write-Host "FAIL $Name (expected '$Expected', got '$Actual')" -ForegroundColor Red
        $script:failures++
    }
}

function New-Record([int]$Relation, [int]$Size) {
    $b = New-Object byte[] $Size
    [BitConverter]::GetBytes($Relation).CopyTo($b, 0)
    [BitConverter]::GetBytes($Size).CopyTo($b, 4)
    return ,$b
}

# Each core: @(efficiencyClass, mask). L3Mask: processors that share the L3.
function New-Cpu($Cores, [uint64]$L3Mask) {
    $data = New-Object System.Collections.Generic.List[byte]
    foreach ($core in $Cores) {
        $r = New-Record 0 48
        $r[9] = [byte]$core[0]
        $r[30] = 1
        [BitConverter]::GetBytes([uint64]$core[1]).CopyTo($r, 32)
        $data.AddRange([byte[]]$r)
    }
    $r = New-Record 2 56
    $r[8] = 3
    $r[38] = 1
    [BitConverter]::GetBytes($L3Mask).CopyTo($r, 40)
    $data.AddRange([byte[]]$r)
    return [PcmTopology]::Parse($data.ToArray())
}

function New-Game([string]$Mode, [string]$Cores = "") {
    [pscustomobject]@{ Process = "test"; Mode = $Mode; Cores = $Cores }
}

# 8 P-cores with HT + 4 E-cores (i7-12700K layout)
$cores = @()
for ($i = 0; $i -lt 8; $i++) { $cores += ,@(1, (3 -shl (2 * $i))) }
for ($i = 16; $i -lt 20; $i++) { $cores += ,@(0, (1 -shl $i)) }
$cpu = New-Cpu $cores 0xFFFFF
Assert-Equal 8 $cpu.PCores "12700K P-cores"
Assert-Equal 4 $cpu.ECores "12700K E-cores"
Assert-Equal 0xFFFF (Get-GameMask (New-Game "Auto") $cpu) "12700K Auto is P only"
Assert-Equal 0x5555 (Get-GameMask (New-Game "PNoHT") $cpu) "12700K PNoHT"
Assert-Equal 0 (Get-GameMask (New-Game "NoLPE") $cpu) "12700K NoLPE changes nothing"

# 2 P (HT) + 8 E + 2 LP-E without L3 (Meteor Lake U layout)
$cores = @( @(1, 0x3), @(1, 0xC) )
for ($i = 4; $i -lt 14; $i++) { $cores += ,@(0, (1 -shl $i)) }
$cpu = New-Cpu $cores 0x0FFF
Assert-Equal 2 $cpu.LpeCores "MTL LP E-cores"
Assert-Equal 0x0FFF (Get-GameMask (New-Game "Auto") $cpu) "MTL Auto only skips LP-E"

# 6 cores, all the same class
$cores = @()
for ($i = 0; $i -lt 6; $i++) { $cores += ,@(0, (1 -shl $i)) }
$cpu = New-Cpu $cores 0x3F
Assert-Equal $false $cpu.Hybrid "Non-hybrid detected"
Assert-Equal 0 (Get-GameMask (New-Game "Auto") $cpu) "Non-hybrid Auto changes nothing"

Assert-Equal 0x0F (ConvertFrom-CoreList "0-3" $cpu.AllMask) "Core list range"
Assert-Equal 0x15 (ConvertFrom-CoreList "0, 2,4" $cpu.AllMask) "Core list commas"
foreach ($bad in @("", "3-1", "0-6", "99", "a", "1;calc")) {
    Assert-Equal 0 (ConvertFrom-CoreList $bad $cpu.AllMask) "Core list rejects '$bad'"
}

Assert-Equal "eldenring" (ConvertTo-GameName 'C:\Games\eldenring.exe') "Name from path"
Assert-Equal "FiveM*_GTAProcess" (ConvertTo-GameName "FiveM*_GTAProcess") "Wildcard kept"
foreach ($bad in @("*", "a*", "explorer", "svc*", 'x"; calc', "[abc]def", "")) {
    Assert-Equal $null (ConvertTo-GameName $bad) "Name rejects '$bad'"
}

try {
    Import-Config
    Assert-Equal "FiveM*_GTAProcess" @($script:Config.Games)[0].Process "Default config"
    Set-Content -LiteralPath $temp '{"Games":[{"Process":"*"},{"Process":"cs2","Mode":"bad"}]}'
    Import-Config
    Assert-Equal 1 @($script:Config.Games).Count "Unsafe entry dropped"
    Assert-Equal "Auto" @($script:Config.Games)[0].Mode "Bad mode becomes Auto"
    Assert-Equal 2 $script:Config.CheckIntervalSec "Missing setting uses default"
    Export-Config
    Import-Config
    Assert-Equal "cs2" @($script:Config.Games)[0].Process "Save and reload"
    Set-Content -LiteralPath $temp 'not json'
    Import-Config
    Assert-Equal 1 @($script:Config.Games).Count "Broken file recovers"
}
finally { Remove-Item -LiteralPath $temp, "$temp.bad" -ErrorAction SilentlyContinue }

Write-Host "$($script:failures) failure(s)"
exit $script:failures
