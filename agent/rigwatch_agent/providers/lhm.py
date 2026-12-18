"""LibreHardwareMonitor (Windows): CPU temperature, power and clocks, drive temperatures, non-NVIDIA GPUs.

Needs admin rights, and for CPU sensors the PawnIO driver that recent LibreHardwareMonitor versions use.
Everything here is optional: if it cannot load, the agent sends null for these fields.
"""

from __future__ import annotations

import ctypes
import logging
import os
import re
import sys
from pathlib import Path

log = logging.getLogger(__name__)

CPU_TEMP_NAMES = ("CPU Package", "Core (Tctl/Tdie)", "Core (Tctl)", "Tdie", "Core Max", "Core Average")
CPU_POWER_NAMES = ("CPU Package", "Package")


def is_admin() -> bool:
    try:
        return bool(ctypes.windll.shell32.IsUserAnAdmin())
    except Exception:
        return False


def find_lhm_dir(configured: str) -> Path | None:
    candidates = [configured, os.environ.get("RIGWATCH_LHM_DIR", "")]
    here = Path(getattr(sys, "_MEIPASS", Path(__file__).resolve().parents[2]))
    candidates += [str(here / "vendor" / "LibreHardwareMonitor"), str(here.parent / "vendor" / "LibreHardwareMonitor")]
    for c in candidates:
        if c and (Path(c) / "LibreHardwareMonitorLib.dll").is_file():
            return Path(c)
    return None


class LhmProvider:
    def __init__(self, lhm_dir: str = ""):
        self.computer = None
        self.reason = ""
        if sys.platform != "win32":
            self.reason = "not Windows"
            return
        if not is_admin():
            self.reason = "not running as administrator"
            return
        path = find_lhm_dir(lhm_dir)
        if path is None:
            self.reason = "LibreHardwareMonitorLib.dll not found"
            return
        try:
            import clr  # pythonnet

            sys.path.append(str(path))
            clr.AddReference(str(path / "LibreHardwareMonitorLib.dll"))
            from LibreHardwareMonitor import Hardware  # noqa: E402

            self.Hardware = Hardware
            c = Hardware.Computer()
            c.IsCpuEnabled = True
            c.IsGpuEnabled = True
            c.IsMemoryEnabled = False
            c.IsMotherboardEnabled = False
            c.IsStorageEnabled = True
            c.Open()
            self.computer = c
            log.info("LibreHardwareMonitor loaded from %s: %s", path,
                     ", ".join(f"{h.HardwareType}:{h.Name}" for h in c.Hardware))
        except Exception as e:
            self.reason = f"LibreHardwareMonitor failed to load: {e}"
            log.warning(self.reason)

    @property
    def available(self) -> bool:
        return self.computer is not None

    def read(self) -> dict:
        """Updates every device and returns {"cpu": {...}, "gpus": [...], "drives": {index: {...}}}."""
        out = {"cpu": {}, "gpus": [], "drives": {}}
        if not self.computer:
            return out
        HT = self.Hardware.HardwareType
        for hw in self.computer.Hardware:
            try:
                hw.Update()
                for sub in hw.SubHardware:
                    sub.Update()
                sensors = self._sensors(hw)
            except Exception as e:
                log.debug("LHM update failed for %s: %s", hw.Name, e)
                continue
            if hw.HardwareType == HT.Cpu:
                out["cpu"] = self._cpu(sensors)
            elif hw.HardwareType in (HT.GpuNvidia, HT.GpuAmd, HT.GpuIntel):
                out["gpus"].append(self._gpu(hw, sensors))
            elif hw.HardwareType == HT.Storage:
                m = re.search(r"(\d+)$", str(hw.Identifier))
                if m:
                    out["drives"][int(m.group(1))] = self._drive(hw, sensors)
        return out

    @staticmethod
    def _sensors(hw) -> list[tuple[str, str, float]]:
        """[(type, name, value)] for the device and its sub-devices, skipping sensors with no value."""
        result = []
        for dev in [hw, *hw.SubHardware]:
            for s in dev.Sensors:
                if s.Value is not None:
                    result.append((str(s.SensorType), str(s.Name), float(s.Value)))
        return result

    @staticmethod
    def _pick(sensors, kind, names):
        by_name = {n: v for t, n, v in sensors if t == kind}
        for n in names:
            if n in by_name:
                return by_name[n]
        return None

    def _cpu(self, sensors) -> dict:
        # Without the PawnIO driver LibreHardwareMonitor still lists the CPU sensors, but they read 0: drop those.
        sensors = [s for s in sensors if s[2] > 0 or s[0] == "Load"]
        temp = self._pick(sensors, "Temperature", CPU_TEMP_NAMES)
        if temp is None:
            temps = [v for t, n, v in sensors if t == "Temperature" and "Distance" not in n]
            temp = max(temps) if temps else None
        clocks = [v for t, n, v in sensors if t == "Clock" and n.startswith("Core #")]
        return {
            "temp_c": round(temp, 1) if temp is not None else None,
            "power_w": _r(self._pick(sensors, "Power", CPU_POWER_NAMES)),
            "freq_mhz": round(sum(clocks) / len(clocks)) if clocks else None,
        }

    def _gpu(self, hw, sensors) -> dict:
        HT = self.Hardware.HardwareType
        vendor = {HT.GpuNvidia: "nvidia", HT.GpuAmd: "amd", HT.GpuIntel: "intel"}[hw.HardwareType]
        mem_used = self._pick(sensors, "SmallData", ("GPU Memory Used", "D3D Dedicated Memory Used"))
        mem_total = self._pick(sensors, "SmallData", ("GPU Memory Total",))
        return {
            "name": str(hw.Name),
            "vendor": vendor,
            "usage": _r(self._pick(sensors, "Load", ("GPU Core", "D3D 3D"))),
            "mem_used": int(mem_used * 1024 * 1024) if mem_used is not None else None,
            "mem_total": int(mem_total * 1024 * 1024) if mem_total is not None else None,
            "temp_c": _r(self._pick(sensors, "Temperature", ("GPU Core",))),
            "hotspot_c": _r(self._pick(sensors, "Temperature", ("GPU Hot Spot",))),
            "power_w": _r(self._pick(sensors, "Power", ("GPU Package", "GPU Power", "GPU Core"))),
            "power_limit_w": None,
            "clock_mhz": _r(self._pick(sensors, "Clock", ("GPU Core",)), 0),
            "mem_clock_mhz": _r(self._pick(sensors, "Clock", ("GPU Memory",)), 0),
            "fan_pct": _r(self._pick(sensors, "Control", ("GPU Fan", "GPU Fan 1")), 0),
        }

    def _drive(self, hw, sensors) -> dict:
        temps = [v for t, n, v in sensors if t == "Temperature" and v > 0]
        return {
            "name": str(hw.Name),
            "temp_c": _r(temps[0]) if temps else None,
            "read_bps": self._pick(sensors, "Throughput", ("Read Rate",)),
            "write_bps": self._pick(sensors, "Throughput", ("Write Rate",)),
        }

    def close(self):
        if self.computer:
            try:
                self.computer.Close()
            except Exception:
                pass


def _r(value, digits=1):
    return None if value is None else round(float(value), digits)
