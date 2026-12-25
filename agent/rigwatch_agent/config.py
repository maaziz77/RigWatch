"""Settings and the access token.

Settings come from defaults, then `config.json` in the data folder, then the command line.
The token is created on first start and kept in the data folder (`token`).
"""

from __future__ import annotations

import json
import logging
import os
import re
import secrets
import socket
import sys
from dataclasses import dataclass, field, fields
from pathlib import Path

from .files import write_durable

log = logging.getLogger(__name__)

DEFAULT_PORT = 8766
MIN_INTERVAL_MS = 250


def default_data_dir() -> Path:
    if sys.platform == "win32":
        base = os.environ.get("LOCALAPPDATA") or str(Path.home() / "AppData" / "Local")
        return Path(base) / "RigWatch"
    if sys.platform == "darwin":
        return Path.home() / "Library" / "Application Support" / "RigWatch"
    return Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "rigwatch"


@dataclass
class Settings:
    name: str = field(default_factory=socket.gethostname)
    port: int = DEFAULT_PORT
    # "tailscale" (Tailscale addresses + 127.0.0.1), "all" (every interface) or a comma-separated list of addresses.
    bind: str = "tailscale"
    interval_ms: int = 1000
    # Folder that holds LibreHardwareMonitorLib.dll (Windows). Empty: look next to the agent, then RIGWATCH_LHM_DIR.
    lhm_dir: str = ""
    use_lhm: bool = True
    # Minutes of history the agent keeps for the app's graphs (0: off, and it samples only while someone watches).
    history_minutes: int = 60
    # Ask the person at the PC to allow new devices (Windows popup).
    pairing_popup: bool = True

    @classmethod
    def load(cls, data_dir: Path) -> "Settings":
        settings = cls()
        path = data_dir / "config.json"
        if path.is_file():
            try:
                raw = json.loads(path.read_text(encoding="utf-8-sig"))  # Windows PowerShell writes a BOM
            except ValueError as e:
                log.error("%s is damaged (%s): using the defaults", path, e)
                raw = {}
            known = {f.name for f in fields(cls)}
            for key, value in raw.items():
                if key in known:
                    setattr(settings, key, value)
        settings.interval_ms = max(MIN_INTERVAL_MS, int(settings.interval_ms))
        return settings


def load_or_create_token(data_dir: Path) -> str:
    path = data_dir / "token"
    if path.is_file():
        token = path.read_text(encoding="utf-8", errors="replace").strip()
        if re.fullmatch(r"[\x21-\x7e]+", token):
            return token
        if token:  # e.g. all zero bytes after a power cut, which anyone could guess
            log.error("%s is damaged: making a new one", path)
    token = secrets.token_urlsafe(32)
    write_durable(path, token)
    if sys.platform != "win32":
        path.chmod(0o600)
    return token
