"""HTTP + websocket server. See docs/PROTOCOL.md.

    GET /v1/health    no token
    GET /v1/snapshot  token
    WS  /v1/stream    token: `hello`, then a `sample` every interval; `history` on request
    WS  /v1/pair      no token: pair a new device (the person at the PC approves it)
    WS  /v1/admin     admin token, from this PC only: approve pairing, list and revoke devices

Tokens go in `Authorization: Bearer <token>`. The admin token is the one in the data folder; every paired device
has its own.
"""

from __future__ import annotations

import asyncio
import hmac
import ipaddress
import json
import logging
import time
from http import HTTPStatus
from urllib.parse import urlsplit

import psutil
from websockets.asyncio.server import ServerConnection, serve
from websockets.datastructures import Headers
from websockets.exceptions import ConnectionClosed
from websockets.http11 import Request, Response

from . import PROTOCOL_VERSION, __version__
from .collector import Collector
from .config import MIN_INTERVAL_MS
from .devices import Device, DeviceRegistry
from .history import FIELDS, History
from .pairing import Busy, PairingManager

log = logging.getLogger(__name__)

TAILSCALE_NET = ipaddress.ip_network("100.64.0.0/10")
TAILSCALE_NET6 = ipaddress.ip_network("fd7a:115c:a1e0::/48")
LOOPBACK = ("127.0.0.1", "::1")
IDLE_INTERVAL_S = 5.0


def tailscale_addresses() -> list[str]:
    found = []
    for addrs in psutil.net_if_addrs().values():
        for a in addrs:
            try:
                ip = ipaddress.ip_address(a.address.split("%")[0])
            except ValueError:
                continue
            if (ip.version == 4 and ip in TAILSCALE_NET) or (ip.version == 6 and ip in TAILSCALE_NET6):
                found.append(str(ip))
    return found


def resolve_bind(bind: str) -> list[str]:
    if bind == "all":
        return ["0.0.0.0"]
    if bind == "tailscale":
        hosts = ["127.0.0.1"] + [a for a in tailscale_addresses() if ":" not in a]
        if len(hosts) == 1:
            log.warning("No Tailscale address found: listening on 127.0.0.1 only")
        return hosts
    return [h.strip() for h in bind.split(",") if h.strip()]


def json_response(status: int, body: dict) -> Response:
    data = json.dumps(body).encode()
    headers = Headers([("Content-Type", "application/json"), ("Content-Length", str(len(data))),
                       ("Cache-Control", "no-store")])
    return Response(status, HTTPStatus(status).phrase, headers, data)


class Client:
    def __init__(self, ws: ServerConnection, interval_ms: int, device: Device | None):
        self.ws = ws
        self.interval_ms = interval_ms
        self.device = device
        self.queue: asyncio.Queue[dict] = asyncio.Queue(maxsize=2)
        self.last_sent = 0.0

    def offer(self, sample: dict):
        if self.queue.full():  # slow client: drop the oldest, keep the newest
            self.queue.get_nowait()
        self.queue.put_nowait(sample)


