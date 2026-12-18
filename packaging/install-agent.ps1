<#
.SYNOPSIS
    Installs the RigWatch agent on Windows so it starts at boot with admin rights (needed for temperatures).

.DESCRIPTION
    - Copies the built agent (build\dist\rigwatch-agent) to "C:\Program Files\RigWatch".
    - Keeps its settings, token and log in "C:\ProgramData\RigWatch", readable only by SYSTEM and Administrators.
    - Registers the scheduled task "RigWatch Agent": runs as SYSTEM at startup, restarts if it stops.
    - Adds a firewall rule for the agent's port, limited to Tailscale addresses (100.64.0.0/10).
    - With -PawnIO, also installs the PawnIO driver that LibreHardwareMonitor needs for CPU sensors.
    Run it again to update: it stops the agent, replaces the files and starts it again. The token is kept.

.EXAMPLE
    .\install-agent.ps1 -Source .\rigwatch-agent -Name "Gaming PC" -PawnIO .\PawnIO_setup.exe
#>
param(
    [string]$Source = (Join-Path (Split-Path -Parent $PSScriptRoot) "build\dist\rigwatch-agent"),
    [string]$Name = "",
    [int]$Port = 8766,
    [string]$PawnIO = ""
)
$ErrorActionPreference = "Stop"

$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw "Run this from an administrator PowerShell."
}
if (-not (Test-Path (Join-Path $Source "rigwatch-agent.exe"))) { throw "No rigwatch-agent.exe in $Source" }

$TaskName = "RigWatch Agent"
$InstallDir = Join-Path $env:ProgramFiles "RigWatch"
$DataDir = Join-Path $env:ProgramData "RigWatch"
$Exe = Join-Path $InstallDir "rigwatch-agent.exe"

# 1. PawnIO driver (optional)
if ($PawnIO) {
    if (Get-Service -Name PawnIO -ErrorAction SilentlyContinue) {
        Write-Output "PawnIO is already installed"
    } else {
        $sig = Get-AuthenticodeSignature $PawnIO
        if ($sig.Status -ne "Valid" -or $sig.SignerCertificate.Subject -notmatch "CN=namazso\.eu") {
            throw "PawnIO installer signature is not valid ($($sig.Status), $($sig.SignerCertificate.Subject))"
        }
        Write-Output "Installing PawnIO..."
        $p = Start-Process -FilePath $PawnIO -ArgumentList "-install", "-silent" -Wait -PassThru
        if ($p.ExitCode -ne 0) { throw "PawnIO installer exited with $($p.ExitCode)" }
    }
}

# 2. Stop the running agent
if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
}
Get-Process rigwatch-agent -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $Exe } | Stop-Process -Force
Start-Sleep -Seconds 1

# 3. Program files
New-Item -ItemType Directory -Force $InstallDir | Out-Null
robocopy $Source $InstallDir /MIR /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw "Copying the agent failed (robocopy $LASTEXITCODE)" }

# 4. Data folder: SYSTEM and Administrators only (it holds the token)
New-Item -ItemType Directory -Force $DataDir | Out-Null
icacls $DataDir /inheritance:r /grant:r "*S-1-5-18:(OI)(CI)F" "*S-1-5-32-544:(OI)(CI)F" | Out-Null
$configPath = Join-Path $DataDir "config.json"
$config = @{}
if (Test-Path $configPath) {
    (Get-Content $configPath -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $config[$_.Name] = $_.Value }
}
if ($Name) { $config["name"] = $Name }
$config["port"] = $Port
$config | ConvertTo-Json | Set-Content -Encoding UTF8 $configPath

# 5. Firewall: the agent's port, from Tailscale addresses only
Get-NetFirewallRule -DisplayName $TaskName -ErrorAction SilentlyContinue | Remove-NetFirewallRule
New-NetFirewallRule -DisplayName $TaskName -Direction Inbound -Action Allow -Protocol TCP -LocalPort $Port `
    -RemoteAddress "100.64.0.0/10" -Program $Exe -Profile Any | Out-Null

# 6. Scheduled task: SYSTEM, at startup, restart on failure, no time limit
$action = New-ScheduledTaskAction -Execute $Exe -WorkingDirectory $InstallDir `
    -Argument "--data-dir `"$DataDir`" --log-file `"$DataDir\agent.log`" --wait-tailscale 300"
$trigger = New-ScheduledTaskTrigger -AtStartup
$taskPrincipal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) `
    -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $taskPrincipal `
    -Settings $settings -Description "Streams live PC metrics to the RigWatch app" -Force | Out-Null
Start-ScheduledTask -TaskName $TaskName

# 7. Wait until it answers
$ok = $false
for ($i = 0; $i -lt 30 -and -not $ok; $i++) {
    Start-Sleep -Seconds 1
    try { $h = Invoke-RestMethod "http://127.0.0.1:$Port/v1/health" -TimeoutSec 2; $ok = $h.ok } catch { }
}
if (-not $ok) { throw "The agent did not answer on port $Port. See $DataDir\agent.log" }
Write-Output "RigWatch agent $($h.agent_version) is running as '$($h.name)' on port $Port."
Write-Output "Token: $DataDir\token (readable by administrators)."
