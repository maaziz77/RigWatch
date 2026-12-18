"""Connect to an agent's websocket, check the messages, and print a live summary.

    python tools/ws_probe.py ws://100.x.y.z:8766/v1/stream --token TOKEN [--count 10] [--interval 2000]

Exits 1 if the hello or any sample is missing a required field.
"""

from __future__ import annotations

import argparse
import asyncio
import json
import sys
import time

from websockets.asyncio.client import connect

SAMPLE_KEYS = {"type", "seq", "ts", "cpu", "gpus", "memory", "storage", "network", "uptime_s"}
CPU_KEYS = {"usage", "per_core", "freq_mhz", "temp_c", "power_w"}
GPU_KEYS = {"index", "name", "vendor", "usage", "mem_used", "mem_total", "temp_c", "hotspot_c", "power_w",
            "power_limit_w", "clock_mhz", "mem_clock_mhz", "fan_pct"}
MEM_KEYS = {"total", "used", "available", "percent", "swap_total", "swap_used", "swap_percent"}
HELLO_KEYS = {"type", "protocol", "agent_version", "interval_ms", "host", "capabilities"}


def problems(msg: dict) -> list[str]:
    out = []
    if msg.get("type") == "hello":
        out += [f"hello.{k} missing" for k in HELLO_KEYS - msg.keys()]
        return out
    out += [f"sample.{k} missing" for k in SAMPLE_KEYS - msg.keys()]
    out += [f"cpu.{k} missing" for k in CPU_KEYS - msg.get("cpu", {}).keys()]
    out += [f"memory.{k} missing" for k in MEM_KEYS - msg.get("memory", {}).keys()]
    for g in msg.get("gpus", []):
        out += [f"gpu[{g.get('index')}].{k} missing" for k in GPU_KEYS - g.keys()]
    storage = msg.get("storage", {})
    if not storage.get("volumes"):
        out.append("storage.volumes empty")
    return out


def gb(n):
    return "-" if n is None else f"{n / 1024**3:.1f}G"


def mbps(n):
    return "-" if n is None else f"{n / 1024**2:.1f}MB/s"


def val(v, unit=""):
    return "-" if v is None else f"{v}{unit}"


def summary(s: dict) -> str:
    c, m = s["cpu"], s["memory"]
    parts = [f"#{s['seq']:<4}", f"CPU {val(c['usage'], '%')} {val(c['temp_c'], 'C')} {val(c['power_w'], 'W')} {val(c['freq_mhz'], 'MHz')}"]
    for g in s["gpus"]:
        parts.append(f"GPU{g['index']} {val(g['usage'], '%')} {val(g['temp_c'], 'C')} {val(g['power_w'], 'W')} "
                     f"VRAM {gb(g['mem_used'])}/{gb(g['mem_total'])}")
    parts.append(f"RAM {gb(m['used'])}/{gb(m['total'])} ({m['percent']}%)")
    for d in s["storage"]["drives"]:
        parts.append(f"{d['name'][:18]} R {mbps(d['read_bps'])} W {mbps(d['write_bps'])} {val(d['temp_c'], 'C')}")
    n = s["network"]
    parts.append(f"NET up {mbps(n['up_bps'])} down {mbps(n['down_bps'])}")
    return " | ".join(parts)


async def probe(url, token, count, interval):
    bad = 0
    t0 = time.monotonic()
    async with connect(url, additional_headers={"Authorization": f"Bearer {token}"}, open_timeout=10) as ws:
        hello = json.loads(await ws.recv())
        print(f"connected in {(time.monotonic() - t0) * 1000:.0f} ms")
        print(json.dumps(hello, indent=2))
        bad += len([print("  !", p) for p in problems(hello)])
        if interval:
            await ws.send(json.dumps({"type": "set_interval", "ms": interval}))
        received, last = 0, None
        while received < count:
            msg = json.loads(await asyncio.wait_for(ws.recv(), timeout=15))
            if msg["type"] != "sample":
                print("  <", msg)
                continue
            received += 1
            now = time.monotonic()
            gap = "" if last is None else f"+{(now - last) * 1000:.0f}ms "
            last = now
            print(gap + summary(msg))
            for p in problems(msg):
                print("  !", p)
                bad += 1
        if count:
            print("\nlast sample:\n" + json.dumps(msg, indent=2))
    return bad


def main():
    p = argparse.ArgumentParser()
    p.add_argument("url")
    p.add_argument("--token", required=True)
    p.add_argument("--count", type=int, default=5)
    p.add_argument("--interval", type=int, default=0, help="ask the agent for this interval (ms)")
    a = p.parse_args()
    bad = asyncio.run(probe(a.url, a.token, a.count, a.interval))
    print(f"\n{'OK' if not bad else f'{bad} problem(s)'}")
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
