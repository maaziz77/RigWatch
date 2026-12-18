"""psutil metrics: CPU load, memory, volumes, per-drive and network throughput. Works everywhere, no admin."""

from __future__ import annotations

import os
import platform
import subprocess
import sys
import time

import psutil

from .winperf import CpuClock


def _round(value, digits=1):
    return None if value is None else round(float(value), digits)


def cpu_model() -> str:
    try:
        if sys.platform == "win32":
            import winreg

            with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, r"HARDWARE\DESCRIPTION\System\CentralProcessor\0") as key:
                return str(winreg.QueryValueEx(key, "ProcessorNameString")[0]).strip()
        if sys.platform == "darwin":
            return subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip()
        with open("/proc/cpuinfo", encoding="utf-8") as f:
            for line in f:
                if line.startswith("model name"):
                    return line.split(":", 1)[1].strip()
    except Exception:
        pass
    return platform.processor() or "Unknown CPU"


def windows_drive_names() -> dict[str, str]:
    """{"PhysicalDrive0": "Samsung SSD 990 PRO 2TB", ...}; empty if PowerShell is unavailable."""
    if sys.platform != "win32":
        return {}
    try:
        out = subprocess.check_output(
            ["powershell", "-NoProfile", "-NonInteractive", "-Command",
             "Get-PhysicalDisk | ForEach-Object { \"$($_.DeviceId)`t$($_.FriendlyName)\" }"],
            text=True, timeout=15, creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    except Exception:
        return {}
    names = {}
    for line in out.splitlines():
        if "\t" in line:
            dev, name = line.split("\t", 1)
            if dev.strip().isdigit():
                names[f"PhysicalDrive{dev.strip()}"] = name.strip()
    return names


class Rate:
    """Turns ever-growing counters into per-second rates."""

    def __init__(self):
        self._last: dict[str, tuple[float, float]] = {}

    def __call__(self, key: str, value: float, now: float):
        last = self._last.get(key)
        self._last[key] = (value, now)
        if last is None or now <= last[1] or value < last[0]:
            return None
        return (value - last[0]) / (now - last[1])

    def reset(self):
        self._last.clear()


class PsutilProvider:
    def __init__(self):
        self.rate = Rate()
        self.drive_names = windows_drive_names()
        self.clock = CpuClock()
        self._boot = psutil.boot_time()

    def host_info(self) -> dict:
        vm = psutil.virtual_memory()
        return {
            "os": f"{platform.system()} {platform.release()}",
            "os_version": platform.version(),
            "cpu_model": cpu_model(),
            "cpu_cores": psutil.cpu_count(logical=False),
            "cpu_threads": psutil.cpu_count(logical=True),
            "memory_total": vm.total,
        }

    def prime(self):
        """Start fresh measurement windows (call before the first sample after being idle)."""
        psutil.cpu_percent(percpu=True)
        self.clock.read_mhz()
        self.rate.reset()
        now = time.monotonic()
        self._disk_rates(now)
        self._net_rates(now)

    def cpu(self) -> dict:
        per_core = psutil.cpu_percent(percpu=True)
        freq = self.clock.read_mhz()
        if freq is None:
            try:
                f = psutil.cpu_freq()
                freq = f.current if f else None
            except Exception:
                pass
        return {
            "usage": _round(sum(per_core) / len(per_core)) if per_core else None,
            "per_core": [_round(p) for p in per_core],
            "freq_mhz": _round(freq, 0),
            "temp_c": self._cpu_temp(),
            "power_w": None,
        }

    @staticmethod
    def _cpu_temp():
        reader = getattr(psutil, "sensors_temperatures", None)  # Linux/BSD only
        if not reader:
            return None
        try:
            temps = reader()
        except Exception:
            return None
        for chip in ("coretemp", "k10temp", "zenpower", "cpu_thermal"):
            entries = temps.get(chip)
            if entries:
                return _round(max(e.current for e in entries))
        return None

    def memory(self) -> dict:
        vm = psutil.virtual_memory()
        sw = psutil.swap_memory()
        return {
            "total": vm.total,
            "used": vm.total - vm.available,
            "available": vm.available,
            "percent": _round(vm.percent),
            "swap_total": sw.total,
            "swap_used": sw.used,
            "swap_percent": _round(sw.percent),
        }

    def volumes(self) -> list[dict]:
        result = []
        for part in psutil.disk_partitions(all=False):
            if not part.fstype or "cdrom" in part.opts:
                continue
            try:
                usage = psutil.disk_usage(part.mountpoint)
            except (PermissionError, OSError):
                continue
            result.append({
                "mount": part.mountpoint,
                "fs": part.fstype,
                "total": usage.total,
                "used": usage.used,
                "free": usage.free,
                "percent": _round(usage.percent),
            })
        return result

    def _disk_rates(self, now: float) -> list[dict]:
        try:
            counters = psutil.disk_io_counters(perdisk=True) or {}
        except Exception:
            return []
        drives = []
        for dev, c in sorted(counters.items()):
            if sys.platform != "win32" and (dev.startswith(("loop", "ram", "zram")) or dev[-1:].isdigit() and dev.startswith("sd")):
                continue  # Linux: skip pseudo devices and partitions
            drives.append({
                "id": dev,
                "name": self.drive_names.get(dev, dev),
                "read_bps": _round(self.rate(f"disk:{dev}:r", c.read_bytes, now), 0),
                "write_bps": _round(self.rate(f"disk:{dev}:w", c.write_bytes, now), 0),
                "temp_c": None,
            })
        return drives

    def drives(self) -> list[dict]:
        return self._disk_rates(time.monotonic())

    def _net_rates(self, now: float) -> dict:
        sent = recv = 0
        for nic, c in psutil.net_io_counters(pernic=True).items():
            if "loopback" in nic.lower() or nic == "lo":
                continue
            sent += c.bytes_sent
            recv += c.bytes_recv
        return {
            "up_bps": _round(self.rate("net:up", sent, now), 0),
            "down_bps": _round(self.rate("net:down", recv, now), 0),
            "sent_total": sent,
            "recv_total": recv,
        }

    def network(self) -> dict:
        return self._net_rates(time.monotonic())

    def uptime_s(self) -> int:
        return int(time.time() - self._boot)

    def load_avg(self):
        if hasattr(os, "getloadavg"):
            return [round(x, 2) for x in os.getloadavg()]
        return None
