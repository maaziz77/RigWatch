# RigWatch agent protocol (v1)

The agent listens on port **8766** (HTTP and websocket on the same port). By default it binds only to the PC's
Tailscale address(es) and `127.0.0.1`.

Every route except `/v1/health` and `/v1/pair` needs the header:

```
Authorization: Bearer <token>
```

There are two kinds of token:

- **Device tokens.** Each app gets its own by pairing (below). The agent stores only their SHA-256, in
  `devices.json`. Unpairing a device (`rigwatch-agent revoke ID`) closes its open streams with close code **4001**
  (reason `revoked`) and its token stops working.
- **The admin token**, created on the agent's first start in the data folder (`C:\ProgramData\RigWatch\token` when
  installed; `rigwatch-agent --show-token`). It's for tools on the PC itself, such as the `rigwatch-agent` commands.

A missing or wrong token gets HTTP **401** before any websocket upgrade.

## Routes

| Route | Auth | Returns |
|---|---|---|
| `GET /v1/health` | no | `{"ok", "name", "agent_version", "protocol", "auth": "bearer", "pairing": true}` |
| `GET /v1/snapshot` | yes | One `sample` message (below) |
| `WS /v1/stream` | yes | `hello`, then a `sample` every interval; `history` on request |
| `WS /v1/pair` | no | Pair a new device (below) |
| `WS /v1/admin` | admin token, from 127.0.0.1 only | Approve pairing, list and unpair devices (used by the `rigwatch-agent` commands) |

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
  "capabilities": { "nvml": true, "lhm": false, "lhm_reason": "not running as administrator" },
  "history_minutes": 60,
  "device": { "id": "a69e2580", "name": "My iPad", "created": 1797552000, "last_seen": 1797552400 }
}
```

- `name` is the display name (`--name`, defaults to the hostname).
- `device` is the paired device this connection authenticated as (`null` with the admin token).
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
| `{"type": "history", "seconds": 3600, "max_points": 900, "id": 1}` | The agent's recent history (below) |

An open socket doesn't prove the PC is there: when it sleeps or the network drops, the socket just goes quiet. Clients
should ping every few seconds, reconnect when no `pong` comes back, and treat stats as live only while `seq`/`ts` change.
The first `sample` after `hello` is the agent's latest cached one and can be old.

### History

The agent keeps the last `history_minutes` (from `hello`, default 60) so graphs are full as soon as the app connects.
It samples every interval while someone is connected and every 5 s otherwise.

```json
{"type": "history", "id": 1, "seconds": 3600,
 "fields": ["ts", "cpu", "gpu", "ram", "vram", "cpu_temp", "gpu_temp", "net_up", "net_down", "disk_read", "disk_write",
            "gpu_power", "cpu_power"],
 "rows": [[1797552497.0, 12.5, 3.0, 59.1, 22.5, 55.0, 41.0, 7141.0, 8397.0, 0.0, 2309565.0, 18.2, 31.5], ...]}
```

- One row per sample, oldest first, columns in `fields` order. `gpu`, `vram`, `gpu_temp` and `gpu_power` are the
  first GPU; `disk_read`/`disk_write` add up all drives. Any value can be `null`.
- Clients should map columns by name: new fields are added at the end (`gpu_power` and `cpu_power` in 0.3.1).
- With more rows than `max_points` (10–2000), rows are averaged into that many buckets.

## Pairing

The app connects to `WS /v1/pair` (no token) and sends:

```json
{"type": "pair", "device_name": "My iPad"}
```

1. The agent answers `{"type": "pair_code", "code": "482913", "expires_in": 120, "pc_name": "GAMING-PC", "popup": true}`.
   The app shows the code.
2. On Windows the agent asks the person at the PC, in a message box: *"My iPad" wants to monitor this PC…
   Code: 482 913*, Yes/No (No is the default). An administrator can also answer from a command line on the PC:
   `rigwatch-agent pending`, then `rigwatch-agent approve 482913` or `rigwatch-agent deny`.
3. The agent then sends one of:
   - `{"type": "paired", "token": "...", "device": {"id", "name", "created", "last_seen"}, "pc_name": "GAMING-PC"}`.
     Keep the token (Keychain); it's sent only this once.
   - `{"type": "pair_denied"}`
   - `{"type": "pair_expired"}` after 2 minutes without an answer.
   - `{"type": "error", "error": "another device is pairing right now"}`: one pairing at a time, and a few seconds
     between attempts from one address.

If the app disconnects while waiting, the request is dropped.

The agent also sends websocket pings every 20 s and closes connections that stop answering.

## Behaviour

- All clients get the same samples. With history off (`history_minutes: 0` in `config.json`), the agent samples
  only while someone is connected.
- A new client gets `hello`, then the latest sample right away if there is one, then one per interval.
- Clients should reconnect with backoff when the connection drops (PC asleep, Tailscale down) and show the PC as
  offline meanwhile.
