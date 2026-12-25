"""Paired devices. Each device gets its own token; only its SHA-256 is stored (`devices.json` in the data folder)."""

from __future__ import annotations

import hashlib
import hmac
import json
import logging
import secrets
import time
from dataclasses import asdict, dataclass
from pathlib import Path

from .files import write_durable

log = logging.getLogger(__name__)


def _hash(token: str) -> str:
    return hashlib.sha256(token.encode()).hexdigest()


@dataclass
class Device:
    id: str
    name: str
    token_sha256: str
    created: float
    last_seen: float | None = None

    def public(self) -> dict:
        return {"id": self.id, "name": self.name, "created": self.created, "last_seen": self.last_seen}


class DeviceRegistry:
    def __init__(self, data_dir: Path):
        self.path = data_dir / "devices.json"
        # A second copy, written whenever a device is added or removed, so it never brings back an unpaired one.
        self.backup = data_dir / "devices.backup.json"
        self.devices: dict[str, Device] = {}
        self._load()

    def _load(self):
        """A damaged list must not keep the agent from starting: use the backup, or start with no devices."""
        for path in (self.path, self.backup):
            if not path.is_file():
                continue
            try:
                devices = [Device(**raw) for raw in json.loads(path.read_text(encoding="utf-8-sig"))]
            except (ValueError, TypeError) as e:
                log.error("%s is damaged (%s)", path, e)
                path.replace(path.with_name(path.name + ".damaged"))
                continue
            self.devices = {d.id: d for d in devices}
            if path == self.backup:
                log.warning("Paired devices restored from %s", path)
            self._save(backup=True)
            return
        # Nothing readable: no devices, so each one has to pair again

    def _save(self, backup: bool = False):
        text = json.dumps([asdict(d) for d in self.devices.values()], indent=2)
        if backup:
            write_durable(self.backup, text)
        write_durable(self.path, text)

    def add(self, name: str) -> tuple[Device, str]:
        token = secrets.token_urlsafe(32)
        device = Device(id=secrets.token_hex(4), name=name, token_sha256=_hash(token), created=round(time.time()))
        self.devices[device.id] = device
        self._save(backup=True)
        return device, token

    def find(self, token: str) -> Device | None:
        h = _hash(token)
        for d in self.devices.values():
            if hmac.compare_digest(d.token_sha256, h):
                return d
        return None

    def touch(self, device: Device):
        device.last_seen = round(time.time())
        self._save()

    def revoke(self, device_id: str) -> Device | None:
        device = self.devices.pop(device_id, None)
        if device:
            self._save(backup=True)
        return device

    def list(self) -> list[dict]:
        return [d.public() for d in sorted(self.devices.values(), key=lambda d: d.created)]
