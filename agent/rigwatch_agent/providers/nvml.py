"""NVIDIA GPUs through NVML (nvidia-ml-py). Works without admin rights."""

from __future__ import annotations

import logging

log = logging.getLogger(__name__)

try:
    import pynvml
except ImportError:  # nvidia-ml-py not installed
    pynvml = None


def _try(fn, *args):
    try:
        return fn(*args)
    except Exception:
        return None


class NvmlProvider:
    def __init__(self):
        self.handles = []
        if pynvml is None:
            return
        try:
            pynvml.nvmlInit()
            count = pynvml.nvmlDeviceGetCount()
            self.handles = [pynvml.nvmlDeviceGetHandleByIndex(i) for i in range(count)]
            self.driver = _try(pynvml.nvmlSystemGetDriverVersion)
            log.info("NVML: %d GPU(s), driver %s", count, self.driver)
        except Exception as e:  # no NVIDIA driver
            log.info("NVML unavailable: %s", e)
            self.handles = []

    @property
    def available(self) -> bool:
        return bool(self.handles)

    def names(self) -> list[str]:
        return [str(_try(pynvml.nvmlDeviceGetName, h) or "NVIDIA GPU") for h in self.handles]

    def gpus(self) -> list[dict]:
        result = []
        for i, h in enumerate(self.handles):
            util = _try(pynvml.nvmlDeviceGetUtilizationRates, h)
            mem = _try(pynvml.nvmlDeviceGetMemoryInfo, h)
            power = _try(pynvml.nvmlDeviceGetPowerUsage, h)
            limit = _try(pynvml.nvmlDeviceGetEnforcedPowerLimit, h)
            temp = _try(pynvml.nvmlDeviceGetTemperature, h, pynvml.NVML_TEMPERATURE_GPU)
            result.append({
                "index": i,
                "name": str(_try(pynvml.nvmlDeviceGetName, h) or "NVIDIA GPU"),
                "vendor": "nvidia",
                "usage": float(util.gpu) if util else None,
                "mem_used": int(mem.used) if mem else None,
                "mem_total": int(mem.total) if mem else None,
                "temp_c": float(temp) if temp is not None else None,
                "hotspot_c": None,
                "power_w": round(power / 1000, 1) if power is not None else None,
                "power_limit_w": round(limit / 1000, 1) if limit is not None else None,
                "clock_mhz": _try(pynvml.nvmlDeviceGetClockInfo, h, pynvml.NVML_CLOCK_GRAPHICS),
                "mem_clock_mhz": _try(pynvml.nvmlDeviceGetClockInfo, h, pynvml.NVML_CLOCK_MEM),
                "fan_pct": _try(pynvml.nvmlDeviceGetFanSpeed, h),
            })
        return result
