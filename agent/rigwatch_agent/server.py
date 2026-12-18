"""HTTP + websocket server.

    GET /v1/health    no token: name, version, whether a token is needed
    GET /v1/snapshot  token: one `sample` message
    WS  /v1/stream    token: `hello`, then a `sample` every interval

The token goes in the `Authorization: Bearer <token>` header.
"""

from __future__ import annotations

import asyncio
import hmac
import ipaddress
import json
import logging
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

log = logging.getLogger(__name__)

TAILSCALE_NET = ipaddress.ip_network("100.64.0.0/10")
TAILSCALE_NET6 = ipaddress.ip_network("fd7a:115c:a1e0::/48")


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
    def __init__(self, ws: ServerConnection, interval_ms: int):
        self.ws = ws
        self.interval_ms = interval_ms
        self.queue: asyncio.Queue[dict] = asyncio.Queue(maxsize=2)
        self.last_sent = 0.0

    def offer(self, sample: dict):
        if self.queue.full():  # slow client: drop the oldest, keep the newest
            self.queue.get_nowait()
        self.queue.put_nowait(sample)


class MetricsServer:
    def __init__(self, collector: Collector, token: str, interval_ms: int = 1000):
        self.collector = collector
        self.token = token
        self.interval_ms = max(MIN_INTERVAL_MS, interval_ms)
        self.clients: set[Client] = set()
        self._has_clients = asyncio.Event()
        self._latest: dict | None = None

    # --- auth / HTTP ---------------------------------------------------------------------------------------------

    def authorized(self, request: Request) -> bool:
        header = request.headers.get("Authorization", "")
        scheme, _, value = header.partition(" ")
        return scheme.lower() == "bearer" and hmac.compare_digest(value.strip().encode(), self.token.encode())

    async def process_request(self, connection: ServerConnection, request: Request):
        path = urlsplit(request.path).path.rstrip("/")
        if path == "/v1/health":
            return json_response(200, {"ok": True, "name": self.collector.name, "agent_version": __version__,
                                       "protocol": PROTOCOL_VERSION, "auth": "bearer"})
        if path not in ("/v1/stream", "/v1/snapshot"):
            return json_response(404, {"error": "not found"})
        if not self.authorized(request):
            log.warning("Rejected %s from %s: bad or missing token", path, connection.remote_address[0])
            return json_response(401, {"error": "missing or wrong token"})
        if path == "/v1/snapshot":
            sample = self._latest or await asyncio.to_thread(self.collector.sample)
            return json_response(200, sample)
        if request.headers.get("Upgrade", "").lower() != "websocket":
            return json_response(426, {"error": "websocket upgrade required"})
        return None  # carry on with the websocket handshake

    # --- websocket -----------------------------------------------------------------------------------------------

    async def handle(self, ws: ServerConnection):
        client = Client(ws, self.interval_ms)
        peer = ws.remote_address[0]
        hello = await asyncio.to_thread(self.collector.hello, self.interval_ms)
        await ws.send(json.dumps(hello))
        if self._latest:
            await ws.send(json.dumps(self._latest))
        self.clients.add(client)
        self._has_clients.set()
        log.info("Client %s connected (%d connected)", peer, len(self.clients))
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
        """Messages from the app: {"type":"set_interval","ms":2000} and {"type":"ping"}."""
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
            else:
                await client.ws.send(json.dumps({"type": "error", "error": f"unknown type {kind!r}"}))

    async def sampler(self):
        """Samples only while someone is connected; every client gets the same sample."""
        interval = self.interval_ms / 1000
        loop = asyncio.get_running_loop()
        while True:
            await self._has_clients.wait()
            await asyncio.to_thread(self.collector.prime)
            next_at = loop.time() + interval
            while self.clients:
                await asyncio.sleep(max(0.0, next_at - loop.time()))
                next_at += interval
                try:
                    sample = await asyncio.to_thread(self.collector.sample)
                except Exception:
                    log.exception("Sampling failed")
                    continue
                self._latest = sample
                for c in list(self.clients):
                    c.offer(sample)
                if loop.time() > next_at:  # sampling took longer than the interval: don't try to catch up
                    next_at = loop.time() + interval
            self._latest = None

    async def run(self, hosts: list[str], port: int, ready: asyncio.Future | None = None):
        async with serve(self.handle, hosts, port, process_request=self.process_request,
                         ping_interval=20, ping_timeout=20, max_size=64 * 1024) as server:
            sampler = asyncio.create_task(self.sampler())
            bound = sorted({f"{s.getsockname()[0]}:{s.getsockname()[1]}" for s in server.sockets})
            log.info("RigWatch agent %s on %s", __version__, ", ".join(bound))
            if ready is not None and not ready.done():
                ready.set_result([s.getsockname() for s in server.sockets])
            try:
                await asyncio.Future()
            finally:
                sampler.cancel()
