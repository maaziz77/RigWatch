# Builds build\dist\rigwatch-agent\rigwatch-agent.exe with PyInstaller.
# Run from the repository root, with a venv in .venv that has the agent's dependencies and pyinstaller.
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

& .venv\Scripts\pyinstaller.exe --noconfirm --clean --log-level WARN --name rigwatch-agent `
    --paths agent --collect-submodules rigwatch_agent --hidden-import clr --hidden-import pynvml `
    --distpath build\dist --workpath build\work --specpath build packaging\rigwatch_agent_entry.py
if ($LASTEXITCODE -ne 0) { throw "PyInstaller failed" }

# The tray app: no console window.
& .venv\Scripts\pyinstaller.exe --noconfirm --clean --log-level WARN --name rigwatch-tray --windowed `
    --paths agent --collect-submodules rigwatch_agent --hidden-import pystray._win32 `
    --distpath build\dist --workpath build\work --specpath build packaging\rigwatch_tray_entry.py
if ($LASTEXITCODE -ne 0) { throw "PyInstaller failed (tray)" }

$lhm = Join-Path $root "agent\vendor\LibreHardwareMonitor"
if (Test-Path (Join-Path $lhm "LibreHardwareMonitorLib.dll")) {
    $dest = "build\dist\rigwatch-agent\vendor"
    New-Item -ItemType Directory -Force $dest | Out-Null
    Copy-Item -Recurse -Force $lhm $dest
    Write-Output "Included LibreHardwareMonitor from $lhm"
} else {
    Write-Output "No LibreHardwareMonitor in agent\vendor: temperatures will need --lhm-dir on the PC"
}
& build\dist\rigwatch-agent\rigwatch-agent.exe --version
