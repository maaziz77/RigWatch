"""Ask the person at the PC a yes/no question, even from a SYSTEM service (Windows `WTSSendMessage`)."""

from __future__ import annotations

import ctypes
import logging
import sys

log = logging.getLogger(__name__)

MB_YESNO = 0x4
MB_ICONQUESTION = 0x20
MB_DEFBUTTON2 = 0x100
MB_SETFOREGROUND = 0x10000
MB_TOPMOST = 0x40000
IDYES = 6


def available() -> bool:
    return sys.platform == "win32"


def ask_yes_no(title: str, message: str, timeout_s: int) -> bool | None:
    """Blocks until answered. True = Yes, False = No, None = timed out or nobody is logged in to the console."""
    if not available():
        return None
    try:
        session = ctypes.windll.kernel32.WTSGetActiveConsoleSessionId()
        if session == 0xFFFFFFFF:
            return None
        response = ctypes.c_ulong(0)
        ok = ctypes.windll.wtsapi32.WTSSendMessageW(
            None, session,
            ctypes.c_wchar_p(title), len(title) * 2,
            ctypes.c_wchar_p(message), len(message) * 2,
            MB_YESNO | MB_ICONQUESTION | MB_DEFBUTTON2 | MB_SETFOREGROUND | MB_TOPMOST,
            timeout_s, ctypes.byref(response), True)
        if not ok:
            log.warning("WTSSendMessage failed: %s", ctypes.GetLastError())
            return None
        if response.value == IDYES:
            return True
        return False if response.value == 7 else None  # 7 = IDNO, 32000 = IDTIMEOUT
    except Exception as e:
        log.warning("Pairing popup failed: %s", e)
        return None
