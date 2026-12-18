"""Recent history kept by the agent, so the app's graphs are full as soon as it connects."""

from __future__ import annotations

from collections import deque

# One compact row per sample. Order matters: it's sent as `fields`. New fields go at the end.
FIELDS = ("ts", "cpu", "gpu", "ram", "vram", "cpu_temp", "gpu_temp", "net_up", "net_down", "disk_read", "disk_write",
          "gpu_power", "cpu_power")


def _sum(values):
    values = [v for v in values if v is not None]
    return sum(values) if values else None


def row_from_sample(s: dict) -> list:
    gpu = s["gpus"][0] if s["gpus"] else {}
    vram = None
    if gpu.get("mem_used") is not None and gpu.get("mem_total"):
        vram = round(gpu["mem_used"] / gpu["mem_total"] * 100, 1)
    drives = s["storage"]["drives"]
    return [
        s["ts"],
        s["cpu"]["usage"],
        gpu.get("usage"),
        s["memory"]["percent"],
        vram,
        s["cpu"]["temp_c"],
        gpu.get("temp_c"),
        s["network"]["up_bps"],
        s["network"]["down_bps"],
        _sum(d["read_bps"] for d in drives),
        _sum(d["write_bps"] for d in drives),
        gpu.get("power_w"),
        s["cpu"].get("power_w"),
    ]


class History:
    def __init__(self, minutes: int, interval_ms: int):
        self.rows: deque[list] = deque(maxlen=max(1, minutes * 60_000 // interval_ms))

    def add(self, sample: dict):
        self.rows.append(row_from_sample(sample))

    def query(self, seconds: float, max_points: int, now: float | None = None) -> list[list]:
        """Rows from the last `seconds`, averaged into at most `max_points` buckets."""
        if not self.rows:
            return []
        end = now if now is not None else self.rows[-1][0]
        rows = [r for r in self.rows if r[0] >= end - seconds]
        max_points = max(10, min(max_points, 2000))
        if len(rows) <= max_points:
            return [list(r) for r in rows]
        size = len(rows) / max_points
        out = []
        for i in range(max_points):
            bucket = rows[int(i * size):int((i + 1) * size)]
            if not bucket:
                continue
            merged = [bucket[-1][0]]
            for col in range(1, len(FIELDS)):
                vals = [r[col] for r in bucket if r[col] is not None]
                merged.append(round(sum(vals) / len(vals), 1) if vals else None)
            out.append(merged)
        return out
