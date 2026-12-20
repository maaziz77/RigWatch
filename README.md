# RigWatch

Watch up to two PCs live from an iPad or Mac: CPU, GPU, temperatures, RAM, storage and network.

![Two PCs side by side on a Mac](docs/screenshots/mac-demo.png)

- **`agent/`**: a small Python service that runs on each PC and streams its metrics over a websocket.
- **`ios/`**: the SwiftUI app, native on iPad and Mac. With two PCs added it shows them side by side, each with its
  number and name. CPU and GPU readings are tinted by vendor: NVIDIA green, AMD red, Intel blue.

The PCs and the iPad talk over [Tailscale](https://tailscale.com): the agent listens only on the PC's Tailscale
address and `127.0.0.1`, never on the local network, and every request needs a token. Each iPad or Mac gets its own
token by pairing, and the PC's owner allows it on the PC.

## The app

- Up to two PCs. Two show as a split screen: side by side in landscape and on the Mac, stacked in portrait.
- Per PC, six square tiles with the value inside a ring: CPU, CPU temp, RAM, GPU, GPU temp and VRAM. Each tile shifts
  smoothly towards red as its value gets high. RAM and VRAM read in GB. Then the history graph and the drives.
- Either PC can fill the screen on its own, with a live graph per part.
- The history graph has a filter (CPU, GPU, RAM, Temps, Network, Disk) and a range (1 min to 1 h). The live value
  rides at the end of each line, as in MSI Afterburner. It's full as soon as the app connects, because the agent
  keeps the last hour. Drag (or hover on the Mac) to read a moment.
- "Live" means live: the app pings each PC every 2 s and checks that its stats keep changing. If a PC stops answering
  for 6 s (asleep, say) it reconnects; if only the stats stop, it says they're paused. Old numbers are dimmed.
- Reconnects by itself, shows when a PC is offline, and asks to pair again if the PC unpaired it.
- Light on the device: values update once a second without animating, graphs draw in one Canvas, and the iPad
  disconnects in the background. With two PCs streaming it uses about 3% of one CPU core (iPad Simulator and Mac).

![Split view on iPad](docs/screenshots/ipad-demo.png)

### Build it

Needs Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
cd ios
xcodegen generate
open RigWatch.xcodeproj
```

Run the **RigWatch** scheme on *My Mac* or an iPad simulator. It builds ad-hoc signed; to install on a real iPad set
your team (`DEVELOPMENT_TEAM`, `CODE_SIGN_STYLE: Automatic`) in `project.yml`.

- `-demo` as a launch argument shows two made-up PCs, with no agent needed.
- `-pairWith 100.x.y.z[,100.a.b.c]` starts pairing with those PCs on launch, e.g. on a device driven from a Mac:
  `xcrun devicectl device process launch --device <iPad> io.github.maaziz77.rigwatch -- -pairWith 100.x.y.z`.
- On a real iPad with a free Apple ID team: build with your team, then on the iPad trust the developer in
  Settings → General → VPN & Device Management. Free-team apps need reinstalling every 7 days.
- Tests: `xcodebuild -scheme RigWatch -destination "platform=iOS Simulator,name=iPad Pro 13-inch (M5)" test`.
  The real-pairing UI test runs when `TEST_RUNNER_PAIR_ADDRESS` is set to a PC's address.

### Pair a PC

1. In the app: **Add a PC**, then type the PC's Tailscale address (`100.x.y.z`) or name.
2. The app shows a 6-digit code, and the PC shows *"RigWatch: allow a new device?"* with the same code. Choose
   **Yes** on the PC.
3. Nobody at the PC? On it, as administrator: `rigwatch-agent pending`, then `rigwatch-agent approve CODE`.

`rigwatch-agent devices` lists paired devices and `rigwatch-agent revoke ID` unpairs one (installed agent: add
`--data-dir C:\ProgramData\RigWatch` and run from `C:\Program Files\RigWatch`).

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

## The tray (Windows)

The installer also adds **RigWatch** to the notification area, started at every logon (scheduled task
"RigWatch Tray", with admin rights so it can talk to the agent without a UAC prompt). The icon is lime while the agent
runs, orange when it doesn't answer, and gets a white dot when a device asks to pair. Its menu:

- the agent's status and who is watching right now;
- a new device's pairing request, with **Allow** / **Deny** (it also pops up a prompt that closes when the code expires);
- paired devices, each with **Unpair**;
- **Copy this PC's address** (its Tailscale IP, to type into the app);
- **Restart agent**, **Open log**, **Start with Windows** (on/off), **Quit tray**.

While the tray runs, it asks about pairing instead of the agent's own Windows message box.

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
