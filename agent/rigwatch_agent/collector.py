"""Merges the providers into the `hello` and `sample` messages described in docs/PROTOCOL.md."""

from __future__ import annotations

import logging
import socket
import threading
import time

from . import PROTOCOL_VERSION, __version__
from .providers.base import PsutilProvider
from .providers.lhm import LhmProvider
from .providers.nvml import NvmlProvider

log = logging.getLogger(__name__)


class Collector:
    def __init__(self, name: str = "", use_lhm: bool = True, lhm_dir: str = ""):
        self.name = name or socket.gethostname()
        self.base = PsutilProvider()
        self.nvml = NvmlProvider()
        self.lhm = LhmProvider(lhm_dir) if use_lhm else None
        if self.lhm and not self.lhm.available:
            log.info("LibreHardwareMonitor off: %s", self.lhm.reason)
        self._lock = threading.Lock()  # sample() runs in a worker thread
        self._seq = 0
        self._host = None

    def host_info(self) -> dict:
        with self._lock:
            if self._host is None:
                self._host = self._build_host_info()
            return self._host

    def _build_host_info(self) -> dict:
        info = self.base.host_info()
        info["hostname"] = socket.gethostname()
        info["name"] = self.name
        gpu_names = self.nvml.names()
        if self.lhm and self.lhm.available:
            gpu_names += [g["name"] for g in self.lhm.read()["gpus"] if g["vendor"] != "nvidia" or not self.nvml.available]
        info["gpus"] = gpu_names
        return info

    def capabilities(self) -> dict:
        lhm = bool(self.lhm and self.lhm.available)
        return {
            "nvml": self.nvml.available,
            "lhm": lhm,
            "lhm_reason": None if lhm else (self.lhm.reason if self.lhm else "disabled"),
        }

    def hello(self, interval_ms: int) -> dict:
        return {
            "type": "hello",
            "protocol": PROTOCOL_VERSION,
            "agent_version": __version__,
            "interval_ms": interval_ms,
            "host": self.host_info(),
            "capabilities": self.capabilities(),
        }

    def prime(self):
        with self._lock:
            self.base.prime()

    def sample(self) -> dict:
        with self._lock:
            self._seq += 1
            cpu = self.base.cpu()
            drives = self.base.drives()
            gpus = self.nvml.gpus()

            if self.lhm and self.lhm.available:
                hw = self.lhm.read()
                for key in ("temp_c", "power_w", "freq_mhz"):
                    # The clock from Windows counters (what Task Manager shows) wins over LHM's per-core average.
                    if hw["cpu"].get(key) is not None and (key != "freq_mhz" or cpu[key] is None):
                        cpu[key] = hw["cpu"][key]
                lhm_nvidia = [g for g in hw["gpus"] if g["vendor"] == "nvidia"]
                if gpus:
                    # NVML is the source for NVIDIA cards; LHM only adds the hot spot temperature.
                    for g, extra in zip(gpus, lhm_nvidia):
                        g["hotspot_c"] = extra["hotspot_c"]
                    others = [g for g in hw["gpus"] if g["vendor"] != "nvidia"]
                else:
                    others = hw["gpus"]
                for g in others:
                    gpus.append({"index": len(gpus), **g})
                by_name = {x["name"]: x for x in hw["drives"].values()}
                for d in drives:
                    idx = d["id"].removeprefix("PhysicalDrive")
                    extra = by_name.get(d["name"]) or (hw["drives"].get(int(idx)) if idx.isdigit() else None)
                    if extra:
                        d["temp_c"] = extra["temp_c"]
                        if d["name"] == d["id"]:
                            d["name"] = extra["name"]

            return {
                "type": "sample",
                "seq": self._seq,
                "ts": round(time.time(), 3),
                "cpu": cpu,
                "gpus": gpus,
                "memory": self.base.memory(),
                "storage": {"volumes": self.base.volumes(), "drives": drives},
                "network": self.base.network(),
                "uptime_s": self.base.uptime_s(),
            }

    def close(self):
        if self.lhm:
            self.lhm.close()
