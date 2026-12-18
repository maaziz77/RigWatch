import asyncio
import json

import pytest
from websockets.asyncio.client import connect
from websockets.exceptions import ConnectionClosed, InvalidStatus

from rigwatch_agent import pairing
from rigwatch_agent.history import FIELDS, History
from test_server import TOKEN, agent, auth, collector  # noqa: F401  (fixtures)


async def admin(url, message):
    async with connect(url + "/v1/admin", additional_headers=auth()) as ws:
        await ws.send(json.dumps(message))
        return json.loads(await asyncio.wait_for(ws.recv(), 5))


async def start_pairing(url, name="Test iPad"):
    ws = await connect(url + "/v1/pair")
    await ws.send(json.dumps({"type": "pair", "device_name": name}))
    msg = json.loads(await asyncio.wait_for(ws.recv(), 5))
    assert msg["type"] == "pair_code" and len(msg["code"]) == 6 and msg["pc_name"] == "test-pc"
    return ws, msg["code"]


async def test_pair_approve_then_stream_with_device_token(agent):
    server, url = agent
    ws, code = await start_pairing(url)
    pending = await admin(url, {"type": "pending"})
    assert pending["request"]["code"] == code and pending["request"]["device_name"] == "Test iPad"
    assert (await admin(url, {"type": "approve", "code": "000000" if code != "000000" else "111111"}))["type"] == "error"
    assert (await admin(url, {"type": "approve", "code": f"{code[:3]} {code[3:]}"}))["type"] == "approved"
    paired = json.loads(await asyncio.wait_for(ws.recv(), 5))
    await ws.close()
    assert paired["type"] == "paired" and paired["device"]["name"] == "Test iPad"

    async with connect(url + "/v1/stream", additional_headers=auth(paired["token"])) as s:
        hello = json.loads(await s.recv())
        assert hello["device"]["name"] == "Test iPad" and hello["history_minutes"] == 1
    devices = (await admin(url, {"type": "devices"}))["devices"]
    assert [d["name"] for d in devices] == ["Test iPad"] and devices[0]["last_seen"]
    assert "token_sha256" not in devices[0]


async def test_pair_deny(agent):
    _, url = agent
    ws, _ = await start_pairing(url)
    assert (await admin(url, {"type": "deny"}))["device_name"] == "Test iPad"
    assert json.loads(await asyncio.wait_for(ws.recv(), 5))["type"] == "pair_denied"
    await ws.close()


async def test_pair_expires(agent, monkeypatch):
    _, url = agent
    monkeypatch.setattr(pairing, "CODE_TTL_S", 0.5)
    ws, _ = await start_pairing(url)
    assert json.loads(await asyncio.wait_for(ws.recv(), 5))["type"] == "pair_expired"
    await ws.close()


async def test_one_pairing_at_a_time(agent):
    _, url = agent
    ws, _ = await start_pairing(url, "first")
    async with connect(url + "/v1/pair") as other:
        await other.send(json.dumps({"type": "pair", "device_name": "second"}))
        assert "another device" in json.loads(await other.recv())["error"]
    await ws.close()


async def test_revoke_closes_stream_and_rejects_token(agent):
    _, url = agent
    ws, code = await start_pairing(url)
    await admin(url, {"type": "approve", "code": code})
    paired = json.loads(await ws.recv())
    await ws.close()
    async with connect(url + "/v1/stream", additional_headers=auth(paired["token"])) as s:
        await s.recv()
        reply = await admin(url, {"type": "revoke", "id": paired["device"]["id"]})
        assert reply["device"]["name"] == "Test iPad"
        with pytest.raises(ConnectionClosed) as e:
            while True:
                await asyncio.wait_for(s.recv(), 5)
        assert e.value.rcvd.code == 4001
    with pytest.raises(InvalidStatus):
        async with connect(url + "/v1/stream", additional_headers=auth(paired["token"])):
            pass


async def test_admin_needs_admin_token(agent):
    _, url = agent
    ws, code = await start_pairing(url)
    await admin(url, {"type": "approve", "code": code})
    paired = json.loads(await ws.recv())
    await ws.close()
    with pytest.raises(InvalidStatus) as e:
        async with connect(url + "/v1/admin", additional_headers=auth(paired["token"])):
            pass
    assert e.value.response.status_code == 403


async def test_history_over_stream(agent):
    _, url = agent
    async with connect(url + "/v1/stream", additional_headers=auth()) as ws:
        await ws.recv()
        await asyncio.sleep(1.2)  # a few samples at 250 ms
        await ws.send(json.dumps({"type": "history", "seconds": 60, "max_points": 100, "id": 7}))
        while True:
            msg = json.loads(await asyncio.wait_for(ws.recv(), 5))
            if msg["type"] == "history":
                break
        assert msg["id"] == 7 and msg["fields"] == list(FIELDS) and len(msg["rows"]) >= 3
        assert all(len(r) == len(FIELDS) for r in msg["rows"])


def test_history_downsamples():
    h = History(minutes=10, interval_ms=1000)
    for i in range(600):
        h.rows.append([1000.0 + i, float(i % 10)] + [None] * (len(FIELDS) - 2))
    rows = h.query(seconds=600, max_points=60)
    assert len(rows) == 60
    assert all(r[1] == 4.5 for r in rows)  # average of 0..9
    assert len(h.query(seconds=30, max_points=300)) == 31


async def test_status_for_tray(agent):
    server, url = agent
    assert not server.pairing.tray_active
    status = await admin(url, {"type": "status", "tray": True})
    assert status["name"] == "test-pc" and status["pending"] is None and status["devices"] == []
    assert status["port"] > 0 and "clients" in status and "addresses" in status
    assert server.pairing.tray_active  # the tray now asks for pairing instead of the service popup
    ws, code = await start_pairing(url)
    assert (await admin(url, {"type": "status"}))["pending"]["code"] == code
    await ws.close()


def test_tray_icon_draws():
    pytest.importorskip("pystray")
    from rigwatch_agent.tray import LIME, icon_image

    img = icon_image(LIME, badge=True)
    assert img.size == (64, 64) and img.getpixel((32, 32))[:3] == (255, 255, 255)
