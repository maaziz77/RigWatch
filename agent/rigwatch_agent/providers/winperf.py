"""Windows performance counters through PDH (ctypes, no admin, no extra packages).

psutil reports the CPU's base clock on Windows. The real clock is
`Processor Frequency` (base) x `% Processor Performance` / 100, which is what Task Manager shows.
"""

from __future__ import annotations

import ctypes
import logging
import sys
from ctypes import wintypes

log = logging.getLogger(__name__)

PDH_FMT_DOUBLE = 0x00000200
PDH_FMT_NOCAP100 = 0x00008000


class _Value(ctypes.Structure):
    _fields_ = [("CStatus", wintypes.DWORD), ("doubleValue", ctypes.c_double)]


class CpuClock:
    COUNTERS = (r"\Processor Information(_Total)\Processor Frequency",
                r"\Processor Information(_Total)\% Processor Performance")

    def __init__(self):
        self.query = None
        self.counters = []
        if sys.platform != "win32":
            return
        try:
            self.pdh = ctypes.WinDLL("pdh")
            query = wintypes.HANDLE()
            if self.pdh.PdhOpenQueryW(None, None, ctypes.byref(query)) != 0:
                return
            for path in self.COUNTERS:
                counter = wintypes.HANDLE()
                if self.pdh.PdhAddEnglishCounterW(query, path, None, ctypes.byref(counter)) != 0:
                    self.pdh.PdhCloseQuery(query)
                    return
                self.counters.append(counter)
            self.pdh.PdhCollectQueryData(query)  # rate counters need two collections
            self.query = query
        except Exception as e:
            log.debug("PDH unavailable: %s", e)

    def read_mhz(self) -> float | None:
        if self.query is None:
            return None
        if self.pdh.PdhCollectQueryData(self.query) != 0:
            return None
        values = []
        for c in self.counters:
            v = _Value()
            if self.pdh.PdhGetFormattedCounterValue(c, PDH_FMT_DOUBLE | PDH_FMT_NOCAP100, None, ctypes.byref(v)) != 0:
                return None
            values.append(v.doubleValue)
        base, perf = values
        return round(base * perf / 100) if base > 0 and perf > 0 else None
