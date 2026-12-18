<#
.SYNOPSIS
    Removes the RigWatch agent and tray: scheduled tasks, firewall rule and program files.
    Settings and the token in C:\ProgramData\RigWatch are kept unless -Purge is given.
    PawnIO is left installed (other hardware tools use it too); remove it from Apps & features if you want.
#>
param([switch]$Purge)
$ErrorActionPreference = "Stop"

$TaskName = "RigWatch Agent"
$InstallDir = Join-Path $env:ProgramFiles "RigWatch"
$DataDir = Join-Path $env:ProgramData "RigWatch"

if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
}
if (Get-ScheduledTask -TaskName "RigWatch Tray" -ErrorAction SilentlyContinue) {
    Stop-ScheduledTask -TaskName "RigWatch Tray" -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName "RigWatch Tray" -Confirm:$false
}
Get-Process rigwatch-tray -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -like "$InstallDir\*" } | Stop-Process -Force
Get-Process rigwatch-agent -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -like "$InstallDir\*" } | Stop-Process -Force
Get-NetFirewallRule -DisplayName $TaskName -ErrorAction SilentlyContinue | Remove-NetFirewallRule
Start-Sleep -Seconds 1
if (Test-Path $InstallDir) { Remove-Item -Recurse -Force $InstallDir }
if ($Purge -and (Test-Path $DataDir)) { Remove-Item -Recurse -Force $DataDir }
Write-Output "RigWatch agent removed$(if (-not $Purge) { " (settings kept in $DataDir)" })."
