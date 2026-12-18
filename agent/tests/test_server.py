import asyncio
import json
import sys
from pathlib import Path

import pytest
from websockets.asyncio.client import connect
from websockets.exceptions import InvalidStatus

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))

from rigwatch_agent.collector import Collector  # noqa: E402
from rigwatch_agent.devices import DeviceRegistry  # noqa: E402
from rigwatch_agent.server import MetricsServer  # noqa: E402
from ws_probe import problems  # noqa: E402

TOKEN = "test-token"


@pytest.fixture(scope="module")
def collector():
    c = Collector("test-pc", use_lhm=False)
    yield c
    c.close()


@pytest.fixture
async def agent(collector, tmp_path):
    server = MetricsServer(collector, TOKEN, interval_ms=250, devices=DeviceRegistry(tmp_path), history_minutes=1,
                           popup=False)
    ready = asyncio.get_running_loop().create_future()
    task = asyncio.create_task(server.run(["127.0.0.1"], 0, ready))
    sockets = await ready
    yield server, f"ws://127.0.0.1:{sockets[0][1]}"
    task.cancel()


def auth(token=TOKEN):
    return {"Authorization": f"Bearer {token}"}


def test_sample_shape(collector):
    collector.prime()
    sample = collector.sample()
    assert problems(sample) == []
    assert 0 <= sample["cpu"]["usage"] <= 100
    assert sample["memory"]["total"] > 0
    assert problems(collector.hello(1000)) == []


async def test_stream_sends_hello_then_samples(agent):
    _, url = agent
    async with connect(url + "/v1/stream", additional_headers=auth()) as ws:
        hello = json.loads(await ws.recv())
        assert hello["type"] == "hello" and hello["host"]["name"] == "test-pc"
        seqs = []
        for _ in range(3):
            msg = json.loads(await asyncio.wait_for(ws.recv(), 5))
            assert msg["type"] == "sample" and problems(msg) == []
            seqs.append(msg["seq"])
        assert seqs == sorted(seqs) and len(set(seqs)) == 3


@pytest.mark.parametrize("headers", [{}, auth("wrong"), {"Authorization": "Basic x"}])
async def test_stream_rejects_bad_token(agent, headers):
    _, url = agent
    with pytest.raises(InvalidStatus) as e:
        async with connect(url + "/v1/stream", additional_headers=headers):
            pass
    assert e.value.response.status_code == 401


async def test_set_interval_and_ping(agent):
    _, url = agent
    async with connect(url + "/v1/stream", additional_headers=auth()) as ws:
        await ws.recv()  # hello
        await ws.send(json.dumps({"type": "set_interval", "ms": 100}))
        await ws.send(json.dumps({"type": "ping", "ts": 1}))
        await ws.send("not json")
        seen = {}
        while len(seen) < 3:
            msg = json.loads(await asyncio.wait_for(ws.recv(), 5))
            if msg["type"] != "sample":
                seen[msg["type"]] = msg
        assert seen["interval"]["ms"] == 250  # clamped to the server's base interval
        assert seen["pong"]["ts"] == 1
        assert seen["error"]["error"] == "invalid JSON"


async def test_two_clients_share_samples(agent):
    server, url = agent
    async with connect(url + "/v1/stream", additional_headers=auth()) as a, \
            connect(url + "/v1/stream", additional_headers=auth()) as b:
        await a.recv(), await b.recv()
        assert len(server.clients) == 2
        sa = json.loads(await asyncio.wait_for(a.recv(), 5))
        sb = json.loads(await asyncio.wait_for(b.recv(), 5))
        assert sa["type"] == sb["type"] == "sample"


async def test_http_routes(agent):
    _, url = agent
    http = url.replace("ws://", "")
    host, port = http.split(":")

    async def get(path, headers=""):
        r, w = await asyncio.open_connection(host, int(port))
        w.write(f"GET {path} HTTP/1.1\r\nHost: x\r\n{headers}Connection: close\r\n\r\n".encode())
        data = await r.read()
        w.close()
        head, _, body = data.partition(b"\r\n\r\n")
        return int(head.split()[1]), json.loads(body)

    status, body = await get("/v1/health")
    assert status == 200 and body["ok"] and body["name"] == "test-pc"
    status, _ = await get("/v1/snapshot")
    assert status == 401
    status, body = await get("/v1/snapshot", f"Authorization: Bearer {TOKEN}\r\n")
    assert status == 200 and body["type"] == "sample"
    status, _ = await get("/nope")
    assert status == 404
