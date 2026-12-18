"""Pairing a new device.

The app connects to /v1/pair and asks to pair. The agent sends back a 6-digit code and asks the person at the PC
("Allow 'iPad' to monitor GAMING-PC? Code 482 913"). An admin can also approve from the command line
(`rigwatch-agent approve 482913`), for a PC nobody is sitting at. On approval the app gets its own token.
"""

from __future__ import annotations

import asyncio
import logging
import re
import secrets
import time
from dataclasses import dataclass, field

from . import popup

log = logging.getLogger(__name__)

CODE_TTL_S = 120
COOLDOWN_S = 5
TRAY_TIMEOUT_S = 6


def clean_name(name) -> str:
    name = re.sub(r"[\x00-\x1f\x7f]", "", str(name or "")).strip()
    return name[:60] or "Unnamed device"


@dataclass
class PairRequest:
    code: str
    device_name: str
    peer: str
    created: float = field(default_factory=time.monotonic)
    decision: asyncio.Future = field(default_factory=lambda: asyncio.get_running_loop().create_future())

    def public(self) -> dict:
        return {"code": self.code, "device_name": self.device_name, "peer": self.peer,
                "expires_in": max(0, round(CODE_TTL_S - (time.monotonic() - self.created)))}


class Busy(Exception):
    pass


class PairingManager:
    def __init__(self, pc_name: str, use_popup: bool = True):
        self.pc_name = pc_name
        self.use_popup = use_popup and popup.available()
        self.pending: PairRequest | None = None
        self._last_end: dict[str, float] = {}
        self.tray_seen = 0.0  # when the tray app last asked for status (monotonic)

    @property
    def tray_active(self) -> bool:
        """The tray app asks for status every few seconds. While it does, it shows pairing requests itself."""
        return time.monotonic() - self.tray_seen < TRAY_TIMEOUT_S

    def start(self, device_name: str, peer: str) -> PairRequest:
        """One request at a time, so the PC never stacks popups; a short cooldown per address."""
        if self.pending and not self.pending.decision.done():
            raise Busy("another device is pairing right now")
        if time.monotonic() - self._last_end.get(peer, 0) < COOLDOWN_S:
            raise Busy("too many pairing requests: wait a few seconds")
        req = PairRequest(code=f"{secrets.randbelow(10**6):06d}", device_name=clean_name(device_name), peer=peer)
        self.pending = req
        log.info("Pairing request from %s (%s)", req.device_name, peer)
        if self.use_popup and not self.tray_active:
            asyncio.get_running_loop().create_task(self._ask(req))
        return req

    async def _ask(self, req: PairRequest):
        code = f"{req.code[:3]} {req.code[3:]}"
        message = (f'"{req.device_name}" wants to monitor this PC ({self.pc_name}) with RigWatch.\n\n'
                   f"Code: {code}\n\n"
                   "Allow it only if the same code is showing on that device.")
        answer = await asyncio.to_thread(popup.ask_yes_no, "RigWatch: allow a new device?", message, CODE_TTL_S)
        if answer is not None:
            self.decide(req, answer, "popup")

    def decide(self, req: PairRequest, allow: bool, by: str):
        if not req.decision.done():
            req.decision.set_result(allow)
            log.info("Pairing %s for %s (%s)", "allowed" if allow else "denied", req.device_name, by)

    def approve_code(self, code: str) -> PairRequest | None:
        req = self.pending
        code = re.sub(r"\D", "", str(code))
        if req and not req.decision.done() and secrets.compare_digest(req.code, code):
            self.decide(req, True, "command line")
            return req
        return None

    async def wait(self, req: PairRequest) -> bool | None:
        """True allowed, False denied, None expired."""
        try:
            remaining = CODE_TTL_S - (time.monotonic() - req.created)
            return await asyncio.wait_for(asyncio.shield(req.decision), timeout=max(0.0, remaining))
        except asyncio.TimeoutError:
            return None
        finally:
            self.finish(req)

    def finish(self, req: PairRequest):
        if not req.decision.done():
            req.decision.set_result(None)
        self._last_end[req.peer] = time.monotonic()
        if self.pending is req:
            self.pending = None
