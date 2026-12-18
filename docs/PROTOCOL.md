# RigWatch agent protocol (v1)

The agent listens on port **8766** (HTTP and websocket on the same port). By default it binds only to the PC's
Tailscale address(es) and `127.0.0.1`.

Every route except `/v1/health` needs the header:

```
Authorization: Bearer <token>
```

The token is created on the agent's first start, in `%LOCALAPPDATA%\RigWatch\token` (Windows). Print it with
`rigwatch-agent --show-token`. A missing or wrong token gets HTTP **401** before any websocket upgrade.

## Routes

| Route | Auth | Returns |
|---|---|---|
| `GET /v1/health` | no | `{"ok", "name", "agent_version", "protocol", "auth": "bearer"}` |
| `GET /v1/snapshot` | yes | One `sample` message (below) |
| `WS /v1/stream` | yes | `hello`, then a `sample` every interval |

## Units

Bytes are integers. Rates are bytes per second. Percentages are 0–100. Temperatures are °C, power is W, clocks are
MHz. **Any metric can be `null`**: it means the PC can't measure it right now (see `capabilities`), and the app
should show a dash, not 0.

## Server → app

### `hello` (first message after connecting)

```json
{
  "type": "hello",
  "protocol": 1,
  "agent_version": "0.1.0",
  "interval_ms": 1000,
  "host": {
    "name": "GAMING-PC", "hostname": "GAMING-PC",
    "os": "Windows 11", "os_version": "10.0.26300",
    "cpu_model": "13th Gen Intel(R) Core(TM) i5-13400F", "cpu_cores": 10, "cpu_threads": 16,
    "memory_total": 34195705856,
    "gpus": ["NVIDIA GeForce RTX 5060 Ti"]
  },
  "capabilities": { "nvml": true, "lhm": false, "lhm_reason": "not running as administrator" }
}
```

- `name` is the display name (`--name`, defaults to the hostname).
- `capabilities.lhm` false means no CPU temperature/power and no drive temperatures; `lhm_reason` says why.
  With `lhm` true but CPU sensors still `null`, the PawnIO driver is missing (LibreHardwareMonitor needs it for CPU
  sensors).

### `sample`

```json
{
  "type": "sample", "seq": 4, "ts": 1797552497.008,
  "cpu": { "usage": 99.8, "per_core": [100.0, 98.4], "freq_mhz": 3893, "temp_c": null, "power_w": null },
  "gpus": [{
    "index": 0, "name": "NVIDIA GeForce RTX 5060 Ti", "vendor": "nvidia",
    "usage": 6.0, "mem_used": 3847716864, "mem_total": 17103323136,
    "temp_c": 40.0, "hotspot_c": null, "power_w": 13.6, "power_limit_w": 180.0,
    "clock_mhz": 742, "mem_clock_mhz": 810, "fan_pct": 0
  }],
  "memory": { "total": 34195705856, "used": 20334268416, "available": 13861437440, "percent": 59.5,
              "swap_total": 16106127360, "swap_used": 174542848, "swap_percent": 1.1 },
  "storage": {
    "volumes": [{ "mount": "C:\\", "fs": "NTFS", "total": 999047557120, "used": 818168307712,
                  "free": 180879249408, "percent": 81.9 }],
    "drives": [{ "id": "PhysicalDrive0", "name": "WD_BLACK SN770 1TB",
                 "read_bps": 1706019.0, "write_bps": 11728877.0, "temp_c": null }]
  },
  "network": { "up_bps": 7141.0, "down_bps": 8397.0, "sent_total": 71483217, "recv_total": 1113639207 },
  "uptime_s": 20323
}
```

- `seq` grows by one per sample on the agent. A client may skip numbers (it asked for a slower rate, or it was too
  slow to keep up: the agent drops old samples rather than queueing them).
- `ts` is the agent's Unix time in seconds.
- `cpu.usage` is the average over all threads; `per_core` has one entry per logical CPU.
- `cpu.freq_mhz` is the effective clock (Windows performance counters, or LibreHardwareMonitor when it has it).
- Rates (`read_bps`, `up_bps`, ...) are `null` in the first sample after the agent was idle.
- `storage.volumes` are mounted file systems (space). `storage.drives` are physical disks (throughput, temperature).

### Other messages

| Message | When |
|---|---|
| `{"type": "interval", "ms": 2000}` | Reply to `set_interval`, with the interval actually used |
| `{"type": "pong", "ts": ...}` | Reply to `ping`, echoing `ts` |
| `{"type": "error", "error": "..."}` | A message from the app was not understood. The connection stays open |

## App → server

| Message | Effect |
|---|---|
| `{"type": "set_interval", "ms": 2000}` | Send this client a sample at most every `ms`. It can't go below the agent's own interval |
| `{"type": "ping", "ts": 123}` | Latency check; the agent answers `pong` |

The agent also sends websocket pings every 20 s and closes connections that stop answering.

## Behaviour

- The agent samples only while at least one client is connected. All clients get the same samples.
- A new client gets `hello`, then the latest sample right away if there is one, then one per interval.
- Clients should reconnect with backoff when the connection drops (PC asleep, Tailscale down) and show the PC as
  offline meanwhile.