class MetricsServer:
    def __init__(self, collector: Collector, token: str, interval_ms: int = 1000,
                 devices: DeviceRegistry | None = None, history_minutes: int = 60, popup: bool = True):
        self.collector = collector
        self.token = token
        self.interval_ms = max(MIN_INTERVAL_MS, interval_ms)
        self.devices = devices
        self.pairing = PairingManager(collector.name, use_popup=popup)
        self.history = History(history_minutes, self.interval_ms) if history_minutes > 0 else None
        self.history_minutes = history_minutes
        self.clients: set[Client] = set()
        self._has_clients = asyncio.Event()
        self._latest: dict | None = None
        self._identities: dict[int, Device | None] = {}  # id(connection) -> who it authenticated as
        self.started = time.monotonic()
        self.port = 0

    # --- auth ----------------------------------------------------------------------------------------------------

    def identify(self, request: Request):
        """"admin" for the admin token, a Device for a device token, None otherwise."""
        scheme, _, value = request.headers.get("Authorization", "").partition(" ")
        value = value.strip()
        if scheme.lower() != "bearer" or not value:
            return None
        if hmac.compare_digest(value.encode(), self.token.encode()):
            return "admin"
        return self.devices.find(value) if self.devices else None

    # --- HTTP ----------------------------------------------------------------------------------------------------

    async def process_request(self, connection: ServerConnection, request: Request):
        path = urlsplit(request.path).path.rstrip("/")
        peer = connection.remote_address[0]
        if path == "/v1/health":
            return json_response(200, {"ok": True, "name": self.collector.name, "agent_version": __version__,
                                       "protocol": PROTOCOL_VERSION, "auth": "bearer",
                                       "pairing": self.devices is not None})
        if path == "/v1/pair":
            if self.devices is None:
                return json_response(404, {"error": "pairing is off"})
            return self._upgrade_or_426(request)
        if path not in ("/v1/stream", "/v1/snapshot", "/v1/admin"):
            return json_response(404, {"error": "not found"})
        who = self.identify(request)
        if who is None:
            log.warning("Rejected %s from %s: bad or missing token", path, peer)
            return json_response(401, {"error": "missing or wrong token"})
        if path == "/v1/admin" and (who != "admin" or peer not in LOOPBACK):
            return json_response(403, {"error": "admin only, from this PC"})
        if path == "/v1/snapshot":
            sample = self._latest or await asyncio.to_thread(self.collector.sample)
            return json_response(200, sample)
        self._identities[id(connection)] = None if who == "admin" else who
        return self._upgrade_or_426(request)

    @staticmethod
    def _upgrade_or_426(request: Request):
        if request.headers.get("Upgrade", "").lower() != "websocket":
            return json_response(426, {"error": "websocket upgrade required"})
        return None  # carry on with the websocket handshake

    async def handle(self, ws: ServerConnection):
        path = urlsplit(ws.request.path).path.rstrip("/")
        if path == "/v1/pair":
            await self.handle_pair(ws)
        elif path == "/v1/admin":
            await self.handle_admin(ws)
        else:
            await self.handle_stream(ws, self._identities.pop(id(ws), None))

    # --- /v1/stream ----------------------------------------------------------------------------------------------

    async def handle_stream(self, ws: ServerConnection, device: Device | None):
        client = Client(ws, self.interval_ms, device)
        peer = ws.remote_address[0]
        if device and self.devices:
            self.devices.touch(device)
        hello = await asyncio.to_thread(self.collector.hello, self.interval_ms)
        hello["history_minutes"] = self.history_minutes if self.history else 0
        hello["device"] = device.public() if device else None
        await ws.send(json.dumps(hello))
        if self._latest:
            await ws.send(json.dumps(self._latest))
        self.clients.add(client)
        self._has_clients.set()
        log.info("Client %s (%s) connected (%d connected)", peer, device.name if device else "admin", len(self.clients))
        reader = asyncio.create_task(self._read(client))
        try:
            while True:
                sample = await client.queue.get()
                loop_time = asyncio.get_running_loop().time()
                slack = self.interval_ms / 2  # samples arrive with some jitter
                if client.interval_ms > self.interval_ms and \
                        (loop_time - client.last_sent) * 1000 + slack < client.interval_ms:
                    continue  # this client asked for a slower rate
                client.last_sent = loop_time
                await ws.send(json.dumps(sample))
        except ConnectionClosed:
            pass
        finally:
            reader.cancel()
            self.clients.discard(client)
            if not self.clients:
                self._has_clients.clear()
            log.info("Client %s disconnected (%d connected)", peer, len(self.clients))

    async def _read(self, client: Client):
        """App messages: set_interval, ping, history."""
        async for raw in client.ws:
            try:
                msg = json.loads(raw)
            except (ValueError, TypeError):
                await client.ws.send(json.dumps({"type": "error", "error": "invalid JSON"}))
                continue
            kind = msg.get("type") if isinstance(msg, dict) else None
            if kind == "set_interval":
                try:
                    ms = int(msg.get("ms"))
                except (TypeError, ValueError):
                    await client.ws.send(json.dumps({"type": "error", "error": "ms must be a number"}))
                    continue
                client.interval_ms = max(self.interval_ms, ms)
                await client.ws.send(json.dumps({"type": "interval", "ms": client.interval_ms}))
            elif kind == "ping":
                await client.ws.send(json.dumps({"type": "pong", "ts": msg.get("ts")}))
            elif kind == "history":
                await client.ws.send(json.dumps(self._history_message(msg)))
            else:
                await client.ws.send(json.dumps({"type": "error", "error": f"unknown type {kind!r}"}))

    def _history_message(self, msg: dict) -> dict:
        try:
            seconds = float(msg.get("seconds", 300))
            max_points = int(msg.get("max_points", 300))
        except (TypeError, ValueError):
            return {"type": "error", "error": "seconds and max_points must be numbers"}
        rows = self.history.query(seconds, max_points) if self.history else []
        return {"type": "history", "id": msg.get("id"), "seconds": seconds, "fields": list(FIELDS), "rows": rows}

    # --- /v1/pair ------------------------------------------------------------------------------------------------

    async def handle_pair(self, ws: ServerConnection):
        """App: {"type":"pair","device_name":"..."} → pair_code → paired {token} / pair_denied / pair_expired."""
        peer = ws.remote_address[0]
        try:
            msg = json.loads(await asyncio.wait_for(ws.recv(), timeout=15))
            if not isinstance(msg, dict) or msg.get("type") != "pair":
                await ws.send(json.dumps({"type": "error", "error": 'send {"type":"pair","device_name":...}'}))
                return
            try:
                req = self.pairing.start(msg.get("device_name"), peer)
            except Busy as e:
                await ws.send(json.dumps({"type": "error", "error": str(e)}))
                return
            await ws.send(json.dumps({"type": "pair_code", "code": req.code, "expires_in": req.public()["expires_in"],
                                      "pc_name": self.collector.name, "popup": self.pairing.use_popup or self.pairing.tray_active}))
            closed = asyncio.create_task(ws.wait_closed())
            decision = asyncio.create_task(self.pairing.wait(req))
            await asyncio.wait({closed, decision}, return_when=asyncio.FIRST_COMPLETED)
            if not decision.done():  # the app went away
                self.pairing.finish(req)
                decision.cancel()
                return
            closed.cancel()
            allowed = decision.result()
            if allowed:
                device, token = self.devices.add(req.device_name)
                await ws.send(json.dumps({"type": "paired", "token": token, "device": device.public(),
                                          "pc_name": self.collector.name}))
            else:
                await ws.send(json.dumps({"type": "pair_denied" if allowed is False else "pair_expired"}))
        except (asyncio.TimeoutError, ValueError, ConnectionClosed):
            pass

    # --- /v1/admin -----------------------------------------------------------------------------------------------

    async def handle_admin(self, ws: ServerConnection):
        """{"type":"status","tray":true} | {"type":"pending"} | {"type":"approve","code"} | {"type":"deny"} | {"type":"devices"} | {"type":"revoke","id"}"""
        async for raw in ws:
            try:
                msg = json.loads(raw)
                kind = msg.get("type")
            except (ValueError, TypeError, AttributeError):
                await ws.send(json.dumps({"type": "error", "error": "invalid JSON"}))
                continue
            pending = self.pairing.pending
            if kind == "status":
                if msg.get("tray"):
                    self.pairing.tray_seen = time.monotonic()
                reply = self._status()
            elif kind == "pending":
                reply = {"type": "pending", "request": pending.public() if pending else None}
            elif kind == "approve":
                req = self.pairing.approve_code(msg.get("code", ""))
                reply = {"type": "approved", "device_name": req.device_name} if req else \
                    {"type": "error", "error": "no pairing request with that code"}
            elif kind == "deny":
                if pending:
                    self.pairing.decide(pending, False, "command line")
                reply = {"type": "denied", "device_name": pending.device_name if pending else None}
            elif kind == "devices":
                reply = {"type": "devices", "devices": self.devices.list() if self.devices else []}
            elif kind == "revoke":
                device = self.devices.revoke(str(msg.get("id"))) if self.devices else None
                if device:
                    for c in list(self.clients):
                        if c.device and c.device.id == device.id:
                            await c.ws.close(4001, "revoked")
                reply = {"type": "revoked", "device": device.public() if device else None}
            else:
                reply = {"type": "error", "error": f"unknown type {kind!r}"}
            await ws.send(json.dumps(reply))

    def _status(self) -> dict:
        """For the tray app: who is watching, pairing, sensors."""
        caps = self.collector.capabilities()
        pending = self.pairing.pending
        return {
            "type": "status",
            "name": self.collector.name,
            "agent_version": __version__,
            "uptime_s": round(time.monotonic() - self.started),
            "addresses": [a for a in tailscale_addresses() if ":" not in a],
            "port": self.port,
            "clients": [{"device": c.device.name if c.device else "admin", "peer": c.ws.remote_address[0]}
                        for c in self.clients],
            "devices": self.devices.list() if self.devices else [],
            "pending": pending.public() if pending and not pending.decision.done() else None,
            "lhm": caps["lhm"],
            "lhm_reason": caps["lhm_reason"],
        }

    # --- sampling ------------------------------------------------------------------------------------------------

    async def sampler(self):
        """Every client gets the same samples, at the agent's interval. With history on, it keeps sampling while
        nobody is connected, but only every IDLE_INTERVAL_S; otherwise it stops."""
        interval = self.interval_ms / 1000
        loop = asyncio.get_running_loop()
        while True:
            if not self.history:
                await self._has_clients.wait()
            await asyncio.to_thread(self.collector.prime)
            next_at = loop.time() + interval
            while self.clients or self.history:
                delay = max(0.0, next_at - loop.time())
                if self.clients:
                    await asyncio.sleep(delay)
                else:  # idle: sleep long, but wake up as soon as someone connects
                    try:
                        await asyncio.wait_for(self._has_clients.wait(), delay)
                    except asyncio.TimeoutError:
                        pass
                try:
                    sample = await asyncio.to_thread(self.collector.sample)
                except Exception:
                    log.exception("Sampling failed")
                    sample = None
                if sample:
                    self._latest = sample
                    if self.history:
                        self.history.add(sample)
                    for c in list(self.clients):
                        c.offer(sample)
                step = interval if self.clients else max(interval, IDLE_INTERVAL_S)
                next_at += step
                if loop.time() > next_at:  # sampling took longer than the interval: don't try to catch up
                    next_at = loop.time() + step
            self._latest = None

    async def run(self, hosts: list[str], port: int, ready: asyncio.Future | None = None):
        async with serve(self.handle, hosts, port, process_request=self.process_request,
                         ping_interval=20, ping_timeout=20, max_size=64 * 1024, max_queue=16) as server:
            sampler = asyncio.create_task(self.sampler())
            self.port = server.sockets[0].getsockname()[1]
            bound = sorted({f"{s.getsockname()[0]}:{s.getsockname()[1]}" for s in server.sockets})
            log.info("RigWatch agent %s on %s", __version__, ", ".join(bound))
            if ready is not None and not ready.done():
                ready.set_result([s.getsockname() for s in server.sockets])
            try:
                await asyncio.Future()
            finally:
                sampler.cancel()
