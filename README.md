# RigWatch

Watch up to two PCs live from an iPad or Mac: CPU, GPU, temperatures, RAM, storage and network.

- **`agent/`**: a small Python service that runs on each PC and streams its metrics over a websocket.
- **`ios/`** (coming next): the SwiftUI app for iPad and Mac. With two PCs added it shows them side by side.

The PCs and the iPad talk over [Tailscale](https://tailscale.com): the agent listens only on the PC's Tailscale
address and `127.0.0.1`, never on the local network, and every request needs the PC's token.

## What the agent reports

| Metric | Source | Needs admin |
|---|---|---|
| CPU load (total and per thread), effective clock | psutil, Windows performance counters | no |
| CPU temperature and package power | LibreHardwareMonitor (+ PawnIO driver) | yes |
| NVIDIA GPU load, VRAM, temperature, power, clocks, fan | NVML | no |
| GPU hot spot; AMD and Intel GPUs | LibreHardwareMonitor | yes |
| RAM and swap | psutil | no |
| Volume space; per-drive read/write throughput | psutil | no |
| Drive temperatures | LibreHardwareMonitor | yes |
| Network up/down | psutil | no |

Anything the PC can't measure is sent as `null`. The wire format is in [docs/PROTOCOL.md](docs/PROTOCOL.md).

## Run the agent (from source)

```powershell
python -m venv .venv
.venv\Scripts\pip install -e "agent[dev]"
.venv\Scripts\rigwatch-agent --name "My PC"
```

- `--show-token` prints the token the app needs.
- `--once` prints one sample as JSON and exits.
- `--bind all` listens on every interface; `--interval 500` samples twice a second (minimum 250 ms).
- Settings can also go in `%LOCALAPPDATA%\RigWatch\config.json` (`name`, `port`, `bind`, `interval_ms`, `lhm_dir`).

### Temperatures (Windows)

CPU and drive temperatures come from [LibreHardwareMonitor](https://github.com/LibreHardwareMonitor/LibreHardwareMonitor):

1. Put `LibreHardwareMonitorLib.dll` and its DLLs in `agent/vendor/LibreHardwareMonitor/` (or pass `--lhm-dir`).
2. Run the agent as administrator.
3. For CPU sensors, install the [PawnIO](https://pawnio.eu) driver that LibreHardwareMonitor uses.

Without these the agent still runs; those fields are `null`.

## Build a standalone exe

For PCs without Python (from the repository root, after the install above):

```powershell
.\packaging\build.ps1
```

This writes `build\dist\rigwatch-agent\`. Copy that folder to the PC, with the LibreHardwareMonitor DLLs in
`vendor\LibreHardwareMonitor\` inside it.

## Install on a PC (runs at boot, with temperatures)

From an administrator PowerShell, with the built folder and (optionally) the
[PawnIO](https://pawnio.eu) installer next to the scripts:

```powershell
.\install-agent.ps1 -Source .\rigwatch-agent -Name "Gaming PC" -PawnIO .\PawnIO_setup.exe
```

- Installs to `C:\Program Files\RigWatch` and registers the scheduled task **RigWatch Agent** (SYSTEM, at startup,
  restarts if it stops, waits for Tailscale at boot).
- Settings, token and log live in `C:\ProgramData\RigWatch`, readable only by administrators.
  The token is in `C:\ProgramData\RigWatch\token`.
- Adds a firewall rule for port 8766 from Tailscale addresses only.
- `-PawnIO` installs the driver (after checking its signature) so CPU temperature and power work.
- Run it again to update the agent; the token and name are kept. `uninstall-agent.ps1` removes it
  (`-Purge` also deletes the settings and token).

## Test

```powershell
.venv\Scripts\python -m pytest agent
```

`tools/ws_probe.py` connects to a running agent, checks every message against the protocol and prints a live summary:

```powershell
python tools/ws_probe.py ws://100.x.y.z:8766/v1/stream --token <token> --count 10
```

## License

MIT
