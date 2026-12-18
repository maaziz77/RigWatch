"""Paired devices. Each device gets its own token; only its SHA-256 is stored (`devices.json` in the data folder)."""

from __future__ import annotations

import hashlib
import hmac
import json
import secrets
import time
from dataclasses import asdict, dataclass
from pathlib import Path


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
        self.devices: dict[str, Device] = {}
        if self.path.is_file():
            for raw in json.loads(self.path.read_text(encoding="utf-8-sig")):
                d = Device(**raw)
                self.devices[d.id] = d

    def _save(self):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        tmp = self.path.with_suffix(".tmp")
        tmp.write_text(json.dumps([asdict(d) for d in self.devices.values()], indent=2), encoding="utf-8")
        tmp.replace(self.path)

    def add(self, name: str) -> tuple[Device, str]:
        token = secrets.token_urlsafe(32)
        device = Device(id=secrets.token_hex(4), name=name, token_sha256=_hash(token), created=round(time.time()))
        self.devices[device.id] = device
        self._save()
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
            self._save()
        return device

    def list(self) -> list[dict]:
        return [d.public() for d in sorted(self.devices.values(), key=lambda d: d.created)]
