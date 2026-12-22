<#
.SYNOPSIS
    Creates or removes the logon task for P-Core Affinity Monitor.
.PARAMETER Uninstall
    Remove the task and restore the interactive settings.
.PARAMETER Highest
    Run the monitor as administrator. Only allowed from Program Files.
.PARAMETER UserId
    Account the task runs for. Filled in automatically.
.EXAMPLE
    .\Install-Task.ps1
.EXAMPLE
    .\Install-Task.ps1 -Uninstall
#>
[CmdletBinding()]
param(
    [switch]$Uninstall,
    [switch]$Highest,
    [string]$UserId = "$env:USERDOMAIN\$env:USERNAME"
)

# Loads Import-Config and Export-Config without starting the monitor.
. (Join-Path $PSScriptRoot "PCoreMonitor.ps1")

$TaskName = "P-Core Monitor"

function Test-Administrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Set-MonitorMode([bool]$Background) {
    Import-Config
    $script:Config.HideConsole        = $Background
    $script:Config.ExitWhenGamesClose = -not $Background
    if ($Background) { $script:Config.AutoStartSec = 0 }
    else             { $script:Config.AutoStartSec = 5 }
    Export-Config
}

function Install-MonitorTask([string]$User, [bool]$AsAdmin) {
    $monitor = Join-Path $PSScriptRoot "PCoreMonitor.ps1"

    if ($AsAdmin) {
        $protected = @($env:ProgramFiles, ${env:ProgramFiles(x86)}) | Where-Object { $_ }
        $inside = @($protected | Where-Object {
            $monitor.StartsWith("$_\", [StringComparison]::OrdinalIgnoreCase) })
        if ($inside.Count -eq 0) {
            throw "-Highest needs the folder to be inside Program Files, so other programs cannot edit a script that runs as administrator."
        }
    }

    Set-MonitorMode $true

    $runLevel = "Limited"
    if ($AsAdmin) { $runLevel = "Highest" }

    $powershell = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\conhost.exe" `
        -Argument "`"$powershell`" -NoProfile -ExecutionPolicy Bypass -File `"$monitor`""
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $User
    $principal = New-ScheduledTaskPrincipal -UserId $User -LogonType Interactive -RunLevel $runLevel
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew

    [void](Register-ScheduledTask -TaskName $script:TaskName -Action $action -Trigger $trigger `
        -Principal $principal -Settings $settings -Force)
    Start-ScheduledTask -TaskName $script:TaskName
}

function Uninstall-MonitorTask {
    if (Get-ScheduledTask -TaskName $script:TaskName -ErrorAction SilentlyContinue) {
        Stop-ScheduledTask -TaskName $script:TaskName
        Unregister-ScheduledTask -TaskName $script:TaskName -Confirm:$false
    }
    Set-MonitorMode $false
}

if ($MyInvocation.InvocationName -ne ".") {
    try {
        if (-not (Test-Administrator)) {
            # Relaunch elevated, keeping the original user for the task.
            $arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -UserId `"$UserId`""
            if ($Uninstall) { $arguments += " -Uninstall" }
            if ($Highest)   { $arguments += " -Highest" }
            Start-Process powershell.exe -Verb RunAs -ArgumentList $arguments
            return
        }
        if ($Uninstall) {
            Uninstall-MonitorTask
            Write-Host "[SUCCESS] Task removed. If a monitor is still running, end it in Task Manager." -ForegroundColor Green
        }
        else {
            Install-MonitorTask $UserId ([bool]$Highest)
            Write-Host "[SUCCESS] Task '$TaskName' created and started for $UserId." -ForegroundColor Green
        }
    }
    catch {
        Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red
    }
    Read-Host "Press ENTER to close"
}
